import Foundation

/// Exact bounded resource, timeout, and security constants shared across `HoyiAI`.
public enum AiChatPolicy {
    // Input / output & transcript bounds
    public static let maxInputBytes = 512 * 1024 // 512 KiB
    public static let maxVisibleAnswerChars = 64_000
    public static let maxTranscriptRows = 20_000
    public static let maxTranscriptChars = 4_000_000

    // Reference tool & turn loop bounds (for explicit bounded budgets and per-response parser guards;
    // default `AiRequestBudgetConfiguration.unlimited` places no per-turn caps).
    public static let maxToolCallsPerTurn = 32
    public static let maxWebSearchesPerTurn = 4
    public static let maxModelRequestsPerTurn = 50
    public static let maxLoopStepsPerTurn = 104
    public static let maxCumulativeToolBytes = 16 * 1024 * 1024 // 16 MiB

    // Network & SSE wire bounds
    public static let maxRequestBytes = 16 * 1024 * 1024 // 16 MiB
    public static let maxWireStreamBytes = 16 * 1024 * 1024 // 16 MiB
    public static let maxResponseBytes = 1 * 1024 * 1024 // 1 MiB
    public static let maxShotReviewResponseBytes = 32 * 1024 // 32 KiB
    public static let maxOcrResponseBytes = 2 * 1024 * 1024 // 2 MiB
    public static let maxSseLineBytes = 2 * 1024 * 1024 // 2 MiB single SSE line cap

    // Timeouts
    public static let connectTimeoutSeconds: TimeInterval = 15
    public static let readTimeoutSeconds: TimeInterval = 180
    public static let turnWallTimeoutSeconds: TimeInterval = 240
    public static let compactionReadTimeoutSeconds: TimeInterval = 60
    public static let compactionTimeoutSeconds: TimeInterval = 90
    public static let shotReviewTimeoutSeconds: TimeInterval = 45
    public static let testConnectionTimeoutSeconds: TimeInterval = 15
    public static let ocrRequestTimeoutSeconds: TimeInterval = 185
    public static let ocrHardTimeoutSeconds: TimeInterval = 195
    public static let uploadRequestTimeoutSeconds: TimeInterval = 150
    public static let uploadHardTimeoutSeconds: TimeInterval = 255
    public static let uploadRetentionSeconds = 86_400

    // HTTP 400 closed-set parser bounds
    public static let maxError400BodyBytes = 4_096
    public static let error400ReadTimeoutSeconds: TimeInterval = 2.0
    public static let maxError400JsonDepth = 16

    // Pre-write connect-only retry bounds
    public static let maxPreWriteRetries = 5
    public static let preWriteRetryDelaysSeconds: [TimeInterval] = [1, 2, 4, 8, 16]

    // Protocol history, session & vault bounds
    public static let maxProtocolHistoryBytes = 3 * 1024 * 1024 // 3 MiB
    public static let maxProtocolHistoryMessages = 32_768
    public static let maxSessionEncryptedBytes = 32 * 1024 * 1024 // 32 MiB
    public static let defaultTurnHeadroomBytes = 512 * 1024 // 512 KiB minimum write headroom
    public static let maxCompactionSummaryChars = 12_000
    public static let compactionPromptTargetChars = 3_000
    public static let compactionMaxTokens = 4_096
    public static let shotReviewMaxTokens = 350
    public static let defaultChatMaxTokens = 8_192

    // Attachments & vaults
    public static let maxAttachmentsPerTurn = 3
    public static let maxAttachmentBytesPerTurn = 20 * 1024 * 1024 // 20 MiB
    public static let maxVaultItems = 128
    public static let maxVaultTotalBytes = 64 * 1024 * 1024 // 64 MiB
    public static let maxUsageFileBytes = 64 * 1024 // 64 KiB
}
