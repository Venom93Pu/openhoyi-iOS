import Foundation
import PDFKit
#if canImport(zlib)
import zlib
#endif

/// Validated UTF-8 plain text attachment (`<= 128 KiB`, BOM-stripped, zero BiDi/control chars).
public struct AiValidatedTextAttachment: Equatable, Sendable, CustomStringConvertible {
    public let text: String
    public let utf8Data: Data
    public let mimeType: String
    public let sha256Hex: String

    public init(text: String, mimeType: String) {
        self.text = text
        self.utf8Data = Data(text.utf8)
        self.mimeType = mimeType
        self.sha256Hex = AiAttachmentDraftLimits.sha256Hex(self.utf8Data)
    }

    public var description: String {
        "AiValidatedTextAttachment(mime=\(mimeType), bytes=\(utf8Data.count))"
    }
}

/// Validated PDF / DOCX / PPTX container metadata (`<= 10 MiB`, ZIP-bomb checked, 0 network).
public struct AiValidatedDocumentContainer: Equatable, Sendable, CustomStringConvertible {
    public let format: AiAttachmentDocumentFormat
    public let byteCount: Int
    public let sha256Hex: String
    public let zipEntryCount: Int
    public let zipTotalUncompressedBytes: Int

    public init(
        format: AiAttachmentDocumentFormat,
        byteCount: Int,
        sha256Hex: String,
        zipEntryCount: Int = 0,
        zipTotalUncompressedBytes: Int = 0
    ) {
        self.format = format
        self.byteCount = byteCount
        self.sha256Hex = sha256Hex
        self.zipEntryCount = zipEntryCount
        self.zipTotalUncompressedBytes = zipTotalUncompressedBytes
    }

    public var description: String {
        "AiValidatedDocumentContainer(format=\(format.rawValue), bytes=\(byteCount), zipEntries=\(zipEntryCount))"
    }
}

/// Offline validators for text attachments (`<= 128 KiB`) and document containers
/// (PDF / DOCX / PPTX `<= 10 MiB`, rejecting legacy `.doc` / `.ppt` and forged ZIP bombs).
public enum AiAttachmentDocuments {
    public static let allowedTextExtensions: Set<String> = ["txt", "md", "markdown", "csv", "json"]
    public static let rejectedLegacyDocumentExtensions: Set<String> = ["doc", "ppt", "xls"]

    private static let slidePathRegex = try! NSRegularExpression(pattern: #"\Appt/slides/slide([1-9][0-9]*)\.xml\z"#)

    /// Returns `true` for Unicode bidirectional override/isolate/mark control scalars.
    public static func isDisallowedBiDiScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return v == 0x061C
            || v == 0x200E
            || v == 0x200F
            || (0x202A...0x202E).contains(v)
            || (0x2066...0x2069).contains(v)
    }

    /// Returns `true` for forbidden control/format scalars in plain text attachments.
    public static func isDisallowedTextControlScalar(_ scalar: UnicodeScalar) -> Bool {
        if isDisallowedBiDiScalar(scalar) {
            return true
        }
        let v = scalar.value
        if v == 0x09 || v == 0x0A || v == 0x0D { // \t, \n, \r permitted
            return false
        }
        if v < 0x20 || (0x7F...0x9F).contains(v) {
            return true
        }
        if v == 0x2028 || v == 0x2029 { // line/paragraph separators
            return true
        }
        return false
    }

    /// Validates plain-text attachments (`.txt`/`.md`/`.csv`/`.json`):
    /// `<= 128 KiB`, strict UTF-8, strips leading UTF-8 BOM, rejects control and BiDi override scalars.
    public static func validateTextAttachment(
        _ data: Data,
        fileExtension: String? = nil
    ) throws -> AiValidatedTextAttachment {
        let normalizedExt: String?
        if let fileExtension {
            let ext = fileExtension
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            guard allowedTextExtensions.contains(ext) else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            normalizedExt = ext
        } else {
            normalizedExt = nil
        }

        guard !data.isEmpty, data.count <= AiAttachmentPolicy.maxTextBytes else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        guard isStrictValidUTF8(data), var decoded = String(data: data, encoding: .utf8) else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        // Strip a single leading UTF-8 BOM if present.
        if decoded.unicodeScalars.first == "\u{FEFF}" {
            decoded.removeFirst()
        }

        guard !decoded.unicodeScalars.contains(where: isDisallowedTextControlScalar) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        guard !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let mime: String
        switch normalizedExt {
        case "md", "markdown":
            mime = "text/markdown"
        case "csv":
            mime = "text/csv"
        case "json":
            mime = "application/json"
        default:
            mime = "text/plain"
        }
        return AiValidatedTextAttachment(text: decoded, mimeType: mime)
    }

