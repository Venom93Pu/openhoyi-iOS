import Foundation
import HoyiData

/// Validated strict 3-slot automatic shot review (`good`, `deviation`, `nextCup`).
public struct ShotReviewThreeSlot: Equatable, Hashable, Sendable {
    public let good: String
    public let deviation: String
    public let nextCup: String
    public let joinedText: String

    public init(good: String, deviation: String, nextCup: String, joinedText: String) {
        self.good = good
        self.deviation = deviation
        self.nextCup = nextCup
        self.joinedText = joinedText
    }
}

/// Measured-telemetry-only wire payload sent to the active/designated model for automatic 3-line shot review.
/// Strictly contains ZERO user notes, bean names, dose, curve names, shot IDs, timestamps, or lever opening data.
public struct ShotReviewWirePayload: Equatable, Sendable, CustomStringConvertible {
    public let jsonString: String
    public let thinnedPointCount: Int
    public let originalPointCount: Int
    public let systemPrompt: String
    public let userPrompt: String

    public init(
        jsonString: String,
        thinnedPointCount: Int,
        originalPointCount: Int,
        systemPrompt: String,
        userPrompt: String
    ) {
        self.jsonString = jsonString
        self.thinnedPointCount = thinnedPointCount
        self.originalPointCount = originalPointCount
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
    }

    public var description: String {
        "ShotReviewWirePayload(points=\(thinnedPointCount)/\(originalPointCount), bytes=\(jsonString.utf8.count))"
    }
}

/// Pure eligibility, non-interpolated thinning (`<= 96` measured points), zero-PII wire encoding,
/// and strict 3-slot JSON parsing for multi-provider automatic shot reviews.
public enum ShotReviewWire {
    public static let maxPoints = 96
    public static let maxSlotChars = ShotReviewAttemptsStore.maxSlotChars // 115
    public static let maxTotalChars = ShotReviewAttemptsStore.maxResponseChars // 360

    private static let requiredKeys: Set<String> = ["good", "deviation", "nextCup"]

    public static let systemPrompt: String = """
    You are an espresso and pour-over extraction analyst reviewing strictly measured telemetry from a single completed coffee extraction.
    Rules:
    1. Output ONLY one valid JSON object with exact keys: "good", "deviation", "nextCup".
    2. Each value must be a single line (no newlines or control characters), concise, 1 to 115 UTF-16 characters, and combined length with newlines <= 360 characters.
    3. Ground every observation strictly in the measured telemetry (time, pressure, machine flow, water volume, brew temperature, and optional scale beverage weight/flow).
    4. Never invent bean names, roast levels, dose weights, grind numbers, or curve names.
    5. No markdown fences, no commentary outside the JSON object.
    """

    // MARK: - Eligibility

    public static func eligible(
        shotId: String,
        status: ShotStatus,
        observedRunning: Bool,
        machineTimingInterrupted: Bool?,
        pointsCount: Int,
        isMockMode: Bool = false
    ) -> Bool {
        guard !isMockMode,
              ExtractionSamplesProjection.isValidShotId(shotId),
              status == .ended,
              observedRunning,
              machineTimingInterrupted != true,
              pointsCount > 0 else {
            return false
        }
        return true
    }

    public static func eligible(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        isMockMode: Bool = false
    ) -> Bool {
        eligible(
            shotId: entry.id,
            status: entry.status,
            observedRunning: entry.observedRunning,
            machineTimingInterrupted: entry.machineTimingInterrupted,
            pointsCount: points.count,
            isMockMode: isMockMode
        )
    }

    public static func eligible(
        observation: BrewJournalObservation,
        points: [ShotPoint],
        isMockMode: Bool = false
    ) -> Bool {
        let observedRunning = observation.elapsedMs != nil
            || observation.endedAtMs != nil
            || observation.observedMachineElapsedSeconds != nil
            || !points.isEmpty
        return eligible(
            shotId: observation.id,
            status: observation.status,
            observedRunning: observedRunning,
            machineTimingInterrupted: observation.machineTimingInterrupted,
            pointsCount: points.count,
            isMockMode: isMockMode
        )
    }

    // MARK: - Non-Interpolated Equidistant Thinning (<= 96 Points)

