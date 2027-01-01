import Foundation

/// Ordinary least-squares (OLS) sliding-window beverage flow rate estimator.
///
/// - Maintains a `1.5–2.0 s` sliding time window over `(timestampMs, netWeightHundredthsGram)`.
/// - Clamps negative slopes to `0.0` (scale vibration / cup lift never produces negative lookahead).
/// - Callers MUST call `reset()` at tare confirmation or baseline rebase to discard pre-tare residue.
public struct VolumetricRateCalculator: Equatable, Sendable {
    public struct Sample: Equatable, Hashable, Sendable {
        public let timestampMs: Int64
        public let netHundredthsGram: Int

        public init(timestampMs: Int64, netHundredthsGram: Int) {
            self.timestampMs = timestampMs
            self.netHundredthsGram = netHundredthsGram
        }
    }

    public static let minWindowMs: Int64 = 1_500
    public static let maxWindowMs: Int64 = 2_000
    public static let defaultWindowMs: Int64 = 1_800
    public static let defaultMinSamples: Int = 3
    public static let defaultMinSpanMs: Int64 = 250

    public let windowMs: Int64
    public let minSamples: Int
    public let minSpanMs: Int64
    public private(set) var samples: [Sample] = []

    public var sampleCount: Int { samples.count }

    public init(
        windowMs: Int64 = defaultWindowMs,
        minSamples: Int = defaultMinSamples,
        minSpanMs: Int64 = defaultMinSpanMs
    ) {
        self.windowMs = min(max(windowMs, Self.minWindowMs), Self.maxWindowMs)
        self.minSamples = max(2, minSamples)
        self.minSpanMs = max(1, minSpanMs)
    }

    /// Clears all buffered samples (mandatory at tare confirmation or baseline reset).
    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    /// Appends a monotonic net-weight reading and evicts samples outside the sliding time window.
    public mutating func record(timestampMs: Int64, netHundredthsGram: Int) {
        if let last = samples.last, timestampMs <= last.timestampMs {
            return
        }
        samples.append(Sample(timestampMs: timestampMs, netHundredthsGram: netHundredthsGram))
        let cutoff = timestampMs - windowMs
        if let firstKept = samples.firstIndex(where: { $0.timestampMs >= cutoff }), firstKept > 0 {
            samples.removeFirst(firstKept)
        }
    }

    /// Returns OLS regression slope in hundredths of a gram per second (`100.0 == 1.0 g/s`), clamped `>= 0`.
    public func rateHundredthsGramPerSecond() -> Double {
        guard samples.count >= minSamples,
              let first = samples.first,
              let last = samples.last else {
            return 0.0
        }
        let spanMs = last.timestampMs - first.timestampMs
        guard spanMs >= minSpanMs else { return 0.0 }

        let n = Double(samples.count)
        let t0 = first.timestampMs
        var sumT = 0.0
        var sumW = 0.0
        for s in samples {
            sumT += Double(s.timestampMs - t0) / 1_000.0
            sumW += Double(s.netHundredthsGram)
        }
        let meanT = sumT / n
        let meanW = sumW / n

        var denom = 0.0
        var numer = 0.0
        for s in samples {
            let dt = (Double(s.timestampMs - t0) / 1_000.0) - meanT
            let dw = Double(s.netHundredthsGram) - meanW
            denom += dt * dt
            numer += dt * dw
        }
        guard denom > 1e-9 else { return 0.0 }
        let slope = numer / denom
        guard slope.isFinite, slope > 0 else { return 0.0 }
        return slope
    }

    /// Convenience slope in grams per second (`>= 0`).
    public func rateGramsPerSecond() -> Double {
        rateHundredthsGramPerSecond() / 100.0
    }
}

/// Optional predictive target-weight stop settings integrated into `ExtractionPolicy`
/// and `RightLeverAutoController`. Backward-compatible default is `.disabled`.
public struct PredictiveStopConfiguration: Equatable, Hashable, Sendable {
    public static let defaultLagMs: Int64 = 750
    public static let minLagMs: Int64 = 150
    public static let maxLagMs: Int64 = 2_500
    /// Hard 6.0 g lookahead cap preventing scale bumps or jitter from triggering premature stops.
    public static let maxPredictedAddedHundredthsGram: Int = 600

    public static let disabled = PredictiveStopConfiguration(enabled: false)

    public let enabled: Bool
    public let effectiveLagMs: Int64
    public let windowMs: Int64
    public let maxPredictedAddedHundredthsGram: Int

