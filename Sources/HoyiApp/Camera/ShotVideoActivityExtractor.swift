@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import HoyiData

/// Fast, strictly offline, single-pass `AVAssetReader` extractor supporting two modes:
/// 1. **Full-frame auto mode**: `48×48` (`2×2` stratified box average = `9,216` taps/frame) fed into
///    `ShotVideoActivityGridReducer.reduce` (compact Top-16 ROI + delayed quiet baseline).
/// 2. **Pinned stream ROI mode**: maps the user's displayed `ShotVideoStreamRoi` back to raw
///    `CVPixelBuffer` space via exact `preferredTransform • displayRotationDegrees` inversion,
///    extracting a high-resolution `16×16` (`2×2` box-averaged) fine grid strictly inside the pinned
///    portafilter/stream box plus a `24×24` outside-box background grid for AE/AWB & shake cancellation.
/// Zero temporary files, zero network calls.
enum ShotVideoActivityExtractor {
    static let targetSampleStepMs: Int64 = ShotVideoAutoAligner.gridStepMs // 100 ms (10 Hz)
    static let autoGridSize = ShotVideoActivityGridReducer.defaultGridSize // 48
    static let pinnedCropGridSize = ShotVideoActivityGridReducer.pinnedCropGridSize // 16
    static let pinnedBgGridSize = ShotVideoActivityGridReducer.pinnedBackgroundGridSize // 24
    /// Caps buffered frames at 2.5 minutes (`1,500` frames ≈ `<= 27 MiB` transient RAM).
    private static let maxSampledFrames = 1_500

    static func extractActivity(
        from videoURL: URL,
        pinnedDisplayRoi: ShotVideoStreamRoi? = nil,
        displayRotationDegrees: Int = 0
    ) async throws -> (samples: [ShotVideoActivitySample], durationMs: Int64) {
        try await Task.detached(priority: .utility) {
            try await extractSyncOnWorker(
                from: videoURL,
                pinnedDisplayRoi: pinnedDisplayRoi,
                displayRotationDegrees: displayRotationDegrees
            )
        }.value
    }

