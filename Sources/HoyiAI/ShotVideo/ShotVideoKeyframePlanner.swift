import Foundation
import HoyiData

/// Timeline alignment confidence between a recorded extraction video clip and shot telemetry (`elapsedMs`).
///
/// Defined locally in `HoyiAI` to keep telemetry-aligned keyframe planning decoupled from storage models.
public enum ShotVideoTimelineCalibration: String, Codable, Equatable, Hashable, Sendable {
    case calibrated
    case uncalibrated
}

/// Physical extraction milestone associated with a planned video keyframe.
public enum ShotKeyframeMilestone: String, Codable, Equatable, Hashable, Sendable {
    case preWet = "pre_wet"
    case firstDrip = "first_drip"
    case confluence = "confluence"
    case channelSpike = "channel_spike"
    case stageTransition = "stage_transition"
    case midExtraction = "mid_extraction"
    case blonding = "blonding"
    case stopTail = "stop_tail"
    case uncalibratedUniform = "uncalibrated_uniform"
}

/// Single planned video keyframe for either a 3x3/3x2/2x2 contact sheet cell or a high-res detail close-up.
public struct ShotPlannedKeyframe: Codable, Equatable, Hashable, Sendable {
    public let index: Int
    public let videoTimeMs: Int64
    public let shotElapsedMs: Int64?
    public let milestone: ShotKeyframeMilestone
    public let pressureBar: Double?
    public let flowMlPerSec: Double?
    public let beverageWeightGrams: Double?
    public let isAnomalyHighlight: Bool
    public let watermarkLabel: String

    public init(
        index: Int,
        videoTimeMs: Int64,
        shotElapsedMs: Int64?,
        milestone: ShotKeyframeMilestone,
        pressureBar: Double?,
        flowMlPerSec: Double?,
        beverageWeightGrams: Double?,
        isAnomalyHighlight: Bool,
        watermarkLabel: String
    ) {
        self.index = index
        self.videoTimeMs = videoTimeMs
        self.shotElapsedMs = shotElapsedMs
        self.milestone = milestone
        self.pressureBar = pressureBar
        self.flowMlPerSec = flowMlPerSec
        self.beverageWeightGrams = beverageWeightGrams
        self.isAnomalyHighlight = isAnomalyHighlight
        self.watermarkLabel = watermarkLabel
    }
}

/// Deterministic keyframe layout for contact-sheet and detail close-up rendering.
public struct ShotKeyframePlan: Codable, Equatable, Hashable, Sendable {
    public let timelineCalibrated: Bool
    public let gridColumns: Int
    public let gridRows: Int
    public let sheetFrames: [ShotPlannedKeyframe]
    public let detailFrames: [ShotPlannedKeyframe]

    public init(
        timelineCalibrated: Bool,
        gridColumns: Int,
        gridRows: Int,
        sheetFrames: [ShotPlannedKeyframe],
        detailFrames: [ShotPlannedKeyframe]
    ) {
        self.timelineCalibrated = timelineCalibrated
        self.gridColumns = gridColumns
        self.gridRows = gridRows
        self.sheetFrames = sheetFrames
        self.detailFrames = detailFrames
    }
}

/// Pure, deterministic telemetry-aligned keyframe planner for bottomless-portafilter extraction videos.
///
/// Safety & honesty invariants:
/// - In `.calibrated` mode, every candidate physical anchor (`channelSpike`, `firstDrip`, `confluence`,
///   `stageTransition`, `preWet`, `blonding`, `stopTail`) maps via
///   `videoTimeMs = shotElapsedMs - effectiveVideoStartOffsetMs`. Any anchor outside `[0, clipDurationMs]`
///   or outside the valid shot/clip overlap `[max(0, offset), min(shotDurationMs, offset + clipDurationMs)]`
///   is strictly SKIPPED — NEVER clamped to frame 0 or clip end.
/// - Backfills remaining grid slots uniformly within the valid overlap interval, shrinking the grid
///   dynamically to `2x2` (`< 5s`) or `3x2` (`< 9s`) for short clips.
/// - Selects `0...2` high-res detail close-ups (default max `1`: in-range `channelSpike` first).
/// - In `.uncalibrated` mode, samples uniformly across `[5%, 95%]` of `clipDurationMs` with `V+XX.Xs`
///   labels, zero telemetry stamps, zero `[!]` anomaly highlights, and `detailFrames = []`.
public enum ShotVideoKeyframePlanner {
    public static let anchorDedupSeparationMs: Int64 = 1_200
    public static let nearestTelemetryMaxDeltaMs: Int64 = 1_500
    public static let maxDetailFramesHardCap = 2

