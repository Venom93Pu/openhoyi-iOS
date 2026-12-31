import Foundation
import HoyiProtocol

/// Observes machine-initiated extraction without ever issuing a device command.
/// Starts after two consecutive fresh advancing `valveOpen` frames, commits at `>= minimumShotSeconds`
/// (default 12s, filtering short brew-head purges), and ends after `> 2800ms` of idle telemetry.
public final class PassiveShotDetector {
    /// Short brew-head flushes typically last < 10s; passive cups commit only at >= 12s.
    public static let minManualCupSeconds: Int = 12
    /// Firmware 1.1.4–1.1.6: `0x80` `slotOrPhase == 9` is right-lever auto recipe.
    public static let rightLeverAutoSlot: Int = 9
    private static let manualLeverSlots: Set<Int> = [6, 7]

    public enum Kind: String, Equatable, Hashable, Sendable {
        case manual = "MANUAL"
        case rightLeverAuto = "RIGHT_LEVER_AUTO"
    }

    public struct TimedFrame: Equatable, Sendable {
        public let frame: ExtractionTelemetry
        public let atMs: Int64

        public init(frame: ExtractionTelemetry, atMs: Int64) {
            self.frame = frame
            self.atMs = atMs
        }
    }

    public enum Event: Equatable, Sendable {
        case started(first: TimedFrame, second: TimedFrame, kind: Kind)
        case committed
        case point(TimedFrame)
        case ended
        case interrupted
    }

    private let minimumShotSeconds: Int

    private var candidate: TimedFrame?
    private var lastActiveAtMs: Int64?
    private var lastObservedAtMs: Int64?
    private var firstElapsedSeconds: Int = 0
    private var frozenZeroEligible: Bool = false
    private var continuousZeroSinceMs: Int64?
    private var committed: Bool = false

    public private(set) var active: Bool = false
    public private(set) var kind: Kind?
    public var isCommitted: Bool { committed }

    public init() {
        self.minimumShotSeconds = Self.minManualCupSeconds
    }

    public init(minimumShotSeconds: Int) throws {
        guard minimumShotSeconds > 0 else {
            throw SessionError.invalidArgument("minimumShotSeconds must be positive")
        }
        self.minimumShotSeconds = minimumShotSeconds
    }

    public func observe(_ frame: HoyiMessage, atMs: Int64, appShotInProgress: Bool) -> [Event] {
        guard atMs >= 0 else { return [] }
        if let lastObservedAtMs, atMs <= lastObservedAtMs { return [] }
        lastObservedAtMs = atMs

        if appShotInProgress {
            if !active { candidate = nil }
            continuousZeroSinceMs = nil
            return []
        }

        switch frame {
        case .extraction(let extraction):
            let timed = TimedFrame(frame: extraction, atMs: atMs)
            if active {
                let previousActiveAtMs = lastActiveAtMs
                if extraction.valveOpen {
                    lastActiveAtMs = atMs
                    if kind == .rightLeverAuto && Self.manualLeverSlots.contains(extraction.slotOrPhase) {
                        kind = .manual
                    }
                }
                var events: [Event] = [.point(timed)]
                if !committed && qualifiesForCup(timed: timed, previousActiveAtMs: previousActiveAtMs) {
                    committed = true
                    events.append(.committed)
                }
                return events
            }
            guard extraction.valveOpen && !extraction.brewWait else {
                candidate = nil
                return []
            }
            let previous = candidate
            candidate = timed
            guard let previous,
                  TelemetryFreshness.isFresh(atMs: previous.atMs, nowMs: atMs),
                  extraction.elapsedSeconds >= previous.frame.elapsedSeconds,
                  extraction.totalWaterTenthsMl >= previous.frame.totalWaterTenthsMl,
                  !(extraction.elapsedSeconds == previous.frame.elapsedSeconds
                      && extraction.totalWaterTenthsMl == previous.frame.totalWaterTenthsMl) else {
                return []
            }
            let detectedKind: Kind = (
                previous.frame.slotOrPhase == Self.rightLeverAutoSlot
                    && extraction.slotOrPhase == Self.rightLeverAutoSlot
            ) ? .rightLeverAuto : .manual

            active = true
            kind = detectedKind
            candidate = nil
            lastActiveAtMs = atMs
            firstElapsedSeconds = previous.frame.elapsedSeconds
            frozenZeroEligible = (firstElapsedSeconds == 0)
            continuousZeroSinceMs = frozenZeroEligible ? previous.atMs : nil
            committed = false
            var events: [Event] = [.started(first: previous, second: timed, kind: detectedKind)]
            if qualifiesForCup(timed: timed, previousActiveAtMs: previous.atMs) {
                committed = true
                events.append(.committed)
            }
            return events

        case .idle:
            candidate = nil
            continuousZeroSinceMs = nil
            if active, let lastActiveAtMs, atMs > lastActiveAtMs, (atMs - lastActiveAtMs) > 2_800 {
                reset()
                return [.ended]
            }
            return []

        case .settings, .sleepPart:
            return []
        }
    }

