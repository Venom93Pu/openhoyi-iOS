import Foundation

/// Shared strict OpenAI-style Chat Completions SSE stream consumer used by both
/// `DeepSeekOfficialAdapter` and `OpenAICompatibleAdapter` (parameterized by protocol rules).
internal final class OpenAIStyleSseCollector: @unchecked Sendable {
    private struct ToolCallDraft {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    private let lock = NSLock()
    private let maxResponseBytes: Int
    private let acceptAlternateReasoningField: Bool
    private let onEvent: @Sendable (AiStreamEvent) -> Void

    private var reader: AiSseLineReader
    private var sawDone = false
    private var sawRefusal = false
    private var finishReason: String?
    private var text = ""
    private var reasoning: String?
    private var accumulatedTextBytes = 0
    private var toolDrafts: [Int: ToolCallDraft] = [:]
    private var usage: AiTokenUsage?

    init(
        maxResponseBytes: Int,
        acceptAlternateReasoningField: Bool,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void
    ) {
        self.maxResponseBytes = maxResponseBytes
        self.acceptAlternateReasoningField = acceptAlternateReasoningField
        self.onEvent = onEvent
        self.reader = AiSseLineReader(maxWireBytes: AiChatPolicy.maxWireStreamBytes)
    }

    func feed(_ chunk: Data) throws {
        var emitted: [AiStreamEvent] = []
        try lock.withLock {
            let events = try reader.feed(chunk)
            for event in events {
                try processEventLocked(event, emitted: &emitted)
            }
        }
        for ev in emitted {
            onEvent(ev)
        }
    }

    func finalize() throws -> AiCanonicalCompletion {
        var emitted: [AiStreamEvent] = []
        let completion: AiCanonicalCompletion = try lock.withLock {
            let trailing = try reader.finish()
            for event in trailing {
                try processEventLocked(event, emitted: &emitted)
            }

            // Strict terminal check: MUST observe `data: [DONE]` before EOF.
            guard sawDone else {
                throw AiFailure(kind: .protocol)
            }

            // Safety/refusal preempts ordinary completion text.
            if sawRefusal || finishReason == "content_filter" {
                throw AiFailure(kind: .refused)
            }

            guard let rawFinish = finishReason else {
                throw AiFailure(kind: .protocol)
            }

            if rawFinish == "length" {
                // Length truncation returns AiPartialCompletion with ZERO tool execution.
                return AiCanonicalCompletion(
                    finishReason: .length,
                    text: text,
                    reasoningContent: reasoning,
                    toolCalls: [],
                    usage: usage
                )
            }

            // Validate assembled tool calls (contiguous 0..<count, valid JSON object arguments).
            var finalizedTools: [AiToolCall] = []
            if !toolDrafts.isEmpty {
                guard toolDrafts.count <= AiChatPolicy.maxToolCallsPerTurn else {
                    throw AiFailure(kind: .toolLimit)
                }
                for index in 0..<toolDrafts.count {
                    guard let draft = toolDrafts[index],
                          !draft.id.isEmpty,
                          !draft.name.isEmpty,
                          AiWireJSON.parseJSONObjectString(draft.arguments) != nil else {
                        throw AiFailure(kind: .protocol)
                    }
                    finalizedTools.append(
                        AiToolCall(
                            id: draft.id,
                            providerCallId: draft.id,
                            name: draft.name,
                            argumentsJSON: draft.arguments
                        )
                    )
                }
            }

            switch rawFinish {
            case "tool_calls":
                guard !finalizedTools.isEmpty else {
                    throw AiFailure(kind: .protocol)
                }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: text,
                    reasoningContent: reasoning,
                    toolCalls: finalizedTools,
                    usage: usage
                )

            case "stop":
                return AiCanonicalCompletion(
                    finishReason: finalizedTools.isEmpty ? .stop : .toolCalls,
                    text: text,
                    reasoningContent: reasoning,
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
        return completion
    }

    private func processEventLocked(_ event: AiSseEvent, emitted: inout [AiStreamEvent]) throws {
        let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return }

        if sawDone {
            // No non-empty payload permitted after `[DONE]`.
            throw AiFailure(kind: .protocol)
        }

        if payload == "[DONE]" {
            sawDone = true
            return
        }

        guard let data = payload.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }

        if let errorValue = root["error"], !(errorValue is NSNull) {
            throw AiFailure(kind: .protocol)
        }

        if let usageObj = root["usage"] as? [String: Any] {
            let promptTokens = (usageObj["prompt_tokens"] as? NSNumber)?.intValue ?? 0
            let completionTokens = (usageObj["completion_tokens"] as? NSNumber)?.intValue ?? 0
            let details = usageObj["completion_tokens_details"] as? [String: Any]
            let reasoningTokens = (details?["reasoning_tokens"] as? NSNumber)?.intValue ?? 0
            let nextUsage = AiTokenUsage(
                inputTokens: promptTokens,
                outputTokens: completionTokens,
                reasoningTokens: reasoningTokens
            )
            usage = nextUsage
            emitted.append(.usage(nextUsage))
        }

        guard let choices = root["choices"] as? [Any] else {
            // Usage-only trailing chunk without choices is allowed.
            return
        }
        if choices.isEmpty {
            return
        }
        // Strictly single choice[0] only.
        guard choices.count == 1, let choice = choices[0] as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }

