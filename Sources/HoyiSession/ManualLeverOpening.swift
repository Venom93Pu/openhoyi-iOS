import Foundation
import HoyiProtocol

/// Extracts left-lever manual opening percentage (`0...100%`) from `0x80` telemetry `byte[12]`.
///
/// Strictly guarded to left-lever manual slots (`6` or `7`) during active brewing (`valveOpen && !brewWait`).
/// Automatic curve slots (`1...5`, `8`) and right-lever auto (`slot 9`) reuse `byte[12]` as recipe target
/// temperature (°C) and must always return `nil` here.
public enum ManualLeverOpening: Sendable {
    public static let manualLeverSlots: Set<Int> = [6, 7]
    public static let minPercent: Int = 0
    public static let maxPercent: Int = 100

    public static func extractPercent(_ frame: ExtractionTelemetry) -> Int? {
        guard manualLeverSlots.contains(frame.slotOrPhase),
              frame.valveOpen,
              !frame.brewWait,
              (minPercent...maxPercent).contains(frame.manualStageRaw) else {
            return nil
        }
        return frame.manualStageRaw
    }
}