    public func disconnected() -> Event? {
        lastObservedAtMs = nil
        candidate = nil
        lastActiveAtMs = nil
        guard active else {
            reset()
            return nil
        }
        reset()
        return .interrupted
    }

    private func qualifiesForCup(timed: TimedFrame, previousActiveAtMs: Int64?) -> Bool {
        let frame = timed.frame
        let atMs = timed.atMs
        guard frame.valveOpen && !frame.brewWait else {
            continuousZeroSinceMs = nil
            return false
        }
        if frame.elapsedSeconds != 0 {
            frozenZeroEligible = false
        }
        if (frame.elapsedSeconds - firstElapsedSeconds) >= minimumShotSeconds {
            return true
        }
        guard frozenZeroEligible else { return false }
        if continuousZeroSinceMs == nil || !TelemetryFreshness.isFresh(atMs: previousActiveAtMs, nowMs: atMs) {
            continuousZeroSinceMs = atMs
        }
        return (atMs - (continuousZeroSinceMs ?? atMs)) >= Int64(minimumShotSeconds) * 1_000
    }

    private func reset() {
        active = false
        kind = nil
        firstElapsedSeconds = 0
        frozenZeroEligible = false
        continuousZeroSinceMs = nil
        committed = false
        lastActiveAtMs = nil
    }
}

/// Automatic scale tare & cup-placement re-tare coordinator for passively observed machine-lever shots.
public final class PassiveScaleTareController {
    public enum Action: String, Equatable, Hashable, Sendable {
        case none = "NONE"
        case tare = "TARE"
        case cupPlacementRetare = "CUP_PLACEMENT_RETARE"
    }

    /// Display/recording evidence only: never grants target-weight stop or machine write authority.
    public struct ConfirmedBaseline: Equatable, Hashable, Sendable {
        public let shotId: String
        public let baselineHundredthsGram: Int
        public let confirmedAtMs: Int64
        public let generation: Int
        public let softwareTare: Bool

        public init(
            shotId: String,
            baselineHundredthsGram: Int,
            confirmedAtMs: Int64,
            generation: Int = 1,
            softwareTare: Bool = false
        ) {
            self.shotId = shotId
            self.baselineHundredthsGram = baselineHundredthsGram
            self.confirmedAtMs = confirmedAtMs
            self.generation = generation
            self.softwareTare = softwareTare
        }
    }

    private let maxSampleAgeMs: Int64
    private let tareDelayMs: Int64
    private let initialTareWindowMs: Int64
    private let postTareZeroWindowMs: Int64
    private let cupPlacementWindowMs: Int64
    private let cupStepThresholdHundredthsGram: Int
    private let preJumpMaxNetHundredthsGram: Int
    private let cupJumpMaxDurationMs: Int64
    private let cupSettleDurationMs: Int64
    private let cupSettleToleranceHundredthsGram: Int
    private let cupSettleTimeoutMs: Int64

    public private(set) var active: Bool = false
    public private(set) var shotId: String?
    public private(set) var scaleDisarmed: Bool = false
    public private(set) var tareRequested: Bool = false
    public private(set) var tareDispatchSucceeded: Bool = false
    public private(set) var cupPlacementRetareUsed: Bool = false
    public private(set) var cupPlacementPending: Bool = false
    public private(set) var retareFailed: Bool = false
    public private(set) var confirmedBaseline: ConfirmedBaseline?

    public var reTaringForCupPlacement: Bool {
        active && !scaleDisarmed && (cupPlacementPending || (cupPlacementRetareUsed && confirmedBaseline == nil && !retareFailed))
    }

