import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Single-row Universal top control bar for HOYI.AI.
///
/// Houses:
/// - Close button (`ai_workbench_close`, `>= 48×48pt`)
/// - `HOYI.AI` title + offline Mock badge (`ai_mock_demo_pill`) when in Mock sandbox
/// - Compact Provider + Model switcher capsule (`ai_provider_model_switcher`, `>= 48pt` height)
///   with instant DeepSeek Flash / V4 Pro toggle, saved-profile switching, and Manage Providers shortcut
/// - Reasoning effort capsule (`ai_reasoning_switcher`, `>= 48pt` height)
/// - Overflow menu (Manage Providers & Models / Usage Statistics / New Conversation)
struct AiTopControlBarView: View {
    let viewModel: AiChatViewModel
    let isSidebarVisible: Bool
    let onToggleSidebar: (() -> Void)?
    let onOpenProviderManager: () -> Void
    let onOpenUsage: () -> Void
    let onStartNewSession: () -> Void
    let onClose: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiIsNarrow) private var isNarrow

    @State private var selectionHapticTick: Int = 0
    @State private var isShowingSwitcherPopover: Bool = false

    init(
        viewModel: AiChatViewModel,
        isSidebarVisible: Bool = false,
        onToggleSidebar: (() -> Void)? = nil,
        onOpenProviderManager: @escaping () -> Void,
        onOpenUsage: @escaping () -> Void,
        onStartNewSession: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.isSidebarVisible = isSidebarVisible
        self.onToggleSidebar = onToggleSidebar
        self.onOpenProviderManager = onOpenProviderManager
        self.onOpenUsage = onOpenUsage
        self.onStartNewSession = onStartNewSession
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: isNarrow ? 4 : 10) {
                closeButton
                titleCluster
                Spacer(minLength: 4)
                providerModelSwitcherMenu
                reasoningEffortMenu
                if let onToggleSidebar, !isNarrow {
                    sidebarToggleButton(action: onToggleSidebar)
                }
                overflowMenu
            }
            .padding(.horizontal, isNarrow ? 8 : 16)
            .padding(.vertical, 6)
            .frame(minHeight: 56)

            if let scopedShotId = viewModel.activeSessionScopeShotId {
                HoyiHairlineDivider()
                perShotSessionScopeBar(shotId: scopedShotId)
            }

            HoyiHairlineDivider()
        }
        .hoyiChromeMaterial(photoWallpaper: false, edges: .top)
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiTypeBoundary()
    }

    // MARK: - Per-Shot Session Scope Bar

    private func perShotSessionScopeBar(shotId: String) -> some View {
        let shotLabel = viewModel.activeSessionScopeLabel(zh: strings.language == .chinese)
            ?? strings.bi("指定单杯记录", "Selected Shot")

        return HStack(spacing: isNarrow ? 6 : 10) {
            HStack(spacing: 5) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(strings.bi("本杯独立复盘", "Shot Session"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
            }
            .foregroundStyle(theme.pressure)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.pressure.opacity(theme.isDark ? 0.18 : 0.10))
            )
            .fixedSize(horizontal: true, vertical: false)

            Text(verbatim: shotLabel)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                selectionHapticTick &+= 1
                Task { await viewModel.switchToGlobalSession() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .semibold))
                    Text(strings.bi("切回通用对话", "General Chat"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                }
                .padding(.horizontal, 10)
                .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .capsule))
            .accessibilityIdentifier("ai_switch_to_global_session_button")
        }
        .padding(.horizontal, isNarrow ? 10 : 16)
        .padding(.vertical, 2)
        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_scoped_shot_context_banner")
        .accessibilityValue(shotId)
        .hoyiTypeBoundary()
    }

    // MARK: - Close Button

    private var closeButton: some View {
        Button {
            onClose()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.ink)
                .hoyiTouchTarget()
        }
        .buttonStyle(.hoyiChrome())
        .accessibilityIdentifier("ai_workbench_close")
        .accessibilityLabel(strings.bi("关闭 HOYI.AI 工作台", "Close HOYI.AI Workbench"))
    }

    // MARK: - Title & Mock Pill

    private var titleCluster: some View {
        Group {
            if isNarrow {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HOYI.AI")
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    if viewModel.isMockMode {
                        mockDemoPill
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text("HOYI.AI")
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    if viewModel.isMockMode {
                        mockDemoPill
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var mockDemoPill: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(theme.preheatAmber)
                .frame(width: 6, height: 6)
            Text(strings.bi("模拟沙盒 · 离线演示", "Demo · Offline"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, isNarrow ? 6 : 8)
        .padding(.vertical, isNarrow ? 2 : 4)
        .background(
            Capsule(style: .continuous)
                .fill(theme.warningSurface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.warningBorder, lineWidth: 0.75)
        )
        .accessibilityIdentifier("ai_mock_demo_pill")
    }

    // MARK: - Compact Provider + Model Switcher Capsule

    private var providerModelSwitcherMenu: some View {
        Button {
            selectionHapticTick &+= 1
            isShowingSwitcherPopover = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: viewModel.supportsVision ? "eye" : "text.alignleft")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(viewModel.supportsVision ? theme.pressure : theme.muted)

                Text(isNarrow ? viewModel.activeCompactModelTitle : viewModel.activeDisplayModelTitle)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.muted)
            }
            .padding(.horizontal, isNarrow ? 10 : 12)
            .frame(minWidth: 48, maxWidth: isNarrow ? 132 : 220, minHeight: 36)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.innerCellFill)
            )
            .hoyiTouchTarget()
        }
        .buttonStyle(.hoyiChrome())
        .accessibilityIdentifier("ai_provider_model_switcher")
        .accessibilityLabel(
            strings.bi(
                "切换模型与供应商，当前 \(viewModel.activeDisplayModelTitle)",
                "Switch provider and model, active \(viewModel.activeDisplayModelTitle)"
            )
        )
        .popover(isPresented: $isShowingSwitcherPopover, arrowEdge: .top) {
            AiProviderSwitcherPopoverView(
                viewModel: viewModel,
                onSelectDeepSeekModel: { model in
                    selectionHapticTick &+= 1
                    isShowingSwitcherPopover = false
                    Task { await viewModel.switchDeepSeekModel(model) }
                },
                onSelectProfile: { profileId in
                    selectionHapticTick &+= 1
                    isShowingSwitcherPopover = false
                    Task { await viewModel.switchProfile(id: profileId) }
                },
                onOpenProviderManager: {
                    isShowingSwitcherPopover = false
                    onOpenProviderManager()
                }
            )
            .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: - Reasoning Effort Switcher Capsule

    private var reasoningEffortMenu: some View {
        Menu {
            if viewModel.supportsReasoningEffort {
                Section(strings.bi("思考深度", "Reasoning Depth")) {
                    ForEach(AiReasoningEffort.allCases, id: \.rawValue) { effort in
                        Button {
                            selectionHapticTick &+= 1
                            Task {
                                await viewModel.setReasoningEffort(effort)
                            }
                        } label: {
                            HStack {
                                Text(effortDescription(effort))
                                if viewModel.reasoningEffort == effort {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } else {
                Text(strings.bi("当前模型未开启思考深度调节", "Reasoning depth is unavailable for this model"))
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(viewModel.supportsReasoningEffort ? theme.ink : theme.muted)

                Text(reasoningCapsuleText)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(viewModel.supportsReasoningEffort ? theme.ink : theme.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, isNarrow ? 8 : 10)
            .frame(minWidth: 48, minHeight: 36)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.innerCellFill)
            )
            .opacity(viewModel.supportsReasoningEffort ? 1.0 : 0.6)
            .hoyiTouchTarget()
        }
        .accessibilityIdentifier("ai_reasoning_switcher")
        .accessibilityLabel(
            strings.bi(
                "思考强度：\(viewModel.reasoningEffort.displayNameZh)",
                "Reasoning effort: \(viewModel.reasoningEffort.displayNameEn)"
            )
        )
    }

    // MARK: - Optional Sidebar Toggle & Overflow Menu

    private func sidebarToggleButton(action: @escaping () -> Void) -> some View {
        Button {
            selectionHapticTick &+= 1
            action()
        } label: {
            Image(systemName: isSidebarVisible ? "sidebar.right" : "sidebar.leading")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(theme.ink)
                .hoyiTouchTarget()
        }
        .buttonStyle(.hoyiChrome())
        .accessibilityIdentifier("ai_sidebar_toggle")
        .accessibilityLabel(
            isSidebarVisible
                ? strings.bi("收起上下文侧栏", "Hide Context Sidebar")
                : strings.bi("展开上下文侧栏", "Show Context Sidebar")
        )
    }

    private var overflowMenu: some View {
        Menu {
            Button {
                onOpenProviderManager()
            } label: {
                Label(
                    strings.bi("模型与供应商管理", "Providers & Models"),
                    systemImage: "server.rack"
                )
            }

            Button {
                onOpenUsage()
            } label: {
                Label(
                    strings.bi("用量统计", "Usage Statistics"),
                    systemImage: "chart.bar.xaxis"
                )
            }

            if let onToggleSidebar, isNarrow {
                Button {
                    onToggleSidebar()
                } label: {
                    Label(
                        isSidebarVisible
                            ? strings.bi("收起上下文面板", "Hide Context Panel")
                            : strings.bi("查看上下文与预算", "Context & Budget"),
                        systemImage: "info.circle"
                    )
                }
            }

            Divider()

            Button {
                onStartNewSession()
            } label: {
                Label(
                    viewModel.activeSessionScopeShotId != nil
                        ? strings.bi("清空本杯对话", "Clear Shot Session")
                        : strings.bi("新建对话", "New Conversation"),
                    systemImage: "square.and.pencil"
                )
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(theme.ink)
                .hoyiTouchTarget()
        }
        .accessibilityIdentifier("ai_top_overflow_menu")
        .accessibilityLabel(strings.bi("更多操作", "More Actions"))
    }

    // MARK: - Formatting Helpers (Zero Internal Enum Jargon)

    private var reasoningCapsuleText: String {
        if !viewModel.supportsReasoningEffort {
            return strings.bi("标准", "Std")
        }
        let value = strings.language == .chinese
            ? viewModel.reasoningEffort.displayNameZh
            : viewModel.reasoningEffort.displayNameEn
        if isNarrow {
            return value
        }
        return strings.bi("思考：\(value)", "Think: \(value)")
    }

    private func effortDescription(_ effort: AiReasoningEffort) -> String {
        switch effort {
        case .low:
            return strings.bi("低 · 更快响应", "Low · Faster")
        case .high:
            return strings.bi("高 · 推荐平衡", "High · Balanced")
        case .max:
            return strings.bi("最高 · 深度分析", "Max · Deep Analysis")
        }
    }
}

// MARK: - Compact Provider & Model Switcher Popover (Clean Layout, >=48pt Hit Targets)

private struct AiProviderSwitcherPopoverView: View {
    let viewModel: AiChatViewModel
    let onSelectDeepSeekModel: (AiDeepSeekModel) -> Void
    let onSelectProfile: (String) -> Void
    let onOpenProviderManager: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                if let deepSeek = viewModel.deepSeekProfile {
                    Text(strings.bi("DeepSeek 官方模型", "DeepSeek Official Models"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 4)

                    ForEach(AiDeepSeekModel.allCases, id: \.rawValue) { model in
                        let selected = viewModel.activeProfileId == deepSeek.id
                            && viewModel.activeModelId == model.rawValue
                        Button {
                            onSelectDeepSeekModel(model)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: model == .flash ? "eye" : "text.alignleft")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(model == .flash ? theme.pressure : theme.muted)
                                    .frame(width: 20)
                                Text(model == .flash
                                    ? strings.bi("DeepSeek Flash（支持图）", "DeepSeek Flash (Vision)")
                                    : strings.bi("DeepSeek V4 Pro（纯文本）", "DeepSeek V4 Pro (Text only)"))
                                    .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 500, singleLine: true)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(theme.pressure)
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
                            .hoyiSurface(selected ? .selectedCard : .innerCell, cornerRadius: 10)
                        }
                        .buttonStyle(.hoyiChrome())
                        .accessibilityIdentifier("ai_switcher_deepseek_\(model.rawValue)")
                    }

                    HoyiHairlineDivider()
                        .padding(.vertical, 2)
                }

                Text(strings.bi("已配置的模型服务", "Configured Providers"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .padding(.horizontal, 4)

                ForEach(viewModel.profiles) { profile in
                    let selected = viewModel.activeProfileId == profile.id
                    let proto = strings.language == .chinese
                        ? profile.protocolKind.displayNameZh
                        : profile.protocolKind.displayNameEn
                    Button {
                        onSelectProfile(profile.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "checkmark.circle.fill" : protocolSymbol(profile.protocolKind))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(selected ? theme.pressure : theme.muted)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name)
                                    .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 500, singleLine: true)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                Text("\(proto) · \(profile.modelId)")
                                    .hoyiTypography(.navBottomLabel)
                                    .foregroundStyle(theme.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
                        .hoyiSurface(selected ? .selectedCard : .innerCell, cornerRadius: 10)
                    }
                    .buttonStyle(.hoyiChrome())
                    .accessibilityIdentifier("ai_switcher_profile_\(profile.id)")
                }

                HoyiHairlineDivider()
                    .padding(.vertical, 2)

                Button(action: onOpenProviderManager) {
                    HStack(spacing: 8) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.pressure)
                            .frame(width: 20)
                        Text(strings.bi("管理模型与供应商…", "Manage Providers & Models…"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
                    .hoyiSurface(.innerCell, cornerRadius: 10)
                }
                .buttonStyle(.hoyiChrome())
                .accessibilityIdentifier("ai_switcher_manage_providers_button")
            }
            .padding(12)
        }
        .frame(width: 316)
        .frame(maxHeight: 440)
        .background(theme.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_provider_switcher_popover")
        .hoyiTypeBoundary()
    }

    private func protocolSymbol(_ kind: AiProviderProtocol) -> String {
        switch kind {
        case .deepseekOfficial: return "sparkles"
        case .openAICompatible: return "network"
        case .anthropicNative: return "cpu"
        case .geminiNative: return "diamond"
        }
    }
}
