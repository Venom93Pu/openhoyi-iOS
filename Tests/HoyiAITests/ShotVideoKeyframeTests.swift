import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import HoyiData
import Testing
@testable import HoyiAI

@Suite("ShotVideoKeyframePlanner & ContactSheetRenderer")
struct ShotVideoKeyframeTests {
    // MARK: - Helpers

    private func makeDiagnostics(
        firstDripSeconds: Double? = nil,
        transientChannelSpikeCount: Int = 0,
        peakChannelSpikeSeconds: Double? = nil,
        estimatedStageTransitions: [EstimatedStageTransition] = []
    ) -> ShotPhysicsSummary {
        ShotPhysicsSummary(
            firstDripSeconds: firstDripSeconds,
            machinePlusPuckRetentionMl: firstDripSeconds != nil ? 18.0 : nil,
            meanPuckResistance: 4.5,
            resistanceSlopePerSec: -0.05,
            transientChannelSpikeCount: transientChannelSpikeCount,
            peakChannelSpikeSeconds: peakChannelSpikeSeconds,
            steadyStateTempMeanC: 93.0,
            steadyStateTempDriftC: 0.1,
            estimatedStageTransitions: estimatedStageTransitions,
            hasScaleNetBeverageEvidence: firstDripSeconds != nil,
            effectiveSampleCount: 200
        )
    }

    private func makeLinearPoints(
        durationMs: Int64,
        stepMs: Int64 = 100,
        includeBeverageWeight: Bool = true
    ) -> [ShotPoint] {
        var result: [ShotPoint] = []
        var elapsed: Int64 = 0
        while elapsed <= durationMs {
            let idx = Int(elapsed / max(1, stepMs))
            let beverage: Int? = includeBeverageWeight
                ? max(0, Int((elapsed - 6_000) / 100) * 15)
                : nil
            result.append(
                ShotPoint(
                    elapsedMs: elapsed,
                    pressureTenthsBar: elapsed < 1_000 ? 20 : 90,
                    machineFlowTenthsMlPerSecond: 18,
                    waterTenthsMl: idx * 2,
                    temperatureHundredthsC: 9300,
                    weightHundredthsGram: idx * 12,
                    beverageHundredthsGram: beverage
                )
            )
            elapsed += stepMs
        }
        return result
    }