    /// Display/recording only: returns confirmed net beverage weight (`>= 0`, hundredths of a gram)
    /// above the passive shot's confirmed tare baseline. Never grants target-weight stop or write authority.
    public func confirmedBeverageHundredthsGram(
        for observation: ScaleObservation?,
        scaleReady: Bool,
        nowMs: Int64
    ) -> Int? {
        guard active,
              !scaleDisarmed,
              scaleReady,
              let baseline = confirmedBaseline,
              let observation,
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: observation.hundredthsGram,
                  atMs: observation.receivedAtMs,
                  nowMs: nowMs,
                  maxAgeMs: maxSampleAgeMs
              ),
              observation.receivedAtMs >= baseline.confirmedAtMs else {
            return nil
        }
        return max(0, observation.hundredthsGram - baseline.baselineHundredthsGram)
    }

    private var startedAtMs: Int64 = 0
    private var armedScaleEpoch: UInt64 = 0
    private var tareRequestedAtMs: Int64?
    private var tareRequestedSampleSerial: UInt64?
    private var baselineGeneration: Int = 0
    private var suspendedBaseline: ConfirmedBaseline?

    private var lastNearZeroRawHundredthsGram: Int?
    private var lastNearZeroAtMs: Int64?
    private var sustainedLiquidAccumulated: Bool = false

    private var cupDetectedAtMs: Int64?
    private var settleAnchorHundredthsGram: Int?
    private var settleStableSinceMs: Int64?

    public init(
        maxSampleAgeMs: Int64 = 1_500,
        tareDelayMs: Int64 = 0,
        initialTareWindowMs: Int64 = 2_000,
        postTareZeroWindowMs: Int64 = 5_000,
        cupPlacementWindowMs: Int64 = 6_000,
        cupStepThresholdHundredthsGram: Int = 3_000,
        preJumpMaxNetHundredthsGram: Int = 500,
        cupJumpMaxDurationMs: Int64 = 1_200,
        cupSettleDurationMs: Int64 = 300,
        cupSettleToleranceHundredthsGram: Int = 100,
        cupSettleTimeoutMs: Int64 = 1_500
    ) {
        self.maxSampleAgeMs = maxSampleAgeMs
        self.tareDelayMs = tareDelayMs
        self.initialTareWindowMs = initialTareWindowMs
        self.postTareZeroWindowMs = postTareZeroWindowMs
        self.cupPlacementWindowMs = cupPlacementWindowMs
        self.cupStepThresholdHundredthsGram = cupStepThresholdHundredthsGram
        self.preJumpMaxNetHundredthsGram = preJumpMaxNetHundredthsGram
        self.cupJumpMaxDurationMs = cupJumpMaxDurationMs
        self.cupSettleDurationMs = cupSettleDurationMs
        self.cupSettleToleranceHundredthsGram = cupSettleToleranceHundredthsGram
        self.cupSettleTimeoutMs = cupSettleTimeoutMs
    }

    public func begin(
        id: String,
        startedAtMs: Int64,
        initialElapsedSeconds: Int = 0,
        scaleReadyAtStart: Bool = true,
        initialScaleEpoch: UInt64 = 0
    ) throws {
        reset()
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, startedAtMs >= 0 else {
            throw SessionError.invalidArgument("Invalid passive tare shot id or start timestamp")
        }
        self.active = true
        self.shotId = id
        self.startedAtMs = startedAtMs
        self.armedScaleEpoch = initialScaleEpoch
        self.scaleDisarmed = !scaleReadyAtStart || initialElapsedSeconds > 2
    }

    public func onScaleDisconnected() {
        guard active else { return }
        scaleDisarmed = true
        clearCupPlacementPending()
        suspendedBaseline = nil
        confirmedBaseline = nil
    }

    public func onTareResult(succeeded: Bool, atMs: Int64) {
        guard active, tareRequested else { return }
        if succeeded {
            tareDispatchSucceeded = true
            if tareRequestedAtMs == nil || atMs < tareRequestedAtMs! {
                tareRequestedAtMs = atMs
            }
        } else if cupPlacementRetareUsed {
            retareFailed = true
        }
    }

    public func evaluate(
        nowMs: Int64,
        scaleReady: Bool,
        scaleCanTare: Bool,
        reading: WeightReading?,
        scaleEpoch: UInt64? = nil,
        sampleSerial: UInt64? = nil,
        tareBusy: Bool = false,
        scaleCanSoftwareTare: Bool = false
    ) -> Action {
        let effectiveEpoch = scaleEpoch ?? armedScaleEpoch
        guard active, !scaleDisarmed else { return .none }
        if !scaleReady || effectiveEpoch != armedScaleEpoch {
            scaleDisarmed = true
            clearCupPlacementPending()
            suspendedBaseline = nil
            confirmedBaseline = nil
            return .none
        }

        let elapsedWallMs = nowMs - startedAtMs
        if cupPlacementRetareUsed,
           confirmedBaseline == nil,
           let tareAtCheck = tareRequestedAtMs,
           (nowMs - tareAtCheck) > postTareZeroWindowMs {
            retareFailed = true
        }
        if cupPlacementPending,
           (cupDetectedAtMs.map({ (nowMs - $0) >= cupSettleTimeoutMs }) == true
               || elapsedWallMs > cupPlacementWindowMs) {
            clearCupPlacementPending()
            suspendedBaseline = nil
            retareFailed = true
            return .none
        }

        let fresh: WeightReading? = reading.flatMap { sample in
            ScaleReadingPolicy.isFresh(
                hundredthsGram: sample.hundredthsGram,
                atMs: sample.receivedAtMs,
                nowMs: nowMs,
                maxAgeMs: maxSampleAgeMs
            ) ? sample : nil
        }

        if let fresh, !tareRequested, ScaleReadingPolicy.isNearZero(fresh.hundredthsGram) {
            lastNearZeroRawHundredthsGram = fresh.hundredthsGram
            lastNearZeroAtMs = fresh.receivedAtMs
        }

        // 1. Initial single-shot auto-tare.
        if !tareRequested && elapsedWallMs >= tareDelayMs && elapsedWallMs <= initialTareWindowMs {
            if scaleCanTare && !tareBusy {
                tareRequested = true
                tareDispatchSucceeded = false
                tareRequestedAtMs = nowMs
                tareRequestedSampleSerial = sampleSerial
                return .tare
            }
            if !scaleCanTare && scaleCanSoftwareTare, let fresh, let id = shotId {
                tareRequested = true
                tareDispatchSucceeded = true
                tareRequestedAtMs = fresh.receivedAtMs
                tareRequestedSampleSerial = sampleSerial
                baselineGeneration += 1
                confirmedBaseline = ConfirmedBaseline(
                    shotId: id,
                    baselineHundredthsGram: fresh.hundredthsGram,
                    confirmedAtMs: fresh.receivedAtMs,
                    generation: baselineGeneration,
                    softwareTare: true
                )
                lastNearZeroRawHundredthsGram = fresh.hundredthsGram
                lastNearZeroAtMs = fresh.receivedAtMs
                sustainedLiquidAccumulated = false
                return .none
            }
        }

        guard let fresh else { return .none }

        // 2. Cup-placement settle & single re-tare.
        if cupPlacementPending {
            if !scaleCanTare && !scaleCanSoftwareTare {
                clearCupPlacementPending()
                suspendedBaseline = nil
                retareFailed = true
                return .none
            }
            let anchorRef = lastNearZeroRawHundredthsGram ?? 0
            if (Int64(fresh.hundredthsGram) - Int64(anchorRef)) < Int64(cupStepThresholdHundredthsGram - 500) {
                clearCupPlacementPending()
                confirmedBaseline = suspendedBaseline
                suspendedBaseline = nil
                return .none
            }
            if let settleAnchor = settleAnchorHundredthsGram,
               settleStableSinceMs != nil,
               abs(Int64(fresh.hundredthsGram) - Int64(settleAnchor)) <= Int64(cupSettleToleranceHundredthsGram) {
                // Still stable within tolerance
            } else {
                settleAnchorHundredthsGram = fresh.hundredthsGram
                settleStableSinceMs = fresh.receivedAtMs
            }
            let settled = settleStableSinceMs.map({ (fresh.receivedAtMs - $0) >= cupSettleDurationMs }) == true
            if settled {
                if scaleCanTare && !tareBusy {
                    clearCupPlacementPending()
                    suspendedBaseline = nil
                    cupPlacementRetareUsed = true
                    retareFailed = false
                    tareDispatchSucceeded = false
                    tareRequestedAtMs = nowMs
                    tareRequestedSampleSerial = sampleSerial
                    return .cupPlacementRetare
                }
                if !scaleCanTare && scaleCanSoftwareTare, let id = shotId {
                    clearCupPlacementPending()
                    suspendedBaseline = nil
                    cupPlacementRetareUsed = true
                    retareFailed = false
                    tareDispatchSucceeded = true
                    tareRequestedAtMs = fresh.receivedAtMs
                    tareRequestedSampleSerial = sampleSerial
                    baselineGeneration += 1
                    confirmedBaseline = ConfirmedBaseline(
                        shotId: id,
                        baselineHundredthsGram: fresh.hundredthsGram,
                        confirmedAtMs: fresh.receivedAtMs,
                        generation: baselineGeneration,
                        softwareTare: true
                    )
                    lastNearZeroRawHundredthsGram = fresh.hundredthsGram
                    lastNearZeroAtMs = fresh.receivedAtMs
                    sustainedLiquidAccumulated = false
                    return .none
                }
            }
            return .none
        }

        // 3. Confirm near-zero baseline after hardware tare dispatch succeeded.
        let currentBaseline = confirmedBaseline
        if currentBaseline == nil && tareDispatchSucceeded && !retareFailed && scaleCanTare {
            if let tareAt = tareRequestedAtMs, (nowMs - tareAt) <= postTareZeroWindowMs {
                let afterTare = fresh.receivedAtMs > tareAt
                    || (fresh.receivedAtMs == tareAt
                        && sampleSerial != nil
                        && tareRequestedSampleSerial != nil
                        && sampleSerial! > tareRequestedSampleSerial!)
                if afterTare && ScaleReadingPolicy.isNearZero(fresh.hundredthsGram), let id = shotId {
                    baselineGeneration += 1
                    confirmedBaseline = ConfirmedBaseline(
                        shotId: id,
                        baselineHundredthsGram: fresh.hundredthsGram,
                        confirmedAtMs: fresh.receivedAtMs,
                        generation: baselineGeneration,
                        softwareTare: false
                    )
                    lastNearZeroRawHundredthsGram = fresh.hundredthsGram
                    lastNearZeroAtMs = fresh.receivedAtMs
                    sustainedLiquidAccumulated = false
                    return .none
                }
            }
        }

        // 4. Detect cup placement after lever pull (at most once within opening window).
        if !cupPlacementRetareUsed
            && !retareFailed
            && (scaleCanTare || scaleCanSoftwareTare)
            && tareDispatchSucceeded
            && elapsedWallMs <= cupPlacementWindowMs {
            let net = currentBaseline.map { Int64(fresh.hundredthsGram) - Int64($0.baselineHundredthsGram) }
                ?? (Int64(fresh.hundredthsGram) - Int64(lastNearZeroRawHundredthsGram ?? 0))
            let jumpFromAnchor: Bool
            if let anchorRaw = lastNearZeroRawHundredthsGram,
               let anchorAt = lastNearZeroAtMs,
               fresh.receivedAtMs >= anchorAt,
               (fresh.receivedAtMs - anchorAt) <= cupJumpMaxDurationMs,
               (Int64(fresh.hundredthsGram) - Int64(anchorRaw)) >= Int64(cupStepThresholdHundredthsGram) {
                jumpFromAnchor = true
            } else {
                jumpFromAnchor = false
            }

            if jumpFromAnchor && !sustainedLiquidAccumulated {
                suspendedBaseline = confirmedBaseline
                confirmedBaseline = nil
                cupPlacementPending = true
                cupDetectedAtMs = fresh.receivedAtMs
                settleAnchorHundredthsGram = fresh.hundredthsGram
                settleStableSinceMs = fresh.receivedAtMs
                return .none
            }

            if currentBaseline != nil {
                if (-50...Int64(preJumpMaxNetHundredthsGram)).contains(net) {
                    lastNearZeroRawHundredthsGram = fresh.hundredthsGram
                    lastNearZeroAtMs = fresh.receivedAtMs
                } else if net > Int64(preJumpMaxNetHundredthsGram)
                    && (lastNearZeroAtMs == nil || (fresh.receivedAtMs - lastNearZeroAtMs!) > cupJumpMaxDurationMs) {
                    sustainedLiquidAccumulated = true
                }
            }
        }

        return .none
    }

    public func reset() {
        active = false
        shotId = nil
        scaleDisarmed = false
        tareRequested = false
        tareDispatchSucceeded = false
        cupPlacementRetareUsed = false
        clearCupPlacementPending()
        suspendedBaseline = nil
        confirmedBaseline = nil
        startedAtMs = 0
        armedScaleEpoch = 0
        tareRequestedAtMs = nil
        tareRequestedSampleSerial = nil
        baselineGeneration = 0
        retareFailed = false
        lastNearZeroRawHundredthsGram = nil
        lastNearZeroAtMs = nil
        sustainedLiquidAccumulated = false
    }

    private func clearCupPlacementPending() {
        cupPlacementPending = false
        cupDetectedAtMs = nil
        settleAnchorHundredthsGram = nil
        settleStableSinceMs = nil
    }
}

