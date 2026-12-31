import Foundation

/// Configurable hard bounds for a single multi-step `AiChatEngine` turn.
/// Defaults match exact `AiChatPolicy` production constants.
public struct AiRequestBudgetConfiguration: Equatable, Sendable {
    public let maxToolCalls: Int
    public let maxWebSearches: Int
    public let maxModelRequests: Int
    public let maxLoopSteps: Int
    public let maxCumulativeToolBytes: Int
    public let wallTimeoutSeconds: TimeInterval

    public init(
        maxToolCalls: Int = AiChatPolicy.maxToolCallsPerTurn,
        maxWebSearches: Int = AiChatPolicy.maxWebSearchesPerTurn,
        maxModelRequests: Int = AiChatPolicy.maxModelRequestsPerTurn,
        maxLoopSteps: Int = AiChatPolicy.maxLoopStepsPerTurn,
        maxCumulativeToolBytes: Int = AiChatPolicy.maxCumulativeToolBytes,
        wallTimeoutSeconds: TimeInterval = AiChatPolicy.turnWallTimeoutSeconds
    ) {
        self.maxToolCalls = max(0, maxToolCalls)
        self.maxWebSearches = max(0, maxWebSearches)
        self.maxModelRequests = max(1, maxModelRequests)
        self.maxLoopSteps = max(1, maxLoopSteps)
        self.maxCumulativeToolBytes = max(1_024, maxCumulativeToolBytes)
        self.wallTimeoutSeconds = max(0.01, wallTimeoutSeconds)
    }
}

/// Immutable telemetry snapshot of per-turn budget consumption.
public struct AiRequestBudgetSnapshot: Equatable, Sendable {
    public let modelRequestsUsed: Int
    public let toolCallsUsed: Int
    public let webSearchesUsed: Int
    public let loopStepsUsed: Int
    public let cumulativeToolBytes: Int
    public let remainingWallSeconds: TimeInterval

    public init(
        modelRequestsUsed: Int,
        toolCallsUsed: Int,
        webSearchesUsed: Int,
        loopStepsUsed: Int,
        cumulativeToolBytes: Int,
        remainingWallSeconds: TimeInterval
    ) {
        self.modelRequestsUsed = modelRequestsUsed
        self.toolCallsUsed = toolCallsUsed
        self.webSearchesUsed = webSearchesUsed
        self.loopStepsUsed = loopStepsUsed
        self.cumulativeToolBytes = cumulativeToolBytes
        self.remainingWallSeconds = remainingWallSeconds
    }
}

/// Per-turn actor enforcing exact hard resource caps:
/// - `<= 32` tool calls (soft finalization with `tools: []`; hard `.toolLimit` if provider ignores empty tools)
/// - `<= 4` DeepSeek web searches (recoverable `false` -> `search_budget_exhausted`)
/// - `<= 50` model requests / `<= 104` loop steps (`.requestLimit`)
/// - `<= 16 MiB` cumulative tool output bytes (`.requestLimit`)
/// - `<= 240s` total turn wall-clock timeout (`.timeout`)
public actor AiRequestBudget {
    public let configuration: AiRequestBudgetConfiguration

    private let nowSeconds: @Sendable () -> TimeInterval
    private let deadlineSeconds: TimeInterval

    private var modelRequestsUsed: Int = 0
    private var toolCallsUsed: Int = 0
    private var webSearchesUsed: Int = 0
    private var loopStepsUsed: Int = 0
    private var cumulativeToolBytes: Int = 0

    public init(
        configuration: AiRequestBudgetConfiguration = AiRequestBudgetConfiguration(),
        nowSeconds: @escaping @Sendable () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.configuration = configuration
        self.nowSeconds = nowSeconds
        self.deadlineSeconds = nowSeconds() + configuration.wallTimeoutSeconds
    }

    public func remainingWallTimeoutSeconds() throws -> TimeInterval {
        let remaining = deadlineSeconds - nowSeconds()
        guard remaining > 0 else {
            throw AiFailure(kind: .timeout)
        }
        return remaining
    }

    public func consumeModelRequest() throws {
        _ = try remainingWallTimeoutSeconds()
        guard modelRequestsUsed < configuration.maxModelRequests,
              loopStepsUsed < configuration.maxLoopSteps else {
            throw AiFailure(kind: .requestLimit)
        }
        modelRequestsUsed += 1
        loopStepsUsed += 1
    }

    public func consumeToolCall() throws {
        guard try tryConsumeToolCall() else {
            throw AiFailure(kind: .toolLimit)
        }
    }

    /// Consumes one tool call slot if under `configuration.maxToolCalls`.
    /// Returns `false` instead of throwing `.toolLimit` so `AiChatEngine` can issue a final
    /// `tools: []` synthesis pass without discarding evidence already gathered in the turn.
    public func tryConsumeToolCall() throws -> Bool {
        _ = try remainingWallTimeoutSeconds()
        guard toolCallsUsed < configuration.maxToolCalls else {
            return false
        }
        guard loopStepsUsed < configuration.maxLoopSteps else {
            throw AiFailure(kind: .requestLimit)
        }
        toolCallsUsed += 1
        loopStepsUsed += 1
        return true
    }

    public func remainingToolCalls() -> Int {
        max(0, configuration.maxToolCalls - toolCallsUsed)
    }

    /// Consumes one DeepSeek web search slot if under cap (`<= 4`).
    /// Returns `false` instead of throwing so the tool emits a recoverable `search_budget_exhausted`.
    public func tryConsumeWebSearch() -> Bool {
        guard webSearchesUsed < configuration.maxWebSearches else {
            return false
        }
        webSearchesUsed += 1
        return true
    }

    public func recordToolOutputBytes(_ byteCount: Int) throws {
        _ = try remainingWallTimeoutSeconds()
        let added = max(0, byteCount)
        if added > configuration.maxCumulativeToolBytes - cumulativeToolBytes {
            cumulativeToolBytes = configuration.maxCumulativeToolBytes + 1
            throw AiFailure(kind: .requestLimit)
        }
        cumulativeToolBytes += added
    }

    public func snapshot() -> AiRequestBudgetSnapshot {
        AiRequestBudgetSnapshot(
            modelRequestsUsed: modelRequestsUsed,
            toolCallsUsed: toolCallsUsed,
            webSearchesUsed: webSearchesUsed,
            loopStepsUsed: loopStepsUsed,
            cumulativeToolBytes: cumulativeToolBytes,
            remainingWallSeconds: max(0, deadlineSeconds - nowSeconds())
        )
    }
}
