import Foundation

/// Canonical message roles normalized across DeepSeek, OpenAI-compatible, Anthropic, and Gemini.
public enum AiCanonicalRole: String, Codable, Equatable, Hashable, Sendable {
    case user
    case assistant
    case tool
}

/// EXIF-stripped inline image attachment encoded for multimodal model turns.
public struct AiInlineImagePayload: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let mimeType: String
    public let base64Data: String

    public init(mimeType: String, base64Data: String) {
        self.mimeType = mimeType
        self.base64Data = base64Data
    }

    public var estimatedDecodedBytes: Int {
        (base64Data.utf8.count * 3) / 4
    }

    public var description: String {
        "AiInlineImagePayload(mime=\(mimeType), bytes~\(estimatedDecodedBytes))"
    }
}

/// Canonical model tool call normalized across all four wire protocols.
///
/// For Google Gemini:
/// - `providerCallId` is preserved when Gemini includes `functionCall.id` and `nil` when omitted,
///   while `id` always carries a stable non-empty local correlation identifier.
/// - `thoughtSignature` preserves Gemini thinking signatures verbatim for subsequent turns.
public struct AiToolCall: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let id: String
    public let providerCallId: String?
    public let name: String
    public let argumentsJSON: String
    public let thoughtSignature: String?

    public init(
        id: String,
        providerCallId: String? = nil,
        name: String,
        argumentsJSON: String,
        thoughtSignature: String? = nil
    ) {
        self.id = id
        self.providerCallId = providerCallId
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.thoughtSignature = thoughtSignature
    }

    public var description: String {
        "AiToolCall(id=\(id), name=\(name), argsBytes=\(argumentsJSON.utf8.count))"
    }
}

/// Canonical tool execution result returned back to the active model.
public struct AiToolResult: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let toolCallId: String
    public let providerCallId: String?
    public let name: String
    public let contentJSON: String
    public let isError: Bool

    public init(
        toolCallId: String,
        providerCallId: String? = nil,
        name: String,
        contentJSON: String,
        isError: Bool = false
    ) {
        self.toolCallId = toolCallId
        self.providerCallId = providerCallId
        self.name = name
        self.contentJSON = contentJSON
        self.isError = isError
    }

    public var description: String {
        "AiToolResult(id=\(toolCallId), name=\(name), bytes=\(contentJSON.utf8.count), isError=\(isError))"
    }
}

/// Canonical protocol history message preserving provider-specific thinking state
/// (DeepSeek 3-state `reasoningContent`, Anthropic `reasoningSignature`, Gemini `thoughtSignature`,
/// and ephemeral OpenAI Responses `responsesReasoningItemsJSON` replayed within the active turn only).
public struct AiCanonicalMessage: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let role: AiCanonicalRole
    public let text: String
    public let images: [AiInlineImagePayload]
    public let reasoningContent: String?
    public let reasoningSignature: String?
    public let thoughtSignature: String?
    public let responsesReasoningItemsJSON: String?
    public let toolCalls: [AiToolCall]
    public let toolResults: [AiToolResult]

    public init(
        role: AiCanonicalRole,
        text: String,
        images: [AiInlineImagePayload] = [],
        reasoningContent: String? = nil,
        reasoningSignature: String? = nil,
        thoughtSignature: String? = nil,
        responsesReasoningItemsJSON: String? = nil,
        toolCalls: [AiToolCall] = [],
        toolResults: [AiToolResult] = []
    ) {
        self.role = role
        self.text = text
        self.images = images
        self.reasoningContent = reasoningContent
        self.reasoningSignature = reasoningSignature
        self.thoughtSignature = thoughtSignature
        self.responsesReasoningItemsJSON = responsesReasoningItemsJSON
        self.toolCalls = toolCalls
        self.toolResults = toolResults
    }

    public func strippingEphemeralResponsesReasoning() -> AiCanonicalMessage {
        guard responsesReasoningItemsJSON != nil else { return self }
        return AiCanonicalMessage(
            role: role,
            text: text,
            images: images,
            reasoningContent: reasoningContent,
            reasoningSignature: reasoningSignature,
            thoughtSignature: thoughtSignature,
            responsesReasoningItemsJSON: nil,
            toolCalls: toolCalls,
            toolResults: toolResults
        )
    }

    public var description: String {
        "AiCanonicalMessage(role=\(role.rawValue), textChars=\(text.count), images=\(images.count), toolCalls=\(toolCalls.count), toolResults=\(toolResults.count))"
    }
}