/// Pure policy state machine for right-lever automatic recipe shots (`0x80` `slotOrPhase == 9`).
public final class RightLeverAutoController {
    public struct SnapshotExpectation: Equatable, Hashable, Sendable {
        public let targetHundredthsGram: Int
        public let compensationHundredthsGram: Int
        public let pressureLogic: Bool
        public let variableFlowLogic: Bool
        public let temperatureC: Int

        public init(
            targetHundredthsGram: Int,
            compensationHundredthsGram: Int,
            pressureLogic: Bool,
            variableFlowLogic: Bool,
            temperatureC: Int
        ) throws {
            guard (0...600_000).contains(targetHundredthsGram),
                  (-10_000...10_000).contains(compensationHundredthsGram),
                  (targetHundredthsGram == 0 || compensationHundredthsGram < targetHundredthsGram) else {
                throw SessionError.invalidArgument("Invalid right-lever snapshot expectation")
            }
            self.targetHundredthsGram = targetHundredthsGram
            self.compensationHundredthsGram = compensationHundredthsGram
            self.pressureLogic = pressureLogic
            self.variableFlowLogic = variableFlowLogic
            self.temperatureC = temperatureC
        }

        /// Parses control-mode bits and recipe temperature from a validated 20-byte `0x08` hex frame.
        public static func fromStoredFrameHex(
            _ frameHex: String,
            targetHundredthsGram: Int,
            compensationHundredthsGram: Int
        ) -> SnapshotExpectation? {
            guard frameHex.count == 40,
                  let frame = ByteFrame(hex: frameHex) else {
                return nil
            }
            let b1 = Int(frame.bytes[1])
            let b2 = Int(frame.bytes[2])
            return try? SnapshotExpectation(
                targetHundredthsGram: targetHundredthsGram,
                compensationHundredthsGram: compensationHundredthsGram,
                pressureLogic: (b1 & 0x80) != 0,
                variableFlowLogic: (b1 & 0x40) != 0,
                temperatureC: b2 & 0xFF
            )
        }
    }

