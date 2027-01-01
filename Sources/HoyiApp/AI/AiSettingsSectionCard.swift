import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Dedicated HOYI.AI settings stack rendered as 3 focused `HoyiGroupedSection` cards:
/// 1. Model & Advisor (`settings_ai_section`) — active provider/model + vision badge, reasoning effort, advisor actions
/// 2. Post-Shot Auto 3-Line Review (`settings_ai_auto_review_section`) — direct parent toggle + visual child toggle
/// 3. Deep Review & Bottomless Video (`settings_ai_deep_review_section`) — single source-of-truth attach toggle + camera link
struct AiSettingsSectionCard: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @State private var hapticTick: Int = 0
    @State private var isUpdatingAutoReview: Bool = false
    @State private var showingVisualAutoReviewConfirm: Bool = false
    @State private var isUpdatingVisualAutoReview: Bool = false

    private var coordinator: AppAiCoordinator? {
        store.aiCoordinator
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            AiSettingsModelAdvisorCard(
                store: store,
                photoWallpaper: photoWallpaper,
                onSelectionFeedback: { hapticTick &+= 1 }
            )

            AiSettingsAutoReviewCard(
                store: store,
                photoWallpaper: photoWallpaper,
                isUpdatingAutoReview: isUpdatingAutoReview,
                isUpdatingVisualAutoReview: isUpdatingVisualAutoReview,
                onToggleAutoReview: { wantsOn in
                    hapticTick &+= 1
                    Task { await setAutoShotReview(enabled: wantsOn) }
                },
                onRetryRevocation: {
                    hapticTick &+= 1
                    Task { await retryAutoShotReviewRevocation() }
                },
                onRequestEnableVisualAutoReview: {
                    hapticTick &+= 1
                    showingVisualAutoReviewConfirm = true
                },
                onDisableVisualAutoReview: {
                    hapticTick &+= 1
                    Task { await setVisualAutoReviewDisabled() }
                },
                onOpenProviders: {
                    hapticTick &+= 1
                    store.openAiProviderManager()
                }
            )

            AiSettingsDeepReviewVideoCard(
                store: store,
                photoWallpaper: photoWallpaper,
                onSelectionFeedback: { hapticTick &+= 1 },
                onOpenCameraHub: {
                    hapticTick &+= 1
                    store.openDeviceHub(section: .camera)
                }
            )
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .sheet(isPresented: $showingVisualAutoReviewConfirm) {
            AiVisualAutoReviewPrivacyConfirmSheet(
                providerName: coordinator?.effectiveShotReviewProfile.name ?? "DeepSeek",
                modelId: coordinator?.effectiveShotReviewModelId ?? "deepseek-flash",
                endpointSummary: coordinator.map { ShotReviewPreferences.normalizedBaseURL(for: $0.effectiveShotReviewProfile) } ?? "",
                isUpdating: isUpdatingVisualAutoReview,
                onConfirmEnable: {
                    Task { await confirmEnableVisualAutoReview() }
                },
                onCancel: {
                    showingVisualAutoReviewConfirm = false
                }
            )
            .presentationDetents([.medium, .large])
            .interactiveDismissDisabled(true)
            .hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
    }

    private func setAutoShotReview(enabled: Bool) async {
        guard let coordinator, !isUpdatingAutoReview else { return }
        if enabled && !coordinator.effectiveShotReviewHasApiKeyOrAllowedEmpty {
            return
        }
        isUpdatingAutoReview = true
        defer { isUpdatingAutoReview = false }
        do {
            if enabled {
                try await coordinator.enableAutoShotReview(forProfileId: coordinator.effectiveShotReviewProfile.id)
            } else {
                try await coordinator.disableAutoShotReview()
            }
        } catch {
            // Banner state is already synchronized inside AppAiCoordinator.
        }
    }

    private func retryAutoShotReviewRevocation() async {
        guard let coordinator, !isUpdatingAutoReview else { return }
        isUpdatingAutoReview = true
        defer { isUpdatingAutoReview = false }
        do {
            try await coordinator.retryAutoShotReviewRevocation()
        } catch {
            // Alarm-red revocation banner remains latched until revocation succeeds cleanly.
        }
    }

    private func confirmEnableVisualAutoReview() async {
        guard let coordinator, !isUpdatingVisualAutoReview else { return }
        isUpdatingVisualAutoReview = true
        defer { isUpdatingVisualAutoReview = false }
        do {
            try await coordinator.enableVisualAutoShotReview()
            showingVisualAutoReviewConfirm = false
        } catch {
            showingVisualAutoReviewConfirm = false
        }
    }

    private func setVisualAutoReviewDisabled() async {
        guard let coordinator, !isUpdatingVisualAutoReview else { return }
        isUpdatingVisualAutoReview = true
        defer { isUpdatingVisualAutoReview = false }
        do {
            try await coordinator.disableVisualAutoShotReview()
        } catch {
            // Banner state is already synchronized inside AppAiCoordinator.
        }
    }
}

