import Foundation

/// Google Gemini Native `:streamGenerateContent?alt=sse` adapter.
///
/// Strict security & wire invariants:
/// - API key is sent STRICTLY in `x-goog-api-key` HTTP header (NEVER in URL query parameters).
/// - Strictly HTTPS only; validates `modelId` against `[A-Za-z0-9._-]{1,128}` without `..`.
/// - **No `[DONE]` sentinel**: terminal completion strictly requires observing a valid
///   `candidates[0].finishReason` before clean HTTP EOF; premature EOF without `finishReason` fails closed.
/// - `promptFeedback.blockReason` and safety/recitation finish reasons preempt as `.refused`.
/// - `MAX_TOKENS` returns `AiPartialCompletion` with zero tool execution.
/// - Handles `functionCall` both WITH and WITHOUT `id`, pairing `functionResponse` accurately
///   by `name` + optional `id`, and preserves `thoughtSignature` verbatim across turns.
public struct GeminiNativeAdapter: AiProviderWireAdapter {
    public let protocolKind: AiProviderProtocol = .geminiNative
    private let transport: AiSafeTransport

    private static let geminiThinkingLevelSeriesPrefixes: [String] = [
        "gemini-4",
        "gemini-3",
        "gemini-helium",
        "gemini-neon",
        "gemini-carbon",
        "gemini-hydrogen",
    ]

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    /// Returns `true` when the Gemini model uses `thinkingConfig.thinkingLevel` (Gemini 3 / 4)
    /// instead of legacy `thinkingConfig.thinkingBudget` (Gemini 2.5 and earlier).
    public static func usesThinkingLevel(modelId: String) -> Bool {
        let normalized = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            return false
        }
        for prefix in geminiThinkingLevelSeriesPrefixes {
            if prefix == "gemini-3" || prefix == "gemini-4" {
                if normalized == prefix
                    || normalized.hasPrefix("\(prefix)-")
                    || normalized.hasPrefix("\(prefix).")
                    || normalized.hasPrefix("\(prefix)_") {
                    return true
                }
            } else if normalized.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    /// Returns `true` when a `thinkingLevel` Gemini model supports `"xhigh"` (Gemini 4 family).
    public static func supportsXHighThinkingLevel(modelId: String) -> Bool {
        guard usesThinkingLevel(modelId: modelId) else {
            return false
        }
        let normalized = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "gemini-3"
            || normalized.hasPrefix("gemini-3-")
            || normalized.hasPrefix("gemini-3.")
            || normalized.hasPrefix("gemini-3_") {
            return false
        }
        return true
    }

    public func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
        guard request.profile.protocolKind == .geminiNative else {
            throw AiFailure(kind: .endpointBlocked)
        }
        try AiWireJSON.ensureVisionAllowed(for: request)
        let url = try AiEndpointPolicy.resolveChatURL(for: request.profile, modelIdOverride: request.modelId)

        var payload: [String: Any] = [
            "contents": try encodeContents(request.messages),
        ]

        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            payload["systemInstruction"] = [
                "parts": [
                    ["text": systemPrompt],
                ],
            ]
        }

