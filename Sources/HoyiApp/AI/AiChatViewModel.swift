import Foundation
import HoyiAI
import HoyiData
import Observation

/// Read-only calibrated video & telemetry bundle for the currently focused/scoped shot inside HOYI.AI.
struct AiActiveShotVideoVerificationContext: Sendable {
    let shotId: String
    let mediaRecord: ShotMediaRecord
    let videoURL: URL
    let shotDurationMs: Int64
    let shotPoints: [ShotPoint]
    let physicsSummary: ShotPhysicsSummary?
    let stageMarkers: [ShotStageMarker]

    var isCalibratedReady: Bool {
        mediaRecord.transferState == .ready
            && mediaRecord.calibrationState == .calibrated
            && mediaRecord.durationMs > 0
    }
}

/// Payload driving the in-place bottomless video moment slow-motion verification sheet inside HOYI.AI.
struct AiMomentReviewSheetPayload: Identifiable, Sendable {
    let id: String
    let initialMoment: ShotReviewVideoMoment
    let allMoments: [ShotReviewVideoMoment]
    let videoContext: AiActiveShotVideoVerificationContext
}

/// `@MainActor @Observable` view model driving the Universal HOYI.AI workbench subviews.
///
/// Wraps `AppAiCoordinator` and `AppShellStore` without holding any BLE or direct-write
/// authority, managing composer draft text, attachment staging, fast Provider/Model switching,
/// quick prompt templates, external-link confirmation alert state, dual-track OCR/offline
/// extraction triggers, and `contextShotId` request initialization.
@MainActor
@Observable
final class AiChatViewModel {
    // MARK: - Dependencies

    let store: AppShellStore
    let coordinator: AppAiCoordinator

    // MARK: - Composer & Modal UI State

    var draftText: String = ""
    var activePicker: AiComposerPickerKind? = nil
    var isImportingAttachment: Bool = false
    var composerNoticeMessage: String? = nil

    /// Pending safe public HTTP/HTTPS URL awaiting explicit user confirmation before `openURL`.
    var pendingExternalURL: URL? = nil

    /// Sheet / alert routing states consumable by `AiWorkbenchView`.
    var isShowingProviderManager: Bool = false
    var isShowingUsageSheet: Bool = false
    var isConfirmingNewSession: Bool = false
    var activeImageLightboxItem: AiImagePreviewLightboxItem? = nil
    var activeMomentReviewPayload: AiMomentReviewSheetPayload? = nil

    /// Calibrated bottomless video & telemetry bundle synchronized with `focusedShotId`.
    private(set) var activeShotVideoContext: AiActiveShotVideoVerificationContext? = nil

    private(set) var appliedRequestId: String? = nil

    private static let scopeDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    // MARK: - Init

    init(
        store: AppShellStore,
        coordinator: AppAiCoordinator,
        request: AiWorkbenchSheetRequest? = nil
    ) {
        self.store = store
        self.coordinator = coordinator
        if let request {
            if let prompt = request.initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
               !prompt.isEmpty {
                self.draftText = prompt
            }
            Task { @MainActor [weak self] in
                await self?.applyWorkbenchRequest(request)
            }
        }
    }

    // MARK: - Request & Context Initialization

    /// Applies an incoming `AiWorkbenchSheetRequest` (idempotent by `request.id`), routing
    /// per-shot vs global encrypted sessions, setting `contextShotId`, prefilling or optionally
    /// auto-sending the initial prompt on an empty shot session, or opening the requested sub-sheet.
    func applyWorkbenchRequest(_ request: AiWorkbenchSheetRequest) async {
        guard appliedRequestId != request.id else { return }
        appliedRequestId = request.id

        if let sessionShotId = request.sessionScopeShotId,
           ExtractionSamplesProjection.isValidShotId(sessionShotId) {
            await coordinator.switchToShotSession(shotId: sessionShotId)
        } else if let scopedShotId = request.contextShotId ?? request.completionShotId,
                  ExtractionSamplesProjection.isValidShotId(scopedShotId) {
            if coordinator.activeSessionScopeShotId != nil && !coordinator.isStreaming {
                await coordinator.switchToGlobalSession()
            }
            coordinator.setContextShotScope(scopedShotId)
        } else if coordinator.activeSessionScopeShotId != nil && !coordinator.isStreaming {
            await coordinator.switchToGlobalSession()
        }

        await refreshActiveShotVideoContext()

        let isPerShotWithExistingHistory = (request.sessionScopeShotId != nil) && !coordinator.transcript.isEmpty
        if isPerShotWithExistingHistory {
            if let initial = request.initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
               draftText.trimmingCharacters(in: .whitespacesAndNewlines) == initial {
                draftText = ""
            }
        } else if let prompt = request.initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !prompt.isEmpty {
            if draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draftText = prompt
            }
            if request.autoSendPromptIfEmpty,
               coordinator.transcript.isEmpty,
               coordinator.canSendCurrentTurn,
               coordinator.activeProfileHasApiKeyOrAllowedEmpty,
               coordinator.hasAcceptedConsentForActiveProfile {
                if let shotId = request.sessionScopeShotId ?? request.contextShotId {
                    _ = await coordinator.prepareShotVisualAttachments(forShotId: shotId, resetDismissed: false)
                }
                if coordinator.transcript.isEmpty && coordinator.canSendCurrentTurn && !trimmedDraftText.isEmpty {
                    await sendCurrentDraft()
                }
            }
        }

