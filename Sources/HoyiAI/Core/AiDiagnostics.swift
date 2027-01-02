import Foundation
import HoyiDiagnostics

/// Closed-set diagnostic events emitted by `HoyiAI` into `TraceStore`.
/// Strictly forbids logging prompts, completions, API keys, URLs, or raw provider HTTP bodies.
public enum AiDiagnosticEvent: String, Equatable, Hashable, Sendable {
    case requestStarted = "ai.request_started"
    case requestCompleted = "ai.request_completed"
    case requestFailed = "ai.request_failed"
    case retryScheduled = "ai.retry_scheduled"
    case redirectBlocked = "ai.redirect_blocked"
    case endpointRejected = "ai.endpoint_rejected"
    case keyMutated = "ai.key_mutated"
    case profileSwitched = "ai.profile_switched"
    case epochRotated = "ai.epoch_rotated"
    case sessionFailClosed = "ai.session_fail_closed"
    case sessionPreservedUnreadable = "ai.session_preserved_unreadable"
    case compactionTriggered = "ai.compaction_triggered"
    case compactionSucceeded = "ai.compaction_succeeded"
    case compactionFailed = "ai.compaction_failed"
    case compactionDegraded = "ai.compaction_degraded"
    case ocrConfirmed = "ai.ocr_confirmed"
    case ocrCompleted = "ai.ocr_completed"
    case ocrUnknown = "ai.ocr_unknown"
    case shotReviewReserved = "ai.shot_review_reserved"
    case shotReviewCompleted = "ai.shot_review_completed"
    case shotReviewFailed = "ai.shot_review_failed"
    case toolExecuted = "ai.tool_executed"
    case toolBudgetFinalizing = "ai.tool_budget_finalizing"
}

/// Closed-set outcome classification for `ai.tool_executed` diagnostics (strictly zero PII / values).
public enum AiToolExecutionOutcome: String, Equatable, Hashable, Sendable {
    case ok
    case empty
    case paginated
    case alreadyFetched = "already_fetched"
    case allHistoryFetched = "all_history_fetched"
    case repeatedErrorGuard = "repeated_error_guard"
    case invalidArguments = "invalid_arguments"
    case notFound = "not_found"
    case unavailable
    case budgetReached = "budget_reached"
}

/// Closed-set silent degradation mode emitted on `ai.compaction_degraded`.
public enum AiCompactionDegradationMode: String, Equatable, Hashable, Sendable {
    case skippedSoft = "skipped_soft"
    case localTrim = "local_trim"
}

/// Sanitized closed-set trace recorder forwarding only enum/numeric metadata to `TraceStore`.
public struct AiDiagnosticRecorder: Sendable {
    private let traceStore: TraceStore?

    public init(traceStore: TraceStore? = nil) {
        self.traceStore = traceStore
    }

    public func record(
        _ event: AiDiagnosticEvent,
        protocolKind: AiProviderProtocol? = nil,
        failureKind: AiFailureKind? = nil,
        providerReason: AiProviderReason? = nil,
        providerParameter: AiProviderParameter? = nil,
        httpStatus: Int? = nil,
        attempt: Int? = nil,
        bytes: Int? = nil,
        tokens: Int? = nil,
        toolName: AiToolName? = nil,
        isError: Bool? = nil,
        outcome: AiToolExecutionOutcome? = nil,
        argKeys: [String]? = nil,
        itemCount: Int? = nil,
        totalCount: Int? = nil,
        usedResponsesAPI: Bool? = nil,
        replayedReasoningCount: Int? = nil,
        degradationMode: AiCompactionDegradationMode? = nil
    ) {
        guard let traceStore else { return }
        var fields: [String: String] = [:]
        if let protocolKind {
            fields["protocol"] = protocolKind.rawValue
        }
        if let failureKind {
            fields["failure"] = failureKind.rawValue
        }
        if let providerReason {
            fields["reason"] = providerReason.rawValue
        }
        if let providerParameter {
            fields["param"] = providerParameter.rawValue
        }
        if let httpStatus {
            fields["status"] = String(httpStatus)
        }
        if let attempt {
            fields["attempt"] = String(attempt)
        }
        if let bytes {
            fields["bytes"] = String(bytes)
        }
        if let tokens {
            fields["tokens"] = String(tokens)
        }
        if let toolName {
            fields["tool"] = toolName.rawValue
        }
        if let isError {
            fields["isError"] = isError ? "true" : "false"
        }
        if let outcome {
            fields["outcome"] = outcome.rawValue
        }
        if let argKeys {
            let safeKeys = argKeys
                .filter { key in
                    !key.isEmpty && key.utf8.count <= 32 && key.unicodeScalars.allSatisfy { s in
                        (s.value >= 0x30 && s.value <= 0x39)
                            || (s.value >= 0x41 && s.value <= 0x5A)
                            || (s.value >= 0x61 && s.value <= 0x7A)
                            || s.value == 0x5F
                    }
                }
                .sorted()
            fields["argKeys"] = safeKeys.isEmpty ? "none" : String(safeKeys.joined(separator: ",").prefix(120))
        }
        if let itemCount {
            fields["items"] = String(max(0, itemCount))
        }
        if let totalCount {
            fields["total"] = String(max(0, totalCount))
        }
        if let usedResponsesAPI {
            fields["responsesApi"] = usedResponsesAPI ? "true" : "false"
        }
        if let replayedReasoningCount {
            fields["replayedReasoning"] = String(max(0, replayedReasoningCount))
        }
        if let degradationMode {
            fields["mode"] = degradationMode.rawValue
        }
        traceStore.record(kind: event.rawValue, fields: fields)
    }
}
