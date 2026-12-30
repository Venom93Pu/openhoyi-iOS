import Foundation

public struct AiDocumentOcrResult: Equatable, Sendable, CustomStringConvertible {
    public let text: String
    public let pages: Int
    public let isIncomplete: Bool

    public init(text: String, pages: Int, isIncomplete: Bool) {
        self.text = text
        self.pages = max(0, pages)
        self.isIncomplete = isIncomplete
    }

    public var description: String {
        "AiDocumentOcrResult(pages=\(pages), chars=\(text.count), incomplete=\(isIncomplete))"
    }
}

/// DeepSeek Official-only paid cloud OCR client targeting hardcoded
/// `https://api.deepseek.com/v1/tools/ocr` (`purpose=text_recognition`,
/// generic sanitized filename `document.<ext>`, `185s/195s` timeout, ZERO retries).
public struct AiDocumentOcrClient: Sendable {
    public static let purpose = "text_recognition"
    private static let allowedExtensions: Set<String> = ["pdf", "docx", "pptx"]

    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    public func recognizeDocument(
        data: Data,
        fileExtension: String,
        profileId: String = AiProviderPresetCatalog.builtInDeepSeekProfileId,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval = AiChatPolicy.ocrHardTimeoutSeconds,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws -> AiDocumentOcrResult {
        let normalizedExt = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.allowedExtensions.contains(normalizedExt),
              !data.isEmpty,
              data.count <= 10 * 1024 * 1024 else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let url = try AiEndpointPolicy.assertDeepSeekOfficialURL(
            AiEndpointPolicy.deepSeekOcrURL,
            expected: AiEndpointPolicy.deepSeekOcrURLString
        )

        let boundary = "OpenHoyiBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let genericFilename = "document.\(normalizedExt)"
        let body = AiMultipartFormBuilder.build(
            boundary: boundary,
            fields: [("purpose", Self.purpose)],
            fileFieldName: "file",
            fileName: genericFilename,
            mimeType: Self.mimeType(for: normalizedExt),
            fileData: data
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body

        // Paid OCR strictly executes ZERO retries to prevent duplicate billing.
        let responseData = try await transport.executeData(
            baseRequest: request,
            profileId: profileId,
            protocolKind: .deepseekOfficial,
            authStyle: .bearer,
            allowEmptyApiKey: false,
            expectedRevision: expectedRevision,
            timeoutSeconds: min(AiChatPolicy.ocrHardTimeoutSeconds, max(1, timeoutSeconds)),
            maxResponseBytes: AiChatPolicy.maxOcrResponseBytes,
            allowPreWriteRetry: false,
            sendPermit: sendPermit
        )

        return try Self.parseOcrResponse(responseData)
    }

    public static func parseOcrResponse(_ data: Data) throws -> AiDocumentOcrResult {
        guard data.count <= AiChatPolicy.maxOcrResponseBytes,
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }
        guard let text = root["text"] as? String else {
            throw AiFailure(kind: .protocol)
        }
        let pages = (root["pages"] as? NSNumber)?.intValue
            ?? (root["page_count"] as? NSNumber)?.intValue
            ?? (text.isEmpty ? 0 : 1)
        let incomplete = (root["incomplete"] as? Bool)
            ?? (root["truncated"] as? Bool)
            ?? false
        return AiDocumentOcrResult(text: text, pages: pages, isIncomplete: incomplete)
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "pdf":
            return "application/pdf"
        case "docx":
            return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "pptx":
            return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default:
            return "application/octet-stream"
        }
    }
}

/// Shared minimal multipart/form-data encoder for DeepSeek OCR and isolated `/files` upload clients.
internal enum AiMultipartFormBuilder {
    static func build(
        boundary: String,
        fields: [(String, String)],
        fileFieldName: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(fileName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
