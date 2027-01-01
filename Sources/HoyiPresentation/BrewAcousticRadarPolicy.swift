import Foundation
import HoyiData

/// Discrete non-intrusive acoustic/haptic cue emitted by `BrewAcousticRadarEngine`.
public enum BrewAcousticCue: String, Equatable, Hashable, Sendable {
    case firstDrop
    case stageSwitch
    case channelingWarning
    case finalCountdown3g
    case finalCountdown2g
    case finalCountdown1g
    case shotComplete
}

/// Shot execution family used to gate acoustic radar eligibility.
/// Multi-stage `.pourOverSequence` shots are explicitly skipped to prevent false warnings during pour pauses.
public enum BrewRadarShotKind: Equatable, Sendable {
    case singleCurve
    case advancedHotSwitch
    case passiveLever
    case pourOverSequence
}

/// Pure-Swift read-only espresso acoustic & haptic radar state machine.
///
/// Strictly passive observer: never mutates telemetry, never issues BLE commands, and never stops extraction.
public struct BrewAcousticRadarEngine: Equatable, Sendable {
    public static let firstDropImmediateHundredthsGram: Int = 50 // 0.50 g
    public static let firstDropSustainedHundredthsGram: Int = 30 // 0.30 g
    public static let firstDropMinScaleFlowHundredthsGPerSec: Int = 10 // > 0.10 g/s
    public static let countdown3gHundredthsGram: Int = 300
    public static let countdown2gHundredthsGram: Int = 200
    public static let countdown1gHundredthsGram: Int = 100

    public static let postFirstDropGraceMs: Int64 = 3_000
    public static let noFirstDropElapsedGateMs: Int64 = 8_000
    public static let ghostDeviationThresholdRatio: Double = 0.35
    public static let ghostDeviationSustainMs: Int64 = 1_500
    public static let ghostMinReferenceFlow: Double = 0.2

    public static let resistanceMinPressureTenthsBar: Int = 15 // >= 1.5 bar
    public static let resistanceMinFlowTenthsMlPerSec: Int = 3 // >= 0.3 mL/s
    public static let resistanceDropThresholdRatio: Double = 0.40
    public static let resistanceWindowMs: Int64 = 1_500
    public static let stageSwitchSuppressionMs: Int64 = 2_500
    public static let warningCooldownMs: Int64 = 5_000
    public static let maxWarningsPerShot: Int = 2

    private struct ResistancePoint: Equatable, Sendable {
        let timestampMs: Int64
        let resistance: Double
    }

    private var isShotActive: Bool = false
    private var shotKind: BrewRadarShotKind = .singleCurve
    private var targetWeightHundredthsGram: Int?
    private var ghostTrack: GhostShotTrack?
    private var startedAtMs: Int64 = 0
    private var lastObservedMode: BrewAcousticRadarMode = .keyEvents

    private var firstDropDetected: Bool = false
    private var firstDropElapsedMs: Int64?
    private var consecutiveLowFirstDropFrames: Int = 0

    private var lastStageIndex: Int = 0
    private var firedCountdown3g: Bool = false
    private var firedCountdown2g: Bool = false
    private var firedCountdown1g: Bool = false

    private var resistanceSuppressedUntilMs: Int64?
    private var resistanceWindow: [ResistancePoint] = []
    private var ghostDeviationStartMs: Int64?

    private var warningsEmittedCount: Int = 0
    private var lastWarningAtMs: Int64?

    public init() {}

    public mutating func beginShot(
        kind: BrewRadarShotKind,
        targetWeightHundredthsGram: Int?,
        ghostTrack: GhostShotTrack?,
        startedAtMs: Int64
    ) {
        self.isShotActive = true
        self.shotKind = kind
        self.targetWeightHundredthsGram = (targetWeightHundredthsGram ?? 0) > 0 ? targetWeightHundredthsGram : nil
        self.ghostTrack = ghostTrack
        self.startedAtMs = startedAtMs
        self.lastObservedMode = .keyEvents

        self.firstDropDetected = false
        self.firstDropElapsedMs = nil
        self.consecutiveLowFirstDropFrames = 0

        self.lastStageIndex = 0
        self.firedCountdown3g = false
        self.firedCountdown2g = false
        self.firedCountdown1g = false

        self.resistanceSuppressedUntilMs = nil
        self.resistanceWindow.removeAll(keepingCapacity: true)
        self.ghostDeviationStartMs = nil

        self.warningsEmittedCount = 0
        self.lastWarningAtMs = nil
    }

