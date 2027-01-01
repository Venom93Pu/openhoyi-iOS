import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession

/// Local encouragement tiers only. Never encodes a device LED or control command.
public enum BrewFeedbackLevel: String, CaseIterable, Equatable, Hashable, Sendable {
    case bravo
    case highFlow
    case lowFlow
}

public enum CompletionWeightSource: String, Equatable, Hashable, Sendable {
    case rawScale
    case beverage
}

public struct CompletionWeight: Equatable, Sendable {
    public let hundredthsGram: Int
    public let source: CompletionWeightSource

    public init(hundredthsGram: Int, source: CompletionWeightSource) {
        self.hundredthsGram = hundredthsGram
        self.source = source
    }
}

/// Deterministic 2-clip `[intro, voice]` filename mapping across all 14 bundled audio clips.
public enum BrewFeedbackClips {
    public static let resourceDirectory = "brew-feedback"

    public static func fileNames(level: BrewFeedbackLevel, variant: Int) -> [String] {
        precondition((0...3).contains(variant), "variant must be in 0...3")
        let stem: String
        let intro: String
        switch level {
        case .bravo:
            stem = "bravo"
            intro = "1.mp3"
        case .highFlow:
            stem = "perfect"
            intro = "2.mp3"
        case .lowFlow:
            stem = "wow"
            intro = "2.mp3"
        }
        return [intro, "en_\(stem)_\(variant + 1).m4a"]
    }

    public static func sequence(level: BrewFeedbackLevel, variant: Int) -> [String] {
        fileNames(level: level, variant: variant).map { "\(resourceDirectory)/\($0)" }
    }

    public static var allFileNames: Set<String> {
        var names = Set<String>()
        for level in BrewFeedbackLevel.allCases {
            for variant in 0...3 {
                names.formUnion(fileNames(level: level, variant: variant))
            }
        }
        return names
    }
}

/// Eligibility gate for local audio encouragement. Never grants shot permission or detects end.
public enum BrewFeedbackCompletion {
    public static func allowed(
        observedEnd: Bool,
        coffeeState: DeviceState,
        alarmBits: Int?,
        stopReason: StopReason?
    ) -> Bool {
        observedEnd
            && coffeeState == .ready
            && alarmBits == 0
            && (stopReason == nil
                || stopReason == .manual
                || stopReason == .targetWeight
                || stopReason == .stageComplete)
    }

    /// Natural bilingual display label for a `StopReason` (including `.stageComplete` -> `曲线阶段完成` / `Profile stages complete`).
    public static func stopReasonLabel(
        _ reason: StopReason,
        language: AppLanguage
    ) -> String {
        switch reason {
        case .targetWeight:
            return HoyiV010Strings.string("extraction_stop_target_weight_label", language: language)
        case .stageComplete:
            return HoyiV010Strings.string("extraction_stop_stage_complete", language: language)
        case .scaleUnavailable:
            return HoyiV010Strings.string("extraction_stop_scale_unavailable_label", language: language)
        case .tareUnconfirmed:
            return HoyiV010Strings.string("extraction_stop_tare_unconfirmed_label", language: language)
        case .startConditionsChanged:
            return HoyiV010Strings.string("extraction_stop_start_conditions_changed_label", language: language)
        case .manual:
            return HoyiV010Strings.string("extraction_stop_manual_label", language: language)
        }
    }

    /// Resolves a persisted wire stop-reason string (e.g. `"STAGE_COMPLETE"`) to its localized label.
    /// Returns `nil` when absent or unrecognized so callers never silently downgrade unknown values.
    public static func stopReasonLabel(
        rawReason: String?,
        language: AppLanguage
    ) -> String? {
        guard let rawReason else { return nil }
        let trimmed = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reason = StopReason(rawValue: trimmed) else { return nil }
        return stopReasonLabel(reason, language: language)
    }
}

/// Local display result; the flow heuristic is not a measurement of cup mass or device control.
public struct BrewFeedbackResult: Equatable, Sendable {
    public let shotId: String
    public let machineSeconds: Int
    public let preinfusionSeconds: Int
    public let earlyWaterTenthsMl: Int
    public let finalWaterTenthsMl: Int
    public let flowHeuristic: Double
    public let level: BrewFeedbackLevel
    public let completionWeight: CompletionWeight?
    public let endCupCount: Int?

    public init(
        shotId: String,
        machineSeconds: Int,
        preinfusionSeconds: Int,
        earlyWaterTenthsMl: Int,
        finalWaterTenthsMl: Int,
        flowHeuristic: Double,
        level: BrewFeedbackLevel,
        completionWeight: CompletionWeight? = nil,
        endCupCount: Int? = nil
    ) {
        self.shotId = shotId
        self.machineSeconds = machineSeconds
        self.preinfusionSeconds = preinfusionSeconds
        self.earlyWaterTenthsMl = earlyWaterTenthsMl
        self.finalWaterTenthsMl = finalWaterTenthsMl
        self.flowHeuristic = flowHeuristic
        self.level = level
        self.completionWeight = completionWeight
        self.endCupCount = endCupCount
    }
}

/// Pure, timer-free, BLE-free tracker mirroring upstream `BrewFeedbackTracker.kt`.
public struct BrewFeedbackTracker: Sendable {
    private struct Cup: Sendable {
        let id: String
        let slot: Int
        let preinfusionSeconds: Int
        var valid: Bool = true
        var lastAtMs: Int64?
        var lastSeconds: Int = 0
        var lastWater: Int = 0
        var maxActiveSeconds: Int = 0
        var earlyWater: Int?
        var endCupCount: Int?
    }