    private struct CandidateAnchor {
        let shotElapsedMs: Int64
        let videoTimeMs: Int64
        let milestone: ShotKeyframeMilestone
        let priority: Int
        let isAnomalyHighlight: Bool
    }

    public static func plan(
        shotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        calibrationState: ShotVideoTimelineCalibration,
        points: [ShotPoint],
        diagnostics: ShotPhysicsSummary?,
        stageMarkers: [ShotStageMarker] = [],
        maxDetailFrames: Int = 1
    ) -> ShotKeyframePlan {
        guard clipDurationMs > 0 else {
            return ShotKeyframePlan(
                timelineCalibrated: calibrationState == .calibrated,
                gridColumns: 2,
                gridRows: 2,
                sheetFrames: [],
                detailFrames: []
            )
        }

        switch calibrationState {
        case .uncalibrated:
            return buildUncalibratedPlan(clipDurationMs: clipDurationMs)
        case .calibrated:
            let effectiveShotDurationMs = shotDurationMs > 0
                ? shotDurationMs
                : (points.map(\.elapsedMs).max() ?? 0)
            let overlapStartMs = max(Int64(0), effectiveVideoStartOffsetMs)
            let overlapEndMs = min(effectiveShotDurationMs, effectiveVideoStartOffsetMs + clipDurationMs)
            guard overlapEndMs > overlapStartMs else {
                // Zero overlap between clip and shot telemetry: honestly fall back to uncalibrated V+ timestamps.
                return buildUncalibratedPlan(clipDurationMs: clipDurationMs)
            }
            return buildCalibratedPlan(
                shotDurationMs: effectiveShotDurationMs,
                clipDurationMs: clipDurationMs,
                effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
                overlapStartMs: overlapStartMs,
                overlapEndMs: overlapEndMs,
                points: points,
                diagnostics: diagnostics,
                stageMarkers: stageMarkers,
                maxDetailFrames: min(maxDetailFramesHardCap, max(0, maxDetailFrames))
            )
        }
    }

    /// Convenience overload accepting a full `ShotPhysicsAnalysis` directly.
    public static func plan(
        shotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        calibrationState: ShotVideoTimelineCalibration,
        points: [ShotPoint],
        analysis: ShotPhysicsAnalysis?,
        stageMarkers: [ShotStageMarker] = [],
        maxDetailFrames: Int = 1
    ) -> ShotKeyframePlan {
        plan(
            shotDurationMs: shotDurationMs,
            clipDurationMs: clipDurationMs,
            effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
            calibrationState: calibrationState,
            points: points,
            diagnostics: analysis?.summary,
            stageMarkers: stageMarkers,
            maxDetailFrames: maxDetailFrames
        )
    }

    // MARK: - Grid Sizing

    private static func gridLayout(forDurationMs durationMs: Int64) -> (targetCount: Int, columns: Int, rows: Int) {
        if durationMs < 5_000 {
            return (4, 2, 2)
        } else if durationMs < 9_000 {
            return (6, 3, 2)
        } else {
            return (9, 3, 3)
        }
    }

    // MARK: - Calibrated Planning

