import Foundation
import HoyiSession

public enum PreheatShellMode: String, Equatable, Hashable, Sendable {
    case standby
    case warming
}

public enum SleepActionPlan: String, Equatable, Hashable, Sendable {
    case sleepDirectly
    case chainCancelPreheatThenSleep
}

public struct PreheatShellSnapshot: Equatable, Sendable {
    public let mode: PreheatShellMode
    public let holdingReady: Bool
    public let targetC: Int?
    public let correctedHundredthsC: Int?
    public let curveName: String?
    public let canCancel: Bool

    public var isWarming: Bool { mode == .warming }
    public var showsSecondaryChip: Bool { isWarming }
    public var requiresSerialCancelBeforeSleep: Bool { isWarming || holdingReady }

    public init(
        mode: PreheatShellMode,
        holdingReady: Bool = false,
        targetC: Int? = nil,
        correctedHundredthsC: Int? = nil,
        curveName: String? = nil,
        canCancel: Bool = false
    ) {
        self.mode = mode
        self.holdingReady = holdingReady
        self.targetC = targetC
        self.correctedHundredthsC = correctedHundredthsC
        self.curveName = curveName
        self.canCancel = canCancel
    }

    public func formattedTemp() -> String {
        guard let correctedHundredthsC else { return "—" }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(correctedHundredthsC) / 100.0)
    }
}

/// Minimal 2-state presentation projection mirroring upstream `StudioPreheatNavPresentation.kt`
/// with a strict `0pt` geometry invariant between `.standby` and `.warming`.
public enum PreheatShellPolicy {
    public static let cardHeightDeltaPt: Double = 0
    public static let cardBorderWidthDeltaPt: Double = 0
    public static let cardPaddingDeltaPt: Double = 0

    public static func resolve(
        running: Bool,
        coffeeState: DeviceState,
        preparationState: BrewPreparation.State,
        effectiveTargetC: Int?,
        correctedHundredthsC: Int?,
        curveName: String?,
        canCancel: Bool,
        shotActive: Bool,
        sleepRaw: Int?
    ) -> PreheatShellSnapshot {
        if !running || coffeeState != .ready || shotActive || sleepRaw == 1 {
            return PreheatShellSnapshot(mode: .standby)
        }
        let activePrep: Bool
        switch preparationState {
        case .writing, .waitingTemp, .ready:
            activePrep = true
        case .cancelling:
            activePrep = effectiveTargetC != nil
        case .idle, .cancelWritten, .failed, .unknown:
            activePrep = false
        }
        guard activePrep, let effectiveTargetC else {
            return PreheatShellSnapshot(mode: .standby)
        }
        let atTarget: Bool
        if let correctedHundredthsC {
            atTarget = BrewPreparation.isAtTarget(
                correctedHundredthsC: correctedHundredthsC,
                targetC: effectiveTargetC
            )
        } else {
            atTarget = preparationState == .ready
        }
        let cleanedName = curveName.flatMap { value in
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
        if atTarget {
            return PreheatShellSnapshot(
                mode: .standby,
                holdingReady: true,
                targetC: effectiveTargetC,
                correctedHundredthsC: correctedHundredthsC,
                curveName: cleanedName,
                canCancel: canCancel
            )
        }
        return PreheatShellSnapshot(
            mode: .warming,
            holdingReady: false,
            targetC: effectiveTargetC,
            correctedHundredthsC: correctedHundredthsC,
            curveName: cleanedName,
            canCancel: canCancel
        )
    }

    /// Amber dot color for `● 预热` status indicator (no card tinting).
    public static func amberDotColor(dark: Bool) -> HoyiColorHex {
        HoyiColorHex(dark ? "#F5A63A" : "#E58517")
    }

    /// When warming or holding ready, sleeping MUST serialize `brewWait(0) -> sleepNow()`.
    public static func sleepActionPlan(for snapshot: PreheatShellSnapshot) -> SleepActionPlan {
        snapshot.requiresSerialCancelBeforeSleep ? .chainCancelPreheatThenSleep : .sleepDirectly
    }
}

/// Pure screen-awake policy driving `UIApplication.shared.isIdleTimerDisabled`.
public enum IdleTimerPolicy {
    public static func shouldDisableIdleTimer(
        isAwake: Bool,
        isConnected: Bool,
        isBrewing: Bool,
        isPreheating: Bool,
        isLanServiceRunning: Bool = false
    ) -> Bool {
        isAwake || isConnected || isBrewing || isPreheating || isLanServiceRunning
    }

    public static func shouldDisableIdleTimer(
        isAwake: Bool,
        isConnected: Bool,
        isBrewing: Bool,
        isPreheating: Bool,
        lanServiceActive: Bool
    ) -> Bool {
        shouldDisableIdleTimer(
            isAwake: isAwake,
            isConnected: isConnected,
            isBrewing: isBrewing,
            isPreheating: isPreheating,
            isLanServiceRunning: lanServiceActive
        )
    }

    public static func shouldDisableIdleTimer(
        keepScreenAwakeEnabled: Bool,
        isAwake: Bool,
        isConnected: Bool,
        isBrewing: Bool,
        isPreheating: Bool,
        isLanServiceRunning: Bool = false
    ) -> Bool {
        guard keepScreenAwakeEnabled else { return false }
        return shouldDisableIdleTimer(
            isAwake: isAwake,
            isConnected: isConnected,
            isBrewing: isBrewing,
            isPreheating: isPreheating,
            isLanServiceRunning: isLanServiceRunning
        )
    }
}
