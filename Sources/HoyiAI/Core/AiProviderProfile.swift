import Foundation

/// Document text extraction track selected for a provider profile.
public enum AiDocumentExtractionMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// DeepSeek paid cloud `/v1/tools/ocr` (available ONLY for `.deepseekOfficial`).
    case deepSeekCloudOcr = "deepseek_cloud_ocr"
    /// Zero-cost Apple-native offline extractor (`PDFKit` + `Vision` + pure Swift ZIP/XML).
    case localOffline = "local_offline"
}

/// Non-sensitive multi-provider profile configuration stored exclusively in
/// `<root>/ai/provider_profiles_v1.json`.
///
/// Strictly contains ZERO API key fields; credentials live exclusively in per-profile
/// `AiKeyStore` Keychain/in-memory slots.
public struct AiProviderProfile: Codable, Equatable, Hashable, Identifiable, Sendable, CustomStringConvertible {
    private static let profileIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{1,64}\z"#)

    public let id: String
    public var name: String
    public var protocolKind: AiProviderProtocol
    public var baseURL: String?
    public var modelId: String
    public var supportsVision: Bool
    public var supportsReasoningEffort: Bool
    public var allowLocalNetworkHTTP: Bool
    public var contextWindowTokens: Int
    public var documentExtractionMode: AiDocumentExtractionMode
    public var isBuiltInDefault: Bool

    public init(
        id: String,
        name: String,
        protocolKind: AiProviderProtocol,
        baseURL: String?,
        modelId: String,
        supportsVision: Bool,
        supportsReasoningEffort: Bool,
        allowLocalNetworkHTTP: Bool = false,
        contextWindowTokens: Int = AiContextPolicy.workingWindowTokens,
        documentExtractionMode: AiDocumentExtractionMode = .localOffline,
        isBuiltInDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.protocolKind = protocolKind
        self.baseURL = protocolKind == .deepseekOfficial ? nil : Self.normalizedOptionalURLString(baseURL)
        self.modelId = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        if protocolKind == .deepseekOfficial {
            self.supportsVision = AiModelPolicy.supportsVision(deepSeekModelId: self.modelId)
            self.supportsReasoningEffort = true
            self.allowLocalNetworkHTTP = false
            self.contextWindowTokens = AiContextPolicy.workingWindowTokens
            self.documentExtractionMode = documentExtractionMode
        } else {
            self.supportsVision = supportsVision
            self.supportsReasoningEffort = supportsReasoningEffort
            self.allowLocalNetworkHTTP = protocolKind == .openAICompatible ? allowLocalNetworkHTTP : false
            self.contextWindowTokens = max(4_096, contextWindowTokens)
            self.documentExtractionMode = .localOffline
        }
        self.isBuiltInDefault = isBuiltInDefault
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let protocolKind = try container.decode(AiProviderProtocol.self, forKey: .protocolKind)
        let baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL)
        let modelId = try container.decode(String.self, forKey: .modelId)
        let supportsVision = try container.decode(Bool.self, forKey: .supportsVision)
        let supportsReasoningEffort = try container.decode(Bool.self, forKey: .supportsReasoningEffort)
        let allowLocalNetworkHTTP = try container.decodeIfPresent(Bool.self, forKey: .allowLocalNetworkHTTP) ?? false
        let contextWindowTokens = try container.decodeIfPresent(Int.self, forKey: .contextWindowTokens) ?? AiContextPolicy.workingWindowTokens
        let documentExtractionMode = try container.decodeIfPresent(AiDocumentExtractionMode.self, forKey: .documentExtractionMode)
            ?? (protocolKind == .deepseekOfficial ? .deepSeekCloudOcr : .localOffline)
        let isBuiltInDefault = try container.decodeIfPresent(Bool.self, forKey: .isBuiltInDefault) ?? false

