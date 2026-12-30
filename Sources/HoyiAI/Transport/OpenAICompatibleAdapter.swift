import Foundation

/// Standard OpenAI-compatible Chat Completions SSE adapter supporting cloud gateways
/// (OpenAI, OpenRouter, SiliconFlow, DashScope, Kimi, Zhipu, custom HTTPS) and opt-in
/// LAN HTTP local servers (Ollama / LM Studio) with empty-key `Authorization` omission.
public struct OpenAICompatibleAdapter: AiProviderWireAdapter {
    public let protocolKind: AiProviderProtocol = .openAICompatible
    private let transport: AiSafeTransport

    private static let openAIMaxCompletionTokensSeriesPrefixes: [String] = [
        "o1",
        "o3",
        "o4",
        "gpt-5",
        "gpt-6",
        "gpt-7",
    ]

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    /// Determines whether the Chat Completions request must emit `"max_completion_tokens"`
    /// instead of legacy `"max_tokens"`.
    ///
    /// OpenAI official endpoints (`api.openai.com` / `*.openai.com`) accept `"max_completion_tokens"`
    /// across models and reject `"max_tokens"` on reasoning and newer model families (`o1*`, `o3*`,
    /// `o4*`, `gpt-5*`, `gpt-6*`, `gpt-7*`, `chatgpt-*`). Third-party OpenAI-compatible gateways
    /// running non-OpenAI models keep `"max_tokens"` for backward compatibility.
    public static func usesMaxCompletionTokens(url: URL, modelId: String) -> Bool {
        var host = (url.host ?? "").lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        if host == "api.openai.com" || host.hasSuffix(".openai.com") {
            return true
        }

        let trimmedModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedModel.isEmpty else {
            return false
        }
        let normalizedModel: String
        if let slashIndex = trimmedModel.lastIndex(of: "/") {
            normalizedModel = String(trimmedModel[trimmedModel.index(after: slashIndex)...])
        } else {
            normalizedModel = trimmedModel
        }
        guard !normalizedModel.isEmpty else {
            return false
        }

        if normalizedModel.hasPrefix("chatgpt-") {
            return true
        }
        for prefix in openAIMaxCompletionTokensSeriesPrefixes {
            if normalizedModel == prefix
                || normalizedModel.hasPrefix("\(prefix)-")
                || normalizedModel.hasPrefix("\(prefix).")
                || normalizedModel.hasPrefix("\(prefix):") {
                return true
            }
        }
        return false
    }

    public func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
        guard request.profile.protocolKind == .openAICompatible else {
            throw AiFailure(kind: .endpointBlocked)
        }
        try AiWireJSON.ensureVisionAllowed(for: request)
        let url = try AiEndpointPolicy.resolveChatURL(for: request.profile, modelIdOverride: request.modelId)

        var payload: [String: Any] = [
            "model": request.modelId,
            "stream": true,
            "messages": try OpenAIStyleWireEncoder.encodeMessages(
                systemPrompt: request.systemPrompt,
                messages: request.messages,
                includeReasoningContent: false
            ),
        ]
        if Self.usesMaxCompletionTokens(url: url, modelId: request.modelId) {
            payload["max_completion_tokens"] = request.maxTokens
        } else {
            payload["max_tokens"] = request.maxTokens
        }
        if request.thinkingEnabled && request.profile.capabilities.supportsReasoningEffort {
            payload["reasoning_effort"] = request.reasoningEffort.openAIWireValue
        }
        if !request.tools.isEmpty {
            payload["tools"] = try OpenAIStyleWireEncoder.encodeTools(request.tools)
        }
        if request.expectJSONObject {
            payload["response_format"] = ["type": "json_object"]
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
        let collector = OpenAIStyleSseCollector(
            maxResponseBytes: request.maxResponseBytes,
            acceptAlternateReasoningField: true,
            onEvent: onEvent
        )

        try await transport.executeStream(
            baseRequest: urlRequest,
            profileId: request.profile.id,
            protocolKind: .openAICompatible,
            authStyle: .bearer,
            allowEmptyApiKey: request.profile.allowsEmptyApiKey,
            expectedRevision: expectedRevision,
            timeoutSeconds: request.timeoutSeconds,
            allowPreWriteRetry: request.allowPreWriteRetry,
            sendPermit: sendPermit
        ) { chunk in
            try collector.feed(chunk)
        }

        return try collector.finalize()
    }
}
