import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Identifies whether a native editor draft handoff originated from the in-app HOYI.AI advisor
/// or from an external Open MCP client via `OpenMcpProposalInbox`.
enum ProposalHandoffSource: Equatable, Sendable {
    case aiAdvisor
    case openMcp(clientName: String)

    var isOpenMcp: Bool {
        if case .openMcp = self { return true }
        return false
    }

    var displayOriginZh: String {
        switch self {
        case .aiAdvisor:
            return "HOYI.AI"
        case .openMcp(let clientName):
            let trimmed = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Open MCP 外部客户端" : "Open MCP · \(trimmed)"
        }
    }

    var displayOriginEn: String {
        switch self {
        case .aiAdvisor:
            return "HOYI.AI"
        case .openMcp(let clientName):
            let trimmed = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Open MCP Client" : "Open MCP · \(trimmed)"
        }
    }
}

/// Localized human-readable error surfaced inside native editors when a one-shot AI or Open MCP
/// draft token expires or fails anti-ABA revision/baseline checks on Save.
enum AiEditorHandoffError: LocalizedError, Sendable {
    case draftExpired(zh: Bool, isOpenMcp: Bool = false)
    case targetInUse(zh: Bool)
    case validationFailed(zh: Bool)
    case unavailable(zh: Bool)

    var errorDescription: String? {
        switch self {
        case .draftExpired(let zh, let isOpenMcp):
            if isOpenMcp {
                return zh
                    ? "此 Open MCP 提案草稿已过期或原数据已被修改，为防覆盖已阻止保存。请关闭后由外部客户端基于最新数据重新提交提案。"
                    : "This Open MCP proposal draft has expired or the underlying record changed. Save was blocked to prevent overwriting; ask the MCP client to submit a fresh proposal."
            }
            return zh
                ? "此 AI 草稿已过期或原数据已被修改，为防覆盖已阻止保存。请关闭后让 HOYI.AI 基于最新数据重新生成。"
                : "This AI draft has expired or the underlying record changed. Save was blocked to prevent overwriting; close and ask HOYI.AI for a fresh draft."
        case .targetInUse(let zh):
            return zh
                ? "目标曲线或序列当前正在萃取使用中，请等待萃取完成后再保存。"
                : "This curve or sequence is currently in use by an active extraction. Wait until extraction finishes before saving."
        case .validationFailed(let zh):
            return zh
                ? "草稿参数未通过安全校验，请核对数值范围后重试保存。"
                : "Draft parameters did not pass safety validation. Please check the values and try saving again."
        case .unavailable(let zh):
            return zh
                ? "当前数据存储不可用，无法保存草稿，请稍后重试。"
                : "Data storage is currently unavailable. Please try again shortly."
        }
    }

    static func map(_ error: Error, zh: Bool, isOpenMcp: Bool = false) -> AiEditorHandoffError {
        if let handoff = error as? AiEditorHandoffError {
            return handoff
        }
        if let domainErr = error as? DomainProposalValidationError {
            switch domainErr {
            case .draftExpired, .staleRevision, .baselineMismatch:
                return .draftExpired(zh: zh, isOpenMcp: isOpenMcp)
            case .targetInUse:
                return .targetInUse(zh: zh)
            case .payloadTooLarge, .duplicateKey, .invalidArguments:
                return .validationFailed(zh: zh)
            case .unavailable:
                return .unavailable(zh: zh)
            }
        }
        return .validationFailed(zh: zh)
    }
}

/// Root handoff sheet host resolving an `AiEditorHandoffRequest` (from HOYI.AI or Open MCP)
/// into the matching prefilled native editor (`CustomCurveEditorView`, `AddBeanBatchSheet`,
/// `EditBeanMetadataSheet`, `CurveSequenceEditorView`, or `BrewReviewDraftSheet`).
///
/// Consumes one-shot `DomainEditorDraftTokens.shared` tokens ONLY when the user manually taps Save.
struct AiEditorHandoffSheetHost: View {
    @Bindable var store: AppShellStore
    let request: AiEditorHandoffRequest
    var source: ProposalHandoffSource = .aiAdvisor
    var sourceBadge: String? = nil
    var onProposalCommitted: ((String) -> Void)? = nil
    var onProposalStale: ((String) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var tokenExpiredOnOpen: Bool = false

    private var isZh: Bool {
        store.language == .chinese
    }

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var resolvedOriginLabel: String {
        if let sourceBadge, !sourceBadge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sourceBadge
        }
        return strings.bi(source.displayOriginZh, source.displayOriginEn)
    }