    private var cup: Cup?

    public init() {}

    public static func classify(flowHeuristic: Double) -> BrewFeedbackLevel {
        guard flowHeuristic.isFinite else { return .lowFlow }
        if flowHeuristic > 2.2 {
            return .highFlow
        } else if flowHeuristic <= 1.5 {
            return .lowFlow
        } else {
            return .bravo
        }
    }

    /// `slot` is the reported telemetry slot/phase (`1...8`), not the packed outbound start slot.
    public mutating func begin(shotId: String, slot: Int, preinfusionSeconds: Int) {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...8).contains(slot),
              (0...127).contains(preinfusionSeconds) else {
            cup = nil
            return
        }
        cup = Cup(id: shotId, slot: slot, preinfusionSeconds: preinfusionSeconds)
    }

    public mutating func observe(shotId: String, frame: ExtractionTelemetry, atElapsedMs: Int64) {
        guard var current = cup, current.id == shotId, current.valid else { return }
        if atElapsedMs < 0 { return }
        if let lastAt = current.lastAtMs, atElapsedMs <= lastAt { return }

        let invalidRange = frame.slotOrPhase != current.slot
            || !(0...65_535).contains(frame.elapsedSeconds)
            || !(0...65_535).contains(frame.totalWaterTenthsMl)
            || !(0...255).contains(frame.pressureTenthsBar)
            || !(0...255).contains(frame.flowTenthsMlPerSecond)
            || !(0...255).contains(frame.statusBits)
        let regressed = current.lastAtMs != nil
            && (frame.elapsedSeconds < current.lastSeconds || frame.totalWaterTenthsMl < current.lastWater)
        if invalidRange || regressed {
            current.valid = false
            cup = current
            return
        }

        // Preserve display-only phase fallback for valid packets lacking both valve flags.
        let active = (frame.statusBits & 96) == 0 || frame.valveOpen
        let freshProgress: Bool
        if let lastAt = current.lastAtMs, lastAt > 0, atElapsedMs - lastAt < 3_000 {
            freshProgress = frame.elapsedSeconds > current.lastSeconds || frame.totalWaterTenthsMl > current.lastWater
        } else {
            freshProgress = false
        }
        let manualThreshold = frame.slotOrPhase == 6 || frame.slotOrPhase == 7
        let physicalPhase = manualThreshold
            ? (frame.pressureTenthsBar > 0 || frame.flowTenthsMlPerSecond > 0)
            : (frame.pressureTenthsBar > 10 || frame.flowTenthsMlPerSecond > 8)
        let extracting = active && !frame.brewWait && (physicalPhase || freshProgress)

        if active {
            current.maxActiveSeconds = max(current.maxActiveSeconds, frame.elapsedSeconds)
            if extracting && frame.elapsedSeconds <= 10 {
                current.earlyWater = frame.totalWaterTenthsMl
            }
        }
        current.lastAtMs = atElapsedMs
        current.lastSeconds = frame.elapsedSeconds
        current.lastWater = frame.totalWaterTenthsMl
        cup = current
    }

    public mutating func observeEndCupCount(shotId: String, cupCount: Int, atMs: Int64, nowMs: Int64) {
        guard var current = cup, current.id == shotId else { return }
        if current.endCupCount == nil
            && (0...65_535).contains(cupCount)
            && TelemetryFreshness.isFresh(atMs: atMs, nowMs: nowMs) {
            current.endCupCount = cupCount
            cup = current
        }
    }

    public mutating func finish(
        shotId: String,
        observedEnd: Bool,
        completionWeight: CompletionWeight? = nil,
        allowShortBeanSettled: Bool = false
    ) -> BrewFeedbackResult? {
        guard let current = cup, current.id == shotId else { return nil }
        cup = nil
        guard observedEnd && current.valid else { return nil }

        guard let early = current.earlyWater else {
            guard allowShortBeanSettled, current.maxActiveSeconds > 0 else { return nil }
            let fallbackRate = (Double(current.lastWater) / 10.0) / Double(max(1, current.maxActiveSeconds))
            guard fallbackRate.isFinite else { return nil }
            return BrewFeedbackResult(
                shotId: current.id,
                machineSeconds: current.maxActiveSeconds,
                preinfusionSeconds: current.preinfusionSeconds,
                earlyWaterTenthsMl: 0,
                finalWaterTenthsMl: current.lastWater,
                flowHeuristic: fallbackRate,
                level: Self.classify(flowHeuristic: fallbackRate),
                completionWeight: completionWeight,
                endCupCount: current.endCupCount
            )
        }

        if (!allowShortBeanSettled && current.maxActiveSeconds <= 14) || current.lastWater < early {
            return nil
        }
        let denominator = max(1, current.maxActiveSeconds - current.preinfusionSeconds - 10)
        // Separate /10.0 conversions and subtraction match the original floating-point order.
        let rate = (Double(current.lastWater) / 10.0 - Double(early) / 10.0) / Double(denominator)
        guard rate.isFinite else { return nil }
        return BrewFeedbackResult(
            shotId: current.id,
            machineSeconds: current.maxActiveSeconds,
            preinfusionSeconds: current.preinfusionSeconds,
            earlyWaterTenthsMl: early,
            finalWaterTenthsMl: current.lastWater,
            flowHeuristic: rate,
            level: Self.classify(flowHeuristic: rate),
            completionWeight: completionWeight,
            endCupCount: current.endCupCount
        )
    }
}
