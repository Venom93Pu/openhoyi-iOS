import CryptoKit
import Foundation

/// Shared attachment, image, text, document, and ZIP-bomb resource bounds.
public enum AiAttachmentPolicy {
    public static let maxAttachmentsPerTurn = AiChatPolicy.maxAttachmentsPerTurn // 3
    public static let maxTotalDraftBytes = AiChatPolicy.maxAttachmentBytesPerTurn // 20 MiB

    // Image pipeline bounds
    public static let maxSourceImageBytes = 20 * 1024 * 1024 // 20 MiB
    public static let maxSourceImagePixels: Int64 = 100_000_000 // 100 MP
    public static let maxOutputImageDimension = 3_200 // 3,200 px
    public static let maxOutputImagePixels = 6_000_000 // 6 MP
    public static let maxOutputImageBytes = 1 * 1024 * 1024 // 1 MiB

    // Text & document container bounds
    public static let maxTextBytes = 128 * 1024 // 128 KiB
    public static let maxDocumentBytes = 10 * 1024 * 1024 // 10 MiB
    public static let maxExtractedTextBytes = 1 * 1024 * 1024 // 1 MiB UTF-8

    // ZIP-bomb guard bounds (DOCX / PPTX)
    public static let maxZipEntries = 512
    public static let maxZipEntryNameBytes = 256
    public static let maxZipUncompressedBytes = 32 * 1024 * 1024 // 32 MiB
    public static let maxZipExpansionRatio = 200
    public static let minZipExpansionFloorBytes = 1 * 1024 * 1024 // 1 MiB

    // Display name sanitization bound
    public static let maxDisplayNameChars = 120

    public static func maxAllowedUncompressedZipBytes(sourceBytes: Int) -> Int {
        let ratioCap: Int
        let (product, overflow) = max(0, sourceBytes).multipliedReportingOverflow(by: maxZipExpansionRatio)
        if overflow {
            ratioCap = maxZipUncompressedBytes
        } else {
            ratioCap = max(minZipExpansionFloorBytes, product)
        }
        return min(maxZipUncompressedBytes, ratioCap)
    }
}

/// Kind of prepared attachment staged in the composer or encrypted vault.
public enum AiAttachmentKind: String, Codable, Equatable, Hashable, Sendable {
    case image = "image"
    case text = "text"
    case document = "document"
    case ocrText = "ocr_text"
}

/// Supported document container formats (legacy `.doc` / `.ppt` are explicitly rejected).
public enum AiAttachmentDocumentFormat: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case pdf = "pdf"
    case docx = "docx"
    case pptx = "pptx"

    public var mimeType: String {
        switch self {
        case .pdf:
            return "application/pdf"
        case .docx:
            return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case .pptx:
            return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
    }

    public static func from(fileExtension raw: String) -> AiAttachmentDocumentFormat? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        return AiAttachmentDocumentFormat(rawValue: cleaned)
    }
}

/// Lifecycle state of document text extraction (cloud OCR or offline local extraction).
public enum AiOcrStatus: String, Codable, Equatable, Hashable, Sendable {
    /// Staged encrypted on disk with zero network calls; awaiting paid confirmation or local extraction.
    case staged = "staged"
    /// Persisted to disk BEFORE opening a paid DeepSeek `/v1/tools/ocr` network request.
    case inFlight = "in_flight"
    /// Extracted text persisted encrypted into `AiAttachmentVault` and ready for prompt inclusion.
    case ready = "ready"
    /// Extraction reported truncation or partial content; blocks automatic send.
    case incomplete = "incomplete"
    /// Paid OCR request was interrupted, cancelled, timed out, or recovered after restart; NEVER auto-retried.
    case unknown = "unknown"
    /// Local pre-network or offline extraction failure.
    case failed = "failed"
}