/// Canonical read-only / proposal tool declaration shared across all four native wire adapters.
public struct AiCanonicalToolDeclaration: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let description: String
    public let parametersJSONSchema: String

    public init(name: String, description: String, parametersJSONSchema: String) {
        self.name = name
        self.description = description
        self.parametersJSONSchema = parametersJSONSchema
    }
}

/// Canonical terminal finish reason normalized across all four native protocols.
public enum AiCanonicalFinishReason: String, Codable, Equatable, Hashable, Sendable {
    case stop
    case toolCalls
    case length
    case refused
}

/// Token usage counters normalized across all four native protocols.
public struct AiTokenUsage: Codable, Equatable, Hashable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var reasoningTokens: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.reasoningTokens = max(0, reasoningTokens)
    }

    public var totalTokens: Int {
        inputTokens + outputTokens
    }
}

/// Canonical turn request consumed by every `AiProviderWireAdapter`.
public struct AiCanonicalTurnRequest: Equatable, Sendable, CustomStringConvertible {
    public let profile: AiProviderProfile
    public let modelId: String
    public let systemPrompt: String?
    public let messages: [AiCanonicalMessage]
    public let tools: [AiCanonicalToolDeclaration]
    public let thinkingEnabled: Bool
    public let reasoningEffort: AiReasoningEffort
    public let maxTokens: Int
    public let timeoutSeconds: TimeInterval
    public let readTimeoutSeconds: TimeInterval?
    public let maxResponseBytes: Int
    public let allowPreWriteRetry: Bool
    public let expectJSONObject: Bool

    public init(
        profile: AiProviderProfile,
        modelId: String? = nil,
        systemPrompt: String?,
        messages: [AiCanonicalMessage],
        tools: [AiCanonicalToolDeclaration],
        thinkingEnabled: Bool,
        reasoningEffort: AiReasoningEffort,
        maxTokens: Int = AiChatPolicy.defaultChatMaxTokens,
        timeoutSeconds: TimeInterval = AiChatPolicy.turnWallTimeoutSeconds,
        readTimeoutSeconds: TimeInterval? = nil,
        maxResponseBytes: Int = AiChatPolicy.maxResponseBytes,
        allowPreWriteRetry: Bool = true,
        expectJSONObject: Bool = false
    ) {
        self.profile = profile
        self.modelId = modelId ?? profile.modelId
        self.systemPrompt = systemPrompt
        self.messages = messages
        self.tools = tools
        self.thinkingEnabled = thinkingEnabled
        self.reasoningEffort = reasoningEffort
        self.maxTokens = max(1, maxTokens)
        self.timeoutSeconds = max(1, timeoutSeconds)
        self.readTimeoutSeconds = readTimeoutSeconds.map { max(1, $0) }
        self.maxResponseBytes = max(1_024, maxResponseBytes)
        self.allowPreWriteRetry = allowPreWriteRetry
        self.expectJSONObject = expectJSONObject
    }

    public var description: String {
        "AiCanonicalTurnRequest(protocol=\(profile.protocolKind.rawValue), model=\(modelId), messages=\(messages.count), tools=\(tools.count), thinking=\(thinkingEnabled))"
    }
}

/// Incremental streaming events emitted during a model turn.
public enum AiStreamEvent: Equatable, Sendable {
    case reasoningDelta(String)
    case textDelta(String)
    case toolCallDelta(index: Int, id: String?, name: String?)
    case usage(AiTokenUsage)
}

/// Explicit partial completion returned when a stream ends cleanly on output length truncation
/// (`length` / `max_tokens` / `MAX_TOKENS`). Guarantees zero partial tool calls are executed.
public struct AiPartialCompletion: Equatable, Sendable, CustomStringConvertible {
    public let text: String
    public let reasoningContent: String?
    public let reasoningSignature: String?
    public let thoughtSignature: String?
    public let usage: AiTokenUsage?

    public init(
        text: String,
        reasoningContent: String? = nil,
        reasoningSignature: String? = nil,
        thoughtSignature: String? = nil,
        usage: AiTokenUsage? = nil
    ) {
        self.text = text
        self.reasoningContent = reasoningContent
        self.reasoningSignature = reasoningSignature
        self.thoughtSignature = thoughtSignature
        self.usage = usage
    }

