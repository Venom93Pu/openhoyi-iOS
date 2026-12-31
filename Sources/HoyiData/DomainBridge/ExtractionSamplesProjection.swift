import Foundation

/// Shared fixed-12-column read-only extraction sample projection for M5b (`HoyiAI`) and
/// M5c (`HoyiNetwork` Open MCP).
///
/// Guarantees wire stability across `ShotHistoryStore` `v1..v5`: the 10th TSV column
/// (`leverOpeningPercent`) is never appended to the 12-column wire projection, and row-aligned
/// dynamic trimming strictly enforces `<= 32,000` characters without ever cutting mid-row.
public enum ExtractionSamplesProjection {
    public static let maxOutputChars = 32_000
    public static let maxLimit = 500
    public static let maxPoints = ShotHistoryStore.maxPoints

    public static let columns: [String] = [
        "elapsedMs",
        "pressureBar",
        "machineFlowMlPerSecond",
        "waterMl",
        "temperatureC",
        "scaleWeightGrams",
        "estimatedScaleFlowGramsPerSecond",
        "brewing",
        "statusBits",
        "beverageWeightGrams",
        "beverageWeightSource",
        "beverageSegmentId",
    ]

    private static let shotIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9-]{1,64}\z"#)

    public static func isValidShotId(_ id: String) -> Bool {
        guard !id.contains("\n"), !id.contains("\r") else { return false }
        return StrictJSON.matches(shotIdRegex, id)
    }

    public static func read(
        shotId: String,
        offset: Int = 0,
        limit: Int = maxLimit,
        observations: () throws -> [BrewJournalObservation],
        loadSamples: (String) throws -> [ShotPoint],
        selectedHistoryId: String? = nil,
        authorizedShotId: String? = nil,
        curve: ShotPhysicsCurveReference? = nil
    ) -> String {
        guard isValidShotId(shotId),
              (0...maxPoints).contains(offset),
              (1...maxLimit).contains(limit) else {
            return statusJSON("invalid_arguments")
        }
        do {
            guard try isAllowed(
                shotId: shotId,
                observations: observations,
                selectedHistoryId: selectedHistoryId,
                authorizedShotId: authorizedShotId
            ) else {
                return statusJSON("not_found")
            }
            let points = try loadSamples(shotId)
            return points.isEmpty
                ? statusJSON("samples_unavailable")
                : page(shotId: shotId, points: points, offset: offset, limit: limit, curve: curve)
        } catch {
            return statusJSON("unavailable")
        }
    }

    public static func readAsync(
        shotId: String,
        offset: Int = 0,
        limit: Int = maxLimit,
        observations: () async throws -> [BrewJournalObservation],
        loadSamples: (String) async throws -> [ShotPoint],
        selectedHistoryId: String? = nil,
        authorizedShotId: String? = nil,
        curve: ShotPhysicsCurveReference? = nil
    ) async -> String {
        guard isValidShotId(shotId),
              (0...maxPoints).contains(offset),
              (1...maxLimit).contains(limit) else {
            return statusJSON("invalid_arguments")
        }
        do {
            let allowed: Bool
            if let selectedHistoryId {
                allowed = shotId == selectedHistoryId
            } else if let authorizedShotId, shotId == authorizedShotId {
                allowed = true
            } else {
                allowed = try await observations().contains { $0.id == shotId }
            }
            guard allowed else {
                return statusJSON("not_found")
            }
            let points = try await loadSamples(shotId)
            return points.isEmpty
                ? statusJSON("samples_unavailable")
                : page(shotId: shotId, points: points, offset: offset, limit: limit, curve: curve)
        } catch {
            return statusJSON("unavailable")
        }
    }

    public static func page(
        shotId: String,
        points: [ShotPoint],
        offset: Int,
        limit: Int,
        curve: ShotPhysicsCurveReference? = nil
    ) -> String {
        let clampedOffset = min(max(offset, 0), points.count)
        let clampedLimit = min(max(limit, 1), maxLimit)
        var selected = points.dropFirst(clampedOffset).prefix(clampedLimit).map(rowArray)
        let physicsSummary = ShotPhysicsDiagnostics.analyze(points: points, curve: curve).summary
        let physicsObject = DomainReadOnlyQuery.physicsDiagnosticsObject(physicsSummary)

        func build() -> String {
            let end = clampedOffset + selected.count
            let more = end < points.count
            let root: [String: Any] = [
                "status": "available",
                "dataOnly": true,
                "shotId": shotId,
                "valueKind": "saved_historical_observations_not_current_status",
                "timeBasis": "elapsedMs is monotonic offset from sample-series start, not machine extraction timer",
                "sampling": "Stored observations only; recorder may thin at 2000 points. No interpolation or reconstruction.",
                "scaleEvidence": "scaleWeightGrams is raw scale weight, not necessarily this cup net weight. beverageWeightGrams carries source and segment; do not connect across beverageSegmentId.",
                ShotPhysicsSummary.JSONKey.physicsDiagnostics: physicsObject,
                "columns": columns,
                "rows": selected,
                "offset": clampedOffset,
                "total": points.count,
                "truncated": more,
                "nextOffset": (more && !selected.isEmpty) ? end : NSNull(),
            ]
            return DomainReadOnlyQuery.serializeObject(root)
        }

        let encoded = build()
        if encoded.utf16.count <= maxOutputChars {
            return encoded
        }

        // Binary-search the largest whole-row count fitting within 32,000 characters.
        var low = 0
        var high = selected.count
        var best = ""
        let allRows = selected
        while low < high {
            let mid = (low + high + 1) / 2
            selected = Array(allRows.prefix(mid))
            let candidate = build()
            if candidate.utf16.count <= maxOutputChars {
                best = candidate
                low = mid
            } else {
                high = mid - 1
            }
        }
        if !best.isEmpty {
            return best
        }
        selected = []
        return build()
    }

    private static func isAllowed(
        shotId: String,
        observations: () throws -> [BrewJournalObservation],
        selectedHistoryId: String?,
        authorizedShotId: String?
    ) throws -> Bool {
        if let selectedHistoryId {
            return shotId == selectedHistoryId
        }
        if let authorizedShotId, shotId == authorizedShotId {
            return true
        }
        return try observations().contains { $0.id == shotId }
    }

    private static func rowArray(_ point: ShotPoint) -> [Any] {
        [
            NSNumber(value: point.elapsedMs),
            NSNumber(value: Double(point.pressureTenthsBar) / 10.0),
            NSNumber(value: Double(point.machineFlowTenthsMlPerSecond) / 10.0),
            NSNumber(value: Double(point.waterTenthsMl) / 10.0),
            NSNumber(value: Double(point.displayTemperatureHundredthsC) / 100.0),
            point.weightHundredthsGram.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull(),
            point.scaleFlowHundredths.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull(),
            point.brewing.map { NSNumber(value: $0) } ?? NSNull(),
            point.statusBits.map { NSNumber(value: $0) } ?? NSNull(),
            point.beverageHundredthsGram.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull(),
            point.beverageSource?.rawValue ?? NSNull(),
            point.beverageSegmentId.map { NSNumber(value: $0) } ?? NSNull(),
        ]
    }

    private static func statusJSON(_ status: String) -> String {
        DomainReadOnlyQuery.serializeObject(["status": status, "dataOnly": true])
    }
}
