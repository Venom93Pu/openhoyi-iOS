import Foundation

/// Standard OpenAI-compatible Chat Completions SSE adapter supporting cloud gateways
/// (OpenAI, OpenRouter, SiliconFlow, DashScope, Kimi, Zhipu, custom HTTPS) and opt-in
/// LAN HTTP local servers (Ollama / LM Studio) with empty-key `Authorization` omission.
public struct OpenAICompatibleAdapter: AiProviderWireAdapter {
    public let protocolKind: AiProviderProtocol = .openAICompatible
    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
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
            "max_tokens": request.maxTokens,
            "messages": try OpenAIStyleWireEncoder.encodeMessages(
                systemPrompt: request.systemPrompt,
                messages: request.messages
            ),
        ]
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