    public init(
        enabled: Bool,
        effectiveLagMs: Int64 = defaultLagMs,
        windowMs: Int64 = VolumetricRateCalculator.defaultWindowMs,
        maxPredictedAddedHundredthsGram: Int = maxPredictedAddedHundredthsGram
    ) {
        self.enabled = enabled
        self.effectiveLagMs = min(max(effectiveLagMs, Self.minLagMs), Self.maxLagMs)
        self.windowMs = min(max(windowMs, VolumetricRateCalculator.minWindowMs), VolumetricRateCalculator.maxWindowMs)
        self.maxPredictedAddedHundredthsGram = min(
            max(maxPredictedAddedHundredthsGram, 0),
            Self.maxPredictedAddedHundredthsGram
        )
    }

    /// `predictedAddedHundredthsGram = clamp(rate * effectiveLagMs, 0, 600)`.
    public func predictedAddedHundredthsGram(rateHundredthsGramPerSecond: Double) -> Int {
        guard enabled, rateHundredthsGramPerSecond.isFinite, rateHundredthsGramPerSecond > 0 else {
            return 0
        }
        let raw = rateHundredthsGramPerSecond * (Double(effectiveLagMs) / 1_000.0)
        guard raw.isFinite, raw > 0 else { return 0 }
        let rounded = Int(raw.rounded())
        return min(max(rounded, 0), maxPredictedAddedHundredthsGram)
    }
}

/// Snapshot captured at the exact sample when target-weight stop triggers.
/// Consumed exclusively by the read-only post-stop drip observer for adaptive lag learning.
public struct PredictiveStopTriggerSnapshot: Equatable, Hashable, Sendable {
    public let triggeredAtMs: Int64
    public let targetHundredthsGram: Int
    public let netAtTriggerHundredthsGram: Int
    public let rateHundredthsGramPerSecond: Double
    public let predictedAddedHundredthsGram: Int
    public let effectiveLagMs: Int64
    public let usedPredictiveMode: Bool

    public init(
        triggeredAtMs: Int64,
        targetHundredthsGram: Int,
        netAtTriggerHundredthsGram: Int,
        rateHundredthsGramPerSecond: Double,
        predictedAddedHundredthsGram: Int,
        effectiveLagMs: Int64,
        usedPredictiveMode: Bool
    ) {
        self.triggeredAtMs = triggeredAtMs
        self.targetHundredthsGram = targetHundredthsGram
        self.netAtTriggerHundredthsGram = netAtTriggerHundredthsGram
        self.rateHundredthsGramPerSecond = rateHundredthsGramPerSecond
        self.predictedAddedHundredthsGram = predictedAddedHundredthsGram
        self.effectiveLagMs = effectiveLagMs
        self.usedPredictiveMode = usedPredictiveMode
    }
}

/// Completed read-only post-stop drip measurement ready for adaptive lag learning.
public struct PostStopDripObservation: Codable, Equatable, Hashable, Sendable {
    public let curveId: String
    public let stopAtMs: Int64
    public let settledAtMs: Int64
    public let targetHundredthsGram: Int
    public let netAtStopHundredthsGram: Int
    public let settledNetHundredthsGram: Int
    public let actualDripHundredthsGram: Int
    public let overshootHundredthsGram: Int
    public let rateAtStopHundredthsGramPerSecond: Double
    public let impliedLagMs: Int64
    public let baselineHundredthsGram: Int

    public var settledRawHundredthsGram: Int {
        settledNetHundredthsGram + baselineHundredthsGram
    }

    public init(
        curveId: String,
        stopAtMs: Int64,
        settledAtMs: Int64,
        targetHundredthsGram: Int,
        netAtStopHundredthsGram: Int,
        settledNetHundredthsGram: Int,
        actualDripHundredthsGram: Int,
        overshootHundredthsGram: Int,
        rateAtStopHundredthsGramPerSecond: Double,
        impliedLagMs: Int64,
        baselineHundredthsGram: Int = 0
    ) {
        self.curveId = curveId
        self.stopAtMs = stopAtMs
        self.settledAtMs = settledAtMs
        self.targetHundredthsGram = targetHundredthsGram
        self.netAtStopHundredthsGram = netAtStopHundredthsGram
        self.settledNetHundredthsGram = settledNetHundredthsGram
        self.actualDripHundredthsGram = actualDripHundredthsGram
        self.overshootHundredthsGram = overshootHundredthsGram
        self.rateAtStopHundredthsGramPerSecond = rateAtStopHundredthsGramPerSecond
        self.impliedLagMs = impliedLagMs
        self.baselineHundredthsGram = baselineHundredthsGram
    }