        if let delta = choice["delta"] as? [String: Any] {
            if let refusal = delta["refusal"] as? String, !refusal.isEmpty {
                sawRefusal = true
            }

            let reasoningPiece: String?
            if let rc = delta["reasoning_content"] as? String, !rc.isEmpty {
                reasoningPiece = rc
            } else if acceptAlternateReasoningField,
                      let alt = delta["reasoning"] as? String, !alt.isEmpty {
                reasoningPiece = alt
            } else {
                reasoningPiece = nil
            }
            if let piece = reasoningPiece {
                try accountBytesLocked(piece.utf8.count)
                reasoning = (reasoning ?? "") + piece
                emitted.append(.reasoningDelta(piece))
            }

            if let content = delta["content"] as? String, !content.isEmpty {
                try accountBytesLocked(content.utf8.count)
                text += content
                emitted.append(.textDelta(content))
            }

            if let rawTools = delta["tool_calls"] as? [Any] {
                for rawItem in rawTools {
                    guard let item = rawItem as? [String: Any],
                          let idxNum = item["index"] as? NSNumber else {
                        throw AiFailure(kind: .protocol)
                    }
                    let index = idxNum.intValue
                    guard (0..<AiChatPolicy.maxToolCallsPerTurn).contains(index) else {
                        throw AiFailure(kind: .toolLimit)
                    }
                    var draft = toolDrafts[index] ?? ToolCallDraft()
                    let idDelta = item["id"] as? String
                    if let id = idDelta, !id.isEmpty {
                        draft.id += id
                    }
                    var nameDelta: String?
                    if let fn = item["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            draft.name += name
                            nameDelta = name
                        }
                        if let args = fn["arguments"] as? String, !args.isEmpty {
                            try accountBytesLocked(args.utf8.count)
                            draft.arguments += args
                        }
                    }
                    toolDrafts[index] = draft
                    if idDelta != nil || nameDelta != nil {
                        emitted.append(.toolCallDelta(index: index, id: idDelta, name: nameDelta))
                    }
                }
            }
        }

        if let rawFinish = choice["finish_reason"] as? String, !rawFinish.isEmpty {
            finishReason = rawFinish
            if rawFinish == "content_filter" {
                sawRefusal = true
            }
        }
    }

    private func accountBytesLocked(_ added: Int) throws {
        accumulatedTextBytes += added
        if accumulatedTextBytes > maxResponseBytes {
            throw AiFailure(kind: .protocol)
        }
    }
}

