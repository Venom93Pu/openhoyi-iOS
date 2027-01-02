import Foundation

// MARK: - On-Device Visual Activity & Auto-Alignment Contracts

/// Per-frame low-resolution visual activity summary extracted sequentially from a bottomless
/// extraction video (`~10 Hz`, zero cloud calls, zero temp files).
public struct ShotVideoActivitySample: Equatable, Hashable, Sendable {
    public let timeMs: Int64
    /// Mean absolute luma change (`0...1`) inside the locked espresso-stream ROI.
    public let centerMotionEnergy: Double
    /// Robust textured-background motion floor (`0...1`) outside the locked stream ROI (vibration/shake reference).
    public let borderMotionEnergy: Double
    /// AE/AWB-compensated appearance contrast + warm-amber chromatic shift (`0...1+`) against quiet opening frames.
    public let warmDarkDelta: Double

    public init(
        timeMs: Int64,
        centerMotionEnergy: Double,
        borderMotionEnergy: Double = 0,
        warmDarkDelta: Double = 0
    ) {
        self.timeMs = max(0, timeMs)
        self.centerMotionEnergy = centerMotionEnergy.isFinite ? max(0, centerMotionEnergy) : 0
        self.borderMotionEnergy = borderMotionEnergy.isFinite ? max(0, borderMotionEnergy) : 0
        self.warmDarkDelta = warmDarkDelta.isFinite ? max(0, warmDarkDelta) : 0
    }
}

/// Low-resolution anti-aliased frame grid (`gridSize × gridSize`) fed into `ShotVideoActivityGridReducer`.
public struct ShotVideoActivityGridFrame: Equatable, Sendable {
    public let timeMs: Int64
    /// Box-averaged normalized luma (`0...1`) in row-major order (`gridSize * gridSize`).
    public let luma: [Float]
    /// Box-averaged normalized warm chroma (`(R - B) / 255`, `-1...1`) in row-major order.
    public let warm: [Float]

    public init(timeMs: Int64, luma: [Float], warm: [Float]) {
        self.timeMs = max(0, timeMs)
        self.luma = luma
        self.warm = warm
    }
}

/// Pure deterministic spatial-temporal ROI reducer converting a sequence of low-resolution
/// `(luma, warm)` frame grids into AE/AWB-compensated `ShotVideoActivitySample`s.
///
/// Key invariants:
/// - **Per-frame global AE / 50–60 Hz flicker & AWB cancellation**: subtracts the spatial median
///   frame-to-frame luma step and median drift vs quiet opening baseline before measuring cell energy.
/// - **Orientation- & position-agnostic self-locking stream ROI**: ranks all interior cells by
///   sustained temporal saliency (`p80 - p15` of excess motion + appearance contrast) so a narrow
///   off-center or 90°-rotated espresso stream (~5% of frame) is locked automatically while brief
///   1-second hand waves or constantly vibrating chrome edges are rejected.
/// - **Robust background vibration floor**: averages the `[50%..90%]` upper-middle quantile of
///   non-ROI interior cells, rejecting top-10% localized reflections/steam while faithfully tracking
///   uniform pump micro-vibration or whole-frame camera shake even against smooth dark walls.
public enum ShotVideoActivityGridReducer {
    public static let defaultGridSize = 32
    public static let defaultRoiCellCount = 48