    private static func buildCalibratedPlan(
        shotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        overlapStartMs: Int64,
        overlapEndMs: Int64,
        points: [ShotPoint],
        diagnostics: ShotPhysicsSummary?,
        stageMarkers: [ShotStageMarker],
        maxDetailFrames: Int
    ) -> ShotKeyframePlan {
        let overlapDurationMs = overlapEndMs - overlapStartMs
        let layout = gridLayout(forDurationMs: overlapDurationMs)
        let sortedPoints = points.sorted { $0.elapsedMs < $1.elapsedMs }

        let anchorDedupMs: Int64 = overlapDurationMs >= 9_000
            ? anchorDedupSeparationMs
            : min(anchorDedupSeparationMs, max(200, overlapDurationMs / Int64(layout.targetCount)))

        // 1. Gather raw physical anchors (strictly skipping anything outside valid overlap & [0, clipDurationMs]).
        var rawCandidates: [CandidateAnchor] = []

        func appendCandidate(
            shotElapsedMs: Int64,
            milestone: ShotKeyframeMilestone,
            priority: Int,
            isAnomalyHighlight: Bool = false
        ) {
            let videoTimeMs = shotElapsedMs - effectiveVideoStartOffsetMs
            guard shotElapsedMs >= overlapStartMs,
                  shotElapsedMs <= overlapEndMs,
                  videoTimeMs >= 0,
                  videoTimeMs <= clipDurationMs else {
                // CRITICAL: Strictly skip out-of-range anchors — NEVER clamp to 0 or clipDurationMs!
                return
            }
            rawCandidates.append(
                CandidateAnchor(
                    shotElapsedMs: shotElapsedMs,
                    videoTimeMs: videoTimeMs,
                    milestone: milestone,
                    priority: priority,
                    isAnomalyHighlight: isAnomalyHighlight
                )
            )
        }

        // Priority 100: Peak transient channeling spike (only when spike count > 0)
        if let diagnostics,
           diagnostics.transientChannelSpikeCount > 0,
           let spikeSec = diagnostics.peakChannelSpikeSeconds,
           spikeSec.isFinite, spikeSec >= 0 {
            appendCandidate(
                shotElapsedMs: Int64((spikeSec * 1_000.0).rounded()),
                milestone: .channelSpike,
                priority: 100,
                isAnomalyHighlight: true
            )
        }

        // Priority 90: First drip, Priority 80: Confluence (firstDrip + 3s)
        if let firstDripSec = diagnostics?.firstDripSeconds,
           firstDripSec.isFinite, firstDripSec >= 0 {
            let firstDripMs = Int64((firstDripSec * 1_000.0).rounded())
            appendCandidate(
                shotElapsedMs: firstDripMs,
                milestone: .firstDrip,
                priority: 90
            )
            appendCandidate(
                shotElapsedMs: firstDripMs + 3_000,
                milestone: .confluence,
                priority: 80
            )
        }

        // Priority 75 (first 2) / 50 (additional): Stage transitions (hardware/advanced markers first, else estimated)
        let transitionTimesMs: [Int64]
        let explicitTransitions = stageMarkers
            .filter { $0.elapsedMs > 0 }
            .map(\.elapsedMs)
            .sorted()
        if !explicitTransitions.isEmpty {
            transitionTimesMs = explicitTransitions
        } else if let estimated = diagnostics?.estimatedStageTransitions {
            transitionTimesMs = estimated
                .filter { $0.stageIndex > 1 && $0.startSeconds.isFinite && $0.startSeconds > 0 }
                .map { Int64(($0.startSeconds * 1_000.0).rounded()) }
                .sorted()
        } else {
            transitionTimesMs = []
        }
        for (idx, elapsedMs) in transitionTimesMs.enumerated() {
            appendCandidate(
                shotElapsedMs: elapsedMs,
                milestone: .stageTransition,
                priority: idx < 2 ? 75 : 50
            )
        }

        // Priority 70: Early pre-wet / pressure build-up
        let preWetMs: Int64
        if let firstBuildUp = sortedPoints.first(where: { $0.pressureTenthsBar >= 10 && $0.elapsedMs >= 500 })?.elapsedMs {
            preWetMs = min(firstBuildUp, 3_500)
        } else {
            preWetMs = Int64((Double(shotDurationMs) * 0.08).rounded())
        }
        appendCandidate(shotElapsedMs: preWetMs, milestone: .preWet, priority: 70)

        // Priority 65: Blonding tail (88% of shot)
        let blondingMs = Int64((Double(shotDurationMs) * 0.88).rounded())
        appendCandidate(shotElapsedMs: blondingMs, milestone: .blonding, priority: 65)

        // Priority 60: Just before stop (98% of shot)
        let stopTailMs = Int64((Double(shotDurationMs) * 0.98).rounded())
        appendCandidate(shotElapsedMs: stopTailMs, milestone: .stopTail, priority: 60)

        // 2. Greedy deduplication by descending priority (breaking ties chronologically).
        let prioritized = rawCandidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            return lhs.shotElapsedMs < rhs.shotElapsedMs
        }

        var selected: [CandidateAnchor] = []
        selected.reserveCapacity(layout.targetCount)
        for candidate in prioritized {
            guard selected.count < layout.targetCount else { break }
            let tooClose = selected.contains { existing in
                abs(existing.shotElapsedMs - candidate.shotElapsedMs) < anchorDedupMs
            }
            if !tooClose {
                selected.append(candidate)
            }
        }

        // 3. Backfill evenly within valid overlap [overlapStartMs, overlapEndMs] up to targetCount.
        if selected.count < layout.targetCount {
            backfillWithinOverlap(
                selected: &selected,
                targetCount: layout.targetCount,
                overlapStartMs: overlapStartMs,
                overlapEndMs: overlapEndMs,
                effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
                clipDurationMs: clipDurationMs
            )
        }