/// Shared OpenAI-format message & tool serializer.
internal enum OpenAIStyleWireEncoder {
    static func encodeMessages(
        systemPrompt: String?,
        messages: [AiCanonicalMessage],
        includeReasoningContent: Bool
    ) throws -> [[String: Any]] {
        var wireMessages: [[String: Any]] = []
        if let systemPrompt, !systemPrompt.isEmpty {
            wireMessages.append([
                "role": "system",
                "content": systemPrompt,
            ])
        }

        for msg in messages {
            switch msg.role {
            case .user:
                if msg.images.isEmpty {
                    wireMessages.append([
                        "role": "user",
                        "content": msg.text,
                    ])
                } else {
                    var parts: [[String: Any]] = []
                    if !msg.text.isEmpty {
                        parts.append(["type": "text", "text": msg.text])
                    }
                    for img in msg.images {
                        parts.append([
                            "type": "image_url",
                            "image_url": [
                                "url": "data:\(img.mimeType);base64,\(img.base64Data)",
                            ],
                        ])
                    }
                    wireMessages.append([
                        "role": "user",
                        "content": parts,
                    ])
                }

            case .assistant:
                var dict: [String: Any] = [
                    "role": "assistant",
                    "content": msg.text,
                ]
                if includeReasoningContent, let rc = msg.reasoningContent {
                    dict["reasoning_content"] = rc
                }
                if !msg.toolCalls.isEmpty {
                    dict["tool_calls"] = msg.toolCalls.map { call -> [String: Any] in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": [
                                "name": call.name,
                                "arguments": call.argumentsJSON,
                            ],
                        ]
                    }
                }
                wireMessages.append(dict)

            case .tool:
                for result in msg.toolResults {
                    wireMessages.append([
                        "role": "tool",
                        "tool_call_id": result.toolCallId,
                        "content": result.contentJSON,
                    ])
                }
            }
        }
        return wireMessages
    }

    static func encodeTools(_ tools: [AiCanonicalToolDeclaration]) throws -> [[String: Any]] {
        try tools.map { tool in
            guard let schema = AiWireJSON.parseJSONObjectString(tool.parametersJSONSchema) else {
                throw AiFailure(kind: .protocol)
            }
            return [
                "type": "function",
                "function": [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": schema,
                ],
            ]
        }
    }
}

/// DeepSeek Official native wire-protocol adapter targeting the hardcoded
/// `https://api.deepseek.com/chat/completions` HTTPS endpoint with `thinking`,
/// `reasoning_effort`, `safety_check: high`, strict single `choice[0]`, and `[DONE]`.
public struct DeepSeekOfficialAdapter: AiProviderWireAdapter {
    public let protocolKind: AiProviderProtocol = .deepseekOfficial
    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    public func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
        guard request.profile.protocolKind == .deepseekOfficial else {
            throw AiFailure(kind: .endpointBlocked)
        }
        try AiWireJSON.ensureVisionAllowed(for: request)
        let url = try AiEndpointPolicy.resolveChatURL(for: request.profile, modelIdOverride: request.modelId)
        let verifiedURL = try AiEndpointPolicy.assertDeepSeekOfficialURL(
            url,
            expected: AiEndpointPolicy.deepSeekChatURLString
        )

        var payload: [String: Any] = [
            "model": request.modelId,
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": request.maxTokens,
            "safety_check": "high",
            "thinking": ["type": request.thinkingEnabled ? "enabled" : "disabled"],
            "messages": try OpenAIStyleWireEncoder.encodeMessages(
                systemPrompt: request.systemPrompt,
                messages: request.messages,
                includeReasoningContent: true
            ),
        ]
        if request.thinkingEnabled {
            payload["reasoning_effort"] = request.reasoningEffort.rawValue
        }
        if !request.tools.isEmpty {
            payload["tools"] = try OpenAIStyleWireEncoder.encodeTools(request.tools)
        }
        if request.expectJSONObject {
            payload["response_format"] = ["type": "json_object"]
        }

        var urlRequest = URLRequest(url: verifiedURL)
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
        let collector = OpenAIStyleSseCollector(
            maxResponseBytes: request.maxResponseBytes,
            acceptAlternateReasoningField: false,
            onEvent: onEvent
        )

        try await transport.executeStream(
            baseRequest: urlRequest,
            profileId: request.profile.id,
            protocolKind: .deepseekOfficial,
            authStyle: .bearer,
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
}
