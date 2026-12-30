import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Multi-provider AI profile manager & automatic 3-line shot review settings screen.
///
/// Flat SwiftUI hierarchy with `.hoyiTypeBoundary()` at every section boundary and `VStack`
/// for short profile lists (`<= 20`) to protect the 1 MB real-device stack and prevent iOS 26
/// theme-switch cell cache freezes.
struct AiProviderManagerView: View {
    private struct EditorRequest: Identifiable {
        let id = UUID()
        let existing: AiProviderProfile?
        let preset: AiProviderPreset?
    }

    @Bindable var coordinator: AppAiCoordinator
    var photoWallpaper: Bool = false
    var presentedInSheet: Bool = true
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var editorRequest: EditorRequest?
    @State private var pendingDeleteProfile: AiProviderProfile?
    @State private var pendingClearKeyProfile: AiProviderProfile?
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @State private var hapticTick: Int = 0

    var body: some View {
        Group {
            if presentedInSheet {
                NavigationStack {
                    managerScrollBody
                        .navigationTitle(strings.bi("模型与供应商管理", "Providers & Models"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(strings.bi("完成", "Done")) {
                                    closeSheet()
                                }
                                .hoyiTouchTarget()
                                .accessibilityIdentifier("ai_provider_manager_close")
                            }
                            ToolbarItem(placement: .primaryAction) {
                                Button {
                                    hapticTick &+= 1
                                    editorRequest = EditorRequest(existing: nil, preset: nil)
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 16, weight: .semibold))
                                        .hoyiTouchTarget()
                                }
                                .accessibilityLabel(strings.bi("添加自定义服务商", "Add Custom Provider"))
                                .accessibilityIdentifier("ai_provider_add_button")
                            }
                        }
                }
            } else {
                managerScrollBody
            }
        }
        .hoyiTypeBoundary()
        .hoyiHaptic(.selection, trigger: hapticTick)
        .sheet(item: $editorRequest) { req in
            AiProviderEditorSheet(
                coordinator: coordinator,
                existing: req.existing,
                preset: req.preset,
                photoWallpaper: photoWallpaper,
                onSaved: { saved in
                    feedbackIsError = false
                    feedbackMessage = strings.bi(
                        "已保存配置「\(saved.name)」",
                        "Saved provider \"\(saved.name)\""
                    )
                }
            )
        }
        .confirmationDialog(
            strings.bi("删除此服务商配置？", "Delete this provider profile?"),
            isPresented: Binding(
                get: { pendingDeleteProfile != nil },
                set: { if !$0 { pendingDeleteProfile = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeleteProfile {
                Button(strings.bi("删除配置与本机密钥", "Delete Profile & Local Key"), role: .destructive) {
                    Task { await deleteProfile(target) }
                }
            }
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingDeleteProfile = nil
            }
        } message: {
            if let target = pendingDeleteProfile {
                Text(strings.bi(
                    "将移除「\(target.name)」及其独立钥匙串槽位中的 API Key，不影响其他服务商的会话或授权。",
                    "Removes \"\(target.name)\" and its isolated Keychain key slot without affecting other providers."
                ))
            }
        }
        .confirmationDialog(
            strings.bi("清除本机已保存的 API Key？", "Clear saved API key on this device?"),
            isPresented: Binding(
                get: { pendingClearKeyProfile != nil },
                set: { if !$0 { pendingClearKeyProfile = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingClearKeyProfile {
                Button(strings.bi("清除密钥", "Clear API Key"), role: .destructive) {
                    Task { await clearApiKey(for: target) }
                }
            }
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingClearKeyProfile = nil
            }
        } message: {
            if let target = pendingClearKeyProfile {
                Text(strings.bi(
                    "仅清除「\(target.name)」的本机密钥并隔离其旧密文，默认配置槽将保留，其他服务商不受影响。",
                    "Clears only \"\(target.name)\"'s local key and isolates its prior encrypted slot. Other providers stay intact."
                ))
            }
        }
    }

    private var managerScrollBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if coordinator.isMockMode {
                    mockDemoNoticeBanner
                }

                if let feedbackMessage {
                    inlineFeedbackBanner(feedbackMessage, isError: feedbackIsError)
                }

                savedProfilesSection.hoyiTypeBoundary()

                presetsQuickAddSection.hoyiTypeBoundary()

                AiAutoShotReviewSettingsSection(
                    coordinator: coordinator,
                    photoWallpaper: photoWallpaper
                )
                .hoyiTypeBoundary()
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
        .background(theme.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_provider_manager_root")
    }

    private var mockDemoNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(strings.bi("Mock 离线四协议演示模式", "Mock Offline Four-Protocol Demo"))
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "当前可自由切换 DeepSeek、OpenAI 兼容、Claude 与 Gemini 演示配置并测试连接；全程 0 外网请求、0 费用，绝不触碰真实钥匙串。",
                    "Switch freely across DeepSeek, OpenAI-compatible, Claude, and Gemini demo profiles with zero network traffic, zero cost, and zero Live Keychain access."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
    }

    private func inlineFeedbackBanner(_ text: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isError ? theme.alarm : theme.success)
                .padding(.top, 2)
            Text(text)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                feedbackMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome)
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .hoyiSurface(isError ? .semanticAlarm : .card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private var savedProfilesSection: some View {
        HoyiGroupedSection(
            title: strings.bi("已保存的 AI 服务配置 (\(coordinator.profiles.count))", "Saved AI Profiles (\(coordinator.profiles.count))"),
            footer: strings.bi(
                "正常切换服务商或模型仅中断在途请求，不会清除已加密对话或自动单杯点评授权；仅当修改/删除某个配置的 API Key 或服务地址时，才单独隔离该配置的旧会话。",
                "Switching providers or models aborts in-flight requests while preserving encrypted chats and shot-review grants. Only editing or deleting a profile's key or endpoint isolates that profile."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            VStack(spacing: 10) {
                ForEach(coordinator.profiles, id: \.id) { profile in
                    let isActive = coordinator.activeProfile.id == profile.id
                    let hasKey = coordinator.hasApiKey(forProfileId: profile.id)
                    let testResult = coordinator.lastConnectionTestResult?.profileId == profile.id
                        ? coordinator.lastConnectionTestResult
                        : nil

                    AiProviderProfileRowCard(
                        profile: profile,
                        isActive: isActive,
                        isMockMode: coordinator.isMockMode,
                        hasSavedKey: hasKey,
                        isTestingConnection: coordinator.isTestingConnection,
                        connectionResult: testResult,
                        photoWallpaper: photoWallpaper,
                        onSelectActive: {
                            hapticTick &+= 1
                            Task { await coordinator.switchActiveProfile(id: profile.id) }
                        },
                        onSelectDeepSeekModel: { model in
                            hapticTick &+= 1
                            Task { await coordinator.switchActiveModel(profileId: profile.id, modelId: model.rawValue) }
                        },
                        onToggleDeepSeekDocMode: { mode in
                            hapticTick &+= 1
                            Task {
                                do {
                                    try await coordinator.setDocumentExtractionMode(mode, forProfileId: profile.id)
                                } catch {
                                    feedbackIsError = true
                                    feedbackMessage = strings.bi("切换文档提取方式失败，请重试。", "Failed to update document extraction mode.")
                                }
                            }
                        },
                        onTestConnection: {
                            hapticTick &+= 1
                            Task { _ = await coordinator.testConnection(for: profile) }
                        },
                        onEdit: {
                            editorRequest = EditorRequest(existing: profile, preset: nil)
                        },
                        onDeleteOrClearKey: {
                            if profile.isBuiltInDefault {
                                pendingClearKeyProfile = profile
                            } else {
                                pendingDeleteProfile = profile
                            }
                        }
                    )
                    .hoyiTypeBoundary()
                }
            }
        }
    }

    private var presetsQuickAddSection: some View {
        HoyiGroupedSection(
            title: strings.bi("快速添加预设服务商（10 项原生协议预设）", "Quick-Add Provider Presets (10 Native Presets)"),
            footer: strings.bi(
                "所有配置均使用纯 Swift 原生协议直连，零第三方 SDK、禁重定向、拒非局域网明文 HTTP 与云元数据地址；API Key 仅存于本机独立钥匙串，永不随备份导出。",
                "All presets connect via pure native protocols with zero third-party SDKs, no redirects, and strict endpoint checks. Keys stay isolated in device-only Keychain and are never backed up."
            ),
            photoWallpaper: photoWallpaper
        ) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 152), spacing: 8)],
                spacing: 8
            ) {
                ForEach(coordinator.presetCatalog, id: \.id) { preset in
                    Button {
                        hapticTick &+= 1
                        editorRequest = EditorRequest(existing: nil, preset: preset)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.name)
                                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(strings.bi(preset.protocolKind.displayNameZh, preset.protocolKind.displayNameEn))
                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
                    }
                    .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
                    .accessibilityIdentifier("ai_provider_preset_\(preset.id)")
                }
            }

            Button {
                hapticTick &+= 1
                editorRequest = EditorRequest(existing: nil, preset: nil)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text(strings.bi("新建自定义服务商配置", "Add Custom Provider Profile"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_provider_add_custom_button")
        }
    }

    private func deleteProfile(_ profile: AiProviderProfile) async {
        pendingDeleteProfile = nil
        do {
            try await coordinator.deleteProfile(id: profile.id)
            feedbackIsError = false
            feedbackMessage = strings.bi("已删除「\(profile.name)」", "Deleted \"\(profile.name)\"")
        } catch {
            feedbackIsError = true
            feedbackMessage = strings.bi("无法删除该服务商配置。", "Unable to delete this provider profile.")
        }
    }

    private func clearApiKey(for profile: AiProviderProfile) async {
        pendingClearKeyProfile = nil
        do {
            try await coordinator.deleteApiKey(forProfileId: profile.id)
            feedbackIsError = false
            feedbackMessage = strings.bi("已清除「\(profile.name)」的本机 API Key", "Cleared saved API key for \"\(profile.name)\"")
        } catch {
            feedbackIsError = true
            feedbackMessage = strings.bi("清除 API Key 失败，请重试。", "Failed to clear API key. Please try again.")
        }
    }

    private func closeSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}