        // 4. Sort chronologically and materialize 1-based ShotPlannedKeyframe records.
        selected.sort { lhs, rhs in
            if lhs.videoTimeMs != rhs.videoTimeMs {
                return lhs.videoTimeMs < rhs.videoTimeMs
            }
            return lhs.shotElapsedMs < rhs.shotElapsedMs
        }

        let sheetFrames: [ShotPlannedKeyframe] = selected.enumerated().map { offset, anchor in
            let frameIndex = offset + 1
            let nearest = nearestTelemetryPoint(to: anchor.shotElapsedMs, in: sortedPoints)
            let pressure = nearest.map { Double($0.pressureTenthsBar) / 10.0 }
            let flow = nearest.map { Double($0.machineFlowTenthsMlPerSecond) / 10.0 }
            let beverage = nearest?.beverageHundredthsGram.map { Double($0) / 100.0 }
            let label = formatCalibratedWatermark(
                index: frameIndex,
                shotElapsedMs: anchor.shotElapsedMs,
                pressureBar: pressure,
                flowMlPerSec: flow,
                beverageWeightGrams: beverage,
                isAnomalyHighlight: anchor.isAnomalyHighlight
            )
            return ShotPlannedKeyframe(
                index: frameIndex,
                videoTimeMs: anchor.videoTimeMs,
                shotElapsedMs: anchor.shotElapsedMs,
                milestone: anchor.milestone,
                pressureBar: pressure,
                flowMlPerSec: flow,
                beverageWeightGrams: beverage,
                isAnomalyHighlight: anchor.isAnomalyHighlight,
                watermarkLabel: label
            )
        }

        // 5. Select 0...maxDetailFrames detail close-ups (channelSpike prioritized first; none if no in-range spike).
        var detailFrames: [ShotPlannedKeyframe] = []
        if maxDetailFrames > 0,
           let spikeFrame = sheetFrames.first(where: { $0.milestone == .channelSpike && $0.isAnomalyHighlight }) {
            detailFrames.append(spikeFrame)
            if maxDetailFrames >= 2,
               let secondaryFrame = sheetFrames.first(where: {
                   ($0.milestone == .firstDrip || $0.milestone == .confluence)
                       && $0.index != spikeFrame.index
               }) {
                detailFrames.append(secondaryFrame)
            }
        }

