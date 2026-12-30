import Foundation

/// Selects the existing recovery warning without storing, clearing, confirming, or replaying a write.
/// Non-safety routine writes (`setting`, `cupReset`, `sleepSchedule`, `sleepNow`) are reconciled
/// silently in the background without surfacing warnings or deadlocking user actions.
/// Normal preheat progress is displayed elsewhere; hiding its advisory never clears the durable kind.
public enum MachineRecoveryWarningPolicy: Sendable {
    public static func isQuietNonSafety(_ kind: MachineWriteRecoveryState.Kind?) -> Bool {
        switch kind {
        case .setting, .cupReset, .sleepSchedule, .sleepNow:
            return true
        case .brewWait, .unknown, nil:
            return false
        }
    }

    public static func warningKind(
        kind: MachineWriteRecoveryState.Kind?,
        preparation: BrewPreparation.State,
        consumedByActiveShot: Bool = false
    ) -> MachineWriteRecoveryState.Kind? {
        guard let kind else { return nil }
        switch kind {
        case .setting, .cupReset, .sleepSchedule, .sleepNow:
            return nil
        case .brewWait:
            if consumedByActiveShot
                || preparation == .writing
                || preparation == .waitingTemp
                || preparation == .ready {
                return nil
            }
            return kind
        case .unknown:
            return kind
        }
    }
}
