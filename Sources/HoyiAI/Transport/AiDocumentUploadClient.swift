import Foundation

/// Isolated DeepSeek Official `/files` upload client (`purpose=rich_layout_recognition`,
/// `expires_after=86400`, `150s/255s`, ZERO retries).
///
/// Strictly NOT mounted in default chat attachment uploads; preserved as an isolated hardened client.
public struct AiDocumentUploadClient: Sendable {
    public static let purpose = "rich_layout_recognition"
    public static let retentionSeconds = AiChatPolicy.uploadRetentionSeconds
    private static let allowedExtensions: Set<String> = ["pdf", "docx", "pptx"]

    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    public func uploadDocument(
        data: Data,
        fileExtension: String,
        profileId: String = AiProviderPresetCatalog.builtInDeepSeekProfileId,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval = AiChatPolicy.uploadHardTimeoutSeconds,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws -> String {
        let normalizedExt = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.allowedExtensions.contains(normalizedExt),
              !data.isEmpty,
              data.count <= 10 * 1024 * 1024 else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let url = try AiEndpointPolicy.assertDeepSeekOfficialURL(
            AiEndpointPolicy.deepSeekFilesURL,
            expected: AiEndpointPolicy.deepSeekFilesURLString
        )

        let boundary = "OpenHoyiUploadBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let genericFilename = "document.\(normalizedExt)"
        let body = AiMultipartFormBuilder.build(
            boundary: boundary,
            fields: [
                ("purpose", Self.purpose),
                ("expires_after", String(Self.retentionSeconds)),
            ],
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

        let responseData = try await transport.executeData(
            baseRequest: request,
            profileId: profileId,
            protocolKind: .deepseekOfficial,
            authStyle: .bearer,
            allowEmptyApiKey: false,
            expectedRevision: expectedRevision,
            timeoutSeconds: min(AiChatPolicy.uploadHardTimeoutSeconds, max(1, timeoutSeconds)),
            maxResponseBytes: AiChatPolicy.maxResponseBytes,
            allowPreWriteRetry: false,
            sendPermit: sendPermit
        )

        guard let parsed = try? JSONSerialization.jsonObject(with: responseData, options: []),
              let root = parsed as? [String: Any],
              let fileId = root["id"] as? String,
              !fileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AiFailure(kind: .protocol)
        }
        return fileId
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
