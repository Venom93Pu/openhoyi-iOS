import Foundation

/// Pure resolution for `manualSafetyKey` when a committed passive shot ends and
/// attempts to clear the active `ShotRecoveryState`.
///
/// Clearing `shotRecovery` without clearing `manualSafetyKey` leaves a stale safety banner
/// active after `shotRecovery.pending` becomes false, causing subsequent App extractions to display
/// a false non-dismissible unknown-write capsule under active extraction.
public enum PassiveRecoveryResolution: Sendable {
    public static func nextManualSafetyKey(
        currentKey: String?,
        cleared: Bool,
        shotRecoveryStillPending: Bool,
        clearFailedKey: String
    ) -> String? {
        if !cleared {
            return clearFailedKey
        }
        if !shotRecoveryStillPending {
            return nil
        }
        return currentKey
    }
}
