import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ShotVideoContactSheetError: Error, Equatable, Sendable {
    case emptyPlan
    case unreadableVideo
    case frameExtractionFailed
    case renderFailed
}

/// Rendered, EXIF-stripped (`<= 1 MiB` JPEG) visual package ready for multimodal LLM turns.
public struct ShotRenderedVisualPackage: Equatable, Sendable, CustomStringConvertible {
    public let contactSheet: AiProcessedImage
    public let detailImages: [AiProcessedImage]
    public let metadataJSON: String

    public init(
        contactSheet: AiProcessedImage,
        detailImages: [AiProcessedImage],
        metadataJSON: String
    ) {
        self.contactSheet = contactSheet
        self.detailImages = detailImages
        self.metadataJSON = metadataJSON
    }

    public var description: String {
        "ShotRenderedVisualPackage(sheet=\(contactSheet), details=\(detailImages.count), metaBytes=\(metadataJSON.utf8.count))"
    }
}

/// Cross-platform (`macOS 14+` and `iOS 17+`) contact-sheet and detail close-up renderer built strictly on
/// `AVAssetImageGenerator`, opaque sRGB `CGContext`, `CoreText`, and `AiAttachmentImages.processImage`.
///
/// Guarantees:
/// - Renders `720x720` center-cropped square cells into an opaque sRGB canvas (`2160x2160` for `3x3`),
///   preserving top-to-bottom left-to-right frame order `#1..#N`.
/// - Overlays a high-contrast semi-transparent telemetry watermark banner via `CoreText` (white text
///   for normal frames, amber accent + text for `[!]` anomaly highlights).
/// - Runs every output image through `AiAttachmentImages.processImage` to guarantee EXIF/GPS/XMP
///   stripping and `<= 1 MiB` opaque sRGB JPEG output.
/// - Serializes structured `metadataJSON` marked `"dataOnly": true` and explicit `"timelineCalibrated"`.
public enum ShotVideoContactSheetRenderer {
    public static let defaultCellSize = 720
    public static let defaultDetailSize = 1_080
    public static let extractionToleranceMs: Int64 = 150

    public static func render(
        videoURL: URL,
        plan: ShotKeyframePlan,
        cellSize: Int = defaultCellSize,
        detailSize: Int = defaultDetailSize,
        additionalRotationDegrees: Int = 0
    ) async throws -> ShotRenderedVisualPackage {
        guard !plan.sheetFrames.isEmpty, plan.gridColumns > 0, plan.gridRows > 0 else {
            throw ShotVideoContactSheetError.emptyPlan
        }
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw ShotVideoContactSheetError.unreadableVideo
        }

        let resolvedCellSize = max(120, min(1_024, cellSize))
        let resolvedDetailSize = max(240, min(1_440, detailSize))

