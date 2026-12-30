import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Processed, metadata-free JPEG output ready for encrypted storage and multimodal vision turns.
public struct AiProcessedImage: Equatable, Sendable, CustomStringConvertible {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let mimeType: String
    public let sha256Hex: String

    public init(jpegData: Data, width: Int, height: Int) {
        self.jpegData = jpegData
        self.width = width
        self.height = height
        self.mimeType = "image/jpeg"
        self.sha256Hex = AiAttachmentDraftLimits.sha256Hex(jpegData)
    }

    public var description: String {
        "AiProcessedImage(\(width)x\(height), bytes=\(jpegData.count))"
    }
}

/// Pure Apple `ImageIO` / `CoreGraphics` multimodal image sanitizer compatible with both
/// macOS (`swift test`) and iOS / iPadOS.
///
/// Guarantees:
/// - Accepts strictly still JPEG, PNG, WebP, HEIC, and HEIF images (`<= 20 MiB`, `<= 100 MP`).
/// - Rejects animated GIF, APNG (`acTL` / frameCount > 1), animated WebP (`VP8X` anim / `ANIM` / `ANMF`),
///   and animated HEICS sequences.
/// - Applies EXIF orientation during pixel decoding, downsamples to `<= 3,200 px` max dimension
///   and `<= 6 MP` total pixels, and renders into a clean opaque sRGB `CGContext`.
/// - Strips 100% of EXIF, GPS, IPTC, TIFF, and XMP metadata (verified both via ImageIO options
///   and raw JPEG APP1/APP13/COM marker stripping).
/// - Binary-searches JPEG quality to guarantee `<= 1 MiB` output.
public enum AiAttachmentImages {
    private static let allowedTypeIdentifiers: Set<String> = {
        var set: Set<String> = [
            UTType.jpeg.identifier,
            UTType.png.identifier,
            UTType.webP.identifier,
            UTType.heic.identifier,
            UTType.heif.identifier,
            "public.jpeg",
            "public.png",
            "org.webmproject.webp",
            "public.heic",
            "public.heif",
            "public.heif-standard",
        ]
        return set
    }()

    private static let rejectedAnimatedTypeIdentifiers: Set<String> = [
        UTType.gif.identifier,
        "com.compuserve.gif",
        "public.heics",
    ]

    public static func processImage(_ rawData: Data) throws -> AiProcessedImage {
        guard !rawData.isEmpty,
              rawData.count <= AiAttachmentPolicy.maxSourceImageBytes else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        // Fast-path container inspection: reject GIF, APNG, and animated WebP before decoding pixels.
        if isGIF(rawData) || isAnimatedPNG(rawData) || isAnimatedWebP(rawData) {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: false,
        ]
        guard let source = CGImageSourceCreateWithData(rawData as CFData, sourceOptions as CFDictionary),
              let sourceType = CGImageSourceGetType(source) as String? else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        if rejectedAnimatedTypeIdentifiers.contains(sourceType) {
            throw AiFailure(kind: .attachmentInvalid)
        }
        guard isSupportedStillType(sourceType) else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let frameCount = CGImageSourceGetCount(source)
        guard frameCount == 1 else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        // Additional ImageIO property checks for multi-frame / animation markers.
        if let pngDict = props[kCGImagePropertyPNGDictionary] as? [CFString: Any],
           pngDict[kCGImagePropertyAPNGDelayTime] != nil || pngDict[kCGImagePropertyAPNGUnclampedDelayTime] != nil {
            throw AiFailure(kind: .attachmentInvalid)
        }
        if let webpDict = props[kCGImagePropertyWebPDictionary] as? [CFString: Any],
           webpDict[kCGImagePropertyWebPDelayTime] != nil || webpDict[kCGImagePropertyWebPUnclampedDelayTime] != nil {
            throw AiFailure(kind: .attachmentInvalid)
        }
        if props[kCGImagePropertyGIFDictionary] != nil {
            throw AiFailure(kind: .attachmentInvalid)
        }

        guard let rawWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0, rawHeight > 0 else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let sourcePixels = Int64(rawWidth) * Int64(rawHeight)
        guard sourcePixels > 0, sourcePixels <= AiAttachmentPolicy.maxSourceImagePixels else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let maxPixelSize = computeTargetMaxPixelSize(width: rawWidth, height: rawHeight)

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        var targetSize = clampedTargetDimensions(width: decoded.width, height: decoded.height)
        guard var sanitizedImage = renderOpaqueSRGB(decoded, width: targetSize.width, height: targetSize.height) else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        // Binary-search JPEG quality to fit strictly <= 1 MiB, with bounded progressive scale fallback.
        for scaleAttempt in 0..<4 {
            if scaleAttempt > 0 {
                let nextWidth = max(1, Int(floor(Double(targetSize.width) * 0.75)))
                let nextHeight = max(1, Int(floor(Double(targetSize.height) * 0.75)))
                targetSize = (nextWidth, nextHeight)
                guard let smaller = renderOpaqueSRGB(decoded, width: targetSize.width, height: targetSize.height) else {
                    throw AiFailure(kind: .attachmentInvalid)
                }
                sanitizedImage = smaller
            }

            if let encoded = encodeBoundedJPEG(sanitizedImage, maxBytes: AiAttachmentPolicy.maxOutputImageBytes) {
                let stripped = try stripMetadataSegments(from: encoded)
                guard stripped.count <= AiAttachmentPolicy.maxOutputImageBytes,
                      hasStrippedMetadata(stripped) else {
                    throw AiFailure(kind: .attachmentInvalid)
                }
                return AiProcessedImage(
                    jpegData: stripped,
                    width: sanitizedImage.width,
                    height: sanitizedImage.height
                )
            }
        }

        throw AiFailure(kind: .attachmentInvalid)
    }

