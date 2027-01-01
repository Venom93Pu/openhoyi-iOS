import Foundation

/// Curated DeepSeek Official model catalog (zero `GET /models` discovery, zero silent fallback).
public enum AiDeepSeekModel: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case flash = "deepseek-flash"
    case v4Pro = "deepseek-v4-pro"

    public var supportsVision: Bool {
        switch self {
        case .flash:
            return true
        case .v4Pro:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .flash:
            return "DeepSeek Flash"
        case .v4Pro:
            return "DeepSeek V4 Pro"
        }
    }

    public static func fromWire(_ raw: String?) -> AiDeepSeekModel? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return AiDeepSeekModel(rawValue: trimmed)
    }
}

/// Model validation, vision gating, and context-window helpers across all four native protocols.
public enum AiModelPolicy {
    public static let defaultDeepSeekChatModel: AiDeepSeekModel = .flash
    public static let defaultDeepSeekShotReviewModel: AiDeepSeekModel = .flash
    public static let maxModelIdLength = 128

    private static let geminiModelIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9._-]{1,128}\z"#)

    public static func isValidDeepSeekModelId(_ raw: String) -> Bool {
        AiDeepSeekModel(rawValue: raw) != nil
    }

    public static func isValidModelId(_ raw: String, protocolKind: AiProviderProtocol) -> Bool {
        guard !raw.isEmpty,
              raw.utf8.count <= maxModelIdLength,
              raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        switch protocolKind {
        case .deepseekOfficial:
            return isValidDeepSeekModelId(raw)
        case .geminiNative:
            guard !raw.contains(".."), raw != "." else { return false }
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            return geminiModelIdRegex.firstMatch(in: raw, options: [], range: range) != nil
        case .openAICompatible, .anthropicNative:
            return !raw.contains("\n") && !raw.contains("\r")
        }
    }

    public static func supportsVision(deepSeekModelId: String) -> Bool {
        AiDeepSeekModel.fromWire(deepSeekModelId)?.supportsVision ?? false
    }

    public static func supportsVision(for profile: AiProviderProfile) -> Bool {
        supportsVision(for: profile, modelId: profile.modelId)
    }

    /// Evaluates vision support against the actual executing `modelId` for `profile`.
    /// For DeepSeek Official, this allows automatic shot reviews executing on `deepseek-flash`
    /// to use vision even when the user's active chat model is `deepseek-v4-pro`.
    public static func supportsVision(for profile: AiProviderProfile, modelId: String) -> Bool {
        switch profile.protocolKind {
        case .deepseekOfficial:
            return supportsVision(deepSeekModelId: modelId)
        case .openAICompatible, .anthropicNative, .geminiNative:
            return profile.capabilities.supportsVision
        }
    }

    public static func effectiveWorkingContextTokens(for profile: AiProviderProfile) -> Int {
        min(AiContextPolicy.workingWindowTokens, max(4_096, profile.capabilities.contextWindowTokens))
    }

    /// DeepSeek official defaults automatic shot review to `deepseek-flash`; other providers use their configured model.
    public static func effectiveShotReviewModelId(for profile: AiProviderProfile) -> String {
        switch profile.protocolKind {
        case .deepseekOfficial:
            return defaultDeepSeekShotReviewModel.rawValue
        case .openAICompatible, .anthropicNative, .geminiNative:
            return profile.modelId
        }
    }
}