    private enum CodingKeys: String, CodingKey {
        case curveId, stopAtMs, settledAtMs, targetHundredthsGram, netAtStopHundredthsGram,
             settledNetHundredthsGram, actualDripHundredthsGram, overshootHundredthsGram,
             rateAtStopHundredthsGramPerSecond, impliedLagMs, baselineHundredthsGram
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.curveId = try c.decode(String.self, forKey: .curveId)
        self.stopAtMs = try c.decode(Int64.self, forKey: .stopAtMs)
        self.settledAtMs = try c.decode(Int64.self, forKey: .settledAtMs)
        self.targetHundredthsGram = try c.decode(Int.self, forKey: .targetHundredthsGram)
        self.netAtStopHundredthsGram = try c.decode(Int.self, forKey: .netAtStopHundredthsGram)
        self.settledNetHundredthsGram = try c.decode(Int.self, forKey: .settledNetHundredthsGram)
        self.actualDripHundredthsGram = try c.decode(Int.self, forKey: .actualDripHundredthsGram)
        self.overshootHundredthsGram = try c.decode(Int.self, forKey: .overshootHundredthsGram)
        self.rateAtStopHundredthsGramPerSecond = try c.decode(Double.self, forKey: .rateAtStopHundredthsGramPerSecond)
        self.impliedLagMs = try c.decode(Int64.self, forKey: .impliedLagMs)
        self.baselineHundredthsGram = try c.decodeIfPresent(Int.self, forKey: .baselineHundredthsGram) ?? 0
    }
}

/// Validated final settled cup weight captured after pump stop (decoupled from lag-learning gates
/// so slow ristrettos, non-target-weight stops, or early cup removal after dripping still retain
/// an accurate final cup yield without polluting `AdaptiveStopLagStore`).
public struct PostStopSettledWeight: Codable, Equatable, Hashable, Sendable {
    public let curveId: String
    public let stopAtMs: Int64
    public let settledAtMs: Int64
    public let netAtStopHundredthsGram: Int
    public let settledNetHundredthsGram: Int
    public let settledRawHundredthsGram: Int
    public let actualDripHundredthsGram: Int
    public let settledFromPeakBeforeCupRemoval: Bool

    public init(
        curveId: String,
        stopAtMs: Int64,
        settledAtMs: Int64,
        netAtStopHundredthsGram: Int,
        settledNetHundredthsGram: Int,
        settledRawHundredthsGram: Int,
        actualDripHundredthsGram: Int,
        settledFromPeakBeforeCupRemoval: Bool = false
    ) {
        self.curveId = curveId
        self.stopAtMs = stopAtMs
        self.settledAtMs = settledAtMs
        self.netAtStopHundredthsGram = netAtStopHundredthsGram
        self.settledNetHundredthsGram = settledNetHundredthsGram
        self.settledRawHundredthsGram = settledRawHundredthsGram
        self.actualDripHundredthsGram = actualDripHundredthsGram
        self.settledFromPeakBeforeCupRemoval = settledFromPeakBeforeCupRemoval
    }
}

/// Combined terminal outcome emitted whenever `PostStopDripObserver` finishes observing a shot.
public struct PostStopDripResolution: Equatable, Hashable, Sendable {
    /// Non-nil only when strict lag-learning gates succeeded (safe to feed into `AdaptiveStopLagStore`).
    public let observation: PostStopDripObservation?
    /// Non-nil whenever a validated post-stop settled cup yield was captured (including slow flow
    /// or pre-lift peak before early cup removal, strictly excluding spikes and epoch changes).
    public let settledWeight: PostStopSettledWeight?
    /// Non-nil when lag learning was rejected or observation was terminated early.
    public let rejectionReason: PostStopDripObserver.RejectionReason?

    public init(
        observation: PostStopDripObservation?,
        settledWeight: PostStopSettledWeight?,
        rejectionReason: PostStopDripObserver.RejectionReason?
    ) {
        self.observation = observation
        self.settledWeight = settledWeight
        self.rejectionReason = rejectionReason
    }
}

