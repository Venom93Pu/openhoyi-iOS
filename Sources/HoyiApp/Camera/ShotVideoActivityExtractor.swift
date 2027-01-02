@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import HoyiData

/// Fast, strictly offline, single-pass `AVAssetReader` extractor computing an anti-aliased
/// `32×32` (`4×4` box-averaged) `(luma, warmChroma)` grid at ~10 Hz and delegating to
/// `ShotVideoActivityGridReducer` for AE/AWB drift cancellation, orientation-agnostic
/// Top-48 self-locking stream ROI, and quiet-background vibration floor estimation.
/// Zero temporary files, zero network calls.
enum ShotVideoActivityExtractor {
    static let targetSampleStepMs: Int64 = ShotVideoAutoAligner.gridStepMs // 100 ms (10 Hz)
    static let gridSize = ShotVideoActivityGridReducer.defaultGridSize // 32
    /// Caps buffered `32×32` frames at 3 minutes (`1,800` frames ≈ 14.7 MiB transient RAM).
    private static let maxSampledFrames = 1_800

    static func extractActivity(from videoURL: URL) async throws -> (samples: [ShotVideoActivitySample], durationMs: Int64) {
        try await Task.detached(priority: .utility) {
            try await extractSyncOnWorker(from: videoURL)
        }.value
    }

    private static func extractSyncOnWorker(from videoURL: URL) async throws -> (samples: [ShotVideoActivitySample], durationMs: Int64) {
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

        let cellCount = gridSize * gridSize
        var nextAllowedMs: Int64 = 0
        var gridFrames: [ShotVideoActivityGridFrame] = []
        gridFrames.reserveCapacity(Int(min(Int64(maxSampledFrames), max(60, durationMs / targetSampleStepMs + 4))))

        let invBoxScale = 1.0 / (16.0 * 255.0)

        while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
            if gridFrames.count >= maxSampledFrames {
                break
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid else { continue }
            let timeSec = CMTimeGetSeconds(pts)
            guard timeSec.isFinite && timeSec >= 0 else { continue }
            let timeMs = Int64((timeSec * 1_000.0).rounded())
            if timeMs < nextAllowedMs {
                continue
            }
            nextAllowedMs = timeMs + targetSampleStepMs

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

            guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { continue }
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            guard width >= 8, height >= 8, bytesPerRow >= width * 4 else { continue }

            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            var luma = [Float](repeating: 0, count: cellCount)
            var warm = [Float](repeating: 0, count: cellCount)

            // 4×4 stratified box-average per cell eliminates high-frequency sensor grain and
            // sub-pixel vibration aliasing on sharp chrome / window-blind edges.
            for gy in 0..<gridSize {
                let y0 = (gy * height) / gridSize
                let y1 = max(y0 + 1, ((gy + 1) * height) / gridSize)
                let cellH = y1 - y0
                let py0 = min(height - 1, y0 + cellH / 8)
                let py1 = min(height - 1, y0 + (cellH * 3) / 8)
                let py2 = min(height - 1, y0 + (cellH * 5) / 8)
                let py3 = min(height - 1, y0 + (cellH * 7) / 8)
                let r0 = py0 * bytesPerRow
                let r1 = py1 * bytesPerRow
                let r2 = py2 * bytesPerRow
                let r3 = py3 * bytesPerRow

                for gx in 0..<gridSize {
                    let x0 = (gx * width) / gridSize
                    let x1 = max(x0 + 1, ((gx + 1) * width) / gridSize)
                    let cellW = x1 - x0
                    let px0 = min(width - 1, x0 + cellW / 8) * 4
                    let px1 = min(width - 1, x0 + (cellW * 3) / 8) * 4
                    let px2 = min(width - 1, x0 + (cellW * 5) / 8) * 4
                    let px3 = min(width - 1, x0 + (cellW * 7) / 8) * 4

                    var sumLuma = 0.0
                    var sumWarm = 0.0

                    @inline(__always)
                    func accumulate(_ rowOff: Int, _ xOff: Int) {
                        let off = rowOff + xOff
                        let b = Double(ptr[off])
                        let g = Double(ptr[off + 1])
                        let r = Double(ptr[off + 2])
                        sumLuma += 0.299 * r + 0.587 * g + 0.114 * b
                        sumWarm += r - b
                    }

                    accumulate(r0, px0); accumulate(r0, px1); accumulate(r0, px2); accumulate(r0, px3)
                    accumulate(r1, px0); accumulate(r1, px1); accumulate(r1, px2); accumulate(r1, px3)
                    accumulate(r2, px0); accumulate(r2, px1); accumulate(r2, px2); accumulate(r2, px3)
                    accumulate(r3, px0); accumulate(r3, px1); accumulate(r3, px2); accumulate(r3, px3)

                    let idx = gy * gridSize + gx
                    luma[idx] = Float(sumLuma * invBoxScale)
                    warm[idx] = Float(sumWarm * invBoxScale)
                }
            }

            gridFrames.append(ShotVideoActivityGridFrame(timeMs: timeMs, luma: luma, warm: warm))
        }

        let samples = ShotVideoActivityGridReducer.reduce(frames: gridFrames, gridSize: gridSize)
        let resolvedDurationMs = max(durationMs, samples.last?.timeMs ?? 0)
        return (samples, resolvedDurationMs)
    }
}
