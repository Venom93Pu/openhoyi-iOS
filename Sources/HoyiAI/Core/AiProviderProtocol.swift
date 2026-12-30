import Foundation

/// Native wire protocol supported directly by `HoyiAI` with zero third-party SDKs.
public enum AiProviderProtocol: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case deepseekOfficial = "deepseek_official"
    case openAICompatible = "openai_compatible"
    case anthropicNative = "anthropic_native"
    case geminiNative = "gemini_native"

    /// Default HTTPS base URL for configurable protocols; `nil` for `deepseekOfficial`
    /// because its four official endpoints are strictly hardcoded and non-editable.
    public var defaultBaseURL: String? {
        switch self {
        case .deepseekOfficial:
            return nil
        case .openAICompatible:
            return "https://api.openai.com/v1"
        case .anthropicNative:
            return "https://api.anthropic.com"
        case .geminiNative:
            return "https://generativelanguage.googleapis.com"
        }
    }

    public var supportsWebSearch: Bool {
        self == .deepseekOfficial
    }

    public var supportsCloudOcr: Bool {
        self == .deepseekOfficial
    }

    public var supportsLocalNetworkHTTPOptIn: Bool {
        self == .openAICompatible
    }

    public var displayNameZh: String {
        switch self {
        case .deepseekOfficial:
            return "DeepSeek 官方"
        case .openAICompatible:
            return "OpenAI 兼容"
        case .anthropicNative:
            return "Claude 原生"
        case .geminiNative:
            return "Gemini 原生"
        }
    }

    public var displayNameEn: String {
        switch self {
        case .deepseekOfficial:
            return "DeepSeek Official"
        case .openAICompatible:
            return "OpenAI Compatible"
        case .anthropicNative:
            return "Anthropic Native"
        case .geminiNative:
            return "Gemini Native"
        }
    }
}

/// Effective capability matrix derived for an active `AiProviderProfile`.
/// Drives graceful degradation across tools (`web_search`), image vision gating,
/// document extraction routing, and context-window compaction thresholds.
public struct AiProviderCapabilities: Codable, Equatable, Hashable, Sendable {
    public let supportsVision: Bool
    public let supportsReasoningEffort: Bool
    public let supportsWebSearch: Bool
    public let supportsCloudOcr: Bool
    public let contextWindowTokens: Int

    public init(
        supportsVision: Bool,
        supportsReasoningEffort: Bool,
        supportsWebSearch: Bool,
        supportsCloudOcr: Bool,
        contextWindowTokens: Int
    ) {
        self.supportsVision = supportsVision
        self.supportsReasoningEffort = supportsReasoningEffort
        self.supportsWebSearch = supportsWebSearch
        self.supportsCloudOcr = supportsCloudOcr
        self.contextWindowTokens = max(4_096, contextWindowTokens)
    }
}
