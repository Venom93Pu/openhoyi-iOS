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

            HoyiHairlineDivider()
        }
        .hoyiChromeMaterial(photoWallpaper: false, edges: .top)
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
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
            Text(strings.bi("MOCK · 离线演示", "MOCK · Offline"))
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
        Menu {
            if let deepSeek = viewModel.deepSeekProfile {
                Section(strings.bi("DeepSeek 官方模型", "DeepSeek Official Models")) {
                    ForEach(AiDeepSeekModel.allCases, id: \.rawValue) { model in
                        let isSelected = viewModel.activeProfileId == deepSeek.id
                            && viewModel.activeModelId == model.rawValue
                        Button {
                            selectionHapticTick &+= 1
                            Task {
                                await viewModel.switchDeepSeekModel(model)
                            }
                        } label: {
                            HStack {
                                Text(deepSeekModelMenuTitle(model))
                                if isSelected {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            Section(strings.bi("已配置的模型服务", "Configured Providers")) {
                ForEach(viewModel.profiles) { profile in
                    let isSelected = viewModel.activeProfileId == profile.id
                    Button {
                        selectionHapticTick &+= 1
                        Task {
                            await viewModel.switchProfile(id: profile.id)
                        }
                    } label: {
                        Label(
                            profileMenuTitle(profile),
                            systemImage: isSelected ? "checkmark.circle.fill" : protocolSymbol(profile.protocolKind)
                        )
                    }
                }
            }

            Divider()

            Button {
                onOpenProviderManager()
            } label: {
                Label(
                    strings.bi("管理模型与供应商…", "Manage Providers & Models…"),
                    systemImage: "slider.horizontal.3"
                )
            }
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
        .accessibilityIdentifier("ai_provider_model_switcher")
        .accessibilityLabel(
            strings.bi(
                "切换模型与供应商，当前 \(viewModel.activeDisplayModelTitle)",
                "Switch provider and model, active \(viewModel.activeDisplayModelTitle)"
            )
        )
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
                    strings.bi("新建对话", "New Conversation"),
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

    private func deepSeekModelMenuTitle(_ model: AiDeepSeekModel) -> String {
        switch model {
        case .flash:
            return strings.bi("DeepSeek Flash（支持图）", "DeepSeek Flash (Vision)")
        case .v4Pro:
            return strings.bi("DeepSeek V4 Pro（纯文本）", "DeepSeek V4 Pro (Text only)")
        }
    }

    private func profileMenuTitle(_ profile: AiProviderProfile) -> String {
        let proto = strings.language == .chinese
            ? profile.protocolKind.displayNameZh
            : profile.protocolKind.displayNameEn
        if profile.protocolKind == .deepseekOfficial {
            let modelName = AiDeepSeekModel.fromWire(profile.modelId)?.displayName ?? profile.modelId
            return "\(profile.name) · \(modelName)"
        }
        return "\(profile.name)（\(proto) · \(profile.modelId)）"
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

    private func protocolSymbol(_ kind: AiProviderProtocol) -> String {
        switch kind {
        case .deepseekOfficial: return "sparkles"
        case .openAICompatible: return "network"
        case .anthropicNative: return "cpu"
        case .geminiNative: return "diamond"
        }
    }
}
