import Foundation

/// Lifecycle phase tracked by `ShotCaptureSessionTracker`.
public enum ShotCaptureSessionPhase: Equatable, Hashable, Sendable {
    case idle
    case capturing(shotId: String, startedAtMs: Int64)
    case postStopTail(
        shotId: String,
        startedAtMs: Int64,
        endedAtMs: Int64,
        deadlineMs: Int64,
        waitingForDrip: Bool
    )
}

/// Deterministic side-effect command emitted by `ShotCaptureSessionTracker`.
public enum ShotCaptureAction: Equatable, Hashable, Sendable {
    case ignore
    case startCapture(shotId: String, startedAtMs: Int64)
    case enterTail(shotId: String, deadlineMs: Int64)
    case stopCaptureImmediately(shotId: String)
    case stopCaptureAfterTail(shotId: String, tailDurationMs: Int64)
    case cancelCapture(shotId: String)
}

/// Pure, deterministic, `Sendable` state machine coordinating extraction video recording
/// start/end transitions, post-stop drip tail (`2500 ms` default, `8000 ms` scale cap),
/// immediate tail truncation on back-to-back shots, and backup-restore cancellation barriers.
public struct ShotCaptureSessionTracker: Equatable, Sendable {
    public static let standardDefaultTailMs: Int64 = 2_500
    public static let standardMaxTailMs: Int64 = 8_000

    public let defaultTailMs: Int64
    public let maxTailMs: Int64
    public private(set) var phase: ShotCaptureSessionPhase = .idle

    public var activeShotId: String? {
        switch phase {
        case .idle:
            return nil
        case .capturing(let shotId, _):
            return shotId
        case .postStopTail(let shotId, _, _, _, _):
            return shotId
        }
    }

    public var isCapturing: Bool {
        if case .capturing = phase { return true }
        return false
    }

    public var isInPostStopTail: Bool {
        if case .postStopTail = phase { return true }
        return false
    }

    public var tailDeadlineMs: Int64? {
        if case .postStopTail(_, _, _, let deadlineMs, _) = phase {
            return deadlineMs
        }
        return nil
    }

    public init(
        defaultTailMs: Int64 = standardDefaultTailMs,
        maxTailMs: Int64 = standardMaxTailMs
    ) {
        let clampedDefault = max(0, defaultTailMs)
        self.defaultTailMs = clampedDefault
        self.maxTailMs = max(clampedDefault, maxTailMs)
    }

    /// Unified start handler supporting idle start, missed-end rollover, and back-to-back
    /// immediate truncation of an in-flight post-stop tail.
    public mutating func handleShotStarted(shotId: String, startedAtMs: Int64) -> [ShotCaptureAction] {
        guard ShotHistoryStore.isValidShotId(shotId) else {
            return []
        }

        switch phase {
        case .idle:
            phase = .capturing(shotId: shotId, startedAtMs: startedAtMs)
            return [.startCapture(shotId: shotId, startedAtMs: startedAtMs)]

        case .capturing(let currentShotId, _):
            guard currentShotId != shotId else {
                return []
            }
            phase = .capturing(shotId: shotId, startedAtMs: startedAtMs)
            return [
                .stopCaptureImmediately(shotId: currentShotId),
                .startCapture(shotId: shotId, startedAtMs: startedAtMs),
            ]

        case .postStopTail(let previousShotId, _, _, _, _):
            guard previousShotId != shotId else {
                return []
            }
            phase = .capturing(shotId: shotId, startedAtMs: startedAtMs)
            return [
                .stopCaptureImmediately(shotId: previousShotId),
                .startCapture(shotId: shotId, startedAtMs: startedAtMs),
            ]
        }
    }

    /// Starts capture from `.idle`; returns `.ignore` on duplicate or invalid `shotId`.
    /// Call `handleShotStarted` / `onShotStartedDuringTail` when a previous shot may still be open.
    public mutating func onShotStarted(shotId: String, startedAtMs: Int64) -> ShotCaptureAction {
        guard ShotHistoryStore.isValidShotId(shotId) else {
            return .ignore
        }
        guard case .idle = phase else {
            return .ignore
        }
        phase = .capturing(shotId: shotId, startedAtMs: startedAtMs)
        return .startCapture(shotId: shotId, startedAtMs: startedAtMs)
    }

    /// Handles a new shot starting while a previous shot is finishing its post-stop drip tail
    /// (immediately truncating the previous shot and starting capture for the new shot).
    public mutating func onShotStartedDuringTail(shotId: String, startedAtMs: Int64) -> [ShotCaptureAction] {
        handleShotStarted(shotId: shotId, startedAtMs: startedAtMs)
    }

    /// Transitions an active capture into its bounded post-stop tail (`defaultTailMs` without scale
    /// or `maxTailMs` while awaiting `PostStopDripObserver`), or stops immediately when tail is 0.
    public mutating func onShotEnded(
        shotId: String,
        endedAtMs: Int64,
        waitForDrip: Bool
    ) -> ShotCaptureAction {
        guard case .capturing(let activeId, let startedAtMs) = phase,
              activeId == shotId else {
            return .ignore
        }

        let tailBudgetMs = waitForDrip ? maxTailMs : defaultTailMs
        if tailBudgetMs <= 0 {
            phase = .idle
            return .stopCaptureImmediately(shotId: shotId)
        }

        let deadlineMs = endedAtMs + tailBudgetMs
        phase = .postStopTail(
            shotId: shotId,
            startedAtMs: startedAtMs,
            endedAtMs: endedAtMs,
            deadlineMs: deadlineMs,
            waitingForDrip: waitForDrip
        )
        return .enterTail(shotId: shotId, deadlineMs: deadlineMs)
    }

    /// Finalizes post-stop tail early once `PostStopDripObserver` settles for the tailing shot.
    public mutating func onPostStopDripSettled(
        shotId: String,
        settledAtMs: Int64
    ) -> ShotCaptureAction {
        guard case .postStopTail(let tailShotId, _, let endedAtMs, let deadlineMs, let waitingForDrip) = phase,
              waitingForDrip,
              tailShotId == shotId else {
            return .ignore
        }

        let effectiveEndMs = min(max(settledAtMs, endedAtMs), deadlineMs)
        let tailDurationMs = max(0, effectiveEndMs - endedAtMs)
        phase = .idle
        return .stopCaptureAfterTail(shotId: shotId, tailDurationMs: tailDurationMs)
    }

    /// Finalizes post-stop tail when wall/monotonic time reaches or passes `deadlineMs`.
    public mutating func onTailDeadlineReached(nowMs: Int64) -> ShotCaptureAction {
        guard case .postStopTail(let tailShotId, _, let endedAtMs, let deadlineMs, _) = phase,
              nowMs >= deadlineMs else {
            return .ignore
        }

        let tailDurationMs = max(0, deadlineMs - endedAtMs)
        phase = .idle
        return .stopCaptureAfterTail(shotId: tailShotId, tailDurationMs: tailDurationMs)
    }

    /// Aborts any active capturing or post-stop tail session for backup restore / sandbox switch.
    public mutating func cancelAllForBackupRestore() -> ShotCaptureAction {
        switch phase {
        case .idle:
            return .ignore
        case .capturing(let shotId, _), .postStopTail(let shotId, _, _, _, _):
            phase = .idle
            return .cancelCapture(shotId: shotId)
        }
    }
}