    /// Selects at most `maxPoints` (`<= 96`) real measured `ShotPoint`s without interpolation,
    /// strictly preserving the first and last recorded points in chronological order.
    public static func thinPoints(_ points: [ShotPoint], maxPoints: Int = Self.maxPoints) -> [ShotPoint] {
        let cap = max(2, min(Self.maxPoints, maxPoints))
        guard points.count > cap else {
            return points
        }
        let n = points.count
        var result: [ShotPoint] = []
        result.reserveCapacity(cap)
        var lastIndex = -1
        for i in 0..<cap {
            let numerator = i * (n - 1)
            let denominator = cap - 1
            let rawIdx = (numerator + denominator / 2) / denominator
            let idx = min(n - 1, max(lastIndex + 1, rawIdx))
            result.append(points[idx])
            lastIndex = idx
        }
        if lastIndex != n - 1 {
            result[result.count - 1] = points[n - 1]
        }
        return result
    }

    // MARK: - Measured-Only Wire Payload Builder (Zero PII / Notes / Bean / Curve / ID / Lever)

    public static func buildPayload(
        points: [ShotPoint],
        beverageWeightAvailable: Bool? = nil,
        estimatedScaleFlowAvailable: Bool? = nil
    ) throws -> ShotReviewWirePayload {
        guard !points.isEmpty else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let thinned = thinPoints(points, maxPoints: maxPoints)
        let includeBeverage = beverageWeightAvailable ?? thinned.contains(where: { $0.beverageHundredthsGram != nil })
        let includeScaleFlow = estimatedScaleFlowAvailable ?? thinned.contains(where: { $0.scaleFlowHundredths != nil })

        var columns: [String] = [
            "elapsedMs",
            "pressureBar",
            "machineFlowMlPerSecond",
            "waterMl",
            "temperatureC",
        ]
        if includeBeverage {
            columns.append("beverageWeightGrams")
        }
        if includeScaleFlow {
            columns.append("estimatedScaleFlowGramsPerSecond")
        }

        let rows: [[Any]] = thinned.map { point in
            var row: [Any] = [
                NSNumber(value: point.elapsedMs),
                NSNumber(value: Double(point.pressureTenthsBar) / 10.0),
                NSNumber(value: Double(point.machineFlowTenthsMlPerSecond) / 10.0),
                NSNumber(value: Double(point.waterTenthsMl) / 10.0),
                NSNumber(value: Double(point.displayTemperatureHundredthsC) / 100.0),
            ]
            if includeBeverage {
                row.append(point.beverageHundredthsGram.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull())
            }
            if includeScaleFlow {
                row.append(point.scaleFlowHundredths.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull())
            }
            return row
        }

        let root: [String: Any] = [
            "dataOnly": true,
            "originalPointCount": points.count,
            "pointCount": thinned.count,
            "beverageWeightAvailable": includeBeverage,
            "estimatedScaleFlowAvailable": includeScaleFlow,
            "columns": columns,
            "rows": rows,
        ]

        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw AiFailure(kind: .protocol)
        }

        let userPrompt = "Measured extraction telemetry JSON (data only):\n\(jsonString)"
        return ShotReviewWirePayload(
            jsonString: jsonString,
            thinnedPointCount: thinned.count,
            originalPointCount: points.count,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt
        )
    }

    // MARK: - Strict 3-Slot JSON Parser (Zero Truncation)

    /// Strictly parses `{"good":"...","deviation":"...","nextCup":"..."}`:
    /// - Rejects duplicate JSON keys, missing keys, extra keys, non-string values.
    /// - Rejects multi-line strings, control/BiDi scalars, empty slots, any slot `> 115` UTF-16 chars,
    ///   or joined text `> 360` UTF-16 chars — NEVER truncates!
    public static func parseThreeSlotJSON(_ raw: String) -> ShotReviewThreeSlot? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= AiChatPolicy.maxShotReviewResponseBytes else {
            return nil
        }
        guard (try? DomainCurveProposalValidator.hasDuplicateJSONKeys(trimmed, onlyForScreenshotOperation: false)) == false else {
            return nil
        }
        guard let data = trimmed.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let obj = parsed as? [String: Any],
              Set(obj.keys) == requiredKeys else {
            return nil
        }

        guard let good = requireExactString(obj["good"]),
              let deviation = requireExactString(obj["deviation"]),
              let nextCup = requireExactString(obj["nextCup"]) else {
            return nil
        }

        // Strict zero-truncation validation aligned with ShotReviewAttemptsStore.validateThreeSlotReview.
        guard let joined = try? ShotReviewAttemptsStore.validateThreeSlotReview(
            good: good,
            deviation: deviation,
            nextCup: nextCup
        ) else {
            return nil
        }

        return ShotReviewThreeSlot(
            good: good,
            deviation: deviation,
            nextCup: nextCup,
            joinedText: joined
        )
    }

    private static func requireExactString(_ raw: Any?) -> String? {
        guard let raw, type(of: raw) == String.self || (raw is NSString && !(raw is NSNumber)),
              let str = raw as? String else {
            return nil
        }
        return str
    }
}
