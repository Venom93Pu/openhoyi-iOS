import Foundation
import HoyiData

/// User-selected reasoning effort persisted in backed-up `PreferenceGroup.aiReasoning` (`"effort"`).
public enum AiReasoningEffort: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case low = "low"
    case high = "high"
    case max = "max"

    public static let defaultEffort: AiReasoningEffort = .high

    public static func fromWire(_ raw: String?) -> AiReasoningEffort {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let effort = AiReasoningEffort(rawValue: trimmed) else {
            return defaultEffort
        }
        return effort
    }

    public var displayNameZh: String {
        switch self {
        case .low: return "低"
        case .high: return "高"
        case .max: return "最高"
        }
    }

    public var displayNameEn: String {
        switch self {
        case .low: return "Low"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    /// Anthropic `thinking.budget_tokens` mapping (adapter guarantees `max_tokens > budget_tokens`).
    public var anthropicThinkingBudgetTokens: Int {
        switch self {
        case .low: return 2_048
        case .high: return 8_192
        case .max: return 16_384
        }
    }

    /// Gemini 2.5 `generationConfig.thinkingConfig.thinkingBudget` mapping.
    public var geminiThinkingBudgetTokens: Int {
        switch self {
        case .low: return 1_024
        case .high: return 8_192
        case .max: return 24_576
        }
    }

    /// Gemini 3 / Gemini 4 `generationConfig.thinkingConfig.thinkingLevel` wire value
    /// (`"low"` / `"high"`, and `"xhigh"` for `.max` on Gemini 4 models where `supportsXHigh == true`).
    public func geminiThinkingLevel(supportsXHigh: Bool) -> String {
        switch self {
        case .low: return "low"
        case .high: return "high"
        case .max: return supportsXHigh ? "xhigh" : "high"
        }
    }

    /// OpenAI-compatible wire `reasoning_effort` value (`low` / `medium` / `high`).
    public var openAIWireValue: String {
        switch self {
        case .low: return "low"
        case .high: return "high"
        case .max: return "high"
        }
    }

    public static func load(from store: PreferencesStore) async throws -> AiReasoningEffort {
        let raw = try await store.readAiReasoningEffortRaw()
        return fromWire(raw)
    }

    public func save(to store: PreferencesStore) async throws {
        try await store.writeAiReasoningEffortRaw(rawValue)
    }
}