    /// Validates a PDF, DOCX, or PPTX container locally with ZERO network calls.
    /// Rejects legacy `.doc`/`.ppt`, oversize (`> 10 MiB`), invalid PDFs, path traversal,
    /// and both declared and streaming-inflated ZIP bombs.
    public static func validateDocumentContainer(
        _ data: Data,
        fileExtension: String
    ) throws -> AiValidatedDocumentContainer {
        let cleanedExt = fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()

        if rejectedLegacyDocumentExtensions.contains(cleanedExt) {
            throw AiFailure(kind: .attachmentInvalid)
        }
        guard let format = AiAttachmentDocumentFormat(rawValue: cleanedExt),
              !data.isEmpty,
              data.count <= AiAttachmentPolicy.maxDocumentBytes else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        switch format {
        case .pdf:
            try validatePDFContainer(data)
            return AiValidatedDocumentContainer(
                format: .pdf,
                byteCount: data.count,
                sha256Hex: AiAttachmentDraftLimits.sha256Hex(data)
            )

        case .docx, .pptx:
            let inspection = try AiSafeZipArchive.inspectAndValidate(data)
            if format == .docx {
                guard inspection.entriesByName["word/document.xml"] != nil else {
                    throw AiFailure(kind: .attachmentInvalid)
                }
            } else {
                let hasSlide = inspection.entries.contains { entry in
                    Self.pptxSlideNumber(for: entry.name) != nil
                }
                guard hasSlide else {
                    throw AiFailure(kind: .attachmentInvalid)
                }
            }
            return AiValidatedDocumentContainer(
                format: format,
                byteCount: data.count,
                sha256Hex: AiAttachmentDraftLimits.sha256Hex(data),
                zipEntryCount: inspection.entries.count,
                zipTotalUncompressedBytes: inspection.totalVerifiedUncompressedBytes
            )
        }
    }

    internal static func pptxSlideNumber(for entryName: String) -> Int? {
        let range = NSRange(entryName.startIndex..<entryName.endIndex, in: entryName)
        guard let match = slidePathRegex.firstMatch(in: entryName, options: [], range: range),
              let numRange = Range(match.range(at: 1), in: entryName) else {
            return nil
        }
        return Int(entryName[numRange])
    }

    private static func validatePDFContainer(_ data: Data) throws {
        let header = Array("%PDF-".utf8)
        guard data.count >= header.count + 8,
              Array(data.prefix(header.count)) == header else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        let eofMarker = Data("%%EOF".utf8)
        let tailWindowStart = max(0, data.count - 4_096)
        guard data.range(of: eofMarker, options: [.backwards], in: tailWindowStart..<data.count) != nil else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        guard let pdf = PDFDocument(data: data),
              !pdf.isLocked,
              pdf.pageCount >= 1 else {
            throw AiFailure(kind: .attachmentInvalid)
        }
    }

    private static func isStrictValidUTF8(_ data: Data) -> Bool {
        var iterator = data.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue:
                continue
            case .emptyInput:
                return true
            case .error:
                return false
            }
        }
    }
}

// MARK: - Pure Swift `zlib` ZIP Reader with Streaming Bomb Guard

internal struct AiSafeZipEntry: Sendable {
    let name: String
    let method: UInt16
    let crc32: UInt32
    let compressedSize: Int
    let uncompressedSize: Int
    let localHeaderOffset: Int
    let dataOffset: Int
}

internal struct AiSafeZipArchive: Sendable {
    let entries: [AiSafeZipEntry]
    let entriesByName: [String: AiSafeZipEntry]
    let totalVerifiedUncompressedBytes: Int

    private static let localHeaderSig: UInt32 = 0x0403_4B50
    private static let centralHeaderSig: UInt32 = 0x0201_4B50
    private static let eocdSig: UInt32 = 0x0605_4B50
    private static let methodStored: UInt16 = 0
    private static let methodDeflated: UInt16 = 8
    private static let encryptedFlagsMask: UInt16 = 0x0041
    private static let dataDescriptorFlag: UInt16 = 0x0008
    private static let unixTypeMask: UInt32 = 0xF000
    private static let unixSymlinkMode: UInt32 = 0xA000

