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

    private static let openAIResponsesSeriesPrefixes: [String] = [
        "gpt-6",
        "gpt-7",
        "o3-pro",
        "o4-pro",
        "gpt-5-pro",
    ]

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    /// Determines whether an `openAICompatible` request should automatically route to the native
    /// OpenAI Responses API (`/v1/responses`) via `OpenAIResponsesAdapter`.
    ///
    /// Routes to `/v1/responses` ONLY when:
    /// 1. The configured `baseURL` path explicitly ends with `/responses` (allowing any compatible
    ///    Responses API gateway/proxy); OR
    /// 2. The resolved host is `api.openai.com` or `*.openai.com` AND the lowercased `modelId`
    ///    (after stripping an optional `openai/` prefix) matches OpenAI's Responses-native/next-gen
    ///    families (`gpt-6*`, `gpt-7*`, `*-codex*`, `o3-pro*`, `o4-pro*`, `gpt-5-pro*`, `gpt-5.*-pro*`).
    ///
    /// All other OpenAI-compatible models (`gpt-4.1`, `gpt-4o`, `gpt-5`, `gpt-5-mini`, `o3`,
    /// `o4-mini`) and third-party/local gateways remain 100% on `/v1/chat/completions`.
    public static func usesResponsesAPI(baseURL: String?, modelId: String) -> Bool {
        let rawBase = AiProviderProfile.normalizedOptionalURLString(baseURL)
            ?? AiProviderProtocol.openAICompatible.defaultBaseURL!
        guard let components = URLComponents(string: rawBase) else {
            return false
        }

        var normalizedPath = components.path
        while normalizedPath.hasSuffix("/") {
            normalizedPath.removeLast()
        }
        if normalizedPath.lowercased().hasSuffix("/responses") {
            return true
        }

        var host = (components.host ?? "").lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard host == "api.openai.com" || host.hasSuffix(".openai.com") else {
            return false
        }

        let trimmedModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedModel.isEmpty else {
            return false
        }
        let normalizedModel: String
        if trimmedModel.hasPrefix("openai/") {
            normalizedModel = String(trimmedModel.dropFirst("openai/".count))
        } else {
            normalizedModel = trimmedModel
        }
        guard !normalizedModel.isEmpty else {
            return false
        }

        for prefix in openAIResponsesSeriesPrefixes {
            if matchesModelSeries(normalizedModel, prefix: prefix) {
                return true
            }
        }

        // `gpt-5.*-pro*` (e.g. `gpt-5.2-pro`, `gpt-5.4-pro-2026-03`) without misclassifying `gpt-5.2-prompt`.
        if normalizedModel.hasPrefix("gpt-5.") {
            let suffix = String(normalizedModel.dropFirst("gpt-5.".count))
            if suffix.hasSuffix("-pro")
                || suffix.contains("-pro-")
                || suffix.contains("-pro.")
                || suffix.contains("-pro:") {
                return true
            }
        }

        // `*-codex*` and `codex-*` (e.g. `gpt-5-codex`, `gpt-5.1-codex-mini`, `codex-mini-latest`).
        if normalizedModel == "codex"
            || normalizedModel.hasPrefix("codex-")
            || normalizedModel.hasSuffix("-codex")
            || normalizedModel.contains("-codex-")
            || normalizedModel.contains("-codex.")
            || normalizedModel.contains("-codex:") {
            return true
        }

        return false
    }

    private static func matchesModelSeries(_ normalizedModel: String, prefix: String) -> Bool {
        normalizedModel == prefix
            || normalizedModel.hasPrefix("\(prefix)-")
            || normalizedModel.hasPrefix("\(prefix).")
            || normalizedModel.hasPrefix("\(prefix):")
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
        if Self.usesResponsesAPI(baseURL: request.profile.effectiveBaseURL, modelId: request.modelId) {
            return try OpenAIResponsesAdapter(transport: transport).buildURLRequest(for: request)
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
        guard request.profile.protocolKind == .openAICompatible else {
            throw AiFailure(kind: .endpointBlocked)
        }
        if Self.usesResponsesAPI(baseURL: request.profile.effectiveBaseURL, modelId: request.modelId) {
            return try await OpenAIResponsesAdapter(transport: transport).streamTurn(
                request,
                expectedRevision: expectedRevision,
                sendPermit: sendPermit,
                onEvent: onEvent
            )
        }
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
            readTimeoutSeconds: request.readTimeoutSeconds,
            allowPreWriteRetry: request.allowPreWriteRetry,
            sendPermit: sendPermit
        ) { chunk in
            try collector.feed(chunk)
        }

        return try collector.finalize()
    }
}
