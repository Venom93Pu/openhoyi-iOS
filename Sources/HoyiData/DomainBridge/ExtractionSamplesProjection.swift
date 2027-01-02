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

    public static let compactTelemetryColumns: [String] = [
        "tMs",
        "p",
        "mf",
        "w",
        "temp",
        "sw",
        "sf",
        "bw",
    ]

    /// Compact milestone-preserving columnar telemetry payload for `shot_review_dossier`.
    ///
    /// Preserves first, last, first-drip, peak-pressure, peak-flow, and detected channeling-spike
    /// points while uniformly subsampling shots longer than `maxSamples` so an entire 300–2000 point
    /// extraction fits comfortably under 14 KiB in a single tool call.
    public static func compactColumnarTelemetry(
        points: [ShotPoint],
        maxSamples: Int = 180,
        physicsAnalysis: ShotPhysicsAnalysis? = nil
    ) -> [String: Any] {
        guard !points.isEmpty else {
            return [
                "samplingStrategy": "empty",
                "totalRawPoints": 0,
                "returnedPoints": 0,
                "columns": compactTelemetryColumns,
                "rows": [] as [[Any]],
            ]
        }

        let effectiveMax = min(max(maxSamples, 2), maxPoints)
        let selectedIndices: [Int]
        let strategy: String

        if points.count <= effectiveMax {
            selectedIndices = Array(0..<points.count)
            strategy = "full"
        } else {
            selectedIndices = selectMilestonePreservingIndices(
                points: points,
                maxSamples: effectiveMax,
                physicsAnalysis: physicsAnalysis
            )
            strategy = "milestone_preserving_uniform"
        }

        let rows: [[Any]] = selectedIndices.map { compactRowArray(points[$0]) }
        return [
            "samplingStrategy": strategy,
            "totalRawPoints": points.count,
            "returnedPoints": rows.count,
            "columns": compactTelemetryColumns,
            "rows": rows,
        ]
    }

    private static func selectMilestonePreservingIndices(
        points: [ShotPoint],
        maxSamples: Int,
        physicsAnalysis: ShotPhysicsAnalysis?
    ) -> [Int] {
        let count = points.count
        let lastIndex = count - 1
        let analysis = physicsAnalysis ?? ShotPhysicsDiagnostics.analyze(points: points)

        func nearestIndex(forElapsedMs targetMs: Int64) -> Int {
            var bestIndex = 0
            var bestDelta = Int64.max
            for idx in 0..<count {
                let delta = abs(points[idx].elapsedMs - targetMs)
                if delta < bestDelta {
                    bestDelta = delta
                    bestIndex = idx
                }
            }
            return bestIndex
        }

        var priorityMilestones: [Int] = []
        var seenMilestones = Set<Int>()
        func addMilestone(_ index: Int?) {
            guard let index, (0..<count).contains(index), seenMilestones.insert(index).inserted else { return }
            priorityMilestones.append(index)
        }

        // 1. Endpoints
        addMilestone(0)
        addMilestone(lastIndex)

        // 2. First drip
        if let firstDripSec = analysis.summary.firstDripSeconds, firstDripSec.isFinite {
            addMilestone(nearestIndex(forElapsedMs: Int64((firstDripSec * 1_000.0).rounded())))
        } else if let fallbackDripIdx = points.firstIndex(where: {
            ($0.beverageHundredthsGram ?? 0) >= ShotPhysicsDiagnostics.firstDripThresholdHundredthsGram
        }) {
            addMilestone(fallbackDripIdx)
        }

        // 3. Peak pressure
        var peakPressureIdx: Int?
        var peakPressureValue = 0
        for idx in 0..<count where points[idx].pressureTenthsBar > peakPressureValue {
            peakPressureValue = points[idx].pressureTenthsBar
            peakPressureIdx = idx
        }
        addMilestone(peakPressureIdx)

        // 4. Peak channeling spike & individual channeling spikes
        if let peakSpikeSec = analysis.summary.peakChannelSpikeSeconds, peakSpikeSec.isFinite {
            addMilestone(nearestIndex(forElapsedMs: Int64((peakSpikeSec * 1_000.0).rounded())))
        }
        for sp in analysis.series where sp.isChannelSpike {
            addMilestone(nearestIndex(forElapsedMs: sp.elapsedMs))
        }

        // 5. Peak machine flow
        var peakFlowIdx: Int?
        var peakFlowValue = 0
        for idx in 0..<count where points[idx].machineFlowTenthsMlPerSecond > peakFlowValue {
            peakFlowValue = points[idx].machineFlowTenthsMlPerSecond
            peakFlowIdx = idx
        }
        addMilestone(peakFlowIdx)

        if maxSamples <= priorityMilestones.count {
            return Array(priorityMilestones.prefix(maxSamples)).sorted()
        }

        // Start from a uniform grid covering [0, lastIndex] with exact `maxSamples` points.
        let step = Double(lastIndex) / Double(maxSamples - 1)
        var selected = Set<Int>()
        selected.reserveCapacity(maxSamples)
        for k in 0..<maxSamples {
            let idx = min(lastIndex, max(0, Int((Double(k) * step).rounded())))
            selected.insert(idx)
        }

        // Replace nearest non-milestone grid indices with any milestone not yet in `selected`.
        let pinned = Set(priorityMilestones)
        for milestone in priorityMilestones where !selected.contains(milestone) {
            var victim: Int?
            var bestDistance = Int.max
            for candidate in selected where !pinned.contains(candidate) {
                let dist = abs(candidate - milestone)
                if dist < bestDistance || (dist == bestDistance && (victim == nil || candidate < victim!)) {
                    bestDistance = dist
                    victim = candidate
                }
            }
            if let victim {
                selected.remove(victim)
                selected.insert(milestone)
            }
        }

        return selected.sorted()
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

    private static func decimalTenths(_ value: Int) -> NSDecimalNumber {
        NSDecimalNumber(
            mantissa: UInt64(value.magnitude),
            exponent: -1,
            isNegative: value < 0
        )
    }

    private static func decimalHundredths(_ value: Int) -> NSDecimalNumber {
        NSDecimalNumber(
            mantissa: UInt64(value.magnitude),
            exponent: -2,
            isNegative: value < 0
        )
    }

    private static func compactRowArray(_ point: ShotPoint) -> [Any] {
        [
            NSNumber(value: point.elapsedMs),
            decimalTenths(point.pressureTenthsBar),
            decimalTenths(point.machineFlowTenthsMlPerSecond),
            decimalTenths(point.waterTenthsMl),
            decimalHundredths(point.displayTemperatureHundredthsC),
            point.weightHundredthsGram.map(decimalHundredths) ?? NSNull(),
            point.scaleFlowHundredths.map(decimalHundredths) ?? NSNull(),
            point.beverageHundredthsGram.map(decimalHundredths) ?? NSNull(),
        ]
    }

    private static func rowArray(_ point: ShotPoint) -> [Any] {
        [
            NSNumber(value: point.elapsedMs),
            decimalTenths(point.pressureTenthsBar),
            decimalTenths(point.machineFlowTenthsMlPerSecond),
            decimalTenths(point.waterTenthsMl),
            decimalHundredths(point.displayTemperatureHundredthsC),
            point.weightHundredthsGram.map(decimalHundredths) ?? NSNull(),
            point.scaleFlowHundredths.map(decimalHundredths) ?? NSNull(),
            point.brewing.map { NSNumber(value: $0) } ?? NSNull(),
            point.statusBits.map { NSNumber(value: $0) } ?? NSNull(),
            point.beverageHundredthsGram.map(decimalHundredths) ?? NSNull(),
            point.beverageSource?.rawValue ?? NSNull(),
            point.beverageSegmentId.map { NSNumber(value: $0) } ?? NSNull(),
        ]
    }

    private static func statusJSON(_ status: String) -> String {
        DomainReadOnlyQuery.serializeObject(["status": status, "dataOnly": true])
    }
}