        if !request.tools.isEmpty {
            let declarations: [[String: Any]] = try request.tools.map { tool in
                guard let schema = AiWireJSON.parseJSONObjectString(tool.parametersJSONSchema) else {
                    throw AiFailure(kind: .protocol)
                }
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": schema,
                ]
            }
            payload["tools"] = [
                ["functionDeclarations": declarations],
            ]
        }

        var generationConfig: [String: Any] = [
            "maxOutputTokens": request.maxTokens,
        ]
        if request.thinkingEnabled && request.profile.capabilities.supportsReasoningEffort {
            if Self.usesThinkingLevel(modelId: request.modelId) {
                let level = request.reasoningEffort.geminiThinkingLevel(
                    supportsXHigh: Self.supportsXHighThinkingLevel(modelId: request.modelId)
                )
                generationConfig["thinkingConfig"] = [
                    "includeThoughts": true,
                    "thinkingLevel": level,
                ]
            } else {
                generationConfig["thinkingConfig"] = [
                    "includeThoughts": true,
                    "thinkingBudget": request.reasoningEffort.geminiThinkingBudgetTokens,
                ]
            }
        }
        if request.expectJSONObject {
            generationConfig["responseMimeType"] = "application/json"
        }
        payload["generationConfig"] = generationConfig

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
        let collector = GeminiSseCollector(
            maxResponseBytes: request.maxResponseBytes,
            onEvent: onEvent
        )

        try await transport.executeStream(
            baseRequest: urlRequest,
            profileId: request.profile.id,
            protocolKind: .geminiNative,
            authStyle: .geminiApiKey,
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

    // MARK: - Contents Encoding

    private func encodeContents(_ messages: [AiCanonicalMessage]) throws -> [[String: Any]] {
        var contents: [[String: Any]] = []

        for msg in messages {
            switch msg.role {
            case .user:
                var parts: [[String: Any]] = []
                for img in msg.images {
                    parts.append([
                        "inlineData": [
                            "mimeType": img.mimeType,
                            "data": img.base64Data,
                        ],
                    ])
                }
                if !msg.text.isEmpty || parts.isEmpty {
                    parts.append(["text": msg.text])
                }
                contents.append([
                    "role": "user",
                    "parts": parts,
                ])

            case .assistant:
                var parts: [[String: Any]] = []
                if let rc = msg.reasoningContent, !rc.isEmpty {
                    var thoughtPart: [String: Any] = [
                        "text": rc,
                        "thought": true,
                    ]
                    if msg.text.isEmpty, let sig = msg.thoughtSignature, !sig.isEmpty {
                        thoughtPart["thoughtSignature"] = sig
                    }
                    parts.append(thoughtPart)
                }
                if !msg.text.isEmpty {
                    var textPart: [String: Any] = ["text": msg.text]
                    if let sig = msg.thoughtSignature, !sig.isEmpty {
                        textPart["thoughtSignature"] = sig
                    }
                    parts.append(textPart)
                }
                for call in msg.toolCalls {
                    guard let argsObj = AiWireJSON.parseJSONObjectString(call.argumentsJSON) else {
                        throw AiFailure(kind: .protocol)
                    }
                    var fc: [String: Any] = [
                        "name": call.name,
                        "args": argsObj,
                    ]
                    if let providerId = call.providerCallId, !providerId.isEmpty {
                        fc["id"] = providerId
                    }
                    var part: [String: Any] = ["functionCall": fc]
                    if let sig = call.thoughtSignature, !sig.isEmpty {
                        part["thoughtSignature"] = sig
                    }
                    parts.append(part)
                }
                if !parts.isEmpty {
                    contents.append([
                        "role": "model",
                        "parts": parts,
                    ])
                }

            case .tool:
                let parts: [[String: Any]] = msg.toolResults.map { res in
                    let responsePayload: [String: Any]
                    if let parsed = AiWireJSON.parseJSONObjectString(res.contentJSON) {
                        responsePayload = parsed
                    } else {
                        responsePayload = ["result": res.contentJSON]
                    }
                    var fr: [String: Any] = [
                        "name": res.name,
                        "response": responsePayload,
                    ]
                    if let providerId = res.providerCallId, !providerId.isEmpty {
                        fr["id"] = providerId
                    }
                    return ["functionResponse": fr]
                }
                if !parts.isEmpty {
                    contents.append([
                        "role": "user",
                        "parts": parts,
                    ])
                }
            }
        }
        return contents
    }
}

private final class GeminiSseCollector: @unchecked Sendable {
    private static let refusalFinishReasons: Set<String> = [
        "SAFETY",
        "RECITATION",
        "PROHIBITED_CONTENT",
        "BLOCKLIST",
        "SPII",
        "IMAGE_SAFETY",
    ]

    private let lock = NSLock()
    private let maxResponseBytes: Int
    private let onEvent: @Sendable (AiStreamEvent) -> Void

