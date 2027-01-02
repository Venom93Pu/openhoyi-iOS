@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import HoyiData

/// Fast, strictly offline, single-pass `AVAssetReader` extractor computing low-resolution
/// center-ROI motion energy, outer-border shake energy, and warm-darkening delta at ~10 Hz
/// for `ShotVideoAutoAligner`. Zero temporary files, zero network calls.
enum ShotVideoActivityExtractor {
    static let targetSampleStepMs: Int64 = ShotVideoAutoAligner.gridStepMs // 100 ms (10 Hz)
    private static let gridSize = 32
    private static let baselineFrameCount = 5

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
        var prevLuma = [Double](repeating: 0, count: cellCount)
        var hasPrev = false

        var baselineLumaAccum = [Double](repeating: 0, count: cellCount)
        var baselineWarmAccum = [Double](repeating: 0, count: cellCount)
        var baselineFramesCollected = 0

        var curLuma = [Double](repeating: 0, count: cellCount)
        var curWarm = [Double](repeating: 0, count: cellCount)

        // Precompute center ROI (`[0.22..0.78] x [0.18..0.88]`) vs outer border (`15%` perimeter).
        var isCenterMask = [Bool](repeating: false, count: cellCount)
        var isBorderMask = [Bool](repeating: false, count: cellCount)
        var centerCellCount = 0
        var borderCellCount = 0

        for gy in 0..<gridSize {
            let ny = (Double(gy) + 0.5) / Double(gridSize)
            for gx in 0..<gridSize {
                let nx = (Double(gx) + 0.5) / Double(gridSize)
                let idx = gy * gridSize + gx
                if nx >= 0.22 && nx <= 0.78 && ny >= 0.18 && ny <= 0.88 {
                    isCenterMask[idx] = true
                    centerCellCount += 1
                } else if nx <= 0.15 || nx >= 0.85 || ny <= 0.15 || ny >= 0.85 {
                    isBorderMask[idx] = true
                    borderCellCount += 1
                }
            }
        }

        let invCenter = centerCellCount > 0 ? (1.0 / Double(centerCellCount)) : 0
        let invBorder = borderCellCount > 0 ? (1.0 / Double(borderCellCount)) : 0

        var nextAllowedMs: Int64 = 0
        var samples: [ShotVideoActivitySample] = []
        samples.reserveCapacity(Int(min(2_400, max(60, durationMs / targetSampleStepMs + 4))))

        while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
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
            for gy in 0..<gridSize {
                let py = min(height - 1, (gy * height) / gridSize + height / (gridSize * 2))
                let rowOffset = py * bytesPerRow
                for gx in 0..<gridSize {
                    let px = min(width - 1, (gx * width) / gridSize + width / (gridSize * 2))
                    let off = rowOffset + px * 4
                    let b = Double(ptr[off])
                    let g = Double(ptr[off + 1])
                    let r = Double(ptr[off + 2])
                    let idx = gy * gridSize + gx
                    curLuma[idx] = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                    curWarm[idx] = (r - b) / 255.0
                }
            }

            if baselineFramesCollected < baselineFrameCount {
                for i in 0..<cellCount {
                    baselineLumaAccum[i] += curLuma[i]
                    baselineWarmAccum[i] += curWarm[i]
                }
                baselineFramesCollected += 1
            }

            var centerMotion = 0.0
            var borderMotion = 0.0
            var warmDark = 0.0
            let invBase = 1.0 / Double(max(1, baselineFramesCollected))

            for i in 0..<cellCount {
                if hasPrev {
                    let diff = abs(curLuma[i] - prevLuma[i])
                    if isCenterMask[i] {
                        centerMotion += diff
                    } else if isBorderMask[i] {
                        borderMotion += diff
                    }
                }
                if isCenterMask[i] {
                    let baseY = baselineLumaAccum[i] * invBase
                    let baseW = baselineWarmAccum[i] * invBase
                    let darkGain = max(0.0, baseY - curLuma[i])
                    let warmGain = max(0.0, curWarm[i] - baseW)
                    warmDark += darkGain + 0.5 * warmGain
                }
                prevLuma[i] = curLuma[i]
            }
            hasPrev = true

            samples.append(
                ShotVideoActivitySample(
                    timeMs: timeMs,
                    centerMotionEnergy: centerMotion * invCenter,
                    borderMotionEnergy: borderMotion * invBorder,
                    warmDarkDelta: warmDark * invCenter
                )
            )
        }

        let resolvedDurationMs = max(durationMs, samples.last?.timeMs ?? 0)
        return (samples, resolvedDurationMs)
    }
}
