import Foundation
import HoyiSession

/// Per-curve adaptive stop-lag state learned from read-only post-stop drip observations.
public struct AdaptiveStopLagEntry: Codable, Equatable, Hashable, Sendable {
    public let curveId: String
    /// Learned moving-average pump-to-cup lag in milliseconds, strictly clamped to `[150, 2500]`.
    public var learnedLagMs: Int64
    public var sampleCount: Int
    /// Sliding window of recent accepted lag samples (max 6) used for moving-average smoothing.
    public var recentLagSamplesMs: [Int64]
    public var lastOvershootHundredthsGram: Int
    public var lastSettledWeightHundredthsGram: Int
    public var lastDripHundredthsGram: Int
    public var updatedAtMs: Int64

    public init(
        curveId: String,
        learnedLagMs: Int64,
        sampleCount: Int,
        recentLagSamplesMs: [Int64],
        lastOvershootHundredthsGram: Int,
        lastSettledWeightHundredthsGram: Int,
        lastDripHundredthsGram: Int,
        updatedAtMs: Int64
    ) {
        self.curveId = curveId
        self.learnedLagMs = min(
            max(learnedLagMs, PredictiveStopConfiguration.minLagMs),
            PredictiveStopConfiguration.maxLagMs
        )
        self.sampleCount = max(0, sampleCount)
        self.recentLagSamplesMs = recentLagSamplesMs
        self.lastOvershootHundredthsGram = lastOvershootHundredthsGram
        self.lastSettledWeightHundredthsGram = lastSettledWeightHundredthsGram
        self.lastDripHundredthsGram = lastDripHundredthsGram
        self.updatedAtMs = updatedAtMs
    }
}

public enum AdaptiveStopLagRejectionReason: String, Equatable, Hashable, Sendable {
    case emptyCurveId = "EMPTY_CURVE_ID"
    case negativeOrCupRemoved = "NEGATIVE_OR_CUP_REMOVED"
    case abnormalDripTooLarge = "ABNORMAL_DRIP_TOO_LARGE"
    case abnormalOvershootTooLarge = "ABNORMAL_OVERSHOOT_TOO_LARGE"
    case insufficientFlowRate = "INSUFFICIENT_FLOW_RATE"
    case abnormalImpliedLag = "ABNORMAL_IMPLIED_LAG"
}

public enum AdaptiveStopLagRecordOutcome: Equatable, Sendable {
    case accepted(AdaptiveStopLagEntry)
    case rejected(AdaptiveStopLagRejectionReason)
}

public enum AdaptiveStopLagStoreError: Error, Equatable, Sendable {
    case persistenceFailed(String)
}