    /// Records a hot-switch stage transition, suppressing resistance channeling alerts for `2_500 ms`
    /// and clearing the resistance window so programmed pressure tapers (e.g. 9 → 6 bar) never false-alarm.
    public mutating func noteStageSwitch(
        stageIndex: Int,
        nowMs: Int64,
        mode: BrewAcousticRadarMode? = nil
    ) -> [BrewAcousticCue] {
        guard isShotActive, shotKind != .pourOverSequence else {
            return []
        }
        applyResistanceSuppression(nowMs: nowMs)
        let effectiveMode = mode ?? lastObservedMode
        if let mode {
            lastObservedMode = mode
        }
        guard stageIndex > 0, stageIndex != lastStageIndex else {
            return []
        }
        lastStageIndex = stageIndex
        guard effectiveMode != .off else {
            return []
        }
        return [.stageSwitch]
    }

    /// Records an intentional target pressure reduction, arming the same `2_500 ms` resistance
    /// suppression window and resetting baseline resistance.
    public mutating func notePressureTargetReduced(nowMs: Int64) {
        guard isShotActive, shotKind != .pourOverSequence else { return }
        applyResistanceSuppression(nowMs: nowMs)
    }

    public mutating func observeSample(
        mode: BrewAcousticRadarMode,
        elapsedMs: Int64,
        nowMs: Int64,
        pressureTenthsBar: Int,
        waterFlowTenthsMlPerSec: Int,
        scaleFlowHundredthsGPerSec: Int?,
        beverageWeightHundredthsGram: Int?,
        scaleConnected: Bool
    ) -> [BrewAcousticCue] {
        guard isShotActive, shotKind != .pourOverSequence else {
            return []
        }
        lastObservedMode = mode
        var cues: [BrewAcousticCue] = []

        // 1. First drop detection (always tracked internally so mid-shot unmute never replays stale cues).
        if !firstDropDetected, let weight = beverageWeightHundredthsGram {
            if weight >= Self.firstDropImmediateHundredthsGram {
                firstDropDetected = true
                firstDropElapsedMs = elapsedMs
                consecutiveLowFirstDropFrames = 0
                if mode != .off {
                    cues.append(.firstDrop)
                }
            } else if weight >= Self.firstDropSustainedHundredthsGram,
                      let scaleFlow = scaleFlowHundredthsGPerSec,
                      scaleFlow > Self.firstDropMinScaleFlowHundredthsGPerSec {
                consecutiveLowFirstDropFrames += 1
                if consecutiveLowFirstDropFrames >= 2 {
                    firstDropDetected = true
                    firstDropElapsedMs = elapsedMs
                    consecutiveLowFirstDropFrames = 0
                    if mode != .off {
                        cues.append(.firstDrop)
                    }
                }
            } else {
                consecutiveLowFirstDropFrames = 0
            }
        }

        // 2. Final 3g / 2g / 1g countdown (once per threshold).
        if let target = targetWeightHundredthsGram,
           let weight = beverageWeightHundredthsGram,
           weight > 0 {
            let remaining = target - weight
            if remaining > 0 {
                if remaining <= Self.countdown1gHundredthsGram && !firedCountdown1g {
                    firedCountdown3g = true
                    firedCountdown2g = true
                    firedCountdown1g = true
                    if mode != .off {
                        cues.append(.finalCountdown1g)
                    }
                } else if remaining <= Self.countdown2gHundredthsGram && !firedCountdown2g {
                    firedCountdown3g = true
                    firedCountdown2g = true
                    if mode != .off {
                        cues.append(.finalCountdown2g)
                    }
                } else if remaining <= Self.countdown3gHundredthsGram && !firedCountdown3g {
                    firedCountdown3g = true
                    if mode != .off {
                        cues.append(.finalCountdown3g)
                    }
                }
            }
        }

        // 3. `.full` mode warnings: independent linear resistance drop + Ghost flow deviation.
        let isSuppressed = resistanceSuppressedUntilMs.map { nowMs < $0 } ?? false
        if isSuppressed {
            resistanceWindow.removeAll(keepingCapacity: true)
            ghostDeviationStartMs = nil
            return cues
        }

        let resistanceTriggered = evaluateLinearResistanceDrop(
            elapsedMs: elapsedMs,
            nowMs: nowMs,
            pressureTenthsBar: pressureTenthsBar,
            waterFlowTenthsMlPerSec: waterFlowTenthsMlPerSec
        )

        let ghostTriggered = evaluateGhostDeviation(
            elapsedMs: elapsedMs,
            nowMs: nowMs,
            waterFlowTenthsMlPerSec: waterFlowTenthsMlPerSec,
            scaleFlowHundredthsGPerSec: scaleFlowHundredthsGPerSec,
            scaleConnected: scaleConnected
        )

        if mode == .full && (resistanceTriggered || ghostTriggered) {
            let cooldownReady = lastWarningAtMs.map { (nowMs - $0) >= Self.warningCooldownMs } ?? true
            if warningsEmittedCount < Self.maxWarningsPerShot && cooldownReady {
                cues.append(.channelingWarning)
                warningsEmittedCount += 1
                lastWarningAtMs = nowMs
                resistanceWindow.removeAll(keepingCapacity: true)
                ghostDeviationStartMs = nil
            }
        }

        return cues
    }