    public static func reduce(
        frames: [ShotVideoActivityGridFrame],
        gridSize: Int = defaultGridSize,
        roiCellCount: Int = defaultRoiCellCount
    ) -> [ShotVideoActivitySample] {
        let cellCount = gridSize * gridSize
        guard gridSize >= 2, frames.count >= 2 else {
            return frames.map { ShotVideoActivitySample(timeMs: $0.timeMs, centerMotionEnergy: 0) }
        }
        guard frames.allSatisfy({ $0.luma.count == cellCount && $0.warm.count == cellCount }) else {
            return []
        }

        // Exclude outermost 1-cell border ring (vignette/letterbox safety) when grid >= 6.
        var interiorCells: [Int] = []
        if gridSize >= 6 {
            interiorCells.reserveCapacity((gridSize - 2) * (gridSize - 2))
            for gy in 1..<(gridSize - 1) {
                let rowStart = gy * gridSize
                for gx in 1..<(gridSize - 1) {
                    interiorCells.append(rowStart + gx)
                }
            }
        } else {
            interiorCells = Array(0..<cellCount)
        }

        let frameCount = frames.count
        let interiorCount = interiorCells.count
        guard interiorCount >= 4 else { return [] }

        // 1. Robust quiet opening baseline (per-cell median across first ~1.0s of frames).
        let baselineCount = min(10, max(3, frameCount / 10))
        var baseLuma = [Double](repeating: 0, count: interiorCount)
        var baseWarm = [Double](repeating: 0, count: interiorCount)
        var scratchBase = [Double](repeating: 0, count: baselineCount)

        for localIdx in 0..<interiorCount {
            let cellIdx = interiorCells[localIdx]
            for t in 0..<baselineCount {
                scratchBase[t] = Double(frames[t].luma[cellIdx])
            }
            baseLuma[localIdx] = median(&scratchBase)

            for t in 0..<baselineCount {
                scratchBase[t] = Double(frames[t].warm[cellIdx])
            }
            baseWarm[localIdx] = median(&scratchBase)
        }

        // 2. Per-frame AE/flicker/AWB compensated motion and appearance contrast matrices
        //    stored cell-major (`cell * frameCount + t`) for fast per-cell percentile saliency.
        var motionCellMajor = [Double](repeating: 0, count: interiorCount * frameCount)
        var lumaDepartCellMajor = [Double](repeating: 0, count: interiorCount * frameCount)
        var appearCellMajor = [Double](repeating: 0, count: interiorCount * frameCount)

        var stepDiffs = [Double](repeating: 0, count: interiorCount)
        var baseDiffs = [Double](repeating: 0, count: interiorCount)
        var warmDiffs = [Double](repeating: 0, count: interiorCount)
        var scratchSort = [Double](repeating: 0, count: interiorCount)

        for t in 0..<frameCount {
            let curLuma = frames[t].luma
            let curWarm = frames[t].warm

            if t > 0 {
                let prevLuma = frames[t - 1].luma
                for i in 0..<interiorCount {
                    let c = interiorCells[i]
                    let d = Double(curLuma[c]) - Double(prevLuma[c])
                    stepDiffs[i] = d
                    scratchSort[i] = d
                }
                let globalStep = median(&scratchSort)
                for i in 0..<interiorCount {
                    motionCellMajor[i * frameCount + t] = abs(stepDiffs[i] - globalStep)
                }
            }

            for i in 0..<interiorCount {
                let c = interiorCells[i]
                let dl = Double(curLuma[c]) - baseLuma[i]
                baseDiffs[i] = dl
                scratchSort[i] = dl
            }
            let globalLumaDrift = median(&scratchSort)

            for i in 0..<interiorCount {
                let c = interiorCells[i]
                let dw = Double(curWarm[c]) - baseWarm[i]
                warmDiffs[i] = dw
                scratchSort[i] = dw
            }
            let globalWarmDrift = median(&scratchSort)

            for i in 0..<interiorCount {
                let absLumaShift = abs(baseDiffs[i] - globalLumaDrift)
                let warmGain = max(0.0, warmDiffs[i] - globalWarmDrift)
                lumaDepartCellMajor[i * frameCount + t] = absLumaShift
                appearCellMajor[i * frameCount + t] = absLumaShift + 0.65 * warmGain
            }
        }

        // 3. Rank interior cells by sustained temporal saliency (`p80 - p15`), ignoring brief
        //    1-second hand waves while locking onto persistent espresso stream + wet basket pixels.
        var cellScores: [(localIdx: Int, score: Double)] = []
        cellScores.reserveCapacity(interiorCount)
        var colBuf = [Double](repeating: 0, count: frameCount)

        for i in 0..<interiorCount {
            let offset = i * frameCount
            for t in 0..<frameCount {
                colBuf[t] = motionCellMajor[offset + t]
            }
            colBuf.sort()
            let motionSpan = sortedQuantile(colBuf, p: 0.80) - sortedQuantile(colBuf, p: 0.15)

            for t in 0..<frameCount {
                colBuf[t] = appearCellMajor[offset + t]
            }
            colBuf.sort()
            let appearSpan = sortedQuantile(colBuf, p: 0.80) - sortedQuantile(colBuf, p: 0.15)

            let score = motionSpan + 0.55 * appearSpan
            cellScores.append((localIdx: i, score: score))
        }

        cellScores.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.localIdx < rhs.localIdx
        }

        let targetK = min(max(4, roiCellCount), max(2, interiorCount / 4))
        let roiLocalIndices = cellScores.prefix(targetK).map(\.localIdx)
        let bgLocalIndices = cellScores.dropFirst(targetK).map(\.localIdx)

        let invRoi = 1.0 / Double(max(1, roiLocalIndices.count))
        var bgBuf = [Double](repeating: 0, count: bgLocalIndices.count)

        // 4. Emit per-frame locked ROI motion (with macro stream-appearance/disappearance |dY/dt|
        //    transition spikes removed so stream break does not lag the falling edge), appearance
        //    contrast, and [p50..p90] background floor.
        var rawRoiMotion = [Double](repeating: 0, count: frameCount)
        var roiLumaDepart = [Double](repeating: 0, count: frameCount)
        var roiAppear = [Double](repeating: 0, count: frameCount)
        var bgMotionSeries = [Double](repeating: 0, count: frameCount)

        for t in 0..<frameCount {
            var roiMotionSum = 0.0
            var roiDepartSum = 0.0
            var roiAppearSum = 0.0
            for idx in roiLocalIndices {
                roiMotionSum += motionCellMajor[idx * frameCount + t]
                roiDepartSum += lumaDepartCellMajor[idx * frameCount + t]
                roiAppearSum += appearCellMajor[idx * frameCount + t]
            }
            rawRoiMotion[t] = roiMotionSum * invRoi
            roiLumaDepart[t] = roiDepartSum * invRoi
            roiAppear[t] = roiAppearSum * invRoi

            if !bgLocalIndices.isEmpty {
                for j in 0..<bgLocalIndices.count {
                    bgBuf[j] = motionCellMajor[bgLocalIndices[j] * frameCount + t]
                }
                bgBuf.sort()
                let lo = Int((Double(bgBuf.count) * 0.50).rounded(.down))
                let hi = max(lo + 1, Int((Double(bgBuf.count) * 0.90).rounded(.down)))
                let clampedHi = min(bgBuf.count, hi)
                var sum = 0.0
                for j in lo..<clampedHi {
                    sum += bgBuf[j]
                }
                bgMotionSeries[t] = sum / Double(max(1, clampedHi - lo))
            }
        }

        // Smooth macro luma departure so steady stream shimmer is untouched while monotonic
        // stream-onset / stream-break luma ramps are subtracted cleanly from frame-diff motion.
        var smoothDepart = roiLumaDepart
        if frameCount >= 3 {
            for t in 1..<(frameCount - 1) {
                smoothDepart[t] = 0.25 * roiLumaDepart[t - 1] + 0.50 * roiLumaDepart[t] + 0.25 * roiLumaDepart[t + 1]
            }
        }

