import Foundation

/// Bounded pre-write connect-only retry policy (`<= 5` retries with `1/2/4/8/16s` backoff
/// sharing the turn's wall-clock timeout window, immediately cancellable on key/profile mutation).
public struct AiRetryPolicy: Sendable {
    public let maxRetries: Int
    public let delaysSeconds: [TimeInterval]
    public let sleepNanoseconds: @Sendable (UInt64) async throws -> Void
    public let nowSeconds: @Sendable () -> TimeInterval

    public init(
        maxRetries: Int = AiChatPolicy.maxPreWriteRetries,
        delaysSeconds: [TimeInterval] = AiChatPolicy.preWriteRetryDelaysSeconds,
        sleepNanoseconds: @escaping @Sendable (UInt64) async throws -> Void = { ns in
            try await Task.sleep(nanoseconds: ns)
        },
        nowSeconds: @escaping @Sendable () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.maxRetries = max(0, maxRetries)
        self.delaysSeconds = delaysSeconds
        self.sleepNanoseconds = sleepNanoseconds
        self.nowSeconds = nowSeconds
    }

    public func delaySeconds(forRetryIndex retryIndex: Int) -> TimeInterval? {
        guard retryIndex >= 0, retryIndex < maxRetries, !delaysSeconds.isEmpty else {
            return nil
        }
        let clampedIdx = min(retryIndex, delaysSeconds.count - 1)
        return max(0, delaysSeconds[clampedIdx])
    }
}

/// Stateful per-request retry coordinator enforcing pre-write connect-only retries
/// inside a shared total wall-clock budget.
public actor AiRetryState {
    private let policy: AiRetryPolicy
    private let deadlineUptime: TimeInterval
    private var retriesUsed: Int = 0
    private var writeBoundaryCrossed: Bool = false

    public init(
        policy: AiRetryPolicy = AiRetryPolicy(),
        wallBudgetSeconds: TimeInterval = AiChatPolicy.turnWallTimeoutSeconds
    ) {
        self.policy = policy
        self.deadlineUptime = policy.nowSeconds() + max(0, wallBudgetSeconds)
    }

    public func markWriteBoundaryCrossed() {
        writeBoundaryCrossed = true
    }

    public func remainingBudgetSeconds() -> TimeInterval {
        max(0, deadlineUptime - policy.nowSeconds())
    }

    /// Computes and awaits the next pre-write backoff delay if retry is permitted.
    /// Returns `true` if caller should retry, `false` if retries are exhausted or disallowed.
    public func waitForNextRetryIfAllowed(
        after failure: AiFailure,
        allowPreWriteRetry: Bool,
        keyStore: AiKeyStore,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        protocolKind: AiProviderProtocol? = nil
    ) async throws -> Bool {
        guard allowPreWriteRetry,
              !writeBoundaryCrossed,
              failure.isRetryablePreWrite,
              let delay = policy.delaySeconds(forRetryIndex: retriesUsed) else {
            return false
        }
        guard keyStore.isCurrent(revision: expectedRevision), sendPermit() else {
            throw AiFailure(kind: .cancelled)
        }
        let remaining = remainingBudgetSeconds()
        guard remaining > 0 else {
            return false
        }
        let boundedDelay = min(delay, remaining)
        retriesUsed += 1
        diagnostics.record(.retryScheduled, protocolKind: protocolKind, attempt: retriesUsed)

        // Race sleep against instant key/profile mutation cancellation.
        try await sleepCancellableOnMutation(
            seconds: boundedDelay,
            keyStore: keyStore,
            expectedRevision: expectedRevision,
            sendPermit: sendPermit
        )

        guard keyStore.isCurrent(revision: expectedRevision), sendPermit() else {
            throw AiFailure(kind: .cancelled)
        }
        return true
    }

    private func sleepCancellableOnMutation(
        seconds: TimeInterval,
        keyStore: AiKeyStore,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws {
        let nanos = UInt64(max(0, seconds) * 1_000_000_000)
        let sleepFn = policy.sleepNanoseconds

        let task = Task {
            try await sleepFn(nanos)
        }
        let observerToken = keyStore.observeMutation { _ in
            task.cancel()
        }
        defer {
            keyStore.removeObserver(observerToken)
            task.cancel()
        }

        if !keyStore.isCurrent(revision: expectedRevision) || !sendPermit() {
            task.cancel()
            throw AiFailure(kind: .cancelled)
        }

        do {
            try await task.value
        } catch is CancellationError {
            throw AiFailure(kind: .cancelled)
        } catch {
            throw AiFailure(kind: .cancelled)
        }
    }
}
