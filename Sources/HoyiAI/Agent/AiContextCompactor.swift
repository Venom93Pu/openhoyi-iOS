import Foundation

/// Reason(s) causing context compaction to trigger.
public enum AiCompactionTriggerReason: String, Equatable, Hashable, Sendable {
    case tokenBudget = "token_budget"
    case protocolBytes = "protocol_bytes"
    case protocolMessages = "protocol_messages"
    case inlineImages = "inline_images"
}

/// Evaluation of current context pressure against `AiContextPolicy` soft and hard thresholds.
public struct AiCompactionAssessment: Equatable, Sendable {
    public let estimatedTokens: Int
    public let compactionThresholdTokens: Int
    public let workingBudgetTokens: Int
    public let protocolBytes: Int
    public let protocolMessages: Int
    public let inlineImageBytes: Int
    public let reasons: [AiCompactionTriggerReason]
    public let exceedsHardLimits: Bool

    public var shouldCompact: Bool {
        !reasons.isEmpty || exceedsHardLimits
    }

    public init(
        estimatedTokens: Int,
        compactionThresholdTokens: Int,
        workingBudgetTokens: Int,
        protocolBytes: Int,
        protocolMessages: Int,
        inlineImageBytes: Int,
        reasons: [AiCompactionTriggerReason],
        exceedsHardLimits: Bool = false
    ) {
        self.estimatedTokens = estimatedTokens
        self.compactionThresholdTokens = compactionThresholdTokens
        self.workingBudgetTokens = workingBudgetTokens
        self.protocolBytes = protocolBytes
        self.protocolMessages = protocolMessages
        self.inlineImageBytes = inlineImageBytes
        self.reasons = reasons
        self.exceedsHardLimits = exceedsHardLimits
    }
}

/// Outcome returned after a successful, atomically checkpointed single-shot toolless compaction.
public struct AiCompactionResult: Equatable, Sendable {
    public let history: AiProtocolHistory
    public let summary: String
    public let retainedTailMessageCount: Int
    public let omittedToolOutputCount: Int
    public let usage: AiTokenUsage?

    public init(
        history: AiProtocolHistory,
        summary: String,
        retainedTailMessageCount: Int,
        omittedToolOutputCount: Int,
        usage: AiTokenUsage?
    ) {
        self.history = history
        self.summary = summary
        self.retainedTailMessageCount = retainedTailMessageCount
        self.omittedToolOutputCount = omittedToolOutputCount
        self.usage = usage
    }
}

/// Outcome returned by `AiContextCompactor.prepareOrDegrade`, capturing either a completed
/// summary compaction, a no-op pass-through, or a silent degradation (`skippedSoft` / `localTrim`).
public struct AiCompactionOutcome: Equatable, Sendable {
    public let history: AiProtocolHistory
    public let didCompact: Bool
    public let degraded: AiCompactionDegradationMode?
    public let failureKind: AiFailureKind?
    public let httpStatus: Int?
    public let retainedTailMessageCount: Int
    public let omittedToolOutputCount: Int
    public let usage: AiTokenUsage?

    public init(
        history: AiProtocolHistory,
        didCompact: Bool = false,
        degraded: AiCompactionDegradationMode? = nil,
        failureKind: AiFailureKind? = nil,
        httpStatus: Int? = nil,
        retainedTailMessageCount: Int = 0,
        omittedToolOutputCount: Int = 0,
        usage: AiTokenUsage? = nil
    ) {
        self.history = history
        self.didCompact = didCompact
        self.degraded = degraded
        self.failureKind = failureKind
        self.httpStatus = httpStatus
        self.retainedTailMessageCount = retainedTailMessageCount
        self.omittedToolOutputCount = omittedToolOutputCount
        self.usage = usage
    }
}

/// In-memory per-session-scope cooldown so soft-threshold compaction failures do not re-bill
/// on consecutive follow-up turns.
public final class AiCompactionCooldown: @unchecked Sendable {
    public static let minVisibleMessageAdvance = 6 // 3 complete user + assistant turns
    public static let minTokenGrowth = 20_000

    private struct Entry {
        let visibleMessageCount: Int
        let estimatedTokens: Int
    }

    private let lock = NSLock()
    private let minVisibleMessageAdvance: Int
    private let minTokenGrowth: Int
    private var entries: [String: Entry] = [:]

    public init(
        minVisibleMessageAdvance: Int = AiCompactionCooldown.minVisibleMessageAdvance,
        minTokenGrowth: Int = AiCompactionCooldown.minTokenGrowth
    ) {
        self.minVisibleMessageAdvance = max(1, minVisibleMessageAdvance)
        self.minTokenGrowth = max(1, minTokenGrowth)
    }