        self.init(
            id: id,
            name: name,
            protocolKind: protocolKind,
            baseURL: baseURL,
            modelId: modelId,
            supportsVision: supportsVision,
            supportsReasoningEffort: supportsReasoningEffort,
            allowLocalNetworkHTTP: allowLocalNetworkHTTP,
            contextWindowTokens: contextWindowTokens,
            documentExtractionMode: documentExtractionMode,
            isBuiltInDefault: isBuiltInDefault
        )
    }

    public var effectiveBaseURL: String? {
        protocolKind == .deepseekOfficial ? nil : Self.normalizedOptionalURLString(baseURL)
    }

    public var effectiveDocumentExtractionMode: AiDocumentExtractionMode {
        protocolKind == .deepseekOfficial ? documentExtractionMode : .localOffline
    }

    /// Only opt-in LAN HTTP `openAICompatible` profiles (e.g. Ollama / LM Studio) may omit API keys.
    public var allowsEmptyApiKey: Bool {
        protocolKind == .openAICompatible && allowLocalNetworkHTTP
    }

    public var capabilities: AiProviderCapabilities {
        switch protocolKind {
        case .deepseekOfficial:
            return AiProviderCapabilities(
                supportsVision: AiModelPolicy.supportsVision(deepSeekModelId: modelId),
                supportsReasoningEffort: true,
                supportsWebSearch: true,
                supportsCloudOcr: true,
                contextWindowTokens: AiContextPolicy.workingWindowTokens
            )
        case .openAICompatible, .anthropicNative, .geminiNative:
            return AiProviderCapabilities(
                supportsVision: supportsVision,
                supportsReasoningEffort: supportsReasoningEffort,
                supportsWebSearch: false,
                supportsCloudOcr: false,
                contextWindowTokens: max(4_096, contextWindowTokens)
            )
        }
    }

    /// Redacted description: never prints custom base URLs or sensitive attributes.
    public var description: String {
        "AiProviderProfile(id=\(id), protocol=\(protocolKind.rawValue), model=\(modelId), vision=\(capabilities.supportsVision))"
    }

    public static func isValidProfileId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\n"), !id.contains("\r") else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return profileIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func normalizedOptionalURLString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Template entry for quickly adding common multi-provider profiles.
public struct AiProviderPreset: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let protocolKind: AiProviderProtocol
    public let defaultBaseURL: String?
    public let defaultModelId: String
    public let supportsVision: Bool
    public let supportsReasoningEffort: Bool
    public let allowLocalNetworkHTTP: Bool
    public let contextWindowTokens: Int
    public let documentExtractionMode: AiDocumentExtractionMode

    public init(
        id: String,
        name: String,
        protocolKind: AiProviderProtocol,
        defaultBaseURL: String?,
        defaultModelId: String,
        supportsVision: Bool,
        supportsReasoningEffort: Bool,
        allowLocalNetworkHTTP: Bool = false,
        contextWindowTokens: Int = AiContextPolicy.workingWindowTokens,
        documentExtractionMode: AiDocumentExtractionMode = .localOffline
    ) {
        self.id = id
        self.name = name
        self.protocolKind = protocolKind
        self.defaultBaseURL = defaultBaseURL
        self.defaultModelId = defaultModelId
        self.supportsVision = supportsVision
        self.supportsReasoningEffort = supportsReasoningEffort
        self.allowLocalNetworkHTTP = allowLocalNetworkHTTP
        self.contextWindowTokens = contextWindowTokens
        self.documentExtractionMode = documentExtractionMode
    }

    public func makeProfile(
        id: String = UUID().uuidString.lowercased(),
        customName: String? = nil,
        baseURL: String? = nil,
        modelId: String? = nil,
        isBuiltInDefault: Bool = false
    ) -> AiProviderProfile {
        AiProviderProfile(
            id: id,
            name: customName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? customName!.trimmingCharacters(in: .whitespacesAndNewlines)
                : name,
            protocolKind: protocolKind,
            baseURL: protocolKind == .deepseekOfficial ? nil : (baseURL ?? defaultBaseURL),
            modelId: modelId ?? defaultModelId,
            supportsVision: supportsVision,
            supportsReasoningEffort: supportsReasoningEffort,
            allowLocalNetworkHTTP: allowLocalNetworkHTTP,
            contextWindowTokens: contextWindowTokens,
            documentExtractionMode: documentExtractionMode,
            isBuiltInDefault: isBuiltInDefault
        )
    }
}

