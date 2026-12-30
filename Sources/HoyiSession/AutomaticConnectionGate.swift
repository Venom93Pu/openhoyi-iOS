import Foundation

/// Safety gate deciding whether automatic BLE reconnection is permitted for a given device role.
/// Mock sandbox, manual device scans, active extractions, and unresolved recovery barriers strictly block auto-connect.
public enum AutomaticConnectionGate {
    public static func allows(
        role: DeviceRole,
        runtimeIsLive: Bool,
        enabled: Bool,
        paused: Bool,
        foregroundActive: Bool,
        manualScanning: Bool,
        shot: ExtractionState,
        shotRecoveryPending: Bool,
        machineWriteRecoveryKind: MachineWriteRecoveryState.Kind?,
        ordinaryWorkBusy: Bool,
        brewPreparationState: BrewPreparation.State,
        manualShotActive: Bool = false
    ) -> Bool {
        guard runtimeIsLive,
              enabled,
              !paused,
              !manualScanning,
              !ordinaryWorkBusy,
              !manualShotActive else {
            return false
        }

        let normalPreheat = brewPreparationState == .writing
            || brewPreparationState == .waitingTemp
            || brewPreparationState == .ready
        // Residual quiet non-safety writes (`setting`, `cupReset`, `sleepSchedule`, `sleepNow`) never
        // silently deadlock auto-reconnect; active in-flight writes remain gated via `ordinaryWorkBusy`.
        // Unresolved/cancelling preheat and corrupt `unknown` records still gate both roles.
        let blockingKind = machineWriteRecoveryKind != nil
            && !MachineRecoveryWarningPolicy.isQuietNonSafety(machineWriteRecoveryKind)

        switch role {
        case .coffee:
            guard foregroundActive || DeviceConnectionGate.unsettled(shot) else {
                return false
            }
            if shot == .starting || shot == .running || shot == .stopRequested {
                return false
            }
            guard !blockingKind,
                  brewPreparationState == .idle else {
                return false
            }
            return true

        case .scale:
            guard foregroundActive,
                  !DeviceConnectionGate.unsettled(shot),
                  !shotRecoveryPending else {
                return false
            }
            // Normal Studio preheat uses only the coffee channel and must not block scale auto-reconnect.
            // Unresolved/cancelling preheat or safety-critical machine write recovery still gates scale auto-connect.
            if brewPreparationState != .idle && !normalPreheat {
                return false
            }
            let writeRecoveryPending = blockingKind
                && !(machineWriteRecoveryKind == .brewWait && normalPreheat)
            return !writeRecoveryPending
        }
    }
}

/// Per-role pause and exponential-like retry backoff state for automatic BLE reconnection.
public struct AutoConnectRolePolicy: Equatable, Sendable {
    public static let manualDisconnectPauseMs: Int64 = 5 * 60 * 1_000
    public static let retryBackoffScheduleMs: [Int64] = [5_000, 15_000, 30_000]

    public private(set) var pausedUntilMs: Int64?
    public private(set) var consecutiveFailures: Int
    public private(set) var nextAllowedAttemptAtMs: Int64?

    public init(
        pausedUntilMs: Int64? = nil,
        consecutiveFailures: Int = 0,
        nextAllowedAttemptAtMs: Int64? = nil
    ) {
        self.pausedUntilMs = pausedUntilMs
        self.consecutiveFailures = consecutiveFailures
        self.nextAllowedAttemptAtMs = nextAllowedAttemptAtMs
    }

    public mutating func pauseForManualDisconnect(nowMs: Int64) {
        pausedUntilMs = nowMs + Self.manualDisconnectPauseMs
        consecutiveFailures = 0
        nextAllowedAttemptAtMs = nil
    }

    public mutating func clearPauseAndBackoff() {
        pausedUntilMs = nil
        consecutiveFailures = 0
        nextAllowedAttemptAtMs = nil
    }

    public func isPaused(nowMs: Int64) -> Bool {
        guard let pausedUntilMs else { return false }
        return nowMs < pausedUntilMs
    }

    public func remainingPauseMs(nowMs: Int64) -> Int64? {
        guard let pausedUntilMs, nowMs < pausedUntilMs else { return nil }
        return pausedUntilMs - nowMs
    }

    public mutating func recordAttemptDispatched(nowMs: Int64) {
        let minCooldown = Self.retryBackoffScheduleMs.first ?? 5_000
        let candidate = nowMs + minCooldown
        if let existing = nextAllowedAttemptAtMs {
            nextAllowedAttemptAtMs = max(existing, candidate)
        } else {
            nextAllowedAttemptAtMs = candidate
        }
    }

    public mutating func recordConnected() {
        clearPauseAndBackoff()
    }

    public mutating func recordFailure(nowMs: Int64) {
        consecutiveFailures += 1
        let schedule = Self.retryBackoffScheduleMs
        let index = min(max(consecutiveFailures - 1, 0), schedule.count - 1)
        nextAllowedAttemptAtMs = nowMs + schedule[index]
    }

    public func canAttemptNow(nowMs: Int64) -> Bool {
        guard !isPaused(nowMs: nowMs) else { return false }
        if let nextAllowedAttemptAtMs, nowMs < nextAllowedAttemptAtMs {
            return false
        }
        return true
    }
}