    /// Parses the Central Directory, validates all security invariants (entry count `<= 512`,
    /// name `<= 256` without `../`/control chars, no symlinks/encryption/ZIP64/overlaps),
    /// AND streaming-verifies every entry's actual inflated byte count and CRC-32 against
    /// the bomb budget `min(32 MiB, max(1 MiB, sourceBytes * 200))`.
    static func inspectAndValidate(_ data: Data) throws -> AiSafeZipArchive {
        let archive = try parseStructure(data)
        let budget = AiAttachmentPolicy.maxAllowedUncompressedZipBytes(sourceBytes: data.count)

        var totalInflated = 0
        for entry in archive.entries {
            try Task.checkCancellation()
            let remaining = budget - totalInflated
            guard remaining >= 0 else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            let inflatedCount = try verifyDecompressEntry(
                entry,
                from: data,
                maxAllowedBytes: remaining,
                collectOutput: false
            ).byteCount
            totalInflated += inflatedCount
            guard totalInflated <= budget else {
                throw AiFailure(kind: .attachmentInvalid)
            }
        }

        return AiSafeZipArchive(
            entries: archive.entries,
            entriesByName: archive.entriesByName,
            totalVerifiedUncompressedBytes: totalInflated
        )
    }

    /// Extracts a single named entry's uncompressed bytes after running full ZIP-bomb validation.
    static func extractEntries(
        _ names: [String],
        from data: Data,
        maxEntryBytes: Int = AiAttachmentPolicy.maxZipUncompressedBytes
    ) throws -> [String: Data] {
        let validated = try inspectAndValidate(data)
        let budget = min(maxEntryBytes, AiAttachmentPolicy.maxAllowedUncompressedZipBytes(sourceBytes: data.count))
        var results: [String: Data] = [:]
        var cumulative = 0

        for name in names {
            try Task.checkCancellation()
            guard let entry = validated.entriesByName[name] else {
                continue
            }
            let remaining = budget - cumulative
            guard remaining >= 0 else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            let extracted = try verifyDecompressEntry(
                entry,
                from: data,
                maxAllowedBytes: remaining,
                collectOutput: true
            )
            cumulative += extracted.byteCount
            results[name] = extracted.data
        }
        return results
    }

