import Foundation

// MARK: - On-Device Visual Activity, Remembered Stream ROI & Auto-Alignment Contracts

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

/// User-pinned espresso-stream focus box stored in **displayed (post-rotation) normalized video
/// image coordinates** (`0...1`, excluding letterbox/pillarbox black bars).
/// Persisted per camera source inside local non-backed-up `shot_camera_v1` so fixed countertop
/// stands reuse the exact portafilter region automatically.
public struct ShotVideoStreamRoi: Codable, Equatable, Hashable, Sendable {
    public static let defaultHalfExtent: Double = 0.08 // 16% × 16% focus box
    public static let minHalfExtent: Double = 0.04
    public static let maxHalfExtent: Double = 0.25

    public let centerX: Double
    public let centerY: Double
    public let halfExtent: Double

    public init(centerX: Double, centerY: Double, halfExtent: Double = defaultHalfExtent) {
        let clampedHalf = halfExtent.isFinite
            ? min(Self.maxHalfExtent, max(Self.minHalfExtent, halfExtent))
            : Self.defaultHalfExtent
        self.halfExtent = clampedHalf
        self.centerX = centerX.isFinite ? min(1.0 - clampedHalf * 0.5, max(clampedHalf * 0.5, centerX)) : 0.5
        self.centerY = centerY.isFinite ? min(1.0 - clampedHalf * 0.5, max(clampedHalf * 0.5, centerY)) : 0.5
    }

    public var normalizedRect: ShotVideoNormalizedRect {
        let minX = max(0.0, centerX - halfExtent)
        let minY = max(0.0, centerY - halfExtent)
        let maxX = min(1.0, centerX + halfExtent)
        let maxY = min(1.0, centerY + halfExtent)
        return ShotVideoNormalizedRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }
}

/// Axis-aligned normalized rectangle (`0...1`) inside an image or raw `CVPixelBuffer`.
public struct ShotVideoNormalizedRect: Equatable, Hashable, Sendable {
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double

    public var width: Double { max(0, maxX - minX) }
    public var height: Double { max(0, maxY - minY) }

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let x0 = min(1.0, max(0.0, min(minX, maxX)))
        let x1 = min(1.0, max(0.0, max(minX, maxX)))
        let y0 = min(1.0, max(0.0, min(minY, maxY)))
        let y1 = min(1.0, max(0.0, max(minY, maxY)))
        self.minX = x0
        self.minY = y0
        self.maxX = max(x0 + 1e-4, x1)
        self.maxY = max(y0 + 1e-4, y1)
    }
}

/// Pure-Swift 2D affine matrix matching `CGAffineTransform` (`x' = a*x + c*y + tx`, `y' = b*x + d*y + ty`).
public struct ShotVideoAffine2D: Equatable, Hashable, Sendable {
    public let a: Double
    public let b: Double
    public let c: Double
    public let d: Double
    public let tx: Double
    public let ty: Double