    private static func extractSyncOnWorker(
        from videoURL: URL,
        pinnedDisplayRoi: ShotVideoStreamRoi?,
        displayRotationDegrees: Int
    ) async throws -> (samples: [ShotVideoActivitySample], durationMs: Int64) {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let durationSec = CMTimeGetSeconds(duration)
        let durationMs: Int64 = (durationSec.isFinite && durationSec > 0)
            ? Int64((durationSec * 1_000.0).rounded())
            : 0

        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = tracks.first else {
            return ([], durationMs)
        }

        // Resolve exact raw sensor ROI rectangle when a displayed ROI is pinned.
        let rawRoiRect: ShotVideoNormalizedRect?
        if let pinnedDisplayRoi {
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? .zero
            let pref = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let affine = ShotVideoAffine2D(
                a: Double(pref.a),
                b: Double(pref.b),
                c: Double(pref.c),
                d: Double(pref.d),
                tx: Double(pref.tx),
                ty: Double(pref.ty)
            )
            rawRoiRect = ShotVideoRoiCoordinateMapper.mapDisplayRoiToRawRect(
                roi: pinnedDisplayRoi,
                naturalWidth: Double(abs(naturalSize.width)),
                naturalHeight: Double(abs(naturalSize.height)),
                preferredTransform: affine,
                displayRotationDegrees: displayRotationDegrees
            )
        } else {
            rawRoiRect = nil
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            return ([], durationMs)
        }
        reader.add(trackOutput)
        guard reader.startReading() else {
            return ([], durationMs)
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let expectedCount = Int(min(Int64(maxSampledFrames), max(60, durationMs / targetSampleStepMs + 4)))
        var nextAllowedMs: Int64 = 0
        let inv2x2Scale = 1.0 / (4.0 * 255.0)

        if let rawRoiRect {
            // Precompute which 24×24 background cells lie strictly outside the pinned raw ROI box.
            var bgCells: [(gx: Int, gy: Int)] = []
            bgCells.reserveCapacity(pinnedBgGridSize * pinnedBgGridSize)
            let pad = 0.02
            for gy in 1..<(pinnedBgGridSize - 1) {
                let ny = (Double(gy) + 0.5) / Double(pinnedBgGridSize)
                for gx in 1..<(pinnedBgGridSize - 1) {
                    let nx = (Double(gx) + 0.5) / Double(pinnedBgGridSize)
                    let insideRoi = nx >= (rawRoiRect.minX - pad)
                        && nx <= (rawRoiRect.maxX + pad)
                        && ny >= (rawRoiRect.minY - pad)
                        && ny <= (rawRoiRect.maxY + pad)
                    if !insideRoi {
                        bgCells.append((gx, gy))
                    }
                }
            }

            var pinnedFrames: [ShotVideoPinnedCropGridFrame] = []
            pinnedFrames.reserveCapacity(expectedCount)
            let cropCellCount = pinnedCropGridSize * pinnedCropGridSize

            while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
                try Task.checkCancellation()
                if pinnedFrames.count >= maxSampledFrames { break }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                guard pts.isValid else { continue }
                let timeSec = CMTimeGetSeconds(pts)
                guard timeSec.isFinite && timeSec >= 0 else { continue }
                let timeMs = Int64((timeSec * 1_000.0).rounded())
                if timeMs < nextAllowedMs { continue }
                nextAllowedMs = timeMs + targetSampleStepMs

                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
                CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

                guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { continue }
                let width = CVPixelBufferGetWidth(pixelBuffer)
                let height = CVPixelBufferGetHeight(pixelBuffer)
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                guard width >= 16, height >= 16, bytesPerRow >= width * 4 else { continue }

                let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)

                // 1. Sample 16×16 fine crop grid strictly inside mapped raw ROI pixel bounds.
                let roiX0 = min(width - 2, max(0, Int((rawRoiRect.minX * Double(width)).rounded(.down))))
                let roiX1 = min(width, max(roiX0 + 2, Int((rawRoiRect.maxX * Double(width)).rounded(.up))))
                let roiY0 = min(height - 2, max(0, Int((rawRoiRect.minY * Double(height)).rounded(.down))))
                let roiY1 = min(height, max(roiY0 + 2, Int((rawRoiRect.maxY * Double(height)).rounded(.up))))
                let roiW = roiX1 - roiX0
                let roiH = roiY1 - roiY0

                var cropLuma = [Float](repeating: 0, count: cropCellCount)
                var cropWarm = [Float](repeating: 0, count: cropCellCount)

                for gy in 0..<pinnedCropGridSize {
                    let y0 = roiY0 + (gy * roiH) / pinnedCropGridSize
                    let y1 = max(y0 + 1, roiY0 + ((gy + 1) * roiH) / pinnedCropGridSize)
                    let cellH = y1 - y0
                    let py0 = min(height - 1, y0 + cellH / 4)
                    let py1 = min(height - 1, y0 + (cellH * 3) / 4)
                    let r0 = py0 * bytesPerRow
                    let r1 = py1 * bytesPerRow

                    for gx in 0..<pinnedCropGridSize {
                        let x0 = roiX0 + (gx * roiW) / pinnedCropGridSize
                        let x1 = max(x0 + 1, roiX0 + ((gx + 1) * roiW) / pinnedCropGridSize)
                        let cellW = x1 - x0
                        let px0 = min(width - 1, x0 + cellW / 4) * 4
                        let px1 = min(width - 1, x0 + (cellW * 3) / 4) * 4

                        let (l, w) = sample2x2(ptr: ptr, r0: r0, r1: r1, px0: px0, px1: px1, invScale: inv2x2Scale)
                        let idx = gy * pinnedCropGridSize + gx
                        cropLuma[idx] = l
                        cropWarm[idx] = w
                    }
                }

                // 2. Sample 24×24 background cells outside the pinned box for AE/AWB & shake reference.
                var bgLuma = [Float](repeating: 0, count: bgCells.count)
                var bgWarm = [Float](repeating: 0, count: bgCells.count)
                for i in 0..<bgCells.count {
                    let (gx, gy) = bgCells[i]
                    let y0 = (gy * height) / pinnedBgGridSize
                    let y1 = max(y0 + 1, ((gy + 1) * height) / pinnedBgGridSize)
                    let cellH = y1 - y0
                    let py0 = min(height - 1, y0 + cellH / 4)
                    let py1 = min(height - 1, y0 + (cellH * 3) / 4)
                    let x0 = (gx * width) / pinnedBgGridSize
                    let x1 = max(x0 + 1, ((gx + 1) * width) / pinnedBgGridSize)
                    let cellW = x1 - x0
                    let px0 = min(width - 1, x0 + cellW / 4) * 4
                    let px1 = min(width - 1, x0 + (cellW * 3) / 4) * 4

                    let (l, w) = sample2x2(
                        ptr: ptr,
                        r0: py0 * bytesPerRow,
                        r1: py1 * bytesPerRow,
                        px0: px0,
                        px1: px1,
                        invScale: inv2x2Scale
                    )
                    bgLuma[i] = l
                    bgWarm[i] = w
                }

                pinnedFrames.append(
                    ShotVideoPinnedCropGridFrame(
                        timeMs: timeMs,
                        cropLuma: cropLuma,
                        cropWarm: cropWarm,
                        bgLuma: bgLuma,
                        bgWarm: bgWarm
                    )
                )
            }

            let samples = ShotVideoActivityGridReducer.reducePinnedCrop(frames: pinnedFrames)
            let resolvedDurationMs = max(durationMs, samples.last?.timeMs ?? 0)
            return (samples, resolvedDurationMs)
        }