// MARK: - Card 1: Model & Advisor Entry

private struct AiSettingsModelAdvisorCard: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onSelectionFeedback: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var activeProfileSubtitle: String {
        guard let profile = store.aiActiveProfile else {
            return strings.bi("DeepSeek 官方 · deepseek-flash", "DeepSeek Official · deepseek-flash")
        }
        let proto = strings.bi(profile.protocolKind.displayNameZh, profile.protocolKind.displayNameEn)
        return "\(profile.name) · \(proto) · \(profile.modelId)"
    }

    private var activeModelSupportsVision: Bool {
        store.aiCoordinator?.activeModelSupportsVision ?? true
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("模型与顾问入口", "Model & Advisor"),
            footer: strings.bi(
                "支持 DeepSeek、OpenAI 兼容、Claude 与 Gemini；仅提供分析建议与草稿，不直接修改数据或操控咖啡机。API 密钥仅保存在本机钥匙串，不随备份导出。",
                "Connects to DeepSeek, OpenAI-compatible, Claude, and Gemini. Suggestions and drafts only — never edits data directly or controls the machine. API keys stay in device Keychain and never enter backups."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 0,
            titleAccessibilityIdentifier: "settings_ai_section"
        ) {
            HoyiGroupedRow(
                title: strings.bi("当前模型与服务商", "Active Provider & Model"),
                subtitle: activeProfileSubtitle,
                systemImage: "sparkles"
            ) {
                VStack(alignment: .trailing, spacing: 4) {
                    visionCapabilityBadge

                    if store.isAiMockMode {
                        Text(strings.bi("模拟", "Demo"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14))
                            )
                    }
                }
            }

            HoyiHairlineDivider(insetLeading: 36)

            // Persisted reasoning effort selector (`PreferenceGroup.aiReasoning`)
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.bi("默认思考强度（随备份保留）", "Default Reasoning Effort (Backed Up)"))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.muted)

                Picker(
                    strings.bi("思考强度", "Reasoning Effort"),
                    selection: Binding(
                        get: { store.aiReasoningEffort },
                        set: { effort in
                            onSelectionFeedback()
                            Task { await store.aiCoordinator?.setReasoningEffort(effort) }
                        }
                    )
                ) {
                    ForEach(AiReasoningEffort.allCases, id: \.self) { effort in
                        Text(strings.bi(effort.displayNameZh, effort.displayNameEn)).tag(effort)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings_ai_reasoning_picker")
            }
            .padding(.vertical, 10)

            HoyiHairlineDivider(insetLeading: 36)

            VStack(spacing: 8) {
                Button {
                    onSelectionFeedback()
                    store.openAiWorkbench()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .semibold))
                        Text(strings.bi("打开 HOYI.AI 顾问", "Open HOYI.AI Advisor"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_ai_open_button")

                HStack(spacing: 8) {
                    Button {
                        onSelectionFeedback()
                        store.openAiProviderManager()
                    } label: {
                        Text(strings.bi("供应商与密钥", "Providers & Keys"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("settings_ai_providers_button")

                    Button {
                        onSelectionFeedback()
                        store.openAiUsageSheet()
                    } label: {
                        Text(strings.bi("用量统计", "Usage"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("settings_ai_usage_button")
                }
            }
            .padding(.top, 12)
        }
        .hoyiTypeBoundary()
    }

    private var visionCapabilityBadge: some View {
        let supported = activeModelSupportsVision
        let tint: Color = supported ? theme.success : theme.muted
        return Text(supported ? strings.bi("支持看图", "Vision Ready") : strings.bi("仅文本", "Text Only"))
            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(theme.isDark ? 0.22 : 0.14))
            )
            .fixedSize()
            .accessibilityIdentifier("settings_ai_vision_badge")
    }
}

// MARK: - Card 2: Post-Shot Auto 3-Line Review (Parent Toggle + Visual Child Toggle)

private struct AiSettingsAutoReviewCard: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let isUpdatingAutoReview: Bool
    let isUpdatingVisualAutoReview: Bool
    let onToggleAutoReview: (Bool) -> Void
    let onRetryRevocation: () -> Void
    let onRequestEnableVisualAutoReview: () -> Void
    let onDisableVisualAutoReview: () -> Void
    let onOpenProviders: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var coordinator: AppAiCoordinator? {
        store.aiCoordinator
    }

    private var isRevocationUnconfirmed: Bool {
        coordinator?.isAutoShotReviewRevocationUnconfirmed == true
            || coordinator?.visualAutoShotReviewRevocationUnconfirmed == true
    }

    private var isMissingApiKeyForReview: Bool {
        guard let coordinator else { return false }
        return !coordinator.isMockMode && !coordinator.effectiveShotReviewHasApiKeyOrAllowedEmpty
    }

    private var canEnableVisualAutoReview: Bool {
        guard let coordinator else { return false }
        return coordinator.isAutoShotReviewEnabled
            && !isRevocationUnconfirmed
            && coordinator.effectiveShotReviewSupportsVision
    }

    private var parentAutoReviewSubtitle: String {
        guard let coordinator else {
            return strings.bi(
                "出杯后自动生成亮点 / 偏差 / 下一杯建议",
                "Generates Highlight / Deviation / Next Cup after each shot"
            )
        }
        if isRevocationUnconfirmed {
            return strings.bi(
                "撤销未确认，请先点击上方按钮重试撤销后再调整",
                "Revocation pending — retry revocation above before changing"
            )
        }
        let profileName = coordinator.effectiveShotReviewProfile.name
        if isMissingApiKeyForReview {
            return strings.bi(
                "出杯后生成亮点 / 偏差 / 下一杯建议（需先为「\(profileName)」配置密钥）",
                "Generates Highlight / Deviation / Next Cup (API key required for \(profileName))"
            )
        }
        return strings.bi(
            "出杯后生成亮点 / 偏差 / 下一杯建议（使用：\(profileName)）",
            "Generates Highlight / Deviation / Next Cup (using \(profileName))"
        )
    }

    private var visualAutoReviewSubtitle: String {
        guard let coordinator else {
            return strings.bi(
                "默认关闭；开启前需确认自动上传画面隐私提示",
                "Off by default; requires privacy confirmation before enabling"
            )
        }
        if isRevocationUnconfirmed {
            return strings.bi(
                "撤销未确认，请先在上方重试撤销后再调整",
                "Revocation pending — retry revocation above before changing"
            )
        }
        if !coordinator.isAutoShotReviewEnabled {
            return strings.bi(
                "请先开启上方「出杯后自动生成三行点评」",
                "Enable Auto 3-Line Shot Review above first"
            )
        }
        if !coordinator.effectiveShotReviewSupportsVision {
            return strings.bi(
                "当前点评模型（\(coordinator.effectiveShotReviewModelId)）不支持看图",
                "Review model (\(coordinator.effectiveShotReviewModelId)) is text-only"
            )
        }
        if coordinator.isVisualAutoShotReviewAuthorized {
            return strings.bi(
                "已授权：\(coordinator.effectiveShotReviewProfile.name)（切换服务商/地址/密钥后自动关闭）",
                "Authorized: \(coordinator.effectiveShotReviewProfile.name) (auto-resets if provider, base URL, or key changes)"
            )
        }
        return strings.bi(
            "默认关闭；开启前需确认自动上传画面隐私提示",
            "Off by default; requires privacy confirmation before enabling"
        )
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("出杯后自动三行点评", "Post-Shot Auto 3-Line Review"),
            photoWallpaper: photoWallpaper,
            spacing: 0,
            titleAccessibilityIdentifier: "settings_ai_auto_review_section"
        ) {
            // Persistent alarm-red alert if automatic shot review revocation was unconfirmed
            if isRevocationUnconfirmed {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(theme.alarm)
                            .padding(.top, 2)
                        Text(coordinator?.effectiveAutoShotReviewBanner ?? strings.bi(
                            ShotReviewPreferences.revocationWarningZh,
                            ShotReviewPreferences.revocationWarningEn
                        ))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(action: onRetryRevocation) {
                        HStack(spacing: 6) {
                            if isUpdatingAutoReview {
                                ProgressView().tint(.white)
                            }
                            Text(strings.bi("重试撤销授权", "Retry Revocation"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                    .disabled(isUpdatingAutoReview)
                    .accessibilityIdentifier("settings_ai_auto_review_retry_revoke_button")
                }
                .padding(10)
                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ai_auto_review_revocation_banner")
                .padding(.bottom, 10)
            } else if let errorBanner = coordinator?.autoShotReviewErrorBanner, !errorBanner.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(errorBanner)
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        coordinator?.clearAutoShotReviewErrorBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiChrome())
                    .accessibilityLabel(strings.bi("关闭提示", "Dismiss Notice"))
                }
                .padding(.leading, 10)
                .padding(.trailing, 2)
                .padding(.vertical, 6)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .padding(.bottom, 10)
            }

            // Direct parent toggle: Auto 3-Line Shot Review (#11)
            HoyiGroupedRow(
                title: strings.bi("出杯后自动生成三行点评", "Auto 3-Line Shot Review"),
                subtitle: parentAutoReviewSubtitle,
                systemImage: "text.badge.checkmark"
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator?.isAutoShotReviewEnabled ?? false },
                        set: { wantsOn in
                            onToggleAutoReview(wantsOn)
                        }
                    )
                )
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(
                    coordinator == nil
                        || isUpdatingAutoReview
                        || isRevocationUnconfirmed
                        || (!(coordinator?.isAutoShotReviewEnabled ?? false) && isMissingApiKeyForReview)
                )
                .accessibilityLabel(strings.bi("出杯后自动生成三行点评", "Auto 3-Line Shot Review"))
                .accessibilityIdentifier("settings_ai_auto_review_toggle")
            }

            if isMissingApiKeyForReview && !isRevocationUnconfirmed {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.top, 2)
                        Text(strings.bi(
                            "尚未配置当前点评服务商的 API 密钥，填写后即可直接在此开启自动点评。",
                            "No API key is saved for the review provider yet. Add a key in Providers & Keys to enable automatic reviews."
                        ))
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Button(action: onOpenProviders) {
                        Text(strings.bi("前往配置供应商与密钥", "Open Providers & Keys"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("settings_ai_auto_review_missing_key_button")
                }
                .padding(10)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .padding(.top, 4)
                .padding(.bottom, 10)
            }

            HoyiHairlineDivider(insetLeading: 36)

            // Child toggle: Opt-in Keychain Grant v2 visual auto-review (#12)
            HoyiGroupedRow(
                title: strings.bi("自动点评附带无底关键帧", "Include Bottomless Frames in Auto Review"),
                subtitle: visualAutoReviewSubtitle,
                systemImage: "video.badge.waveform"
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator?.isVisualAutoShotReviewAuthorized ?? false },
                        set: { wantsOn in
                            if wantsOn {
                                onRequestEnableVisualAutoReview()
                            } else {
                                onDisableVisualAutoReview()
                            }
                        }
                    )
                )
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(
                    isUpdatingVisualAutoReview
                        || (!(coordinator?.isVisualAutoShotReviewAuthorized ?? false) && !canEnableVisualAutoReview)
                )
                .accessibilityLabel(strings.bi("自动点评附带无底关键帧", "Include Bottomless Frames in Auto Review"))
                .accessibilityIdentifier("ai_visual_auto_review_toggle")
            }
            .opacity((coordinator?.isAutoShotReviewEnabled ?? false) ? 1.0 : 0.65)
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Card 3: Deep Review & Bottomless Video (Single Source of Truth)