    private static func parseStructure(_ data: Data) throws -> AiSafeZipArchive {
        guard data.count >= 22, data.count <= AiAttachmentPolicy.maxDocumentBytes else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        // Locate End of Central Directory record within last 65,557 bytes.
        let searchWindow = min(data.count, 65_557)
        let searchStart = data.count - searchWindow
        var eocdOffset: Int?
        var cursor = data.count - 22
        while cursor >= searchStart {
            if readU32(data, at: cursor) == eocdSig {
                let commentLen = Int(readU16(data, at: cursor + 20))
                if cursor + 22 + commentLen == data.count {
                    eocdOffset = cursor
                    break
                }
            }
            if cursor == searchStart { break }
            cursor -= 1
        }
        guard let eocdPos = eocdOffset else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let diskNumber = readU16(data, at: eocdPos + 4)
        let cdStartDisk = readU16(data, at: eocdPos + 6)
        let entriesOnDisk = readU16(data, at: eocdPos + 8)
        let totalEntries = readU16(data, at: eocdPos + 10)
        let cdSize32 = readU32(data, at: eocdPos + 12)
        let cdOffset32 = readU32(data, at: eocdPos + 16)

        guard diskNumber == 0,
              cdStartDisk == 0,
              entriesOnDisk == totalEntries,
              totalEntries != UInt16.max,
              cdSize32 != UInt32.max,
              cdOffset32 != UInt32.max else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        guard Int(totalEntries) <= AiAttachmentPolicy.maxZipEntries else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let cdOffset = Int(cdOffset32)
        let cdSize = Int(cdSize32)
        guard cdOffset >= 0, cdSize >= 0, cdOffset <= eocdPos, cdSize <= eocdPos - cdOffset else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let budget = AiAttachmentPolicy.maxAllowedUncompressedZipBytes(sourceBytes: data.count)
        let cdEnd = cdOffset + cdSize
        var cdCursor = cdOffset
        var entries: [AiSafeZipEntry] = []
        var entriesByName: [String: AiSafeZipEntry] = [:]
        var seenNames = Set<String>()
        var declaredUncompressedSum = 0

        for _ in 0..<Int(totalEntries) {
            guard cdCursor + 46 <= cdEnd,
                  readU32(data, at: cdCursor) == centralHeaderSig else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            let flags = readU16(data, at: cdCursor + 8)
            let method = readU16(data, at: cdCursor + 10)
            let crc = readU32(data, at: cdCursor + 16)
            let compSize32 = readU32(data, at: cdCursor + 20)
            let uncompSize32 = readU32(data, at: cdCursor + 24)
            let nameLen = Int(readU16(data, at: cdCursor + 28))
            let extraLen = Int(readU16(data, at: cdCursor + 30))
            let commentLen = Int(readU16(data, at: cdCursor + 32))
            let externalAttrs = readU32(data, at: cdCursor + 38)
            let localOffset32 = readU32(data, at: cdCursor + 42)

            guard nameLen > 0,
                  nameLen <= AiAttachmentPolicy.maxZipEntryNameBytes,
                  cdCursor + 46 + nameLen + extraLen + commentLen <= cdEnd else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            let nameStart = cdCursor + 46
            let nameData = data[nameStart..<(nameStart + nameLen)]
            cdCursor += 46 + nameLen + extraLen + commentLen

            // Reject Unix symlinks, encryption, ZIP64, and unknown compression methods.
            if ((externalAttrs >> 16) & unixTypeMask) == unixSymlinkMode {
                throw AiFailure(kind: .attachmentInvalid)
            }
            guard (flags & encryptedFlagsMask) == 0,
                  compSize32 != UInt32.max,
                  uncompSize32 != UInt32.max,
                  localOffset32 != UInt32.max,
                  method == methodStored || method == methodDeflated else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            guard let name = String(data: nameData, encoding: .utf8),
                  isSafeZipEntryName(name) else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            guard seenNames.insert(name).inserted else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            // Directory entries are validated for path safety and skipped.
            if name.hasSuffix("/") {
                continue
            }

            let compSize = Int(compSize32)
            let uncompSize = Int(uncompSize32)
            let (nextSum, overflow) = declaredUncompressedSum.addingReportingOverflow(uncompSize)
            guard !overflow, nextSum <= budget else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            declaredUncompressedSum = nextSum

            // Cross-check Local File Header
            let localOffset = Int(localOffset32)
            guard localOffset >= 0,
                  localOffset + 30 <= cdOffset,
                  readU32(data, at: localOffset) == localHeaderSig else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            let localFlags = readU16(data, at: localOffset + 6)
            let localMethod = readU16(data, at: localOffset + 8)
            let localCRC = readU32(data, at: localOffset + 14)
            let localCompSize = readU32(data, at: localOffset + 18)
            let localUncompSize = readU32(data, at: localOffset + 22)
            let localNameLen = Int(readU16(data, at: localOffset + 26))
            let localExtraLen = Int(readU16(data, at: localOffset + 28))

            guard (localFlags & encryptedFlagsMask) == 0,
                  localMethod == method,
                  localNameLen == nameLen,
                  localOffset + 30 + localNameLen + localExtraLen <= cdOffset else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            if (localFlags & dataDescriptorFlag) == 0 {
                guard localCRC == crc,
                      localCompSize == compSize32,
                      localUncompSize == uncompSize32 else {
                    throw AiFailure(kind: .attachmentInvalid)
                }
            }
            let localNameSlice = data[(localOffset + 30)..<(localOffset + 30 + localNameLen)]
            guard localNameSlice == nameData else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            let dataOffset = localOffset + 30 + localNameLen + localExtraLen
            guard dataOffset <= cdOffset, compSize <= cdOffset - dataOffset else {
                throw AiFailure(kind: .attachmentInvalid)
            }

            let entry = AiSafeZipEntry(
                name: name,
                method: method,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset,
                dataOffset: dataOffset
            )
            entries.append(entry)
            entriesByName[name] = entry
        }

        guard cdCursor == cdEnd else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        // Prevent overlapping local file regions (classic ZIP-bomb / parser-confusion trick).
        let sortedByOffset = entries.sorted { $0.localHeaderOffset < $1.localHeaderOffset }
        var previousEnd = 0
        for entry in sortedByOffset {
            guard entry.localHeaderOffset >= previousEnd else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            previousEnd = entry.dataOffset + entry.compressedSize
        }

        return AiSafeZipArchive(
            entries: entries,
            entriesByName: entriesByName,
            totalVerifiedUncompressedBytes: 0
        )
    }