/// Pure read-only, non-blocking 3.5-second post-stop drip observer.
///
/// Decoupled from `isShotActiveOrUnsettled`, `shotRecovery`, and `machineWritePendingBusy`:
/// - Never sends BLE writes, never delays standby or subsequent control commands.
/// - Rejects cup removal / negative weight jumps, scale epoch changes, disconnects,
///   insufficient flow rate, and abnormal extreme drip spikes.
public final class PostStopDripObserver {
    public static let defaultWindowMs: Int64 = 3_500
    public static let tailAveragingWindowMs: Int64 = 500
    public static let minSettledElapsedMs: Int64 = 2_000
    public static let cupRemovalDropThresholdHundredthsGram: Int = 300 // 3.0 g drop from peak
    public static let belowStopDropThresholdHundredthsGram: Int = 150  // 1.5 g below stop net
    public static let maxPlausibleDripHundredthsGram: Int = 1_500      // 15.0 g max drip
    public static let minFlowRateHundredthsGramPerSecond: Double = 30.0 // 0.3 g/s
    public static let maxPlausibleImpliedLagMs: Int64 = 4_000

    public enum RejectionReason: String, Equatable, Hashable, Sendable {
        case epochChanged = "EPOCH_CHANGED"
        case scaleDisconnected = "SCALE_DISCONNECTED"
        case cupRemovedOrNegativeJump = "CUP_REMOVED_OR_NEGATIVE_JUMP"
        case abnormalDripTooLarge = "ABNORMAL_DRIP_TOO_LARGE"
        case insufficientFlowRate = "INSUFFICIENT_FLOW_RATE"
        case insufficientSettledSamples = "INSUFFICIENT_SETTLED_SAMPLES"
        case abnormalImpliedLag = "ABNORMAL_IMPLIED_LAG"
        case cancelled = "CANCELLED"
    }

    public enum Status: Equatable, Sendable {
        case idle
        case observing(curveId: String, deadlineMs: Int64)
        case completed(PostStopDripObservation)
        case rejected(RejectionReason)
    }

    private struct Session {
        let curveId: String
        let trigger: PredictiveStopTriggerSnapshot
        let allowLagLearning: Bool
        let baselineHundredthsGram: Int
        let scaleEpoch: Int64
        let windowStartMs: Int64
        let deadlineMs: Int64
        var peakNetHundredthsGram: Int
        var peakAtMs: Int64
        var samples: [VolumetricRateCalculator.Sample]
    }

    public let windowDurationMs: Int64
    public private(set) var status: Status = .idle
    public private(set) var lastResolution: PostStopDripResolution?
    private var session: Session?

    public var isObserving: Bool {
        if case .observing = status { return true }
        return false
    }

    public init(windowDurationMs: Int64 = defaultWindowMs) {
        self.windowDurationMs = max(1_000, windowDurationMs)
    }

    public func begin(
        curveId: String,
        trigger: PredictiveStopTriggerSnapshot,
        baselineHundredthsGram: Int,
        scaleEpoch: Int64,
        stopSettledAtMs: Int64,
        allowLagLearning: Bool = true
    ) {
        let trimmedCurveId = curveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCurveId.isEmpty else {
            reset()
            return
        }
        let lagAllowed = allowLagLearning && trigger.targetHundredthsGram > 0
        if lagAllowed && (!trigger.rateHundredthsGramPerSecond.isFinite
            || trigger.rateHundredthsGramPerSecond < Self.minFlowRateHundredthsGramPerSecond) {
            // Continue observing for final settled cup weight, while strictly refusing lag learning
            // with `.insufficientFlowRate` when the window concludes.
            let deadline = stopSettledAtMs + windowDurationMs
            lastResolution = nil
            session = Session(
                curveId: trimmedCurveId,
                trigger: trigger,
                allowLagLearning: false,
                baselineHundredthsGram: baselineHundredthsGram,
                scaleEpoch: scaleEpoch,
                windowStartMs: stopSettledAtMs,
                deadlineMs: deadline,
                peakNetHundredthsGram: trigger.netAtTriggerHundredthsGram,
                peakAtMs: stopSettledAtMs,
                samples: []
            )
            status = .observing(curveId: trimmedCurveId, deadlineMs: deadline)
            return
        }
        let deadline = stopSettledAtMs + windowDurationMs
        lastResolution = nil
        session = Session(
            curveId: trimmedCurveId,
            trigger: trigger,
            allowLagLearning: lagAllowed,
            baselineHundredthsGram: baselineHundredthsGram,
            scaleEpoch: scaleEpoch,
            windowStartMs: stopSettledAtMs,
            deadlineMs: deadline,
            peakNetHundredthsGram: trigger.netAtTriggerHundredthsGram,
            peakAtMs: stopSettledAtMs,
            samples: []
        )
        status = .observing(curveId: trimmedCurveId, deadlineMs: deadline)
    }