private struct AiSettingsDeepReviewVideoCard: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onSelectionFeedback: () -> Void
    let onOpenCameraHub: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var cameraStatusDotColor: Color {
        if store.isShotCameraCompanionActive {
            return store.shotCameraCompanionStatus.isRecording ? theme.alarm : theme.success
        }
        guard let cam = store.shotCaptureCoordinator else { return theme.muted }
        if cam.isRecording || cam.cameraPermissionDenied { return theme.alarm }
        switch cam.mode {
        case .off:
            return theme.muted
        case .local:
            return theme.success
        case .remoteCompanion:
            if cam.activeRemoteEndpointId == nil || cam.remoteCompanionActive == false {
                return theme.preheatAmber
            }
            return theme.success
        }
    }

    private var cameraStatusTitle: String {
        if store.isShotCameraCompanionActive {
            return store.shotCameraCompanionStatus.isRecording
                ? strings.bi("无底拍摄镜头：无线伴侣录制中", "Shot Camera: Companion Recording")
                : strings.bi("无底拍摄镜头：本机无线伴侣已就绪", "Shot Camera: Companion Ready")
        }
        guard let cam = store.shotCaptureCoordinator else {
            return strings.bi("无底拍摄镜头：未开启", "Shot Camera: Off")
        }
        if cam.cameraPermissionDenied {
            return strings.bi("无底拍摄镜头：未授予相机权限", "Shot Camera: Permission Needed")
        }
        if cam.isRecording {
            return strings.bi("无底拍摄镜头：正在录拍萃取", "Shot Camera: Recording Shot")
        }
        switch cam.mode {
        case .off:
            return strings.bi("无底拍摄镜头：未开启", "Shot Camera: Off")
        case .local:
            return store.runtimeMode == .mock
                ? strings.bi("无底拍摄镜头：模拟镜头已就绪", "Shot Camera: Demo Camera Ready")
                : strings.bi("无底拍摄镜头：本机 / USB-C 已就绪", "Shot Camera: Local / USB-C Ready")
        case .remoteCompanion:
            if let name = cam.activeRemoteDisplayName {
                if cam.remoteCompanionActive == false {
                    return strings.bi("无底拍摄镜头：\(name)（未进入待命）", "Shot Camera: \(name) (Standby Off)")
                }
                return strings.bi("无底拍摄镜头：\(name) 已就绪", "Shot Camera: \(name) Ready")
            }
            return strings.bi("无底拍摄镜头：无线伴侣未选择", "Shot Camera: Wireless Companion Unset")
        }
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("深度复盘与无底视频联动", "Deep Review & Bottomless Video"),
            footer: strings.bi(
                "此处是全应用唯一控制深度复盘附带画面的入口；镜头配对与录拍参数请在「设备 → 镜头」配置。",
                "Single place to control video frames in HOYI.AI deep reviews. Configure camera pairing and capture in Devices → Camera."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 0,
            titleAccessibilityIdentifier: "settings_ai_deep_review_section"
        ) {
            // Single source-of-truth deep review auto-attach toggle (#13, default ON)
            HoyiGroupedRow(
                title: strings.bi("深入复盘时自动附带无底关键帧", "Auto-Attach Bottomless Frames in Deep Review"),
                subtitle: strings.bi(
                    "点进本杯 HOYI.AI 深度复盘时自动预置 3×3 时间轴拼图，发送前可随时点 × 移除",
                    "Pre-stages a 3×3 timeline keyframe sheet in HOYI.AI deep review (removable via × before sending)"
                ),
                systemImage: "sparkles.rectangle.stack"
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { store.shotCaptureCoordinator?.autoAttachShotVideoInDeepReview ?? true },
                        set: { enabled in
                            onSelectionFeedback()
                            Task { await store.shotCaptureCoordinator?.setAutoAttachShotVideoInDeepReview(enabled) }
                        }
                    )
                )
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(store.shotCaptureCoordinator == nil)
                .accessibilityLabel(strings.bi("深入复盘时自动附带无底关键帧", "Auto-Attach Bottomless Frames in Deep Review"))
                .accessibilityIdentifier("ai_deep_review_auto_attach_video_toggle")
            }

            HoyiHairlineDivider(insetLeading: 36)

            // Live camera readiness row + direct jump to DeviceHub `.camera`
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(cameraStatusDotColor)
                    .frame(width: 8, height: 8)
                    .padding(.leading, 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(cameraStatusTitle)
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(strings.bi(
                        "设备中心管理镜头配对与录拍，AI 附带策略统一在本页管理",
                        "Device Hub manages camera capture; AI attachment stays here"
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                Button(action: onOpenCameraHub) {
                    Text(strings.bi("去配置镜头 →", "Camera Setup →"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .fixedSize()
                .accessibilityIdentifier("settings_ai_open_camera_hub_button")
            }
            .padding(.top, 8)
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Explicit Privacy Confirmation Dialog for Opt-In Visual Auto-Review (Keychain Grant v2)

private struct AiVisualAutoReviewPrivacyConfirmSheet: View {
    let providerName: String
    let modelId: String
    let endpointSummary: String
    let isUpdating: Bool
    let onConfirmEnable: () -> Void
    let onCancel: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "eye.trianglebadge.exclamationmark")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(strings.bi("开启自动点评附带无底画面？", "Include Bottomless Frames in Auto Review?"))
                                .hoyiTypography(.section, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            Text(strings.bi(
                                "开启「自动点评附带无底关键帧」后，每杯录制了无底视频的萃取结束后，将不经单次确认自动截取 1 张 3×3 关键帧拼图（已剥离 EXIF/位置信息）随曲线数据上传至当前点评服务商。",
                                "When enabled, shots with recorded video automatically extract an EXIF-stripped 3×3 keyframe sheet and upload it with curve telemetry to your active review provider without per-shot prompts."
                            ))
                            .hoyiTypography(.body)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.bi("当前授权绑定目标", "Bound Review Target"))
                            .hoyiTypography(.caption, weightOverride: 700)
                            .foregroundStyle(theme.muted)
                        Text("\(providerName) · \(modelId)")
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        if !endpointSummary.isEmpty {
                            Text(verbatim: endpointSummary)
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(theme.muted)
                                .lineLimit(2)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius)

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.success)
                            .padding(.top, 2)
                        Text(strings.bi(
                            "隐私自动重置保护：若你日后切换点评服务商、修改服务地址（Base URL）、更换 API 密钥或改用仅文本模型，该视觉上传授权会自动重置为关闭，绝不会静默向新地址传图。",
                            "Automatic reset protection: if you later switch the review provider, edit its Base URL, rotate its API key, or move to a text-only model, this permission automatically resets to Off so frames are never silently uploaded to a new endpoint."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)

                    VStack(spacing: 10) {
                        Button(action: onConfirmEnable) {
                            HStack(spacing: 6) {
                                if isUpdating {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(strings.bi("确认开启", "Confirm & Enable"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            }
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        .disabled(isUpdating)
                        .accessibilityIdentifier("ai_visual_auto_review_confirm_enable")

                        Button(role: .cancel, action: onCancel) {
                            Text(strings.bi("暂不开启", "Keep Off"))
                                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(isUpdating)
                        .accessibilityIdentifier("ai_visual_auto_review_confirm_cancel")
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .background(theme.page.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("取消", "Cancel"), action: onCancel)
                        .hoyiTouchTarget()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_visual_auto_review_confirm_dialog")
        .hoyiTypeBoundary()
    }
}