        switch request.initialSection {
        case .chat:
            break
        case .providerManager:
            isShowingProviderManager = true
        case .usage:
            isShowingUsageSheet = true
        }
    }

    var activeSessionScopeShotId: String? {
        coordinator.activeSessionScopeShotId
    }

    var contextShotId: String? {
        coordinator.activeContextShotId
    }

    var focusedShotId: String? {
        activeSessionScopeShotId ?? contextShotId
    }

    func contextShotLabel(zh: Bool) -> String? {
        guard let shotId = contextShotId else { return nil }
        if let entry = store.historyEntries.first(where: { $0.id == shotId }) {
            let curveName = store.resolveCurveDisplayName(for: entry.curveId)
                ?? (zh ? "指定单杯记录" : "Selected Shot")
            if let weightH = entry.weightHundredthsGram, weightH > 0 {
                let grams = String(format: "%.1fg", Double(weightH) / 100.0)
                return "\(curveName) · \(grams)"
            }
            return curveName
        }
        return zh ? "指定单杯记录" : "Selected Shot"
    }

    func activeSessionScopeLabel(zh: Bool) -> String? {
        guard let shotId = activeSessionScopeShotId else { return nil }
        if let entry = store.historyEntries.first(where: { $0.id == shotId }) {
            let curveName = store.resolveCurveDisplayName(for: entry.curveId)
                ?? (zh ? "单杯萃取" : "Espresso Shot")
            if entry.startedAtMs > 0 {
                let dateText = Self.scopeDateFormatter.string(
                    from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0)
                )
                return "\(curveName) · \(dateText)"
            }
            if let weightH = entry.weightHundredthsGram, weightH > 0 {
                return "\(curveName) · \(String(format: "%.1fg", Double(weightH) / 100.0))"
            }
            return curveName
        }
        return zh ? "指定单杯记录" : "Selected Shot"
    }

    func switchToShotSession(shotId: String) async {
        composerNoticeMessage = nil
        await coordinator.switchToShotSession(shotId: shotId)
        await refreshActiveShotVideoContext()
    }

    func switchToGlobalSession() async {
        composerNoticeMessage = nil
        await coordinator.switchToGlobalSession()
        await refreshActiveShotVideoContext()
    }

    func clearContextShotScope() {
        if activeSessionScopeShotId != nil {
            Task { @MainActor [weak self] in
                await self?.switchToGlobalSession()
            }
        } else {
            coordinator.setContextShotScope(nil)
            activeShotVideoContext = nil
        }
    }

    func refreshActiveShotVideoContext() async {
        guard let shotId = focusedShotId,
              ExtractionSamplesProjection.isValidShotId(shotId),
              let record = store.mediaRecord(forShotId: shotId),
              record.transferState == .ready,
              let videoURL = store.shotVideoFileURL(forShotId: shotId),
              FileManager.default.fileExists(atPath: videoURL.path) else {
            activeShotVideoContext = nil
            return
        }

        let points = await store.loadHistorySamples(id: shotId)
        let stageMarkers = await store.loadStageMarkers(forShotId: shotId)
        guard focusedShotId == shotId else { return }

        let entry = store.historyEntries.first(where: { $0.id == shotId })
        let curveRef = entry.flatMap { store.physicsCurveReference(for: $0.curveId) }
        let physicsSummary = points.isEmpty
            ? nil
            : ShotPhysicsDiagnostics.analyze(points: points, curve: curveRef).summary
        let shotDurationMs = entry?.elapsedMs
            ?? points.map(\.elapsedMs).max()
            ?? record.durationMs

        activeShotVideoContext = AiActiveShotVideoVerificationContext(
            shotId: shotId,
            mediaRecord: record,
            videoURL: videoURL,
            shotDurationMs: shotDurationMs,
            shotPoints: points,
            physicsSummary: physicsSummary,
            stageMarkers: stageMarkers
        )
    }

    // MARK: - Provider, Model & Reasoning Projections

    var isMockMode: Bool { coordinator.isMockMode }
    var profiles: [AiProviderProfile] { coordinator.profiles }
    var activeProfile: AiProviderProfile { coordinator.activeProfile }
    var activeProfileId: String { coordinator.activeProfileId }
    var activeModelId: String { coordinator.activeModelId }
    var activeCapabilities: AiProviderCapabilities { coordinator.activeCapabilities }
    var supportsVision: Bool { coordinator.supportsVision }
    var supportsReasoningEffort: Bool { coordinator.supportsReasoningEffort }
    var supportsWebSearch: Bool { coordinator.supportsWebSearch }
    var supportsCloudOcr: Bool { coordinator.supportsCloudOcr }
    var effectiveDocumentExtractionMode: AiDocumentExtractionMode { coordinator.effectiveDocumentExtractionMode }
    var reasoningEffort: AiReasoningEffort { coordinator.reasoningEffort }
    var availableToolCount: Int { coordinator.availableToolCount }
    var activeProfileHasApiKeyOrAllowedEmpty: Bool { coordinator.activeProfileHasApiKeyOrAllowedEmpty }
    var hasAcceptedConsentForActiveProfile: Bool { coordinator.hasAcceptedConsentForActiveProfile }

    var deepSeekProfile: AiProviderProfile? {
        if activeProfile.protocolKind == .deepseekOfficial {
            return activeProfile
        }
        return profiles.first(where: { $0.protocolKind == .deepseekOfficial })
    }

    var activeDisplayModelTitle: String {
        if activeProfile.protocolKind == .deepseekOfficial,
           let curated = AiDeepSeekModel.fromWire(activeProfile.modelId) {
            return curated.displayName
        }
        return activeProfile.name
    }

    var activeCompactModelTitle: String {
        if activeProfile.protocolKind == .deepseekOfficial,
           let curated = AiDeepSeekModel.fromWire(activeProfile.modelId) {
            switch curated {
            case .flash: return "Flash"
            case .v4Pro: return "V4 Pro"
            }
        }
        return activeProfile.name
    }

    // MARK: - Session, Transcript & Stream Projections

    var transcript: [AiTranscriptMessage] { coordinator.transcript }
    var sessionGeneration: UInt64 { coordinator.sessionGeneration }
    var sessionLockReason: AiSessionUnreadableReason? { coordinator.sessionLockReason }
    var isStreaming: Bool { coordinator.isStreaming }
    var streamPreview: AiStreamPreview { coordinator.streamPreview }
    var estimatedContextTokens: Int { coordinator.estimatedContextTokens }
    var contextBudgetTokens: Int { coordinator.contextBudgetTokens }
    var compactionThresholdTokens: Int { coordinator.compactionThresholdTokens }
    var presentedCurveCards: [AiCurveRecommendationCard] { coordinator.presentedCurveCards }
    var displayedCurveProposals: [AiDisplayedCurveProposal] { coordinator.displayedCurveProposals }
    var displayedActionProposals: [AiDisplayedActionProposal] { coordinator.displayedActionProposals }
    var draftAttachments: [AiPreparedAttachment] { coordinator.draftAttachments }
    var documentDrafts: [AiPreparedAttachment] {
        coordinator.draftAttachments.filter { $0.kind == .document }
    }
    var isExtractingDocument: Bool { coordinator.isExtractingDocument }
    var hasUnreadyDocumentDrafts: Bool { coordinator.hasUnreadyDocumentDrafts }
    var hasVisionBlockedImageDrafts: Bool { coordinator.hasVisionBlockedImageDrafts }
    var lastFailure: AiFailure? { coordinator.lastFailure }
    var lastErrorMessage: String? { coordinator.lastErrorMessage }

    var remainingAttachmentSlots: Int {
        max(0, AiAttachmentPolicy.maxAttachmentsPerTurn - draftAttachments.count)
    }

    var canAddMoreAttachments: Bool {
        remainingAttachmentSlots > 0 && !isStreaming && !isImportingAttachment
    }

    var trimmedDraftText: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasSendableInput: Bool {
        !trimmedDraftText.isEmpty || !draftAttachments.isEmpty
    }

    var canSend: Bool {
        coordinator.canSendCurrentTurn && hasSendableInput && !isImportingAttachment
    }

    var quickTemplates: [AiQuickPromptTemplate] {
        AiPromptTemplates.quickTemplates
    }

    // MARK: - Provider, Model & Reasoning Actions

    func switchProfile(id: String) async {
        composerNoticeMessage = nil
        await coordinator.switchActiveProfile(id: id)
    }

    func switchDeepSeekModel(_ model: AiDeepSeekModel) async {
        composerNoticeMessage = nil
        guard let target = deepSeekProfile else { return }
        if activeProfile.id != target.id {
            await coordinator.switchActiveProfile(id: target.id)
        }
        await coordinator.switchActiveModel(profileId: target.id, modelId: model.rawValue)
    }

    func switchModel(profileId: String, modelId: String) async {
        composerNoticeMessage = nil
        await coordinator.switchActiveModel(profileId: profileId, modelId: modelId)
    }

    func setReasoningEffort(_ effort: AiReasoningEffort) async {
        await coordinator.setReasoningEffort(effort)
    }

    // MARK: - Composer, Templates & Turn Control

    func applyQuickTemplate(_ template: AiQuickPromptTemplate, language: AppLanguage) {
        let zh = (language == .chinese)
        if template.requiresVision && !supportsVision {
            // Hard invariant: never silently switch away from a text-only model.
            composerNoticeMessage = zh
                ? "当前所选模型为纯文本模式，不支持曲线截图识别。请手动切换至支持视觉的模型后再试。"
                : "The selected model is text-only and does not support screenshot recognition. Switch to a vision-capable model first."
            return
        }
        composerNoticeMessage = nil
        draftText = zh ? template.promptZh : template.promptEn
    }

    func sendCurrentDraft(mockProposalDomain: AiMockDemoProposalDomain? = nil) async {
        guard canSend || (isMockMode && mockProposalDomain != nil && coordinator.canSendCurrentTurn) else {
            return
        }
        composerNoticeMessage = nil
        let outgoing = trimmedDraftText
        let backup = draftText
        draftText = ""
        await coordinator.sendMessage(
            outgoing,
            contextShotId: coordinator.activeContextShotId,
            mockProposalDomain: mockProposalDomain
        )
        // If pre-flight validation rejected the turn before sending, restore the user's draft text.
        if coordinator.lastFailure != nil && !coordinator.isStreaming && coordinator.transcript.last?.text != outgoing {
            if draftText.isEmpty {
                draftText = backup
            }
        }
    }

    func cancelActiveTurn() async {
        await coordinator.cancelActiveTurn()
    }

    func startNewSession() async {
        composerNoticeMessage = nil
        draftText = ""
        await coordinator.startNewSession()
    }

    @discardableResult
    func preserveUnreadableSession() async -> Bool {
        composerNoticeMessage = nil
        return await coordinator.preserveUnreadableSession()
    }

    func clearError() {
        composerNoticeMessage = nil
        coordinator.clearError()
    }

    func acceptActiveProfileConsent() async {
        await coordinator.acceptConsent(forProfileId: activeProfileId)
    }

    // MARK: - Attachments & Dual-Track OCR / Offline Extraction

    func openPicker(_ kind: AiComposerPickerKind, language: AppLanguage) {
        let zh = (language == .chinese)
        guard canAddMoreAttachments else {
            composerNoticeMessage = zh
                ? "每轮最多附加 \(AiAttachmentPolicy.maxAttachmentsPerTurn) 个附件。"
                : "You can attach up to \(AiAttachmentPolicy.maxAttachmentsPerTurn) items per turn."
            return
        }
        if (kind == .camera || kind == .photoLibrary) && !supportsVision {
            composerNoticeMessage = zh
                ? "当前模型不支持图片识别，已禁用拍照与相册。请切换支持视觉的模型，或改用文档附件。"
                : "The selected model does not support images. Switch to a vision-capable model or attach a document instead."
            return
        }
        if kind == .camera && !AiCameraPickerBridge.isCameraAvailable {
            composerNoticeMessage = AiPickerBridgeError.cameraUnavailable.localizedMessage(zh: zh)
            return
        }
        composerNoticeMessage = nil
        activePicker = kind
    }

    func stagePickedImages(_ images: [AiPickedImagePayload]) async {
        activePicker = nil
        guard !images.isEmpty else { return }
        isImportingAttachment = true
        composerNoticeMessage = nil
        defer { isImportingAttachment = false }

        for item in images.prefix(remainingAttachmentSlots) {
            _ = await coordinator.stageImageAttachment(data: item.data, displayName: item.displayName)
        }
    }

    func stagePickedDocument(_ document: AiPickedDocumentPayload) async {
        activePicker = nil
        isImportingAttachment = true
        composerNoticeMessage = nil
        defer { isImportingAttachment = false }

        if document.isTextDocument {
            _ = await coordinator.stageTextAttachment(
                data: document.data,
                displayName: document.displayName,
                fileExtension: document.fileExtension
            )
        } else {
            _ = await coordinator.stageDocumentAttachment(
                data: document.data,
                displayName: document.displayName,
                fileExtension: document.fileExtension
            )
        }
    }

    func stageMockDemoDocument(
        fileName: String = "recipe-guide.pdf",
        format: AiAttachmentDocumentFormat = .pdf
    ) async {
        guard isMockMode else { return }
        composerNoticeMessage = nil
        _ = await coordinator.stageMockDemoDocument(fileName: fileName, format: format)
    }

    func handlePickerError(_ error: AiPickerBridgeError, language: AppLanguage) {
        activePicker = nil
        composerNoticeMessage = error.localizedMessage(zh: language == .chinese)
    }

    func confirmCloudOcr(attachmentId: String) async {
        composerNoticeMessage = nil
        await coordinator.confirmCloudOcr(attachmentId: attachmentId)
    }

    func extractDocumentLocally(attachmentId: String) async {
        composerNoticeMessage = nil
        await coordinator.extractDocumentLocally(attachmentId: attachmentId)
    }

    func removeDraftAttachment(id: String) async {
        composerNoticeMessage = nil
        await coordinator.removeDraftAttachment(id: id)
    }

    func clearDraftAttachments() async {
        composerNoticeMessage = nil
        await coordinator.clearDraftAttachments()
    }

    // MARK: - External Link Safety Confirmation

    /// Re-verifies the target URL with `AiWebSearch.safeUrl` before staging the confirmation alert.
    func requestOpenExternalURL(_ url: URL) {
        guard let verified = AiWebSearch.safeUrl(url.absoluteString) else {
            return
        }
        pendingExternalURL = verified
    }

    func consumeConfirmedExternalURL() -> URL? {
        let target = pendingExternalURL
        pendingExternalURL = nil
        return target
    }

    func cancelExternalURLConfirmation() {
        pendingExternalURL = nil
    }

    // MARK: - Proposals & Workbench Close Routing

    @discardableResult
    func openCurveProposalInEditor(id: String) async -> Bool {
        await coordinator.openCurveProposalInEditor(id: id)
    }

    @discardableResult
    func openActionProposalInEditor(id: String) async -> Bool {
        await coordinator.openActionProposalInEditor(id: id)
    }

    @discardableResult
    func applyDirectActionProposal(id: String, selectedIds: Set<String>? = nil) async -> Bool {
        await coordinator.applyDirectActionProposal(id: id, selectedIds: selectedIds)
    }

    @discardableResult
    func undoDirectActionProposal(id: String) async -> Bool {
        await coordinator.undoDirectActionProposal(id: id)
    }

    func cancelCurveProposal(id: String) async {
        await coordinator.cancelCurveProposal(id: id)
    }

    func cancelActionProposal(id: String) async {
        await coordinator.cancelActionProposal(id: id)
    }

    func openRecommendedCurveInExtraction(curveId: String) async {
        await store.openRecommendedCurveInExtraction(curveId: curveId)
    }

    func closeWorkbench() {
        store.closeAiWorkbench()
    }
}