        // Full-frame 48×48 (2×2 stratified box-averaged) unsupervised mode.
        let cellCount = autoGridSize * autoGridSize
        var gridFrames: [ShotVideoActivityGridFrame] = []
        gridFrames.reserveCapacity(expectedCount)

        while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
            if gridFrames.count >= maxSampledFrames { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { continue }
            let timeSec = CMTimeGetSeconds(pts)
            guard timeSec.isFinite && timeSec >= 0 else { continue }
            let timeMs = Int64((timeSec * 1_000.0).rounded())
            if timeMs < nextAllowedMs { continue }
            nextAllowedMs = timeMs + targetSampleStepMs

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

            guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { continue }
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            guard width >= 16, height >= 16, bytesPerRow >= width * 4 else { continue }

            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            var luma = [Float](repeating: 0, count: cellCount)
            var warm = [Float](repeating: 0, count: cellCount)

            for gy in 0..<autoGridSize {
                let y0 = (gy * height) / autoGridSize
                let y1 = max(y0 + 1, ((gy + 1) * height) / autoGridSize)
                let cellH = y1 - y0
                let py0 = min(height - 1, y0 + cellH / 4)
                let py1 = min(height - 1, y0 + (cellH * 3) / 4)
                let r0 = py0 * bytesPerRow
                let r1 = py1 * bytesPerRow

                for gx in 0..<autoGridSize {
                    let x0 = (gx * width) / autoGridSize
                    let x1 = max(x0 + 1, ((gx + 1) * width) / autoGridSize)
                    let cellW = x1 - x0
                    let px0 = min(width - 1, x0 + cellW / 4) * 4
                    let px1 = min(width - 1, x0 + (cellW * 3) / 4) * 4

                    let (l, w) = sample2x2(ptr: ptr, r0: r0, r1: r1, px0: px0, px1: px1, invScale: inv2x2Scale)
                    let idx = gy * autoGridSize + gx
                    luma[idx] = l
                    warm[idx] = w
                }
            }

            gridFrames.append(ShotVideoActivityGridFrame(timeMs: timeMs, luma: luma, warm: warm))
        }

        let samples = ShotVideoActivityGridReducer.reduce(frames: gridFrames, gridSize: autoGridSize)
        let resolvedDurationMs = max(durationMs, samples.last?.timeMs ?? 0)
        return (samples, resolvedDurationMs)
    }

    @inline(__always)
    private static func sample2x2(
        ptr: UnsafePointer<UInt8>,
        r0: Int,
        r1: Int,
        px0: Int,
        px1: Int,
        invScale: Double
    ) -> (Float, Float) {
        var sumLuma = 0.0
        var sumWarm = 0.0

        @inline(__always)
        func acc(_ off: Int) {
            let b = Double(ptr[off])
            let g = Double(ptr[off + 1])
            let r = Double(ptr[off + 2])
            sumLuma += 0.299 * r + 0.587 * g + 0.114 * b
            sumWarm += r - b
        }

        acc(r0 + px0)
        acc(r0 + px1)
        acc(r1 + px0)
        acc(r1 + px1)
        return (Float(sumLuma * invScale), Float(sumWarm * invScale))
    }
}