    var body: some View {
        Group {
            if tokenExpiredOnOpen {
                AiDraftStaleSheetView(
                    source: source,
                    originLabel: resolvedOriginLabel,
                    photoWallpaper: isPhotoWallpaper,
                    onClose: closeHandoff
                )
            } else {
                switch request.target {
                case .customCurve(let proposalId, let proposal, let draftToken):
                    let isAdvancedDraft = proposal.after.isAdvancedMode
                    let stageCount = proposal.after.advancedProfile?.stages.count ?? proposal.after.stages.count
                    CurveEditorSheetHost(
                        store: store,
                        original: proposal.before,
                        prefill: proposal.after,
                        preservePrefillId: true,
                        startInAdvancedMode: isAdvancedDraft,
                        aiDraftBanner: isAdvancedDraft
                            ? strings.bi(
                                "\(resolvedOriginLabel) 已预填高级曲线草稿（\(stageCount) 段），核对各段目标与切段条件后点击「保存曲线」生效。",
                                "Prefilled from \(resolvedOriginLabel) advanced profile draft (\(stageCount) stages). Review each stage and tap Save Curve to apply."
                            )
                            : strings.bi(
                                "\(resolvedOriginLabel) 已预填曲线草稿，可点预览图切段或切到语义向导微调，核对后点击「保存曲线」生效。",
                                "Prefilled from \(resolvedOriginLabel) draft. Tap the chart to jump stages, switch to Semantic Wizard to fine-tune, or save below."
                            ),
                        customSaveAction: { edited in
                            do {
                                if source.isOpenMcp {
                                    return try await store.commitMcpCurveDraft(
                                        proposalId: proposalId,
                                        token: draftToken,
                                        edited: edited
                                    )
                                }
                                return try await store.commitAiCurveDraft(
                                    proposalId: proposalId,
                                    token: draftToken,
                                    edited: edited
                                )
                            } catch {
                                throw AiEditorHandoffError.map(error, zh: isZh, isOpenMcp: source.isOpenMcp)
                            }
                        },
                        onSaved: { _ in
                            onProposalCommitted?(proposalId)
                            closeHandoff()
                        }
                    )

                case .curveSequence(let proposalId, let proposal, let draftToken):
                    CurveSequenceEditorView(
                        store: store,
                        original: proposal.before,
                        prefill: proposal.after,
                        preservePrefillId: true,
                        aiDraftBanner: strings.bi(
                            "\(resolvedOriginLabel) 已预填序列草稿，核对后点击下方「保存序列」生效。",
                            "Prefilled from \(resolvedOriginLabel) sequence draft. Review and tap Save Sequence to apply."
                        ),
                        customSaveAction: { edited in
                            do {
                                if source.isOpenMcp {
                                    return try await store.commitMcpSequenceDraft(
                                        proposalId: proposalId,
                                        token: draftToken,
                                        edited: edited
                                    )
                                }
                                return try await store.commitAiSequenceDraft(
                                    proposalId: proposalId,
                                    token: draftToken,
                                    edited: edited
                                )
                            } catch {
                                throw AiEditorHandoffError.map(error, zh: isZh, isOpenMcp: source.isOpenMcp)
                            }
                        },
                        onSaved: { _ in
                            onProposalCommitted?(proposalId)
                            closeHandoff()
                        }
                    )

                case .bean(let proposalId, let proposal, let draftToken):
                    beanEditorBody(proposalId: proposalId, proposal: proposal, draftToken: draftToken)

                case .brewReview(let proposalId, let proposal, let draftToken):
                    BrewReviewDraftSheet(
                        store: store,
                        proposalId: proposalId,
                        proposal: proposal,
                        draftToken: draftToken,
                        source: source,
                        sourceBadge: resolvedOriginLabel,
                        photoWallpaper: isPhotoWallpaper,
                        onCommitted: {
                            onProposalCommitted?(proposalId)
                            closeHandoff()
                        }
                    )
                }
            }
        }
        .hoyiTypeBoundary()
        .task(id: request.id) {
            await verifyTokenStillAvailable()
        }
    }