    public enum MismatchReason: String, Equatable, Hashable, Sendable {
        case controlMode = "CONTROL_MODE"
        case temperature = "TEMPERATURE"
    }

    public enum Action: String, Equatable, Hashable, Sendable {
        case none = "NONE"
        case tare = "TARE"
        case stopTargetWeight = "STOP_TARGET_WEIGHT"
    }

    public enum StopOutcome: String, Equatable, Hashable, Sendable {
        case succeeded = "SUCCEEDED"
        case unknown = "UNKNOWN"
        case notSent = "NOT_SENT"
    }

    private let maxSampleAgeMs: Int64
    private let tareDelayMs: Int64
    private let baselineFallbackDelayMs: Int64
    private let lateZeroWindowMs: Int64
    private let minimumBrewMs: Int64

    public private(set) var active: Bool = false
    public private(set) var shotId: String?
    public private(set) var mismatch: MismatchReason?
    public private(set) var stopReason: StopReason?
    public private(set) var baselineHundredthsGram: Int?
    public private(set) var tareRequested: Bool = false
    public private(set) var tareConfirmed: Bool = false
    public private(set) var autoStopIssued: Bool = false
    public private(set) var stopInFlight: Bool = false
    public private(set) var scaleDisarmed: Bool = false
    public private(set) var lastStopTriggerSnapshot: PredictiveStopTriggerSnapshot?