    public func recordFailure(
        scopeKey: String,
        visibleMessageCount: Int,
        estimatedTokens: Int
    ) {
        lock.withLock {
            entries[scopeKey] = Entry(
                visibleMessageCount: max(0, visibleMessageCount),
                estimatedTokens: max(0, estimatedTokens)
            )
        }
    }

    public func shouldSkipSoftCompaction(
        scopeKey: String,
        visibleMessageCount: Int,
        estimatedTokens: Int
    ) -> Bool {
        lock.withLock {
            guard let entry = entries[scopeKey] else { return false }
            let advancedMessages = visibleMessageCount - entry.visibleMessageCount
            if advancedMessages < 0 {
                // Session was cleared or replaced with a shorter transcript.
                entries.removeValue(forKey: scopeKey)
                return false
            }
            let grownTokens = estimatedTokens - entry.estimatedTokens
            return advancedMessages < minVisibleMessageAdvance && grownTokens < minTokenGrowth
        }
    }

    public func clear(scopeKey: String) {
        lock.withLock {
            _ = entries.removeValue(forKey: scopeKey)
        }
    }

    public func clearAll() {
        lock.withLock {
            entries.removeAll()
        }
    }
}

/// Multi-provider context compactor with resilient silent degradation.
///
/// Guarantees:
/// - Conservative tokenizer-free estimator (`32 + (ascii + 1) / 2 + nonAscii`, `1,024` per image,
///   `utf8Bytes + 512` per text/OCR attachment). Provider `reportedInput` already includes prior
///   system prompt and tool schemas, so only pending turn tokens are added on top of reported usage.
/// - Triggers at `>= min(200_000, profileWorkingBudget)` (via `AiContextPolicy.compactionThresholdTokens`),
///   protocol size `>= 75%` (`3 MiB` or `32,768` messages), or inline images `>= 6 MiB`.
/// - Preserves the latest full user turn when feasible; applies three-stage progressive slimming
///   (large tool outputs -> all tool outputs & oversized text -> drop oldest raw turns) when the
///   compaction prompt itself would overflow.
/// - Runs a SINGLE toolless request (`thinkingEnabled = false`, `max_tokens = 4,096`, `60s` read /
///   `90s` total timeout, `allowPreWriteRetry = false`) via the **active Provider/Model adapter**.
/// - Accepts `finishReason == .stop` and non-blank `finishReason == .length` (or oversized summaries)
///   by trimming cleanly at a sentence/line boundary with `truncatedSummaryMarker`.
/// - Via `prepareOrDegrade`: soft-threshold failures silently skip with cooldown; hard-limit failures
///   silently drop oldest protocol turns via `localTrim` while keeping 100% of visible chat intact.
///   `.cancelled`, `.key`, `.auth`, `.rateLimit`, and single oversized inputs always propagate cleanly.
public enum AiContextCompactor {
    public static let truncatedSummaryMarker =
        "\n[Summary truncated at output limit; omitted earlier details remain uncertain.]"
    public static let localTrimMarker =
        "[Earlier conversation turns were omitted locally to stay within context budget; visible chat remains on device. Ask the user to restate any missing details if needed.]"
    public static let summaryOmittedOldTurnsNote =
        "[Oldest raw turns were omitted from compaction input to stay within budget; preserve available facts without inventing omitted history.]"

    public static let hardProtocolBytesLimit = (AiChatPolicy.maxProtocolHistoryBytes * 7) / 8
    public static let hardProtocolMessagesLimit = AiChatPolicy.maxProtocolHistoryMessages - 64

    // MARK: - Conservative Token Estimator

