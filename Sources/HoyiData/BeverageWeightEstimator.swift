import Foundation

/// Single estimated or tare-confirmed net beverage weight sample for display and shot recording.
///
/// Display/recording only: never grants tare, pump-stop, or extraction-start authority.
public struct BeverageWeightSample: Equatable, Hashable, Sendable {
    public let hundredthsGram: Int
    public let source: BeverageWeightSource
    public let segmentId: Int

    public init(
        hundredthsGram: Int,
        source: BeverageWeightSource,
        segmentId: Int = 0
    ) {
        self.hundredthsGram = hundredthsGram
        self.source = source
        self.segmentId = segmentId
    }
}

/// Display/recording only. Never sends tare, stops a pump, or grants an extraction permit.
///
/// Matches upstream `BeverageWeightEstimator.kt` semantics line-for-line:
/// - A `scaleEpoch` change breaks the segment (`segmentId += 1`, returns `nil` gap).
/// - Missing fresh raw reading (`freshRaw == nil`) returns `nil` without forging `0`.
/// - Confirmed tare baseline (`confirmedNet != nil`) takes priority without waiting 2 s;
///   switching from `.estimated` to `.confirmed` breaks the segment (`segmentId += 1`, returns `nil`).
/// - Losing confirmed proof after `.confirmed` breaks the segment (`segmentId += 1`, returns `nil`).
/// - Without confirmed net weight, waits until `elapsedMs >= 2_000` before capturing a fallback
///   baseline and emitting `.estimated`.
/// - A late zero/tare (`old > 80 && (-50...50).contains(freshRaw)`) refreshes the baseline,
///   increments `segmentId`, and returns `nil` to leave an explicit chart/AI gap.
public final class BeverageWeightEstimator {
    private var segmentId: Int = 0
    private var epoch: Int64?
    private var baseline: Int?
    private var lastSource: BeverageWeightSource?

    public init() {}

    /// Resets all segment, epoch, baseline, and provenance state for a new shot or mode switch.
    public func reset() {
        segmentId = 0
        epoch = nil
        baseline = nil
        lastSource = nil
    }

    public func observe(
        elapsedMs: Int64,
        freshRaw: Int?,
        scaleEpoch: Int64,
        confirmedNet: Int?
    ) -> BeverageWeightSample? {
        if let previousEpoch = epoch, previousEpoch != scaleEpoch {
            epoch = scaleEpoch
            baseline = nil
            lastSource = nil
            segmentId += 1
            // A reconnect/tare changes coordinates. Keep an explicit gap before a new estimate.
            return nil
        }
        epoch = scaleEpoch
        guard let freshRaw else { return nil }
        if let confirmedNet {
            if lastSource == .estimated {
                lastSource = .confirmed
                baseline = nil
                segmentId += 1
                return nil
            }
            lastSource = .confirmed
            return BeverageWeightSample(
                hundredthsGram: max(0, confirmedNet),
                source: .confirmed,
                segmentId: segmentId
            )
        }
        if lastSource == .confirmed {
            lastSource = nil
            baseline = nil
            segmentId += 1
            return nil // Never silently reinterpret lost proof as the same continuous segment.
        }
        // The existing no-target automatic tare happens around 1.5 s. Like the official App,
        // begin the fallback baseline after 2 s; this is an estimate, NOT a tare acknowledgement.
        if elapsedMs < 2_000 { return nil }
        if let old = baseline, old > 80, (-50...50).contains(freshRaw) {
            baseline = freshRaw
            lastSource = .estimated
            segmentId += 1
            return nil // Late zero/tare: break the line rather than connect different coordinates.
        }
        if baseline == nil {
            baseline = freshRaw
        }
        lastSource = .estimated
        let delta64 = Int64(freshRaw) - Int64(baseline!)
        let clamped = Int(min(max(delta64, 0), Int64(Int.max)))
        return BeverageWeightSample(
            hundredthsGram: clamped,
            source: .estimated,
            segmentId: segmentId
        )
    }
}
