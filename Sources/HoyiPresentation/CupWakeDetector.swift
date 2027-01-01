import Foundation

/// Event emitted by `CupWakeDetector` when a settled cup placement is confirmed on the Bluetooth scale.
public enum CupWakeEvent: Equatable, Sendable {
    case none
    case cupPlaced(deltaGrams: Double)
}

/// Vibration-tolerant, slow-drift-tracking Bluetooth scale cup-placement detector for Bar Standby.
///
/// Behavior:
/// - Requires a `2_000 ms` settle window after `arm(atMs:)` plus 2 consecutive samples within `50` cg (`0.50g`)
///   before locking baseline `W0`.
/// - Smoothly tracks slow thermal/load-cell drift `< 30` cg/s (`0.30 g/s`) without false waking.
/// - Emits `.cupPlaced(deltaGrams:)` only when `>= 2` consecutive frames spanning `>= 300 ms` stay at
///   `W - W0 >= 1_000` cg (`+10.0g`) with inter-frame variation `<= 500` cg (`5.0g`).
/// - Rejects single-frame spikes, `< 10g` grinder/knock-box vibrations, and negative drops (cup removal / tare).
/// - Automatically re-settles and re-locks a lower baseline after cup removal so subsequent replacement wakes cleanly.
public struct CupWakeDetector: Equatable, Sendable {
    public static let settleDelayMs: Int64 = 2_000
    public static let baselineStabilityToleranceHundredthsGram: Int = 50 // 0.50 g
    public static let maxBaselinePairGapMs: Int64 = 1_500
    public static let baselinePreWindowSlackMs: Int64 = 500
    public static let maxSlowDriftHundredthsGramPerSec: Double = 30.0 // 0.30 g/s
    public static let maxSlowDriftBaselineDeltaHundredthsGram: Int = 100 // 1.00 g max single-step drift from W0
    public static let wakeDeltaThresholdHundredthsGram: Int = 1_000 // +10.0 g
    public static let wakeSustainSpanMs: Int64 = 300
    public static let wakeMaxInterFrameDeltaHundredthsGram: Int = 500 // 5.0 g
    public static let cupRemovalDropThresholdHundredthsGram: Int = -500 // -5.0 g

    public private(set) var isArmed: Bool = false
    public private(set) var lockedBaselineHundredthsGram: Int?

    private var settleStartMs: Int64 = 0
    private var baselineUpdatedAtMs: Int64 = 0
    private var lastSampleAtMs: Int64?
    private var lastSampleWeightHundredthsGram: Int?

    private var wakeCandidateStartMs: Int64?
    private var wakeCandidateFrameCount: Int = 0
    private var wakeCandidateLastWeightHundredthsGram: Int?

    private var lowerDropStartMs: Int64?
    private var lowerDropLastWeightHundredthsGram: Int?

    public init() {}

    public mutating func arm(atMs: Int64) {
        isArmed = true
        settleStartMs = atMs
        baselineUpdatedAtMs = atMs
        lockedBaselineHundredthsGram = nil
        lastSampleAtMs = nil
        lastSampleWeightHundredthsGram = nil
        clearWakeCandidate()
        clearLowerDropCandidate()
    }

    public mutating func disarm() {
        isArmed = false
        settleStartMs = 0
        baselineUpdatedAtMs = 0
        lockedBaselineHundredthsGram = nil
        lastSampleAtMs = nil
        lastSampleWeightHundredthsGram = nil
        clearWakeCandidate()
        clearLowerDropCandidate()
    }