        let asset = AVURLAsset(url: videoURL)
        let assetDuration: CMTime
        do {
            assetDuration = try await asset.load(.duration)
        } catch {
            throw ShotVideoContactSheetError.unreadableVideo
        }
        let durationSeconds = CMTimeGetSeconds(assetDuration)
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            throw ShotVideoContactSheetError.unreadableVideo
        }
        let maxSeekMs = max(Int64(0), Int64((durationSeconds * 1_000.0).rounded(.down)) - 33)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(value: extractionToleranceMs, timescale: 1_000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let normalizedExtraRotation = normalizedQuarterTurnDegrees(additionalRotationDegrees)

        // Cache extracted frames by exact requested videoTimeMs so detail frames reuse decoded frames.
        var extractedByTimeMs: [Int64: CGImage] = [:]
        let maxCells = plan.gridColumns * plan.gridRows
        let activeSheetFrames = Array(plan.sheetFrames.prefix(maxCells))

        for frame in activeSheetFrames {
            if extractedByTimeMs[frame.videoTimeMs] == nil {
                let rawImage = try await extractFrame(
                    generator: generator,
                    videoTimeMs: frame.videoTimeMs,
                    maxSeekMs: maxSeekMs
                )
                extractedByTimeMs[frame.videoTimeMs] = rotateImageClockwiseIfNeeded(
                    rawImage,
                    degrees: normalizedExtraRotation
                )
            }
        }
        for detail in plan.detailFrames {
            if extractedByTimeMs[detail.videoTimeMs] == nil {
                let rawImage = try await extractFrame(
                    generator: generator,
                    videoTimeMs: detail.videoTimeMs,
                    maxSeekMs: maxSeekMs
                )
                extractedByTimeMs[detail.videoTimeMs] = rotateImageClockwiseIfNeeded(
                    rawImage,
                    degrees: normalizedExtraRotation
                )
            }
        }

        // Compose contact sheet grid
        let sheetCGImage = try renderContactSheetGrid(
            frames: activeSheetFrames,
            imagesByTimeMs: extractedByTimeMs,
            columns: plan.gridColumns,
            rows: plan.gridRows,
            cellSize: resolvedCellSize
        )
        let contactSheet = try sanitizeViaAiImagePipeline(sheetCGImage)

        // Compose optional detail close-up frames (0...2)
        var detailImages: [AiProcessedImage] = []
        detailImages.reserveCapacity(plan.detailFrames.count)
        for detail in plan.detailFrames {
            guard let sourceImage = extractedByTimeMs[detail.videoTimeMs] else {
                throw ShotVideoContactSheetError.frameExtractionFailed
            }
            let detailCGImage = try renderSingleDetailFrame(
                frame: detail,
                sourceImage: sourceImage,
                targetSize: resolvedDetailSize
            )
            let sanitized = try sanitizeViaAiImagePipeline(detailCGImage)
            detailImages.append(sanitized)
        }

        let metadataJSON = try buildMetadataJSON(plan: plan, sheetFrames: activeSheetFrames)
        return ShotRenderedVisualPackage(
            contactSheet: contactSheet,
            detailImages: detailImages,
            metadataJSON: metadataJSON
        )
    }

    // MARK: - Frame Decoding

    private static func extractFrame(
        generator: AVAssetImageGenerator,
        videoTimeMs: Int64,
        maxSeekMs: Int64
    ) async throws -> CGImage {
        let clampedSeekMs = max(Int64(0), min(maxSeekMs, videoTimeMs))
        let requestTime = CMTime(value: clampedSeekMs, timescale: 1_000)
        do {
            let result = try await generator.image(at: requestTime)
            return result.image
        } catch {
            // Retry once at t=0 if container rounding pushed the last keyframe past decode bounds.
            if clampedSeekMs > 0 {
                let fallbackTime = CMTime(value: max(Int64(0), clampedSeekMs - 200), timescale: 1_000)
                if let fallback = try? await generator.image(at: fallbackTime) {
                    return fallback.image
                }
            }
            throw ShotVideoContactSheetError.frameExtractionFailed
        }
    }

    // MARK: - CoreGraphics & CoreText Composition

    private static func renderContactSheetGrid(
        frames: [ShotPlannedKeyframe],
        imagesByTimeMs: [Int64: CGImage],
        columns: Int,
        rows: Int,
        cellSize: Int
    ) throws -> CGImage {
        let canvasWidth = columns * cellSize
        let canvasHeight = rows * cellSize
        guard let ctx = makeOpaqueSRGBContext(width: canvasWidth, height: canvasHeight) else {
            throw ShotVideoContactSheetError.renderFailed
        }

        // Fill dark matte background
        ctx.setFillColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))

        let cellSizeF = CGFloat(cellSize)
        for (slotIndex, frame) in frames.enumerated() {
            guard let sourceImage = imagesByTimeMs[frame.videoTimeMs] else {
                throw ShotVideoContactSheetError.frameExtractionFailed
            }
            let col = slotIndex % columns
            let row = slotIndex / columns
            guard row < rows else { break }

            // CoreGraphics origin is bottom-left; row 0 sits at the top of the grid.
            let cellRect = CGRect(
                x: CGFloat(col) * cellSizeF,
                y: CGFloat(rows - 1 - row) * cellSizeF,
                width: cellSizeF,
                height: cellSizeF
            )
            drawCenterCroppedCell(
                sourceImage: sourceImage,
                in: cellRect,
                frame: frame,
                context: ctx
            )
        }

        // Subtle crisp grid dividers between cells
        ctx.setStrokeColor(red: 0.14, green: 0.14, blue: 0.16, alpha: 1.0)
        ctx.setLineWidth(2.0)
        for col in 1..<columns {
            let x = CGFloat(col) * cellSizeF
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: CGFloat(canvasHeight)))
        }
        for row in 1..<rows {
            let y = CGFloat(row) * cellSizeF
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: CGFloat(canvasWidth), y: y))
        }
        ctx.strokePath()

        guard let output = ctx.makeImage() else {
            throw ShotVideoContactSheetError.renderFailed
        }
        return output
    }

    private static func renderSingleDetailFrame(
        frame: ShotPlannedKeyframe,
        sourceImage: CGImage,
        targetSize: Int
    ) throws -> CGImage {
        guard let ctx = makeOpaqueSRGBContext(width: targetSize, height: targetSize) else {
            throw ShotVideoContactSheetError.renderFailed
        }
        let rect = CGRect(x: 0, y: 0, width: targetSize, height: targetSize)
        drawCenterCroppedCell(
            sourceImage: sourceImage,
            in: rect,
            frame: frame,
            context: ctx
        )
        guard let output = ctx.makeImage() else {
            throw ShotVideoContactSheetError.renderFailed
        }
        return output
    }

    private static func drawCenterCroppedCell(
        sourceImage: CGImage,
        in cellRect: CGRect,
        frame: ShotPlannedKeyframe,
        context ctx: CGContext
    ) {
        let cropped = centerSquareCrop(sourceImage) ?? sourceImage
        ctx.saveGState()
        ctx.clip(to: cellRect)
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: cellRect)

        // Top watermark bar
        let barHeight = max(32.0, min(72.0, (cellRect.height * 0.085).rounded()))
        let barRect = CGRect(
            x: cellRect.minX,
            y: cellRect.maxY - barHeight,
            width: cellRect.width,
            height: barHeight
        )
        ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.74)
        ctx.fill(barRect)

        if frame.isAnomalyHighlight {
            // Vivid amber bottom accent stripe for channeling anomaly cells
            let stripeHeight: CGFloat = max(3.0, (barHeight * 0.08).rounded())
            ctx.setFillColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1.0)
            ctx.fill(CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width, height: stripeHeight))
        }

        drawWatermarkText(
            frame.watermarkLabel,
            in: barRect,
            isAnomalyHighlight: frame.isAnomalyHighlight,
            context: ctx
        )
        ctx.restoreGState()
    }

    private static func drawWatermarkText(
        _ text: String,
        in barRect: CGRect,
        isAnomalyHighlight: Bool,
        context ctx: CGContext
    ) {
        let horizontalPadding: CGFloat = max(10.0, (barRect.width * 0.025).rounded())
        let maxTextWidth = max(40.0, barRect.width - horizontalPadding * 2.0)
        var fontSize = max(14.0, (barRect.height * 0.44).rounded())

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let textComponents: [CGFloat] = isAnomalyHighlight
            ? [1.0, 0.88, 0.45, 1.0] // High-contrast warm amber-white
            : [1.0, 1.0, 1.0, 1.0]   // Crisp white
        let textColor = CGColor(colorSpace: colorSpace, components: textComponents)
            ?? CGColor(gray: 1.0, alpha: 1.0)

        var line: CTLine
        var ascent: CGFloat = 0
        var descent: CGFloat = 0

        // Shrink font size gently if a dense telemetry string would exceed cell width.
        while true {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: textColor,
            ]
            guard let attrStr = CFAttributedStringCreate(
                kCFAllocatorDefault,
                text as CFString,
                attrs as CFDictionary
            ) else {
                return
            }
            let candidate = CTLineCreateWithAttributedString(attrStr)
            var a: CGFloat = 0
            var d: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(candidate, &a, &d, nil))
            line = candidate
            ascent = a
            descent = d
            if width <= maxTextWidth || fontSize <= 11.0 {
                break
            }
            fontSize -= 2.0
        }

        let textHeight = ascent + descent
        let baselineY = barRect.minY + (barRect.height - textHeight) * 0.5 + descent
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: barRect.minX + horizontalPadding, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    public static func normalizedQuarterTurnDegrees(_ rawDegrees: Int) -> Int {
        let mod = ((rawDegrees % 360) + 360) % 360
        return Int((Double(mod) / 90.0).rounded()) * 90 % 360
    }

    /// Rotates a `CGImage` clockwise by `0 / 90 / 180 / 270` degrees in opaque sRGB space.
    public static func rotateImageClockwiseIfNeeded(_ image: CGImage, degrees: Int) -> CGImage {
        let normalized = normalizedQuarterTurnDegrees(degrees)
        guard normalized != 0 else { return image }
        let srcWidth = image.width
        let srcHeight = image.height
        guard srcWidth > 0, srcHeight > 0 else { return image }

        let swapAxes = (normalized == 90 || normalized == 270)
        let dstWidth = swapAxes ? srcHeight : srcWidth
        let dstHeight = swapAxes ? srcWidth : srcHeight
        guard let ctx = makeOpaqueSRGBContext(width: dstWidth, height: dstHeight) else {
            return image
        }

        // CoreGraphics is Y-up, so clockwise visual rotation is negative radians.
        let radians = -CGFloat(normalized) * .pi / 180.0
        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(dstWidth) * 0.5, y: CGFloat(dstHeight) * 0.5)
        ctx.rotate(by: radians)
        ctx.draw(
            image,
            in: CGRect(
                x: -CGFloat(srcWidth) * 0.5,
                y: -CGFloat(srcHeight) * 0.5,
                width: CGFloat(srcWidth),
                height: CGFloat(srcHeight)
            )
        )
        return ctx.makeImage() ?? image
    }

    private static func centerSquareCrop(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        if width == height {
            return image
        }
        let side = min(width, height)
        let originX = (width - side) / 2
        let originY = (height - side) / 2
        return image.cropping(to: CGRect(x: originX, y: originY, width: side, height: side))
    }

    private static func makeOpaqueSRGBContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }

    // MARK: - Sanitization through AiAttachmentImages

    private static func sanitizeViaAiImagePipeline(_ image: CGImage) throws -> AiProcessedImage {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ShotVideoContactSheetError.renderFailed
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImageDestinationOptimizeColorForSharing: true,
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ShotVideoContactSheetError.renderFailed
        }
        return try AiAttachmentImages.processImage(output as Data)
    }

    // MARK: - Structured Metadata JSON (`dataOnly: true`)

    private static func buildMetadataJSON(
        plan: ShotKeyframePlan,
        sheetFrames: [ShotPlannedKeyframe]
    ) throws -> String {
        func serializeFrame(_ frame: ShotPlannedKeyframe) -> [String: Any] {
            var dict: [String: Any] = [
                "index": frame.index,
                "videoTimeMs": frame.videoTimeMs,
                "milestone": frame.milestone.rawValue,
                "isAnomalyHighlight": frame.isAnomalyHighlight,
                "label": frame.watermarkLabel,
            ]
            if plan.timelineCalibrated {
                if let shotElapsedMs = frame.shotElapsedMs {
                    dict["shotElapsedMs"] = shotElapsedMs
                }
                if let pressureBar = frame.pressureBar {
                    dict["pressureBar"] = pressureBar
                }
                if let flowMlPerSec = frame.flowMlPerSec {
                    dict["flowMlPerSec"] = flowMlPerSec
                }
                if let beverageWeightGrams = frame.beverageWeightGrams {
                    dict["beverageWeightGrams"] = beverageWeightGrams
                }
            }
            return dict
        }

        let root: [String: Any] = [
            "dataOnly": true,
            "timelineCalibrated": plan.timelineCalibrated,
            "grid": [
                "columns": plan.gridColumns,
                "rows": plan.gridRows,
            ],
            "frames": sheetFrames.map(serializeFrame),
            "detailFrames": plan.detailFrames.map(serializeFrame),
        ]

        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        guard let json = String(data: data, encoding: .utf8) else {
            throw ShotVideoContactSheetError.renderFailed
        }
        return json
    }
}