        var samples: [ShotVideoActivitySample] = []
        samples.reserveCapacity(frameCount)
        for t in 0..<frameCount {
            // Zero-phase centered motion & macro-luma slope eliminates the +50 ms backward-difference lag.
            let centeredMotion: Double
            let centeredBg: Double
            let macroStep: Double
            if frameCount >= 3 && t > 0 && t + 1 < frameCount {
                centeredMotion = 0.5 * (rawRoiMotion[t] + rawRoiMotion[t + 1])
                centeredBg = 0.5 * (bgMotionSeries[t] + bgMotionSeries[t + 1])
                macroStep = 0.5 * abs(smoothDepart[t + 1] - smoothDepart[t - 1])
            } else {
                centeredMotion = rawRoiMotion[t]
                centeredBg = bgMotionSeries[t]
                macroStep = t > 0 ? abs(smoothDepart[t] - smoothDepart[t - 1]) : 0.0
            }
            let cleanRoiMotion = max(0.0, centeredMotion - macroStep)
            samples.append(
                ShotVideoActivitySample(
                    timeMs: frames[t].timeMs,
                    centerMotionEnergy: cleanRoiMotion,
                    borderMotionEnergy: centeredBg,
                    warmDarkDelta: roiAppear[t]
                )
            )
        }

        return samples
    }

    private static func median(_ values: inout [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        values.sort()
        let mid = values.count / 2
        if values.count % 2 == 1 {
            return values[mid]
        }
        return 0.5 * (values[mid - 1] + values[mid])
    }

    private static func sortedQuantile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let clampedP = min(1.0, max(0.0, p))
        let pos = clampedP * Double(sorted.count - 1)
        let low = Int(floor(pos))
        let high = Int(ceil(pos))
        if low == high { return sorted[low] }
        let frac = pos - Double(low)
        return sorted[low] * (1.0 - frac) + sorted[high] * frac
    }
}

/// Honest confidence classification emitted by `ShotVideoAutoAligner`.
public enum ShotVideoAutoAlignConfidence: String, Codable, Equatable, Hashable, Sendable {
    case high
    case medium
    case low
    case insufficientSignal = "insufficient_signal"
}

/// Which telemetry envelope drove the correlation match.
public enum ShotVideoAutoAlignSignalSource: String, Codable, Equatable, Hashable, Sendable {
    case beverageFlow = "beverage_flow"
    case pressureFlow = "pressure_flow"
}

/// Output of `ShotVideoAutoAligner.estimateAlignment`.
public struct ShotVideoAutoAlignEstimate: Equatable, Hashable, Sendable {
    /// Suggested shift relative to the hardware-calibrated `baselineOffsetMs` (snapped to `50 ms`).
    public let suggestedDeltaMs: Int64
    /// Resulting `effectiveVideoStartOffsetMs = baselineOffsetMs + suggestedDeltaMs`.
    public let suggestedEffectiveOffsetMs: Int64
    /// Combined dual-domain normalized cross-correlation (`0...1`).
    public let correlation: Double
    /// 5-tap transition-edge derivative normalized cross-correlation (`-1...1`), locking onto
    /// first-drip ramp-up and pump-stop drop-off even across wide flat espresso plateaus.
    public let edgeCorrelation: Double
    /// Separation between primary peak and highest distinct secondary peak (`>= 2.0s` away).
    public let peakMargin: Double
    /// Honest confidence tier.
    public let confidence: ShotVideoAutoAlignConfidence
    /// Telemetry envelope used for correlation.
    public let signalSource: ShotVideoAutoAlignSignalSource
    /// Fraction of active frames where background motion rivaled locked ROI motion (shake indicator).
    public let shakeFraction: Double

    /// Eligible for silent non-blocking post-capture auto-application (strictly high confidence & bounded shift).
    public var isEligibleForAutomaticApply: Bool {
        confidence == .high
            && abs(suggestedDeltaMs) <= ShotVideoAutoAligner.maxAutomaticApplyDeltaMs
            && abs(suggestedDeltaMs) >= ShotVideoAutoAligner.minAutomaticApplyDeltaMs
    }

    /// Eligible for explicit user-triggered one-tap smart alignment in History / Calibration Studio.
    public var isApplicableByUserAction: Bool {
        confidence == .high || confidence == .medium
    }

    public init(
        suggestedDeltaMs: Int64,
        suggestedEffectiveOffsetMs: Int64,
        correlation: Double,
        edgeCorrelation: Double = 0,
        peakMargin: Double,
        confidence: ShotVideoAutoAlignConfidence,
        signalSource: ShotVideoAutoAlignSignalSource,
        shakeFraction: Double
    ) {
        self.suggestedDeltaMs = suggestedDeltaMs
        self.suggestedEffectiveOffsetMs = suggestedEffectiveOffsetMs
        self.correlation = min(1.0, max(0.0, correlation))
        self.edgeCorrelation = min(1.0, max(-1.0, edgeCorrelation))
        self.peakMargin = max(0.0, peakMargin)
        self.confidence = confidence
        self.signalSource = signalSource
        self.shakeFraction = min(1.0, max(0.0, shakeFraction))
    }
}

// MARK: - Semantic Anchor Detection & Exact Offset Math

/// Key physical events extracted deterministically from saved `ShotPoint` telemetry for
/// one-tap semantic anchor alignment ("Current frame = First Drip / Pump Stop").
public struct ShotVideoAlignmentAnchors: Equatable, Hashable, Sendable {
    public let firstDripMs: Int64?
    public let pumpStopMs: Int64?
    public let peakPressureMs: Int64?
    public let shotDurationMs: Int64