        return ShotKeyframePlan(
            timelineCalibrated: true,
            gridColumns: layout.columns,
            gridRows: layout.rows,
            sheetFrames: sheetFrames,
            detailFrames: detailFrames
        )
    }

    private static func backfillWithinOverlap(
        selected: inout [CandidateAnchor],
        targetCount: Int,
        overlapStartMs: Int64,
        overlapEndMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        clipDurationMs: Int64
    ) {
        let overlapDurationMs = overlapEndMs - overlapStartMs
        guard overlapDurationMs > 0 else { return }

        let edgeMarginMs = min(Int64(400), max(Int64(0), overlapDurationMs / 20))
        let usableStart = overlapStartMs + edgeMarginMs
        let usableEnd = max(usableStart, overlapEndMs - edgeMarginMs)

        if selected.isEmpty {
            let span = usableEnd - usableStart
            for idx in 0..<targetCount {
                let frac = targetCount <= 1 ? 0.5 : Double(idx) / Double(targetCount - 1)
                let elapsedMs = usableStart + Int64((Double(span) * frac).rounded())
                let videoTimeMs = elapsedMs - effectiveVideoStartOffsetMs
                guard videoTimeMs >= 0, videoTimeMs <= clipDurationMs else { continue }
                selected.append(
                    CandidateAnchor(
                        shotElapsedMs: elapsedMs,
                        videoTimeMs: videoTimeMs,
                        milestone: .midExtraction,
                        priority: 10,
                        isAnomalyHighlight: false
                    )
                )
            }
            return
        }

        let backfillMinGapMs: Int64 = min(
            anchorDedupSeparationMs,
            max(100, overlapDurationMs / Int64(max(2, targetCount * 2)))
        )

        while selected.count < targetCount {
            let sortedElapsed = selected.map(\.shotElapsedMs).sorted()
            var candidateTimes: [Int64] = []
            candidateTimes.append(usableStart)
            candidateTimes.append(usableEnd)
            if let first = sortedElapsed.first, first > overlapStartMs {
                candidateTimes.append((overlapStartMs + first) / 2)
            }
            if let last = sortedElapsed.last, last < overlapEndMs {
                candidateTimes.append((last + overlapEndMs) / 2)
            }
            if sortedElapsed.count >= 2 {
                for i in 0..<(sortedElapsed.count - 1) {
                    candidateTimes.append((sortedElapsed[i] + sortedElapsed[i + 1]) / 2)
                }
            }

            var bestTime: Int64?
            var bestMinDistance: Int64 = -1
            for t in candidateTimes {
                guard t >= overlapStartMs, t <= overlapEndMs else { continue }
                let videoTimeMs = t - effectiveVideoStartOffsetMs
                guard videoTimeMs >= 0, videoTimeMs <= clipDurationMs else { continue }
                let minDist = sortedElapsed.reduce(Int64.max) { current, existing in
                    min(current, abs(existing - t))
                }
                if minDist >= backfillMinGapMs && minDist > bestMinDistance {
                    bestMinDistance = minDist
                    bestTime = t
                }
            }

            guard let chosen = bestTime else {
                break
            }
            selected.append(
                CandidateAnchor(
                    shotElapsedMs: chosen,
                    videoTimeMs: chosen - effectiveVideoStartOffsetMs,
                    milestone: .midExtraction,
                    priority: 10,
                    isAnomalyHighlight: false
                )
            )
        }
    }

    // MARK: - Uncalibrated Planning

    private static func buildUncalibratedPlan(clipDurationMs: Int64) -> ShotKeyframePlan {
        let layout = gridLayout(forDurationMs: clipDurationMs)
        var frames: [ShotPlannedKeyframe] = []
        frames.reserveCapacity(layout.targetCount)

        for idx in 0..<layout.targetCount {
            let frac = layout.targetCount <= 1
                ? 0.5
                : (0.05 + 0.90 * Double(idx) / Double(layout.targetCount - 1))
            let videoTimeMs = max(0, min(clipDurationMs, Int64((Double(clipDurationMs) * frac).rounded())))
            let frameIndex = idx + 1
            let label = formatUncalibratedWatermark(index: frameIndex, videoTimeMs: videoTimeMs)
            frames.append(
                ShotPlannedKeyframe(
                    index: frameIndex,
                    videoTimeMs: videoTimeMs,
                    shotElapsedMs: nil,
                    milestone: .uncalibratedUniform,
                    pressureBar: nil,
                    flowMlPerSec: nil,
                    beverageWeightGrams: nil,
                    isAnomalyHighlight: false,
                    watermarkLabel: label
                )
            )
        }

        return ShotKeyframePlan(
            timelineCalibrated: false,
            gridColumns: layout.columns,
            gridRows: layout.rows,
            sheetFrames: frames,
            detailFrames: []
        )
    }

    // MARK: - Telemetry Lookup & Watermark Formatting

    private static func nearestTelemetryPoint(
        to targetElapsedMs: Int64,
        in sortedPoints: [ShotPoint]
    ) -> ShotPoint? {
        guard !sortedPoints.isEmpty else { return nil }
        var low = 0
        var high = sortedPoints.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sortedPoints[mid].elapsedMs < targetElapsedMs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var best = sortedPoints[low]
        var bestDelta = abs(best.elapsedMs - targetElapsedMs)
        if low > 0 {
            let prev = sortedPoints[low - 1]
            let prevDelta = abs(prev.elapsedMs - targetElapsedMs)
            if prevDelta < bestDelta {
                best = prev
                bestDelta = prevDelta
            }
        }
        return bestDelta <= nearestTelemetryMaxDeltaMs ? best : nil
    }

    private static func formatCalibratedWatermark(
        index: Int,
        shotElapsedMs: Int64,
        pressureBar: Double?,
        flowMlPerSec: Double?,
        beverageWeightGrams: Double?,
        isAnomalyHighlight: Bool
    ) -> String {
        var parts: [String] = ["#\(index) \(formatOneDecimal(Double(shotElapsedMs) / 1_000.0))s"]
        if let pressureBar {
            parts.append("\(formatOneDecimal(pressureBar))bar")
        }
        if let flowMlPerSec {
            parts.append("\(formatOneDecimal(flowMlPerSec))mL/s")
        }
        if let beverageWeightGrams {
            parts.append("\(formatOneDecimal(beverageWeightGrams))g")
        }
        var label = parts.joined(separator: " | ")
        if isAnomalyHighlight {
            label += " [!]"
        }
        return label
    }

    private static func formatUncalibratedWatermark(index: Int, videoTimeMs: Int64) -> String {
        "#\(index) V+\(formatOneDecimal(Double(videoTimeMs) / 1_000.0))s"
    }

    private static func formatOneDecimal(_ value: Double) -> String {
        let clamped = value.isFinite ? max(0.0, value) : 0.0
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }
}