    @ViewBuilder
    private func beanEditorBody(
        proposalId: String,
        proposal: DomainBeanProposal,
        draftToken: String
    ) -> some View {
        let zh = isZh
        let isOpenMcp = source.isOpenMcp
        if proposal.operation == "create_bean_batch" || proposal.operation == "add_batch_to_bean" {
            AddBeanBatchSheet(
                store: store,
                prefillProposal: proposal,
                customCommitAction: { batch in
                    let writeAction: @Sendable () async throws -> Void = {
                        _ = try await store.addBeanBatch(batch: batch)
                        try await Self.applyProposedV3MetadataIfPresent(
                            proposal: proposal,
                            beanId: batch.bean.id,
                            batchId: batch.id,
                            store: store
                        )
                    }
                    let committed: Bool
                    if isOpenMcp {
                        committed = try await store.commitMcpBeanDraft(
                            proposalId: proposalId,
                            token: draftToken,
                            write: writeAction
                        )
                    } else {
                        committed = try await store.commitAiBeanDraft(
                            proposalId: proposalId,
                            token: draftToken,
                            write: writeAction
                        )
                    }
                    guard committed else {
                        throw AiEditorHandoffError.draftExpired(zh: zh, isOpenMcp: isOpenMcp)
                    }
                },
                onSaved: { _ in
                    onProposalCommitted?(proposalId)
                    closeHandoff()
                }
            )
        } else if let targetBalance = resolveBeanTargetBalance(for: proposal) {
            EditBeanMetadataSheet(
                store: store,
                balance: targetBalance,
                prefillProposal: proposal,
                customCommitAction: { beanEdit, batchEdit in
                    let writeAction: @Sendable () async throws -> Void = {
                        try await store.updateBeanMetadata(beanId: targetBalance.batch.bean.id, beanEdit)
                        try await store.updateBatchMetadata(batchId: targetBalance.batch.id, batchEdit)
                    }
                    let committed: Bool
                    if isOpenMcp {
                        committed = try await store.commitMcpBeanDraft(
                            proposalId: proposalId,
                            token: draftToken,
                            write: writeAction
                        )
                    } else {
                        committed = try await store.commitAiBeanDraft(
                            proposalId: proposalId,
                            token: draftToken,
                            write: writeAction
                        )
                    }
                    guard committed else {
                        throw AiEditorHandoffError.draftExpired(zh: zh, isOpenMcp: isOpenMcp)
                    }
                },
                onSaved: {
                    onProposalCommitted?(proposalId)
                    closeHandoff()
                }
            )
        } else {
            AiDraftStaleSheetView(
                source: source,
                originLabel: resolvedOriginLabel,
                photoWallpaper: isPhotoWallpaper,
                onClose: {
                    markStale(proposalId: proposalId)
                    closeHandoff()
                }
            )
        }
    }

    private func resolveBeanTargetBalance(for proposal: DomainBeanProposal) -> BatchBalance? {
        if let batchId = proposal.batchId,
           let match = store.beanBalances.first(where: { $0.batch.id == batchId }) {
            return match
        }
        if let beanId = proposal.beanId,
           let match = store.beanBalances.first(where: { $0.batch.bean.id == beanId }) {
            return match
        }
        return nil
    }

    private func verifyTokenStillAvailable() async {
        let available: Bool
        switch request.target {
        case .customCurve(_, _, let token):
            available = await DomainEditorDraftTokens.shared.isCurveAvailable(token: token)
        case .bean(_, _, let token):
            available = await DomainEditorDraftTokens.shared.isBeanAvailable(token: token)
        case .curveSequence(_, _, let token):
            available = await DomainEditorDraftTokens.shared.isSequenceAvailable(token: token)
        case .brewReview(_, _, let token):
            available = await DomainEditorDraftTokens.shared.isReviewAvailable(token: token)
        }
        if !available {
            tokenExpiredOnOpen = true
            markStale(proposalId: request.proposalId)
        }
    }

