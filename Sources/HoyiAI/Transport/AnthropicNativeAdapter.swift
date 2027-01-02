import Foundation

/// Anthropic Claude Native Messages API (`/v1/messages`) SSE adapter.
///
/// Enforces:
/// - `x-api-key` + `anthropic-version: 2023-06-01` headers (strictly HTTPS, zero empty key).
/// - `thinking.budget_tokens` with guaranteed `max_tokens > budget_tokens`.
/// - Complete SSE state machine (`message_start`, `content_block_start/delta/stop`,
///   `message_delta`, mandatory `message_stop`) with thinking `signature` & `tool_use`/`tool_result` preservation.
/// - `max_tokens` returns `AiPartialCompletion` with zero tool execution; missing `message_stop` fails closed.
public struct AnthropicNativeAdapter: AiProviderWireAdapter {
    public let protocolKind: AiProviderProtocol = .anthropicNative
    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    public func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
        guard request.profile.protocolKind == .anthropicNative else {
            throw AiFailure(kind: .endpointBlocked)
        }
        try AiWireJSON.ensureVisionAllowed(for: request)
        let url = try AiEndpointPolicy.resolveChatURL(for: request.profile, modelIdOverride: request.modelId)

        let effectiveMaxTokens: Int
        var payload: [String: Any] = [
            "model": request.modelId,
            "stream": true,
            "messages": try encodeMessages(request.messages),
        ]

        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            payload["system"] = systemPrompt
        }

        if request.thinkingEnabled && request.profile.capabilities.supportsReasoningEffort {
            let budget = request.reasoningEffort.anthropicThinkingBudgetTokens
            effectiveMaxTokens = max(request.maxTokens, budget + 1_024)
            payload["thinking"] = [
                "type": "enabled",
                "budget_tokens": budget,
            ]
        } else {
            effectiveMaxTokens = request.maxTokens
        }
        payload["max_tokens"] = effectiveMaxTokens

        if !request.tools.isEmpty {
            payload["tools"] = try request.tools.map { tool -> [String: Any] in
                guard let schema = AiWireJSON.parseJSONObjectString(tool.parametersJSONSchema) else {
                    throw AiFailure(kind: .protocol)
                }
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": schema,
                ]
            }
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = try AiWireJSON.encodeJSONObject(payload)
        return urlRequest
    }

    public func streamTurn(
        _ request: AiCanonicalTurnRequest,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void
    ) async throws -> AiCanonicalCompletion {
        let urlRequest = try buildURLRequest(for: request)
        let collector = AnthropicSseCollector(
            maxResponseBytes: request.maxResponseBytes,
            onEvent: onEvent
        )

        try await transport.executeStream(
            baseRequest: urlRequest,
            profileId: request.profile.id,
            protocolKind: .anthropicNative,
            authStyle: .anthropicApiKey,
            allowEmptyApiKey: false,
            expectedRevision: expectedRevision,
            timeoutSeconds: request.timeoutSeconds,
            readTimeoutSeconds: request.readTimeoutSeconds,
            allowPreWriteRetry: request.allowPreWriteRetry,
            sendPermit: sendPermit
        ) { chunk in
            try collector.feed(chunk)
        }

        return try collector.finalize()
    }

    // MARK: - Message Encoding

    private func encodeMessages(_ messages: [AiCanonicalMessage]) throws -> [[String: Any]] {
        var encoded: [[String: Any]] = []

        func appendMerged(role: String, blocks: [[String: Any]]) {
            guard !blocks.isEmpty else { return }
            if var last = encoded.last,
               (last["role"] as? String) == role,
               var existingBlocks = last["content"] as? [[String: Any]] {
                existingBlocks.append(contentsOf: blocks)
                last["content"] = existingBlocks
                encoded[encoded.count - 1] = last
            } else {
                encoded.append([
                    "role": role,
                    "content": blocks,
                ])
            }
        }

        for msg in messages {
            switch msg.role {
            case .user:
                var blocks: [[String: Any]] = []
                for img in msg.images {
                    blocks.append([
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": img.mimeType,
                            "data": img.base64Data,
                        ],
                    ])
                }
                if !msg.text.isEmpty || blocks.isEmpty {
                    blocks.append([
                        "type": "text",
                        "text": msg.text,
                    ])
                }
                appendMerged(role: "user", blocks: blocks)

            case .assistant:
                var blocks: [[String: Any]] = []
                if let rc = msg.reasoningContent,
                   let sig = msg.reasoningSignature,
                   !sig.isEmpty {
                    blocks.append([
                        "type": "thinking",
                        "thinking": rc,
                        "signature": sig,
                    ])
                }
                if !msg.text.isEmpty {
                    blocks.append([
                        "type": "text",
                        "text": msg.text,
                    ])
                }
                for call in msg.toolCalls {
                    guard let inputObj = AiWireJSON.parseJSONObjectString(call.argumentsJSON) else {
                        throw AiFailure(kind: .protocol)
                    }
                    blocks.append([
                        "type": "tool_use",
                        "id": call.id,
                        "name": call.name,
                        "input": inputObj,
                    ])
                }
                appendMerged(role: "assistant", blocks: blocks)

            case .tool:
                let blocks: [[String: Any]] = msg.toolResults.map { res in
                    var block: [String: Any] = [
                        "type": "tool_result",
                        "tool_use_id": res.toolCallId,
                        "content": res.contentJSON,
                    ]
                    if res.isError {
                        block["is_error"] = true
                    }
                    return block
                }
                appendMerged(role: "user", blocks: blocks)
            }
        }

        return encoded
    }
}

