import Foundation

// MARK: - On-Device Visual Activity & Auto-Alignment Contracts

/// Per-frame low-resolution visual activity summary extracted sequentially from a bottomless
/// extraction video (`~10 Hz`, zero cloud calls, zero temp files).
public struct ShotVideoActivitySample: Equatable, Hashable, Sendable {
    public let timeMs: Int64
    /// Mean absolute luma change (`0...1`) inside the central portafilter/stream ROI.
    public let centerMotionEnergy: Double
    /// Mean absolute luma change (`0...1`) inside the outer border frame (for whole-frame shake detection).
    public let borderMotionEnergy: Double
    /// Relative darkening + warm-amber/brown chromatic shift (`0...1+`) against the quiet opening frames.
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
    /// Peak normalized cross-correlation (`0...1`).
    public let correlation: Double
    /// Separation between primary peak and highest distinct secondary peak (`>= 1.2s` away).
    public let peakMargin: Double
    /// Honest confidence tier.
    public let confidence: ShotVideoAutoAlignConfidence
    /// Telemetry envelope used for correlation.
    public let signalSource: ShotVideoAutoAlignSignalSource
    /// Fraction of active frames where outer-border motion rivaled center ROI motion (shake indicator).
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
        peakMargin: Double,
        confidence: ShotVideoAutoAlignConfidence,
        signalSource: ShotVideoAutoAlignSignalSource,
        shakeFraction: Double
    ) {
        self.suggestedDeltaMs = suggestedDeltaMs
        self.suggestedEffectiveOffsetMs = suggestedEffectiveOffsetMs
        self.correlation = min(1.0, max(0.0, correlation))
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

// MARK: - Pure 1D Signal-Correlation Auto-Aligner

/// Pure deterministic, zero-network visual↔telemetry auto-alignment engine for bottomless
/// espresso extraction videos.
///
/// Matches the visual activity envelope (center ROI frame-to-frame motion energy + warm-amber
/// darkening delta) against the shot telemetry activity envelope (scale beverage flow with a
/// `200 ms` droplet-flight lead when a scale is present, or normalized pressure×flow brewing
/// envelope otherwise) using overlap-weighted Normalized Cross-Correlation (NCC).
public enum ShotVideoAutoAligner {
    public static let gridStepMs: Int64 = 100
    public static let minOverlapBins = 30 // 3.0 seconds
    public static let minVisualBins = 20  // 2.0 seconds
    public static let physicalDropFlightLeadMs: Int64 = 200
    public static let minAutomaticApplyDeltaMs: Int64 = 80
    public static let maxAutomaticApplyDeltaMs: Int64 = 3_500
    public static let defaultMaxSearchDeltaMs: Int64 = 5_000

    private static let minVisualEnergySpan = 0.004
    private static let maxAllowedShakeFraction = 0.65
    private static let highConfidenceMinNCC = 0.58
    private static let highConfidenceMinMargin = 0.08
    private static let mediumConfidenceMinNCC = 0.42
    private static let mediumConfidenceMinMargin = 0.04
    private static let distinctPeakSeparationMs: Int64 = 1_200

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

        // Honest anti-shake guard: if outer border moves almost as much as center ROI across most
        // active frames, the camera itself is shaking or obstructed by a hand — never auto-shift.
        if visualBuilt.shakeFraction > maxAllowedShakeFraction {
            return ShotVideoAutoAlignEstimate(
                suggestedDeltaMs: 0,
                suggestedEffectiveOffsetMs: baselineOffsetMs,
                correlation: 0,
                peakMargin: 0,
                confidence: .low,
                signalSource: signalSource,
                shakeFraction: visualBuilt.shakeFraction
            )
        }

        let visualEnv = visualBuilt.envelope
        let clampedMaxDelta = max(gridStepMs, abs(maxSearchDeltaMs))
        let maxShiftBins = Int(clampedMaxDelta / gridStepMs)
        let minRequiredOverlap = max(
            minOverlapBins,
            Int((0.40 * Double(min(visualEnv.count, telemetryEnvelope.count))).rounded(.down))
        )

        struct Candidate {
            let deltaMs: Int64
            let ncc: Double
            let score: Double
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(maxShiftBins * 2 + 1)

        for shiftBin in (-maxShiftBins)...maxShiftBins {
            let deltaMs = Int64(shiftBin) * gridStepMs
            let effectiveOffsetMs = baselineOffsetMs + deltaMs
            let offsetBins = Int((Double(effectiveOffsetMs) / Double(gridStepMs)).rounded())

            guard let ncc = overlapNCC(
                visual: visualEnv,
                telemetry: telemetryEnvelope,
                offsetBins: offsetBins,
                minOverlap: minRequiredOverlap
            ) else {
                continue
            }

            let prior = exp(-pow(Double(deltaMs) / 5_000.0, 2.0))
            let score = ncc + 0.025 * prior
            candidates.append(Candidate(deltaMs: deltaMs, ncc: ncc, score: score))
        }

        guard let bestIdx = candidates.indices.max(by: { candidates[$0].score < candidates[$1].score }) else {
            return insufficient(shake: visualBuilt.shakeFraction)
        }

        let best = candidates[bestIdx]

        // Quadratic sub-bin refinement using raw NCC around the peak, snapped to nearest 50 ms.
        var refinedDeltaMs = best.deltaMs
        if bestIdx > 0 && bestIdx + 1 < candidates.count {
            let left = candidates[bestIdx - 1]
            let right = candidates[bestIdx + 1]
            if left.deltaMs == best.deltaMs - gridStepMs && right.deltaMs == best.deltaMs + gridStepMs {
                let denom = (left.ncc - 2.0 * best.ncc + right.ncc)
                if denom < -1e-6 {
                    let frac = min(0.5, max(-0.5, 0.5 * (left.ncc - right.ncc) / denom))
                    let rawMs = Double(best.deltaMs) + frac * Double(gridStepMs)
                    refinedDeltaMs = Int64((rawMs / 50.0).rounded()) * 50
                }
            }
        }

        // Peak distinctness: compare primary NCC against best peak at least 1.2s away.
        var secondDistinctNCC = 0.0
        for cand in candidates where abs(cand.deltaMs - best.deltaMs) >= distinctPeakSeparationMs {
            if cand.ncc > secondDistinctNCC {
                secondDistinctNCC = cand.ncc
            }
        }
        let peakMargin = max(0.0, best.ncc - secondDistinctNCC)

        let confidence: ShotVideoAutoAlignConfidence
        if best.ncc >= highConfidenceMinNCC && peakMargin >= highConfidenceMinMargin {
            confidence = .high
        } else if best.ncc >= mediumConfidenceMinNCC && peakMargin >= mediumConfidenceMinMargin {
            confidence = .medium
        } else {
            confidence = .low
        }

        let reportedDeltaMs = (confidence == .low) ? 0 : refinedDeltaMs
        return ShotVideoAutoAlignEstimate(
            suggestedDeltaMs: reportedDeltaMs,
            suggestedEffectiveOffsetMs: baselineOffsetMs + reportedDeltaMs,
            correlation: max(0.0, best.ncc),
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
            warm[i] = lastW
        }

        let centerP15 = percentile(center, p: 0.15)
        let centerP95 = percentile(center, p: 0.95)
        let centerSpan = centerP95 - centerP15

        let warmP15 = percentile(warm, p: 0.15)
        let warmP95 = percentile(warm, p: 0.95)
        let warmSpan = warmP95 - warmP15

        guard centerSpan >= minVisualEnergySpan || warmSpan >= (minVisualEnergySpan * 2.5) else {
            return BuiltVisualEnvelope(envelope: [], hasUsableDynamicRange: false, shakeFraction: 0)
        }

        // Measure whole-frame camera shake on active motion frames.
        let activeThreshold = centerP15 + max(0.002, centerSpan * 0.25)
        var activeCount = 0
        var shakeCount = 0
        for i in 0..<binCount where center[i] >= activeThreshold {
            activeCount += 1
            if border[i] > 0 && border[i] >= center[i] * 0.85 {
                shakeCount += 1
            }
        }
        let shakeFraction = activeCount > 0 ? Double(shakeCount) / Double(activeCount) : 0

        let hasWarm = warmSpan >= minVisualEnergySpan
        let safeCenterSpan = max(centerSpan, 1e-6)
        let safeWarmSpan = max(warmSpan, 1e-6)

        var combined = [Double](repeating: 0, count: binCount)
        for i in 0..<binCount {
            let normC = min(1.5, max(0.0, (center[i] - centerP15) / safeCenterSpan))
            if hasWarm {
                let normW = min(1.5, max(0.0, (warm[i] - warmP15) / safeWarmSpan))
                combined[i] = 0.78 * normC + 0.22 * normW
            } else {
                combined[i] = normC
            }
        }

        return BuiltVisualEnvelope(
            envelope: smooth3Tap(combined),
            hasUsableDynamicRange: true,
            shakeFraction: shakeFraction
        )
    }

    private static func buildTelemetryEnvelope(
        points: [ShotPoint],
        shotDurationMs: Int64
    ) -> ([Double], ShotVideoAutoAlignSignalSource) {
        guard !points.isEmpty, shotDurationMs >= Int64(minOverlapBins) * gridStepMs else {
            return ([], .pressureFlow)
        }

        let binCount = max(1, Int(shotDurationMs / gridStepMs) + 1)

        // Check whether meaningful beverage/scale flow telemetry exists across >= 1.5s.
        var rawOutFlow = [Double](repeating: 0, count: binCount)
        var activeScaleFlowBins = 0

        let baselineWeightHg: Int? = points.prefix(5).compactMap { $0.beverageHundredthsGram ?? $0.weightHundredthsGram }.first
        var weightSeries = [Double?](repeating: nil, count: binCount)
        var directFlowSeries = [Double?](repeating: nil, count: binCount)

        for pt in points {
            let idx = min(binCount - 1, max(0, Int((Double(pt.elapsedMs) / Double(gridStepMs)).rounded())))
            if let f = pt.scaleFlowHundredths, f >= 0 {
                directFlowSeries[idx] = Double(f) / 100.0
            }
            if let bev = pt.beverageHundredthsGram {
                weightSeries[idx] = Double(max(0, bev)) / 100.0
            } else if let rawW = pt.weightHundredthsGram {
                weightSeries[idx] = Double(max(0, rawW - (baselineWeightHg ?? 0))) / 100.0
            }
        }

        // Fill small gaps (<= 300 ms) in weight series for clean finite-difference derivative.
        var filledWeight = weightSeries
        var lastWeight: Double?
        var lastWeightIdx = -10
        for i in 0..<binCount {
            if let w = filledWeight[i] {
                lastWeight = w
                lastWeightIdx = i
            } else if let lw = lastWeight, (i - lastWeightIdx) <= 3 {
                filledWeight[i] = lw
            }
        }

        let leadBins = Int(physicalDropFlightLeadMs / gridStepMs)
        for i in 0..<binCount {
            let flow: Double
            if let direct = directFlowSeries[i] {
                flow = direct
            } else if i >= 2, i + 2 < binCount,
                      let wPrev = filledWeight[i - 2],
                      let wNext = filledWeight[i + 2] {
                flow = max(0.0, (wNext - wPrev) / 0.4)
            } else {
                flow = 0
            }
            if flow >= 0.15 {
                activeScaleFlowBins += 1
            }
            // Shift scale flow earlier by `physicalDropFlightLeadMs` (~200 ms) so basket-exit visuals
            // align with basket-level extraction time rather than cup-bottom arrival delay.
            let targetIdx = max(0, i - leadBins)
            rawOutFlow[targetIdx] = max(rawOutFlow[targetIdx], flow)
        }

        if activeScaleFlowBins >= 15 {
            let p95 = max(0.3, percentile(rawOutFlow, p: 0.95))
            let normalized = rawOutFlow.map { min(1.5, max(0.0, $0 / p95)) }
            return (smooth3Tap(normalized), .beverageFlow)
        }

        // Fallback without scale: build brewing pressure × machine flow activity envelope.
        var rawPressureFlow = [Double](repeating: 0, count: binCount)
        var lastVal = 0.0
        var ptCursor = 0
        for i in 0..<binCount {
            let binMs = Int64(i) * gridStepMs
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
                // Smooth post-stop taper matching residual drip decay (~400–600 ms).
                lastVal *= 0.65
            }
            rawPressureFlow[i] = lastVal
        }
        return (smooth3Tap(rawPressureFlow), .pressureFlow)
    }

    // MARK: - Math Helpers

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