    private func markStale(proposalId: String) {
        if source.isOpenMcp {
            Task { await store.markMcpProposalStale(proposalId: proposalId) }
        } else {
            store.aiCoordinator?.markProposalStale(id: proposalId)
        }
        onProposalStale?(proposalId)
    }

    private func closeHandoff() {
        if source.isOpenMcp {
            store.closeMcpEditorHandoff()
        } else {
            store.aiCoordinator?.dismissEditorHandoff()
        }
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    @MainActor
    private static func applyProposedV3MetadataIfPresent(
        proposal: DomainBeanProposal,
        beanId: String,
        batchId: String,
        store: AppShellStore
    ) async throws {
        let hasBeanMeta = !(proposal.flavorNotes?.isEmpty ?? true)
            || proposal.hasV3RoastFields
            || proposal.hasV3OriginFields
            || proposal.restDays != nil
            || proposal.peakDays != nil
            || proposal.rating != nil
            || !(proposal.brewNotes?.isEmpty ?? true)

        if hasBeanMeta {
            try await store.updateBeanMetadata(beanId: beanId) { current in
                var next = current
                if let v = proposal.flavorNotes, !v.isEmpty { next.flavorNotes = v }
                if let v = proposal.roaster, !v.isEmpty { next.roaster = v }
                if let v = proposal.country, !v.isEmpty { next.country = v }
                if let v = proposal.region, !v.isEmpty { next.region = v }
                if let v = proposal.farm, !v.isEmpty { next.farm = v }
                if let v = proposal.process, !v.isEmpty { next.process = v }
                if let v = proposal.variety, !v.isEmpty { next.variety = v }
                if let v = proposal.altitude, !v.isEmpty { next.altitude = v }
                if let v = proposal.roastLevel, !v.isEmpty { next.roastLevel = v }
                if let v = proposal.agtron { next.agtron = v }
                if let v = proposal.restDays { next.restDays = v }
                if let v = proposal.peakDays { next.peakDays = v }
                if let v = proposal.brewStyle, !v.isEmpty { next.brewStyle = v }
                if let v = proposal.defaultDoseMg { next.defaultDoseMg = v }
                if let v = proposal.rating { next.rating = v }
                if let v = proposal.brewNotes, !v.isEmpty { next.brewNotes = v }
                if let v = proposal.defaultCurveId, !v.isEmpty { next.defaultCurveId = v }
                return next
            }
        }

        let hasBatchMeta = !(proposal.lotCode?.isEmpty ?? true)
            || proposal.priceCents != nil
            || !(proposal.storageStatus?.isEmpty ?? true)
            || !(proposal.remark?.isEmpty ?? true)

        if hasBatchMeta {
            try await store.updateBatchMetadata(batchId: batchId) { current in
                var next = current
                if let v = proposal.lotCode, !v.isEmpty { next.lotCode = v }
                if let v = proposal.priceCents {
                    next.priceCents = v
                    next.currency = proposal.currency ?? BeanMetadataStore.defaultCurrency
                }
                if let v = proposal.storageStatus, !v.isEmpty { next.storageStatus = v }
                if let v = proposal.remark, !v.isEmpty { next.remark = v }
                return next
            }
        }
    }
}

// MARK: - Explicit Stale / ABA Conflict Sheet View

private struct AiDraftStaleSheetView: View {
    let source: ProposalHandoffSource
    let originLabel: String
    let photoWallpaper: Bool
    let onClose: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.bi("草稿已过期或数据已变更", "Draft Expired or Record Changed"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Text(
                            source.isOpenMcp
                                ? strings.bi(
                                    "原数据已变更，来自「\(originLabel)」的这条草稿已失效。请让外部客户端重新提交。",
                                    "Underlying data changed, so this draft from \(originLabel) is no longer valid. Ask the client to submit a fresh one."
                                )
                                : strings.bi(
                                    "原数据或配置已变更，这条 AI 草稿已失效。请返回对话重新生成。",
                                    "Underlying data or settings changed, so this AI draft is no longer valid. Return to chat to generate a fresh one."
                                )
                        )
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("ai_handoff_stale_banner")

                Button(action: onClose) {
                    Text(strings.bi("返回工作台", "Back to Workbench"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))

                Spacer(minLength: 0)
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
            .background(theme.page)
            .navigationTitle(strings.bi("草稿已失效", "Draft Expired"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close"), action: onClose)
                        .hoyiTouchTarget()
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Native Brew Review Draft Editor Sheet (`DomainBrewReviewProposal`)

struct BrewReviewDraftSheet: View {
    @Bindable var store: AppShellStore
    let proposalId: String
    let proposal: DomainBrewReviewProposal
    let draftToken: String
    let source: ProposalHandoffSource
    let sourceBadge: String?
    var photoWallpaper: Bool = false
    let onCommitted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var grind: String
    @State private var curveExpectation: String
    @State private var taste: String
    @State private var nextAdjustment: String
    @State private var rating: Int?
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var isExpiredError: Bool = false
    @State private var hapticTick: Int = 0

    private static let quickFlavorTagKeys: [String] = [
        "review_tag_balanced",
        "review_tag_sweet",
        "review_tag_clean",
        "review_tag_body",
        "review_tag_sour",
        "review_tag_bitter",
        "review_tag_astringent",
    ]

    init(
        store: AppShellStore,
        proposalId: String,
        proposal: DomainBrewReviewProposal,
        draftToken: String,
        source: ProposalHandoffSource = .aiAdvisor,
        sourceBadge: String? = nil,
        photoWallpaper: Bool = false,
        onCommitted: @escaping () -> Void
    ) {
        self.store = store
        self.proposalId = proposalId
        self.proposal = proposal
        self.draftToken = draftToken
        self.source = source
        self.sourceBadge = sourceBadge
        self.photoWallpaper = photoWallpaper
        self.onCommitted = onCommitted

        _grind = State(initialValue: proposal.after.grind)
        _curveExpectation = State(initialValue: proposal.after.curveExpectation)
        _taste = State(initialValue: proposal.after.taste)
        _nextAdjustment = State(initialValue: proposal.after.nextAdjustment)
        _rating = State(initialValue: proposal.after.rating)
    }

    private var resolvedOriginLabel: String {
        if let sourceBadge, !sourceBadge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sourceBadge
        }
        return strings.bi(source.displayOriginZh, source.displayOriginEn)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    draftNoticeBanner

                    if let errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: isExpiredError ? "clock.badge.exclamationmark" : "exclamationmark.triangle.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(isExpiredError ? theme.preheatAmber : theme.alarm)
                                .padding(.top, 1)
                            Text(errorMessage)
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hoyiSurface(isExpiredError ? .semanticWarning : .semanticAlarm, photoWallpaper: photoWallpaper)
                        .accessibilityIdentifier(isExpiredError ? "ai_handoff_stale_banner" : "ai_review_draft_error_banner")
                    }

                    ratingSection.hoyiTypeBoundary()
                    flavorAndNotesSection.hoyiTypeBoundary()
                    saveActionButton.hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(theme.page)
            .hoyiHaptic(.selection, trigger: hapticTick)
            .navigationTitle(strings.bi("确认冲煮复盘草稿", "Confirm Brew Review Draft"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("取消", "Cancel")) {
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private var draftNoticeBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: source.isOpenMcp ? "network" : "sparkles")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.pressure)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.bi("\(resolvedOriginLabel) 复盘草稿预填", "Prefilled from \(resolvedOriginLabel) Review Draft"))
                    .hoyiTypography(.caption, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "你可以自由修改任意内容；点击下方「保存复盘笔记」后才会写入本杯记录。",
                    "Edit any field freely; changes are written only after you tap Save Review Notes."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private var ratingSection: some View {
        HoyiGroupedSection(
            title: strings("review_rating_label"),
            photoWallpaper: photoWallpaper
        ) {
            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        rating = star
                        hapticTick &+= 1
                    } label: {
                        Image(systemName: (rating ?? 0) >= star ? "star.fill" : "star")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle((rating ?? 0) >= star ? theme.preheatAmber : theme.muted)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiChrome)
                }
                Spacer(minLength: 4)
                if rating != nil {
                    Button(strings("bean_v3_rating_clear")) {
                        rating = nil
                    }
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.primary)
                    .hoyiTouchTarget()
                }
            }
        }
    }