    public mutating func finishShot(
        mode: BrewAcousticRadarMode,
        completedNaturally: Bool,
        voiceEncouragementEnabled: Bool
    ) -> [BrewAcousticCue] {
        guard isShotActive else { return [] }
        let kind = shotKind
        isShotActive = false
        guard kind != .pourOverSequence else { return [] }
        guard mode != .off else { return [] }
        guard completedNaturally && !voiceEncouragementEnabled else { return [] }
        return [.shotComplete]
    }

    // MARK: - Private Detectors

    private mutating func applyResistanceSuppression(nowMs: Int64) {
        let nextUntil = nowMs + Self.stageSwitchSuppressionMs
        if let existing = resistanceSuppressedUntilMs {
            resistanceSuppressedUntilMs = max(existing, nextUntil)
        } else {
            resistanceSuppressedUntilMs = nextUntil
        }
        resistanceWindow.removeAll(keepingCapacity: true)
        ghostDeviationStartMs = nil
    }

    /// Independent linear puck resistance `R = P / Q_in` (`P >= 1.5 bar && Q_in >= 0.3 mL/s`),
    /// matching `ShotPhysicsDiagnostics` and working even with zero Ghost track and zero Bluetooth scale.
    private mutating func evaluateLinearResistanceDrop(
        elapsedMs: Int64,
        nowMs: Int64,
        pressureTenthsBar: Int,
        waterFlowTenthsMlPerSec: Int
    ) -> Bool {
        let pastTimeGate = (firstDropElapsedMs.map { elapsedMs >= $0 + Self.postFirstDropGraceMs } ?? false)
            || elapsedMs >= Self.noFirstDropElapsedGateMs
        guard pastTimeGate else {
            resistanceWindow.removeAll(keepingCapacity: true)
            return false
        }

        let windowCutoff = nowMs - Self.resistanceWindowMs
        if let firstValid = resistanceWindow.firstIndex(where: { $0.timestampMs >= windowCutoff }), firstValid > 0 {
            resistanceWindow.removeFirst(firstValid)
        } else if resistanceWindow.last.map({ $0.timestampMs < windowCutoff }) == true {
            resistanceWindow.removeAll(keepingCapacity: true)
        }

        guard pressureTenthsBar >= Self.resistanceMinPressureTenthsBar,
              waterFlowTenthsMlPerSec >= Self.resistanceMinFlowTenthsMlPerSec else {
            return false
        }

        let pressureBar = Double(pressureTenthsBar) / 10.0
        let flowMlPerSec = Double(waterFlowTenthsMlPerSec) / 10.0
        let resistance = min(pressureBar / flowMlPerSec, ShotPhysicsDiagnostics.maxPuckResistanceBarPerMlS)
        guard resistance.isFinite, resistance > 0 else { return false }

        let peakResistance = resistanceWindow.map(\.resistance).max()
        resistanceWindow.append(ResistancePoint(timestampMs: nowMs, resistance: resistance))

        guard let peak = peakResistance, peak > 0 else { return false }
        let dropRatio = (peak - resistance) / peak
        return dropRatio > Self.resistanceDropThresholdRatio
    }

