import CoreGraphics
import Foundation
import PDFKit
import Vision

/// Result of offline on-device document text extraction (`LocalDocumentTextExtractor`).
/// Never silently truncates without flagging `.incomplete`.
public enum LocalDocumentExtractionOutcome: Equatable, Sendable {
    case ready(pages: Int, text: String)
    case incomplete(pages: Int, text: String)

    public var isIncomplete: Bool {
        if case .incomplete = self { return true }
        return false
    }

    public var pages: Int {
        switch self {
        case .ready(let pages, _), .incomplete(let pages, _):
            return pages
        }
    }

    public var text: String {
        switch self {
        case .ready(_, let text), .incomplete(_, let text):
            return text
        }
    }
}

/// Pure Apple-native, 100% offline, zero-cost document text extractor used for non-DeepSeek
/// providers (`openAICompatible`, `anthropicNative`, `geminiNative`) and explicit local-free mode.
///
/// Pipeline:
/// - First runs `AiAttachmentDocuments.validateDocumentContainer` (including streaming ZIP-bomb guard).
/// - **PDF**: extracts native text layer via `PDFKit.PDFDocument`; for sparse/scanned pages,
///   rasterizes within bounded pixel limits and runs on-device `Vision.VNRecognizeTextRequest`
///   (`zh-Hans` + `en-US`, `.accurate`, cooperative cancellation).
/// - **DOCX**: pure Swift `zlib` ZIP reader + XXE-safe `XMLParser` over `word/document.xml`.
/// - **PPTX**: pure Swift `zlib` ZIP reader + XXE-safe `XMLParser` over numerically sorted
///   `ppt/slides/slide*.xml`.
/// - Formats `[Page N]` / `[Slide N]` headers and enforces `<= 1 MiB` UTF-8 output cap,
///   explicitly returning `.incomplete` instead of silent truncation.
public actor LocalDocumentTextExtractor {
    public let maxOutputUTF8Bytes: Int
    public let maxPages: Int
    public let maxRasterDimension: Int
    public let maxRasterPixels: Int
    public let sparsePageCharThreshold: Int

    public init(
        maxOutputUTF8Bytes: Int = AiAttachmentPolicy.maxExtractedTextBytes,
        maxPages: Int = 200,
        maxRasterDimension: Int = 2_000,
        maxRasterPixels: Int = 4_000_000,
        sparsePageCharThreshold: Int = 12
    ) {
        self.maxOutputUTF8Bytes = max(1_024, min(AiAttachmentPolicy.maxExtractedTextBytes, maxOutputUTF8Bytes))
        self.maxPages = max(1, maxPages)
        self.maxRasterDimension = max(256, maxRasterDimension)
        self.maxRasterPixels = max(65_536, maxRasterPixels)
        self.sparsePageCharThreshold = max(1, sparsePageCharThreshold)
    }

    public func extract(
        data: Data,
        format: AiAttachmentDocumentFormat
    ) async throws -> LocalDocumentExtractionOutcome {
        try Task.checkCancellation()
        _ = try AiAttachmentDocuments.validateDocumentContainer(data, fileExtension: format.rawValue)

        switch format {
        case .pdf:
            return try extractPDF(data: data)
        case .docx:
            return try extractDOCX(data: data)
        case .pptx:
            return try extractPPTX(data: data)
        }
    }

    // MARK: - PDF (`PDFKit` + bounded `Vision` OCR fallback for scanned pages)

    private func extractPDF(data: Data) throws -> LocalDocumentExtractionOutcome {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let totalPages = document.pageCount
        let limitPages = min(totalPages, maxPages)
        var incomplete = totalPages > maxPages
        var sections: [String] = []
        var totalUTF8Bytes = 0
        var processedPages = 0

        for pageIndex in 0..<limitPages {
            try Task.checkCancellation()
            guard let page = document.page(at: pageIndex) else {
                incomplete = true
                continue
            }

            var pageText = Self.normalizeExtractedText(page.string ?? "")
            let nonWhitespaceCount = pageText.unicodeScalars.filter { !$0.properties.isWhitespace }.count

            if nonWhitespaceCount < sparsePageCharThreshold {
                if let raster = rasterizePDFPage(page) {
                    do {
                        let recognized = try Self.recognizeTextWithVision(cgImage: raster)
                        let normalizedOcr = Self.normalizeExtractedText(recognized)
                        if normalizedOcr.count > pageText.count {
                            pageText = normalizedOcr
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Preserve any native text layer while marking incomplete if scanned OCR failed.
                        if pageText.isEmpty {
                            incomplete = true
                        }
                    }
                }
            }

            processedPages += 1
            guard !pageText.isEmpty else { continue }

            let section = "[Page \(pageIndex + 1)]\n\(pageText)"
            let separatorBytes = sections.isEmpty ? 0 : 2 // "\n\n"
            let addedBytes = separatorBytes + section.utf8.count
            if totalUTF8Bytes + addedBytes > maxOutputUTF8Bytes {
                incomplete = true
                break
            }
            sections.append(section)
            totalUTF8Bytes += addedBytes
        }

        let combined = sections.joined(separator: "\n\n")
        if combined.isEmpty {
            return .incomplete(pages: processedPages, text: "")
        }
        return incomplete
            ? .incomplete(pages: processedPages, text: combined)
            : .ready(pages: processedPages, text: combined)
    }

    private func rasterizePDFPage(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        // Target ~2x points for sharp OCR, bounded by maxRasterDimension & maxRasterPixels.
        let desiredW = bounds.width * 2.0
        let desiredH = bounds.height * 2.0
        let dimScale = min(1.0, Double(maxRasterDimension) / Double(max(desiredW, desiredH)))
        let areaScale = min(1.0, sqrt(Double(maxRasterPixels) / Double(max(1.0, desiredW * desiredH))))
        let scaleFactor = 2.0 * min(dimScale, areaScale)

        let pixelWidth = max(1, Int(floor(bounds.width * scaleFactor)))
        let pixelHeight = max(1, Int(floor(bounds.height * scaleFactor)))
        guard pixelWidth <= maxRasterDimension,
              pixelHeight <= maxRasterDimension,
              pixelWidth * pixelHeight <= maxRasterPixels else {
            return nil
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.scaleBy(x: CGFloat(pixelWidth) / bounds.width, y: CGFloat(pixelHeight) / bounds.height)
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    private static func recognizeTextWithVision(cgImage: CGImage) throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()

        let observations = request.results ?? []
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    // MARK: - DOCX (`word/document.xml`)

    private func extractDOCX(data: Data) throws -> LocalDocumentExtractionOutcome {
        try Task.checkCancellation()
        let extracted = try AiSafeZipArchive.extractEntries(["word/document.xml"], from: data)
        guard let xmlData = extracted["word/document.xml"] else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let parser = OOXMLTextExtractor(kind: .docx)
        let pages = try parser.parsePages(from: xmlData)
        return assembleBoundedSections(
            pages: pages,
            headerPrefix: "Page"
        )
    }

    // MARK: - PPTX (`ppt/slides/slide*.xml` sorted numerically)

    private func extractPPTX(data: Data) throws -> LocalDocumentExtractionOutcome {
        try Task.checkCancellation()
        let inspected = try AiSafeZipArchive.inspectAndValidate(data)
        let slideEntries = inspected.entries
            .compactMap { entry -> (number: Int, name: String)? in
                guard let num = AiAttachmentDocuments.pptxSlideNumber(for: entry.name) else { return nil }
                return (num, entry.name)
            }
            .sorted { $0.number < $1.number }

        guard !slideEntries.isEmpty else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let limitedSlides = Array(slideEntries.prefix(maxPages))
        var incomplete = slideEntries.count > maxPages
        let extractedMap = try AiSafeZipArchive.extractEntries(
            limitedSlides.map(\.name),
            from: data
        )

        var sections: [String] = []
        var totalUTF8Bytes = 0
        var processedSlides = 0

        for slide in limitedSlides {
            try Task.checkCancellation()
            guard let xmlData = extractedMap[slide.name] else {
                incomplete = true
                continue
            }
            let parser = OOXMLTextExtractor(kind: .pptx)
            let slidePages = try parser.parsePages(from: xmlData)
            let slideText = Self.normalizeExtractedText(slidePages.joined(separator: "\n"))
            processedSlides += 1
            guard !slideText.isEmpty else { continue }

            let section = "[Slide \(slide.number)]\n\(slideText)"
            let separatorBytes = sections.isEmpty ? 0 : 2
            let addedBytes = separatorBytes + section.utf8.count
            if totalUTF8Bytes + addedBytes > maxOutputUTF8Bytes {
                incomplete = true
                break
            }
            sections.append(section)
            totalUTF8Bytes += addedBytes
        }

        let combined = sections.joined(separator: "\n\n")
        if combined.isEmpty {
            return .incomplete(pages: processedSlides, text: "")
        }
        return incomplete
            ? .incomplete(pages: processedSlides, text: combined)
            : .ready(pages: processedSlides, text: combined)
    }

    private func assembleBoundedSections(
        pages: [String],
        headerPrefix: String
    ) -> LocalDocumentExtractionOutcome {
        let limited = Array(pages.prefix(maxPages))
        var incomplete = pages.count > maxPages
        var sections: [String] = []
        var totalUTF8Bytes = 0
        var processed = 0

        for (index, rawPage) in limited.enumerated() {
            let cleaned = Self.normalizeExtractedText(rawPage)
            processed += 1
            guard !cleaned.isEmpty else { continue }

            let section = "[\(headerPrefix) \(index + 1)]\n\(cleaned)"
            let separatorBytes = sections.isEmpty ? 0 : 2
            let addedBytes = separatorBytes + section.utf8.count
            if totalUTF8Bytes + addedBytes > maxOutputUTF8Bytes {
                incomplete = true
                break
            }
            sections.append(section)
            totalUTF8Bytes += addedBytes
        }

        let combined = sections.joined(separator: "\n\n")
        if combined.isEmpty {
            return .incomplete(pages: max(1, processed), text: "")
        }
        return incomplete
            ? .incomplete(pages: processed, text: combined)
            : .ready(pages: processed, text: combined)
    }

    private static func normalizeExtractedText(_ raw: String) -> String {
        let normalizedNewlines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let filteredScalars = normalizedNewlines.unicodeScalars.filter { scalar in
            !AiAttachmentDocuments.isDisallowedTextControlScalar(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(filteredScalars))
        let lines = cleaned
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces) }

        var collapsed: [String] = []
        var previousBlank = false
        for line in lines {
            if line.isEmpty {
                if !previousBlank && !collapsed.isEmpty {
                    collapsed.append("")
                }
                previousBlank = true
            } else {
                collapsed.append(line)
                previousBlank = false
            }
        }
        while collapsed.last?.isEmpty == true {
            collapsed.removeLast()
        }
        return collapsed.joined(separator: "\n")
    }
}

// MARK: - XXE-Safe OOXML (`XMLParser`) Text Extractor

private final class OOXMLTextExtractor: NSObject, XMLParserDelegate {
    enum Kind {
        case docx
        case pptx
    }

    private let kind: Kind
    private var pages: [String] = []
    private var currentPageLines: [String] = []
    private var currentParagraph = ""
    private var inTextElement = false
    private var inTableRow = false
    private var currentRowCells: [String] = []
    private var currentCellParagraphs: [String] = []
    private var inTableCell = false
    private var parseFailed = false

    init(kind: Kind) {
        self.kind = kind
        super.init()
    }

    func parsePages(from xmlData: Data) throws -> [String] {
        let parser = XMLParser(data: xmlData)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false // Block XXE unconditionally
        parser.delegate = self

        let ok = parser.parse()
        guard ok, !parseFailed else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        flushParagraph()
        flushPage()
        return pages.isEmpty ? [""] : pages
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "t":
            inTextElement = true

        case "tab":
            currentParagraph.append("\t")

        case "cr":
            currentParagraph.append("\n")

        case "br":
            if kind == .docx {
                let breakType = attributeDict["type"] ?? attributeDict["w:type"]
                if breakType == "page" {
                    flushParagraph()
                    flushPage()
                    return
                }
            }
            currentParagraph.append("\n")

        case "lastRenderedPageBreak":
            if kind == .docx {
                flushParagraph()
                flushPage()
            }

        case "tr":
            inTableRow = true
            currentRowCells = []

        case "tc":
            inTableCell = true
            currentCellParagraphs = []

        case "p":
            currentParagraph = ""

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inTextElement else { return }
        currentParagraph.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "t":
            inTextElement = false

        case "p":
            flushParagraph()

        case "tc":
            if inTableCell {
                flushParagraph()
                let cellText = currentCellParagraphs.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                currentRowCells.append(cellText)
                currentCellParagraphs = []
                inTableCell = false
            }

        case "tr":
            if inTableRow {
                let nonEmpty = currentRowCells.contains(where: { !$0.isEmpty })
                if nonEmpty {
                    currentPageLines.append(currentRowCells.joined(separator: "\t"))
                }
                currentRowCells = []
                inTableRow = false
            }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        parseFailed = true
    }

    private func flushParagraph() {
        let trimmed = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
        currentParagraph = ""
        guard !trimmed.isEmpty else { return }
        if inTableCell {
            currentCellParagraphs.append(trimmed)
        } else {
            currentPageLines.append(trimmed)
        }
    }

    private func flushPage() {
        let joined = currentPageLines.joined(separator: "\n")
        currentPageLines = []
        if !joined.isEmpty {
            pages.append(joined)
        }
    }
}
