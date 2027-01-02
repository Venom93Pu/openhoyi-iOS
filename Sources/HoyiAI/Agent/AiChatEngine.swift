import Foundation
import HoyiData
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Input bundle for a single user chat turn submitted to `AiChatEngine`.
public struct AiTurnInput: Equatable, Sendable, CustomStringConvertible {
    public let text: String
    public let images: [AiInlineImagePayload]
    public let textAttachmentContents: [String]
    public let availableImageIds: Set<String>
    public let selectedHistoryId: String?
    public let authorizedShotId: String?
    public let thinkingEnabled: Bool
    public let reasoningEffort: AiReasoningEffort
    public let localeIsZh: Bool
    public let attachmentPreviews: [AiTranscriptAttachmentRef]

    public init(
        text: String,
        images: [AiInlineImagePayload] = [],
        textAttachmentContents: [String] = [],
        availableImageIds: Set<String> = [],
        selectedHistoryId: String? = nil,
        authorizedShotId: String? = nil,
        thinkingEnabled: Bool = true,
        reasoningEffort: AiReasoningEffort = .defaultEffort,
        localeIsZh: Bool = true,
        attachmentPreviews: [AiTranscriptAttachmentRef] = []
    ) {
        self.text = text
        self.images = images
        self.textAttachmentContents = textAttachmentContents
        self.availableImageIds = availableImageIds
        self.selectedHistoryId = selectedHistoryId
        self.authorizedShotId = authorizedShotId
        self.thinkingEnabled = thinkingEnabled
        self.reasoningEffort = reasoningEffort
        self.localeIsZh = localeIsZh
        self.attachmentPreviews = attachmentPreviews
    }

    public var description: String {
        "AiTurnInput(textChars=\(text.count), images=\(images.count), textAttachments=\(textAttachmentContents.count), previews=\(attachmentPreviews.count), thinking=\(thinkingEnabled))"
    }
}

/// Final persisted outcome returned after a completed (or length-truncated partial) turn.
public struct AiTurnOutcome: Equatable, Sendable, CustomStringConvertible {
    public let profileId: String
    public let modelId: String
    public let assistantMessage: AiTranscriptMessage
    public let isPartial: Bool
    public let didCompact: Bool
    public let compactionDegradation: AiCompactionDegradationMode?
    public let usage: AiTokenUsage
    public let session: AiChatSessionSnapshot

    public init(
        profileId: String,
        modelId: String,
        assistantMessage: AiTranscriptMessage,
        isPartial: Bool,
        didCompact: Bool,
        compactionDegradation: AiCompactionDegradationMode? = nil,
        usage: AiTokenUsage,
        session: AiChatSessionSnapshot
    ) {
        self.profileId = profileId
        self.modelId = modelId
        self.assistantMessage = assistantMessage
        self.isPartial = isPartial
        self.didCompact = didCompact
        self.compactionDegradation = compactionDegradation
        self.usage = usage
        self.session = session
    }

    public var description: String {
        "AiTurnOutcome(profile=\(profileId), model=\(modelId), partial=\(isPartial), compacted=\(didCompact), degraded=\(compactionDegradation?.rawValue ?? "none"), tokens=\(usage.totalTokens))"
    }
}

/// Load state of the active `(profileId, modelId)` encrypted session slot.
public enum AiSessionState: Equatable, Sendable {
    case empty
    case ready(AiChatSessionSnapshot)
    case locked(AiSessionUnreadableReason)
}