    public var stopIssued: Bool {
        autoStopIssued || stopInFlight || stopReason != nil
    }

    public var targetHundredthsGram: Int {
        (mismatch == nil && !scaleDisarmed) ? (expectation?.targetHundredthsGram ?? 0) : 0
    }

    public var weightStopArmed: Bool {
        active && mismatch == nil && !scaleDisarmed && !autoStopIssued && !stopInFlight
            && (expectation?.targetHundredthsGram ?? 0) > 0
    }

    private var startedAtMs: Int64 = 0
    private var armedScaleEpoch: UInt64 = 0
    private var expectation: SnapshotExpectation?
    private var predictiveStop: PredictiveStopConfiguration = .disabled
    private var rateCalculator = VolumetricRateCalculator()
    private var tareRequestedAtMs: Int64?
    private var tareDispatchSucceeded: Bool = false
    private var baselineFromFallback: Bool = false
    private var baselineSetAtMs: Int64 = 0
    private var lastSampleAtMs: Int64?
    private var machineElapsedSeconds: Int?
    private var machineElapsedAtMs: Int64?
    private var cupRebaseInProgress: Bool = false
    private var cupRebaseStartedAtMs: Int64?
    private var lastRetareWindowStartMs: Int64?
    private var savedBaselineHundredthsGram: Int?
    private var savedBaselineSetAtMs: Int64 = 0
    private var savedBaselineFromFallback: Bool = false
    private var savedTareConfirmed: Bool = false
    private var savedTareDispatchSucceeded: Bool = false

    public init(
        maxSampleAgeMs: Int64 = 1_500,
        tareDelayMs: Int64 = 1_500,
        baselineFallbackDelayMs: Int64 = 2_500,
        lateZeroWindowMs: Int64 = 5_000,
        minimumBrewMs: Int64 = 7_000
    ) {
        self.maxSampleAgeMs = maxSampleAgeMs
        self.tareDelayMs = tareDelayMs
        self.baselineFallbackDelayMs = baselineFallbackDelayMs
        self.lateZeroWindowMs = lateZeroWindowMs
        self.minimumBrewMs = minimumBrewMs
    }

    public func begin(
        id: String,
        startedAtMs: Int64,
        expectation: SnapshotExpectation?,
        initialElapsedSeconds: Int = 0,
        scaleReadyAtStart: Bool = true,
        initialScaleEpoch: UInt64 = 0,
        predictiveStop: PredictiveStopConfiguration = .disabled
    ) throws {
        reset()
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, startedAtMs >= 0 else {
            throw SessionError.invalidArgument("Invalid right-lever shot id or start timestamp")
        }
        self.active = true
        self.shotId = id
        self.startedAtMs = startedAtMs
        self.expectation = expectation
        self.predictiveStop = predictiveStop
        self.rateCalculator = VolumetricRateCalculator(windowMs: predictiveStop.windowMs)
        self.armedScaleEpoch = initialScaleEpoch
        self.scaleDisarmed = !scaleReadyAtStart || initialElapsedSeconds > 2
    }

    public func onScaleDisconnected() {
        guard active else { return }
        scaleDisarmed = true
    }

    public func observeMachineFrame(_ frame: ExtractionTelemetry, atMs: Int64) -> MismatchReason? {
        guard active, atMs >= startedAtMs else { return nil }
        if frame.valveOpen && (frame.slotOrPhase == 6 || frame.slotOrPhase == 7) {
            reset()
            return nil
        }
        if frame.elapsedSeconds >= 0 && (machineElapsedAtMs == nil || atMs > machineElapsedAtMs!) {
            machineElapsedSeconds = frame.elapsedSeconds
            machineElapsedAtMs = atMs
        }
        if mismatch == nil,
           frame.valveOpen,
           !frame.brewWait,
           frame.slotOrPhase == PassiveShotDetector.rightLeverAutoSlot,
           let expected = expectation,
           let detected = Self.detectMismatch(frame: frame, expected: expected) {
            mismatch = detected
            return detected
        }
        return nil
    }

