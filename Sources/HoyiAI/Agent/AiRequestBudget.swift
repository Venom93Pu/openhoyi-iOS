import Foundation

/// Configurable bounds for a single multi-step `AiChatEngine` turn.
///
/// By default (`AiRequestBudgetConfiguration.unlimited` / `AiRequestBudgetConfiguration()`), all
/// six resource limits are `nil` (unbounded), allowing long-running deep-analysis turns to finish
/// naturally unless cancelled by the user or compacted by the 200k context window guard.
/// Passing explicit non-nil values enables strict per-dimension enforcement.
public struct AiRequestBudgetConfiguration: Equatable, Sendable {
    public static let unlimited = AiRequestBudgetConfiguration()

    public let maxToolCalls: Int?
    public let maxWebSearches: Int?
    public let maxModelRequests: Int?
    public let maxLoopSteps: Int?
    public let maxCumulativeToolBytes: Int?
    public let wallTimeoutSeconds: TimeInterval?

    public init(
        maxToolCalls: Int? = nil,
        maxWebSearches: Int? = nil,
        maxModelRequests: Int? = nil,
        maxLoopSteps: Int? = nil,
        maxCumulativeToolBytes: Int? = nil,
        wallTimeoutSeconds: TimeInterval? = nil
    ) {
        self.maxToolCalls = maxToolCalls.map { max(0, $0) }
        self.maxWebSearches = maxWebSearches.map { max(0, $0) }
        self.maxModelRequests = maxModelRequests.map { max(1, $0) }
        self.maxLoopSteps = maxLoopSteps.map { max(1, $0) }
        self.maxCumulativeToolBytes = maxCumulativeToolBytes.map { max(1_024, $0) }
        self.wallTimeoutSeconds = wallTimeoutSeconds.map { max(0.01, $0) }
    }
}

/// Immutable telemetry snapshot of per-turn budget consumption.
public struct AiRequestBudgetSnapshot: Equatable, Sendable {
    public let modelRequestsUsed: Int
    public let toolCallsUsed: Int
    public let webSearchesUsed: Int
    public let loopStepsUsed: Int
    public let cumulativeToolBytes: Int
    public let remainingWallSeconds: TimeInterval?

    public init(
        modelRequestsUsed: Int,
        toolCallsUsed: Int,
        webSearchesUsed: Int,
        loopStepsUsed: Int,
        cumulativeToolBytes: Int,
        remainingWallSeconds: TimeInterval?
    ) {
        self.modelRequestsUsed = modelRequestsUsed
        self.toolCallsUsed = toolCallsUsed
        self.webSearchesUsed = webSearchesUsed
        self.loopStepsUsed = loopStepsUsed
        self.cumulativeToolBytes = cumulativeToolBytes
        self.remainingWallSeconds = remainingWallSeconds
    }
}

/// Per-turn actor tracking turn resource telemetry and enforcing optional caps when configured:
/// - `maxToolCalls`: soft finalization with `tools: []`; hard `.toolLimit` if provider ignores empty tools
/// - `maxWebSearches`: recoverable `false` -> `search_budget_exhausted`
/// - `maxModelRequests` / `maxLoopSteps`: `.requestLimit`
/// - `maxCumulativeToolBytes`: `.requestLimit`
/// - `wallTimeoutSeconds`: `.timeout`
///
/// With the default `.unlimited` configuration, every cap is `nil` and no artificial turn truncation occurs.
public actor AiRequestBudget {
    public let configuration: AiRequestBudgetConfiguration

    private let nowSeconds: @Sendable () -> TimeInterval
    private let deadlineSeconds: TimeInterval?

    private var modelRequestsUsed: Int = 0
    private var toolCallsUsed: Int = 0
    private var webSearchesUsed: Int = 0
    private var loopStepsUsed: Int = 0
    private var cumulativeToolBytes: Int = 0

    public init(
        configuration: AiRequestBudgetConfiguration = .unlimited,
        nowSeconds: @escaping @Sendable () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.configuration = configuration
        self.nowSeconds = nowSeconds
        self.deadlineSeconds = configuration.wallTimeoutSeconds.map { nowSeconds() + $0 }
    }

    public func remainingWallTimeoutSeconds() throws -> TimeInterval? {
        guard let deadlineSeconds else { return nil }
        let remaining = deadlineSeconds - nowSeconds()
        guard remaining > 0 else {
            throw AiFailure(kind: .timeout)
        }
        return remaining
    }

    public func consumeModelRequest() throws {
        _ = try remainingWallTimeoutSeconds()
        if let maxModelRequests = configuration.maxModelRequests,
           modelRequestsUsed >= maxModelRequests {
            throw AiFailure(kind: .requestLimit)
        }
        if let maxLoopSteps = configuration.maxLoopSteps,
           loopStepsUsed >= maxLoopSteps {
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

    /// Consumes one tool call slot if under `configuration.maxToolCalls` (or unbounded when `nil`).
    /// Returns `false` instead of throwing `.toolLimit` so `AiChatEngine` can issue a final
    /// `tools: []` synthesis pass without discarding evidence already gathered in the turn.
    public func tryConsumeToolCall() throws -> Bool {
        _ = try remainingWallTimeoutSeconds()
        if let maxToolCalls = configuration.maxToolCalls,
           toolCallsUsed >= maxToolCalls {
            return false
        }
        if let maxLoopSteps = configuration.maxLoopSteps,
           loopStepsUsed >= maxLoopSteps {
            throw AiFailure(kind: .requestLimit)
        }
        toolCallsUsed += 1
        loopStepsUsed += 1
        return true
    }

    public func remainingToolCalls() -> Int? {
        guard let maxToolCalls = configuration.maxToolCalls else { return nil }
        return max(0, maxToolCalls - toolCallsUsed)
    }

    /// Consumes one DeepSeek web search slot if under `configuration.maxWebSearches` (or unbounded when `nil`).
    /// Returns `false` instead of throwing so the tool emits a recoverable `search_budget_exhausted`.
    public func tryConsumeWebSearch() -> Bool {
        if let maxWebSearches = configuration.maxWebSearches,
           webSearchesUsed >= maxWebSearches {
            return false
        }
        webSearchesUsed += 1
        return true
    }

    public func recordToolOutputBytes(_ byteCount: Int) throws {
        _ = try remainingWallTimeoutSeconds()
        let added = max(0, byteCount)
        if let maxCumulativeToolBytes = configuration.maxCumulativeToolBytes {
            if added > maxCumulativeToolBytes - cumulativeToolBytes {
                cumulativeToolBytes = maxCumulativeToolBytes + 1
                throw AiFailure(kind: .requestLimit)
            }
        }
        let (next, overflow) = cumulativeToolBytes.addingReportingOverflow(added)
        cumulativeToolBytes = overflow ? Int.max : next
    }

    public func snapshot() -> AiRequestBudgetSnapshot {
        AiRequestBudgetSnapshot(
            modelRequestsUsed: modelRequestsUsed,
            toolCallsUsed: toolCallsUsed,
            webSearchesUsed: webSearchesUsed,
            loopStepsUsed: loopStepsUsed,
            cumulativeToolBytes: cumulativeToolBytes,
            remainingWallSeconds: deadlineSeconds.map { max(0, $0 - nowSeconds()) }
        )
    }
}