    /// Starts a read-only post-stop drip observation strictly for capturing final settled cup weight
    /// on non-target-weight stops (e.g., natural curve completion or manual stop while on a scale).
    /// Never feeds `AdaptiveStopLagStore` lag learning.
    public func beginSettledWeightOnly(
        curveId: String,
        netAtStopHundredthsGram: Int,
        baselineHundredthsGram: Int,
        scaleEpoch: Int64,
        stopSettledAtMs: Int64
    ) {
        let syntheticTrigger = PredictiveStopTriggerSnapshot(
            triggeredAtMs: stopSettledAtMs,
            targetHundredthsGram: 0,
            netAtTriggerHundredthsGram: max(0, netAtStopHundredthsGram),
            rateHundredthsGramPerSecond: 0,
            predictedAddedHundredthsGram: 0,
            effectiveLagMs: 0,
            usedPredictiveMode: false
        )
        begin(
            curveId: curveId,
            trigger: syntheticTrigger,
            baselineHundredthsGram: baselineHundredthsGram,
            scaleEpoch: scaleEpoch,
            stopSettledAtMs: stopSettledAtMs,
            allowLagLearning: false
        )
    }

    @discardableResult
    public func observeWeight(
        rawHundredthsGram: Int,
        receivedAtMs: Int64,
        scaleEpoch: Int64,
        scaleReady: Bool
    ) -> Status {
        guard var current = session else { return status }
        guard scaleReady else {
            return reject(.scaleDisconnected, settledWeight: peakSettledWeightIfPlausible(current, fromCupLift: false))
        }
        guard scaleEpoch == current.scaleEpoch else {
            return reject(.epochChanged, settledWeight: nil)
        }
        guard receivedAtMs >= current.windowStartMs else {
            return status
        }
        if let last = current.samples.last, receivedAtMs <= last.timestampMs {
            return status
        }

        let net = rawHundredthsGram - current.baselineHundredthsGram
        // Reject cup removal or sharp negative drop from lag learning, while preserving any plausible
        // peak weight dripped BEFORE the cup was lifted.
        if net < (current.peakNetHundredthsGram - Self.cupRemovalDropThresholdHundredthsGram)
            || net < (current.trigger.netAtTriggerHundredthsGram - Self.belowStopDropThresholdHundredthsGram) {
            return reject(
                .cupRemovedOrNegativeJump,
                settledWeight: peakSettledWeightIfPlausible(current, fromCupLift: true)
            )
        }

        let dripSoFar = net - current.trigger.netAtTriggerHundredthsGram
        if dripSoFar > Self.maxPlausibleDripHundredthsGram {
            return reject(.abnormalDripTooLarge, settledWeight: nil)
        }

        if net > current.peakNetHundredthsGram {
            current.peakNetHundredthsGram = net
            current.peakAtMs = receivedAtMs
        }
        current.samples.append(VolumetricRateCalculator.Sample(timestampMs: receivedAtMs, netHundredthsGram: net))
        session = current

        if receivedAtMs >= current.deadlineMs {
            return finalize(current, nowMs: receivedAtMs)
        }
        return status
    }

    @discardableResult
    public func tick(nowMs: Int64) -> Status {
        guard let current = session else { return status }
        guard nowMs >= current.deadlineMs else { return status }
        return finalize(current, nowMs: nowMs)
    }

    @discardableResult
    public func cancel() -> PostStopDripResolution? {
        guard let current = session else { return nil }
        let fallback = peakSettledWeightIfPlausible(current, fromCupLift: false)
        _ = reject(.cancelled, settledWeight: fallback)
        return lastResolution
    }

    public func reset() {
        session = nil
        lastResolution = nil
        status = .idle
    }

    private func reject(
        _ reason: RejectionReason,
        settledWeight: PostStopSettledWeight? = nil
    ) -> Status {
        session = nil
        lastResolution = PostStopDripResolution(
            observation: nil,
            settledWeight: settledWeight,
            rejectionReason: reason
        )
        status = .rejected(reason)
        return status
    }