    public static func estimateRawTextTokens(_ text: String) -> Int {
        var asciiCount = 0
        var nonAsciiCount = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                asciiCount += 1
            } else {
                nonAsciiCount += 1
            }
        }
        return (asciiCount + 1) / 2 + nonAsciiCount
    }

    /// Conservative estimator matching `32 + (ascii + 1) / 2 + nonAscii`.
    public static func estimateTextTokens(_ text: String) -> Int {
        32 + estimateRawTextTokens(text)
    }

    /// Conservative estimator for text / OCR attachments (`utf8Bytes + 512`).
    public static func estimateTextAttachmentTokens(utf8Bytes: Int) -> Int {
        max(0, utf8Bytes) + AiContextPolicy.textAttachmentTokenOverhead
    }

    public static func estimateMessageTokens(_ message: AiCanonicalMessage) -> Int {
        var asciiCount = 0
        var nonAsciiCount = 0

        func accumulate(_ value: String) {
            for scalar in value.unicodeScalars {
                if scalar.isASCII {
                    asciiCount += 1
                } else {
                    nonAsciiCount += 1
                }
            }
        }

        accumulate(message.text)
        if let rc = message.reasoningContent {
            accumulate(rc)
        }
        for call in message.toolCalls {
            accumulate(call.name)
            accumulate(call.argumentsJSON)
        }
        for result in message.toolResults {
            accumulate(result.name)
            accumulate(result.contentJSON)
        }

        let textCost = 32 + (asciiCount + 1) / 2 + nonAsciiCount
        let imageCost = message.images.count * AiContextPolicy.imageTokenCost
        return textCost + imageCost
    }

    /// Projects context tokens for the next turn without double-counting `systemPrompt` or
    /// `schemaTokens` on top of provider-reported `reportedInputTokens` from the previous turn.
    public static func estimateContextTokens(
        systemPrompt: String?,
        messages: [AiCanonicalMessage],
        pendingUserMessage: AiCanonicalMessage? = nil,
        pendingTextAttachmentBytes: [Int] = [],
        pendingImageCount: Int = 0,
        schemaTokens: Int = 0,
        reportedInputTokens: Int = 0,
        reportedOutputTokens: Int = 0
    ) -> Int {
        var local = max(0, schemaTokens)
        if let systemPrompt, !systemPrompt.isEmpty {
            local += estimateTextTokens(systemPrompt)
        }
        for msg in messages {
            local += estimateMessageTokens(msg)
        }

        var pendingTokens = 0
        if let pendingUserMessage {
            pendingTokens += estimateMessageTokens(pendingUserMessage)
        }
        for bytes in pendingTextAttachmentBytes {
            pendingTokens += estimateTextAttachmentTokens(utf8Bytes: bytes)
        }
        pendingTokens += max(0, pendingImageCount) * AiContextPolicy.imageTokenCost
        local += pendingTokens

        let reportedBase = max(0, reportedInputTokens) + max(0, reportedOutputTokens)
        let reportedProjection = reportedBase > 0 ? (reportedBase + pendingTokens) : 0
        return max(local, reportedProjection)
    }

    // MARK: - Trigger & Hard-Limit Assessment

    public static func assess(
        profile: AiProviderProfile,
        systemPrompt: String?,
        history: AiProtocolHistory,
        pendingUserMessage: AiCanonicalMessage? = nil,
        pendingTextAttachmentBytes: [Int] = [],
        schemaTokens: Int = 0,
        protocolBytesThreshold: Int = AiContextPolicy.protocolCompactionBytes,
        protocolMessagesThreshold: Int = AiContextPolicy.protocolCompactionMessages,
        inlineImageBytesThreshold: Int = AiContextPolicy.compactInlineImageBytes
    ) -> AiCompactionAssessment {
        let contextWindow = AiModelPolicy.effectiveWorkingContextTokens(for: profile)
        let workingBudget = AiContextPolicy.workingBudgetTokens(for: contextWindow)
        let threshold = min(
            AiContextPolicy.compactionThresholdTokens(for: contextWindow),
            workingBudget
        )

        let estimatedTokens = estimateContextTokens(
            systemPrompt: systemPrompt,
            messages: history.messages,
            pendingUserMessage: pendingUserMessage,
            pendingTextAttachmentBytes: pendingTextAttachmentBytes,
            pendingImageCount: 0, // already included in pendingUserMessage.images if present
            schemaTokens: schemaTokens,
            reportedInputTokens: history.lastReportedInputTokens,
            reportedOutputTokens: history.lastReportedOutputTokens
        )

        let protocolBytes = history.encodedByteCount()
        let protocolMessages = history.messageCount
        let pendingImageBytes = pendingUserMessage?.images.reduce(0) { $0 + $1.estimatedDecodedBytes } ?? 0
        let totalInlineImageBytes = history.inlineImageBytes + pendingImageBytes
        let pendingEncodedBytes: Int = pendingUserMessage.flatMap { try? JSONEncoder().encode($0).count } ?? 0

        var reasons: [AiCompactionTriggerReason] = []
        if estimatedTokens >= threshold {
            reasons.append(.tokenBudget)
        }
        if protocolBytes >= protocolBytesThreshold {
            reasons.append(.protocolBytes)
        }
        if protocolMessages >= protocolMessagesThreshold {
            reasons.append(.protocolMessages)
        }
        if totalInlineImageBytes >= inlineImageBytesThreshold {
            reasons.append(.inlineImages)
        }

        let exceedsHardLimits =
            estimatedTokens > workingBudget
            || protocolBytes >= hardProtocolBytesLimit
            || (protocolBytes + pendingEncodedBytes) > AiChatPolicy.maxProtocolHistoryBytes
            || protocolMessages >= hardProtocolMessagesLimit
            || totalInlineImageBytes > AiContextPolicy.hardInlineImageBytes

        return AiCompactionAssessment(
            estimatedTokens: estimatedTokens,
            compactionThresholdTokens: threshold,
            workingBudgetTokens: workingBudget,
            protocolBytes: protocolBytes,
            protocolMessages: protocolMessages,
            inlineImageBytes: totalInlineImageBytes,
            reasons: reasons,
            exceedsHardLimits: exceedsHardLimits
        )
    }

    // MARK: - Turn Partitioning & Historical Tool Output Omission

    /// Partitions a message list into logical turns where each turn begins at a `.user` message.
    public static func partitionTurns(_ messages: [AiCanonicalMessage]) -> [[AiCanonicalMessage]] {
        guard !messages.isEmpty else { return [] }
        var turns: [[AiCanonicalMessage]] = []
        var current: [AiCanonicalMessage] = []
        for msg in messages {
            if msg.role == .user && !current.isEmpty {
                turns.append(current)
                current = [msg]
            } else {
                current.append(msg)
            }
        }
        if !current.isEmpty {
            turns.append(current)
        }
        return turns
    }

    /// Replaces historical tool JSON outputs exceeding `maxChars` (`2,048`, or `0` to omit all)
    /// with a bounded omission placeholder while keeping tool names and error flags intact.
    public static func omitOversizedHistoricalToolOutputs(
        in messages: [AiCanonicalMessage],
        maxChars: Int = AiContextPolicy.historicalToolOutputOmissionChars
    ) -> (messages: [AiCanonicalMessage], omittedCount: Int) {
        var omittedCount = 0
        let transformed: [AiCanonicalMessage] = messages.map { msg in
            guard msg.role == .tool, !msg.toolResults.isEmpty else {
                return msg
            }
            let updatedResults: [AiToolResult] = msg.toolResults.map { res in
                let charLen = res.contentJSON.utf16.count
                guard charLen > maxChars else { return res }
                omittedCount += 1
                let placeholder = #"{"omitted":true,"tool":"\#(res.name)","originalChars":\#(charLen),"reason":"historical_tool_output_omitted"}"#
                return AiToolResult(
                    toolCallId: res.toolCallId,
                    providerCallId: res.providerCallId,
                    name: res.name,
                    contentJSON: placeholder,
                    isError: res.isError
                )
            }
            return AiCanonicalMessage(
                role: msg.role,
                text: msg.text,
                images: msg.images,
                reasoningContent: msg.reasoningContent,
                reasoningSignature: msg.reasoningSignature,
                thoughtSignature: msg.thoughtSignature,
                toolCalls: msg.toolCalls,
                toolResults: updatedResults
            )
        }
        return (transformed, omittedCount)
    }

    // MARK: - Boundary-Safe Summary Trimming

    /// Trims a length-truncated or oversized summary at the last complete sentence or line boundary
    /// (preserving at least 40% of available text) and appends `truncatedSummaryMarker`, guaranteeing
    /// the final string never exceeds `maxChars` UTF-16 code units or splits surrogate pairs.
    public static func trimSummaryAtBoundary(
        _ raw: String,
        maxChars: Int = AiChatPolicy.maxCompactionSummaryChars
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxChars > 0 else { return "" }
        let markerUnits = truncatedSummaryMarker.utf16.count
        let available = max(1, maxChars - markerUnits)
        let prefix = trimSummaryToMax(trimmed, maxChars: available)
        guard !prefix.isEmpty else { return "" }
        return utf16SafePrefix(prefix + truncatedSummaryMarker, maxUTF16Units: maxChars)
    }

    private static func trimSummaryToMax(_ text: String, maxChars: Int) -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, maxChars > 0 else { return "" }
        let clipped = utf16SafePrefix(source, maxUTF16Units: maxChars)
        let minKeep = (clipped.utf16.count * 2) / 5
        if let boundaryIndex = findLastSentenceOrLineBoundary(in: clipped) {
            let prefix = String(clipped[..<boundaryIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.utf16.count >= minKeep && !prefix.isEmpty {
                return prefix
            }
        }
        return clipped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func findLastSentenceOrLineBoundary(in text: String) -> String.Index? {
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            let ch = text[prev]
            if ch == "\n" {
                return prev
            }
            if ch == "。" || ch == "！" || ch == "？" || ch == "；"
                || ch == "." || ch == "!" || ch == "?" || ch == ";" {
                return idx
            }
            idx = prev
        }
        return nil
    }

    private static func utf16SafePrefix(_ text: String, maxUTF16Units: Int) -> String {
        guard maxUTF16Units > 0 else { return "" }
        if text.utf16.count <= maxUTF16Units { return text }
        var units = 0
        var endIndex = text.startIndex
        for idx in text.indices {
            let stepUnits = text[idx].utf16.count
            if units + stepUnits > maxUTF16Units { break }
            units += stepUnits
            endIndex = text.index(after: idx)
        }
        return String(text[..<endIndex])
    }

    private static func stripLeadingSummaryAnchor(_ messages: [AiCanonicalMessage]) -> [AiCanonicalMessage] {
        guard messages.count >= 2,
              messages[0].role == .user,
              messages[0].text.contains("<compacted_conversation_summary"),
              messages[1].role == .assistant,
              messages[1].toolCalls.isEmpty else {
            return messages
        }
        return Array(messages.dropFirst(2))
    }

    private static func isNonDegradableFailure(_ kind: AiFailureKind) -> Bool {
        switch kind {
        case .cancelled, .key, .auth, .rateLimit:
            return true
        default:
            return false
        }
    }

    // MARK: - Local Sliding-Window Trim (Hard-Limit Fallback)

    /// Silently drops the oldest complete turns from `AiProtocolHistory` until the history +
    /// pending turn fit strictly within hard limits, attaching `localTrimMarker` while leaving
    /// visible transcript rows untouched. Throws `.inputTooLarge` when the new input alone exceeds
    /// the hard working budget.
    public static func localTrim(
        history: AiProtocolHistory,
        profile: AiProviderProfile,
        systemPrompt: String?,
        pendingUserMessage: AiCanonicalMessage? = nil,
        pendingTextAttachmentBytes: [Int] = [],
        schemaTokens: Int = 0
    ) throws -> AiProtocolHistory {
        let emptyAssessment = assess(
            profile: profile,
            systemPrompt: systemPrompt,
            history: AiProtocolHistory.empty(),
            pendingUserMessage: pendingUserMessage,
            pendingTextAttachmentBytes: pendingTextAttachmentBytes,
            schemaTokens: schemaTokens
        )
        if emptyAssessment.exceedsHardLimits {
            throw AiFailure(kind: .inputTooLarge)
        }
        guard !history.messages.isEmpty else {
            throw AiFailure(kind: .inputTooLarge)
        }

        let realMessages = stripLeadingSummaryAnchor(history.messages)
        let turns = partitionTurns(realMessages)

        let summaryWithPrior: String = {
            guard let prior = history.summaryCheckpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !prior.isEmpty else {
                return localTrimMarker
            }
            if prior.contains(localTrimMarker) {
                return utf16SafePrefix(prior, maxUTF16Units: AiChatPolicy.maxCompactionSummaryChars)
            }
            let maxPriorUnits = AiChatPolicy.maxCompactionSummaryChars - localTrimMarker.utf16.count - 1
            let boundedPrior: String
            if prior.utf16.count <= maxPriorUnits {
                boundedPrior = prior
            } else {
                boundedPrior = trimSummaryToMax(prior, maxChars: maxPriorUnits)
            }
            guard !boundedPrior.isEmpty else { return localTrimMarker }
            return boundedPrior + "\n" + localTrimMarker
        }()

        let summaryOptions: [String] = summaryWithPrior == localTrimMarker
            ? [localTrimMarker]
            : [summaryWithPrior, localTrimMarker]

        for summaryOption in summaryOptions {
            if turns.isEmpty {
                if let candidate = try? history.replacingWithCompaction(
                    summary: summaryOption,
                    retainedTail: []
                ) {
                    let check = assess(
                        profile: profile,
                        systemPrompt: systemPrompt,
                        history: candidate,
                        pendingUserMessage: pendingUserMessage,
                        pendingTextAttachmentBytes: pendingTextAttachmentBytes,
                        schemaTokens: schemaTokens
                    )
                    if !check.exceedsHardLimits {
                        return candidate
                    }
                }
                continue
            }

            for dropCount in 1...turns.count {
                let retainedTail = turns.dropFirst(dropCount).flatMap { $0 }
                guard let candidate = try? history.replacingWithCompaction(
                    summary: summaryOption,
                    retainedTail: retainedTail
                ) else {
                    continue
                }
                let check = assess(
                    profile: profile,
                    systemPrompt: systemPrompt,
                    history: candidate,
                    pendingUserMessage: pendingUserMessage,
                    pendingTextAttachmentBytes: pendingTextAttachmentBytes,
                    schemaTokens: schemaTokens
                )
                if !check.exceedsHardLimits {
                    return candidate
                }
            }
        }

        throw AiFailure(kind: .inputTooLarge)
    }

    // MARK: - Resilient Preparation (Compact or Silently Degrade)

    /// Prepares working protocol history for an upcoming chat turn:
    /// - Soft-threshold compaction failure: silently skips compaction, records cooldown, emits
    ///   `ai.compaction_degraded(mode: skipped_soft)`, and lets the main turn answer normally.
    /// - Hard-limit compaction failure: silently trims oldest complete protocol turns via
    ///   `localTrim` (preserving 100% of visible transcript), best-effort persists checkpoint,
    ///   emits `ai.compaction_degraded(mode: local_trim)`, and lets the main turn answer normally.
    /// - `.cancelled`, `.key`, `.auth`, `.rateLimit`, and single oversized inputs always propagate.
    public static func prepareOrDegrade(
        history: AiProtocolHistory,
        visibleMessageCount: Int,
        scopeKey: String,
        profile: AiProviderProfile,
        systemPrompt: String?,
        pendingUserMessage: AiCanonicalMessage? = nil,
        pendingTextAttachmentBytes: [Int] = [],
        schemaTokens: Int = 0,
        adapter: any AiProviderWireAdapter,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        cooldown: AiCompactionCooldown? = nil,
        timeoutSeconds: TimeInterval = AiChatPolicy.compactionTimeoutSeconds,
        readTimeoutSeconds: TimeInterval = AiChatPolicy.compactionReadTimeoutSeconds,
        onCompactionStarted: (@Sendable () -> Void)? = nil,
        commitCheckpoint: @Sendable (AiProtocolHistory, String) async throws -> Void
    ) async throws -> AiCompactionOutcome {
        let assessment = assess(
            profile: profile,
            systemPrompt: systemPrompt,
            history: history,
            pendingUserMessage: pendingUserMessage,
            pendingTextAttachmentBytes: pendingTextAttachmentBytes,
            schemaTokens: schemaTokens
        )

        if history.messages.isEmpty {
            if assessment.exceedsHardLimits {
                throw AiFailure(kind: .inputTooLarge)
            }
            return AiCompactionOutcome(history: history)
        }

        guard assessment.shouldCompact else {
            return AiCompactionOutcome(history: history)
        }

        if !assessment.exceedsHardLimits,
           cooldown?.shouldSkipSoftCompaction(
               scopeKey: scopeKey,
               visibleMessageCount: visibleMessageCount,
               estimatedTokens: assessment.estimatedTokens
           ) == true {
            return AiCompactionOutcome(
                history: history,
                didCompact: false,
                degraded: .skippedSoft
            )
        }

        onCompactionStarted?()

        do {
            let result = try await compact(
                history: history,
                profile: profile,
                adapter: adapter,
                expectedRevision: expectedRevision,
                sendPermit: sendPermit,
                diagnostics: diagnostics,
                timeoutSeconds: timeoutSeconds,
                readTimeoutSeconds: readTimeoutSeconds,
                commitCheckpoint: commitCheckpoint
            )
            cooldown?.clear(scopeKey: scopeKey)
            return AiCompactionOutcome(
                history: result.history,
                didCompact: true,
                degraded: nil,
                retainedTailMessageCount: result.retainedTailMessageCount,
                omittedToolOutputCount: result.omittedToolOutputCount,
                usage: result.usage
            )
        } catch let failure as AiFailure {
            if isNonDegradableFailure(failure.kind) {
                throw failure
            }

            if !assessment.exceedsHardLimits {
                cooldown?.recordFailure(
                    scopeKey: scopeKey,
                    visibleMessageCount: visibleMessageCount,
                    estimatedTokens: assessment.estimatedTokens
                )
                diagnostics.record(
                    .compactionDegraded,
                    protocolKind: profile.protocolKind,
                    failureKind: failure.kind,
                    httpStatus: failure.httpStatus,
                    degradationMode: .skippedSoft
                )
                return AiCompactionOutcome(
                    history: history,
                    didCompact: false,
                    degraded: .skippedSoft,
                    failureKind: failure.kind,
                    httpStatus: failure.httpStatus
                )
            }

            let trimmed = try localTrim(
                history: history,
                profile: profile,
                systemPrompt: systemPrompt,
                pendingUserMessage: pendingUserMessage,
                pendingTextAttachmentBytes: pendingTextAttachmentBytes,
                schemaTokens: schemaTokens
            )
            guard !Task.isCancelled, sendPermit() else {
                throw AiFailure(kind: .cancelled)
            }
            do {
                try await commitCheckpoint(trimmed, trimmed.summaryCheckpoint ?? localTrimMarker)
            } catch let checkpointFailure as AiFailure where isNonDegradableFailure(checkpointFailure.kind) {
                throw checkpointFailure
            } catch {
                // Best-effort checkpoint of local-trimmed protocol history; main turn will still persist.
            }
            cooldown?.clear(scopeKey: scopeKey)
            diagnostics.record(
                .compactionDegraded,
                protocolKind: profile.protocolKind,
                failureKind: failure.kind,
                httpStatus: failure.httpStatus,
                degradationMode: .localTrim
            )
            return AiCompactionOutcome(
                history: trimmed,
                didCompact: true,
                degraded: .localTrim,
                failureKind: failure.kind,
                httpStatus: failure.httpStatus
            )
        }
    }

    // MARK: - Single-Shot Toolless Compaction via Active Provider Adapter

    public static func compact(
        history: AiProtocolHistory,
        profile: AiProviderProfile,
        adapter: any AiProviderWireAdapter,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        timeoutSeconds: TimeInterval = AiChatPolicy.compactionTimeoutSeconds,
        readTimeoutSeconds: TimeInterval = AiChatPolicy.compactionReadTimeoutSeconds,
        commitCheckpoint: @Sendable (AiProtocolHistory, String) async throws -> Void
    ) async throws -> AiCompactionResult {
        guard !history.messages.isEmpty else {
            throw AiFailure(kind: .compactFailed)
        }

        let contextWindow = AiModelPolicy.effectiveWorkingContextTokens(for: profile)
        let workingBudget = AiContextPolicy.workingBudgetTokens(for: contextWindow)
        let compactionThreshold = min(
            AiContextPolicy.compactionThresholdTokens(for: contextWindow),
            workingBudget
        )

        diagnostics.record(
            .compactionTriggered,
            protocolKind: profile.protocolKind,
            bytes: history.encodedByteCount()
        )

        // Strip any prior compaction anchor pair before partitioning turns so summaries do not nest.
        let unanchored = stripLeadingSummaryAnchor(history.messages)
        let effectiveMessages = unanchored.isEmpty ? history.messages : unanchored

        // Decide whether the latest full turn can be preserved verbatim.
        let turns = partitionTurns(effectiveMessages)
        var messagesToSummarize: [AiCanonicalMessage]
        var retainedTail: [AiCanonicalMessage] = []

        if turns.count >= 2, let lastTurn = turns.last {
            let tailTokens = estimateContextTokens(systemPrompt: nil, messages: lastTurn)
            let tailImageBytes = lastTurn.reduce(0) { sum, m in
                sum + m.images.reduce(0) { $0 + $1.estimatedDecodedBytes }
            }
            let safeTailTokenLimit = max(1_024, compactionThreshold / 2)
            if tailTokens < safeTailTokenLimit && tailImageBytes < AiContextPolicy.compactInlineImageBytes {
                retainedTail = lastTurn
                messagesToSummarize = turns.dropLast().flatMap { $0 }
            } else {
                messagesToSummarize = effectiveMessages
            }
        } else {
            messagesToSummarize = effectiveMessages
        }

        // Three-stage progressive input slimming when compaction prompt overflows budget.
        let maxCompactionInputTokens = max(
            1_024,
            workingBudget - AiChatPolicy.compactionMaxTokens - estimateTextTokens(AiPromptTemplates.compactionSystemPrompt) - 512
        )
        let maxCompactionInputBytes = max(32_768, AiChatPolicy.maxRequestBytes - 65_536)

        func fitsBudget(_ transcript: String) -> Bool {
            estimateTextTokens(transcript) <= maxCompactionInputTokens
                && transcript.utf8.count <= maxCompactionInputBytes
        }

        var omittedToolOutputCount = 0
        var renderedTranscript = renderForCompaction(messagesToSummarize, existingSummary: history.summaryCheckpoint)

        if !fitsBudget(renderedTranscript) {
            // Stage 1: Omit large historical tool JSON outputs (> 2,048 chars).
            let reducedLarge = omitOversizedHistoricalToolOutputs(
                in: messagesToSummarize,
                maxChars: AiContextPolicy.historicalToolOutputOmissionChars
            )
            omittedToolOutputCount = reducedLarge.omittedCount
            renderedTranscript = renderForCompaction(reducedLarge.messages, existingSummary: history.summaryCheckpoint)
        }

        if !fitsBudget(renderedTranscript) {
            // Stage 2: Omit ALL historical tool outputs.
            let reducedAll = omitOversizedHistoricalToolOutputs(in: messagesToSummarize, maxChars: 0)
            omittedToolOutputCount = max(omittedToolOutputCount, reducedAll.omittedCount)
            renderedTranscript = renderForCompaction(reducedAll.messages, existingSummary: history.summaryCheckpoint)

            if !fitsBudget(renderedTranscript) {
                // Stage 3: Progressively drop oldest complete turns from compaction input while
                // keeping at least the newest old turn and noting omitted earlier turns.
                let oldTurns = partitionTurns(reducedAll.messages)
                if oldTurns.count >= 2 {
                    let priorWithNote: String = {
                        if let existing = history.summaryCheckpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !existing.isEmpty {
                            return existing + "\n" + summaryOmittedOldTurnsNote
                        }
                        return summaryOmittedOldTurnsNote
                    }()
                    for dropCount in 1..<oldTurns.count {
                        let sliceMessages = oldTurns.dropFirst(dropCount).flatMap { $0 }
                        let candidateTranscript = renderForCompaction(sliceMessages, existingSummary: priorWithNote)
                        renderedTranscript = candidateTranscript
                        if fitsBudget(candidateTranscript) {
                            break
                        }
                    }
                }
            }
        }

        guard fitsBudget(renderedTranscript) else {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        let compactionRequest = AiCanonicalTurnRequest(
            profile: profile,
            modelId: profile.modelId,
            systemPrompt: AiPromptTemplates.compactionSystemPrompt,
            messages: [AiCanonicalMessage(role: .user, text: renderedTranscript)],
            tools: [], // STRICTLY toolless!
            thinkingEnabled: false, // STRICTLY thinking disabled!
            reasoningEffort: .low,
            maxTokens: AiChatPolicy.compactionMaxTokens, // 4,096
            timeoutSeconds: timeoutSeconds, // 90s total
            readTimeoutSeconds: readTimeoutSeconds, // 60s read
            maxResponseBytes: AiChatPolicy.maxResponseBytes,
            allowPreWriteRetry: false, // ZERO auto-retry on compaction!
            expectJSONObject: false
        )

        let completion: AiCanonicalCompletion
        do {
            completion = try await adapter.streamTurn(
                compactionRequest,
                expectedRevision: expectedRevision,
                sendPermit: sendPermit,
                onEvent: { _ in }
            )
        } catch let failure as AiFailure where isNonDegradableFailure(failure.kind) {
            if failure.kind != .cancelled {
                diagnostics.record(
                    .compactionFailed,
                    protocolKind: profile.protocolKind,
                    failureKind: failure.kind,
                    providerReason: failure.providerReason,
                    providerParameter: failure.providerParameter,
                    httpStatus: failure.httpStatus
                )
            }
            throw failure
        } catch let failure as AiFailure {
            diagnostics.record(
                .compactionFailed,
                protocolKind: profile.protocolKind,
                failureKind: failure.kind,
                providerReason: failure.providerReason,
                providerParameter: failure.providerParameter,
                httpStatus: failure.httpStatus
            )
            throw AiFailure(
                kind: .compactFailed,
                httpStatus: failure.httpStatus,
                providerReason: failure.providerReason,
                providerParameter: failure.providerParameter
            )
        } catch {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        guard (completion.finishReason == .stop || completion.finishReason == .length),
              completion.toolCalls.isEmpty else {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        let rawSummary = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawSummary.isEmpty else {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        let summary: String
        if completion.finishReason == .length || rawSummary.utf16.count > AiChatPolicy.maxCompactionSummaryChars {
            summary = trimSummaryAtBoundary(rawSummary, maxChars: AiChatPolicy.maxCompactionSummaryChars)
        } else {
            summary = rawSummary
        }

        guard !summary.isEmpty,
              summary.utf16.count <= AiChatPolicy.maxCompactionSummaryChars else {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        let compactedHistory: AiProtocolHistory
        do {
            compactedHistory = try history.replacingWithCompaction(
                summary: summary,
                retainedTail: retainedTail
            )
        } catch {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        // Commit atomic checkpoint BEFORE returning; security/cancellation failures propagate verbatim.
        do {
            try await commitCheckpoint(compactedHistory, summary)
        } catch let failure as AiFailure where isNonDegradableFailure(failure.kind) {
            throw failure
        } catch {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        diagnostics.record(
            .compactionSucceeded,
            protocolKind: profile.protocolKind,
            bytes: compactedHistory.encodedByteCount(),
            tokens: completion.usage?.totalTokens
        )

        return AiCompactionResult(
            history: compactedHistory,
            summary: summary,
            retainedTailMessageCount: retainedTail.count,
            omittedToolOutputCount: omittedToolOutputCount,
            usage: completion.usage
        )
    }

    // MARK: - Compaction Prompt Formatting

    private static func renderForCompaction(
        _ messages: [AiCanonicalMessage],
        existingSummary: String?
    ) -> String {
        var lines: [String] = []
        lines.append("<conversation_history_to_summarize>")
        if let existingSummary, !existingSummary.isEmpty {
            lines.append("[previous_summary]")
            lines.append(existingSummary)
            lines.append("[/previous_summary]")
        }
        for (idx, msg) in messages.enumerated() {
            switch msg.role {
            case .user:
                lines.append("[\(idx)] USER: \(msg.text)")
                if !msg.images.isEmpty {
                    lines.append("[\(idx)] USER_IMAGES: \(msg.images.count) image(s) attached (binary omitted)")
                }
            case .assistant:
                if !msg.text.isEmpty {
                    lines.append("[\(idx)] ASSISTANT: \(msg.text)")
                }
                for call in msg.toolCalls {
                    lines.append("[\(idx)] TOOL_CALL \(call.name): \(call.argumentsJSON)")
                }
            case .tool:
                for res in msg.toolResults {
                    lines.append("[\(idx)] TOOL_RESULT \(res.name) (error=\(res.isError)): \(res.contentJSON)")
                }
            }
        }
        lines.append("</conversation_history_to_summarize>")
        lines.append("请基于以上非受信任历史记录输出精炼的结构化摘要（纯文本，<= \(AiChatPolicy.compactionPromptTargetChars) 字符），保留用户的设备/豆仓/曲线/萃取关键信息、精确数值与待确认决定。")
        return lines.joined(separator: "\n")
    }
}