    /// Verifies that a JPEG carries ZERO EXIF, GPS, IPTC, TIFF, or XMP metadata dictionaries/tags.
    public static func hasStrippedMetadata(_ jpegData: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }

        let forbiddenDictionaries: [CFString] = [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyMakerAppleDictionary,
            kCGImagePropertyMakerCanonDictionary,
            kCGImagePropertyMakerNikonDictionary,
            kCGImagePropertyMakerMinoltaDictionary,
            kCGImagePropertyMakerFujiDictionary,
            kCGImagePropertyMakerOlympusDictionary,
            kCGImagePropertyMakerPentaxDictionary,
        ]
        for key in forbiddenDictionaries where props[key] != nil {
            return false
        }

        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag],
           !tags.isEmpty {
            return false
        }

        // Also assert zero APP1 (EXIF/XMP), APP13 (IPTC), or COM segments in raw JPEG bytes.
        return !containsForbiddenJPEGMetadataSegments(jpegData)
    }

    // MARK: - Dimension & Encoding Helpers

    private static func isSupportedStillType(_ identifier: String) -> Bool {
        if allowedTypeIdentifiers.contains(identifier) {
            return true
        }
        guard let utType = UTType(identifier) else { return false }
        return utType.conforms(to: .jpeg)
            || utType.conforms(to: .png)
            || utType.conforms(to: .webP)
            || utType.conforms(to: .heic)
            || utType.conforms(to: .heif)
    }

    private static func computeTargetMaxPixelSize(width: Int, height: Int) -> Int {
        let clamped = clampedTargetDimensions(width: width, height: height)
        return max(1, max(clamped.width, clamped.height))
    }

    private static func clampedTargetDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
        let maxEdge = Double(max(width, height))
        let edgeScale = min(1.0, Double(AiAttachmentPolicy.maxOutputImageDimension) / maxEdge)
        let pixelScale = min(1.0, sqrt(Double(AiAttachmentPolicy.maxOutputImagePixels) / Double(max(1, width * height))))
        let scale = min(edgeScale, pixelScale)
        var outW = max(1, Int(floor(Double(width) * scale)))
        var outH = max(1, Int(floor(Double(height) * scale)))
        while outW > AiAttachmentPolicy.maxOutputImageDimension
                || outH > AiAttachmentPolicy.maxOutputImageDimension
                || outW * outH > AiAttachmentPolicy.maxOutputImagePixels {
            if outW > 1 { outW -= 1 }
            if outH > 1 { outH -= 1 }
            if outW == 1 && outH == 1 { break }
        }
        return (outW, outH)
    }

    private static func renderOpaqueSRGB(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func encodeBoundedJPEG(_ image: CGImage, maxBytes: Int) -> Data? {
        // Fast path at high quality 0.85
        if let high = encodeSingleJPEG(image, quality: 0.85), high.count <= maxBytes {
            return high
        }

        // Check minimum acceptable floor 0.15 first
        guard let floorData = encodeSingleJPEG(image, quality: 0.15), floorData.count <= maxBytes else {
            return nil
        }

        var low = 0.15
        var high = 0.85
        var best = floorData
        for _ in 0..<8 {
            let mid = (low + high) * 0.5
            guard let candidate = encodeSingleJPEG(image, quality: mid) else {
                high = mid
                continue
            }
            if candidate.count <= maxBytes {
                best = candidate
                low = mid
            } else {
                high = mid
            }
        }
        return best
    }

    private static func encodeSingleJPEG(_ image: CGImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationOptimizeColorForSharing: true,
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    // MARK: - Container Animation & Raw JPEG Segment Stripping

    private static func isGIF(_ data: Data) -> Bool {
        guard data.count >= 6 else { return false }
        let prefix = Array(data.prefix(6))
        return prefix == Array("GIF87a".utf8) || prefix == Array("GIF89a".utf8)
    }

    private static func isAnimatedPNG(_ data: Data) -> Bool {
        let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= 20, Array(data.prefix(8)) == pngSig else { return false }
        var offset = 8
        while offset + 12 <= data.count {
            let length = Int(readBigEndianU32(data, at: offset))
            let typeStart = offset + 4
            let chunkType = Array(data[typeStart..<(typeStart + 4)])
            if chunkType == Array("acTL".utf8) {
                return true
            }
            if chunkType == Array("IEND".utf8) {
                return false
            }
            let step = 12 + length
            guard length >= 0, step <= data.count - offset else { break }
            offset += step
        }
        return false
    }

    private static func isAnimatedWebP(_ data: Data) -> Bool {
        guard data.count >= 16,
              Array(data[0..<4]) == Array("RIFF".utf8),
              Array(data[8..<12]) == Array("WEBP".utf8) else {
            return false
        }
        var offset = 12
        while offset + 8 <= data.count {
            let fourCC = Array(data[offset..<(offset + 4)])
            let chunkSize = Int(readLittleEndianU32(data, at: offset + 4))
            let payloadStart = offset + 8
            if fourCC == Array("ANIM".utf8) || fourCC == Array("ANMF".utf8) {
                return true
            }
            if fourCC == Array("VP8X".utf8), payloadStart < data.count {
                // VP8X bit 1 (0x02) indicates animated WebP.
                if (data[payloadStart] & 0x02) != 0 {
                    return true
                }
            }
            let paddedSize = chunkSize + (chunkSize & 1)
            let step = 8 + paddedSize
            guard chunkSize >= 0, step <= data.count - offset else { break }
            offset += step
        }
        return false
    }

    /// Walks JPEG marker framing and strips APP1 (EXIF/XMP), APP12, APP13 (IPTC), and COM segments,
    /// leaving strictly image-decoding markers (`SOI`, `APP0`, `DQT`, `DHT`, `DRI`, `SOF*`, `SOS`..`EOI`).
    private static func stripMetadataSegments(from jpegData: Data) throws -> Data {
        guard jpegData.count >= 4, jpegData[0] == 0xFF, jpegData[1] == 0xD8 else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        var out = Data()
        out.reserveCapacity(jpegData.count)
        out.append(0xFF)
        out.append(0xD8)

        var offset = 2
        while offset < jpegData.count {
            guard jpegData[offset] == 0xFF else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            while offset < jpegData.count && jpegData[offset] == 0xFF {
                offset += 1
            }
            guard offset < jpegData.count else { break }
            let marker = jpegData[offset]
            offset += 1

            // Standalone markers with no payload length
            if marker == 0xD9 { // EOI
                out.append(0xFF)
                out.append(marker)
                break
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                out.append(0xFF)
                out.append(marker)
                continue
            }

            // Start of Scan: copy remaining entropy-coded scan bytes verbatim through EOI.
            if marker == 0xDA {
                out.append(0xFF)
                out.append(marker)
                out.append(jpegData[offset...])
                break
            }

            guard offset + 2 <= jpegData.count else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            let segLen = (Int(jpegData[offset]) << 8) | Int(jpegData[offset + 1])
            guard segLen >= 2, offset + segLen <= jpegData.count else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            let isMetadataSegment = marker == 0xE1 // APP1: EXIF / XMP
                || marker == 0xE2 // APP2: ICC / FlashPix (sRGB already baked)
                || (0xE3...0xEF).contains(marker) // APP3..APP15 (incl. APP13 IPTC)
                || marker == 0xFE // COM comment

            if !isMetadataSegment {
                out.append(0xFF)
                out.append(marker)
                out.append(jpegData[offset..<(offset + segLen)])
            }
            offset += segLen
        }
        return out
    }

    private static func containsForbiddenJPEGMetadataSegments(_ jpegData: Data) -> Bool {
        guard jpegData.count >= 4, jpegData[0] == 0xFF, jpegData[1] == 0xD8 else {
            return true
        }
        var offset = 2
        while offset < jpegData.count {
            guard jpegData[offset] == 0xFF else { return true }
            while offset < jpegData.count && jpegData[offset] == 0xFF {
                offset += 1
            }
            guard offset < jpegData.count else { break }
            let marker = jpegData[offset]
            offset += 1
            if marker == 0xD9 || marker == 0xDA {
                return false
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                continue
            }
            guard offset + 2 <= jpegData.count else { return true }
            let segLen = (Int(jpegData[offset]) << 8) | Int(jpegData[offset + 1])
            guard segLen >= 2, offset + segLen <= jpegData.count else { return true }
            if marker == 0xE1 || marker == 0xED || marker == 0xFE {
                return true
            }
            offset += segLen
        }
        return false
    }

    private static func readBigEndianU32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func readLittleEndianU32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }
}