    public init(
        firstDripMs: Int64?,
        pumpStopMs: Int64?,
        peakPressureMs: Int64?,
        shotDurationMs: Int64
    ) {
        self.firstDripMs = firstDripMs
        self.pumpStopMs = pumpStopMs
        self.peakPressureMs = peakPressureMs
        self.shotDurationMs = max(0, shotDurationMs)
    }

    /// Detects canonical first-drip, pump-stop, and peak-pressure telemetry timestamps.
    public static func detect(
        points: [ShotPoint],
        shotDurationMs: Int64 = 0,
        firstDripHintSeconds: Double? = nil
    ) -> ShotVideoAlignmentAnchors {
        let sorted = points.sorted { $0.elapsedMs < $1.elapsedMs }
        let maxPointMs = sorted.last?.elapsedMs ?? 0
        let effectiveDurationMs = max(shotDurationMs, maxPointMs)

        // 1. Peak pressure timestamp.
        var peakPressureTenths = -1
        var peakPressureMs: Int64?
        for pt in sorted where pt.pressureTenthsBar > peakPressureTenths {
            peakPressureTenths = pt.pressureTenthsBar
            peakPressureMs = pt.elapsedMs
        }
        if peakPressureTenths < 10 {
            peakPressureMs = nil
        }

        // 2. First drip timestamp: prefer explicit physics hint when valid; otherwise detect
        //    first sustained beverage weight >= 0.30 g or positive scale flow >= 0.15 g/s.
        var detectedFirstDripMs: Int64? = nil
        if let hint = firstDripHintSeconds, hint.isFinite, hint >= 0 {
            let hintMs = Int64((hint * 1_000.0).rounded())
            if effectiveDurationMs == 0 || hintMs <= effectiveDurationMs {
                detectedFirstDripMs = hintMs
            }
        }
        if detectedFirstDripMs == nil {
            let baselineWeightHg: Int? = sorted.prefix(5).compactMap { $0.beverageHundredthsGram ?? $0.weightHundredthsGram }.first
            var sustainedFlowRun = 0
            for pt in sorted {
                let netHg = pt.beverageHundredthsGram ?? pt.weightHundredthsGram.map { w in
                    max(0, w - (baselineWeightHg ?? 0))
                }
                if let netHg, netHg >= 30 {
                    detectedFirstDripMs = pt.elapsedMs
                    break
                }
                if let flowHg = pt.scaleFlowHundredths, flowHg >= 15 {
                    sustainedFlowRun += 1
                    if sustainedFlowRun >= 2 {
                        detectedFirstDripMs = pt.elapsedMs
                        break
                    }
                } else {
                    sustainedFlowRun = 0
                }
            }
        }

        // 3. Pump stop timestamp: last sample with `brewing == true` (preferred), else last pressure >= 1.5 bar
        //    after peaking >= 3.0 bar, else `effectiveDurationMs`.
        var detectedPumpStopMs: Int64? = nil
        if let lastBrewing = sorted.last(where: { $0.brewing == true }) {
            detectedPumpStopMs = lastBrewing.elapsedMs
        } else if peakPressureTenths >= 30,
                  let lastPressurized = sorted.last(where: { $0.pressureTenthsBar >= 15 }) {
            detectedPumpStopMs = lastPressurized.elapsedMs
        } else if effectiveDurationMs > 0 {
            detectedPumpStopMs = effectiveDurationMs
        }

        return ShotVideoAlignmentAnchors(
            firstDripMs: detectedFirstDripMs,
            pumpStopMs: detectedPumpStopMs,
            peakPressureMs: peakPressureMs,
            shotDurationMs: effectiveDurationMs
        )
    }

    /// Computes the exact `manualOffsetAdjustMs` so that `videoTimeMs + videoStartOffsetMs + manualOffsetAdjustMs == anchorShotElapsedMs`.
    public static func manualAdjustMs(
        forVideoTimeMs videoTimeMs: Int64,
        alignedToShotElapsedMs anchorShotElapsedMs: Int64,
        hardwareVideoStartOffsetMs: Int64
    ) -> Int64 {
        let targetEffectiveOffsetMs = anchorShotElapsedMs - videoTimeMs
        return targetEffectiveOffsetMs - hardwareVideoStartOffsetMs
    }
}

// MARK: - Pure 1D Dual-Domain Signal-Correlation Auto-Aligner

/// Pure deterministic, zero-network visual↔telemetry auto-alignment engine for bottomless
/// espresso extraction videos.
///
/// Matches the vibration-subtracted visual activity envelope (locked ROI net motion + AE/AWB
/// compensated warm-appearance shift) against the shot telemetry envelope (linearly interpolated
/// scale beverage flow with `200 ms` droplet-flight lead + `2.5 s` post-stop residual taper, or
/// normalized pressure×flow brewing envelope otherwise) using dual-domain Normalized
/// Cross-Correlation (activity envelope NCC + 5-tap Savitzky-Golay transition-edge derivative NCC).
public enum ShotVideoAutoAligner {
    public static let gridStepMs: Int64 = 100
    public static let minOverlapBins = 30 // 3.0 seconds
    public static let minVisualBins = 20  // 2.0 seconds
    public static let physicalDropFlightLeadMs: Int64 = 200
    public static let minAutomaticApplyDeltaMs: Int64 = 80
    public static let maxAutomaticApplyDeltaMs: Int64 = 3_500
    public static let defaultMaxSearchDeltaMs: Int64 = 5_000