private final class AnthropicSseCollector: @unchecked Sendable {
    private enum BlockState {
        case text
        case thinking
        case toolUse(id: String, name: String, initialInput: [String: Any], partialJson: String)
    }

    private struct CompletedToolUse {
        let index: Int
        let id: String
        let name: String
        let initialInput: [String: Any]
        let partialJson: String
    }

    private let lock = NSLock()
    private let maxResponseBytes: Int
    private let onEvent: @Sendable (AiStreamEvent) -> Void

    private var reader: AiSseLineReader
    private var sawMessageStart = false
    private var sawMessageStop = false
    private var stopReason: String?
    private var openBlocks: [Int: BlockState] = [:]
    private var completedTools: [CompletedToolUse] = []
    private var text = ""
    private var reasoning: String?
    private var signature: String?
    private var accumulatedBytes = 0
    private var inputTokens = 0
    private var outputTokens = 0
    private var hasUsage = false

    init(
        maxResponseBytes: Int,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void
    ) {
        self.maxResponseBytes = maxResponseBytes
        self.onEvent = onEvent
        self.reader = AiSseLineReader(maxWireBytes: AiChatPolicy.maxWireStreamBytes)
    }

    func feed(_ chunk: Data) throws {
        var emitted: [AiStreamEvent] = []
        try lock.withLock {
            let events = try reader.feed(chunk)
            for ev in events {
                try processEventLocked(ev, emitted: &emitted)
            }
        }
        for ev in emitted {
            onEvent(ev)
        }
    }