    public mutating func observeScaleSample(weightHundredthsGram: Int, atMs: Int64) -> CupWakeEvent {
        guard isArmed else { return .none }

        // Handle non-monotonic timestamp jump by re-arming cleanly.
        if let prevMs = lastSampleAtMs, atMs < prevMs {
            arm(atMs: atMs)
            lastSampleAtMs = atMs
            lastSampleWeightHundredthsGram = weightHundredthsGram
            return .none
        }

        let prevMs = lastSampleAtMs
        let prevWeight = lastSampleWeightHundredthsGram

        defer {
            lastSampleAtMs = atMs
            lastSampleWeightHundredthsGram = weightHundredthsGram
        }

        // Phase 1: Wait for 2_000 ms settle window + 2 consecutive samples within 50 cg (0.5g) to lock W0.
        guard let baseline = lockedBaselineHundredthsGram else {
            let settleCompleteAt = settleStartMs + Self.settleDelayMs
            if atMs >= settleCompleteAt,
               let prevMs,
               let prevWeight,
               prevMs >= settleCompleteAt - Self.baselinePreWindowSlackMs,
               (atMs - prevMs) <= Self.maxBaselinePairGapMs,
               abs(weightHundredthsGram - prevWeight) <= Self.baselineStabilityToleranceHundredthsGram {
                lockedBaselineHundredthsGram = weightHundredthsGram
                baselineUpdatedAtMs = atMs
            }
            return .none
        }

        // Phase 2: Baseline W0 is locked.
        let delta = weightHundredthsGram - baseline

        // Branch A: Positive load meeting >= +10.0g wake threshold.
        if delta >= Self.wakeDeltaThresholdHundredthsGram {
            clearLowerDropCandidate()

            if let candidateStart = wakeCandidateStartMs,
               let candidateLastWeight = wakeCandidateLastWeightHundredthsGram {
                if abs(weightHundredthsGram - candidateLastWeight) <= Self.wakeMaxInterFrameDeltaHundredthsGram {
                    wakeCandidateFrameCount += 1
                    wakeCandidateLastWeightHundredthsGram = weightHundredthsGram
                    if wakeCandidateFrameCount >= 2 && (atMs - candidateStart) >= Self.wakeSustainSpanMs {
                        let deltaGrams = Double(delta) / 100.0
                        // Latch new baseline at resting cup weight so steady post-wake frames never double-fire.
                        lockedBaselineHundredthsGram = weightHundredthsGram
                        baselineUpdatedAtMs = atMs
                        clearWakeCandidate()
                        return .cupPlaced(deltaGrams: deltaGrams)
                    }
                } else {
                    // Cup is still bouncing onto the scale; restart settled timing from this frame.
                    wakeCandidateStartMs = atMs
                    wakeCandidateFrameCount = 1
                    wakeCandidateLastWeightHundredthsGram = weightHundredthsGram
                }
            } else {
                wakeCandidateStartMs = atMs
                wakeCandidateFrameCount = 1
                wakeCandidateLastWeightHundredthsGram = weightHundredthsGram
            }
            return .none
        }

        // Branch B: Below +10.0g threshold -> immediately discard any transient spike candidate.
        clearWakeCandidate()

        // Negative drop (cup removed or tared): require 2 consecutive settled lower frames before re-settling
        // so single-frame negative glitches do not unlock the baseline.
        if delta <= Self.cupRemovalDropThresholdHundredthsGram {
            if let dropStart = lowerDropStartMs,
               let dropLastWeight = lowerDropLastWeightHundredthsGram,
               abs(weightHundredthsGram - dropLastWeight) <= Self.wakeMaxInterFrameDeltaHundredthsGram {
                lockedBaselineHundredthsGram = nil
                settleStartMs = dropStart
                clearLowerDropCandidate()
            } else {
                lowerDropStartMs = atMs
                lowerDropLastWeightHundredthsGram = weightHundredthsGram
            }
            return .none
        }

        clearLowerDropCandidate()

        // Slow drift tracking (< 30 cg/s = 0.30 g/s) smoothly updates baseline without false waking
        // and without letting sustained < 10g grinder vibrations hijack W0.
        if let prevMs, let prevWeight {
            let dtMs = atMs - prevMs
            let dtBaselineMs = atMs - baselineUpdatedAtMs
            if dtMs > 0, dtBaselineMs > 0, abs(delta) <= Self.maxSlowDriftBaselineDeltaHundredthsGram {
                let stepRateCgPerSec = Double(abs(weightHundredthsGram - prevWeight)) / (Double(dtMs) / 1_000.0)
                let baselineRateCgPerSec = Double(abs(delta)) / (Double(dtBaselineMs) / 1_000.0)
                if stepRateCgPerSec < Self.maxSlowDriftHundredthsGramPerSec
                    && baselineRateCgPerSec < Self.maxSlowDriftHundredthsGramPerSec {
                    lockedBaselineHundredthsGram = weightHundredthsGram
                    baselineUpdatedAtMs = atMs
                }
            }
        }

        return .none
    }

    private mutating func clearWakeCandidate() {
        wakeCandidateStartMs = nil
        wakeCandidateFrameCount = 0
        wakeCandidateLastWeightHundredthsGram = nil
    }

    private mutating func clearLowerDropCandidate() {
        lowerDropStartMs = nil
        lowerDropLastWeightHundredthsGram = nil
    }
}