    private static let minVisualEnergySpan = 0.004
    private static let maxAllowedShakeFraction = 0.78
    private static let postStopPadBins = 25 // 2.5s post-stop drip taper so trailing clip silence locks onto pump stop
    private static let highConfidenceMinCombined = 0.52
    private static let highConfidenceMinMargin = 0.05
    private static let mediumConfidenceMinCombined = 0.36
    private static let mediumConfidenceMinMargin = 0.025
    private static let distinctPeakSeparationMs: Int64 = 2_000
    private static let fallbackPeakSeparationMs: Int64 = 2_500

    public static func estimateAlignment(
        visualSamples: [ShotVideoActivitySample],
        telemetryPoints: [ShotPoint],
        baselineOffsetMs: Int64,
        clipDurationMs: Int64,
        shotDurationMs: Int64 = 0,
        maxSearchDeltaMs: Int64 = defaultMaxSearchDeltaMs
    ) -> ShotVideoAutoAlignEstimate {
        let sortedVisual = visualSamples.sorted { $0.timeMs < $1.timeMs }
        let sortedPoints = telemetryPoints.sorted { $0.elapsedMs < $1.elapsedMs }

        let effectiveClipMs = max(clipDurationMs, sortedVisual.last?.timeMs ?? 0)
        let effectiveShotMs = max(shotDurationMs, sortedPoints.last?.elapsedMs ?? 0)

        let (telemetryEnvelope, signalSource) = buildTelemetryEnvelope(
            points: sortedPoints,
            shotDurationMs: effectiveShotMs
        )

        func insufficient(shake: Double = 0) -> ShotVideoAutoAlignEstimate {
            ShotVideoAutoAlignEstimate(
                suggestedDeltaMs: 0,
                suggestedEffectiveOffsetMs: baselineOffsetMs,
                correlation: 0,
                edgeCorrelation: 0,
                peakMargin: 0,
                confidence: .insufficientSignal,
                signalSource: signalSource,
                shakeFraction: shake
            )
        }

        guard effectiveClipMs >= Int64(minOverlapBins) * gridStepMs,
              sortedVisual.count >= minVisualBins,
              telemetryEnvelope.count >= minOverlapBins else {
            return insufficient()
        }

        let visualBuilt = buildVisualEnvelope(samples: sortedVisual, clipDurationMs: effectiveClipMs)
        guard visualBuilt.hasUsableDynamicRange else {
            return insufficient(shake: visualBuilt.shakeFraction)
        }

        // Honest violent-shake guard: only reject upfront when background motion genuinely rivals
        // or exceeds locked ROI motion across >78% of active frames AND leaves negligible excess
        // localized stream motion (cleanly passes uniform vibration-pump noise).
        if visualBuilt.isViolentWholeFrameShake {
            return ShotVideoAutoAlignEstimate(
                suggestedDeltaMs: 0,
                suggestedEffectiveOffsetMs: baselineOffsetMs,
                correlation: 0,
                edgeCorrelation: 0,
                peakMargin: 0,
                confidence: .low,
                signalSource: signalSource,
                shakeFraction: visualBuilt.shakeFraction
            )
        }

        let visualEnv = visualBuilt.envelope
        let visualDeriv = derivative5Tap(visualEnv)
        let telemetryDeriv = derivative5Tap(telemetryEnvelope)

        let clampedMaxDelta = max(gridStepMs, abs(maxSearchDeltaMs))
        let maxShiftBins = Int(clampedMaxDelta / gridStepMs)
        let minRequiredOverlap = max(
            minOverlapBins,
            Int((0.40 * Double(min(visualEnv.count, telemetryEnvelope.count))).rounded(.down))
        )

        struct Candidate {
            let deltaMs: Int64
            let envNCC: Double
            let edgeNCC: Double
            let combined: Double
            let score: Double
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(maxShiftBins * 2 + 1)

        for shiftBin in (-maxShiftBins)...maxShiftBins {
            let deltaMs = Int64(shiftBin) * gridStepMs
            let effectiveOffsetMs = baselineOffsetMs + deltaMs
            let offsetBins = Int((Double(effectiveOffsetMs) / Double(gridStepMs)).rounded())

            guard let envNCC = overlapNCC(
                visual: visualEnv,
                telemetry: telemetryEnvelope,
                offsetBins: offsetBins,
                minOverlap: minRequiredOverlap
            ) else {
                continue
            }

            let maybeEdgeNCC = overlapNCC(
                visual: visualDeriv,
                telemetry: telemetryDeriv,
                offsetBins: offsetBins,
                minOverlap: minRequiredOverlap
            )
            let edgeNCC = maybeEdgeNCC ?? 0.0
            let combined = (maybeEdgeNCC != nil)
                ? (0.65 * envNCC + 0.35 * edgeNCC)
                : envNCC

            let prior = exp(-pow(Double(deltaMs) / 5_000.0, 2.0))
            let score = combined + 0.020 * prior
            candidates.append(
                Candidate(
                    deltaMs: deltaMs,
                    envNCC: envNCC,
                    edgeNCC: edgeNCC,
                    combined: combined,
                    score: score
                )
            )
        }

        guard let bestIdx = candidates.indices.max(by: { candidates[$0].score < candidates[$1].score }) else {
            return insufficient(shake: visualBuilt.shakeFraction)
        }

        let best = candidates[bestIdx]

        // Quadratic sub-bin refinement using combined dual-domain NCC around the peak, snapped to 50 ms.
        var refinedDeltaMs = best.deltaMs
        if bestIdx > 0 && bestIdx + 1 < candidates.count {
            let left = candidates[bestIdx - 1]
            let right = candidates[bestIdx + 1]
            if left.deltaMs == best.deltaMs - gridStepMs && right.deltaMs == best.deltaMs + gridStepMs {
                let denom = (left.combined - 2.0 * best.combined + right.combined)
                if denom < -1e-6 {
                    let frac = min(0.5, max(-0.5, 0.5 * (left.combined - right.combined) / denom))
                    let rawMs = Double(best.deltaMs) + frac * Double(gridStepMs)
                    refinedDeltaMs = Int64((rawMs / 50.0).rounded()) * 50
                }
            }
        }

        // Distinct peak margin: compare against highest distinct local peak >= 2.0s away
        // (avoiding false penalties on the smooth shoulder of a single wide espresso plateau).
        var secondDistinctPeak: Double? = nil
        for i in candidates.indices {
            let cand = candidates[i]
            guard abs(cand.deltaMs - best.deltaMs) >= distinctPeakSeparationMs else { continue }
            let leftOk = (i == 0) || (cand.combined >= candidates[i - 1].combined)
            let rightOk = (i + 1 == candidates.count) || (cand.combined >= candidates[i + 1].combined)
            if leftOk && rightOk {
                secondDistinctPeak = max(secondDistinctPeak ?? -1.0, cand.combined)
            }
        }
        if secondDistinctPeak == nil {
            for cand in candidates where abs(cand.deltaMs - best.deltaMs) >= fallbackPeakSeparationMs {
                secondDistinctPeak = max(secondDistinctPeak ?? -1.0, cand.combined)
            }
        }
        let secondRef = max(0.0, secondDistinctPeak ?? 0.0)
        let peakMargin = max(0.0, best.combined - secondRef)

        let confidence: ShotVideoAutoAlignConfidence
        if (best.combined >= highConfidenceMinCombined && peakMargin >= highConfidenceMinMargin)
            || (best.envNCC >= 0.70 && best.edgeNCC >= 0.30 && peakMargin >= 0.03) {
            confidence = .high
        } else if (best.combined >= mediumConfidenceMinCombined && peakMargin >= mediumConfidenceMinMargin)
            || (best.envNCC >= 0.52 && best.edgeNCC >= 0.18) {
            confidence = .medium
        } else {
            confidence = .low
        }

        let reportedDeltaMs = (confidence == .low) ? 0 : refinedDeltaMs
        return ShotVideoAutoAlignEstimate(
            suggestedDeltaMs: reportedDeltaMs,
            suggestedEffectiveOffsetMs: baselineOffsetMs + reportedDeltaMs,
            correlation: max(0.0, best.combined),
            edgeCorrelation: best.edgeNCC,
            peakMargin: peakMargin,
            confidence: confidence,
            signalSource: signalSource,
            shakeFraction: visualBuilt.shakeFraction
        )
    }

    // MARK: - Envelope Builders

    private struct BuiltVisualEnvelope {
        let envelope: [Double]
        let hasUsableDynamicRange: Bool
        let shakeFraction: Double
        let isViolentWholeFrameShake: Bool
    }

    private static func buildVisualEnvelope(
        samples: [ShotVideoActivitySample],
        clipDurationMs: Int64
    ) -> BuiltVisualEnvelope {
        let binCount = max(1, Int(clipDurationMs / gridStepMs) + 1)
        var centerSum = [Double](repeating: 0, count: binCount)
        var borderSum = [Double](repeating: 0, count: binCount)
        var warmSum = [Double](repeating: 0, count: binCount)
        var counts = [Int](repeating: 0, count: binCount)

        for sample in samples {
            let idx = min(binCount - 1, max(0, Int((Double(sample.timeMs) / Double(gridStepMs)).rounded())))
            centerSum[idx] += sample.centerMotionEnergy
            borderSum[idx] += sample.borderMotionEnergy
            warmSum[idx] += sample.warmDarkDelta
            counts[idx] += 1
        }

        var center = [Double](repeating: 0, count: binCount)
        var border = [Double](repeating: 0, count: binCount)
        var netMotion = [Double](repeating: 0, count: binCount)
        var warm = [Double](repeating: 0, count: binCount)

        var lastC = 0.0
        var lastB = 0.0
        var lastW = 0.0
        for i in 0..<binCount {
            if counts[i] > 0 {
                let d = Double(counts[i])
                lastC = centerSum[i] / d
                lastB = borderSum[i] / d
                lastW = warmSum[i] / d
            }
            center[i] = lastC
            border[i] = lastB
            // Subtract uniform background micro-vibration floor (cancels vibration-pump shake
            // during pre-infusion and steady flow alike).
            netMotion[i] = max(0.0, lastC - lastB)
            warm[i] = lastW
        }

        let centerP15 = percentile(center, p: 0.15)
        let centerP95 = percentile(center, p: 0.95)
        let centerSpan = centerP95 - centerP15

        let netP15 = percentile(netMotion, p: 0.15)
        let netP80 = percentile(netMotion, p: 0.80)
        let netP95 = percentile(netMotion, p: 0.95)
        let netSpan = netP95 - netP15
        // Prefer `p80 - p15` as the steady-flow normalization scale (soft-clamped at 1.15) so a
        // brief frame-difference spike during stream break/disappearance cannot squash the entire
        // steady espresso plateau or pull the falling edge late.
        let netNormSpan = (netP80 - netP15) >= minVisualEnergySpan ? (netP80 - netP15) : netSpan

        let warmP15 = percentile(warm, p: 0.15)
        let warmP80 = percentile(warm, p: 0.80)
        let warmP95 = percentile(warm, p: 0.95)
        let warmSpan = warmP95 - warmP15
        let warmNormSpan = (warmP80 - warmP15) >= minVisualEnergySpan ? (warmP80 - warmP15) : warmSpan

        guard centerSpan >= minVisualEnergySpan || warmSpan >= (minVisualEnergySpan * 2.5) else {
            return BuiltVisualEnvelope(
                envelope: [],
                hasUsableDynamicRange: false,
                shakeFraction: 0,
                isViolentWholeFrameShake: false
            )
        }

        // Measure whole-frame camera shake on active motion frames.
        let activeThreshold = centerP15 + max(0.002, centerSpan * 0.25)
        var activeCount = 0
        var shakeCount = 0
        for i in 0..<binCount where center[i] >= activeThreshold {
            activeCount += 1
            if border[i] > 0 && border[i] >= center[i] * 0.92 {
                shakeCount += 1
            }
        }
        let shakeFraction = activeCount > 0 ? Double(shakeCount) / Double(activeCount) : 0
        let isViolentShake = centerSpan >= minVisualEnergySpan
            && shakeFraction > maxAllowedShakeFraction
            && netSpan < max(minVisualEnergySpan, centerSpan * 0.12)

        let hasNetMotion = netSpan >= minVisualEnergySpan
        let hasWarm = warmSpan >= minVisualEnergySpan
        guard hasNetMotion || hasWarm || isViolentShake else {
            return BuiltVisualEnvelope(
                envelope: [],
                hasUsableDynamicRange: false,
                shakeFraction: shakeFraction,
                isViolentWholeFrameShake: false
            )
        }

        let safeNetSpan = max(netNormSpan, 1e-6)
        let safeWarmSpan = max(warmNormSpan, 1e-6)

        var combined = [Double](repeating: 0, count: binCount)
        for i in 0..<binCount {
            if hasNetMotion && hasWarm {
                let normN = min(1.15, max(0.0, (netMotion[i] - netP15) / safeNetSpan))
                let normW = min(1.15, max(0.0, (warm[i] - warmP15) / safeWarmSpan))
                combined[i] = 0.50 * normN + 0.50 * normW
            } else if hasNetMotion {
                combined[i] = min(1.15, max(0.0, (netMotion[i] - netP15) / safeNetSpan))
            } else {
                combined[i] = min(1.15, max(0.0, (warm[i] - warmP15) / safeWarmSpan))
            }
        }

        return BuiltVisualEnvelope(
            envelope: smooth3Tap(combined),
            hasUsableDynamicRange: true,
            shakeFraction: shakeFraction,
            isViolentWholeFrameShake: isViolentShake
        )
    }

    private static func buildTelemetryEnvelope(
        points: [ShotPoint],
        shotDurationMs: Int64
    ) -> ([Double], ShotVideoAutoAlignSignalSource) {
        guard !points.isEmpty, shotDurationMs >= Int64(minOverlapBins) * gridStepMs else {
            return ([], .pressureFlow)
        }

        let baseBinCount = max(1, Int(shotDurationMs / gridStepMs) + 1)
        let totalBinCount = baseBinCount + postStopPadBins

        // 1. Collect sparse direct scale flow and beverage weight points for linear interpolation
        //    (prevents comb/sawtooth artifacts when real BLE telemetry samples arrive at 4–5 Hz).
        let baselineWeightHg: Int? = points.prefix(5).compactMap { $0.beverageHundredthsGram ?? $0.weightHundredthsGram }.first
        var directFlowSamples: [(tMs: Int64, value: Double)] = []
        var weightSamples: [(tMs: Int64, value: Double)] = []
        directFlowSamples.reserveCapacity(points.count)
        weightSamples.reserveCapacity(points.count)

        for pt in points {
            if let f = pt.scaleFlowHundredths, f >= 0 {
                directFlowSamples.append((pt.elapsedMs, Double(f) / 100.0))
            }
            if let bev = pt.beverageHundredthsGram {
                weightSamples.append((pt.elapsedMs, Double(max(0, bev)) / 100.0))
            } else if let rawW = pt.weightHundredthsGram {
                weightSamples.append((pt.elapsedMs, Double(max(0, rawW - (baselineWeightHg ?? 0))) / 100.0))
            }
        }

        let directFlowGrid = resampleLinear(directFlowSamples, binCount: baseBinCount, maxGapMs: 1_000)
        let weightGrid = resampleLinear(weightSamples, binCount: baseBinCount, maxGapMs: 1_000)

        var directActiveBins = 0
        for v in directFlowGrid where (v ?? 0) >= 0.15 {
            directActiveBins += 1
        }

        var weightFlowGrid = [Double](repeating: 0, count: baseBinCount)
        var weightFlowActiveBins = 0
        if baseBinCount >= 5 {
            for i in 2..<(baseBinCount - 2) {
                if let wPrev = weightGrid[i - 2], let wNext = weightGrid[i + 2] {
                    let f = max(0.0, (wNext - wPrev) / 0.4)
                    weightFlowGrid[i] = f
                    if f >= 0.15 {
                        weightFlowActiveBins += 1
                    }
                }
            }
            // Carry final valid centered derivative across the last 2 edge bins (`baseBinCount - 2 ..< baseBinCount`)
            // so the falling edge aligns with `shotDurationMs` instead of dropping 200 ms early.
            let lastInteriorFlow = weightFlowGrid[baseBinCount - 3]
            weightFlowGrid[baseBinCount - 2] = lastInteriorFlow
            weightFlowGrid[baseBinCount - 1] = lastInteriorFlow
        }

        let useDirectFlow = directActiveBins >= 15
        let useWeightFlow = !useDirectFlow && weightFlowActiveBins >= 15

        if useDirectFlow || useWeightFlow {
            var rawOutFlow = [Double](repeating: 0, count: totalBinCount)
            let leadBins = Int(physicalDropFlightLeadMs / gridStepMs)

            for i in 0..<baseBinCount {
                let flow = useDirectFlow ? (directFlowGrid[i] ?? 0.0) : weightFlowGrid[i]
                let targetIdx = max(0, i - leadBins)
                rawOutFlow[targetIdx] = max(rawOutFlow[targetIdx], flow)
            }

            // Smooth post-stop residual drip decay starting immediately after the lead-shifted
            // end of telemetry (`baseBinCount - leadBins`) with zero artificial gap/hole.
            let tailStartIdx = max(1, baseBinCount - leadBins)
            var tailVal = rawOutFlow[tailStartIdx - 1]
            for i in tailStartIdx..<totalBinCount {
                tailVal *= 0.75
                rawOutFlow[i] = tailVal >= 0.02 ? tailVal : 0.0
            }

            let p95 = max(0.3, percentile(Array(rawOutFlow.prefix(baseBinCount)), p: 0.95))
            let normalized = rawOutFlow.map { min(1.5, max(0.0, $0 / p95)) }
            return (smooth3Tap(normalized), .beverageFlow)
        }

        // 2. Fallback without scale: build brewing pressure × machine flow activity envelope
        //    plus post-stop residual taper.
        var rawPressureFlow = [Double](repeating: 0, count: totalBinCount)
        var lastVal = 0.0
        var ptCursor = 0
        for i in 0..<totalBinCount {
            let binMs = Int64(i) * gridStepMs
            if i < baseBinCount {
                while ptCursor + 1 < points.count && points[ptCursor + 1].elapsedMs <= binMs {
                    ptCursor += 1
                }
                let pt = points[ptCursor]
                let pBar = Double(max(0, pt.pressureTenthsBar)) / 10.0
                let flowMl = Double(max(0, pt.machineFlowTenthsMlPerSecond)) / 10.0
                if (pt.brewing ?? true) && pBar >= 1.5 {
                    let pFactor = min(1.0, pBar / 6.0)
                    let fFactor = max(0.35, min(1.0, flowMl / 2.0))
                    lastVal = pFactor * fFactor
                } else {
                    lastVal *= 0.65
                }
            } else {
                lastVal *= 0.65
            }
            rawPressureFlow[i] = lastVal >= 0.02 ? lastVal : 0.0
        }
        return (smooth3Tap(rawPressureFlow), .pressureFlow)
    }

    // MARK: - Math Helpers

    private static func resampleLinear(
        _ samples: [(tMs: Int64, value: Double)],
        binCount: Int,
        maxGapMs: Int64
    ) -> [Double?] {
        guard !samples.isEmpty, binCount > 0 else {
            return [Double?](repeating: nil, count: max(0, binCount))
        }
        var out = [Double?](repeating: nil, count: binCount)
        var cursor = 0
        for i in 0..<binCount {
            let binMs = Int64(i) * gridStepMs
            while cursor + 1 < samples.count && samples[cursor + 1].tMs <= binMs {
                cursor += 1
            }
            let cur = samples[cursor]
            if binMs < cur.tMs {
                if cur.tMs - binMs <= gridStepMs {
                    out[i] = cur.value
                }
                continue
            }
            if cursor + 1 < samples.count {
                let next = samples[cursor + 1]
                let span = next.tMs - cur.tMs
                if span > 0 && span <= maxGapMs {
                    let frac = Double(binMs - cur.tMs) / Double(span)
                    out[i] = cur.value + frac * (next.value - cur.value)
                } else if binMs - cur.tMs <= gridStepMs {
                    out[i] = cur.value
                }
            } else if binMs - cur.tMs <= 3 * gridStepMs {
                out[i] = cur.value
            }
        }
        return out
    }

    private static func derivative5Tap(_ values: [Double]) -> [Double] {
        guard values.count >= 5 else { return [Double](repeating: 0, count: values.count) }
        var out = [Double](repeating: 0, count: values.count)
        for i in 2..<(values.count - 2) {
            out[i] = (-2.0 * values[i - 2] - values[i - 1] + values[i + 1] + 2.0 * values[i + 2]) / 10.0
        }
        return out
    }

    private static func overlapNCC(
        visual: [Double],
        telemetry: [Double],
        offsetBins: Int,
        minOverlap: Int
    ) -> Double? {
        let startV = max(0, -offsetBins)
        let endV = min(visual.count, telemetry.count - offsetBins)
        let n = endV - startV
        guard n >= minOverlap else { return nil }

        var sumV = 0.0
        var sumT = 0.0
        for i in startV..<endV {
            sumV += visual[i]
            sumT += telemetry[i + offsetBins]
        }
        let invN = 1.0 / Double(n)
        let meanV = sumV * invN
        let meanT = sumT * invN

        var num = 0.0
        var varV = 0.0
        var varT = 0.0
        for i in startV..<endV {
            let dv = visual[i] - meanV
            let dt = telemetry[i + offsetBins] - meanT
            num += dv * dt
            varV += dv * dv
            varT += dt * dt
        }

        guard varV > 1e-8 && varT > 1e-8 else { return nil }
        return num / sqrt(varV * varT)
    }

    private static func smooth3Tap(_ values: [Double]) -> [Double] {
        guard values.count >= 3 else { return values }
        var out = values
        for i in 1..<(values.count - 1) {
            out[i] = 0.25 * values[i - 1] + 0.50 * values[i] + 0.25 * values[i + 1]
        }
        return out
    }

    private static func percentile(_ values: [Double], p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clampedP = min(1.0, max(0.0, p))
        let pos = clampedP * Double(sorted.count - 1)
        let low = Int(floor(pos))
        let high = Int(ceil(pos))
        if low == high { return sorted[low] }
        let frac = pos - Double(low)
        return sorted[low] * (1.0 - frac) + sorted[high] * frac
    }
}