/// Durable metadata record tracking document extraction state across process restarts.
/// Contains strictly zero document content, zero original filenames, and zero credentials.
public struct AiOcrRecord: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let attachmentId: String
    public let profileId: String
    public let format: AiAttachmentDocumentFormat
    public var track: AiDocumentExtractionMode
    public var status: AiOcrStatus
    public var extractedAttachmentId: String?
    public var pageCount: Int
    public var extractedTextBytes: Int
    public var updatedAtMs: Int64

    public init(
        attachmentId: String,
        profileId: String,
        format: AiAttachmentDocumentFormat,
        track: AiDocumentExtractionMode,
        status: AiOcrStatus,
        extractedAttachmentId: String? = nil,
        pageCount: Int = 0,
        extractedTextBytes: Int = 0,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) {
        self.attachmentId = attachmentId
        self.profileId = profileId
        self.format = format
        self.track = track
        self.status = status
        self.extractedAttachmentId = extractedAttachmentId
        self.pageCount = max(0, pageCount)
        self.extractedTextBytes = max(0, extractedTextBytes)
        self.updatedAtMs = max(0, updatedAtMs)
    }

    public var description: String {
        "AiOcrRecord(id=\(attachmentId), format=\(format.rawValue), track=\(track.rawValue), status=\(status.rawValue), pages=\(pageCount), textBytes=\(extractedTextBytes))"
    }

    /// Natural-language Chinese UI banner copy with zero internal enum jargon.
    public var userFacingBannerZh: String {
        switch (track, status) {
        case (.deepSeekCloudOcr, .staged):
            return "待确认文字提取 · 调用 DeepSeek OCR 按页计费"
        case (.deepSeekCloudOcr, .inFlight):
            return "正在提取文档文字，请稍候…"
        case (.deepSeekCloudOcr, .ready):
            return "已提取 \(max(1, pageCount)) 页文档文字"
        case (.deepSeekCloudOcr, .incomplete):
            return "文档文字提取不完整，未自动发送，请确认后重试"
        case (.deepSeekCloudOcr, .unknown):
            return "文档提取中断且结果未确认，为避免重复计费未自动重试"
        case (.deepSeekCloudOcr, .failed):
            return "文档文字提取未成功，请检查文件或改用本机离线提取"
        case (.localOffline, .staged):
            return "等待本机离线提取文字（免费）"
        case (.localOffline, .inFlight):
            return "本机离线提取中…"
        case (.localOffline, .ready):
            return "本机已提取 \(max(1, pageCount)) 页（免费离线）"
        case (.localOffline, .incomplete):
            return "本机离线提取不完整，未自动发送"
        case (.localOffline, .unknown):
            return "本机离线提取已中断，请重试"
        case (.localOffline, .failed):
            return "本机未能从该文档提取可用文字"
        }
    }

    /// Natural-language English UI banner copy with zero internal enum jargon.
    public var userFacingBannerEn: String {
        switch (track, status) {
        case (.deepSeekCloudOcr, .staged):
            return "Confirm paid text extraction via DeepSeek OCR"
        case (.deepSeekCloudOcr, .inFlight):
            return "Extracting document text…"
        case (.deepSeekCloudOcr, .ready):
            return "Extracted \(max(1, pageCount)) page(s) of document text"
        case (.deepSeekCloudOcr, .incomplete):
            return "Document text extraction was incomplete and not sent automatically"
        case (.deepSeekCloudOcr, .unknown):
            return "Document extraction was interrupted with an unconfirmed result and not retried automatically"
        case (.deepSeekCloudOcr, .failed):
            return "Document text extraction failed. Check the file or switch to local offline extraction"
        case (.localOffline, .staged):
            return "Ready for free on-device offline text extraction"
        case (.localOffline, .inFlight):
            return "Extracting text offline on device…"
        case (.localOffline, .ready):
            return "Extracted \(max(1, pageCount)) page(s) offline on device (free)"
        case (.localOffline, .incomplete):
            return "On-device extraction was incomplete and not sent automatically"
        case (.localOffline, .unknown):
            return "On-device extraction was interrupted. Please try again"
        case (.localOffline, .failed):
            return "Could not extract readable text from this document on device"
        }
    }
}

