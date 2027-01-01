import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Independent HOYI.AI settings section appended strictly at the bottom of `AppSettingsM1View`'s
/// LEFT column (immediately after `chartDisplayCard`), preserving 0pt displacement on all
/// existing Settings left/right column controls for zero UITest regression.
struct AiSettingsSectionCard: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var hapticTick: Int = 0
    @State private var showingVisualAutoReviewConfirm: Bool = false
    @State private var isUpdatingVisualAutoReview: Bool = false

    private var coordinator: AppAiCoordinator? {
        store.aiCoordinator
    }

    private var canEnableVisualAutoReview: Bool {
        guard let coordinator else { return false }
        return coordinator.isAutoShotReviewEnabled
            && !coordinator.isAutoShotReviewRevocationUnconfirmed
            && !coordinator.visualAutoShotReviewRevocationUnconfirmed
            && coordinator.effectiveShotReviewSupportsVision
    }

    private var visualAutoReviewSubtitle: String {
        guard let coordinator else {
            return strings.bi(
                "默认关闭；开启后将自动上传本杯无底关键帧拼图",
                "Off by default; uploads bottomless keyframe sheets automatically when enabled"
            )
        }
        if coordinator.visualAutoShotReviewRevocationUnconfirmed || coordinator.isAutoShotReviewRevocationUnconfirmed {
            return strings.bi(
                "撤销未确认，请先在上方重试撤销后再调整",
                "Revocation pending — retry revocation above before changing"
            )
        }
        if !coordinator.isAutoShotReviewEnabled {
            return strings.bi(
                "需先在「供应商与密钥」中开启自动单杯点评",
                "Enable Automatic Shot Review in Providers & Keys first"
            )
        }
        if !coordinator.effectiveShotReviewSupportsVision {
            return strings.bi(
                "当前快评模型（\(coordinator.effectiveShotReviewModelId)）不支持视觉",
                "Effective review model (\(coordinator.effectiveShotReviewModelId)) does not support vision"
            )
        }
        if coordinator.isVisualAutoShotReviewAuthorized {
            return strings.bi(
                "已授权：\(coordinator.effectiveShotReviewProfile.name)（切换服务商/地址/密钥后自动重置关闭）",
                "Authorized for \(coordinator.effectiveShotReviewProfile.name) (auto-resets if provider, base URL, or API key changes)"
            )
        }
        return strings.bi(
            "默认关闭；开启前需确认自动上传画面隐私提示",
            "Off by default; requires privacy confirmation before enabling"
        )
    }

    private var activeProfileSubtitle: String {
        guard let profile = store.aiActiveProfile else {
            return strings.bi("DeepSeek 官方 · deepseek-flash", "DeepSeek Official · deepseek-flash")
        }
        let proto = strings.bi(profile.protocolKind.displayNameZh, profile.protocolKind.displayNameEn)
        return "\(profile.name) · \(proto) · \(profile.modelId)"
    }

    private var autoShotReviewStatusText: String {
        guard let coordinator else {
            return strings.bi("已关闭", "Off")
        }
        if coordinator.isAutoShotReviewRevocationUnconfirmed {
            return strings.bi("待重试撤销", "Revocation Pending")
        }
        if coordinator.isAutoShotReviewEnabled {
            return strings.bi("已开启", "Enabled")
        }
        return strings.bi("已关闭", "Off")
    }

    private var autoShotReviewStatusColor: Color {
        guard let coordinator else { return theme.muted }
        if coordinator.isAutoShotReviewRevocationUnconfirmed {
            return theme.alarm
        }
        return coordinator.isAutoShotReviewEnabled ? theme.success : theme.muted
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("HOYI.AI 咖啡顾问", "HOYI.AI Coffee Advisor"),
            footer: strings.bi(
                "支持 DeepSeek、OpenAI 兼容、Claude 与 Gemini；仅提供分析建议与草稿，不直接修改数据或操控咖啡机。API 密钥仅保存在本机钥匙串，不随备份导出。",
                "Connects to DeepSeek, OpenAI-compatible, Claude, and Gemini. Suggestions and drafts only — never edits data directly or controls the machine. API keys stay in device Keychain and never enter backups."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 0,
            titleAccessibilityIdentifier: "settings_ai_section"
        ) {
            // Persistent alarm-red alert if automatic shot review revocation was unconfirmed
            if coordinator?.isAutoShotReviewRevocationUnconfirmed == true
                || coordinator?.visualAutoShotReviewRevocationUnconfirmed == true {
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
                    Button {
                        hapticTick &+= 1
                        store.openAiProviderManager()
                    } label: {
                        Text(strings.bi("前往重试撤销", "Open to Retry Revocation"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                }
                .padding(10)
                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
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

            HoyiGroupedRow(
                title: strings.bi("当前模型与服务商", "Active Provider & Model"),
                subtitle: activeProfileSubtitle,
                systemImage: "sparkles"
            ) {
                if store.isAiMockMode {
                    Text(strings.bi("模拟", "Demo"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14)))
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
                            hapticTick &+= 1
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

            HoyiGroupedRow(
                title: strings.bi("自动单杯点评", "Automatic Shot Review"),
                subtitle: strings.bi("出杯后生成 3 行实测曲线点评", "3-line measured-curve review after confirmed shots"),
                systemImage: "text.badge.checkmark"
            ) {
                Text(autoShotReviewStatusText)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(autoShotReviewStatusColor)
            }

            HoyiHairlineDivider(insetLeading: 36)

            // Opt-in Keychain Grant v2 visual auto-review toggle (default OFF, gated by explicit privacy confirmation)
            HoyiGroupedRow(
                title: strings.bi("自动三行快评附带无底画面", "Attach Shot Frames to Auto Review"),
                subtitle: visualAutoReviewSubtitle,
                systemImage: "video.badge.waveform"
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator?.isVisualAutoShotReviewAuthorized ?? false },
                        set: { wantsOn in
                            hapticTick &+= 1
                            if wantsOn {
                                showingVisualAutoReviewConfirm = true
                            } else {
                                Task { await setVisualAutoReviewDisabled() }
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
                .accessibilityLabel(strings.bi("自动三行快评附带无底画面", "Attach Shot Frames to Auto Review"))
                .accessibilityIdentifier("ai_visual_auto_review_toggle")
            }

            HoyiHairlineDivider(insetLeading: 36)

            // Deep review visual auto-staging toggle (default ON, user can always remove staged frames before send)
            HoyiGroupedRow(
                title: strings.bi("AI 深度复盘自动附带无底画面", "Auto-Attach Shot Video in Deep Review"),
                subtitle: strings.bi(
                    "进入单杯深度分析时自动预置无底关键帧拼图，发送前可随时移除",
                    "Stages bottomless keyframe contact sheet automatically when opening deep analysis (removable before sending)"
                ),
                systemImage: "sparkles.rectangle.stack"
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { store.shotCaptureCoordinator?.autoAttachShotVideoInDeepReview ?? true },
                        set: { enabled in
                            hapticTick &+= 1
                            Task { await store.shotCaptureCoordinator?.setAutoAttachShotVideoInDeepReview(enabled) }
                        }
                    )
                )
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(store.shotCaptureCoordinator == nil)
                .accessibilityLabel(strings.bi("AI 深度复盘自动附带无底画面", "Auto-Attach Shot Video in Deep Review"))
                .accessibilityIdentifier("ai_deep_review_auto_attach_video_toggle")
            }

            HoyiHairlineDivider(insetLeading: 36)

            VStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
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
                        hapticTick &+= 1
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
                        hapticTick &+= 1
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
            .hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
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
                            Text(strings.bi("自动上传无底萃取画面确认", "Confirm Automatic Shot-Frame Upload"))
                                .hoyiTypography(.section, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            Text(strings.bi(
                                "开启「自动三行快评附带无底画面」后，每杯萃取完成并录拍就绪时，系统将自动截取无底关键帧拼图（已剥离 EXIF/定位信息）随曲线数据上传至当前快评服务商，无需每杯再次确认。",
                                "When enabled, OpenHOYI will automatically extract an EXIF-stripped bottomless keyframe contact sheet after every recorded shot and upload it with curve telemetry to your active review provider without per-shot confirmation."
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
                            "隐私自动重置保护：若你日后切换快评服务商、修改服务地址（Base URL）、更换 API 密钥或改用纯文本模型，该视觉上传授权会自动重置为关闭，绝不会静默向新地址传图。",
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
                                Text(strings.bi("确认开启视觉快评", "Enable Visual Auto-Review"))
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