    public static let identity = ShotVideoAffine2D(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static func translation(x: Double, y: Double) -> ShotVideoAffine2D {
        ShotVideoAffine2D(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y)
    }

    public static func rotation(degreesClockwise: Int) -> ShotVideoAffine2D {
        let norm = ((degreesClockwise % 360) + 360) % 360
        switch norm {
        case 0:
            return .identity
        case 90:
            return ShotVideoAffine2D(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case 180:
            return ShotVideoAffine2D(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 270:
            return ShotVideoAffine2D(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        default:
            let r = Double(norm) * .pi / 180.0
            return ShotVideoAffine2D(a: cos(r), b: sin(r), c: -sin(r), d: cos(r), tx: 0, ty: 0)
        }
    }

    public func concatenating(_ next: ShotVideoAffine2D) -> ShotVideoAffine2D {
        ShotVideoAffine2D(
            a: a * next.a + b * next.c,
            b: a * next.b + b * next.d,
            c: c * next.a + d * next.c,
            d: c * next.b + d * next.d,
            tx: tx * next.a + ty * next.c + next.tx,
            ty: tx * next.b + ty * next.d + next.ty
        )
    }

    public func apply(x: Double, y: Double) -> (x: Double, y: Double) {
        (a * x + c * y + tx, b * x + d * y + ty)
    }

    public func inverted() -> ShotVideoAffine2D? {
        let det = a * d - b * c
        guard abs(det) > 1e-9 else { return nil }
        return ShotVideoAffine2D(
            a: d / det,
            b: -b / det,
            c: -c / det,
            d: a / det,
            tx: (c * ty - d * tx) / det,
            ty: (b * tx - a * ty) / det
        )
    }
}

/// Pure coordinate mapper bridging SwiftUI `.resizeAspect` viewports, displayed rotated video
/// coordinates (`ShotVideoStreamRoi`), and raw `CVPixelBuffer` sensor pixel coordinates.
public enum ShotVideoRoiCoordinateMapper {
    public struct Rect2D: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = max(0, width)
            self.height = max(0, height)
        }
    }

    /// Computes the exact visible `.resizeAspect` picture frame inside a container viewport.
    public static func aspectFitVideoRect(
        containerWidth: Double,
        containerHeight: Double,
        displayAspectRatio: Double
    ) -> Rect2D {
        guard containerWidth > 0, containerHeight > 0, displayAspectRatio.isFinite, displayAspectRatio > 0 else {
            return Rect2D(x: 0, y: 0, width: max(0, containerWidth), height: max(0, containerHeight))
        }
        let containerAspect = containerWidth / containerHeight
        if containerAspect > displayAspectRatio {
            let fittedW = containerHeight * displayAspectRatio
            return Rect2D(x: (containerWidth - fittedW) * 0.5, y: 0, width: fittedW, height: containerHeight)
        } else {
            let fittedH = containerWidth / displayAspectRatio
            return Rect2D(x: 0, y: (containerHeight - fittedH) * 0.5, width: containerWidth, height: fittedH)
        }
    }

    /// Converts a local SwiftUI tap inside the video container into a clamped displayed `ShotVideoStreamRoi`.
    public static func roiFromContainerTap(
        tapX: Double,
        tapY: Double,
        containerWidth: Double,
        containerHeight: Double,
        displayAspectRatio: Double,
        halfExtent: Double = ShotVideoStreamRoi.defaultHalfExtent
    ) -> ShotVideoStreamRoi? {
        let fit = aspectFitVideoRect(
            containerWidth: containerWidth,
            containerHeight: containerHeight,
            displayAspectRatio: displayAspectRatio
        )
        guard fit.width > 1, fit.height > 1 else { return nil }
        let u = (tapX - fit.x) / fit.width
        let v = (tapY - fit.y) / fit.height
        return ShotVideoStreamRoi(centerX: u, centerY: v, halfExtent: halfExtent)
    }

    /// Converts a displayed `ShotVideoStreamRoi` into a SwiftUI overlay box inside the video container.
    public static func overlayRectInContainer(
        roi: ShotVideoStreamRoi,
        containerWidth: Double,
        containerHeight: Double,
        displayAspectRatio: Double
    ) -> Rect2D {
        let fit = aspectFitVideoRect(
            containerWidth: containerWidth,
            containerHeight: containerHeight,
            displayAspectRatio: displayAspectRatio
        )
        let norm = roi.normalizedRect
        return Rect2D(
            x: fit.x + norm.minX * fit.width,
            y: fit.y + norm.minY * fit.height,
            width: norm.width * fit.width,
            height: norm.height * fit.height
        )
    }

    /// Maps a displayed-space `ShotVideoStreamRoi` back into normalized raw `CVPixelBuffer` coordinates
    /// (`0...1 × 0...1`) by inverting `normalized(preferredTransform) • rotation(displayRotationDegrees)`.
    public static func mapDisplayRoiToRawRect(
        roi: ShotVideoStreamRoi,
        naturalWidth: Double,
        naturalHeight: Double,
        preferredTransform: ShotVideoAffine2D,
        displayRotationDegrees: Int
    ) -> ShotVideoNormalizedRect {
        guard naturalWidth > 1, naturalHeight > 1 else {
            return roi.normalizedRect
        }

        // 1. Normalize `preferredTransform` so transformed raw frame starts at (0, 0).
        let rawCorners: [(Double, Double)] = [
            (0, 0), (naturalWidth, 0), (0, naturalHeight), (naturalWidth, naturalHeight),
        ]
        let t0Pts = rawCorners.map { preferredTransform.apply(x: $0.0, y: $0.1) }
        let minX0 = t0Pts.map(\.x).min() ?? 0
        let minY0 = t0Pts.map(\.y).min() ?? 0
        let normTrack = preferredTransform.concatenating(.translation(x: -minX0, y: -minY0))

        // 2. Apply user clockwise display rotation and normalize again to (0, 0)...(displayW, displayH).
        let combined0 = normTrack.concatenating(.rotation(degreesClockwise: displayRotationDegrees))
        let t1Pts = rawCorners.map { combined0.apply(x: $0.0, y: $0.1) }
        let minX1 = t1Pts.map(\.x).min() ?? 0
        let maxX1 = t1Pts.map(\.x).max() ?? naturalWidth
        let minY1 = t1Pts.map(\.y).min() ?? 0
        let maxY1 = t1Pts.map(\.y).max() ?? naturalHeight
        let displayW = max(1.0, maxX1 - minX1)
        let displayH = max(1.0, maxY1 - minY1)
        let rawToDisplay = combined0.concatenating(.translation(x: -minX1, y: -minY1))

        guard let displayToRaw = rawToDisplay.inverted() else {
            return roi.normalizedRect
        }

        let norm = roi.normalizedRect
        let dispCorners: [(Double, Double)] = [
            (norm.minX * displayW, norm.minY * displayH),
            (norm.maxX * displayW, norm.minY * displayH),
            (norm.minX * displayW, norm.maxY * displayH),
            (norm.maxX * displayW, norm.maxY * displayH),
        ]
        let mappedRaw = dispCorners.map { displayToRaw.apply(x: $0.0, y: $0.1) }
        let rMinX = (mappedRaw.map(\.x).min() ?? 0) / naturalWidth
        let rMaxX = (mappedRaw.map(\.x).max() ?? naturalWidth) / naturalWidth
        let rMinY = (mappedRaw.map(\.y).min() ?? 0) / naturalHeight
        let rMaxY = (mappedRaw.map(\.y).max() ?? naturalHeight) / naturalHeight
        return ShotVideoNormalizedRect(minX: rMinX, minY: rMinY, maxX: rMaxX, maxY: rMaxY)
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

/// High-resolution cropped stream ROI (`cropGridSize × cropGridSize`) paired with full-frame
/// outside-ROI background reference cells for AE/AWB drift cancellation and shake detection.
public struct ShotVideoPinnedCropGridFrame: Equatable, Sendable {
    public let timeMs: Int64
    public let cropLuma: [Float]
    public let cropWarm: [Float]
    public let bgLuma: [Float]
    public let bgWarm: [Float]

    public init(
        timeMs: Int64,
        cropLuma: [Float],
        cropWarm: [Float],
        bgLuma: [Float],
        bgWarm: [Float]
    ) {
        self.timeMs = max(0, timeMs)
        self.cropLuma = cropLuma
        self.cropWarm = cropWarm
        self.bgLuma = bgLuma
        self.bgWarm = bgWarm
    }
}

/// Pure deterministic spatial-temporal ROI reducer converting low-resolution `(luma, warm)` frames
/// (either full-frame `48×48` auto mode or user-pinned `16×16` high-res crop + outside background)
/// into AE/AWB-compensated `ShotVideoActivitySample`s.
public enum ShotVideoActivityGridReducer {
    public static let defaultGridSize = 48
    public static let defaultRoiCellCount = 16
    public static let pinnedCropGridSize = 16
    public static let pinnedCropTopCells = 24
    public static let pinnedBackgroundGridSize = 24

    /// Full-frame unsupervised mode: locks onto compact `Top-16` (~0.75% of interior on `48×48`)
    /// with delayed `1.0s..2.2s` quiet baseline (skipping tap-start movement), warm-espresso bias,
    /// early-motion suppression, zero-phase centered motion, and `[p50..p90]` background floor.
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

        // 1. Delayed quiet opening baseline: on clips >= 4.0s, sample frames 10..<22 (1.0s..2.2s)
        //    to avoid tap-start arm/mount motion in 0..1.0s while staying strictly pre-first-drip.
        let baselineRange = quietBaselineRange(frameCount: frameCount)
        let baselineLen = baselineRange.count
        var baseLuma = [Double](repeating: 0, count: interiorCount)
        var baseWarm = [Double](repeating: 0, count: interiorCount)
        var scratchBase = [Double](repeating: 0, count: baselineLen)

        for localIdx in 0..<interiorCount {
            let cellIdx = interiorCells[localIdx]
            for (k, t) in baselineRange.enumerated() {
                scratchBase[k] = Double(frames[t].luma[cellIdx])
            }
            baseLuma[localIdx] = median(&scratchBase)

            for (k, t) in baselineRange.enumerated() {
                scratchBase[k] = Double(frames[t].warm[cellIdx])
            }
            baseWarm[localIdx] = median(&scratchBase)
        }

        // 2. Per-frame AE/flicker/AWB compensated motion and appearance contrast matrices.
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
                appearCellMajor[i * frameCount + t] = absLumaShift + 1.15 * warmGain
            }
        }

        // 3. Rank interior cells by sustained temporal saliency (`p80 - p15`), rewarding warm
        //    espresso contrast and penalizing cells already jittering during 0..2.2s opening.
        let earlyMotionEnd = min(frameCount, 22)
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

            var earlySum = 0.0
            let earlySamples = max(1, earlyMotionEnd - 1)
            if earlyMotionEnd > 1 {
                for t in 1..<earlyMotionEnd {
                    earlySum += motionCellMajor[offset + t]
                }
            }
            let earlyMean = earlySum / Double(earlySamples)

            for t in 0..<frameCount {
                colBuf[t] = appearCellMajor[offset + t]
            }
            colBuf.sort()
            let appearSpan = sortedQuantile(colBuf, p: 0.80) - sortedQuantile(colBuf, p: 0.15)

            let netMotionSaliency = max(0.0, motionSpan - 0.75 * earlyMean)
            let score = netMotionSaliency + 0.65 * appearSpan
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
                bgMotionSeries[t] = upperMiddleQuantileMean(&bgBuf)
            }
        }