    public var description: String {
        "AiPartialCompletion(textChars=\(text.count), hasReasoning=\(reasoningContent != nil))"
    }
}

/// Final normalized result of a single streaming model turn.
public struct AiCanonicalCompletion: Equatable, Sendable, CustomStringConvertible {
    public let finishReason: AiCanonicalFinishReason
    public let text: String
    public let reasoningContent: String?
    public let reasoningSignature: String?
    public let thoughtSignature: String?
    public let responsesReasoningItemsJSON: String?
    public let toolCalls: [AiToolCall]
    public let usage: AiTokenUsage?
    public let partialCompletion: AiPartialCompletion?

    public init(
        finishReason: AiCanonicalFinishReason,
        text: String,
        reasoningContent: String? = nil,
        reasoningSignature: String? = nil,
        thoughtSignature: String? = nil,
        responsesReasoningItemsJSON: String? = nil,
        toolCalls: [AiToolCall] = [],
        usage: AiTokenUsage? = nil
    ) {
        self.finishReason = finishReason
        self.text = text
        self.reasoningContent = reasoningContent
        self.reasoningSignature = reasoningSignature
        self.thoughtSignature = thoughtSignature
        self.responsesReasoningItemsJSON = responsesReasoningItemsJSON
        // Length truncation MUST NEVER expose partial tool calls for execution.
        if finishReason == .length {
            self.toolCalls = []
            self.partialCompletion = AiPartialCompletion(
                text: text,
                reasoningContent: reasoningContent,
                reasoningSignature: reasoningSignature,
                thoughtSignature: thoughtSignature,
                usage: usage
            )
        } else {
            self.toolCalls = toolCalls
            self.partialCompletion = nil
        }
        self.usage = usage
    }

    public var description: String {
        "AiCanonicalCompletion(finish=\(finishReason.rawValue), textChars=\(text.count), tools=\(toolCalls.count))"
    }
}

/// Native wire-protocol adapter contract implemented independently for each of the four protocols.
public protocol AiProviderWireAdapter: Sendable {
    var protocolKind: AiProviderProtocol { get }
    func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest
    func streamTurn(
        _ request: AiCanonicalTurnRequest,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void
    ) async throws -> AiCanonicalCompletion
}

/// Factory creating the matching native wire adapter for any `AiProviderProtocol`.
public enum AiWireAdapterFactory {
    public static func makeAdapter(
        for protocolKind: AiProviderProtocol,
        transport: AiSafeTransport
    ) -> any AiProviderWireAdapter {
        switch protocolKind {
        case .deepseekOfficial:
            return DeepSeekOfficialAdapter(transport: transport)
        case .openAICompatible:
            return OpenAICompatibleAdapter(transport: transport)
        case .anthropicNative:
            return AnthropicNativeAdapter(transport: transport)
        case .geminiNative:
            return GeminiNativeAdapter(transport: transport)
        }
    }
}

/// Shared internal JSON helpers for wire adapters.
internal enum AiWireJSON {
    static func parseJSONObjectString(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any] else {
            return nil
        }
        return dict
    }

    static func parseJSONArrayString(_ raw: String) -> [[String: Any]]? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let list = obj as? [[String: Any]] else {
            return nil
        }
        return list
    }

    static func encodeCanonicalJSONArray(_ array: [[String: Any]]) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: array,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    static func encodeJSONObject(_ dict: [String: Any]) throws -> Data {
        do {
            let data = try JSONSerialization.data(
                withJSONObject: dict,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            guard data.count <= AiChatPolicy.maxRequestBytes else {
                throw AiFailure(kind: .inputTooLarge)
            }
            return data
        } catch let failure as AiFailure {
            throw failure
        } catch {
            throw AiFailure(kind: .protocol)
        }
    }

    static func encodeCanonicalArgumentsObject(_ dict: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: dict,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    static func ensureVisionAllowed(for request: AiCanonicalTurnRequest) throws {
        let hasImages = request.messages.contains(where: { !$0.images.isEmpty })
        if hasImages && !AiModelPolicy.supportsVision(for: request.profile, modelId: request.modelId) {
            throw AiFailure(kind: .visionUnsupported)
        }
    }
}