    private var flavorAndNotesSection: some View {
        HoyiGroupedSection(
            title: strings("history_preview_personal_review"),
            photoWallpaper: photoWallpaper
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings("review_quick_tags_label"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(Self.quickFlavorTagKeys, id: \.self) { key in
                        let label = strings(key)
                        let selected = tasteContainsToken(label)
                        Button {
                            toggleFlavorTag(label)
                            hapticTick &+= 1
                        } label: {
                            Text(label)
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(selected ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    }
                }
            }

            noteField(label: strings("journal_grind"), placeholder: strings("journal_grind_hint"), text: $grind)
            noteField(label: strings("journal_taste"), placeholder: strings("journal_taste_hint"), text: $taste)
            noteField(label: strings("journal_next"), placeholder: strings("journal_next_hint"), text: $nextAdjustment)
            noteField(label: strings("journal_expectation"), placeholder: strings("journal_expectation_hint"), text: $curveExpectation)
        }
    }

    private var saveActionButton: some View {
        Button {
            Task { await commitReview() }
        } label: {
            HStack(spacing: 8) {
                if isSaving {
                    ProgressView().tint(theme.onPrimary)
                }
                Text(strings.bi("保存复盘笔记", "Save Review Notes"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
            }
            .frame(maxWidth: .infinity)
            .hoyiPrimaryTouchTarget()
        }
        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
        .disabled(isSaving || isExpiredError)
        .accessibilityIdentifier("ai_review_draft_save_button")
    }

    private func noteField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
        }
    }

    private func tasteContainsToken(_ token: String) -> Bool {
        let separators = CharacterSet(charactersIn: "、,，;；")
        let tokens = taste
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return tokens.contains(token)
    }

    private func toggleFlavorTag(_ tag: String) {
        let separators = CharacterSet(charactersIn: "、,，;；")
        var tokens = taste
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let idx = tokens.firstIndex(of: tag) {
            tokens.remove(at: idx)
        } else {
            tokens.append(tag)
        }
        taste = tokens.joined(separator: store.language == .chinese ? "、" : ", ")
    }

    private func commitReview() async {
        errorMessage = nil
        isExpiredError = false
        isSaving = true
        defer { isSaving = false }

        let edited = BrewJournalNotes(
            beanId: proposal.after.beanId,
            beanName: proposal.after.beanName,
            doseMg: proposal.after.doseMg,
            grind: grind.trimmingCharacters(in: .whitespacesAndNewlines),
            curveExpectation: curveExpectation.trimmingCharacters(in: .whitespacesAndNewlines),
            taste: taste.trimmingCharacters(in: .whitespacesAndNewlines),
            nextAdjustment: nextAdjustment.trimmingCharacters(in: .whitespacesAndNewlines),
            rating: rating,
            notesUpdatedAtMs: Int64(Date().timeIntervalSince1970 * 1_000)
        )

        do {
            let saved: Bool
            if source.isOpenMcp {
                saved = try await store.commitMcpBrewReviewDraft(
                    proposalId: proposalId,
                    shotId: proposal.shotId,
                    token: draftToken,
                    edited: edited
                )
            } else {
                saved = try await store.commitAiBrewReviewDraft(
                    proposalId: proposalId,
                    token: draftToken,
                    edited: edited
                )
            }
            if saved {
                onCommitted()
                dismiss()
            } else {
                isExpiredError = true
                errorMessage = AiEditorHandoffError.draftExpired(
                    zh: store.language == .chinese,
                    isOpenMcp: source.isOpenMcp
                ).localizedDescription
            }
        } catch {
            let mapped = AiEditorHandoffError.map(
                error,
                zh: store.language == .chinese,
                isOpenMcp: source.isOpenMcp
            )
            if case .draftExpired = mapped {
                isExpiredError = true
            }
            errorMessage = mapped.localizedDescription
        }
    }
}
