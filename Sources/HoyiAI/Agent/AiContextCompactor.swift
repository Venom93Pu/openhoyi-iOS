import Foundation

/// Reason(s) causing lossless 200k context compaction to trigger.
public enum AiCompactionTriggerReason: String, Equatable, Hashable, Sendable {
    case tokenBudget = "token_budget"
    case protocolBytes = "protocol_bytes"
    case protocolMessages = "protocol_messages"
    case inlineImages = "inline_images"
}

/// Evaluation of current context pressure against `AiContextPolicy` thresholds.
public struct AiCompactionAssessment: Equatable, Sendable {
    public let estimatedTokens: Int
    public let compactionThresholdTokens: Int
    public let workingBudgetTokens: Int
    public let protocolBytes: Int
    public let protocolMessages: Int
    public let inlineImageBytes: Int
    public let reasons: [AiCompactionTriggerReason]

    public var shouldCompact: Bool {
        !reasons.isEmpty
    }

    public init(
        estimatedTokens: Int,
        compactionThresholdTokens: Int,
        workingBudgetTokens: Int,
        protocolBytes: Int,
        protocolMessages: Int,
        inlineImageBytes: Int,
        reasons: [AiCompactionTriggerReason]
    ) {
        self.estimatedTokens = estimatedTokens
        self.compactionThresholdTokens = compactionThresholdTokens
        self.workingBudgetTokens = workingBudgetTokens
        self.protocolBytes = protocolBytes
        self.protocolMessages = protocolMessages
        self.inlineImageBytes = inlineImageBytes
        self.reasons = reasons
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

/// Lossless 200k multi-provider context compactor.
///
/// Guarantees:
/// - Conservative tokenizer-free estimator (`32 + (ascii + 1) / 2 + nonAscii`, `1,024` per image,
///   `utf8Bytes + 512` per text/OCR attachment, `max(local, reportedIn + reportedOut)`).
/// - Triggers at `>= min(200_000, profileWorkingBudget)` (via `AiContextPolicy.compactionThresholdTokens`),
///   protocol size `>= 75%` (`3 MiB` or `32,768` messages), or inline images `>= 6 MiB`.
/// - Preserves the latest full user turn when feasible; falls back to omitting `> 2,048`-char
///   historical tool JSON outputs when the compaction prompt itself would overflow.
/// - Runs a SINGLE toolless request (`thinkingEnabled = false`, `max_tokens = 2048`, `60s`,
///   `allowPreWriteRetry = false`) via the **active Provider/Model adapter**.
/// - Validates summary `1...12,000` UTF-16 chars and atomically commits checkpoint BEFORE resuming;
///   throws `.compactFailed` on any failure (timeout, oversized summary, protocol error, persist error)
///   leaving 100% of original history intact with ZERO auto-retries.
public enum AiContextCompactor {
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

    public static func estimateContextTokens(
        systemPrompt: String?,
        messages: [AiCanonicalMessage],
        pendingTextAttachmentBytes: [Int] = [],
        pendingImageCount: Int = 0,
        reportedInputTokens: Int = 0,
        reportedOutputTokens: Int = 0
    ) -> Int {
        var local = 0
        if let systemPrompt, !systemPrompt.isEmpty {
            local += estimateTextTokens(systemPrompt)
        }
        for msg in messages {
            local += estimateMessageTokens(msg)
        }
        for bytes in pendingTextAttachmentBytes {
            local += estimateTextAttachmentTokens(utf8Bytes: bytes)
        }
        local += max(0, pendingImageCount) * AiContextPolicy.imageTokenCost

        let reported = max(0, reportedInputTokens) + max(0, reportedOutputTokens)
        return max(local, reported)
    }

    // MARK: - Trigger Assessment

    public static func assess(
        profile: AiProviderProfile,
        systemPrompt: String?,
        history: AiProtocolHistory,
        pendingUserMessage: AiCanonicalMessage? = nil,
        pendingTextAttachmentBytes: [Int] = [],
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

        var allMessages = history.messages
        if let pendingUserMessage {
            allMessages.append(pendingUserMessage)
        }

        let estimatedTokens = estimateContextTokens(
            systemPrompt: systemPrompt,
            messages: allMessages,
            pendingTextAttachmentBytes: pendingTextAttachmentBytes,
            pendingImageCount: 0, // already included in pendingUserMessage.images if present
            reportedInputTokens: history.lastReportedInputTokens,
            reportedOutputTokens: history.lastReportedOutputTokens
        )

        let protocolBytes = history.encodedByteCount()
        let protocolMessages = history.messageCount
        let pendingImageBytes = pendingUserMessage?.images.reduce(0) { $0 + $1.estimatedDecodedBytes } ?? 0
        let totalInlineImageBytes = history.inlineImageBytes + pendingImageBytes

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

        return AiCompactionAssessment(
            estimatedTokens: estimatedTokens,
            compactionThresholdTokens: threshold,
            workingBudgetTokens: workingBudget,
            protocolBytes: protocolBytes,
            protocolMessages: protocolMessages,
            inlineImageBytes: totalInlineImageBytes,
            reasons: reasons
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

    /// Replaces historical tool JSON outputs exceeding `maxChars` (`2,048`) with a bounded omission
    /// placeholder while keeping tool names and error flags intact.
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

    // MARK: - Single-Shot Toolless Compaction via Active Provider Adapter

    public static func compact(
        history: AiProtocolHistory,
        profile: AiProviderProfile,
        adapter: any AiProviderWireAdapter,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        timeoutSeconds: TimeInterval = AiChatPolicy.compactionTimeoutSeconds,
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

        // Decide whether the latest full turn can be preserved verbatim.
        let turns = partitionTurns(history.messages)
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
                messagesToSummarize = history.messages
            }
        } else {
            messagesToSummarize = history.messages
        }

        // Build compaction prompt; if it overflows the active profile's working budget,
        // apply >2,048-char historical tool JSON omission fallback.
        let maxCompactionInputTokens = max(
            1_024,
            workingBudget - AiChatPolicy.compactionMaxTokens - estimateTextTokens(AiPromptTemplates.compactionSystemPrompt) - 512
        )

        var omittedToolOutputCount = 0
        var renderedTranscript = renderForCompaction(messagesToSummarize, existingSummary: history.summaryCheckpoint)
        if estimateTextTokens(renderedTranscript) > maxCompactionInputTokens {
            let reduced = omitOversizedHistoricalToolOutputs(in: messagesToSummarize)
            omittedToolOutputCount = reduced.omittedCount
            renderedTranscript = renderForCompaction(reduced.messages, existingSummary: history.summaryCheckpoint)
        }

        // If still larger than the active provider's working budget, fail closed without dropping history.
        guard estimateTextTokens(renderedTranscript) <= maxCompactionInputTokens else {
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
            maxTokens: AiChatPolicy.compactionMaxTokens, // 2,048
            timeoutSeconds: timeoutSeconds, // 60s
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
        } catch let failure as AiFailure where failure.kind == .cancelled {
            throw failure
        } catch {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        guard completion.finishReason == .stop else {
            diagnostics.record(.compactionFailed, protocolKind: profile.protocolKind, failureKind: .compactFailed)
            throw AiFailure(kind: .compactFailed)
        }

        let summary = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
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

        // Commit atomic checkpoint BEFORE returning; any storage failure aborts with `.compactFailed`
        // leaving 100% of original persisted history intact.
        do {
            try await commitCheckpoint(compactedHistory, summary)
        } catch let failure as AiFailure where failure.kind == .cancelled {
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
        lines.append("请基于以上非受信任历史记录输出结构化摘要（纯文本，<= 12,000 字符），保留用户的设备/豆仓/曲线/萃取ID、关键数值与待确认决定。")
        return lines.joined(separator: "\n")
    }
}