/// Curated preset catalog covering DeepSeek Official, common OpenAI-compatible gateways,
/// LAN Ollama / LM Studio, Anthropic Claude Native, and Google Gemini Native.
public enum AiProviderPresetCatalog {
    public static let builtInDeepSeekProfileId = "deepseek-official"

    public static func defaultDeepSeekProfile(model: AiDeepSeekModel = .flash) -> AiProviderProfile {
        AiProviderProfile(
            id: builtInDeepSeekProfileId,
            name: "DeepSeek 官方",
            protocolKind: .deepseekOfficial,
            baseURL: nil,
            modelId: model.rawValue,
            supportsVision: model.supportsVision,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: AiContextPolicy.workingWindowTokens,
            documentExtractionMode: .deepSeekCloudOcr,
            isBuiltInDefault: true
        )
    }

    public static let allPresets: [AiProviderPreset] = [
        AiProviderPreset(
            id: "deepseek-official",
            name: "DeepSeek 官方",
            protocolKind: .deepseekOfficial,
            defaultBaseURL: nil,
            defaultModelId: AiDeepSeekModel.flash.rawValue,
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: AiContextPolicy.workingWindowTokens,
            documentExtractionMode: .deepSeekCloudOcr
        ),
        AiProviderPreset(
            id: "openai-official",
            name: "OpenAI 官方",
            protocolKind: .openAICompatible,
            defaultBaseURL: "https://api.openai.com/v1",
            defaultModelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "openrouter",
            name: "OpenRouter",
            protocolKind: .openAICompatible,
            defaultBaseURL: "https://openrouter.ai/api/v1",
            defaultModelId: "openai/gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "siliconflow",
            name: "硅基流动",
            protocolKind: .openAICompatible,
            defaultBaseURL: "https://api.siliconflow.cn/v1",
            defaultModelId: "deepseek-ai/DeepSeek-V3",
            supportsVision: false,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "dashscope",
            name: "阿里百炼",
            protocolKind: .openAICompatible,
            defaultBaseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            defaultModelId: "qwen-max",
            supportsVision: false,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "kimi",
            name: "Kimi",
            protocolKind: .openAICompatible,
            defaultBaseURL: "https://api.moonshot.cn/v1",
            defaultModelId: "moonshot-v1-128k",
            supportsVision: false,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "zhipu",
            name: "智谱",
            protocolKind: .openAICompatible,
            defaultBaseURL: "https://open.bigmodel.cn/api/paas/v4",
            defaultModelId: "glm-4.5",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "lan-ollama",
            name: "局域网 Ollama / LM Studio",
            protocolKind: .openAICompatible,
            defaultBaseURL: "http://localhost:11434/v1",
            defaultModelId: "qwen2.5:14b",
            supportsVision: false,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: true,
            contextWindowTokens: 65_536,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "anthropic-claude",
            name: "Anthropic Claude",
            protocolKind: .anthropicNative,
            defaultBaseURL: "https://api.anthropic.com",
            defaultModelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 200_000,
            documentExtractionMode: .localOffline
        ),
        AiProviderPreset(
            id: "google-gemini",
            name: "Google Gemini",
            protocolKind: .geminiNative,
            defaultBaseURL: "https://generativelanguage.googleapis.com",
            defaultModelId: "gemini-2.5-flash",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: AiContextPolicy.workingWindowTokens,
            documentExtractionMode: .localOffline
        ),
    ]

    public static func preset(id: String) -> AiProviderPreset? {
        allPresets.first(where: { $0.id == id })
    }

    public static func presets(for protocolKind: AiProviderProtocol) -> [AiProviderPreset] {
        allPresets.filter { $0.protocolKind == protocolKind }
    }
}
