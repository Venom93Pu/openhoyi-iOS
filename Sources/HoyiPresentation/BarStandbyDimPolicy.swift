import Foundation
import HoyiData

/// Display state of `BarStandbyDashboardView`.
public enum BarStandbyDisplayMode: Equatable, Sendable {
    case bright
    case dimmed
}

/// External or user trigger evaluated while `BarStandbyDashboardView` is active.
public enum BarStandbyWakeTrigger: Equatable, Sendable {
    case screenTap
    case machineAwoke
    case cupPlaced
    case safetyMustDismiss
}

/// Resulting Option 2A two-tier wake action for `BarStandbyDashboardView` & `AdaptiveRootShell`.
public enum BarStandbyWakeAction: Equatable, Sendable {
    case none
    case brightenToStandby
    case exitStandby(destination: CupWakeDestination)
    case forceDismissSafety
}

/// Pure capture-once, idempotent-restore brightness tracker ensuring dim standby NEVER loses
/// original user brightness on repeated dim calls and NEVER brightens screens already `<= 0.12`.
public struct BarStandbyBrightnessState: Equatable, Sendable {
    public private(set) var savedBrightness: Double?

    public init(savedBrightness: Double? = nil) {
        self.savedBrightness = savedBrightness
    }

    /// Captures `currentBrightness` strictly once (when `savedBrightness == nil`) and returns
    /// `targetBrightness` only when `currentBrightness > targetBrightness`.
    public mutating func beginDim(
        currentBrightness: Double,
        targetBrightness: Double = BarStandbyDimPolicy.targetDimBrightness
    ) -> Double? {
        guard currentBrightness.isFinite, targetBrightness.isFinite else {
            return nil
        }
        let clampedCurrent = min(max(currentBrightness, 0.0), 1.0)
        let clampedTarget = min(max(targetBrightness, 0.0), 1.0)

        if savedBrightness == nil {
            guard clampedCurrent > clampedTarget else {
                return nil
            }
            savedBrightness = clampedCurrent
            return clampedTarget
        }

        return clampedCurrent > clampedTarget ? clampedTarget : nil
    }

    /// Unconditionally returns and clears `savedBrightness`; safe and idempotent across repeated calls.
    public mutating func restore() -> Double? {
        guard let original = savedBrightness else {
            return nil
        }
        savedBrightness = nil
        return original
    }
}

/// Pure policy governing OLED 5×7 LED dot-matrix dim standby timing, 60-second `±4pt`
/// Lissajous pixel-shift burn-in protection, and Option 2A two-tier wake routing.
public enum BarStandbyDimPolicy: Sendable {
    public static let targetDimBrightness: Double = 0.12
    public static let pixelShiftIntervalSeconds: Int = 60

    /// 12-step Lissajous pixel-shift trajectory strictly bounded within `-4...4 pt` on both axes.
    public static let pixelShiftOffsetsPt: [(Double, Double)] = [
        (0.0, 0.0),
        (2.0, 3.0),
        (4.0, 4.0),
        (4.0, 0.0),
        (2.0, -3.0),
        (0.0, -4.0),
        (-2.0, -3.0),
        (-4.0, -4.0),
        (-4.0, 0.0),
        (-2.0, 3.0),
        (0.0, 2.0),
        (3.0, -2.0),
    ]

    public static func pixelShiftOffset(step: Int) -> (x: Double, y: Double) {
        let count = pixelShiftOffsetsPt.count
        guard count > 0 else { return (0.0, 0.0) }
        let idx = ((step % count) + count) % count
        let pair = pixelShiftOffsetsPt[idx]
        return (x: pair.0, y: pair.1)
    }

    /// Returns `true` when standby is visible, auto-dim is enabled (`dimAfterMinutes > 0`),
    /// no safety override requires dismissal, and idle time has reached the configured threshold.
    public static func shouldEnterDim(
        isStandbyVisible: Bool,
        dimAfterMinutes: Int,
        idleDurationSeconds: TimeInterval,
        mustDismiss: Bool
    ) -> Bool {
        guard isStandbyVisible,
              !mustDismiss,
              dimAfterMinutes > 0,
              idleDurationSeconds.isFinite else {
            return false
        }
        return idleDurationSeconds >= Double(dimAfterMinutes) * 60.0
    }

    /// Option 2A two-tier wake resolution:
    /// - Tier 3 (highest priority): `.safetyMustDismiss` immediately forces safety dismiss from any mode.
    /// - Tier 2: `.cupPlaced` exits standby directly to `cupWakeDestination` from BOTH `.dimmed` and `.bright`.
    /// - Tier 1: `.screenTap` or `.machineAwoke` in `.dimmed` brightens back to `.bright` standby.
    public static func wakeAction(
        currentMode: BarStandbyDisplayMode,
        trigger: BarStandbyWakeTrigger,
        cupWakeDestination: CupWakeDestination
    ) -> BarStandbyWakeAction {
        switch trigger {
        case .safetyMustDismiss:
            return .forceDismissSafety
        case .cupPlaced:
            return .exitStandby(destination: cupWakeDestination)
        case .screenTap, .machineAwoke:
            return currentMode == .dimmed ? .brightenToStandby : .none
        }
    }
}