/// Sandbox-isolated, per-curve persistent adaptive stop-lag store (`<sandbox>/files/adaptive_stop_lag_v1.json`).
///
/// Updates each curve's `learnedLagMs` via a bounded moving average strictly clamped to `[150, 2500] ms`,
/// while rejecting negative cup-removal jumps and extreme outlier readings without corrupting learned state.
public actor AdaptiveStopLagStore {
    public static let fileName = "adaptive_stop_lag_v1.json"
    public static let schemaVersion = 1
    public static let minLagMs: Int64 = PredictiveStopConfiguration.minLagMs
    public static let maxLagMs: Int64 = PredictiveStopConfiguration.maxLagMs
    public static let movingAverageWindowSize: Int = 6
    public static let maxAcceptedDripHundredthsGram: Int = PostStopDripObserver.maxPlausibleDripHundredthsGram
    public static let maxAcceptedAbsOvershootHundredthsGram: Int = 1_500 // 15.0 g
    public static let maxAcceptedImpliedLagMs: Int64 = PostStopDripObserver.maxPlausibleImpliedLagMs
    public static let minFlowRateHundredthsGramPerSecond: Double = PostStopDripObserver.minFlowRateHundredthsGramPerSecond

    private struct StorageDocument: Codable {
        let schemaVersion: Int
        let entries: [AdaptiveStopLagEntry]
    }

    public nonisolated let fileURL: URL
    private var entriesByCurveId: [String: AdaptiveStopLagEntry] = [:]

    public init(sandbox: StorageSandbox) {
        self.init(fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName))
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
        self.entriesByCurveId = Self.loadEntries(from: self.fileURL)
    }

    public func entry(for curveId: String) -> AdaptiveStopLagEntry? {
        entriesByCurveId[curveId]
    }

    public func allEntries() -> [String: AdaptiveStopLagEntry] {
        entriesByCurveId
    }

    public func effectiveLagMs(
        for curveId: String,
        defaultLagMs: Int64 = PredictiveStopConfiguration.defaultLagMs
    ) -> Int64 {
        let fallback = Self.clampLagMs(defaultLagMs)
        guard let existing = entriesByCurveId[curveId], existing.sampleCount > 0 else {
            return fallback
        }
        return Self.clampLagMs(existing.learnedLagMs)
    }

    /// Validates and folds a completed post-stop drip observation into the curve's moving-average lag bucket.
    /// Rejects cup-removal negative jumps and abnormal extremes without mutating stored data.
    @discardableResult
    public func recordObservation(
        _ observation: PostStopDripObservation,
        nowMs: Int64
    ) throws -> AdaptiveStopLagRecordOutcome {
        let curveId = observation.curveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !curveId.isEmpty else {
            return .rejected(.emptyCurveId)
        }
        guard observation.actualDripHundredthsGram >= 0,
              observation.settledNetHundredthsGram >= observation.netAtStopHundredthsGram else {
            return .rejected(.negativeOrCupRemoved)
        }
        guard observation.actualDripHundredthsGram <= Self.maxAcceptedDripHundredthsGram else {
            return .rejected(.abnormalDripTooLarge)
        }
        guard abs(observation.overshootHundredthsGram) <= Self.maxAcceptedAbsOvershootHundredthsGram else {
            return .rejected(.abnormalOvershootTooLarge)
        }
        guard observation.rateAtStopHundredthsGramPerSecond.isFinite,
              observation.rateAtStopHundredthsGramPerSecond >= Self.minFlowRateHundredthsGramPerSecond else {
            return .rejected(.insufficientFlowRate)
        }
        guard observation.impliedLagMs >= 0,
              observation.impliedLagMs <= Self.maxAcceptedImpliedLagMs else {
            return .rejected(.abnormalImpliedLag)
        }

        let clampedSampleLag = Self.clampLagMs(observation.impliedLagMs)
        var recent = entriesByCurveId[curveId]?.recentLagSamplesMs ?? []
        recent.append(clampedSampleLag)
        if recent.count > Self.movingAverageWindowSize {
            recent.removeFirst(recent.count - Self.movingAverageWindowSize)
        }
        let sum = recent.reduce(Int64(0), +)
        let averageLag = Self.clampLagMs(Int64((Double(sum) / Double(recent.count)).rounded()))
        let nextCount = (entriesByCurveId[curveId]?.sampleCount ?? 0) + 1

        let updated = AdaptiveStopLagEntry(
            curveId: curveId,
            learnedLagMs: averageLag,
            sampleCount: nextCount,
            recentLagSamplesMs: recent,
            lastOvershootHundredthsGram: observation.overshootHundredthsGram,
            lastSettledWeightHundredthsGram: observation.settledNetHundredthsGram,
            lastDripHundredthsGram: observation.actualDripHundredthsGram,
            updatedAtMs: nowMs
        )
        entriesByCurveId[curveId] = updated
        try persist()
        return .accepted(updated)
    }

    public func reset(curveId: String) throws {
        guard entriesByCurveId.removeValue(forKey: curveId) != nil else { return }
        try persist()
    }

    public func resetAll() throws {
        guard !entriesByCurveId.isEmpty else { return }
        entriesByCurveId.removeAll()
        try persist()
    }

    // MARK: - Private helpers

    private static func clampLagMs(_ value: Int64) -> Int64 {
        min(max(value, minLagMs), maxLagMs)
    }

    private func persist() throws {
        let sortedEntries = entriesByCurveId.values.sorted { $0.curveId < $1.curveId }
        let doc = StorageDocument(schemaVersion: Self.schemaVersion, entries: sortedEntries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(doc) else {
            throw AdaptiveStopLagStoreError.persistenceFailed("failed to encode adaptive stop lag JSON")
        }
        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw AdaptiveStopLagStoreError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
    }

    private static func loadEntries(from url: URL) -> [String: AdaptiveStopLagEntry] {
        guard let data = try? DurableFileStore.readData(at: url),
              let doc = try? JSONDecoder().decode(StorageDocument.self, from: data),
              doc.schemaVersion == schemaVersion else {
            return [:]
        }
        var map: [String: AdaptiveStopLagEntry] = [:]
        map.reserveCapacity(doc.entries.count)
        for raw in doc.entries {
            let key = raw.curveId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let clampedRecent = raw.recentLagSamplesMs
                .suffix(movingAverageWindowSize)
                .map { clampLagMs($0) }
            let sanitized = AdaptiveStopLagEntry(
                curveId: key,
                learnedLagMs: clampLagMs(raw.learnedLagMs),
                sampleCount: max(raw.sampleCount, clampedRecent.count),
                recentLagSamplesMs: clampedRecent,
                lastOvershootHundredthsGram: raw.lastOvershootHundredthsGram,
                lastSettledWeightHundredthsGram: raw.lastSettledWeightHundredthsGram,
                lastDripHundredthsGram: raw.lastDripHundredthsGram,
                updatedAtMs: raw.updatedAtMs
            )
            map[key] = sanitized
        }
        return map
    }
}