    public func onCupPlacementRebaseStart(atMs: Int64) {
        guard active else { return }
        savedBaselineHundredthsGram = baselineHundredthsGram
        savedBaselineSetAtMs = baselineSetAtMs
        savedBaselineFromFallback = baselineFromFallback
        savedTareConfirmed = tareConfirmed
        savedTareDispatchSucceeded = tareDispatchSucceeded
        cupRebaseInProgress = true
        cupRebaseStartedAtMs = atMs
        baselineHundredthsGram = nil
        baselineFromFallback = false
        tareConfirmed = false
        tareDispatchSucceeded = false
        rateCalculator.reset()
    }

    public func onCupPlacementRebaseCancelled() {
        guard active, cupRebaseInProgress else { return }
        cupRebaseInProgress = false
        cupRebaseStartedAtMs = nil
        baselineHundredthsGram = savedBaselineHundredthsGram
        baselineSetAtMs = savedBaselineSetAtMs
        baselineFromFallback = savedBaselineFromFallback
        tareConfirmed = savedTareConfirmed
        tareDispatchSucceeded = savedTareDispatchSucceeded
        clearSavedBaseline()
    }

    public func onExternalTareDispatched(requestedAtMs: Int64, allowRetare: Bool = false) {
        guard active, (allowRetare || !tareRequested) else { return }
        tareRequested = true
        tareDispatchSucceeded = false
        tareRequestedAtMs = requestedAtMs
        if allowRetare {
            clearSavedBaseline()
            cupRebaseInProgress = true
            cupRebaseStartedAtMs = requestedAtMs
            lastRetareWindowStartMs = requestedAtMs
            baselineHundredthsGram = nil
            baselineFromFallback = false
            tareConfirmed = false
            rateCalculator.reset()
        }
    }

    public func onSoftwareBaselineLocked(baselineHundredthsGram: Int, atMs: Int64) {
        guard active, !scaleDisarmed, ScaleReadingPolicy.supportedWeight(baselineHundredthsGram) else { return }
        clearSavedBaseline()
        tareRequested = true
        tareDispatchSucceeded = true
        tareRequestedAtMs = atMs
        self.baselineHundredthsGram = baselineHundredthsGram
        baselineSetAtMs = atMs
        baselineFromFallback = false
        tareConfirmed = true
        cupRebaseInProgress = false
        cupRebaseStartedAtMs = nil
        lastSampleAtMs = atMs
        rateCalculator.reset()
    }

    public func onTareResult(succeeded: Bool, atMs: Int64) {
        guard active, tareRequested else { return }
        if succeeded {
            tareDispatchSucceeded = true
            if tareRequestedAtMs == nil || atMs < tareRequestedAtMs! {
                tareRequestedAtMs = atMs
            }
        }
    }

    public func evaluate(
        nowMs: Int64,
        scaleReady: Bool,
        scaleSupportsTargetWeight: Bool,
        scaleCanTare: Bool,
        reading: WeightReading?,
        scaleEpoch: UInt64? = nil
    ) -> Action {
        let effectiveEpoch = scaleEpoch ?? armedScaleEpoch
        guard active, weightStopArmed, let expected = expectation, expected.targetHundredthsGram > 0 else {
            return .none
        }
        if !scaleReady || !scaleSupportsTargetWeight || effectiveEpoch != armedScaleEpoch {
            scaleDisarmed = true
            return .none
        }

        let elapsedWallMs = nowMs - startedAtMs
        if !tareRequested && scaleCanTare && elapsedWallMs >= tareDelayMs {
            tareRequested = true
            tareRequestedAtMs = nowMs
            return .tare
        }

        guard let fresh = reading,
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: fresh.hundredthsGram,
                  atMs: fresh.receivedAtMs,
                  nowMs: nowMs,
                  maxAgeMs: maxSampleAgeMs
              ) else {
            return .none
        }

        let afterTare = tareRequestedAtMs.map { fresh.receivedAtMs > $0 } ?? false
        let nearZero = (-50...45).contains(fresh.hundredthsGram)

        if baselineHundredthsGram == nil {
            if tareDispatchSucceeded && afterTare && nearZero {
                baselineHundredthsGram = fresh.hundredthsGram
                baselineSetAtMs = fresh.receivedAtMs
                baselineFromFallback = false
                tareConfirmed = true
                cupRebaseInProgress = false
                cupRebaseStartedAtMs = nil
                lastSampleAtMs = fresh.receivedAtMs
                rateCalculator.reset()
                return .none
            }
            let fallbackReady: Bool
            if cupRebaseInProgress {
                let rebaseAt = cupRebaseStartedAtMs ?? nowMs
                fallbackReady = (nowMs - rebaseAt) >= baselineFallbackDelayMs
            } else {
                fallbackReady = elapsedWallMs >= baselineFallbackDelayMs
            }
            if fallbackReady {
                baselineHundredthsGram = fresh.hundredthsGram
                baselineSetAtMs = fresh.receivedAtMs
                baselineFromFallback = true
                tareConfirmed = nearZero
                cupRebaseInProgress = false
                cupRebaseStartedAtMs = nil
                lastSampleAtMs = fresh.receivedAtMs
                rateCalculator.reset()
                return .none
            }
            return .none
        }