        return finalizeZeroPhaseSamples(
            timesMs: frames.map(\.timeMs),
            rawRoiMotion: rawRoiMotion,
            roiLumaDepart: roiLumaDepart,
            roiAppear: roiAppear,
            bgMotionSeries: bgMotionSeries
        )
    }

    /// Pinned-ROI mode: extracts high-resolution stream activity strictly inside the user's pinned
    /// portafilter/stream box (`cropLuma`/`cropWarm`, selecting Top-24 fine cells) while learning
    /// per-frame AE/AWB drift and `[p50..p90]` vibration/shake reference exclusively from the
    /// outside-box background (`bgLuma`/`bgWarm`).
    public static func reducePinnedCrop(
        frames: [ShotVideoPinnedCropGridFrame],
        topCropCells: Int = pinnedCropTopCells
    ) -> [ShotVideoActivitySample] {
        guard frames.count >= 2 else {
            return frames.map { ShotVideoActivitySample(timeMs: $0.timeMs, centerMotionEnergy: 0) }
        }
        let cropCount = frames[0].cropLuma.count
        let bgCount = frames[0].bgLuma.count
        guard cropCount >= 4,
              frames.allSatisfy({
                  $0.cropLuma.count == cropCount
                      && $0.cropWarm.count == cropCount
                      && $0.bgLuma.count == bgCount
                      && $0.bgWarm.count == bgCount
              }) else {
            return []
        }

        let frameCount = frames.count
        let baselineRange = quietBaselineRange(frameCount: frameCount)
        let baselineLen = baselineRange.count
        var scratchBase = [Double](repeating: 0, count: baselineLen)

        var baseCropLuma = [Double](repeating: 0, count: cropCount)
        var baseCropWarm = [Double](repeating: 0, count: cropCount)
        for i in 0..<cropCount {
            for (k, t) in baselineRange.enumerated() { scratchBase[k] = Double(frames[t].cropLuma[i]) }
            baseCropLuma[i] = median(&scratchBase)
            for (k, t) in baselineRange.enumerated() { scratchBase[k] = Double(frames[t].cropWarm[i]) }
            baseCropWarm[i] = median(&scratchBase)
        }

        var baseBgLuma = [Double](repeating: 0, count: bgCount)
        var baseBgWarm = [Double](repeating: 0, count: bgCount)
        for i in 0..<bgCount {
            for (k, t) in baselineRange.enumerated() { scratchBase[k] = Double(frames[t].bgLuma[i]) }
            baseBgLuma[i] = median(&scratchBase)
            for (k, t) in baselineRange.enumerated() { scratchBase[k] = Double(frames[t].bgWarm[i]) }
            baseBgWarm[i] = median(&scratchBase)
        }

        var cropMotionCM = [Double](repeating: 0, count: cropCount * frameCount)
        var cropDepartCM = [Double](repeating: 0, count: cropCount * frameCount)
        var cropAppearCM = [Double](repeating: 0, count: cropCount * frameCount)
        var bgMotionSeries = [Double](repeating: 0, count: frameCount)

        var bgStepBuf = [Double](repeating: 0, count: bgCount)
        var bgLumaBuf = [Double](repeating: 0, count: bgCount)
        var bgWarmBuf = [Double](repeating: 0, count: bgCount)
        var bgMotionBuf = [Double](repeating: 0, count: bgCount)

        for t in 0..<frameCount {
            let f = frames[t]
            var globalStep = 0.0
            var globalLumaDrift = 0.0
            var globalWarmDrift = 0.0

            if bgCount > 0 {
                if t > 0 {
                    let prevBg = frames[t - 1].bgLuma
                    for i in 0..<bgCount {
                        bgStepBuf[i] = Double(f.bgLuma[i]) - Double(prevBg[i])
                    }
                    var stepSort = bgStepBuf
                    globalStep = median(&stepSort)
                    for i in 0..<bgCount {
                        bgMotionBuf[i] = abs(bgStepBuf[i] - globalStep)
                    }
                    bgMotionSeries[t] = upperMiddleQuantileMean(&bgMotionBuf)
                }

                for i in 0..<bgCount {
                    bgLumaBuf[i] = Double(f.bgLuma[i]) - baseBgLuma[i]
                    bgWarmBuf[i] = Double(f.bgWarm[i]) - baseBgWarm[i]
                }
                globalLumaDrift = median(&bgLumaBuf)
                globalWarmDrift = median(&bgWarmBuf)
            }

            if t > 0 {
                let prevCrop = frames[t - 1].cropLuma
                for i in 0..<cropCount {
                    let d = Double(f.cropLuma[i]) - Double(prevCrop[i])
                    cropMotionCM[i * frameCount + t] = abs(d - globalStep)
                }
            }

            for i in 0..<cropCount {
                let absLumaShift = abs((Double(f.cropLuma[i]) - baseCropLuma[i]) - globalLumaDrift)
                let warmGain = max(0.0, (Double(f.cropWarm[i]) - baseCropWarm[i]) - globalWarmDrift)
                cropDepartCM[i * frameCount + t] = absLumaShift
                cropAppearCM[i * frameCount + t] = absLumaShift + 1.15 * warmGain
            }
        }

        // Select Top fine cells strictly inside the user's pinned crop box.
        let earlyMotionEnd = min(frameCount, 22)
        var scores: [(idx: Int, score: Double)] = []
        scores.reserveCapacity(cropCount)
        var colBuf = [Double](repeating: 0, count: frameCount)

        for i in 0..<cropCount {
            let off = i * frameCount
            for t in 0..<frameCount { colBuf[t] = cropMotionCM[off + t] }
            colBuf.sort()
            let mSpan = sortedQuantile(colBuf, p: 0.80) - sortedQuantile(colBuf, p: 0.15)

            var earlySum = 0.0
            let earlySamples = max(1, earlyMotionEnd - 1)
            if earlyMotionEnd > 1 {
                for t in 1..<earlyMotionEnd { earlySum += cropMotionCM[off + t] }
            }
            let earlyMean = earlySum / Double(earlySamples)

            for t in 0..<frameCount { colBuf[t] = cropAppearCM[off + t] }
            colBuf.sort()
            let aSpan = sortedQuantile(colBuf, p: 0.80) - sortedQuantile(colBuf, p: 0.15)

            let score = max(0.0, mSpan - 0.50 * earlyMean) + 0.65 * aSpan
            scores.append((idx: i, score: score))
        }

        scores.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.idx < rhs.idx
        }

        let targetK = min(max(4, topCropCells), cropCount)
        let selected = scores.prefix(targetK).map(\.idx)
        let invK = 1.0 / Double(selected.count)

        var rawRoiMotion = [Double](repeating: 0, count: frameCount)
        var roiLumaDepart = [Double](repeating: 0, count: frameCount)
        var roiAppear = [Double](repeating: 0, count: frameCount)

        for t in 0..<frameCount {
            var mSum = 0.0
            var dSum = 0.0
            var aSum = 0.0
            for idx in selected {
                mSum += cropMotionCM[idx * frameCount + t]
                dSum += cropDepartCM[idx * frameCount + t]
                aSum += cropAppearCM[idx * frameCount + t]
            }
            rawRoiMotion[t] = mSum * invK
            roiLumaDepart[t] = dSum * invK
            roiAppear[t] = aSum * invK
        }

        return finalizeZeroPhaseSamples(
            timesMs: frames.map(\.timeMs),
            rawRoiMotion: rawRoiMotion,
            roiLumaDepart: roiLumaDepart,
            roiAppear: roiAppear,
            bgMotionSeries: bgMotionSeries
        )
    }

    // MARK: - Shared Helpers

    private static func quietBaselineRange(frameCount: Int) -> Range<Int> {
        if frameCount >= 40 {
            return 10..<min(22, frameCount)
        }
        return 0..<min(10, max(3, frameCount / 4))
    }

    private static func upperMiddleQuantileMean(_ values: inout [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        values.sort()
        let lo = Int((Double(values.count) * 0.50).rounded(.down))
        let hi = max(lo + 1, Int((Double(values.count) * 0.90).rounded(.down)))
        let clampedHi = min(values.count, hi)
        var sum = 0.0
        for j in lo..<clampedHi {
            sum += values[j]
        }
        return sum / Double(max(1, clampedHi - lo))
    }

    private static func finalizeZeroPhaseSamples(
        timesMs: [Int64],
        rawRoiMotion: [Double],
        roiLumaDepart: [Double],
        roiAppear: [Double],
        bgMotionSeries: [Double]
    ) -> [ShotVideoActivitySample] {
        let frameCount = timesMs.count
        var smoothDepart = roiLumaDepart
        if frameCount >= 3 {
            for t in 1..<(frameCount - 1) {
                smoothDepart[t] = 0.25 * roiLumaDepart[t - 1] + 0.50 * roiLumaDepart[t] + 0.25 * roiLumaDepart[t + 1]
            }
        }

        var samples: [ShotVideoActivitySample] = []
        samples.reserveCapacity(frameCount)
        for t in 0..<frameCount {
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
                    timeMs: timesMs[t],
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
    /// Activity-envelope normalized cross-correlation (`-1...1`).
    public let envCorrelation: Double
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
        envCorrelation: Double = 0,
        edgeCorrelation: Double = 0,
        peakMargin: Double,
        confidence: ShotVideoAutoAlignConfidence,
        signalSource: ShotVideoAutoAlignSignalSource,
        shakeFraction: Double
    ) {
        self.suggestedDeltaMs = suggestedDeltaMs
        self.suggestedEffectiveOffsetMs = suggestedEffectiveOffsetMs
        self.correlation = min(1.0, max(0.0, correlation))
        self.envCorrelation = min(1.0, max(-1.0, envCorrelation))
        self.edgeCorrelation = min(1.0, max(-1.0, edgeCorrelation))
        self.peakMargin = max(0.0, peakMargin)
        self.confidence = confidence
        self.signalSource = signalSource
        self.shakeFraction = min(1.0, max(0.0, shakeFraction))
    }
}

// MARK: - Semantic Anchor Detection, Weight-Derived Outflow & Exact Offset Math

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

    /// Computes per-point cup outflow (g/s) for `ShotVideoSyncMiniCurveView`, preferring direct
    /// `scaleFlowHundredths`, falling back to smoothed finite-difference outflow derived from
    /// `beverageHundredthsGram` / `weightHundredthsGram` on weight-only scales (e.g. DiFluid,
    /// Felicita, Acaia), and falling back to machine water flow (mL/s) only when no scale data exists.
    public static func outflowSeries(points sortedPoints: [ShotPoint]) -> (values: [Double], usesScaleOutflow: Bool) {
        guard !sortedPoints.isEmpty else { return ([], false) }

        let activeDirectCount = sortedPoints.reduce(into: 0) { count, pt in
            if (pt.scaleFlowHundredths ?? 0) >= 15 { count += 1 }
        }
        if activeDirectCount >= 3 {
            let values = sortedPoints.map { Double(max(0, $0.scaleFlowHundredths ?? 0)) / 100.0 }
            return (values, true)
        }

        let baselineWeightHg: Int? = sortedPoints.prefix(5).compactMap {
            $0.beverageHundredthsGram ?? $0.weightHundredthsGram
        }.first
        let netWeightsG: [Double?] = sortedPoints.map { pt in
            if let bev = pt.beverageHundredthsGram {
                return Double(max(0, bev)) / 100.0
            }
            if let raw = pt.weightHundredthsGram {
                return Double(max(0, raw - (baselineWeightHg ?? 0))) / 100.0
            }
            return nil
        }
        let maxNetWeightG = netWeightsG.compactMap { $0 }.max() ?? 0
        if maxNetWeightG >= 2.0, sortedPoints.count >= 3 {
            // Centered ±400 ms slope on net cup weight -> smooth real beverage outflow (0 before first drip).
            var raw = [Double](repeating: 0, count: sortedPoints.count)
            for i in sortedPoints.indices {
                let t = sortedPoints[i].elapsedMs
                var lo = i
                while lo > 0 && (t - sortedPoints[lo].elapsedMs) < 400 {
                    lo -= 1
                }
                var hi = i
                while hi + 1 < sortedPoints.count && (sortedPoints[hi].elapsedMs - t) < 400 {
                    hi += 1
                }
                let dtMs = sortedPoints[hi].elapsedMs - sortedPoints[lo].elapsedMs
                if dtMs >= 150, let wLo = netWeightsG[lo], let wHi = netWeightsG[hi] {
                    raw[i] = max(0.0, min(8.0, (wHi - wLo) / (Double(dtMs) / 1_000.0)))
                }
            }
            var smoothed = raw
            for i in 1..<(raw.count - 1) {
                smoothed[i] = 0.25 * raw[i - 1] + 0.50 * raw[i] + 0.25 * raw[i + 1]
            }
            return (smoothed, true)
        }

        let machineFlow = sortedPoints.map { Double(max(0, $0.machineFlowTenthsMlPerSecond)) / 10.0 }
        return (machineFlow, false)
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
public enum ShotVideoAutoAligner {
    public static let gridStepMs: Int64 = 100
    public static let minOverlapBins = 30 // 3.0 seconds
    public static let minVisualBins = 20  // 2.0 seconds
    public static let physicalDropFlightLeadMs: Int64 = 200
    public static let minAutomaticApplyDeltaMs: Int64 = 80
    public static let maxAutomaticApplyDeltaMs: Int64 = 3_500
    public static let defaultMaxSearchDeltaMs: Int64 = 5_000
    public static let calibratedMaxSearchDeltaMs: Int64 = 2_000
    public static let calibratedMinEffectiveOffsetMs: Int64 = -1_000
    public static let calibratedMaxEffectiveOffsetMs: Int64 = 3_500

    private static let minVisualEnergySpan = 0.004
    private static let maxAllowedShakeFraction = 0.78
    private static let postStopPadBins = 25 // 2.5s post-stop drip taper so trailing clip silence locks onto pump stop
    private static let highConfidenceMinCombined = 0.55
    private static let highConfidenceMinEdgeNCC = 0.30
    private static let highConfidenceMinMargin = 0.06
    private static let mediumConfidenceMinCombined = 0.44
    private static let mediumConfidenceMinEdgeNCC = 0.22
    private static let mediumConfidenceMinMargin = 0.04
    private static let distinctPeakSeparationMs: Int64 = 2_000
    private static let fallbackPeakSeparationMs: Int64 = 2_500

    public static func estimateAlignment(
        visualSamples: [ShotVideoActivitySample],
        telemetryPoints: [ShotPoint],
        baselineOffsetMs: Int64,
        clipDurationMs: Int64,
        shotDurationMs: Int64 = 0,
        maxSearchDeltaMs: Int64 = defaultMaxSearchDeltaMs,
        isHardwareCalibrated: Bool = false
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
                envCorrelation: 0,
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
                envCorrelation: 0,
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

        let requestedMaxDelta = max(gridStepMs, abs(maxSearchDeltaMs))
        let clampedMaxDelta = isHardwareCalibrated
            ? min(requestedMaxDelta, calibratedMaxSearchDeltaMs)
            : requestedMaxDelta
        let maxShiftBins = Int(clampedMaxDelta / gridStepMs)
        let minRequiredOverlap = max(
            minOverlapBins,
            Int((0.40 * Double(min(visualEnv.count, telemetryEnvelope.count))).rounded(.down))
        )

        let priorScaleMs: Double = isHardwareCalibrated ? 1_500.0 : 5_000.0
        let priorWeight: Double = isHardwareCalibrated ? 0.035 : 0.020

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

            // Physical causality guard for hardware-calibrated triggered cameras: a clip started
            // by `handleShotStarted` cannot start multi-seconds before shot start to crop away noise.
            if isHardwareCalibrated {
                if effectiveOffsetMs < calibratedMinEffectiveOffsetMs || effectiveOffsetMs > calibratedMaxEffectiveOffsetMs {
                    continue
                }
            }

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

            let prior = exp(-pow(Double(deltaMs) / priorScaleMs, 2.0))
            let score = combined + priorWeight * prior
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

        // Distinct peak margin: compare against highest distinct local peak >= 2.0s away.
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

        // Strict transition-edge correlation gate: never accept broad-hump coincidences whose
        // actual first-drip / pump-stop edges do not align (`edgeNCC < 0.22`).
        let confidence: ShotVideoAutoAlignConfidence
        if (best.combined >= highConfidenceMinCombined
                && best.edgeNCC >= highConfidenceMinEdgeNCC
                && peakMargin >= highConfidenceMinMargin)
            || (best.envNCC >= 0.72 && best.edgeNCC >= 0.35 && peakMargin >= 0.03) {
            confidence = .high
        } else if (best.combined >= mediumConfidenceMinCombined
                && best.edgeNCC >= mediumConfidenceMinEdgeNCC
                && peakMargin >= mediumConfidenceMinMargin)
            || (best.envNCC >= 0.58 && best.edgeNCC >= 0.25 && peakMargin >= 0.025) {
            confidence = .medium
        } else {
            confidence = .low
        }

        let reportedDeltaMs = (confidence == .low) ? 0 : refinedDeltaMs
        return ShotVideoAutoAlignEstimate(
            suggestedDeltaMs: reportedDeltaMs,
            suggestedEffectiveOffsetMs: baselineOffsetMs + reportedDeltaMs,
            correlation: max(0.0, best.combined),
            envCorrelation: best.envNCC,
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
