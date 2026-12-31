import Foundation

/// Token-window and lossless 200k compaction thresholds shared across all four providers.
public enum AiContextPolicy {
    public static let workingWindowTokens = 262_144
    public static let maxInputBudgetTokens = 249_856
    public static let compactionTriggerTokens = 200_000
    public static let defaultSchemaTokens = 40_960
    public static let protocolCompactionRatio = 0.75
    public static let protocolCompactionBytes = (AiChatPolicy.maxProtocolHistoryBytes * 3) / 4
    public static let protocolCompactionMessages = (AiChatPolicy.maxProtocolHistoryMessages * 3) / 4
    public static let compactInlineImageBytes = 6 * 1024 * 1024 // 6 MiB
    public static let hardInlineImageBytes = 8 * 1024 * 1024 // 8 MiB
    public static let imageTokenCost = 1_024
    public static let textAttachmentTokenOverhead = 512
    public static let historicalToolOutputOmissionChars = 2_048

    /// Effective working input budget for a profile, capped at `workingWindowTokens`.
    public static func workingBudgetTokens(for profileContextWindow: Int) -> Int {
        let clampedWindow = max(4_096, min(workingWindowTokens, profileContextWindow))
        if clampedWindow >= workingWindowTokens {
            return maxInputBudgetTokens
        }
        return max(2_048, (clampedWindow * 19) / 20)
    }

    /// Compaction trigger threshold for a profile:
    /// - Full `262,144`-token profiles trigger at exact `200,000` tokens.
    /// - Smaller custom context windows trigger proportionally (`<= min(200_000, profileWorkingBudget * 0.8)`).
    public static func compactionThresholdTokens(for profileContextWindow: Int) -> Int {
        let clampedWindow = max(4_096, min(workingWindowTokens, profileContextWindow))
        if clampedWindow >= workingWindowTokens {
            return compactionTriggerTokens
        }
        let workingBudget = workingBudgetTokens(for: clampedWindow)
        return min(compactionTriggerTokens, max(1_024, (workingBudget * 4) / 5))
    }
}
