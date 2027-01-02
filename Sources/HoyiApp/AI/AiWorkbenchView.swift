import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Universal HOYI.AI advisor workbench Sheet (`ai_workbench_root`).
///
/// Adaptive layout contract:
/// - **iPad wide-landscape (`width >= 840pt`, presented via iOS 18+ `.presentationSizing(.page)`)**:
///   dual-pane workbench pairing a centered transcript column (`maxWidth <= 760pt`) + bottom
///   composer dock on the left with a collapsible `288pt` right sidebar (active Provider capability
///   matrix, 200k lossless compaction budget, scoped shot context, and pending draft proposals;
///   expanded by default when `width >= 1024pt`).
/// - **iPhone 18 Pro Max (`440×956pt` portrait / `956×440pt` landscape) & narrow viewports**:
///   full-screen Sheet respecting Dynamic Island & Home Indicator safe areas, with composer dock
///   lifted via `.safeAreaInset(edge: .bottom)` and narrow context sheet reachable from the top bar.
struct AiWorkbenchView: View {
    @Bindable var store: AppShellStore
    @Bindable var coordinator: AppAiCoordinator
    let request: AiWorkbenchSheetRequest

    @State private var viewModel: AiChatViewModel
    @State private var isSidebarExpanded: Bool = false
    @State private var didInitializeSidebarState: Bool = false
    @State private var isShowingNarrowContextSheet: Bool = false
    @State private var reportSharePayload: AiReportShareSheetPayload? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiLanguage) private var language

    init(
        store: AppShellStore,
        coordinator: AppAiCoordinator,
        request: AiWorkbenchSheetRequest
    ) {
        self.store = store
        self.coordinator = coordinator
        self.request = request
        // Defer sub-sheet presentation and coordinator mutations to `.task(id: request.id)` so
        // init never mutates observable state during view updates or collides with Sheet transitions.
        let initialVM = AiChatViewModel(store: store, coordinator: coordinator, request: nil)
        if let prompt = request.initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            initialVM.draftText = prompt
        }
        _viewModel = State(initialValue: initialVM)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let supportsSplitSidebar = width >= 840
            let isSheetNarrow = HoyiFontPolicy.isNarrowViewport(windowWidth: Double(width))

            VStack(spacing: 0) {
                AiTopControlBarView(
                    viewModel: viewModel,
                    isSidebarVisible: supportsSplitSidebar ? isSidebarExpanded : isShowingNarrowContextSheet,
                    onToggleSidebar: {
                        if supportsSplitSidebar {
                            withAnimation(HoyiMotion.quickFade) {
                                isSidebarExpanded.toggle()
                            }
                        } else {
                            isShowingNarrowContextSheet = true
                        }
                    },
                    onOpenProviderManager: {
                        viewModel.isShowingProviderManager = true
                    },
                    onOpenUsage: {
                        viewModel.isShowingUsageSheet = true
                    },
                    onStartNewSession: {
                        if viewModel.transcript.isEmpty && viewModel.displayedCurveProposals.isEmpty && viewModel.displayedActionProposals.isEmpty {
                            Task { await viewModel.startNewSession() }
                        } else {
                            viewModel.isConfirmingNewSession = true
                        }
                    },
                    onClose: {
                        viewModel.closeWorkbench()
                    }
                )
                .frame(width: width)

                HStack(spacing: 0) {
                    chatColumnPane
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    if supportsSplitSidebar && isSidebarExpanded {
                        HoyiHairlineDivider(axis: .vertical)

                        AiWorkbenchContextSidebarView(
                            viewModel: viewModel,
                            onOpenProviderManager: { viewModel.isShowingProviderManager = true },
                            onOpenUsage: { viewModel.isShowingUsageSheet = true }
                        )
                        .frame(width: 288)
                        .frame(maxHeight: .infinity)
                        .clipped()
                    }
                }
                .frame(width: width, alignment: .leading)
                .frame(maxHeight: .infinity)
            }
            .frame(width: width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .environment(\.hoyiIsNarrow, isSheetNarrow)
            .background(theme.page.ignoresSafeArea())
            .onAppear {
                if !didInitializeSidebarState {
                    didInitializeSidebarState = true
                    isSidebarExpanded = (width >= 1024)
                }
            }
            .onChange(of: width) { _, newWidth in
                if !didInitializeSidebarState {
                    didInitializeSidebarState = true
                    isSidebarExpanded = (newWidth >= 1024)
                } else if newWidth < 840 && isSidebarExpanded {
                    isSidebarExpanded = false
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_workbench_root")
        .aiExternalLinkConfirmationAlert(pendingURL: $viewModel.pendingExternalURL)
        .confirmationDialog(
            viewModel.activeSessionScopeShotId != nil
                ? strings.bi("清空本杯独立复盘？", "Clear This Shot's Session?")
                : strings.bi("开启新的对话？", "Start a New Conversation?"),
            isPresented: $viewModel.isConfirmingNewSession,
            titleVisibility: .visible
        ) {
            Button(
                viewModel.activeSessionScopeShotId != nil
                    ? strings.bi("清空本杯对话", "Clear Shot Session")
                    : strings.bi("开启新对话", "Start New Conversation"),
                role: .destructive
            ) {
                Task { await viewModel.startNewSession() }
            }
            Button(strings.bi("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(
                viewModel.activeSessionScopeShotId != nil
                    ? strings.bi(
                        "仅清空当前萃取记录的独立对话与待确认草稿，通用对话与其他杯记录不受影响。",
                        "Clears only this shot's session and pending drafts. General chat and other shots remain intact."
                    )
                    : strings.bi(
                        "当前待确认草稿将被取消，并清空当前模型槽的对话上下文。",
                        "Pending draft proposals will be dismissed and the current model conversation will reset."
                    )
            )
        }
        .sheet(isPresented: $viewModel.isShowingProviderManager) {
            AiProviderManagerView(
                coordinator: coordinator,
                photoWallpaper: false,
                presentedInSheet: true,
                onDismiss: { viewModel.isShowingProviderManager = false }
            )
            .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .sheet(isPresented: $viewModel.isShowingUsageSheet) {
            AiUsageSheetView(
                coordinator: coordinator,
                photoWallpaper: false,
                presentedInSheet: true,
                onDismiss: { viewModel.isShowingUsageSheet = false }
            )
            .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .sheet(
            item: $coordinator.activeEditorHandoff,
            onDismiss: {
                if coordinator.pendingProviderManagerPresentation == .afterEditorHandoffDismiss {
                    coordinator.pendingProviderManagerPresentation = .none
                    viewModel.isShowingProviderManager = true
                }
            }
        ) { handoffRequest in
            AiEditorHandoffSheetHost(
                store: store,
                request: handoffRequest,
                onDismiss: { coordinator.dismissEditorHandoff() }
            )
            .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .sheet(isPresented: $isShowingNarrowContextSheet) {
            NavigationStack {
                AiWorkbenchContextSidebarView(
                    viewModel: viewModel,
                    onOpenProviderManager: {
                        isShowingNarrowContextSheet = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(280))
                            viewModel.isShowingProviderManager = true
                        }
                    },
                    onOpenUsage: {
                        isShowingNarrowContextSheet = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(280))
                            viewModel.isShowingUsageSheet = true
                        }
                    }
                )
                .navigationTitle(strings.bi("上下文与能力概览", "Context & Capabilities"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(strings.bi("完成", "Done")) {
                            isShowingNarrowContextSheet = false
                        }
                        .hoyiTouchTarget()
                    }
                }
            }
        }
        .sheet(item: $reportSharePayload) { payload in
            AiReportShareWorkbenchView(
                store: store,
                payload: payload,
                onDismiss: { reportSharePayload = nil }
            )
            .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .sheet(item: $viewModel.activeMomentReviewPayload) { payload in
            ShotVideoMomentReviewSheetView(
                initialMoment: payload.initialMoment,
                allMoments: payload.allMoments,
                mediaRecord: payload.videoContext.mediaRecord,
                videoURL: payload.videoContext.videoURL,
                shotPoints: payload.videoContext.shotPoints,
                isChinese: language == .chinese,
                onJumpToHistory: { _ in
                    let targetShotId = payload.videoContext.shotId
                    viewModel.activeMomentReviewPayload = nil
                    guard !store.isNavigationLocked else {
                        store.statusBannerMessage = strings("extraction_nav_locked_toast")
                        return
                    }
                    store.selectedHistoryId = targetShotId
                    store.closeAiWorkbench()
                    store.selectDestination(.history)
                }
            )
            .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .fullScreenCover(item: $viewModel.activeImageLightboxItem) { item in
            let matchingVideoContext: AiActiveShotVideoVerificationContext? = {
                guard let shotId = item.shotId,
                      let ctx = viewModel.activeShotVideoContext,
                      ctx.shotId == shotId,
                      ctx.isCalibratedReady else {
                    return nil
                }
                return ctx
            }()
            let vmRef = viewModel
            let isZh = (language == .chinese)
            AiImagePreviewLightboxView(
                item: item,
                isChinese: isZh,
                onOpenShotVideo: matchingVideoContext.map { ctx in
                    {
                        vmRef.activeImageLightboxItem = nil
                        let fallbackMoments = ShotReviewMomentExtractor.extractMoments(
                            fromTexts: [],
                            shotDurationMs: ctx.shotDurationMs,
                            clipDurationMs: ctx.mediaRecord.durationMs,
                            effectiveVideoStartOffsetMs: ctx.mediaRecord.effectiveVideoStartOffsetMs,
                            isTimelineCalibrated: true,
                            physicsSummary: ctx.physicsSummary,
                            stageMarkers: ctx.stageMarkers,
                            maxCount: 4,
                            isChinese: isZh
                        )
                        let anchor = fallbackMoments.first ?? ShotReviewVideoMoment(
                            id: "video-start-\(ctx.shotId)",
                            shotElapsedMs: max(0, ctx.mediaRecord.effectiveVideoStartOffsetMs),
                            videoTimeMs: 0,
                            title: isZh ? "起始" : "Start",
                            excerpt: isZh ? "查看无底萃取原始视频" : "Inspect bottomless extraction video",
                            tone: .neutral,
                            isFromAiText: false
                        )
                        let allMoments = fallbackMoments.isEmpty ? [anchor] : fallbackMoments
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(260))
                            vmRef.activeMomentReviewPayload = AiMomentReviewSheetPayload(
                                id: "\(ctx.shotId)-\(anchor.id)",
                                initialMoment: anchor,
                                allMoments: allMoments,
                                videoContext: ctx
                            )
                        }
                    }
                }
            )
        }
        .task(id: request.id) {
            if request.initialSection != .chat {
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
            }
            await viewModel.applyWorkbenchRequest(request)
        }
        .task(id: viewModel.focusedShotId ?? "") {
            await viewModel.refreshActiveShotVideoContext()
        }
        .onChange(of: coordinator.pendingComposerPrompt) { _, next in
            guard let prompt = next?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
                return
            }
            viewModel.draftText = prompt
            coordinator.pendingComposerPrompt = nil
        }
        .onChange(of: coordinator.pendingProviderManagerPresentation) { _, next in
            guard next == .immediate else { return }
            coordinator.pendingProviderManagerPresentation = .none
            viewModel.isShowingProviderManager = true
        }
        .hoyiTypeBoundary()
    }

    private var chatColumnPane: some View {
        AiTranscriptListView(
            viewModel: viewModel,
            photoWallpaper: false,
            maxReadingWidth: 760,
            onOpenProviderManager: { viewModel.isShowingProviderManager = true },
            onShareAssistantMessage: { message in
                let boundShotId = viewModel.activeSessionScopeShotId ?? viewModel.contextShotId ?? store.selectedHistoryId
                let fallbackTitle = strings.bi("HOYI.AI 咖啡分析报告", "HOYI.AI Coffee Analysis Report")
                let suggestedTitle = AiReportMarkdownParser.suggestReportTitle(
                    from: message.text,
                    fallback: fallbackTitle
                )
                reportSharePayload = AiReportShareSheetPayload(
                    id: message.id,
                    title: suggestedTitle,
                    markdownBody: message.text,
                    createdAtMs: message.createdAtMs,
                    modelName: store.resolvedActiveAiModelLabel(coordinator: coordinator) ?? viewModel.activeDisplayModelTitle,
                    initialShotId: boundShotId
                )
            }
        )
        .environment(\.aiTranscriptMediaActions, makeTranscriptMediaActions())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AiComposerDockView(
                viewModel: viewModel,
                showOcrStrip: true,
                onOpenProviderManager: { viewModel.isShowingProviderManager = true }
            )
        }
        .hoyiTypeBoundary()
    }

    private func makeTranscriptMediaActions() -> AiTranscriptMediaActions {
        let storeRef = store
        let vmRef = viewModel
        return AiTranscriptMediaActions(
            activeShotVideoContext: vmRef.activeShotVideoContext,
            loadAttachmentPreviewData: { ref in
                storeRef.loadShotAttachmentPreviewImageData(ref: ref)
            },
            loadAttachmentPreviewDataAsync: { ref in
                await storeRef.loadShotAttachmentPreviewImageDataAsync(ref: ref)
            },
            onOpenImageLightbox: { item in
                vmRef.activeImageLightboxItem = item
            },
            onSelectVideoMoment: { moment, allMoments, ctx in
                vmRef.activeMomentReviewPayload = AiMomentReviewSheetPayload(
                    id: "\(ctx.shotId)-\(moment.id)",
                    initialMoment: moment,
                    allMoments: allMoments,
                    videoContext: ctx
                )
            }
        )
    }
}