    private var reader: AiSseLineReader
    private var sawRefusal = false
    private var finishReason: String?
    private var text = ""
    private var reasoning: String?
    private var lastThoughtSignature: String?
    private var toolCalls: [AiToolCall] = []
    private var accumulatedBytes = 0
    private var usage: AiTokenUsage?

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
        let completion: AiCanonicalCompletion = try lock.withLock {
            let trailing = try reader.finish()
            for ev in trailing {
                try processEventLocked(ev, emitted: &emitted)
            }

            // Safety / promptFeedback refusal preempts ordinary text or premature EOF.
            if sawRefusal {
                throw AiFailure(kind: .refused)
            }
            if let fr = finishReason, Self.refusalFinishReasons.contains(fr) {
                throw AiFailure(kind: .refused)
            }

            // Gemini `:streamGenerateContent?alt=sse` has NO `[DONE]` sentinel;
            // completion strictly requires observing a valid `candidates[0].finishReason` before clean EOF.
            guard let fr = finishReason else {
                throw AiFailure(kind: .protocol)
            }

            if fr == "MAX_TOKENS" {
                return AiCanonicalCompletion(
                    finishReason: .length,
                    text: text,
                    reasoningContent: reasoning,
                    thoughtSignature: lastThoughtSignature,
                    toolCalls: [],
                    usage: usage
                )
            }

            guard fr == "STOP" else {
                throw AiFailure(kind: .protocol)
            }

            return AiCanonicalCompletion(
                finishReason: toolCalls.isEmpty ? .stop : .toolCalls,
                text: text,
                reasoningContent: reasoning,
                thoughtSignature: lastThoughtSignature,
                toolCalls: toolCalls,
                usage: usage
            )
        }
        for ev in emitted {
            onEvent(ev)
        }
        return completion
    }

    private func processEventLocked(_ event: AiSseEvent, emitted: inout [AiStreamEvent]) throws {
        let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return }

        guard let data = payload.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }

        if let errorValue = root["error"], !(errorValue is NSNull) {
            throw AiFailure(kind: .protocol)
        }

        if let promptFeedback = root["promptFeedback"] as? [String: Any],
           let blockReason = promptFeedback["blockReason"] as? String,
           !blockReason.isEmpty,
           blockReason != "BLOCK_REASON_UNSPECIFIED" {
            sawRefusal = true
        }

        if let usageObj = root["usageMetadata"] as? [String: Any] {
            let input = (usageObj["promptTokenCount"] as? NSNumber)?.intValue ?? 0
            let output = (usageObj["candidatesTokenCount"] as? NSNumber)?.intValue ?? 0
            let thoughts = (usageObj["thoughtsTokenCount"] as? NSNumber)?.intValue ?? 0
            let nextUsage = AiTokenUsage(inputTokens: input, outputTokens: output, reasoningTokens: thoughts)
            usage = nextUsage
            emitted.append(.usage(nextUsage))
        }

        guard let candidates = root["candidates"] as? [Any], !candidates.isEmpty else {
            return
        }
        guard candidates.count == 1, let candidate = candidates[0] as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }

        if let content = candidate["content"] as? [String: Any],
           let parts = content["parts"] as? [Any] {
            for rawPart in parts {
                guard let part = rawPart as? [String: Any] else {
                    throw AiFailure(kind: .protocol)
                }
                let partSignature = (part["thoughtSignature"] as? String).flatMap { $0.isEmpty ? nil : $0 }

                if let fc = part["functionCall"] as? [String: Any] {
                    guard let name = fc["name"] as? String, !name.isEmpty else {
                        throw AiFailure(kind: .protocol)
                    }
                    guard toolCalls.count < AiChatPolicy.maxToolCallsPerTurn else {
                        throw AiFailure(kind: .toolLimit)
                    }
                    let providerId = (fc["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let argsObj: [String: Any]
                    if let rawArgs = fc["args"] {
                        guard let dict = rawArgs as? [String: Any] else {
                            throw AiFailure(kind: .protocol)
                        }
                        argsObj = dict
                    } else {
                        argsObj = [:]
                    }
                    guard let argsJSON = AiWireJSON.encodeCanonicalArgumentsObject(argsObj) else {
                        throw AiFailure(kind: .protocol)
                    }
                    try accountBytesLocked(argsJSON.utf8.count)
                    let callIndex = toolCalls.count
                    let localId = providerId ?? "gemini-call-\(callIndex)-\(name)"
                    toolCalls.append(
                        AiToolCall(
                            id: localId,
                            providerCallId: providerId,
                            name: name,
                            argumentsJSON: argsJSON,
                            thoughtSignature: partSignature
                        )
                    )
                    emitted.append(.toolCallDelta(index: callIndex, id: localId, name: name))
                    continue
                }

                let isThought = (part["thought"] as? Bool) == true
                if let piece = part["text"] as? String, !piece.isEmpty {
                    try accountBytesLocked(piece.utf8.count)
                    if isThought {
                        reasoning = (reasoning ?? "") + piece
                        emitted.append(.reasoningDelta(piece))
                        if let partSignature, lastThoughtSignature == nil {
                            lastThoughtSignature = partSignature
                        }
                    } else {
                        text += piece
                        emitted.append(.textDelta(piece))
                        if let partSignature {
                            lastThoughtSignature = partSignature
                        }
                    }
                } else if let partSignature {
                    lastThoughtSignature = partSignature
                }
            }
        }

        if let rawFinish = candidate["finishReason"] as? String,
           !rawFinish.isEmpty,
           rawFinish != "FINISH_REASON_UNSPECIFIED" {
            finishReason = rawFinish
            if Self.refusalFinishReasons.contains(rawFinish) {
                sawRefusal = true
            }
        }
    }

    private func accountBytesLocked(_ added: Int) throws {
        accumulatedBytes += added
        if accumulatedBytes > maxResponseBytes {
            throw AiFailure(kind: .protocol)
        }
    }
}