    /// Ghost reference flow comparison (`> 35%` relative deviation sustained `>= 1_500 ms`).
    /// Prefers cup flow (`scaleFlow`) when scale is connected and Ghost includes `.flow` (past firstDrop + 3s),
    /// else falls back to `0x80` `waterFlow` (past firstDrop + 3s, or elapsed >= 8s when no scale is connected).
    private mutating func evaluateGhostDeviation(
        elapsedMs: Int64,
        nowMs: Int64,
        waterFlowTenthsMlPerSec: Int,
        scaleFlowHundredthsGPerSec: Int?,
        scaleConnected: Bool
    ) -> Bool {
        guard let ghost = ghostTrack else {
            ghostDeviationStartMs = nil
            return false
        }

        let pastFirstDropGate = firstDropElapsedMs.map { elapsedMs >= $0 + Self.postFirstDropGraceMs } ?? false
        let referenceValue: Double?
        let liveValue: Double?

        let ghostFlowSegments = ghost.segments(for: .flow)
        if scaleConnected,
           let scaleFlow = scaleFlowHundredthsGPerSec,
           !ghostFlowSegments.isEmpty {
            guard pastFirstDropGate else {
                ghostDeviationStartMs = nil
                return false
            }
            referenceValue = Self.interpolate(segments: ghostFlowSegments, atElapsedMs: elapsedMs)
            liveValue = Double(scaleFlow) / 100.0
        } else {
            let pastWaterFlowGate = pastFirstDropGate || (!scaleConnected && elapsedMs >= Self.noFirstDropElapsedGateMs)
            let ghostWaterFlowSegments = ghost.segments(for: .waterFlow)
            if pastWaterFlowGate && !ghostWaterFlowSegments.isEmpty {
                referenceValue = Self.interpolate(segments: ghostWaterFlowSegments, atElapsedMs: elapsedMs)
                liveValue = Double(waterFlowTenthsMlPerSec) / 10.0
            } else {
                referenceValue = nil
                liveValue = nil
            }
        }

        guard let ref = referenceValue,
              let live = liveValue,
              ref.isFinite,
              live.isFinite,
              ref >= Self.ghostMinReferenceFlow else {
            ghostDeviationStartMs = nil
            return false
        }

        let relativeDeviation = abs(live - ref) / ref
        if relativeDeviation > Self.ghostDeviationThresholdRatio {
            if ghostDeviationStartMs == nil {
                ghostDeviationStartMs = nowMs
            }
            if let startMs = ghostDeviationStartMs, (nowMs - startMs) >= Self.ghostDeviationSustainMs {
                return true
            }
        } else {
            ghostDeviationStartMs = nil
        }
        return false
    }

    private static func interpolate(segments: [[ChartValue]], atElapsedMs elapsedMs: Int64) -> Double? {
        for segment in segments where !segment.isEmpty {
            guard let first = segment.first, let last = segment.last else { continue }
            guard elapsedMs >= first.elapsedMs, elapsedMs <= last.elapsedMs else { continue }
            if segment.count == 1 {
                return first.value
            }
            for idx in 1..<segment.count {
                let left = segment[idx - 1]
                let right = segment[idx]
                if elapsedMs >= left.elapsedMs && elapsedMs <= right.elapsedMs {
                    let span = right.elapsedMs - left.elapsedMs
                    if span <= 0 {
                        return right.value
                    }
                    let ratio = Double(elapsedMs - left.elapsedMs) / Double(span)
                    return left.value + (right.value - left.value) * ratio
                }
            }
        }
        return nil
    }
}