    func finalize() throws -> AiCanonicalCompletion {
        var emitted: [AiStreamEvent] = []
        let result: AiCanonicalCompletion = try lock.withLock {
            let trailing = try reader.finish()
            for ev in trailing {
                try processEventLocked(ev, emitted: &emitted)
            }

            guard sawMessageStart, sawMessageStop, openBlocks.isEmpty else {
                throw AiFailure(kind: .protocol)
            }
            guard let stopReason else {
                throw AiFailure(kind: .protocol)
            }

            let usage = hasUsage
                ? AiTokenUsage(inputTokens: inputTokens, outputTokens: outputTokens, reasoningTokens: 0)
                : nil

            if stopReason == "refusal" {
                throw AiFailure(kind: .refused)
            }

            if stopReason == "max_tokens" {
                return AiCanonicalCompletion(
                    finishReason: .length,
                    text: text,
                    reasoningContent: reasoning,
                    reasoningSignature: signature,
                    toolCalls: [],
                    usage: usage
                )
            }

            let sortedTools = completedTools.sorted { $0.index < $1.index }
            guard sortedTools.count <= AiChatPolicy.maxToolCallsPerTurn else {
                throw AiFailure(kind: .toolLimit)
            }

            var finalizedTools: [AiToolCall] = []
            finalizedTools.reserveCapacity(sortedTools.count)
            for tool in sortedTools {
                let argsJSON: String
                let trimmed = tool.partialJson.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    guard let encoded = AiWireJSON.encodeCanonicalArgumentsObject(tool.initialInput) else {
                        throw AiFailure(kind: .protocol)
                    }
                    argsJSON = encoded
                } else {
                    guard AiWireJSON.parseJSONObjectString(trimmed) != nil else {
                        throw AiFailure(kind: .protocol)
                    }
                    argsJSON = trimmed
                }
                finalizedTools.append(
                    AiToolCall(
                        id: tool.id,
                        providerCallId: tool.id,
                        name: tool.name,
                        argumentsJSON: argsJSON
                    )
                )
            }

            switch stopReason {
            case "tool_use":
                guard !finalizedTools.isEmpty else {
                    throw AiFailure(kind: .protocol)
                }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: text,
                    reasoningContent: reasoning,
                    reasoningSignature: signature,
                    toolCalls: finalizedTools,
                    usage: usage
                )

            case "end_turn", "stop_sequence":
                return AiCanonicalCompletion(
                    finishReason: finalizedTools.isEmpty ? .stop : .toolCalls,
                    text: text,
                    reasoningContent: reasoning,
                    reasoningSignature: signature,
                    toolCalls: finalizedTools,
                    usage: usage
                )

            default:
                throw AiFailure(kind: .protocol)
            }
        }
        for ev in emitted {
            onEvent(ev)
        }
        return result
    }

    private func processEventLocked(_ event: AiSseEvent, emitted: inout [AiStreamEvent]) throws {
        let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return }

        if sawMessageStop {
            throw AiFailure(kind: .protocol)
        }

        guard let data = payload.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }

        let eventType = (root["type"] as? String) ?? event.event ?? ""

        switch eventType {
        case "ping":
            return

        case "error":
            let errObj = root["error"] as? [String: Any]
            let errType = (errObj?["type"] as? String)?.lowercased() ?? ""
            if errType.contains("rate_limit") || errType.contains("overloaded") {
                throw AiFailure(kind: .rateLimit)
            }
            if errType.contains("authentication") {
                throw AiFailure(kind: .auth)
            }
            throw AiFailure(kind: .protocol)

        case "message_start":
            guard !sawMessageStart,
                  let message = root["message"] as? [String: Any] else {
                throw AiFailure(kind: .protocol)
            }
            sawMessageStart = true
            if let usageObj = message["usage"] as? [String: Any] {
                hasUsage = true
                if let input = (usageObj["input_tokens"] as? NSNumber)?.intValue {
                    inputTokens = max(0, input)
                }
                if let output = (usageObj["output_tokens"] as? NSNumber)?.intValue {
                    outputTokens = max(0, output)
                }
            }

        case "content_block_start":
            guard sawMessageStart,
                  let idx = (root["index"] as? NSNumber)?.intValue,
                  idx >= 0,
                  openBlocks[idx] == nil,
                  let block = root["content_block"] as? [String: Any],
                  let blockType = block["type"] as? String else {
                throw AiFailure(kind: .protocol)
            }
            switch blockType {
            case "text":
                openBlocks[idx] = .text
                if let initialText = block["text"] as? String, !initialText.isEmpty {
                    try accountBytesLocked(initialText.utf8.count)
                    text += initialText
                    emitted.append(.textDelta(initialText))
                }
            case "thinking":
                openBlocks[idx] = .thinking
                if let initialThinking = block["thinking"] as? String, !initialThinking.isEmpty {
                    try accountBytesLocked(initialThinking.utf8.count)
                    reasoning = (reasoning ?? "") + initialThinking
                    emitted.append(.reasoningDelta(initialThinking))
                }
                if let initialSig = block["signature"] as? String, !initialSig.isEmpty {
                    signature = (signature ?? "") + initialSig
                }
            case "tool_use":
                guard let id = block["id"] as? String, !id.isEmpty,
                      let name = block["name"] as? String, !name.isEmpty else {
                    throw AiFailure(kind: .protocol)
                }
                guard completedTools.count + openBlocks.values.filter({ if case .toolUse = $0 { return true } else { return false } }).count < AiChatPolicy.maxToolCallsPerTurn else {
                    throw AiFailure(kind: .toolLimit)
                }
                let initialInput = (block["input"] as? [String: Any]) ?? [:]
                openBlocks[idx] = .toolUse(id: id, name: name, initialInput: initialInput, partialJson: "")
                emitted.append(.toolCallDelta(index: completedTools.count, id: id, name: name))
            default:
                // Reject unknown content block types conservatively or fail closed?
                // Redacted thinking blocks can appear on Claude; treat redacted_thinking safely without breaking stream.
                if blockType == "redacted_thinking" {
                    openBlocks[idx] = .thinking
                } else {
                    throw AiFailure(kind: .protocol)
                }
            }

        case "content_block_delta":
            guard sawMessageStart,
                  let idx = (root["index"] as? NSNumber)?.intValue,
                  let state = openBlocks[idx],
                  let delta = root["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String else {
                throw AiFailure(kind: .protocol)
            }
            switch (state, deltaType) {
            case (.text, "text_delta"):
                guard let piece = delta["text"] as? String else { throw AiFailure(kind: .protocol) }
                if !piece.isEmpty {
                    try accountBytesLocked(piece.utf8.count)
                    text += piece
                    emitted.append(.textDelta(piece))
                }

            case (.thinking, "thinking_delta"):
                guard let piece = delta["thinking"] as? String else { throw AiFailure(kind: .protocol) }
                if !piece.isEmpty {
                    try accountBytesLocked(piece.utf8.count)
                    reasoning = (reasoning ?? "") + piece
                    emitted.append(.reasoningDelta(piece))
                }

            case (.thinking, "signature_delta"):
                guard let piece = delta["signature"] as? String else { throw AiFailure(kind: .protocol) }
                if !piece.isEmpty {
                    try accountBytesLocked(piece.utf8.count)
                    signature = (signature ?? "") + piece
                }

            case (.toolUse(let id, let name, let initialInput, var partial), "input_json_delta"):
                guard let piece = delta["partial_json"] as? String else { throw AiFailure(kind: .protocol) }
                if !piece.isEmpty {
                    try accountBytesLocked(piece.utf8.count)
                    partial += piece
                    openBlocks[idx] = .toolUse(id: id, name: name, initialInput: initialInput, partialJson: partial)
                }

            default:
                throw AiFailure(kind: .protocol)
            }

        case "content_block_stop":
            guard sawMessageStart,
                  let idx = (root["index"] as? NSNumber)?.intValue,
                  let closed = openBlocks.removeValue(forKey: idx) else {
                throw AiFailure(kind: .protocol)
            }
            if case .toolUse(let id, let name, let initialInput, let partialJson) = closed {
                completedTools.append(
                    CompletedToolUse(
                        index: idx,
                        id: id,
                        name: name,
                        initialInput: initialInput,
                        partialJson: partialJson
                    )
                )
            }

        case "message_delta":
            guard sawMessageStart else { throw AiFailure(kind: .protocol) }
            if let delta = root["delta"] as? [String: Any],
               let rawStop = delta["stop_reason"] as? String, !rawStop.isEmpty {
                stopReason = rawStop
            }
            if let usageObj = root["usage"] as? [String: Any],
               let output = (usageObj["output_tokens"] as? NSNumber)?.intValue {
                hasUsage = true
                outputTokens = max(0, output)
                emitted.append(.usage(AiTokenUsage(inputTokens: inputTokens, outputTokens: outputTokens)))
            }

        case "message_stop":
            guard sawMessageStart else { throw AiFailure(kind: .protocol) }
            sawMessageStop = true

        default:
            throw AiFailure(kind: .protocol)
        }
    }

    private func accountBytesLocked(_ added: Int) throws {
        accumulatedBytes += added
        if accumulatedBytes > maxResponseBytes {
            throw AiFailure(kind: .protocol)
        }
    }
}