        let currentBaseline = baselineHundredthsGram!
        let lateZeroOpen = lastRetareWindowStartMs.map { (nowMs - $0) <= lateZeroWindowMs }
            ?? (elapsedWallMs <= lateZeroWindowMs)
        if baselineFromFallback && lateZeroOpen && currentBaseline > 80 && nearZero && (!tareRequested || afterTare) {
            baselineHundredthsGram = fresh.hundredthsGram
            baselineSetAtMs = fresh.receivedAtMs
            baselineFromFallback = false
            tareConfirmed = true
            lastSampleAtMs = fresh.receivedAtMs
            rateCalculator.reset()
            return .none
        }

        guard fresh.receivedAtMs > baselineSetAtMs else { return .none }
        if let lastSampleAtMs, fresh.receivedAtMs <= lastSampleAtMs { return .none }
        lastSampleAtMs = fresh.receivedAtMs

        let rawNet = Int64(fresh.hundredthsGram) - Int64(baselineHundredthsGram!)
        rateCalculator.record(
            timestampMs: fresh.receivedAtMs,
            netHundredthsGram: Int(clamping: rawNet)
        )

        let freshMachineSeconds: Int?
        if let secs = machineElapsedSeconds,
           let elapsedAt = machineElapsedAtMs,
           elapsedAt <= nowMs,
           (nowMs - elapsedAt) <= maxSampleAgeMs {
            freshMachineSeconds = secs
        } else {
            freshMachineSeconds = nil
        }
        let elapsedEnough = freshMachineSeconds.map { Int64($0) * 1_000 >= minimumBrewMs }
            ?? (elapsedWallMs >= minimumBrewMs)
        guard elapsedEnough else { return .none }

        let currentRate = rateCalculator.rateHundredthsGramPerSecond()
        let predictedAdded = predictiveStop.predictedAddedHundredthsGram(
            rateHundredthsGramPerSecond: currentRate
        )
        let lead: Int64 = predictiveStop.enabled
            ? Int64(predictedAdded)
            : Int64(expected.compensationHundredthsGram)
        let net = rawNet + lead
        if net >= Int64(expected.targetHundredthsGram) {
            lastStopTriggerSnapshot = PredictiveStopTriggerSnapshot(
                triggeredAtMs: fresh.receivedAtMs,
                targetHundredthsGram: expected.targetHundredthsGram,
                netAtTriggerHundredthsGram: Int(clamping: rawNet),
                rateHundredthsGramPerSecond: currentRate,
                predictedAddedHundredthsGram: predictiveStop.enabled ? predictedAdded : 0,
                effectiveLagMs: predictiveStop.effectiveLagMs,
                usedPredictiveMode: predictiveStop.enabled
            )
            autoStopIssued = true
            stopInFlight = true
            return .stopTargetWeight
        }
        return .none
    }

    public func requestManualStop() -> Bool {
        guard active, !stopInFlight else { return false }
        stopInFlight = true
        return true
    }

    public func onStopResult(reason: StopReason, outcome: StopOutcome) {
        guard active else { return }
        stopInFlight = false
        if outcome == .succeeded {
            stopReason = reason
        }
    }

    public func reset() {
        active = false
        shotId = nil
        mismatch = nil
        stopReason = nil
        baselineHundredthsGram = nil
        tareRequested = false
        tareConfirmed = false
        autoStopIssued = false
        stopInFlight = false
        scaleDisarmed = false
        lastStopTriggerSnapshot = nil
        startedAtMs = 0
        armedScaleEpoch = 0
        expectation = nil
        predictiveStop = .disabled
        rateCalculator.reset()
        tareRequestedAtMs = nil
        tareDispatchSucceeded = false
        baselineFromFallback = false
        baselineSetAtMs = 0
        lastSampleAtMs = nil
        machineElapsedSeconds = nil
        machineElapsedAtMs = nil
        cupRebaseInProgress = false
        cupRebaseStartedAtMs = nil
        lastRetareWindowStartMs = nil
        clearSavedBaseline()
    }

    private func clearSavedBaseline() {
        savedBaselineHundredthsGram = nil
        savedBaselineSetAtMs = 0
        savedBaselineFromFallback = false
        savedTareConfirmed = false
        savedTareDispatchSucceeded = false
    }

    internal static func detectMismatch(
        frame: ExtractionTelemetry,
        expected: SnapshotExpectation
    ) -> MismatchReason? {
        let modeNibble = frame.statusBits & 0x0F
        if modeNibble == 0 || modeNibble == 1 {
            let observedFlow = (modeNibble == 1)
            let observedPressureLogic = (frame.statusBits & 0x10) != 0
            if observedFlow != expected.variableFlowLogic || observedPressureLogic != expected.pressureLogic {
                return .controlMode
            }
        }
        let observedTempC = frame.manualStageRaw
        if (75...105).contains(observedTempC),
           (75...105).contains(expected.temperatureC),
           observedTempC != expected.temperatureC {
            return .temperature
        }
        return nil
    }
}
