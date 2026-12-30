import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if canImport(zlib)
import zlib
#endif
@testable import HoyiAI
import HoyiData
import HoyiSession

@Suite("M5b Task 6: EXIF-Stripped Images, ZIP-Bomb Guard, DeepSeek Cloud OCR Barrier & Offline LocalDocumentTextExtractor")
struct M5bAttachmentsAndDualOcrTests {
    // MARK: - Test Fixture Helpers (Pure Local, Zero External Files)

    private func makeTempSandbox() throws -> (base: URL, sandbox: StorageSandbox, keyStore: AiKeyStore) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("m5b-att-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let keyStore = AiKeyStore(
            vault: InMemoryCredentialVault(),
            preferencesDirectory: sandbox.preferencesDirectory
        )
        return (base, sandbox, keyStore)
    }

    private func makeStubTransport(keyStore: AiKeyStore, routeId: String) -> AiSafeTransport {
        AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in })
        )
    }

    private func makeCGImage(width: Int, height: Int, withAlpha: Bool = false) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = withAlpha
            ? (CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            : (CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        ctx.setFillColor(red: 0.18, green: 0.42, blue: 0.78, alpha: withAlpha ? 0.85 : 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.92, green: 0.65, blue: 0.20, alpha: 1.0)
        ctx.fill(CGRect(x: width / 6, y: height / 6, width: width / 3, height: height / 3))
        guard let img = ctx.makeImage() else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        return img
    }

    private func encodeImageWithMetadata(
        _ cgImage: CGImage,
        type: UTType,
        orientation: Int = 1,
        embedSensitiveMetadata: Bool = true
    ) -> Data? {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output as CFMutableData,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ]
        if embedSensitiveMetadata {
            props[kCGImagePropertyOrientation] = orientation
            props[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifUserComment: "PrivateCameraNote-ShouldBeStripped",
                kCGImagePropertyExifDateTimeOriginal: "2026:12:30 09:00:00",
            ]
            props[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 37.3349,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.0090,
                kCGImagePropertyGPSLongitudeRef: "W",
            ]
            props[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "PrivateMake",
                kCGImagePropertyTIFFModel: "PrivateModel",
                kCGImagePropertyTIFFOrientation: orientation,
            ]
            props[kCGImagePropertyIPTCDictionary] = [
                kCGImagePropertyIPTCCaptionAbstract: "SecretIPTC",
            ]
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return output as Data
    }

    private func makeAnimatedGIFData() throws -> Data {
        let frame1 = try makeCGImage(width: 16, height: 16)
        let frame2 = try makeCGImage(width: 16, height: 16)
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.gif.identifier as CFString,
            2,
            nil
        ) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1],
        ]
        CGImageDestinationAddImage(dest, frame1, frameProps as CFDictionary)
        CGImageDestinationAddImage(dest, frame2, frameProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        return output as Data
    }

    private func injectAPNGActlChunk(into pngData: Data) -> Data {
        // Insert a minimal 8-byte `acTL` chunk immediately after the 8-byte PNG signature + IHDR chunk.
        let ihdrLength = Int(
            (UInt32(pngData[8]) << 24)
                | (UInt32(pngData[9]) << 16)
                | (UInt32(pngData[10]) << 8)
                | UInt32(pngData[11])
        )
        let insertAt = 8 + 12 + ihdrLength
        var out = Data()
        out.append(pngData[0..<insertAt])
        // Chunk length = 8, type = "acTL", payload = 2 frames / 0 loops, dummy CRC
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x08])
        out.append(Data("acTL".utf8))
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00])
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        out.append(pngData[insertAt...])
        return out
    }

    private func makeAnimatedWebPHeader() -> Data {
        // Minimal RIFF WEBP container with VP8X animation flag (0x02) + ANIM chunk.
        var body = Data("WEBP".utf8)
        body.append(Data("VP8X".utf8))
        body.append(contentsOf: [0x0A, 0x00, 0x00, 0x00]) // chunk size 10
        body.append(contentsOf: [0x02, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x0F, 0x00, 0x00])
        body.append(Data("ANIM".utf8))
        body.append(contentsOf: [0x06, 0x00, 0x00, 0x00])
        body.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

        var riff = Data("RIFF".utf8)
        var size = UInt32(body.count).littleEndian
        withUnsafeBytes(of: &size) { riff.append(contentsOf: $0) }
        riff.append(body)
        return riff
    }

    private func makeTextPDF(pages: [String]) throws -> Data {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for text in pages {
            ctx.beginPDFPage(nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
            let path = CGPath(rect: CGRect(x: 48, y: 48, width: 516, height: 696), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attrStr.length), path, nil)
            CTFrameDraw(frame, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return output as Data
    }

    private func makeScannedImageOnlyPDF(text: String) throws -> Data {
        // Render crisp dark text on a white bitmap CGImage, then embed ONLY that bitmap into a PDF page
        // so PDFPage.string is completely empty and Vision VNRecognizeTextRequest MUST execute offline.
        let width = 900
        let height = 260
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let imgCtx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        imgCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        imgCtx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 56, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        imgCtx.textPosition = CGPoint(x: 40, y: 100)
        CTLineDraw(line, imgCtx)

        guard let rasterImage = imgCtx.makeImage() else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.draw(rasterImage, in: mediaBox)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        return output as Data
    }

    private func buildTestZip(
        entries: [(name: String, data: Data, deflate: Bool, externalAttrs: UInt32, fakeUncompressedSize: UInt32?)]
    ) throws -> Data {
        struct Record {
            let nameBytes: Data
            let method: UInt16
            let crc: UInt32
            let compSize: UInt32
            let uncompSize: UInt32
            let externalAttrs: UInt32
            let localOffset: UInt32
        }

        func appendU16(_ v: UInt16, to d: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendU32(_ v: UInt32, to d: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func crc32Of(_ d: Data) -> UInt32 {
            #if canImport(zlib)
            return d.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self), !raw.isEmpty else {
                    return UInt32(truncatingIfNeeded: crc32(0, nil, 0))
                }
                return UInt32(truncatingIfNeeded: crc32(0, base, uInt(raw.count)))
            }
            #else
            return 0
            #endif
        }
        func rawDeflate(_ d: Data) throws -> Data {
            #if canImport(zlib)
            var stream = z_stream()
            guard deflateInit2_(
                &stream,
                Z_BEST_COMPRESSION,
                Z_DEFLATED,
                -MAX_WBITS,
                8,
                Z_DEFAULT_STRATEGY,
                ZLIB_VERSION,
                Int32(MemoryLayout<z_stream>.size)
            ) == Z_OK else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            defer { _ = deflateEnd(&stream) }
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 32_768)
            try d.withUnsafeBytes { rawIn in
                if let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self), !rawIn.isEmpty {
                    stream.next_in = UnsafeMutablePointer(mutating: base)
                    stream.avail_in = uInt(rawIn.count)
                }
                var status: Int32 = Z_OK
                while status != Z_STREAM_END {
                    let produced = buf.withUnsafeMutableBytes { rawOut -> Int in
                        stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                        stream.avail_out = uInt(rawOut.count)
                        status = deflate(&stream, Z_FINISH)
                        return rawOut.count - Int(stream.avail_out)
                    }
                    if produced > 0 {
                        out.append(contentsOf: buf[0..<produced])
                    }
                    if status != Z_OK && status != Z_STREAM_END {
                        throw AiFailure(kind: .attachmentInvalid)
                    }
                }
            }
            return out
            #else
            return d
            #endif
        }

        var archive = Data()
        var records: [Record] = []

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let localOffset = UInt32(archive.count)
            let crc = crc32Of(entry.data)
            let method: UInt16 = entry.deflate ? 8 : 0
            let payload = entry.deflate ? try rawDeflate(entry.data) : entry.data
            let declaredUncomp = entry.fakeUncompressedSize ?? UInt32(entry.data.count)

            appendU32(0x0403_4B50, to: &archive)
            appendU16(20, to: &archive)
            appendU16(0x0800, to: &archive)
            appendU16(method, to: &archive)
            appendU16(0, to: &archive)
            appendU16(0, to: &archive)
            appendU32(crc, to: &archive)
            appendU32(UInt32(payload.count), to: &archive)
            appendU32(declaredUncomp, to: &archive)
            appendU16(UInt16(nameBytes.count), to: &archive)
            appendU16(0, to: &archive)
            archive.append(nameBytes)
            archive.append(payload)

            records.append(Record(
                nameBytes: nameBytes,
                method: method,
                crc: crc,
                compSize: UInt32(payload.count),
                uncompSize: declaredUncomp,
                externalAttrs: entry.externalAttrs,
                localOffset: localOffset
            ))
        }

        let cdOffset = UInt32(archive.count)
        for rec in records {
            appendU32(0x0201_4B50, to: &archive)
            appendU16(0x0314, to: &archive)
            appendU16(20, to: &archive)
            appendU16(0x0800, to: &archive)
            appendU16(rec.method, to: &archive)
            appendU16(0, to: &archive)
            appendU16(0, to: &archive)
            appendU32(rec.crc, to: &archive)
            appendU32(rec.compSize, to: &archive)
            appendU32(rec.uncompSize, to: &archive)
            appendU16(UInt16(rec.nameBytes.count), to: &archive)
            appendU16(0, to: &archive)
            appendU16(0, to: &archive)
            appendU16(0, to: &archive)
            appendU16(0, to: &archive)
            appendU32(rec.externalAttrs, to: &archive)
            appendU32(rec.localOffset, to: &archive)
            archive.append(rec.nameBytes)
        }
        let cdSize = UInt32(archive.count) - cdOffset
        appendU32(0x0605_4B50, to: &archive)
        appendU16(0, to: &archive)
        appendU16(0, to: &archive)
        appendU16(UInt16(records.count), to: &archive)
        appendU16(UInt16(records.count), to: &archive)
        appendU32(cdSize, to: &archive)
        appendU32(cdOffset, to: &archive)
        appendU16(0, to: &archive)

        return archive
    }

    private func makeSyntheticDOCX(paragraphs: [String], includePageBreak: Bool = false) throws -> Data {
        var bodyXML = ""
        for (idx, p) in paragraphs.enumerated() {
            if includePageBreak && idx > 0 {
                bodyXML += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
            }
            bodyXML += "<w:p><w:r><w:t>\(p)</w:t></w:r></w:p>"
        }
        let docXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            \(bodyXML)
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>温度</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>93C</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
          </w:body>
        </w:document>
        """
        return try buildTestZip(entries: [
            (name: "[Content_Types].xml", data: Data("<Types/>".utf8), deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
            (name: "word/document.xml", data: Data(docXML.utf8), deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
        ])
    }

    private func makeSyntheticPPTX(slides: [(number: Int, lines: [String])]) throws -> Data {
        var entries: [(name: String, data: Data, deflate: Bool, externalAttrs: UInt32, fakeUncompressedSize: UInt32?)] = [
            (name: "[Content_Types].xml", data: Data("<Types/>".utf8), deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
        ]
        for slide in slides {
            let paras = slide.lines.map { "<a:p><a:r><a:t>\($0)</a:t></a:r></a:p>" }.joined()
            let xml = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <p:cSld><p:spTree><p:sp><p:txBody>\(paras)</p:txBody></p:sp></p:spTree></p:cSld>
            </p:sld>
            """
            entries.append((
                name: "ppt/slides/slide\(slide.number).xml",
                data: Data(xml.utf8),
                deflate: true,
                externalAttrs: 0x81A4_0000,
                fakeUncompressedSize: nil
            ))
        }
        return try buildTestZip(entries: entries)
    }

    // MARK: - 1. Image Pipeline (EXIF/GPS/IPTC/XMP Strip, Downsample <= 3200px / 6 MP, <= 1 MiB, Reject Animations)

    @Test("imagePipelineStripsAllMetadataDownsamplesToBoundsAndRejectsAnimations")
    func imagePipelineStripsAllMetadataDownsamplesToBoundsAndRejectsAnimations() throws {
        // JPEG with EXIF/GPS/IPTC/TIFF + orientation 6 (90° rotation: 400x200 -> upright 200x400)
        let rawCG = try makeCGImage(width: 400, height: 200)
        let jpegWithExif = try #require(encodeImageWithMetadata(rawCG, type: .jpeg, orientation: 6, embedSensitiveMetadata: true))
        #expect(AiAttachmentImages.hasStrippedMetadata(jpegWithExif) == false)

        let processedJpeg = try AiAttachmentImages.processImage(jpegWithExif)
        #expect(processedJpeg.mimeType == "image/jpeg")
        #expect(processedJpeg.jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)
        #expect(processedJpeg.width == 200)
        #expect(processedJpeg.height == 400)
        #expect(AiAttachmentImages.hasStrippedMetadata(processedJpeg.jpegData) == true)
        #expect(!String(decoding: processedJpeg.jpegData, as: UTF8.self).contains("PrivateCameraNote"))
        #expect(!String(decoding: processedJpeg.jpegData, as: UTF8.self).contains("SecretIPTC"))

        // PNG with alpha channel -> clean opaque JPEG without metadata
        let alphaCG = try makeCGImage(width: 300, height: 200, withAlpha: true)
        let pngData = try #require(encodeImageWithMetadata(alphaCG, type: .png, orientation: 1, embedSensitiveMetadata: true))
        let processedPng = try AiAttachmentImages.processImage(pngData)
        #expect(processedPng.width == 300)
        #expect(processedPng.height == 200)
        #expect(processedPng.jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)
        #expect(AiAttachmentImages.hasStrippedMetadata(processedPng.jpegData) == true)

        // HEIC if encoder available on host OS -> clean EXIF-free JPEG
        if let heicData = encodeImageWithMetadata(rawCG, type: .heic, orientation: 1, embedSensitiveMetadata: true) {
            let processedHeic = try AiAttachmentImages.processImage(heicData)
            #expect(processedHeic.jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)
            #expect(AiAttachmentImages.hasStrippedMetadata(processedHeic.jpegData) == true)
        }

        // Oversized image (4000 x 3000 = 12 MP) -> downsampled <= 3200px AND <= 6 MP AND <= 1 MiB
        let bigCG = try makeCGImage(width: 4_000, height: 3_000)
        let bigJpeg = try #require(encodeImageWithMetadata(bigCG, type: .jpeg, orientation: 1, embedSensitiveMetadata: false))
        let downsampled = try AiAttachmentImages.processImage(bigJpeg)
        #expect(max(downsampled.width, downsampled.height) <= AiAttachmentPolicy.maxOutputImageDimension)
        #expect(downsampled.width * downsampled.height <= AiAttachmentPolicy.maxOutputImagePixels)
        #expect(downsampled.jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)

        // High-entropy noisy image whose high-quality JPEG exceeds 1 MiB -> binary search compresses <= 1 MiB
        let noisyWidth = 2_000
        let noisyHeight = 1_500
        var noiseBytes = [UInt8](repeating: 0, count: noisyWidth * noisyHeight * 4)
        var rngState: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in stride(from: 0, to: noiseBytes.count, by: 4) {
            rngState ^= rngState << 13
            rngState ^= rngState >> 7
            rngState ^= rngState << 17
            noiseBytes[i] = UInt8(truncatingIfNeeded: rngState)
            noiseBytes[i + 1] = UInt8(truncatingIfNeeded: rngState >> 8)
            noiseBytes[i + 2] = UInt8(truncatingIfNeeded: rngState >> 16)
            noiseBytes[i + 3] = 255
        }
        let noisyCG: CGImage = try noiseBytes.withUnsafeMutableBytes { buf in
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: noisyWidth,
                height: noisyHeight,
                bitsPerComponent: 8,
                bytesPerRow: noisyWidth * 4,
                space: cs,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            ),
            let img = ctx.makeImage() else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            return img
        }
        let noisyRawJpeg = try #require(encodeImageWithMetadata(noisyCG, type: .jpeg, orientation: 1, embedSensitiveMetadata: true))
        #expect(noisyRawJpeg.count > AiAttachmentPolicy.maxOutputImageBytes)
        let compressedNoisy = try AiAttachmentImages.processImage(noisyRawJpeg)
        #expect(compressedNoisy.jpegData.count <= AiAttachmentPolicy.maxOutputImageBytes)
        #expect(AiAttachmentImages.hasStrippedMetadata(compressedNoisy.jpegData) == true)

        // Reject animated GIF, APNG (acTL chunk), animated WebP, and invalid bytes
        let gifData = try makeAnimatedGIFData()
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentImages.processImage(gifData)
        }

        let apngData = injectAPNGActlChunk(into: pngData)
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentImages.processImage(apngData)
        }

        let animWebP = makeAnimatedWebPHeader()
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentImages.processImage(animWebP)
        }

        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentImages.processImage(Data("not-an-image".utf8))
        }
    }

    // MARK: - 2. Text BiDi/Control Guards, Legacy .doc/.ppt Rejection & ZIP Bomb Guard

    @Test("documentAndTextValidatorsRejectBiDiControlLegacyOfficeAndZipBombsWithZeroNetwork")
    func documentAndTextValidatorsRejectBiDiControlLegacyOfficeAndZipBombsWithZeroNetwork() throws {
        // Valid UTF-8 text with BOM strips BOM cleanly
        var bomText = Data([0xEF, 0xBB, 0xBF])
        bomText.append(Data("萃取笔记：93°C\t36g\n甜感突出".utf8))
        let validatedText = try AiAttachmentDocuments.validateTextAttachment(bomText, fileExtension: "md")
        #expect(validatedText.mimeType == "text/markdown")
        #expect(!validatedText.text.hasPrefix("\u{FEFF}"))
        #expect(validatedText.text.contains("萃取笔记"))

        // Reject > 128 KiB text
        let oversizedText = Data(repeating: UInt8(ascii: "a"), count: AiAttachmentPolicy.maxTextBytes + 1)
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateTextAttachment(oversizedText, fileExtension: "txt")
        }

        // Reject BiDi overrides & control chars
        let forbiddenTexts = [
            "safe\u{202E}reversed", // RLO
            "safe\u{2066}isolate",  // LRI
            "safe\u{200F}rlm",      // RLM
            "safe\u{0000}nul",      // NUL control
            "safe\u{0007}bell",     // BEL control
        ]
        for bad in forbiddenTexts {
            #expect(throws: AiFailure(kind: .attachmentInvalid)) {
                _ = try AiAttachmentDocuments.validateTextAttachment(Data(bad.utf8), fileExtension: "txt")
            }
        }

        // Reject legacy .doc and .ppt
        let dummy = Data("legacy-office-binary".utf8)
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(dummy, fileExtension: "doc")
        }
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(dummy, fileExtension: "ppt")
        }

        // Reject path traversal (`../`) in ZIP
        let traversalZip = try buildTestZip(entries: [
            (name: "word/document.xml", data: Data("<w:document/>".utf8), deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
            (name: "../escape.txt", data: Data("boom".utf8), deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
        ])
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(traversalZip, fileExtension: "docx")
        }

        // Reject > 512 entries in ZIP
        let manyEntries = (0..<513).map { idx in
            (
                name: idx == 0 ? "word/document.xml" : "extra/f\(idx).txt",
                data: Data("x".utf8),
                deflate: false,
                externalAttrs: UInt32(0x81A4_0000),
                fakeUncompressedSize: UInt32?(nil)
            )
        }
        let tooManyZip = try buildTestZip(entries: manyEntries)
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(tooManyZip, fileExtension: "docx")
        }

        // Reject ZIP bomb exceeding expansion ratio (2 MiB zeros deflated into ~2 KiB -> exceeds max(1 MiB, src*200))
        let twoMiBZeros = Data(repeating: 0x41, count: 2 * 1024 * 1024)
        let ratioBombZip = try buildTestZip(entries: [
            (name: "word/document.xml", data: twoMiBZeros, deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
        ])
        #expect(ratioBombZip.count < 5_000)
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(ratioBombZip, fileExtension: "docx")
        }

        // Reject forged ZIP bomb whose header lies about uncompressedSize (declares 32 bytes while inflating 1.5 MiB)
        let lyingPayload = Data(repeating: 0x42, count: 1_500_000)
        let lyingBombZip = try buildTestZip(entries: [
            (name: "word/document.xml", data: lyingPayload, deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: 32),
        ])
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(lyingBombZip, fileExtension: "docx")
        }

        // Reject Unix symlink inside ZIP
        let symlinkZip = try buildTestZip(entries: [
            (name: "word/document.xml", data: Data("<w:document/>".utf8), deflate: true, externalAttrs: 0xA1FF_0000, fakeUncompressedSize: nil),
        ])
        #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try AiAttachmentDocuments.validateDocumentContainer(symlinkZip, fileExtension: "docx")
        }
    }

    // MARK: - 3. Apple-Native Offline `LocalDocumentTextExtractor` (PDFKit + Vision + DOCX + PPTX)

    @Test("localDocumentTextExtractorExtractsPdfScannedPdfDocxAndSortedPptxOffline")
    func localDocumentTextExtractorExtractsPdfScannedPdfDocxAndSortedPptxOffline() async throws {
        let extractor = LocalDocumentTextExtractor()

        // 1. Native text PDF via PDFKit (multi-page)
        let pdfData = try makeTextPDF(pages: [
            "OpenHOYI Espresso Recipe Page One 93C",
            "Second Page Target Yield 36g",
        ])
        let pdfOutcome = try await extractor.extract(data: pdfData, format: .pdf)
        #expect(pdfOutcome.isIncomplete == false)
        #expect(pdfOutcome.pages == 2)
        #expect(pdfOutcome.text.contains("[Page 1]"))
        #expect(pdfOutcome.text.contains("OpenHOYI Espresso Recipe Page One"))
        #expect(pdfOutcome.text.contains("[Page 2]"))
        #expect(pdfOutcome.text.contains("Target Yield 36g"))

        // 2. Scanned image-only PDF -> PDFPage.string empty -> falls back to on-device Vision OCR
        let scannedPdfData = try makeScannedImageOnlyPDF(text: "OPENHOYI 93C")
        let scannedOutcome = try await extractor.extract(data: scannedPdfData, format: .pdf)
        #expect(scannedOutcome.pages == 1)
        #expect(scannedOutcome.text.uppercased().contains("OPENHOYI") || scannedOutcome.text.contains("93"))

        // 3. Synthetic DOCX (paragraphs, page break, and table cells)
        let docxData = try makeSyntheticDOCX(
            paragraphs: ["耶加雪菲浅烘配方", "第二页注水参数"],
            includePageBreak: true
        )
        let docxOutcome = try await extractor.extract(data: docxData, format: .docx)
        #expect(docxOutcome.isIncomplete == false)
        #expect(docxOutcome.pages == 2)
        #expect(docxOutcome.text.contains("[Page 1]"))
        #expect(docxOutcome.text.contains("耶加雪菲浅烘配方"))
        #expect(docxOutcome.text.contains("[Page 2]"))
        #expect(docxOutcome.text.contains("温度\t93C"))

        // 4. Synthetic PPTX stored out-of-order (`slide10`, `slide2`, `slide1`) -> sorted numerically!
        let pptxData = try makeSyntheticPPTX(slides: [
            (number: 10, lines: ["第十页总结"]),
            (number: 2, lines: ["第二页曲线"]),
            (number: 1, lines: ["第一页封面"]),
        ])
        let pptxOutcome = try await extractor.extract(data: pptxData, format: .pptx)
        #expect(pptxOutcome.isIncomplete == false)
        #expect(pptxOutcome.pages == 3)
        let idx1 = try #require(pptxOutcome.text.range(of: "[Slide 1]")?.lowerBound)
        let idx2 = try #require(pptxOutcome.text.range(of: "[Slide 2]")?.lowerBound)
        let idx10 = try #require(pptxOutcome.text.range(of: "[Slide 10]")?.lowerBound)
        #expect(idx1 < idx2 && idx2 < idx10)
        #expect(pptxOutcome.text.contains("第一页封面"))
        #expect(pptxOutcome.text.contains("第十页总结"))

        // 5. Output cap returns `.incomplete` instead of silent truncation
        let tightExtractor = LocalDocumentTextExtractor(maxOutputUTF8Bytes: 1_024)
        let largeDocx = try makeSyntheticDOCX(
            paragraphs: [String(repeating: "A", count: 800), String(repeating: "B", count: 800)],
            includePageBreak: true
        )
        let capped = try await tightExtractor.extract(data: largeDocx, format: .docx)
        #expect(capped.isIncomplete == true)

        // 6. Direct ZIP-bomb input to LocalDocumentTextExtractor is rejected before XML parsing
        let bombZip = try buildTestZip(entries: [
            (name: "word/document.xml", data: Data(repeating: 0x43, count: 2 * 1024 * 1024), deflate: true, externalAttrs: 0x81A4_0000, fakeUncompressedSize: nil),
        ])
        await #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try await extractor.extract(data: bombZip, format: .docx)
        }
    }

    // MARK: - 4. Dual-Track `AiAttachmentConversation` (DeepSeek Paid `.inFlight` Barrier vs Non-DeepSeek Offline)

    @Test("deepSeekCloudOcrPersistsInFlightBeforeNetworkConvergesUnknownWithoutRetryAndBlocksIncomplete")
    func deepSeekCloudOcrPersistsInFlightBeforeNetworkConvergesUnknownWithoutRetryAndBlocksIncomplete() async throws {
        let (base, sandbox, keyStore) = try makeTempSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let deepSeekProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        _ = try keyStore.save(apiKey: "sk-deepseek-test-ocr-key-1234", forProfileId: deepSeekProfile.id)

        let routeId = "ocr-barrier-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        let transport = makeStubTransport(keyStore: keyStore, routeId: routeId)
        let ocrClient = AiDocumentOcrClient(transport: transport)
        let attachmentVault = AiAttachmentVault(sandbox: sandbox, keyStore: keyStore)
        let imageVault = AiPrivateImageVault(sandbox: sandbox, keyStore: keyStore)
        let conversation = AiAttachmentConversation(
            sandbox: sandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: ocrClient
        )

        let pdfData = try makeTextPDF(pages: ["DeepSeek OCR Verification Document"])

        // Stage PDF -> strictly ZERO network calls!
        let staged = try await conversation.stageDocument(
            data: pdfData,
            displayName: "my-secret-private-roast-sheet.pdf",
            fileExtension: "pdf",
            profile: deepSeekProfile
        )
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).isEmpty)
        #expect(staged.ocrRecord?.status == .staged)
        #expect(staged.ocrRecord?.track == .deepSeekCloudOcr)

        // Cannot auto-send before OCR confirmation completes.
        await #expect(throws: AiFailure(kind: .ocrIncomplete)) {
            try await conversation.validateDraftsReadyForSend(for: deepSeekProfile)
        }

        // Register stub verifying `.inFlight` is ALREADY persisted on disk BEFORE HTTP completes
        // AND filename sent over wire is strictly generic `document.pdf` (never leaking user filename!).
        let recordsURL = await conversation.ocrRecordsFileURL
        let sawInFlightOnDiskDuringRequest = AtomicBox(false)
        let sentGenericFilename = AtomicBox(false)
        let leakedOriginalFilename = AtomicBox(false)

        AiStubURLProtocol.register(routeId: routeId) { req in
            if let diskData = try? Data(contentsOf: recordsURL),
               let map = try? JSONDecoder().decode([String: AiOcrRecord].self, from: diskData),
               map[staged.id]?.status == .inFlight {
                sawInFlightOnDiskDuringRequest.set(true)
            }
            let bodyStr = String(decoding: req.body, as: UTF8.self)
            if bodyStr.contains("filename=\"document.pdf\"") && bodyStr.contains("text_recognition") {
                sentGenericFilename.set(true)
            }
            if bodyStr.contains("my-secret-private-roast-sheet") {
                leakedOriginalFilename.set(true)
            }
            return .data(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"text":"[Page 1]\nCloud OCR Extracted Espresso Notes","pages":1,"incomplete":false}"#.utf8)
            )
        }

        let confirmed = try await conversation.confirmDeepSeekCloudOcr(
            attachmentId: staged.id,
            profile: deepSeekProfile
        )
        #expect(sawInFlightOnDiskDuringRequest.get() == true)
        #expect(sentGenericFilename.get() == true)
        #expect(leakedOriginalFilename.get() == false)
        #expect(confirmed.ocrRecord?.status == .ready)
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)

        // Resolved turn attachments decrypt the OCR text from AiAttachmentVault
        let resolved = try await conversation.resolveDraftsForTurn(for: deepSeekProfile)
        #expect(resolved.textBlocks.count == 1)
        #expect(resolved.textBlocks[0].kind == .ocrText)
        #expect(resolved.textBlocks[0].text.contains("Cloud OCR Extracted Espresso Notes"))

        // Incomplete response from cloud OCR marks `.incomplete` and blocks automatic send
        let routeIncomplete = "ocr-incomplete-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeIncomplete) }
        AiStubURLProtocol.register(routeId: routeIncomplete) { _ in
            .data(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"text":"Partial...","pages":3,"incomplete":true}"#.utf8)
            )
        }
        let convIncomplete = AiAttachmentConversation(
            sandbox: sandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: AiDocumentOcrClient(transport: makeStubTransport(keyStore: keyStore, routeId: routeIncomplete))
        )
        let doc2 = try await convIncomplete.stageDocument(
            data: pdfData,
            displayName: "partial.pdf",
            fileExtension: "pdf",
            profile: deepSeekProfile
        )
        await #expect(throws: AiFailure(kind: .ocrIncomplete)) {
            _ = try await convIncomplete.confirmDeepSeekCloudOcr(attachmentId: doc2.id, profile: deepSeekProfile)
        }
        #expect(await convIncomplete.ocrRecord(for: doc2.id)?.status == .incomplete)
        await #expect(throws: AiFailure(kind: .ocrIncomplete)) {
            try await convIncomplete.validateDraftsReadyForSend(for: deepSeekProfile)
        }

        // Network failure during paid OCR converges to `.unknown` with ZERO retries and refuses auto-replay
        let routeUnknown = "ocr-unknown-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeUnknown) }
        AiStubURLProtocol.register(routeId: routeUnknown) { _ in
            .error(.networkConnectionLost)
        }
        let convUnknown = AiAttachmentConversation(
            sandbox: sandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: AiDocumentOcrClient(transport: makeStubTransport(keyStore: keyStore, routeId: routeUnknown))
        )
        let doc3 = try await convUnknown.stageDocument(
            data: pdfData,
            displayName: "interrupted.pdf",
            fileExtension: "pdf",
            profile: deepSeekProfile
        )
        await #expect(throws: AiFailure(kind: .ocrUnknown)) {
            _ = try await convUnknown.confirmDeepSeekCloudOcr(attachmentId: doc3.id, profile: deepSeekProfile)
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeUnknown).count == 1) // strictly 0 retries!
        #expect(await convUnknown.ocrRecord(for: doc3.id)?.status == .unknown)

        // Calling confirm again on `.unknown` refuses to hit network again
        await #expect(throws: AiFailure(kind: .ocrUnknown)) {
            _ = try await convUnknown.confirmDeepSeekCloudOcr(attachmentId: doc3.id, profile: deepSeekProfile)
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeUnknown).count == 1)

        // Process restart recovery: persisted `.inFlight` record converges to `.unknown` on init (0 HTTP calls)
        let crashRecord = AiOcrRecord(
            attachmentId: "doc_crashed_inflight",
            profileId: deepSeekProfile.id,
            format: .pdf,
            track: .deepSeekCloudOcr,
            status: .inFlight
        )
        let rawCrash = try JSONEncoder().encode([crashRecord.attachmentId: crashRecord])
        try rawCrash.write(to: recordsURL)
        let restarted = AiAttachmentConversation(
            sandbox: sandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: ocrClient
        )
        #expect(await restarted.ocrRecord(for: crashRecord.attachmentId)?.status == .unknown)
    }

    @Test("nonDeepSeekOfflineTrackVisionGateDraftCapsAndUserFacingBannerSanitization")
    func nonDeepSeekOfflineTrackVisionGateDraftCapsAndUserFacingBannerSanitization() async throws {
        let (base, sandbox, keyStore) = try makeTempSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let claudeProfile = AiProviderProfile(
            id: "claude-main",
            name: "Claude",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        let deepSeekPro = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .v4Pro) // supportsVision == false!

        let attachmentVault = AiAttachmentVault(sandbox: sandbox, keyStore: keyStore)
        let imageVault = AiPrivateImageVault(sandbox: sandbox, keyStore: keyStore)
        let conversation = AiAttachmentConversation(
            sandbox: sandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: nil // Strictly zero network client!
        )

        // Vision gate: staging image on supportsVision == false fails immediately without fallback
        let sampleImg = try #require(encodeImageWithMetadata(try makeCGImage(width: 120, height: 120), type: .jpeg))
        await #expect(throws: AiFailure(kind: .visionUnsupported)) {
            _ = try await conversation.stageImage(data: sampleImg, displayName: "bean.jpg", profile: deepSeekPro)
        }

        // Non-DeepSeek (Claude) stages & extracts DOCX offline at 0 cost into encrypted AiAttachmentVault
        let docxData = try makeSyntheticDOCX(paragraphs: ["Claude 离线文档测试段落"])
        let stagedDocx = try await conversation.stageDocument(
            data: docxData,
            displayName: "recipe.docx",
            fileExtension: "docx",
            profile: claudeProfile,
            autoExtractOffline: true
        )
        #expect(stagedDocx.ocrRecord?.track == .localOffline)
        #expect(stagedDocx.ocrRecord?.status == .ready)
        let resolved = try await conversation.resolveDraftsForTurn(for: claudeProfile)
        #expect(resolved.textBlocks.count == 1)
        #expect(resolved.textBlocks[0].text.contains("Claude 离线文档测试段落"))

        // DeepSeek profile can also explicitly switch to free on-device offline extraction (0 network)
        let deepSeekLocal = AiProviderProfile(
            id: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            name: "DeepSeek Flash",
            protocolKind: .deepseekOfficial,
            baseURL: nil,
            modelId: AiDeepSeekModel.flash.rawValue,
            supportsVision: true,
            supportsReasoningEffort: true,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: true
        )
        let dsLocalConv = AiAttachmentConversation(
            sandbox: sandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: nil
        )
        let dsDocx = try await dsLocalConv.stageDocument(
            data: docxData,
            displayName: "ds-local.docx",
            fileExtension: "docx",
            profile: deepSeekLocal,
            autoExtractOffline: true
        )
        #expect(dsDocx.ocrRecord?.track == .localOffline)
        #expect(dsDocx.ocrRecord?.status == .ready)

        // Draft cap <= 3 attachments enforced
        _ = try await conversation.stageText(data: Data("Note 2".utf8), displayName: "n2.txt", fileExtension: "txt", profile: claudeProfile)
        _ = try await conversation.stageText(data: Data("Note 3".utf8), displayName: "n3.txt", fileExtension: "txt", profile: claudeProfile)
        await #expect(throws: AiFailure(kind: .attachmentInvalid)) {
            _ = try await conversation.stageText(data: Data("Note 4".utf8), displayName: "n4.txt", fileExtension: "txt", profile: claudeProfile)
        }

        // Verify ALL OCR banner strings expose zero internal enum strings (`IN_FLIGHT`, `UNKNOWN`, `READY`, `revision`)
        let forbiddenTokens = ["IN_FLIGHT", "UNKNOWN", "READY", "revision"]
        for track in AiDocumentExtractionMode.allCases {
            for status in [AiOcrStatus.staged, .inFlight, .ready, .incomplete, .unknown, .failed] {
                let rec = AiOcrRecord(
                    attachmentId: "doc_1",
                    profileId: claudeProfile.id,
                    format: .pdf,
                    track: track,
                    status: status,
                    pageCount: 2
                )
                for token in forbiddenTokens {
                    #expect(!rec.userFacingBannerZh.contains(token))
                    #expect(!rec.userFacingBannerEn.contains(token))
                }
            }
        }
    }
}