// MARK: - Flat Provider Profile Row Card

private struct AiProviderProfileRowCard: View {
    let profile: AiProviderProfile
    let isActive: Bool
    let isMockMode: Bool
    let hasSavedKey: Bool
    let isTestingConnection: Bool
    let connectionResult: AiConnectionTestResult?
    let photoWallpaper: Bool
    let onSelectActive: () -> Void
    let onSelectDeepSeekModel: (AiDeepSeekModel) -> Void
    let onToggleDeepSeekDocMode: (AiDocumentExtractionMode) -> Void
    let onTestConnection: () -> Void
    let onEdit: () -> Void
    let onDeleteOrClearKey: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var capabilities: AiProviderCapabilities {
        profile.capabilities
    }

    private var keyStatusText: String {
        if isMockMode {
            return strings.bi("离线演示", "Offline demo")
        }
        if hasSavedKey {
            return strings.bi("已存密钥", "Key saved")
        }
        if profile.allowsEmptyApiKey {
            return strings.bi("局域网免密钥", "LAN keyless")
        }
        return strings.bi("未配置密钥", "Key required")
    }

    private var keyStatusColor: Color {
        if isMockMode || hasSavedKey {
            return theme.success
        }
        if profile.allowsEmptyApiKey {
            return theme.tokens.waterFlow.color
        }
        return theme.preheatAmber
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: Name + Active pill + Protocol badge
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        if isActive {
                            Text(strings.bi("当前启用", "Active"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.onPrimary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(theme.primary))
                        }
                    }

                    HStack(spacing: 6) {
                        Text(strings.bi(profile.protocolKind.displayNameZh, profile.protocolKind.displayNameEn))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.pressure)
                        Text("·")
                            .foregroundStyle(theme.muted)
                        Text(profile.modelId)
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Circle()
                        .fill(keyStatusColor)
                        .frame(width: 7, height: 7)
                    Text(keyStatusText)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(keyStatusColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(keyStatusColor.opacity(theme.isDark ? 0.18 : 0.11)))
            }