    /// Creates a real synthetic H.264 `.mp4` on disk using `AVAssetWriter` (macOS + iOS compatible).
    private func createSyntheticMP4(
        at url: URL,
        width: Int = 320,
        height: Int = 240,
        fps: Int32 = 10,
        durationSeconds: Double = 2.0
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttrs
        )
        #expect(writer.canAdd(input))
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(2, Int((durationSeconds * Double(fps)).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        for frameIndex in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pixelBufferOut: CVPixelBuffer?
            let status: CVReturn
            if let pool = adaptor.pixelBufferPool {
                status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
            } else {
                status = CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    pixelBufferAttrs as CFDictionary,
                    &pixelBufferOut
                )
            }
            guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
                throw ShotVideoContactSheetError.renderFailed
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                if let ctx = CGContext(
                    data: baseAddr,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) {
                    let t = CGFloat(frameIndex) / CGFloat(max(1, totalFrames - 1))
                    // Simulated dark roast backdrop + growing amber crema circle in the center
                    ctx.setFillColor(red: 0.12 + 0.25 * t, green: 0.08 + 0.15 * t, blue: 0.05, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    let radius = CGFloat(min(width, height)) * (0.18 + 0.20 * t)
                    let center = CGPoint(x: CGFloat(width) * 0.5, y: CGFloat(height) * 0.5)
                    ctx.setFillColor(red: 0.72, green: 0.42 + 0.25 * t, blue: 0.14, alpha: 1.0)
                    ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: fps)
            #expect(adaptor.append(pixelBuffer, withPresentationTime: pts))
        }

        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    // MARK: - 1. Calibrated Normal 32s Shot Plan

    @Test("Calibrated 32s shot selects 9 ordered frames prioritizing firstDrip and peakChannelSpike plus 1 detail frame")
    func testCalibratedNormalShotPlan() {
        let points = makeLinearPoints(durationMs: 32_000)
        let diag = makeDiagnostics(
            firstDripSeconds: 6.0,
            transientChannelSpikeCount: 2,
            peakChannelSpikeSeconds: 16.4
        )
        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 32_000,
            clipDurationMs: 34_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated,
            points: points,
            diagnostics: diag,
            stageMarkers: [
                ShotStageMarker(stageNumber: 2, elapsedMs: 12_000, summary: "Ramp to 9 bar"),
            ]
        )

        #expect(plan.timelineCalibrated == true)
        #expect(plan.sheetFrames.count == 9)
        #expect(plan.gridColumns == 3 && plan.gridRows == 3)

        // Strictly chronological video timestamps and 1-based indices
        for i in 0..<plan.sheetFrames.count {
            #expect(plan.sheetFrames[i].index == i + 1)
            #expect(plan.sheetFrames[i].shotElapsedMs != nil)
            if i > 0 {
                #expect(plan.sheetFrames[i].videoTimeMs > plan.sheetFrames[i - 1].videoTimeMs)
            }
        }

        #expect(plan.sheetFrames.contains(where: { $0.milestone == .firstDrip }))
        #expect(plan.sheetFrames.contains(where: { $0.milestone == .confluence }))
        #expect(plan.sheetFrames.contains(where: { $0.milestone == .stageTransition }))

        let spikeFrame = plan.sheetFrames.first(where: { $0.milestone == .channelSpike })
        #expect(spikeFrame != nil)
        #expect(spikeFrame?.isAnomalyHighlight == true)
        #expect(spikeFrame?.watermarkLabel.contains("[!]") == true)
        #expect(spikeFrame?.watermarkLabel.contains("bar") == true)
        #expect(spikeFrame?.watermarkLabel.contains("mL/s") == true)
        #expect(spikeFrame?.watermarkLabel.contains("g") == true)

        #expect(plan.detailFrames.count == 1)
        #expect(plan.detailFrames[0].milestone == .channelSpike)
        #expect(plan.detailFrames[0].isAnomalyHighlight == true)

        // Explicit maxDetailFrames: 2 can include a second high-value frame (still capped <= 2)
        let planTwoDetails = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 32_000,
            clipDurationMs: 34_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated,
            points: points,
            diagnostics: diag,
            stageMarkers: [],
            maxDetailFrames: 5 // hard-capped to 2
        )
        #expect(planTwoDetails.detailFrames.count == 2)
        #expect(planTwoDetails.detailFrames[0].milestone == .channelSpike)
    }

    // MARK: - 2. Review Focus #3: Out-of-Range Anchors Skipped, NEVER Clamped

    @Test("Review Focus #3: Calibrated planner skips out-of-range anchors and NEVER clamps to 0 or clipEnd")
    func testCalibratedPlannerSkipsOutOfRangeAnchorsNeverClamps() {
        let points = makeLinearPoints(durationMs: 30_000, includeBeverageWeight: false)
        // Video started 10s late (offset = +10_000ms) and lasts only 12s (covers shot 10s..22s).
        // firstDrip at 5.0s is BEFORE video start; peakChannelSpike at 25.0s is AFTER video end;
        // stageMarkers at 4.0s and 24.0s are also out of range!
        let diag = makeDiagnostics(
            firstDripSeconds: 5.0,
            transientChannelSpikeCount: 1,
            peakChannelSpikeSeconds: 25.0
        )
        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 30_000,
            clipDurationMs: 12_000,
            effectiveVideoStartOffsetMs: 10_000,
            calibrationState: .calibrated,
            points: points,
            diagnostics: diag,
            stageMarkers: [
                ShotStageMarker(stageNumber: 2, elapsedMs: 4_000, summary: "Too early"),
                ShotStageMarker(stageNumber: 3, elapsedMs: 24_000, summary: "Too late"),
            ]
        )

        #expect(plan.timelineCalibrated == true)
        #expect(plan.sheetFrames.count >= 4)
        #expect(plan.sheetFrames.allSatisfy { frame in
            frame.videoTimeMs >= 0
                && frame.videoTimeMs <= 12_000
                && (frame.shotElapsedMs ?? -1) >= 10_000
                && (frame.shotElapsedMs ?? -1) <= 22_000
        })
        #expect(!plan.sheetFrames.contains(where: { $0.milestone == .firstDrip }))
        #expect(!plan.sheetFrames.contains(where: { $0.milestone == .confluence }))
        #expect(!plan.sheetFrames.contains(where: { $0.milestone == .channelSpike }))
        #expect(!plan.sheetFrames.contains(where: { $0.milestone == .stageTransition }))
        #expect(!plan.sheetFrames.contains(where: { $0.isAnomalyHighlight }))
        #expect(plan.sheetFrames.allSatisfy { !$0.watermarkLabel.contains("[!]") })
        // Beverage weight sidecar was absent -> NEVER fabricate net beverage grams
        #expect(plan.sheetFrames.allSatisfy { $0.beverageWeightGrams == nil && !$0.watermarkLabel.contains("g") })
        #expect(plan.detailFrames.isEmpty)

        // Zero overlap between clip and shot falls back honestly to uncalibrated V+ timestamps
        let noOverlapPlan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 20_000,
            clipDurationMs: 10_000,
            effectiveVideoStartOffsetMs: 25_000,
            calibrationState: .calibrated,
            points: points,
            diagnostics: diag
        )
        #expect(noOverlapPlan.timelineCalibrated == false)
        #expect(noOverlapPlan.detailFrames.isEmpty)
        #expect(noOverlapPlan.sheetFrames.allSatisfy { $0.shotElapsedMs == nil && $0.watermarkLabel.contains("V+") })
    }

    // MARK: - 3. Short-Shot Grid Shrinking (2x2 & 3x2)

    @Test("Short shots dynamically shrink grid to 2x2 (<5s) and 3x2 (<9s)")
    func testShortShotGridShrinking() {
        let short4s = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 4_000,
            clipDurationMs: 4_200,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated,
            points: makeLinearPoints(durationMs: 4_000),
            diagnostics: nil
        )
        #expect(short4s.gridColumns == 2 && short4s.gridRows == 2)
        #expect(short4s.sheetFrames.count == 4)

        let short6s = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 6_500,
            clipDurationMs: 7_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated,
            points: makeLinearPoints(durationMs: 6_500),
            diagnostics: nil
        )
        #expect(short6s.gridColumns == 3 && short6s.gridRows == 2)
        #expect(short6s.sheetFrames.count == 6)

        let normal15s = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 15_000,
            clipDurationMs: 16_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated,
            points: makeLinearPoints(durationMs: 15_000),
            diagnostics: nil
        )
        #expect(normal15s.gridColumns == 3 && normal15s.gridRows == 3)
        #expect(normal15s.sheetFrames.count == 9)
    }

    // MARK: - 4. Uncalibrated Fallback Plan

    @Test("Uncalibrated clip produces uniform V+XX.Xs labels with zero telemetry badges and zero detail frames")
    func testUncalibratedFallbackPlan() {
        let diag = makeDiagnostics(
            firstDripSeconds: 6.0,
            transientChannelSpikeCount: 3,
            peakChannelSpikeSeconds: 14.0
        )
        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 30_000,
            clipDurationMs: 28_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .uncalibrated,
            points: makeLinearPoints(durationMs: 30_000),
            diagnostics: diag,
            stageMarkers: [ShotStageMarker(stageNumber: 2, elapsedMs: 10_000, summary: "Stage 2")]
        )

        #expect(plan.timelineCalibrated == false)
        #expect(plan.gridColumns == 3 && plan.gridRows == 3)
        #expect(plan.sheetFrames.count == 9)
        #expect(plan.detailFrames.isEmpty)
        #expect(plan.sheetFrames.allSatisfy { frame in
            frame.shotElapsedMs == nil
                && frame.milestone == .uncalibratedUniform
                && frame.pressureBar == nil
                && frame.flowMlPerSec == nil
                && frame.beverageWeightGrams == nil
                && !frame.isAnomalyHighlight
                && frame.watermarkLabel.contains("V+")
                && !frame.watermarkLabel.contains("bar")
                && !frame.watermarkLabel.contains("mL/s")
                && !frame.watermarkLabel.contains("[!]")
        })
    }

    // MARK: - 5. Synthetic MP4 -> ContactSheetRenderer EXIF-Free <= 1 MiB JPEG

    @Test("ContactSheetRenderer builds EXIF-free <=1 MiB JPEG contact sheet, detail close-up, and dataOnly metadata from synthetic MP4")
    func testContactSheetRendererProducesCleanJpeg() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shot-video-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let videoURL = tempDir.appendingPathComponent("synthetic_shot.mp4")
        try await createSyntheticMP4(at: videoURL, width: 320, height: 240, fps: 10, durationSeconds: 2.0)

        let points = makeLinearPoints(durationMs: 2_000, stepMs: 100, includeBeverageWeight: true)
        let diag = makeDiagnostics(
            firstDripSeconds: 0.6,
            transientChannelSpikeCount: 1,
            peakChannelSpikeSeconds: 1.2
        )

        // Calibrated 2x2 plan with 1 detail close-up
        let calibratedPlan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 2_000,
            clipDurationMs: 2_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated,
            points: points,
            diagnostics: diag
        )
        #expect(calibratedPlan.gridColumns == 2 && calibratedPlan.gridRows == 2)
        #expect(calibratedPlan.sheetFrames.count == 4)
        #expect(calibratedPlan.detailFrames.count == 1)

        let rendered = try await ShotVideoContactSheetRenderer.render(
            videoURL: videoURL,
            plan: calibratedPlan
        )

        #expect(rendered.contactSheet.mimeType == "image/jpeg")
        #expect(rendered.contactSheet.jpegData.count > 0)
        #expect(rendered.contactSheet.jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)
        #expect(AiAttachmentImages.hasStrippedMetadata(rendered.contactSheet.jpegData) == true)
        #expect(rendered.contactSheet.width == 1_440)
        #expect(rendered.contactSheet.height == 1_440)

        #expect(rendered.detailImages.count == 1)
        #expect(rendered.detailImages[0].jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)
        #expect(AiAttachmentImages.hasStrippedMetadata(rendered.detailImages[0].jpegData) == true)

        let metaObj = try #require(
            try JSONSerialization.jsonObject(with: Data(rendered.metadataJSON.utf8)) as? [String: Any]
        )
        #expect(metaObj["dataOnly"] as? Bool == true)
        #expect(metaObj["timelineCalibrated"] as? Bool == true)
        let framesJSON = try #require(metaObj["frames"] as? [[String: Any]])
        #expect(framesJSON.count == 4)
        let detailsJSON = try #require(metaObj["detailFrames"] as? [[String: Any]])
        #expect(detailsJSON.count == 1)

        // Uncalibrated render produces zero detail images and timelineCalibrated == false metadata
        let uncalibratedPlan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 2_000,
            clipDurationMs: 2_000,
            effectiveVideoStartOffsetMs: 0,
            calibrationState: .uncalibrated,
            points: points,
            diagnostics: diag
        )
        let renderedUncal = try await ShotVideoContactSheetRenderer.render(
            videoURL: videoURL,
            plan: uncalibratedPlan
        )
        #expect(renderedUncal.detailImages.isEmpty)
        #expect(AiAttachmentImages.hasStrippedMetadata(renderedUncal.contactSheet.jpegData) == true)
        let uncalMeta = try #require(
            try JSONSerialization.jsonObject(with: Data(renderedUncal.metadataJSON.utf8)) as? [String: Any]
        )
        #expect(uncalMeta["dataOnly"] as? Bool == true)
        #expect(uncalMeta["timelineCalibrated"] as? Bool == false)
        let uncalFrames = try #require(uncalMeta["frames"] as? [[String: Any]])
        #expect(uncalFrames.allSatisfy { $0["shotElapsedMs"] == nil && $0["pressureBar"] == nil })

        // Additional 90° clockwise rotation renders cleanly without metadata leakage.
        let renderedRotated = try await ShotVideoContactSheetRenderer.render(
            videoURL: videoURL,
            plan: calibratedPlan,
            additionalRotationDegrees: 90
        )
        #expect(renderedRotated.contactSheet.width == 1_440)
        #expect(renderedRotated.contactSheet.height == 1_440)
        #expect(AiAttachmentImages.hasStrippedMetadata(renderedRotated.contactSheet.jpegData) == true)
    }

    @Test("ContactSheetRenderer clockwise pixel rotation swaps axes and maps corners accurately")
    func testClockwiseCGImageRotationGeometry() throws {
        // Build a 4x2 test image:
        // Top row (CG y=1):    [RED, RED, GREEN, GREEN]
        // Bottom row (CG y=0): [BLUE, BLUE, WHITE, WHITE]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try #require(
            CGContext(
                data: nil,
                width: 4,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1) // Top-left = Red
        ctx.fill(CGRect(x: 0, y: 1, width: 2, height: 1))
        ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1) // Top-right = Green
        ctx.fill(CGRect(x: 2, y: 1, width: 2, height: 1))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1) // Bottom-left = Blue
        ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1) // Bottom-right = White
        ctx.fill(CGRect(x: 2, y: 0, width: 2, height: 1))
        let src = try #require(ctx.makeImage())

        func readRGB(_ img: CGImage, x: Int, yFromTop: Int) throws -> (UInt8, UInt8, UInt8) {
            let w = img.width
            let h = img.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let readCtx = try #require(
                CGContext(
                    data: &buf,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            )
            readCtx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let idx = (yFromTop * w + x) * 4
            return (buf[idx], buf[idx + 1], buf[idx + 2])
        }

        // 90° clockwise: 4x2 -> 2x4; Top-left (Red) moves to Top-right (x=1, yFromTop=0).
        let rot90 = ShotVideoContactSheetRenderer.rotateImageClockwiseIfNeeded(src, degrees: 90)
        #expect(rot90.width == 2)
        #expect(rot90.height == 4)
        let r90TopRight = try readRGB(rot90, x: 1, yFromTop: 0)
        #expect(r90TopRight.0 > 200 && r90TopRight.1 < 50 && r90TopRight.2 < 50)
        let r90BottomRight = try readRGB(rot90, x: 1, yFromTop: 3)
        #expect(r90BottomRight.1 > 200 && r90BottomRight.0 < 50)

        // 180° clockwise: 4x2 -> 4x2; Top-left (Red) moves to Bottom-right (x=3, yFromTop=1).
        let rot180 = ShotVideoContactSheetRenderer.rotateImageClockwiseIfNeeded(src, degrees: 180)
        #expect(rot180.width == 4)
        #expect(rot180.height == 2)
        let r180BottomRight = try readRGB(rot180, x: 3, yFromTop: 1)
        #expect(r180BottomRight.0 > 200 && r180BottomRight.1 < 50 && r180BottomRight.2 < 50)

        // 270° clockwise: 4x2 -> 2x4; Top-left (Red) moves to Bottom-left (x=0, yFromTop=3).
        let rot270 = ShotVideoContactSheetRenderer.rotateImageClockwiseIfNeeded(src, degrees: 270)
        #expect(rot270.width == 2)
        #expect(rot270.height == 4)
        let r270BottomLeft = try readRGB(rot270, x: 0, yFromTop: 3)
        #expect(r270BottomLeft.0 > 200 && r270BottomLeft.1 < 50 && r270BottomLeft.2 < 50)
    }
}