    private static func isSafeZipEntryName(_ name: String) -> Bool {
        guard !name.isEmpty,
              name.utf8.count <= AiAttachmentPolicy.maxZipEntryNameBytes,
              !name.hasPrefix("/"),
              !name.contains("\\"),
              !name.contains(".."),
              !name.unicodeScalars.contains(where: { scalar in
                  scalar.value < 0x20
                      || (0x7F...0x9F).contains(scalar.value)
                      || AiAttachmentDocuments.isDisallowedBiDiScalar(scalar)
              }) else {
            return false
        }
        let segments = name.split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments where seg == ".." || seg == "." {
            return false
        }
        return true
    }

    private static func verifyDecompressEntry(
        _ entry: AiSafeZipEntry,
        from archiveData: Data,
        maxAllowedBytes: Int,
        collectOutput: Bool
    ) throws -> (byteCount: Int, data: Data) {
        let compressedSlice = archiveData[entry.dataOffset..<(entry.dataOffset + entry.compressedSize)]
        let limit = min(maxAllowedBytes, entry.uncompressedSize)

        if entry.method == methodStored {
            guard entry.compressedSize == entry.uncompressedSize,
                  entry.compressedSize <= maxAllowedBytes else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            let raw = Data(compressedSlice)
            guard computeCRC32(raw) == entry.crc32 else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            return (raw.count, collectOutput ? raw : Data())
        }

        #if canImport(zlib)
        var zstream = z_stream()
        let initCode = inflateInit2_(
            &zstream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initCode == Z_OK else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        defer { _ = inflateEnd(&zstream) }

        var output = Data()
        if collectOutput {
            output.reserveCapacity(min(entry.uncompressedSize, 65_536))
        }
        var outChunk = [UInt8](repeating: 0, count: 32_768)
        var runningCRC: uLong = crc32(0, nil, 0)
        var totalProduced = 0

        let rawInput = Data(compressedSlice)
        try rawInput.withUnsafeBytes { rawIn in
            if let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self), !rawIn.isEmpty {
                zstream.next_in = UnsafeMutablePointer(mutating: base)
                zstream.avail_in = uInt(rawIn.count)
            } else {
                zstream.next_in = nil
                zstream.avail_in = 0
            }

            var status: Int32 = Z_OK
            while status != Z_STREAM_END {
                let produced = outChunk.withUnsafeMutableBytes { rawOut -> Int in
                    zstream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    zstream.avail_out = uInt(rawOut.count)
                    status = inflate(&zstream, Z_NO_FLUSH)
                    return rawOut.count - Int(zstream.avail_out)
                }

                if produced > 0 {
                    totalProduced += produced
                    // Enforce strict streaming cap BEFORE buffering more bytes!
                    if totalProduced > maxAllowedBytes || totalProduced > limit {
                        throw AiFailure(kind: .attachmentInvalid)
                    }
                    runningCRC = outChunk.withUnsafeBytes { rawOut in
                        let ptr = rawOut.baseAddress!.assumingMemoryBound(to: Bytef.self)
                        return crc32(runningCRC, ptr, uInt(produced))
                    }
                    if collectOutput {
                        output.append(contentsOf: outChunk[0..<produced])
                    }
                }

                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK {
                    throw AiFailure(kind: .attachmentInvalid)
                }
                if produced == 0 && zstream.avail_in == 0 {
                    throw AiFailure(kind: .attachmentInvalid)
                }
            }
        }

        guard totalProduced == entry.uncompressedSize,
              UInt32(truncatingIfNeeded: runningCRC) == entry.crc32 else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        return (totalProduced, output)
        #else
        throw AiFailure(kind: .unsupported)
        #endif
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        #if canImport(zlib)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self), !raw.isEmpty else {
                return UInt32(truncatingIfNeeded: crc32(0, nil, 0))
            }
            return UInt32(truncatingIfNeeded: crc32(0, base, uInt(raw.count)))
        }
        #else
        return 0
        #endif
    }

    private static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }
}