            // Endpoint summary
            Text(endpointDisplaySummary)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .lineLimit(1)

            // Capability badges
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    capabilityBadge(
                        capabilities.supportsVision
                            ? strings.bi("支持视觉", "Vision")
                            : strings.bi("纯文本", "Text Only"),
                        tint: capabilities.supportsVision ? theme.tokens.waterFlow.color : theme.muted
                    )
                    if capabilities.supportsReasoningEffort {
                        capabilityBadge(strings.bi("深度思考", "Reasoning"), tint: theme.pressure)
                    }
                    if capabilities.supportsWebSearch {
                        capabilityBadge(strings.bi("联网搜索", "Web Search"), tint: theme.success)
                    }
                    capabilityBadge(
                        profile.effectiveDocumentExtractionMode == .deepSeekCloudOcr
                            ? strings.bi("DeepSeek 云端 OCR", "DeepSeek Cloud OCR")
                            : strings.bi("本机离线文档提取", "On-Device Offline Docs"),
                        tint: profile.effectiveDocumentExtractionMode == .deepSeekCloudOcr
                            ? theme.preheatAmber
                            : theme.success
                    )
                    if profile.allowLocalNetworkHTTP {
                        capabilityBadge(strings.bi("局域网 HTTP", "LAN HTTP"), tint: theme.preheatAmber)
                    }
                }
            }

            // Built-in DeepSeek quick model & extraction track selector
            if profile.protocolKind == .deepseekOfficial {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(AiDeepSeekModel.allCases, id: \.rawValue) { model in
                            let selected = profile.modelId == model.rawValue
                            Button {
                                onSelectDeepSeekModel(model)
                            } label: {
                                Text(model == .flash
                                    ? strings.bi("Flash · 支持图", "Flash · Vision")
                                    : strings.bi("V4 Pro · 纯文本", "V4 Pro · Text"))
                                    .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(selected ? .hoyiPrimary(shape: .rounded(10)) : .hoyiSubtle(shape: .rounded(10)))
                            .accessibilityIdentifier("ai_deepseek_model_\(model.rawValue)")
                        }
                    }

                    HStack(spacing: 8) {
                        let cloudSelected = profile.effectiveDocumentExtractionMode == .deepSeekCloudOcr
                        Button {
                            onToggleDeepSeekDocMode(.deepSeekCloudOcr)
                        } label: {
                            Text(strings.bi("文档：云端 OCR（按页确认）", "Docs: Cloud OCR"))
                                .hoyiTypography(.caption, weightOverride: cloudSelected ? 700 : 500, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(cloudSelected ? .hoyiTinted(shape: .rounded(10)) : .hoyiSubtle(shape: .rounded(10)))

                        Button {
                            onToggleDeepSeekDocMode(.localOffline)
                        } label: {
                            Text(strings.bi("文档：本机离线（免费）", "Docs: Local Offline"))
                                .hoyiTypography(.caption, weightOverride: !cloudSelected ? 700 : 500, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(!cloudSelected ? .hoyiTinted(shape: .rounded(10)) : .hoyiSubtle(shape: .rounded(10)))
                    }
                }
            }

            // Inline connection test feedback
            if let connectionResult {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: connectionResult.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(connectionResult.succeeded ? theme.success : theme.alarm)
                        .padding(.top, 1)
                    Text(connectionResult.message)
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(connectionResult.succeeded ? .innerCell : .semanticAlarm, cornerRadius: 10, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("ai_provider_test_result_\(profile.id)")
            }

            // Action row (all >= 48x48pt)
            HStack(spacing: 8) {
                if !isActive {
                    Button(action: onSelectActive) {
                        Text(strings.bi("设为当前", "Use Active"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(10)))
                    .accessibilityIdentifier("ai_provider_select_\(profile.id)")
                }

                Button(action: onTestConnection) {
                    HStack(spacing: 4) {
                        if isTestingConnection {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "network")
                                .font(.system(size: 12, weight: .medium))
                        }
                        Text(strings.bi("测试连接", "Test"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(10)))
                .disabled(isTestingConnection)
                .accessibilityIdentifier("ai_provider_test_\(profile.id)")

                Button(action: onEdit) {
                    Text(strings.bi("编辑", "Edit"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(10)))
                .accessibilityIdentifier("ai_provider_edit_\(profile.id)")

                Spacer(minLength: 0)

                if !profile.isBuiltInDefault || (hasSavedKey && !isMockMode) {
                    Button(action: onDeleteOrClearKey) {
                        Image(systemName: profile.isBuiltInDefault ? "key.slash" : "trash")
                            .font(.system(size: 14, weight: .medium))
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(10)))
                    .accessibilityLabel(profile.isBuiltInDefault
                        ? strings.bi("清除已存密钥", "Clear Saved Key")
                        : strings.bi("删除配置", "Delete Profile"))
                    .accessibilityIdentifier("ai_provider_delete_\(profile.id)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(isActive ? .selectedCard : .innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_provider_row_\(profile.id)")
    }

    private var endpointDisplaySummary: String {
        switch profile.protocolKind {
        case .deepseekOfficial:
            return strings.bi("官方固定 HTTPS 端点（不可编辑）", "Official fixed HTTPS endpoints (non-editable)")
        case .openAICompatible, .anthropicNative, .geminiNative:
            return profile.effectiveBaseURL ?? profile.protocolKind.defaultBaseURL ?? "https://"
        }
    }

    private func capabilityBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule(style: .continuous).fill(tint.opacity(theme.isDark ? 0.18 : 0.11)))
    }
}

// MARK: - Independent Automatic 3-Line Shot Review Section

private struct AiAutoShotReviewSettingsSection: View {
    @Bindable var coordinator: AppAiCoordinator
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var isUpdating: Bool = false
    @State private var hapticTick: Int = 0

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("自动单杯点评（默认关闭）", "Automatic 3-Line Shot Review (Off by Default)"),
            footer: strings.bi(
                "仅在完整确认出杯且采样落盘后触发一次无工具单杯点评，只发送抽稀至 96 点以内的实测曲线（压力、流速、水量、水温与可选秤液重），绝不上传豆名、粉重、研磨度、曲线名或个人笔记；网络异常或中断后不自动重发。",
                "Runs once after a confirmed completed shot with measured telemetry only (up to 96 thinned points). Never uploads bean names, dose, grind, curve names, or personal notes, and never auto-retries."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            // Persistent alarm-red banner when dual revocation is unconfirmed (NEVER Toast!)
            if coordinator.isAutoShotReviewRevocationUnconfirmed {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(theme.alarm)
                            .padding(.top, 1)
                        Text(coordinator.effectiveAutoShotReviewBanner ?? strings.bi(
                            ShotReviewPreferences.revocationWarningZh,
                            ShotReviewPreferences.revocationWarningEn
                        ))
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        hapticTick &+= 1
                        Task { await retryRevocation() }
                    } label: {
                        HStack(spacing: 6) {
                            if isUpdating {
                                ProgressView().tint(.white)
                            }
                            Text(strings.bi("重试撤销授权", "Retry Revocation"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                    .disabled(isUpdating)
                    .accessibilityIdentifier("ai_auto_review_retry_revoke_button")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("ai_auto_review_revocation_banner")
            } else if let errorBanner = coordinator.autoShotReviewErrorBanner {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.alarm)
                        .padding(.top, 2)
                    Text(errorBanner)
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        coordinator.clearAutoShotReviewErrorBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiChrome)
                }
                .padding(10)
                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
            }

            HoyiGroupedRow(
                title: strings.bi("开启自动单杯点评", "Enable Automatic Shot Review"),
                subtitle: strings.bi(
                    "出杯后生成 3 行结构化点评（亮点 / 偏差 / 下一杯建议）",
                    "Generates a 3-line review (Highlight / Deviation / Next Cup) after each confirmed shot"
                ),
                systemImage: "text.badge.checkmark"
            ) {
                Toggle("", isOn: Binding(
                    get: { coordinator.isAutoShotReviewEnabled },
                    set: { enabled in
                        hapticTick &+= 1
                        Task { await setAutoReviewEnabled(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(isUpdating || coordinator.isAutoShotReviewRevocationUnconfirmed)
                .accessibilityLabel(strings.bi("开启自动单杯点评", "Enable Automatic Shot Review"))
                .accessibilityIdentifier("ai_auto_review_toggle")
            }

            HoyiHairlineDivider(insetLeading: 36)

            HoyiGroupedRow(
                title: strings.bi("点评使用的服务商", "Review Provider Profile"),
                subtitle: reviewProfileSubtitle,
                systemImage: "cpu"
            ) {
                Picker(
                    strings.bi("点评使用的服务商", "Review Provider Profile"),
                    selection: Binding<String>(
                        get: { coordinator.shotReviewProfileId ?? "__active__" },
                        set: { selection in
                            hapticTick &+= 1
                            let nextId: String? = (selection == "__active__") ? nil : selection
                            Task { await updateReviewProfile(nextId) }
                        }
                    )
                ) {
                    Text(strings.bi("跟随当前对话配置", "Follow Active Chat")).tag("__active__")
                    ForEach(coordinator.profiles, id: \.id) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(theme.accent)
                .disabled(isUpdating || coordinator.isAutoShotReviewRevocationUnconfirmed)
                .accessibilityIdentifier("ai_auto_review_profile_picker")
            }
        }
        .hoyiHaptic(.softImpact, trigger: hapticTick)
    }

    private var reviewProfileSubtitle: String {
        let effective = coordinator.effectiveShotReviewProfile
        let model = AiModelPolicy.effectiveShotReviewModelId(for: effective)
        if effective.protocolKind == .deepseekOfficial {
            return strings.bi(
                "当前生效：\(effective.name)（自动使用 \(model)）",
                "Effective: \(effective.name) (auto-uses \(model))"
            )
        }
        return strings.bi(
            "当前生效：\(effective.name) · \(model)",
            "Effective: \(effective.name) · \(model)"
        )
    }

    private func setAutoReviewEnabled(_ enabled: Bool) async {
        isUpdating = true
        defer { isUpdating = false }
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

    private func updateReviewProfile(_ id: String?) async {
        isUpdating = true
        defer { isUpdating = false }
        let wasEnabled = coordinator.isAutoShotReviewEnabled
        do {
            try await coordinator.setShotReviewProfile(id: id)
            if wasEnabled && !coordinator.isMockMode {
                try await coordinator.enableAutoShotReview(forProfileId: coordinator.effectiveShotReviewProfile.id)
            }
        } catch {
            // Banner state is already synchronized inside AppAiCoordinator.
        }
    }

    private func retryRevocation() async {
        isUpdating = true
        defer { isUpdating = false }
        do {
            try await coordinator.retryAutoShotReviewRevocation()
        } catch {
            // Alarm-red banner stays latched until revocation succeeds across both stores.
        }
    }
}

// MARK: - Flat Provider Profile Editor Sheet (Write-Only SecureField + Endpoint Policy)

struct AiProviderEditorSheet: View {
    @Bindable var coordinator: AppAiCoordinator
    let existing: AiProviderProfile?
    let preset: AiProviderPreset?
    var photoWallpaper: Bool = false
    var onSaved: ((AiProviderProfile) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var profileId: String
    @State private var isBuiltInDefault: Bool
    @State private var name: String
    @State private var protocolKind: AiProviderProtocol
    @State private var baseURL: String
    @State private var modelId: String
    @State private var supportsVision: Bool
    @State private var supportsReasoningEffort: Bool
    @State private var allowLocalNetworkHTTP: Bool
    @State private var contextWindowTokens: Int
    @State private var documentExtractionMode: AiDocumentExtractionMode

    // Write-only API key input: NEVER populated from Keychain, wiped on disappear & background!
    @State private var apiKeyInput: String = ""
    @State private var pasteFeedback: String?
    @State private var saveErrorMessage: String?
    @State private var isSaving: Bool = false
    @State private var confirmClearSavedKey: Bool = false

    private static let contextWindowChoices: [Int] = [32_768, 65_536, 128_000, 200_000, 262_144]

    init(
        coordinator: AppAiCoordinator,
        existing: AiProviderProfile? = nil,
        preset: AiProviderPreset? = nil,
        photoWallpaper: Bool = false,
        onSaved: ((AiProviderProfile) -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.existing = existing
        self.preset = preset
        self.photoWallpaper = photoWallpaper
        self.onSaved = onSaved

        if let existing {
            _profileId = State(initialValue: existing.id)
            _isBuiltInDefault = State(initialValue: existing.isBuiltInDefault)
            _name = State(initialValue: existing.name)
            _protocolKind = State(initialValue: existing.protocolKind)
            _baseURL = State(initialValue: existing.effectiveBaseURL ?? existing.protocolKind.defaultBaseURL ?? "")
            _modelId = State(initialValue: existing.modelId)
            _supportsVision = State(initialValue: existing.supportsVision)
            _supportsReasoningEffort = State(initialValue: existing.supportsReasoningEffort)
            _allowLocalNetworkHTTP = State(initialValue: existing.allowLocalNetworkHTTP)
            _contextWindowTokens = State(initialValue: existing.contextWindowTokens)
            _documentExtractionMode = State(initialValue: existing.effectiveDocumentExtractionMode)
        } else if let preset {
            let generatedId = "p-\(preset.id.prefix(18))-\(UUID().uuidString.prefix(6).lowercased())"
            _profileId = State(initialValue: generatedId)
            _isBuiltInDefault = State(initialValue: false)
            _name = State(initialValue: preset.name)
            _protocolKind = State(initialValue: preset.protocolKind)
            _baseURL = State(initialValue: preset.defaultBaseURL ?? "")
            _modelId = State(initialValue: preset.defaultModelId)
            _supportsVision = State(initialValue: preset.supportsVision)
            _supportsReasoningEffort = State(initialValue: preset.supportsReasoningEffort)
            _allowLocalNetworkHTTP = State(initialValue: preset.allowLocalNetworkHTTP)
            _contextWindowTokens = State(initialValue: preset.contextWindowTokens)
            _documentExtractionMode = State(initialValue: preset.documentExtractionMode)
        } else {
            _profileId = State(initialValue: "p-custom-\(UUID().uuidString.prefix(8).lowercased())")
            _isBuiltInDefault = State(initialValue: false)
            _name = State(initialValue: "")
            _protocolKind = State(initialValue: .openAICompatible)
            _baseURL = State(initialValue: AiProviderProtocol.openAICompatible.defaultBaseURL ?? "https://api.openai.com/v1")
            _modelId = State(initialValue: "gpt-4.1")
            _supportsVision = State(initialValue: true)
            _supportsReasoningEffort = State(initialValue: true)
            _allowLocalNetworkHTTP = State(initialValue: false)
            _contextWindowTokens = State(initialValue: 128_000)
            _documentExtractionMode = State(initialValue: .localOffline)
        }
    }

    private var hasExistingKey: Bool {
        existing != nil && coordinator.hasApiKey(forProfileId: profileId)
    }

    private var draftProfile: AiProviderProfile {
        AiProviderProfile(
            id: profileId,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            protocolKind: isBuiltInDefault ? .deepseekOfficial : protocolKind,
            baseURL: protocolKind == .deepseekOfficial ? nil : baseURL,
            modelId: modelId.trimmingCharacters(in: .whitespacesAndNewlines),
            supportsVision: protocolKind == .deepseekOfficial
                ? AiModelPolicy.supportsVision(deepSeekModelId: modelId)
                : supportsVision,
            supportsReasoningEffort: protocolKind == .deepseekOfficial ? true : supportsReasoningEffort,
            allowLocalNetworkHTTP: protocolKind == .openAICompatible ? allowLocalNetworkHTTP : false,
            contextWindowTokens: protocolKind == .deepseekOfficial ? AiContextPolicy.workingWindowTokens : contextWindowTokens,
            documentExtractionMode: protocolKind == .deepseekOfficial ? documentExtractionMode : .localOffline,
            isBuiltInDefault: isBuiltInDefault
        )
    }

    private var inlineValidationError: String? {
        if let profileErr = coordinator.validateProfileDraft(draftProfile) {
            return profileErr
        }
        let trimmedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty && !AiKeyCodec.isValid(trimmedKey) {
            return strings.bi(
                "API Key 格式无效：需为 8 至 512 位可见 ASCII 字符，不能包含空格或换行。",
                "Invalid API key: must be 8–512 printable ASCII characters without spaces or newlines."
            )
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let saveErrorMessage {
                        editorAlertBanner(saveErrorMessage, isAlarm: true)
                    } else if let validationErr = inlineValidationError, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        editorAlertBanner(validationErr, isAlarm: false)
                    }

                    identityAndProtocolSection.hoyiTypeBoundary()
                    endpointAndModelSection.hoyiTypeBoundary()
                    capabilitiesSection.hoyiTypeBoundary()
                    apiKeySection.hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(theme.page)
            .navigationTitle(
                existing == nil
                    ? strings.bi("添加服务商配置", "Add Provider Profile")
                    : strings.bi("编辑服务商配置", "Edit Provider Profile")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("取消", "Cancel")) {
                        wipeSecretDraft()
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings.bi("保存", "Save")) {
                        Task { await commitSave() }
                    }
                    .disabled(isSaving || inlineValidationError != nil)
                    .hoyiTouchTarget()
                    .accessibilityIdentifier("ai_provider_editor_save_button")
                }
            }
            .onDisappear {
                wipeSecretDraft()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    wipeSecretDraft()
                }
            }
            .confirmationDialog(
                strings.bi("清除已保存的 API Key？", "Clear saved API key?"),
                isPresented: $confirmClearSavedKey,
                titleVisibility: .visible
            ) {
                Button(strings.bi("清除密钥", "Clear API Key"), role: .destructive) {
                    Task { await deleteExistingKey() }
                }
                Button(strings.bi("取消", "Cancel"), role: .cancel) {}
            }
        }
        .hoyiTypeBoundary()
    }

    private var identityAndProtocolSection: some View {
        HoyiGroupedSection(
            title: strings.bi("名称与原生协议", "Profile Name & Native Protocol"),
            photoWallpaper: photoWallpaper
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("配置名称", "Profile Name"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField(strings.bi("例如：我的 Claude 顾问", "e.g. My Claude Advisor"), text: $name)
                    .textFieldStyle(.plain)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                    .accessibilityIdentifier("ai_provider_editor_name_field")
            }

            if isBuiltInDefault {
                HoyiGroupedRow(
                    title: strings.bi("协议类型", "Protocol"),
                    subtitle: strings.bi("默认内置 DeepSeek 官方配置不可更改协议", "Built-in DeepSeek Official protocol is fixed"),
                    systemImage: "lock.shield"
                ) {
                    Text(strings.bi(AiProviderProtocol.deepseekOfficial.displayNameZh, AiProviderProtocol.deepseekOfficial.displayNameEn))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.pressure)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("原生协议", "Wire Protocol"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Picker(strings.bi("原生协议", "Wire Protocol"), selection: $protocolKind) {
                        ForEach(AiProviderProtocol.allCases, id: \.self) { proto in
                            Text(strings.bi(proto.displayNameZh, proto.displayNameEn)).tag(proto)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.horizontal, 12)
                    .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                    .onChange(of: protocolKind) { _, next in
                        applyProtocolDefaults(next)
                    }
                    .accessibilityIdentifier("ai_provider_editor_protocol_picker")
                }
            }
        }
    }

    private var endpointAndModelSection: some View {
        HoyiGroupedSection(
            title: strings.bi("服务端点与模型", "Endpoint & Model"),
            photoWallpaper: photoWallpaper
        ) {
            if protocolKind == .deepseekOfficial {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "DeepSeek 官方协议固定直连 4 个官方 HTTPS 端点，不允许自定义地址，防止重定向与凭据泄漏。",
                        "DeepSeek Official uses 4 hardcoded official HTTPS endpoints to prevent redirection and credential leakage."
                    )
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("DeepSeek 官方模型", "DeepSeek Official Model"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Picker(strings.bi("模型", "Model"), selection: $modelId) {
                        Text(strings.bi("DeepSeek Flash（支持图片）", "DeepSeek Flash (Vision)")).tag(AiDeepSeekModel.flash.rawValue)
                        Text(strings.bi("DeepSeek V4 Pro（纯文本）", "DeepSeek V4 Pro (Text)")).tag(AiDeepSeekModel.v4Pro.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 48)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("服务地址（Base URL）", "Base URL"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField(protocolKind.defaultBaseURL ?? "https://", text: $baseURL)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                        .accessibilityIdentifier("ai_provider_editor_baseurl_field")
                }

                // Opt-in LAN HTTP toggle strictly visible ONLY for OpenAI-compatible protocol!
                if protocolKind == .openAICompatible {
                    HoyiHairlineDivider()
                    HoyiGroupedRow(
                        title: strings.bi("允许局域网 HTTP（Ollama/LM Studio）", "Allow Local Network HTTP (Ollama/LM Studio)"),
                        subtitle: strings.bi(
                            "仅放行本机回环、私网 IP（10/172.16/192.168）与 .local；公网明文 HTTP 与云元数据地址始终拦截，局域网可留空密钥。",
                            "Allows loopback, RFC1918 LAN IPs, and .local only. Public HTTP and metadata IPs stay blocked; API key may be left empty on LAN."
                        ),
                        systemImage: "wifi"
                    ) {
                        Toggle("", isOn: $allowLocalNetworkHTTP)
                            .labelsHidden()
                            .tint(theme.switchOn)
                            .accessibilityIdentifier("ai_provider_editor_lan_http_toggle")
                    }
                }

                // Gemini header-only privacy notice
                if protocolKind == .geminiNative {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.success)
                            .padding(.top, 2)
                        Text(strings.bi(
                            "隐私保护：Gemini API Key 严格仅通过 x-goog-api-key 请求头发送，绝不拼接进 URL 查询参数，避免代理或日志泄漏。",
                            "Privacy guarantee: Gemini API keys are sent strictly via the x-goog-api-key HTTP header and never placed in URL query strings."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
                    .accessibilityIdentifier("ai_provider_gemini_privacy_notice")
                }

                HoyiHairlineDivider()

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("模型名称（Model ID）", "Model ID"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField(modelPlaceholder(for: protocolKind), text: $modelId)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                        .accessibilityIdentifier("ai_provider_editor_model_field")
                }
            }
        }
    }

    private var capabilitiesSection: some View {
        HoyiGroupedSection(
            title: strings.bi("能力与文档提取轨道", "Capabilities & Document Extraction"),
            photoWallpaper: photoWallpaper,
            spacing: 0
        ) {
            if protocolKind == .deepseekOfficial {
                HoyiGroupedRow(
                    title: strings.bi("PDF / DOCX / PPTX 文档提取方式", "Document Text Extraction Track"),
                    subtitle: strings.bi(
                        "云端 OCR 按页计费且发送前须显式确认；本机离线提取 0 费用、不联网。",
                        "Cloud OCR bills per page after explicit confirmation; on-device extraction is free and offline."
                    ),
                    systemImage: "doc.text.viewfinder"
                ) {
                    Picker("", selection: $documentExtractionMode) {
                        Text(strings.bi("云端 OCR", "Cloud OCR")).tag(AiDocumentExtractionMode.deepSeekCloudOcr)
                        Text(strings.bi("本机离线", "Local Offline")).tag(AiDocumentExtractionMode.localOffline)
                    }
                    .pickerStyle(.menu)
                    .tint(theme.accent)
                }
            } else {
                HoyiGroupedRow(
                    title: strings.bi("模型支持图片视觉", "Model Supports Vision"),
                    subtitle: strings.bi(
                        "关闭后将阻止发送图片附件，绝不静默切换其他模型。",
                        "When off, image attachments are blocked without silent model fallback."
                    ),
                    systemImage: "photo.badge.checkmark"
                ) {
                    Toggle("", isOn: $supportsVision)
                        .labelsHidden()
                        .tint(theme.switchOn)
                        .accessibilityIdentifier("ai_provider_editor_vision_toggle")
                }

                HoyiHairlineDivider(insetLeading: 36)

                HoyiGroupedRow(
                    title: strings.bi("支持深度思考 / 推理强度", "Supports Reasoning Effort"),
                    systemImage: "brain"
                ) {
                    Toggle("", isOn: $supportsReasoningEffort)
                        .labelsHidden()
                        .tint(theme.switchOn)
                }

                HoyiHairlineDivider(insetLeading: 36)

                HoyiGroupedRow(
                    title: strings.bi("上下文窗口上限", "Context Window"),
                    subtitle: strings.bi("到达压缩阈值时自动执行单次无工具摘要压缩", "Triggers lossless summary compaction near threshold"),
                    systemImage: "rectangle.compress.vertical"
                ) {
                    Picker("", selection: $contextWindowTokens) {
                        ForEach(Self.contextWindowChoices, id: \.self) { cap in
                            Text("\(cap / 1_000)k").tag(cap)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(theme.accent)
                }

                HoyiHairlineDivider(insetLeading: 36)

                HoyiInlineFooterNote(
                    text: strings.bi(
                        "非 DeepSeek 协议自动使用本机免费离线提取处理 PDF / DOCX / PPTX，且隐藏 DeepSeek 专属联网搜索工具（保留全部 15 个本地只读与提案工具）。",
                        "Non-DeepSeek profiles use zero-cost on-device offline document extraction and expose the 15 local read-only and draft-proposal tools."
                    )
                )
                .padding(.top, 10)
            }
        }
    }

    private var apiKeySection: some View {
        HoyiGroupedSection(
            title: strings.bi("API Key（只写安全输入）", "API Key (Write-Only Secure Input)"),
            footer: strings.bi(
                "出于安全考虑，已保存的密钥永不回显；离开本页或切到后台时输入框将立即清零。修改或清除密钥会轮换该配置的独立密钥纪元，仅隔离该配置旧会话。",
                "Saved keys are never echoed back. This field clears automatically when leaving or backgrounding the app."
            ),
            photoWallpaper: photoWallpaper
        ) {
            HStack(spacing: 8) {
                Circle()
                    .fill(hasExistingKey ? theme.success : (draftProfile.allowsEmptyApiKey ? theme.tokens.waterFlow.color : theme.preheatAmber))
                    .frame(width: 8, height: 8)
                Text(keySectionStatusLabel)
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 0)
            }

            SecureField(
                hasExistingKey
                    ? strings.bi("输入新密钥以替换（留空保持当前密钥）", "Enter new key to replace (leave empty to keep)")
                    : (draftProfile.allowsEmptyApiKey
                        ? strings.bi("局域网服务可留空，或输入密钥", "Optional for LAN HTTP, or enter key")
                        : strings.bi("输入或粘贴 API Key（8–512 可见 ASCII）", "Enter or paste API key (8–512 ASCII)")),
                text: $apiKeyInput
            )
            .textContentType(nil)
            .autocorrectionDisabled(true)
            .textInputAutocapitalization(.never)
            .hoyiTypography(.body)
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
            .accessibilityIdentifier("ai_provider_editor_apikey_field")

            HStack(spacing: 8) {
                Button {
                    pasteApiKeyFromClipboard()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13, weight: .medium))
                        Text(strings.bi("从剪贴板粘贴", "Paste from Clipboard"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(10)))
                .accessibilityIdentifier("ai_provider_editor_paste_key_button")

                if !apiKeyInput.isEmpty {
                    Button {
                        wipeSecretDraft()
                    } label: {
                        Text(strings.bi("清空输入", "Clear Input"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(10)))
                }

                Spacer(minLength: 0)

                if hasExistingKey && !coordinator.isMockMode {
                    Button {
                        confirmClearSavedKey = true
                    } label: {
                        Text(strings.bi("删除已存密钥", "Delete Saved Key"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(10)))
                }
            }

            if let pasteFeedback {
                Text(pasteFeedback)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private var keySectionStatusLabel: String {
        if coordinator.isMockMode {
            return strings.bi("Mock 离线演示模式：无需真实 API Key（输入内容仅存内存演示仓）", "Mock offline mode: no real key needed (stored in memory only)")
        }
        if hasExistingKey {
            return strings.bi("本机独立钥匙串已存密钥（不可回显）", "Key stored in isolated device Keychain (write-only)")
        }
        if draftProfile.allowsEmptyApiKey {
            return strings.bi("当前允许局域网免密钥直连", "Keyless LAN HTTP enabled")
        }
        return strings.bi("尚未保存密钥", "No key saved yet")
    }

    private func editorAlertBanner(_ text: String, isAlarm: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isAlarm ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isAlarm ? theme.alarm : theme.preheatAmber)
                .padding(.top, 2)
            Text(text)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(isAlarm ? .semanticAlarm : .semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func modelPlaceholder(for proto: AiProviderProtocol) -> String {
        switch proto {
        case .deepseekOfficial: return AiDeepSeekModel.flash.rawValue
        case .openAICompatible: return "gpt-4.1"
        case .anthropicNative: return "claude-sonnet-4-20250514"
        case .geminiNative: return "gemini-2.5-flash"
        }
    }

    private func applyProtocolDefaults(_ next: AiProviderProtocol) {
        switch next {
        case .deepseekOfficial:
            baseURL = ""
            allowLocalNetworkHTTP = false
            if !AiModelPolicy.isValidDeepSeekModelId(modelId) {
                modelId = AiDeepSeekModel.flash.rawValue
            }
            supportsVision = AiModelPolicy.supportsVision(deepSeekModelId: modelId)
            supportsReasoningEffort = true
            contextWindowTokens = AiContextPolicy.workingWindowTokens
            documentExtractionMode = .deepSeekCloudOcr
        case .openAICompatible:
            if baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                baseURL = next.defaultBaseURL ?? "https://api.openai.com/v1"
            }
            documentExtractionMode = .localOffline
        case .anthropicNative:
            allowLocalNetworkHTTP = false
            if baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || baseURL.contains("openai")
                || baseURL.contains("googleapis") {
                baseURL = next.defaultBaseURL ?? "https://api.anthropic.com"
            }
            if modelId.isEmpty || modelId.hasPrefix("deepseek-") || modelId.hasPrefix("gpt-") || modelId.hasPrefix("gemini-") {
                modelId = "claude-sonnet-4-20250514"
            }
            documentExtractionMode = .localOffline
        case .geminiNative:
            allowLocalNetworkHTTP = false
            if baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || baseURL.contains("openai")
                || baseURL.contains("anthropic") {
                baseURL = next.defaultBaseURL ?? "https://generativelanguage.googleapis.com"
            }
            if modelId.isEmpty || modelId.hasPrefix("deepseek-") || modelId.hasPrefix("gpt-") || modelId.hasPrefix("claude-") {
                modelId = "gemini-2.5-flash"
            }
            documentExtractionMode = .localOffline
        }
    }

    private func pasteApiKeyFromClipboard() {
        #if canImport(UIKit)
        guard let raw = UIPasteboard.general.string else {
            pasteFeedback = strings.bi("剪贴板中没有可用文本。", "No text found on clipboard.")
            return
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            pasteFeedback = strings.bi("剪贴板内容为空。", "Clipboard is empty.")
            return
        }
        apiKeyInput = cleaned
        pasteFeedback = AiKeyCodec.isValid(cleaned)
            ? strings.bi("已从剪贴板填入密钥（点击保存生效）。", "Pasted key from clipboard (tap Save to apply).")
            : strings.bi("已粘贴内容，但格式不符合 8–512 位可见 ASCII 要求。", "Pasted text does not match 8–512 printable ASCII format.")
        #endif
    }

    private func wipeSecretDraft() {
        apiKeyInput = ""
        pasteFeedback = nil
    }

    private func commitSave() async {
        saveErrorMessage = nil
        if let err = inlineValidationError {
            saveErrorMessage = err
            return
        }
        let trimmedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyToWrite: String? = trimmedKey.isEmpty ? nil : trimmedKey

        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await coordinator.upsertProfile(draftProfile, newApiKey: keyToWrite)
            wipeSecretDraft()
            onSaved?(saved)
            dismiss()
        } catch let failure as AiFailure {
            saveErrorMessage = strings.bi(failure.userFacingMessageZh, failure.userFacingMessageEn)
        } catch is AiKeyStoreError {
            saveErrorMessage = strings.bi("密钥校验或写入钥匙串失败，请检查格式后重试。", "Failed to validate or save API key to Keychain.")
        } catch {
            saveErrorMessage = strings.bi("保存服务商配置失败，请检查填写内容后重试。", "Failed to save provider profile.")
        }
    }

    private func deleteExistingKey() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await coordinator.deleteApiKey(forProfileId: profileId)
            wipeSecretDraft()
        } catch {
            saveErrorMessage = strings.bi("清除密钥失败，请重试。", "Could not delete saved key.")
        }
    }
}