/// Multi-provider canonical chat engine orchestrating:
/// - Active `AiProviderProfile` resolution to its matching native wire-protocol adapter
///   (`deepseekOfficial`, `openAICompatible`, `anthropicNative`, `geminiNative`)
/// - Strict `supportsVision` image gating (blocking images when `false`, e.g. `deepseek-v4-pro`,
///   with zero silent fallback or `GET /models` probes)
/// - `AiSessionStore.hasTurnHeadroom` & fail-closed locked-session guard
/// - Lossless 200k compaction with atomic checkpoint persistence (`.compactFailed` preserves 100% history)
/// - Multi-step tool loop (unlimited by default via `AiRequestBudgetConfiguration.unlimited`, with
///   180s per-request read timeout and optional explicit bounds when configured)
/// - Atomic profile/model switching cancelling pending proposals first and incrementing ONLY `revision`
///   (preserving every profile's `credentialEpoch` and encrypted session slots)
/// - Instant `cancelActiveTurn()` cancellation
public actor AiChatEngine {
    private final class TurnCancelGate: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var onCancelHooks: [UUID: @Sendable () -> Void] = [:]

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func registerOnCancel(_ hook: @escaping @Sendable () -> Void) -> UUID {
            let id = UUID()
            let alreadyCancelled = lock.withLock { () -> Bool in
                if cancelled { return true }
                onCancelHooks[id] = hook
                return false
            }
            if alreadyCancelled {
                hook()
            }
            return id
        }

        func unregisterOnCancel(_ id: UUID) {
            _ = lock.withLock {
                onCancelHooks.removeValue(forKey: id)
            }
        }

        func cancel() {
            let hooks = lock.withLock { () -> [@Sendable () -> Void] in
                guard !cancelled else { return [] }
                cancelled = true
                let snapshot = Array(onCancelHooks.values)
                onCancelHooks.removeAll()
                return snapshot
            }
            for hook in hooks {
                hook()
            }
        }
    }

    public let profileStore: AiProviderProfileStore
    public let keyStore: AiKeyStore
    public let sessionStore: AiSessionStore
    public let usageStore: AiUsageStore
    public let transport: AiSafeTransport
    public let toolExecutor: any AiToolExecutor
    public let proposalCoordinators: AiProposalSessionCoordinators
    public let diagnostics: AiDiagnosticRecorder

    private let adapterProvider: @Sendable (AiProviderProtocol) -> any AiProviderWireAdapter
    private let budgetConfiguration: AiRequestBudgetConfiguration
    private let nowSeconds: @Sendable () -> TimeInterval
    private let nowMs: @Sendable () -> Int64
    private let compactionTimeoutSeconds: TimeInterval
    private let compactionReadTimeoutSeconds: TimeInterval
    private let compactionCooldown: AiCompactionCooldown

    public private(set) var activeSessionScopeShotId: String? = nil

    private var activeSession: AiChatSessionSnapshot?
    private var preview: AiStreamPreview = AiStreamPreview()
    private var activeCancelGate: TurnCancelGate?
    private var turnSequence: UInt64 = 0

    public init(
        profileStore: AiProviderProfileStore,
        keyStore: AiKeyStore,
        sessionStore: AiSessionStore,
        usageStore: AiUsageStore,
        transport: AiSafeTransport,
        toolExecutor: any AiToolExecutor,
        proposalCoordinators: AiProposalSessionCoordinators = AiProposalSessionCoordinators(),
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        budgetConfiguration: AiRequestBudgetConfiguration = .unlimited,
        compactionTimeoutSeconds: TimeInterval = AiChatPolicy.compactionTimeoutSeconds,
        compactionReadTimeoutSeconds: TimeInterval = AiChatPolicy.compactionReadTimeoutSeconds,
        compactionCooldown: AiCompactionCooldown = AiCompactionCooldown(),
        adapterProvider: (@Sendable (AiProviderProtocol) -> any AiProviderWireAdapter)? = nil,
        nowSeconds: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.profileStore = profileStore
        self.keyStore = keyStore
        self.sessionStore = sessionStore
        self.usageStore = usageStore
        self.transport = transport
        self.toolExecutor = toolExecutor
        self.proposalCoordinators = proposalCoordinators
        self.diagnostics = diagnostics
        self.budgetConfiguration = budgetConfiguration
        self.compactionTimeoutSeconds = compactionTimeoutSeconds
        self.compactionReadTimeoutSeconds = compactionReadTimeoutSeconds
        self.compactionCooldown = compactionCooldown
        self.adapterProvider = adapterProvider ?? { protocolKind in
            AiWireAdapterFactory.makeAdapter(for: protocolKind, transport: transport)
        }
        self.nowSeconds = nowSeconds
        self.nowMs = nowMs
    }

    // MARK: - Session & Selection Lifecycle

    public func currentSessionScopeShotId() -> String? {
        activeSessionScopeShotId
    }

    public func currentPreview() -> AiStreamPreview {
        preview
    }

    public func activeSessionSnapshot() -> AiChatSessionSnapshot? {
        activeSession
    }

    /// Loads the encrypted session slot for the currently active `(profileId, modelId)` and
    /// optional per-shot scope (`shotScopeId == nil` loads the global slot).
    public func loadActiveSession(shotScopeId: String? = nil) async throws -> AiSessionState {
        let profile = await profileStore.activeProfile()
        return try await loadSlot(for: profile, shotScopeId: shotScopeId)
    }

    /// Durably archives and verifies an unreadable encrypted session slot so a fresh session can open.
    @discardableResult
    public func preserveUnreadableSession(shotScopeId: String? = nil) async throws -> URL {
        cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        let profile = await profileStore.activeProfile()
        let preservedURL = try await sessionStore.preserveUnreadable(
            forProfileId: profile.id,
            modelId: profile.modelId,
            shotScopeId: shotScopeId,
            atMs: nowMs()
        )
        activeSessionScopeShotId = shotScopeId
        compactionCooldown.clear(scopeKey: Self.compactionScopeKey(profile: profile, shotScopeId: shotScopeId))
        activeSession = AiChatSessionSnapshot(
            profileId: profile.id,
            modelId: profile.modelId,
            updatedAtMs: nowMs()
        )
        preview = AiStreamPreview()
        return preservedURL
    }

    /// Clears the active readable session slot ("New Chat") after cancelling any active turn and proposals.
    public func startNewSession(shotScopeId: String? = nil) async throws {
        cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        let profile = await profileStore.activeProfile()
        try await sessionStore.clearReadableSlot(
            forProfileId: profile.id,
            modelId: profile.modelId,
            shotScopeId: shotScopeId
        )
        activeSessionScopeShotId = shotScopeId
        compactionCooldown.clear(scopeKey: Self.compactionScopeKey(profile: profile, shotScopeId: shotScopeId))
        activeSession = AiChatSessionSnapshot(
            profileId: profile.id,
            modelId: profile.modelId,
            updatedAtMs: nowMs()
        )
        preview = AiStreamPreview()
    }

    /// Atomically switches the active Provider Profile:
    /// 1. Cancels any in-flight turn immediately.
    /// 2. Cancels all pending unconfirmed proposals.
    /// 3. Commits active profile change (increments ONLY `revision`, NEVER rotates `credentialEpoch`).
    /// 4. Loads the target profile's intact encrypted session slot for the current scope.
    public func switchActiveProfile(id: String) async throws -> (profile: AiProviderProfile, sessionState: AiSessionState) {
        cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        let target = try await profileStore.setActiveProfile(id: id)
        let state = try await loadSlot(for: target, shotScopeId: activeSessionScopeShotId)
        return (target, state)
    }

    /// Atomically switches the active model on a profile:
    /// 1. Cancels any in-flight turn immediately.
    /// 2. Cancels all pending unconfirmed proposals.
    /// 3. Commits active model change (increments ONLY `revision`, NEVER rotates `credentialEpoch`).
    /// 4. Loads the target `(profileId, modelId)` intact encrypted session slot for the current scope.
    public func switchActiveModel(
        profileId: String,
        modelId: String
    ) async throws -> (profile: AiProviderProfile, sessionState: AiSessionState) {
        cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        let updated = try await profileStore.setActiveModel(profileId: profileId, modelId: modelId)
        let state = try await loadSlot(for: updated, shotScopeId: activeSessionScopeShotId)
        return (updated, state)
    }

    /// Immediately cancels any active streaming/compacting/tool-executing turn.
    public func cancelActiveTurn() {
        turnSequence &+= 1
        activeCancelGate?.cancel()
        activeCancelGate = nil
        if preview.phase != .idle && preview.phase != .completed {
            preview.phase = .idle
            preview.isCompacting = false
        }
    }

    // MARK: - Main Multi-Provider Turn Execution

    public func sendTurn(
        _ input: AiTurnInput,
        onPreview: (@Sendable (AiStreamPreview) -> Void)? = nil
    ) async throws -> AiTurnOutcome {
        // Abort any previously active turn before starting a fresh turn.
        cancelActiveTurn()
        turnSequence &+= 1
        let myTurnSequence = turnSequence
        let cancelGate = TurnCancelGate()
        activeCancelGate = cancelGate

        let expectedRevision = keyStore.revision
        let mutationToken = keyStore.observeMutation { _ in
            cancelGate.cancel()
        }
        defer {
            keyStore.removeObserver(mutationToken)
            if self.turnSequence == myTurnSequence {
                self.activeCancelGate = nil
            }
        }

        let keyStoreRef = keyStore
        let sendPermit: @Sendable () -> Bool = {
            !cancelGate.isCancelled && keyStoreRef.isCurrent(revision: expectedRevision)
        }

        func checkNotCancelled() throws {
            if Task.isCancelled || !sendPermit() {
                throw AiFailure(kind: .cancelled)
            }
        }

        try checkNotCancelled()

        // 1. Resolve active profile & enforce hard pre-flight capability/size gates (zero network).
        let profile = await profileStore.activeProfile()
        let capabilities = profile.capabilities

        if !input.images.isEmpty && !AiModelPolicy.supportsVision(for: profile) {
            throw AiFailure(kind: .visionUnsupported)
        }

        let composedText = Self.composeUserText(
            prompt: input.text,
            textAttachments: input.textAttachmentContents
        )
        guard !composedText.isEmpty || !input.images.isEmpty else {
            throw AiFailure(kind: .badRequest, providerReason: .invalidRequest)
        }
        guard composedText.utf8.count <= AiChatPolicy.maxInputBytes else {
            throw AiFailure(kind: .inputTooLarge)
        }

        let turnImageBytes = input.images.reduce(0) { $0 + $1.estimatedDecodedBytes }
        guard turnImageBytes <= AiContextPolicy.hardInlineImageBytes else {
            throw AiFailure(kind: .inputTooLarge)
        }

        // 2. Load active session slot for the current scope (fail-closed if unreadable) & verify write headroom.
        let targetShotScopeId = activeSessionScopeShotId
        var workingSession = try await loadOrInitializeMutableSession(
            for: profile,
            shotScopeId: targetShotScopeId
        )
        let hasHeadroom = await sessionStore.hasTurnHeadroom(
            forProfileId: profile.id,
            modelId: profile.modelId,
            shotScopeId: targetShotScopeId
        )
        guard hasHeadroom else {
            throw AiFailure(kind: .storage)
        }
        guard workingSession.transcript.count + 2 <= AiChatPolicy.maxTranscriptRows,
              workingSession.totalTranscriptChars + composedText.utf16.count <= AiChatPolicy.maxTranscriptChars else {
            throw AiFailure(kind: .storage)
        }

        let userMessage = AiCanonicalMessage(
            role: .user,
            text: composedText,
            images: input.images
        )
        let systemPrompt = AiPromptTemplates.buildSystemPrompt(
            capabilities: capabilities,
            selectedHistoryId: input.selectedHistoryId,
            localeIsZh: input.localeIsZh
        )
        let adapter = adapterProvider(profile.protocolKind)

        let contextWindow = AiModelPolicy.effectiveWorkingContextTokens(for: profile)
        let workingBudget = AiContextPolicy.workingBudgetTokens(for: contextWindow)
        let assessment = AiContextCompactor.assess(
            profile: profile,
            systemPrompt: systemPrompt,
            history: workingSession.protocolHistory,
            pendingUserMessage: userMessage,
            pendingTextAttachmentBytes: input.textAttachmentContents.map { $0.utf8.count }
        )

        var currentPreview = AiStreamPreview(
            phase: .thinking,
            maxToolCalls: budgetConfiguration.maxToolCalls,
            maxWebSearches: capabilities.supportsWebSearch ? budgetConfiguration.maxWebSearches : 0,
            estimatedContextTokens: assessment.estimatedTokens,
            contextBudgetTokens: workingBudget,
            isCompacting: false,
            startedAtMs: nowMs()
        )
        preview = currentPreview
        onPreview?(currentPreview)

        // 3. Execute resilient compaction BEFORE main turn if soft/hard threshold fired.
        var didCompact = false
        var compactionDegradation: AiCompactionDegradationMode? = nil
        var totalUsage = AiTokenUsage()
        var totalRequestsLogged: Int64 = 0

        if assessment.shouldCompact {
            try checkNotCancelled()
            let snapshotBeforeCompaction = workingSession
            let sessionStoreRef = sessionStore
            let timestampProvider = nowMs
            let scopeKey = Self.compactionScopeKey(profile: profile, shotScopeId: targetShotScopeId)
            let visibleCount = workingSession.transcript.filter { $0.role == .user || $0.role == .assistant }.count
            let previewBoxForCompaction = PreviewStreamBridge(initial: currentPreview, onPreview: onPreview)

            let compactionOutcome = try await Self.runCancellable(gate: cancelGate) {
                try await AiContextCompactor.prepareOrDegrade(
                    history: snapshotBeforeCompaction.protocolHistory,
                    visibleMessageCount: visibleCount,
                    scopeKey: scopeKey,
                    profile: profile,
                    systemPrompt: systemPrompt,
                    pendingUserMessage: userMessage,
                    pendingTextAttachmentBytes: input.textAttachmentContents.map { $0.utf8.count },
                    adapter: adapter,
                    expectedRevision: expectedRevision,
                    sendPermit: sendPermit,
                    diagnostics: self.diagnostics,
                    cooldown: self.compactionCooldown,
                    timeoutSeconds: self.compactionTimeoutSeconds,
                    readTimeoutSeconds: self.compactionReadTimeoutSeconds,
                    onCompactionStarted: {
                        previewBoxForCompaction.markCompacting(true)
                    }
                ) { compactedHistory, _ in
                    guard !Task.isCancelled, sendPermit() else {
                        throw AiFailure(kind: .cancelled)
                    }
                    var checkpoint = snapshotBeforeCompaction
                    checkpoint.protocolHistory = compactedHistory
                    checkpoint.updatedAtMs = timestampProvider()
                    let encoded = try checkpoint.encodedData()
                    try await sessionStoreRef.save(
                        payload: encoded,
                        forProfileId: profile.id,
                        modelId: profile.modelId,
                        shotScopeId: targetShotScopeId
                    )
                }
            }

            currentPreview = previewBoxForCompaction.snapshot()
            workingSession.protocolHistory = compactionOutcome.history
            compactionDegradation = compactionOutcome.degraded
            if compactionOutcome.didCompact {
                workingSession.updatedAtMs = nowMs()
                if activeSessionScopeShotId == targetShotScopeId {
                    activeSession = workingSession
                }
                didCompact = true
            }
            if compactionOutcome.degraded == nil && compactionOutcome.didCompact {
                totalRequestsLogged += 1
                if let compUsage = compactionOutcome.usage {
                    totalUsage.inputTokens += compUsage.inputTokens
                    totalUsage.outputTokens += compUsage.outputTokens
                    totalUsage.reasoningTokens += compUsage.reasoningTokens
                }
            }

            currentPreview.isCompacting = false
            currentPreview.phase = .thinking
            currentPreview.estimatedContextTokens = AiContextCompactor.estimateContextTokens(
                systemPrompt: systemPrompt,
                messages: workingSession.protocolHistory.messages,
                pendingUserMessage: userMessage,
                pendingTextAttachmentBytes: input.textAttachmentContents.map { $0.utf8.count },
                reportedInputTokens: workingSession.protocolHistory.lastReportedInputTokens,
                reportedOutputTokens: workingSession.protocolHistory.lastReportedOutputTokens
            )
            preview = currentPreview
            onPreview?(currentPreview)
        }

        // Enforce hard inline image cap after compaction.
        let postCompactionImageBytes = workingSession.protocolHistory.inlineImageBytes + turnImageBytes
        guard postCompactionImageBytes <= AiContextPolicy.hardInlineImageBytes else {
            throw AiFailure(kind: .inputTooLarge)
        }

        // 4. Prepare per-turn tool state & request budget.
        await toolExecutor.beginTurn()
        await proposalCoordinators.beginTurn()
        let budget = AiRequestBudget(configuration: budgetConfiguration, nowSeconds: nowSeconds)
        let toolDeclarations = toolExecutor.toolDeclarations(for: capabilities)

        var workingHistory = workingSession.protocolHistory
        try workingHistory.append(userMessage)

        let toolScope = AiReadOnlyToolScope(
            selectedHistoryId: input.selectedHistoryId,
            authorizedShotId: input.authorizedShotId,
            availableImageIds: input.availableImageIds,
            capturedAtEpochMs: nowMs()
        )

        var finalAnswerText = ""
        var finalReasoningText: String?
        var finalIsPartial = false
        var turnWebSearchesUsed: Int64 = 0
        var toolBudgetExhausted = (await budget.remainingToolCalls()) == 0
        var succeededStoredReadSignatures: Set<String> = []
        var consecutiveErrorCountsByTool: [String: Int] = [:]
        var fullExtractionHistoryTotal: Int? = nil

        // 5. Multi-step tool loop (unlimited by default; graceful final synthesis pass when an explicit tool budget is reached).
        while true {
            try checkNotCancelled()
            try await budget.consumeModelRequest()
            let remainingTimeout = try await budget.remainingWallTimeoutSeconds()
            let requestTimeoutSeconds = remainingTimeout ?? AiChatPolicy.readTimeoutSeconds

            let budgetSnap = await budget.snapshot()
            currentPreview.modelRequestsUsed = budgetSnap.modelRequestsUsed
            currentPreview.phase = input.thinkingEnabled && capabilities.supportsReasoningEffort ? .thinking : .answering
            preview = currentPreview
            onPreview?(currentPreview)

            let effectiveTools: [AiCanonicalToolDeclaration] = toolBudgetExhausted ? [] : toolDeclarations
            let effectiveSystemPrompt: String = toolBudgetExhausted
                ? Self.appendToolBudgetFinalizationNotice(to: systemPrompt, localeIsZh: input.localeIsZh)
                : systemPrompt
            let turnRequest = AiCanonicalTurnRequest(
                profile: profile,
                modelId: profile.modelId,
                systemPrompt: effectiveSystemPrompt,
                messages: workingHistory.messages,
                tools: effectiveTools,
                thinkingEnabled: input.thinkingEnabled && capabilities.supportsReasoningEffort,
                reasoningEffort: input.reasoningEffort,
                maxTokens: AiChatPolicy.defaultChatMaxTokens,
                timeoutSeconds: requestTimeoutSeconds,
                maxResponseBytes: AiChatPolicy.maxResponseBytes,
                allowPreWriteRetry: true,
                expectJSONObject: false
            )

            let previewBox = PreviewStreamBridge(initial: currentPreview, onPreview: onPreview)
            let completion = try await Self.runCancellable(gate: cancelGate) {
                try await adapter.streamTurn(
                    turnRequest,
                    expectedRevision: expectedRevision,
                    sendPermit: sendPermit
                ) { event in
                    previewBox.handle(event)
                }
            }
            currentPreview = previewBox.snapshot()
            preview = currentPreview

            try checkNotCancelled()
            totalRequestsLogged += 1
            if let usage = completion.usage {
                totalUsage.inputTokens += usage.inputTokens
                totalUsage.outputTokens += usage.outputTokens
                totalUsage.reasoningTokens += usage.reasoningTokens
                workingHistory.recordReportedUsage(usage)
            }

            switch completion.finishReason {
            case .refused:
                currentPreview.phase = .failed
                preview = currentPreview
                onPreview?(currentPreview)
                throw AiFailure(kind: .refused)

            case .length:
                // Length truncation MUST execute zero partial tools and return AiPartialCompletion cleanly.
                let boundedText = Self.prefixUTF16(completion.text, maxUnits: AiChatPolicy.maxVisibleAnswerChars)
                let assistantMsg = AiCanonicalMessage(
                    role: .assistant,
                    text: boundedText,
                    reasoningContent: completion.reasoningContent,
                    reasoningSignature: completion.reasoningSignature,
                    thoughtSignature: completion.thoughtSignature,
                    toolCalls: []
                )
                try workingHistory.append(assistantMsg)
                finalAnswerText = boundedText
                finalReasoningText = completion.reasoningContent
                finalIsPartial = true

            case .stop:
                let boundedText = Self.prefixUTF16(completion.text, maxUnits: AiChatPolicy.maxVisibleAnswerChars)
                let assistantMsg = AiCanonicalMessage(
                    role: .assistant,
                    text: boundedText,
                    reasoningContent: completion.reasoningContent,
                    reasoningSignature: completion.reasoningSignature,
                    thoughtSignature: completion.thoughtSignature,
                    toolCalls: []
                )
                try workingHistory.append(assistantMsg)
                finalAnswerText = boundedText
                finalReasoningText = completion.reasoningContent
                finalIsPartial = false

            case .toolCalls:
                guard !completion.toolCalls.isEmpty else {
                    throw AiFailure(kind: .protocol)
                }
                // Hard safety fuse: if tools were already disabled for final synthesis yet the
                // provider still returned tool calls, stop immediately without executing more tools.
                guard !toolBudgetExhausted else {
                    throw AiFailure(kind: .toolLimit)
                }
                let assistantMsg = AiCanonicalMessage(
                    role: .assistant,
                    text: completion.text,
                    reasoningContent: completion.reasoningContent,
                    reasoningSignature: completion.reasoningSignature,
                    thoughtSignature: completion.thoughtSignature,
                    responsesReasoningItemsJSON: completion.responsesReasoningItemsJSON,
                    toolCalls: completion.toolCalls
                )
                try workingHistory.append(assistantMsg)

                var results: [AiToolResult] = []
                results.reserveCapacity(completion.toolCalls.count)
                var hitToolBudgetInBatch = false

                let toolContext = AiToolExecutionContext(
                    profile: profile,
                    capabilities: capabilities,
                    expectedRevision: expectedRevision,
                    scope: toolScope,
                    sendPermit: sendPermit,
                    tryConsumeWebSearch: {
                        await budget.tryConsumeWebSearch()
                    }
                )
                let toolExecutorRef = self.toolExecutor

                var callIndex = 0
                while callIndex < completion.toolCalls.count {
                    try checkNotCancelled()
                    let firstCall = completion.toolCalls[callIndex]

                    // Partition maximal consecutive parallelizable read-only runs while keeping
                    // mutating/proposal calls, intra-batch duplicate reads, secondary unfiltered
                    // extraction_history calls, and error-accumulating tools strictly sequential.
                    var runEnd = callIndex + 1
                    if Self.isParallelizableReadOnlyTool(firstCall.name),
                       (consecutiveErrorCountsByTool[firstCall.name] ?? 0) == 0 {
                        var runSignatures = Set<String>()
                        var runHasUnfilteredHistory = false
                        let firstParsed = AiWireJSON.parseJSONObjectString(firstCall.argumentsJSON)
                        if Self.deduplicableStoredReadOnlyTools.contains(firstCall.name) {
                            runSignatures.insert(Self.canonicalReadCallSignature(
                                name: firstCall.name,
                                argumentsJSON: firstCall.argumentsJSON
                            ))
                        }
                        if firstCall.name == AiToolName.extractionHistory.rawValue,
                           Self.parseHistoryCallMeta(args: firstParsed).isUnfiltered {
                            runHasUnfilteredHistory = true
                        }

                        while runEnd < completion.toolCalls.count {
                            let nextCall = completion.toolCalls[runEnd]
                            guard Self.isParallelizableReadOnlyTool(nextCall.name),
                                  (consecutiveErrorCountsByTool[nextCall.name] ?? 0) == 0 else {
                                break
                            }
                            let nextParsed = AiWireJSON.parseJSONObjectString(nextCall.argumentsJSON)
                            if Self.deduplicableStoredReadOnlyTools.contains(nextCall.name) {
                                let nextSig = Self.canonicalReadCallSignature(
                                    name: nextCall.name,
                                    argumentsJSON: nextCall.argumentsJSON
                                )
                                if runSignatures.contains(nextSig) {
                                    break
                                }
                                runSignatures.insert(nextSig)
                            }
                            if nextCall.name == AiToolName.extractionHistory.rawValue,
                               Self.parseHistoryCallMeta(args: nextParsed).isUnfiltered {
                                if runHasUnfilteredHistory {
                                    break
                                }
                                runHasUnfilteredHistory = true
                            }
                            runEnd += 1
                        }
                    }

                    let batchCalls = Array(completion.toolCalls[callIndex..<runEnd])
                    callIndex = runEnd

                    if batchCalls.count == 1 {
                        let call = batchCalls[0]
                        try checkNotCancelled()
                        let allowed = try await budget.tryConsumeToolCall()
                        guard allowed else {
                            hitToolBudgetInBatch = true
                            let overflowResult = AiToolResult(
                                toolCallId: call.id,
                                providerCallId: call.providerCallId,
                                name: call.name,
                                contentJSON: Self.toolBudgetReachedJSON,
                                isError: false
                            )
                            try await budget.recordToolOutputBytes(overflowResult.contentJSON.utf8.count)
                            results.append(overflowResult)
                            continue
                        }

                        let stepIndex = currentPreview.toolSteps.count + 1
                        let previewArrayIndex = currentPreview.toolSteps.count
                        currentPreview.phase = .runningTool
                        currentPreview.toolCallsUsed = (await budget.snapshot()).toolCallsUsed
                        currentPreview.toolSteps.append(
                            AiToolStepPreview(id: call.id, toolName: call.name, stepIndex: stepIndex)
                        )
                        preview = currentPreview
                        onPreview?(currentPreview)

                        let parsedArgs = AiWireJSON.parseJSONObjectString(call.argumentsJSON)
                        let argKeys = parsedArgs.map { Array($0.keys) } ?? []
                        let isStoredReadOnly = Self.deduplicableStoredReadOnlyTools.contains(call.name)
                        let callSignature = isStoredReadOnly
                            ? Self.canonicalReadCallSignature(name: call.name, argumentsJSON: call.argumentsJSON)
                            : nil
                        let historyCallMeta = call.name == AiToolName.extractionHistory.rawValue
                            ? Self.parseHistoryCallMeta(args: parsedArgs)
                            : nil

                        let result: AiToolResult
                        let executionOutcome: AiToolExecutionOutcome
                        var reportedItemCount: Int? = nil
                        var reportedTotalCount: Int? = nil
                        var stepWasGuarded = false

                        if let callSignature, succeededStoredReadSignatures.contains(callSignature) {
                            result = AiToolResult(
                                toolCallId: call.id,
                                providerCallId: call.providerCallId,
                                name: call.name,
                                contentJSON: Self.duplicateReadGuardJSON(toolName: call.name),
                                isError: false
                            )
                            executionOutcome = .alreadyFetched
                            stepWasGuarded = true
                        } else if let historyCallMeta,
                                  historyCallMeta.isUnfiltered,
                                  let totalAll = fullExtractionHistoryTotal {
                            result = AiToolResult(
                                toolCallId: call.id,
                                providerCallId: call.providerCallId,
                                name: call.name,
                                contentJSON: Self.allHistoryAlreadyFetchedGuardJSON(total: totalAll),
                                isError: false
                            )
                            executionOutcome = .allHistoryFetched
                            reportedTotalCount = totalAll
                            stepWasGuarded = true
                        } else if (consecutiveErrorCountsByTool[call.name] ?? 0) >= Self.maxConsecutiveToolErrorsBeforeGuard {
                            result = AiToolResult(
                                toolCallId: call.id,
                                providerCallId: call.providerCallId,
                                name: call.name,
                                contentJSON: Self.repeatedToolErrorGuardJSON(toolName: call.name),
                                isError: false
                            )
                            executionOutcome = .repeatedErrorGuard
                            stepWasGuarded = true
                        } else {
                            let executed = try await Self.runCancellable(gate: cancelGate) {
                                await toolExecutorRef.execute(call: call, context: toolContext)
                            }
                            result = executed
                            let inspected = Self.inspectToolResult(executed)
                            executionOutcome = inspected.outcome
                            reportedItemCount = inspected.itemCount
                            reportedTotalCount = inspected.totalCount
                            if executed.isError || inspected.outcome == .invalidArguments {
                                consecutiveErrorCountsByTool[call.name, default: 0] += 1
                            } else {
                                consecutiveErrorCountsByTool[call.name] = 0
                                if let callSignature {
                                    succeededStoredReadSignatures.insert(callSignature)
                                }
                                if let historyCallMeta,
                                   (inspected.allRecordsReturned == true
                                    || (historyCallMeta.isUnfiltered && historyCallMeta.offset == 0 && inspected.truncated == false)) {
                                    fullExtractionHistoryTotal = inspected.totalCount ?? inspected.itemCount ?? 0
                                }
                            }
                        }

                        try checkNotCancelled()
                        diagnostics.record(
                            .toolExecuted,
                            protocolKind: profile.protocolKind,
                            attempt: stepIndex,
                            toolName: AiToolName(rawValue: call.name),
                            isError: result.isError,
                            outcome: executionOutcome,
                            argKeys: argKeys,
                            itemCount: reportedItemCount,
                            totalCount: reportedTotalCount
                        )
                        try await budget.recordToolOutputBytes(result.contentJSON.utf8.count)
                        results.append(result)

                        let snapAfterTool = await budget.snapshot()
                        turnWebSearchesUsed = Int64(snapAfterTool.webSearchesUsed)
                        currentPreview.webSearchesUsed = snapAfterTool.webSearchesUsed
                        currentPreview.toolSteps[previewArrayIndex].isFinished = true
                        currentPreview.toolSteps[previewArrayIndex].isError = result.isError
                        currentPreview.toolSteps[previewArrayIndex].isGuarded = stepWasGuarded
                        preview = currentPreview
                        onPreview?(currentPreview)
                    } else {
                        // Phase 1: Pre-flight budget, dedup guards, and preview slots in exact original order.
                        var batchEntries: [ParallelBatchEntry] = []
                        batchEntries.reserveCapacity(batchCalls.count)
                        var pendingExecutions: [PendingParallelToolCall] = []
                        pendingExecutions.reserveCapacity(batchCalls.count)
                        var addedAnyPreviewStep = false

                        for (batchOffset, call) in batchCalls.enumerated() {
                            try checkNotCancelled()
                            let allowed = try await budget.tryConsumeToolCall()
                            guard allowed else {
                                hitToolBudgetInBatch = true
                                let overflowResult = AiToolResult(
                                    toolCallId: call.id,
                                    providerCallId: call.providerCallId,
                                    name: call.name,
                                    contentJSON: Self.toolBudgetReachedJSON,
                                    isError: false
                                )
                                batchEntries.append(.budgetOverflow(overflowResult))
                                continue
                            }

                            let stepIndex = currentPreview.toolSteps.count + 1
                            let previewArrayIndex = currentPreview.toolSteps.count
                            currentPreview.phase = .runningTool
                            currentPreview.toolCallsUsed = (await budget.snapshot()).toolCallsUsed
                            currentPreview.toolSteps.append(
                                AiToolStepPreview(id: call.id, toolName: call.name, stepIndex: stepIndex)
                            )
                            addedAnyPreviewStep = true

                            let parsedArgs = AiWireJSON.parseJSONObjectString(call.argumentsJSON)
                            let argKeys = parsedArgs.map { Array($0.keys) } ?? []
                            let isStoredReadOnly = Self.deduplicableStoredReadOnlyTools.contains(call.name)
                            let callSignature = isStoredReadOnly
                                ? Self.canonicalReadCallSignature(name: call.name, argumentsJSON: call.argumentsJSON)
                                : nil
                            let historyCallMeta = call.name == AiToolName.extractionHistory.rawValue
                                ? Self.parseHistoryCallMeta(args: parsedArgs)
                                : nil

                            if let callSignature, succeededStoredReadSignatures.contains(callSignature) {
                                let guarded = AiToolResult(
                                    toolCallId: call.id,
                                    providerCallId: call.providerCallId,
                                    name: call.name,
                                    contentJSON: Self.duplicateReadGuardJSON(toolName: call.name),
                                    isError: false
                                )
                                batchEntries.append(.guarded(
                                    result: guarded,
                                    stepIndex: stepIndex,
                                    previewArrayIndex: previewArrayIndex,
                                    argKeys: argKeys,
                                    outcome: .alreadyFetched,
                                    reportedTotalCount: nil
                                ))
                            } else if let historyCallMeta,
                                      historyCallMeta.isUnfiltered,
                                      let totalAll = fullExtractionHistoryTotal {
                                let guarded = AiToolResult(
                                    toolCallId: call.id,
                                    providerCallId: call.providerCallId,
                                    name: call.name,
                                    contentJSON: Self.allHistoryAlreadyFetchedGuardJSON(total: totalAll),
                                    isError: false
                                )
                                batchEntries.append(.guarded(
                                    result: guarded,
                                    stepIndex: stepIndex,
                                    previewArrayIndex: previewArrayIndex,
                                    argKeys: argKeys,
                                    outcome: .allHistoryFetched,
                                    reportedTotalCount: totalAll
                                ))
                            } else if (consecutiveErrorCountsByTool[call.name] ?? 0) >= Self.maxConsecutiveToolErrorsBeforeGuard {
                                let guarded = AiToolResult(
                                    toolCallId: call.id,
                                    providerCallId: call.providerCallId,
                                    name: call.name,
                                    contentJSON: Self.repeatedToolErrorGuardJSON(toolName: call.name),
                                    isError: false
                                )
                                batchEntries.append(.guarded(
                                    result: guarded,
                                    stepIndex: stepIndex,
                                    previewArrayIndex: previewArrayIndex,
                                    argKeys: argKeys,
                                    outcome: .repeatedErrorGuard,
                                    reportedTotalCount: nil
                                ))
                            } else {
                                let pending = PendingParallelToolCall(
                                    batchIndex: batchOffset,
                                    call: call,
                                    stepIndex: stepIndex,
                                    previewArrayIndex: previewArrayIndex,
                                    argKeys: argKeys,
                                    callSignature: callSignature,
                                    historyCallMeta: historyCallMeta
                                )
                                batchEntries.append(.pending(pending))
                                pendingExecutions.append(pending)
                            }
                        }

                        if addedAnyPreviewStep {
                            preview = currentPreview
                            onPreview?(currentPreview)
                        }

                        // Phase 2: Execute all eligible read-only calls concurrently via withThrowingTaskGroup.
                        let executedByBatchIndex: [Int: AiToolResult]
                        if pendingExecutions.isEmpty {
                            executedByBatchIndex = [:]
                        } else {
                            let executions = pendingExecutions
                            executedByBatchIndex = try await Self.runCancellable(gate: cancelGate) {
                                try await withThrowingTaskGroup(of: (Int, AiToolResult).self) { group in
                                    for item in executions {
                                        group.addTask {
                                            try Task.checkCancellation()
                                            let res = await toolExecutorRef.execute(call: item.call, context: toolContext)
                                            return (item.batchIndex, res)
                                        }
                                    }
                                    var collected: [Int: AiToolResult] = [:]
                                    collected.reserveCapacity(executions.count)
                                    for try await (idx, res) in group {
                                        collected[idx] = res
                                    }
                                    return collected
                                }
                            }
                        }

                        // Phase 3: Commit results, guards, diagnostics, budget bytes, and previews in exact original order.
                        try checkNotCancelled()
                        for entry in batchEntries {
                            switch entry {
                            case .budgetOverflow(let overflowResult):
                                try await budget.recordToolOutputBytes(overflowResult.contentJSON.utf8.count)
                                results.append(overflowResult)

                            case .guarded(let result, let stepIndex, let previewArrayIndex, let argKeys, let outcome, let reportedTotalCount):
                                diagnostics.record(
                                    .toolExecuted,
                                    protocolKind: profile.protocolKind,
                                    attempt: stepIndex,
                                    toolName: AiToolName(rawValue: result.name),
                                    isError: result.isError,
                                    outcome: outcome,
                                    argKeys: argKeys,
                                    itemCount: nil,
                                    totalCount: reportedTotalCount
                                )
                                try await budget.recordToolOutputBytes(result.contentJSON.utf8.count)
                                results.append(result)
                                currentPreview.toolSteps[previewArrayIndex].isFinished = true
                                currentPreview.toolSteps[previewArrayIndex].isError = result.isError
                                currentPreview.toolSteps[previewArrayIndex].isGuarded = true

                            case .pending(let item):
                                let result = executedByBatchIndex[item.batchIndex] ?? AiToolResult(
                                    toolCallId: item.call.id,
                                    providerCallId: item.call.providerCallId,
                                    name: item.call.name,
                                    contentJSON: #"{"status":"unavailable","dataOnly":true}"#,
                                    isError: true
                                )
                                let inspected = Self.inspectToolResult(result)
                                if result.isError || inspected.outcome == .invalidArguments {
                                    consecutiveErrorCountsByTool[item.call.name, default: 0] += 1
                                } else {
                                    consecutiveErrorCountsByTool[item.call.name] = 0
                                    if let callSignature = item.callSignature {
                                        succeededStoredReadSignatures.insert(callSignature)
                                    }
                                    if let historyCallMeta = item.historyCallMeta,
                                       (inspected.allRecordsReturned == true
                                        || (historyCallMeta.isUnfiltered && historyCallMeta.offset == 0 && inspected.truncated == false)) {
                                        fullExtractionHistoryTotal = inspected.totalCount ?? inspected.itemCount ?? 0
                                    }
                                }
                                diagnostics.record(
                                    .toolExecuted,
                                    protocolKind: profile.protocolKind,
                                    attempt: item.stepIndex,
                                    toolName: AiToolName(rawValue: item.call.name),
                                    isError: result.isError,
                                    outcome: inspected.outcome,
                                    argKeys: item.argKeys,
                                    itemCount: inspected.itemCount,
                                    totalCount: inspected.totalCount
                                )
                                try await budget.recordToolOutputBytes(result.contentJSON.utf8.count)
                                results.append(result)
                                currentPreview.toolSteps[item.previewArrayIndex].isFinished = true
                                currentPreview.toolSteps[item.previewArrayIndex].isError = result.isError
                                currentPreview.toolSteps[item.previewArrayIndex].isGuarded = false
                            }
                        }

                        let snapAfterBatch = await budget.snapshot()
                        turnWebSearchesUsed = Int64(snapAfterBatch.webSearchesUsed)
                        currentPreview.webSearchesUsed = snapAfterBatch.webSearchesUsed
                        preview = currentPreview
                        onPreview?(currentPreview)
                    }
                }

                let toolMsg = AiCanonicalMessage(
                    role: .tool,
                    text: "",
                    toolResults: results
                )
                try workingHistory.append(toolMsg)
                let remainingTools = await budget.remainingToolCalls()
                if hitToolBudgetInBatch || remainingTools == 0 {
                    toolBudgetExhausted = true
                    let usedTools = (await budget.snapshot()).toolCallsUsed
                    diagnostics.record(
                        .toolBudgetFinalizing,
                        protocolKind: profile.protocolKind,
                        attempt: usedTools
                    )
                }
                continue
            }

            break
        }

        // 6. Atomic commit to encrypted AiSessionStore after final cancellation/revision verification.
        try checkNotCancelled()
        let commitTs = nowMs()
        let finalBudgetSnap = await budget.snapshot()

        let proposalsSnap = await proposalCoordinators.snapshot()
        let actionCardPayloads: [String] = proposalsSnap.pendingActions.compactMap { try? $0.card.encode() }
        let curveCardIds = await toolExecutor.presentedCurveCardIds()

        let userRow = AiTranscriptMessage(
            role: .user,
            text: input.text,
            createdAtMs: commitTs,
            attachmentCount: input.images.count + input.textAttachmentContents.count,
            attachmentPreviews: input.attachmentPreviews
        )
        let assistantRow = AiTranscriptMessage(
            role: .assistant,
            text: finalAnswerText,
            reasoningSummary: finalReasoningText.flatMap { $0.isEmpty ? nil : Self.prefixUTF16($0, maxUnits: AiChatPolicy.maxVisibleAnswerChars) },
            isPartial: finalIsPartial,
            createdAtMs: commitTs,
            toolCallCount: finalBudgetSnap.toolCallsUsed,
            curveCardIds: curveCardIds,
            actionCardPayloads: actionCardPayloads
        )

        workingSession.protocolHistory = try workingHistory.strippingEphemeralResponsesReasoning()
        workingSession.transcript.append(userRow)
        workingSession.transcript.append(assistantRow)
        workingSession.updatedAtMs = commitTs

        let encodedSession = try workingSession.encodedData()
        do {
            try await sessionStore.save(
                payload: encodedSession,
                forProfileId: profile.id,
                modelId: profile.modelId,
                shotScopeId: targetShotScopeId
            )
        } catch let storeError as AiSessionStoreError {
            switch storeError {
            case .unreadableSessionMustBePreserved:
                throw AiFailure(kind: .sessionLocked)
            default:
                throw AiFailure(kind: .storage)
            }
        } catch let failure as AiFailure {
            throw failure
        } catch {
            throw AiFailure(kind: .storage)
        }

        if activeSessionScopeShotId == targetShotScopeId {
            activeSession = workingSession
        }

        // Best-effort local non-sensitive usage counter update.
        try? await usageStore.record(
            profileId: profile.id,
            modelId: profile.modelId,
            requests: totalRequestsLogged,
            inputTokens: Int64(totalUsage.inputTokens),
            outputTokens: Int64(totalUsage.outputTokens),
            reasoningTokens: Int64(totalUsage.reasoningTokens),
            ocrPages: 0,
            webSearches: turnWebSearchesUsed,
            atMs: commitTs
        )

        currentPreview.phase = .completed
        currentPreview.answerText = finalAnswerText
        preview = currentPreview
        onPreview?(currentPreview)

        return AiTurnOutcome(
            profileId: profile.id,
            modelId: profile.modelId,
            assistantMessage: assistantRow,
            isPartial: finalIsPartial,
            didCompact: didCompact,
            compactionDegradation: compactionDegradation,
            usage: totalUsage,
            session: workingSession
        )
    }

    // MARK: - Internal Helpers

    private static func compactionScopeKey(profile: AiProviderProfile, shotScopeId: String?) -> String {
        "\(profile.id)::\(profile.modelId)::\(shotScopeId ?? "global")"
    }

    private func loadSlot(
        for profile: AiProviderProfile,
        shotScopeId: String?
    ) async throws -> AiSessionState {
        let result: AiSessionLoadResult
        do {
            result = try await sessionStore.load(
                forProfileId: profile.id,
                modelId: profile.modelId,
                shotScopeId: shotScopeId
            )
        } catch {
            throw AiFailure(kind: .storage)
        }
        activeSessionScopeShotId = shotScopeId
        switch result {
        case .empty:
            let empty = AiChatSessionSnapshot(
                profileId: profile.id,
                modelId: profile.modelId,
                updatedAtMs: nowMs()
            )
            activeSession = empty
            preview = AiStreamPreview()
            return .empty

        case .loaded(let data):
            let decoded = try AiChatSessionSnapshot.decode(from: data)
            activeSession = decoded
            preview = AiStreamPreview()
            return .ready(decoded)

        case .unreadable(let reason):
            activeSession = nil
            preview = AiStreamPreview()
            return .locked(reason)
        }
    }

    private func loadOrInitializeMutableSession(
        for profile: AiProviderProfile,
        shotScopeId: String?
    ) async throws -> AiChatSessionSnapshot {
        let state = try await loadSlot(for: profile, shotScopeId: shotScopeId)
        switch state {
        case .empty:
            return AiChatSessionSnapshot(
                profileId: profile.id,
                modelId: profile.modelId,
                updatedAtMs: nowMs()
            )
        case .ready(let snapshot):
            return snapshot
        case .locked:
            throw AiFailure(kind: .sessionLocked)
        }
    }

    private static func runCancellable<T: Sendable>(
        gate: TurnCancelGate,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if Task.isCancelled || gate.isCancelled {
            throw AiFailure(kind: .cancelled)
        }
        let child = Task<T, Error> {
            try await operation()
        }
        let hookId = gate.registerOnCancel {
            child.cancel()
        }
        defer {
            gate.unregisterOnCancel(hookId)
        }
        return try await withTaskCancellationHandler {
            do {
                return try await child.value
            } catch is CancellationError {
                throw AiFailure(kind: .cancelled)
            }
        } onCancel: {
            gate.cancel()
            child.cancel()
        }
    }

    private static func composeUserText(prompt: String, textAttachments: [String]) -> String {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !textAttachments.isEmpty else {
            return trimmedPrompt
        }
        var parts: [String] = []
        if !trimmedPrompt.isEmpty {
            parts.append(trimmedPrompt)
        }
        for (idx, content) in textAttachments.enumerated() {
            parts.append("<attached_text index=\"\(idx + 1)\" untrusted=\"true\">\n\(content)\n</attached_text>")
        }
        return parts.joined(separator: "\n\n")
    }

    private static let toolBudgetReachedJSON = #"{"status":"tool_budget_reached","message":"Per-turn tool budget reached. Do not call additional tools; synthesize a complete final answer now from all gathered evidence.","dataOnly":true}"#

    private static let maxConsecutiveToolErrorsBeforeGuard = 3

    /// Returns `true` for pure read-only query tools that can safely execute concurrently within a
    /// single turn batch, and `false` for mutating proposal tools or display-state mutators.
    private static func isParallelizableReadOnlyTool(_ name: String) -> Bool {
        if name.hasPrefix("propose_") {
            return false
        }
        switch name {
        case AiToolName.presentCurveCards.rawValue,
             "propose_curve_changes",
             "propose_bean_changes",
             "propose_history_metadata_changes":
            return false
        default:
            return true
        }
    }

    private struct PendingParallelToolCall: Sendable {
        let batchIndex: Int
        let call: AiToolCall
        let stepIndex: Int
        let previewArrayIndex: Int
        let argKeys: [String]
        let callSignature: String?
        let historyCallMeta: HistoryCallMeta?
    }

    private enum ParallelBatchEntry: Sendable {
        case budgetOverflow(AiToolResult)
        case guarded(
            result: AiToolResult,
            stepIndex: Int,
            previewArrayIndex: Int,
            argKeys: [String],
            outcome: AiToolExecutionOutcome,
            reportedTotalCount: Int?
        )
        case pending(PendingParallelToolCall)
    }

    /// Stored read-only query tools whose backing snapshots do not change mid-turn (excludes live
    /// `current_status`, `web_search`, and proposal tools).
    private static let deduplicableStoredReadOnlyTools: Set<String> = [
        AiToolName.machineContext.rawValue,
        AiToolName.curves.rawValue,
        AiToolName.customCurveDocument.rawValue,
        AiToolName.beanInventory.rawValue,
        AiToolName.beanDetail.rawValue,
        AiToolName.beanLedger.rawValue,
        AiToolName.curveSequences.rawValue,
        AiToolName.curveSequenceDocument.rawValue,
        AiToolName.extractionHistory.rawValue,
        AiToolName.extractionSamples.rawValue,
        "shot_review_dossier",
    ]

    private struct HistoryCallMeta: Sendable {
        let offset: Int
        let isUnfiltered: Bool
    }

    private struct InspectedToolResult: Sendable {
        let outcome: AiToolExecutionOutcome
        let itemCount: Int?
        let totalCount: Int?
        let truncated: Bool?
        let allRecordsReturned: Bool?
    }

    private static func parseHistoryCallMeta(args: [String: Any]?) -> HistoryCallMeta {
        guard let args else {
            return HistoryCallMeta(offset: 0, isUnfiltered: true)
        }
        let offset = max(0, (args["offset"] as? NSNumber)?.intValue ?? 0)
        var hasFilter = false
        for (key, value) in args where key != "offset" && key != "limit" {
            if value is NSNull { continue }
            if let str = value as? String, str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            if (key == "sinceMs" || key == "untilMs" || key == "updatedSinceMs"),
               let num = value as? NSNumber {
                #if canImport(CoreFoundation)
                let isBoolean = CFGetTypeID(num) == CFBooleanGetTypeID()
                #else
                let isBoolean = value is Bool
                #endif
                if !isBoolean && num.doubleValue <= 0 {
                    continue
                }
            }
            hasFilter = true
            break
        }
        return HistoryCallMeta(offset: offset, isUnfiltered: !hasFilter)
    }

    private static func inspectToolResult(_ result: AiToolResult) -> InspectedToolResult {
        guard let parsed = AiWireJSON.parseJSONObjectString(result.contentJSON) else {
            return InspectedToolResult(
                outcome: result.isError ? .unavailable : .ok,
                itemCount: nil,
                totalCount: nil,
                truncated: nil,
                allRecordsReturned: nil
            )
        }
        let status = (parsed["status"] as? String) ?? ""
        let itemsCount = (parsed["items"] as? [Any])?.count ?? (parsed["rows"] as? [Any])?.count
        let totalCount = (parsed["total"] as? NSNumber)?.intValue
        let truncated = parsed["truncated"] as? Bool
        let allReturned = parsed["allRecordsReturned"] as? Bool

        let outcome: AiToolExecutionOutcome
        switch status {
        case "invalid_arguments":
            outcome = .invalidArguments
        case "not_found":
            outcome = .notFound
        case "unavailable":
            outcome = .unavailable
        case "tool_budget_reached":
            outcome = .budgetReached
        default:
            if result.isError {
                outcome = .invalidArguments
            } else if itemsCount == 0 {
                outcome = .empty
            } else if truncated == true {
                outcome = .paginated
            } else {
                outcome = .ok
            }
        }
        return InspectedToolResult(
            outcome: outcome,
            itemCount: itemsCount,
            totalCount: totalCount,
            truncated: truncated,
            allRecordsReturned: allReturned
        )
    }

    private static func canonicalReadCallSignature(name: String, argumentsJSON: String) -> String {
        if let parsed = AiWireJSON.parseJSONObjectString(argumentsJSON) {
            var normalized: [String: Any] = [:]
            for (k, v) in parsed {
                if v is NSNull { continue }
                if let str = v as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { continue }
                    normalized[k] = trimmed
                } else {
                    normalized[k] = v
                }
            }
            if let canonical = AiWireJSON.encodeCanonicalArgumentsObject(normalized) {
                return "\(name)|\(canonical)"
            }
        }
        return "\(name)|\(argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private static func duplicateReadGuardJSON(toolName: String) -> String {
        let payload: [String: Any] = [
            "status": "already_fetched",
            "tool": toolName,
            "message": "This exact read-only query already returned its full data earlier in this turn. Do not repeat the same call; synthesize your answer from the evidence already gathered.",
            "dataOnly": true,
        ]
        return AiWireJSON.encodeCanonicalArgumentsObject(payload)
            ?? #"{"dataOnly":true,"status":"already_fetched"}"#
    }

    private static func allHistoryAlreadyFetchedGuardJSON(total: Int) -> String {
        let payload: [String: Any] = [
            "status": "all_history_already_fetched",
            "tool": AiToolName.extractionHistory.rawValue,
            "total": max(0, total),
            "message": "All \(max(0, total)) saved extraction history records were already returned in full earlier in this turn. Do not call extraction_history again; analyze and answer directly from the gathered records.",
            "dataOnly": true,
        ]
        return AiWireJSON.encodeCanonicalArgumentsObject(payload)
            ?? #"{"dataOnly":true,"status":"all_history_already_fetched"}"#
    }

    private static func repeatedToolErrorGuardJSON(toolName: String) -> String {
        let payload: [String: Any] = [
            "status": "repeated_tool_error_guard",
            "tool": toolName,
            "message": "Repeated argument or validation errors occurred for this tool in this turn. Stop retrying it and complete your response using the evidence already gathered.",
            "dataOnly": true,
        ]
        return AiWireJSON.encodeCanonicalArgumentsObject(payload)
            ?? #"{"dataOnly":true,"status":"repeated_tool_error_guard"}"#
    }

    private static func appendToolBudgetFinalizationNotice(to basePrompt: String, localeIsZh: Bool) -> String {
        let notice = localeIsZh
            ? "【本轮工具调用额度已满】请不再尝试调用任何工具，直接基于前面已经查询到的全部数据与曲线/豆子信息，为用户整理并输出完整、清晰、可落地的分析结论与调整建议。"
            : "[Per-turn tool budget reached] Tools are now disabled for this final pass. Synthesize and output a complete, concrete, actionable final answer immediately from the evidence already gathered above."
        return basePrompt.isEmpty ? notice : "\(basePrompt)\n\n\(notice)"
    }

    private static func prefixUTF16(_ value: String, maxUnits: Int) -> String {
        guard maxUnits > 0 else { return "" }
        guard value.utf16.count > maxUnits else { return value }
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxUnits { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }
}

/// Lock-protected incremental stream preview bridge allowing synchronous `@Sendable` wire callbacks
/// to update preview state safely under Swift 6 strict concurrency.
private final class PreviewStreamBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var state: AiStreamPreview
    private let onPreview: (@Sendable (AiStreamPreview) -> Void)?

    init(initial: AiStreamPreview, onPreview: (@Sendable (AiStreamPreview) -> Void)?) {
        self.state = initial
        self.onPreview = onPreview
    }

    func handle(_ event: AiStreamEvent) {
        let next: AiStreamPreview = lock.withLock {
            switch event {
            case .reasoningDelta(let piece):
                state.appendReasoning(piece)
            case .textDelta(let piece):
                state.appendAnswer(piece)
            case .toolCallDelta, .usage:
                break
            }
            return state
        }
        onPreview?(next)
    }

    func markCompacting(_ isCompacting: Bool) {
        let next: AiStreamPreview = lock.withLock {
            state.isCompacting = isCompacting
            state.phase = isCompacting ? .compacting : .thinking
            return state
        }
        onPreview?(next)
    }

    func snapshot() -> AiStreamPreview {
        lock.withLock { state }
    }
}
