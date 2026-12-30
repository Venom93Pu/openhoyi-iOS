import Foundation
import HoyiData
import HoyiProtocol

/// Deterministic output of transcribing a HOYI curve screenshot into a validated schema-3 document.
public struct AiScreenshotTranscriptionResult: Equatable, Sendable {
    public let document: CustomCurveDocument
    public let sourceAttachmentId: String

    public init(document: CustomCurveDocument, sourceAttachmentId: String) {
        self.document = document
        self.sourceAttachmentId = sourceAttachmentId
    }
}

/// Envelope guard for `propose_custom_curve` screenshot transcriptions delegating to
/// `HoyiData/DomainBridge/DomainCurveProposalValidator`.
///
/// Enforces:
/// - `<= 12 KiB` raw argument cap
/// - Raw JSON duplicate-key scanning (blocking disguised `"operation": "transcribe_screenshot"` envelopes)
/// - Trusted `sourceAttachmentId ∈ availableImageIds` verification
/// - Deterministic schema-3 mapping with dual-scale (`scaleConnected = false` & `true`) start-policy checks
public enum AiHoyiScreenshotProposal {
    public static let maxArgumentBytes = DomainCurveProposalValidator.maxArgumentBytes

    public static func assertNoDuplicateKeys(
        _ rawJSON: String,
        onlyForScreenshotOperation: Bool = true
    ) throws {
        guard rawJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        if try DomainCurveProposalValidator.hasDuplicateJSONKeys(
            rawJSON,
            onlyForScreenshotOperation: onlyForScreenshotOperation
        ) {
            throw DomainProposalValidationError.duplicateKey("Duplicate key in screenshot curve proposal")
        }
    }

    public static func isScreenshotOperation(_ rawJSON: String) -> Bool {
        guard let data = rawJSON.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any],
              let op = root["operation"] as? String else {
            return false
        }
        return op == DomainCustomCurveProposal.Operation.transcribeScreenshot.rawValue
    }

    public static func transcribe(
        rawJSON: String,
        availableImageIds: Set<String>
    ) throws -> AiScreenshotTranscriptionResult {
        try assertNoDuplicateKeys(rawJSON, onlyForScreenshotOperation: false)
        let (document, attachmentId) = try DomainCurveProposalValidator.transcribeScreenshot(
            rawJSON: rawJSON,
            availableImageIds: availableImageIds
        )
        return AiScreenshotTranscriptionResult(
            document: document,
            sourceAttachmentId: attachmentId
        )
    }
}