    private func peakSettledWeightIfPlausible(
        _ current: Session,
        fromCupLift: Bool
    ) -> PostStopSettledWeight? {
        guard !current.samples.isEmpty else { return nil }
        let drip = current.peakNetHundredthsGram - current.trigger.netAtTriggerHundredthsGram
        guard drip > 0, drip <= Self.maxPlausibleDripHundredthsGram else { return nil }
        return PostStopSettledWeight(
            curveId: current.curveId,
            stopAtMs: current.trigger.triggeredAtMs,
            settledAtMs: current.peakAtMs,
            netAtStopHundredthsGram: current.trigger.netAtTriggerHundredthsGram,
            settledNetHundredthsGram: current.peakNetHundredthsGram,
            settledRawHundredthsGram: current.peakNetHundredthsGram + current.baselineHundredthsGram,
            actualDripHundredthsGram: drip,
            settledFromPeakBeforeCupRemoval: fromCupLift
        )
    }

    private func finalize(_ current: Session, nowMs: Int64) -> Status {
        let minSampleTime = current.windowStartMs + Self.minSettledElapsedMs
        let settledCandidates = current.samples.filter { $0.timestampMs >= minSampleTime }
        guard let lastSample = settledCandidates.last else {
            return reject(
                .insufficientSettledSamples,
                settledWeight: peakSettledWeightIfPlausible(current, fromCupLift: false)
            )
        }

        let tailCutoff = lastSample.timestampMs - Self.tailAveragingWindowMs
        let tailSamples = settledCandidates.filter { $0.timestampMs >= tailCutoff }
        let settledNet: Int
        if tailSamples.isEmpty {
            settledNet = lastSample.netHundredthsGram
        } else {
            let sum = tailSamples.reduce(Int64(0)) { $0 + Int64($1.netHundredthsGram) }
            settledNet = Int((Double(sum) / Double(tailSamples.count)).rounded())
        }

        let actualDrip = settledNet - current.trigger.netAtTriggerHundredthsGram
        if actualDrip < 0 {
            return reject(
                .cupRemovedOrNegativeJump,
                settledWeight: peakSettledWeightIfPlausible(current, fromCupLift: true)
            )
        }
        if actualDrip > Self.maxPlausibleDripHundredthsGram {
            return reject(.abnormalDripTooLarge, settledWeight: nil)
        }

        let settledAtMs = max(lastSample.timestampMs, nowMs)
        let settledWeight = PostStopSettledWeight(
            curveId: current.curveId,
            stopAtMs: current.trigger.triggeredAtMs,
            settledAtMs: settledAtMs,
            netAtStopHundredthsGram: current.trigger.netAtTriggerHundredthsGram,
            settledNetHundredthsGram: settledNet,
            settledRawHundredthsGram: settledNet + current.baselineHundredthsGram,
            actualDripHundredthsGram: actualDrip,
            settledFromPeakBeforeCupRemoval: false
        )

        guard current.allowLagLearning else {
            return reject(.insufficientFlowRate, settledWeight: settledWeight)
        }

        let rate = current.trigger.rateHundredthsGramPerSecond
        guard rate.isFinite, rate >= Self.minFlowRateHundredthsGramPerSecond else {
            return reject(.insufficientFlowRate, settledWeight: settledWeight)
        }

        let impliedRaw = (Double(actualDrip) / rate) * 1_000.0
        guard impliedRaw.isFinite, impliedRaw >= 0 else {
            return reject(.abnormalImpliedLag, settledWeight: settledWeight)
        }
        let impliedLagMs = Int64(impliedRaw.rounded())
        if impliedLagMs > Self.maxPlausibleImpliedLagMs {
            return reject(.abnormalImpliedLag, settledWeight: settledWeight)
        }

        let overshoot = settledNet - current.trigger.targetHundredthsGram
        let observation = PostStopDripObservation(
            curveId: current.curveId,
            stopAtMs: current.trigger.triggeredAtMs,
            settledAtMs: settledAtMs,
            targetHundredthsGram: current.trigger.targetHundredthsGram,
            netAtStopHundredthsGram: current.trigger.netAtTriggerHundredthsGram,
            settledNetHundredthsGram: settledNet,
            actualDripHundredthsGram: actualDrip,
            overshootHundredthsGram: overshoot,
            rateAtStopHundredthsGramPerSecond: rate,
            impliedLagMs: impliedLagMs,
            baselineHundredthsGram: current.baselineHundredthsGram
        )
        session = nil
        lastResolution = PostStopDripResolution(
            observation: observation,
            settledWeight: settledWeight,
            rejectionReason: nil
        )
        status = .completed(observation)
        return status
    }
}