/// Prepared attachment metadata staged for a composer draft.
public struct AiPreparedAttachment: Codable, Equatable, Hashable, Identifiable, Sendable, CustomStringConvertible {
    public let id: String
    public let kind: AiAttachmentKind
    public let displayName: String
    public let mimeType: String
    public let byteCount: Int
    public let documentFormat: AiAttachmentDocumentFormat?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let sha256Hex: String
    public var ocrRecord: AiOcrRecord?

    public init(
        id: String,
        kind: AiAttachmentKind,
        displayName: String,
        mimeType: String,
        byteCount: Int,
        documentFormat: AiAttachmentDocumentFormat? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        sha256Hex: String,
        ocrRecord: AiOcrRecord? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = AiAttachmentDraftLimits.sanitizeDisplayName(displayName)
        self.mimeType = mimeType
        self.byteCount = max(0, byteCount)
        self.documentFormat = documentFormat
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.sha256Hex = sha256Hex
        self.ocrRecord = ocrRecord
    }

    public var isReadyForSend: Bool {
        switch kind {
        case .image, .text, .ocrText:
            return true
        case .document:
            return ocrRecord?.status == .ready && ocrRecord?.extractedAttachmentId != nil
        }
    }

    /// Redacted description: never prints user filenames or attachment bytes.
    public var description: String {
        "AiPreparedAttachment(id=\(id), kind=\(kind.rawValue), mime=\(mimeType), bytes=\(byteCount))"
    }
}

/// Draft-level attachment quota enforcement (`<= 3` items and `<= 20 MiB` total bytes).
public enum AiAttachmentDraftLimits {
    public static func validateAddition(
        existing: [AiPreparedAttachment],
        addingBytes: Int
    ) throws {
        guard addingBytes > 0,
              existing.count < AiAttachmentPolicy.maxAttachmentsPerTurn else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        let currentBytes = existing.reduce(0) { $0 + $1.byteCount }
        let (nextTotal, overflow) = currentBytes.addingReportingOverflow(addingBytes)
        guard !overflow, nextTotal <= AiAttachmentPolicy.maxTotalDraftBytes else {
            throw AiFailure(kind: .attachmentInvalid)
        }
    }

    public static func validateCollection(_ items: [AiPreparedAttachment]) throws {
        guard items.count <= AiAttachmentPolicy.maxAttachmentsPerTurn else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        var total = 0
        for item in items {
            let (next, overflow) = total.addingReportingOverflow(item.byteCount)
            guard !overflow, next <= AiAttachmentPolicy.maxTotalDraftBytes else {
                throw AiFailure(kind: .attachmentInvalid)
            }
            total = next
        }
    }

    public static func makeAttachmentId(prefix: String = "att") -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let cleanedPrefix = prefix.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        let safePrefix = cleanedPrefix.isEmpty ? "att" : String(cleanedPrefix.prefix(12))
        return "\(safePrefix)_\(hex)"
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sanitizeDisplayName(_ raw: String) -> String {
        let lastComponent = (raw as NSString).lastPathComponent
        let filteredScalars = lastComponent.unicodeScalars.filter { scalar in
            guard scalar.value >= 0x20, scalar.value != 0x7F else { return false }
            if (0x80...0x9F).contains(scalar.value) { return false }
            if AiAttachmentDocuments.isDisallowedBiDiScalar(scalar) { return false }
            return scalar != "/" && scalar != "\\"
        }
        let cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return "attachment"
        }
        if cleaned.count <= AiAttachmentPolicy.maxDisplayNameChars {
            return cleaned
        }
        return String(cleaned.prefix(AiAttachmentPolicy.maxDisplayNameChars))
    }
}