// MARK: - Collapsible Right Context, 200k Budget, Capability Matrix & Drafts Sidebar (288pt)

private struct AiWorkbenchContextSidebarView: View {
    let viewModel: AiChatViewModel
    let onOpenProviderManager: () -> Void
    let onOpenUsage: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiLanguage) private var language

    private var budgetRatio: Double {
        let limit = max(1, viewModel.compactionThresholdTokens)
        return min(max(Double(viewModel.estimatedContextTokens) / Double(limit), 0), 1)
    }

    private var pendingCurveProposals: [AiDisplayedCurveProposal] {
        viewModel.displayedCurveProposals.filter { $0.status == .pending }
    }

    private var pendingActionProposals: [AiDisplayedActionProposal] {
        viewModel.displayedActionProposals.filter { $0.status == .pending }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                providerCapabilitiesCard
                contextBudgetCard
                pendingProposalsCard
            }
            .padding(12)
        }
        .background(theme.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_context_sidebar")
        .hoyiTypeBoundary()
    }

    private var providerCapabilitiesCard: some View {
        let profile = viewModel.activeProfile
        let protocolText = language == .chinese
            ? profile.protocolKind.displayNameZh
            : profile.protocolKind.displayNameEn

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "server.rack")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text(strings.bi("当前模型能力矩阵", "Active Provider Capabilities"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                Text("\(protocolText) · \(profile.modelId)")
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .lineLimit(2)
            }

            HoyiHairlineDivider()

            capabilityRow(
                label: strings.bi("视觉识图", "Vision"),
                value: viewModel.supportsVision
                    ? strings.bi("支持拍照与截图", "Photos & Screenshots")
                    : strings.bi("纯文本（禁用识图）", "Text Only (Disabled)"),
                valueColor: viewModel.supportsVision ? theme.success : theme.muted,
                id: "ai_capability_vision_value"
            )

            capabilityRow(
                label: strings.bi("思考深度", "Reasoning"),
                value: viewModel.supportsReasoningEffort
                    ? (language == .chinese ? viewModel.reasoningEffort.displayNameZh : viewModel.reasoningEffort.displayNameEn)
                    : strings.bi("标准输出", "Standard"),
                valueColor: theme.ink,
                id: "ai_capability_reasoning_value"
            )

            capabilityRow(
                label: strings.bi("可用工具", "Tools"),
                value: viewModel.supportsWebSearch
                    ? strings.bi("\(viewModel.availableToolCount) 项（含联网搜索）", "\(viewModel.availableToolCount) (incl. Web Search)")
                    : strings.bi("\(viewModel.availableToolCount) 项（本地只读）", "\(viewModel.availableToolCount) (Local Read-Only)"),
                valueColor: viewModel.supportsWebSearch ? theme.pressure : theme.tokens.waterFlow.color,
                id: "ai_capability_tools_value"
            )

            capabilityRow(
                label: strings.bi("文档提取", "Documents"),
                value: viewModel.effectiveDocumentExtractionMode == .deepSeekCloudOcr
                    ? strings.bi("DeepSeek 云端 OCR", "DeepSeek Cloud OCR")
                    : strings.bi("本机离线免费提取", "Free Offline On-Device"),
                valueColor: theme.ink,
                id: "ai_capability_doc_value"
            )

            Button(action: onOpenProviderManager) {
                Text(strings.bi("管理模型与供应商", "Manage Providers"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_sidebar_manage_providers_button")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_sidebar_capabilities_card")
        .hoyiTypeBoundary()
    }

    private var contextBudgetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.tokens.waterFlow.color)
                Text(strings.bi("200k 无损压缩预算", "200k Compaction Budget"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
            }

            HStack {
                Text(Self.formatTokenCount(viewModel.estimatedContextTokens))
                    .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: false)
                    .foregroundStyle(theme.ink)
                Text("/ \(Self.formatTokenCount(viewModel.compactionThresholdTokens))")
                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
                Spacer()
                Text("\(Int((budgetRatio * 100).rounded()))%")
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                    .foregroundStyle(budgetRatio >= 0.8 ? theme.preheatAmber : theme.muted)
            }

            GeometryReader { barGeo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(theme.innerCellFill)
                    Capsule(style: .continuous)
                        .fill(budgetRatio >= 0.8 ? theme.preheatAmber : theme.pressure)
                        .frame(width: max(4, barGeo.size.width * budgetRatio))
                }
            }
            .frame(height: 6)

            Text(strings.bi(
                "接近压缩阈值时由当前模型自动生成无损摘要并保存检查点，失败时不丢弃原对话。",
                "Near threshold, the active model summarizes earlier turns with an atomic checkpoint; failures never drop history."
            ))
            .hoyiTypography(.navBottomLabel)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)

            Button(action: onOpenUsage) {
                Text(strings.bi("查看用量统计", "View Usage Stats"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_sidebar_usage_button")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_sidebar_context_budget_card")
        .hoyiTypeBoundary()
    }

    private var pendingProposalsCard: some View {
        let totalPending = pendingCurveProposals.count + pendingActionProposals.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.success)
                Text(strings.bi("待确认草稿提案", "Pending Draft Proposals"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("\(totalPending)")
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                    .foregroundStyle(totalPending > 0 ? theme.pressure : theme.muted)
            }

            if totalPending == 0 {
                Text(strings.bi(
                    "暂无待确认草稿。所有曲线、豆仓、编排与复盘修改都必须先经由你审核后在原生编辑器保存。",
                    "No pending drafts. Curve, bean, sequence, and brew-review edits always require your manual Save in a native editor."
                ))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(pendingCurveProposals) { item in
                    Button {
                        Task { _ = await viewModel.openCurveProposalInEditor(id: item.id) }
                    } label: {
                        sidebarProposalRow(
                            icon: "waveform.path.ecg",
                            title: item.proposal.after.name,
                            subtitle: strings.bi("自定义曲线草稿 · 点击打开编辑器", "Curve Draft · Tap to Open Editor")
                        )
                    }
                    .buttonStyle(.hoyiChrome())
                }

                ForEach(pendingActionProposals) { item in
                    Button {
                        Task { _ = await viewModel.openActionProposalInEditor(id: item.id) }
                    } label: {
                        sidebarProposalRow(
                            icon: actionIcon(for: item.domain),
                            title: actionTitle(for: item),
                            subtitle: strings.bi("待确认草稿 · 点击打开编辑器", "Draft · Tap to Open Editor")
                        )
                    }
                    .buttonStyle(.hoyiChrome())
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_sidebar_proposals_card")
        .hoyiTypeBoundary()
    }

    private func capabilityRow(label: String, value: String, valueColor: Color, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
            Spacer(minLength: 4)
            Text(value)
                .hoyiTypography(.navBottomLabel, weightOverride: 550)
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier(id)
        }
    }

    private func sidebarProposalRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.pressure)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text(subtitle)
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.muted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius)
    }

    private func actionIcon(for domain: DomainActionCard.Domain) -> String {
        switch domain {
        case .bean: return "leaf.fill"
        case .sequence: return "list.bullet.rectangle.portrait"
        case .brewReview: return "square.and.pencil"
        case .curve: return "waveform.path.ecg"
        case .presetSlot: return "square.grid.2x2.fill"
        }
    }

    private func actionTitle(for item: AiDisplayedActionProposal) -> String {
        switch item.typedProposal {
        case .bean(let proposal):
            return proposal.beanName
        case .sequence(let proposal):
            return proposal.after.name
        case .brewReview(let proposal):
            if let bean = proposal.after.beanName, !bean.isEmpty {
                return strings.bi("单杯复盘 · \(bean)", "Shot Review · \(bean)")
            }
            return strings.bi("单杯复盘笔记", "Shot Review Notes")
        case .stockAdjust(let proposal):
            return proposal.items.count == 1
                ? proposal.items[0].beanName
                : strings.bi("库存校准（\(proposal.items.count) 项）", "Stock Adjust (\(proposal.items.count))")
        case .beanLifecycle(let proposal):
            return proposal.items.count == 1
                ? proposal.items[0].beanName
                : strings.bi("豆仓状态（\(proposal.items.count) 项）", "Bean Lifecycle (\(proposal.items.count))")
        case .defaultBean(let proposal):
            if proposal.clear {
                return strings.bi("取消默认豆", "Clear Default Bean")
            }
            return proposal.beanName ?? strings.bi("设置默认豆", "Set Default Bean")
        case .beanPreparation(let proposal):
            if proposal.clear {
                return strings.bi("清空备豆", "Clear Prepared Dose")
            }
            return proposal.beanName ?? strings.bi("称豆备粉", "Prepare Dose")
        case .shotCleanup(let proposal):
            return strings.bi("清理萃取记录（\(proposal.items.count) 条）", "Clean Up Shots (\(proposal.items.count))")
        case .curveMeta(let proposal):
            return proposal.afterName
        case .curveDelete(let proposal):
            return proposal.name
        case .presetSlot(let proposal):
            let slotTitle = proposal.afterCurveName ?? strings.bi("清空", "Clear")
            return strings.bi("槽位 \(proposal.slot) → \(slotTitle)", "Slot \(proposal.slot) → \(slotTitle)")
        }
    }

    private static func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000 {
            let k = Double(count) / 1_000.0
            if k >= 100 {
                return "\(Int(k.rounded()))k"
            }
            return String(format: "%.1fk", k)
        }
        return "\(count)"
    }
}

// MARK: - Bootstrap Fallback & iOS 18+ Page Presentation Sizing

struct AiWorkbenchBootstrapFallbackView: View {
    let onClose: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ProgressView()
                Text(strings.bi("正在准备 HOYI.AI 顾问环境…", "Preparing HOYI.AI Advisor…"))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.page)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close"), action: onClose)
                        .hoyiTouchTarget()
                        .accessibilityIdentifier("ai_workbench_close")
                }
            }
        }
        .accessibilityIdentifier("ai_workbench_root")
        .hoyiTypeBoundary()
    }
}

extension View {
    /// Applies `.presentationSizing(.page)` on iOS 18+ so iPad wide-landscape renders a spacious
    /// dual-pane Sheet while iPhone retains full-height safe-area sheet ergonomics.
    @ViewBuilder
    func aiPagePresentationSizing() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }
}
