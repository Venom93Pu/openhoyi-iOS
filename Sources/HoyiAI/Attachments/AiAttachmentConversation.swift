import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Resolved prompt payload built from ready draft attachments for an outgoing multimodal turn.
public struct AiResolvedDraftAttachments: Equatable, Sendable {
    public let images: [AiInlineImagePayload]
    public let textBlocks: [(attachmentId: String, kind: AiAttachmentKind, text: String)]
    public let imageAttachmentIds: Set<String>

    public init(
        images: [AiInlineImagePayload],
        textBlocks: [(attachmentId: String, kind: AiAttachmentKind, text: String)],
        imageAttachmentIds: Set<String>
    ) {
        self.images = images
        self.textBlocks = textBlocks
        self.imageAttachmentIds = imageAttachmentIds
    }

    public static func == (lhs: AiResolvedDraftAttachments, rhs: AiResolvedDraftAttachments) -> Bool {
        guard lhs.images == rhs.images,
              lhs.imageAttachmentIds == rhs.imageAttachmentIds,
              lhs.textBlocks.count == rhs.textBlocks.count else {
            return false
        }
        for (l, r) in zip(lhs.textBlocks, rhs.textBlocks) {
            if l.attachmentId != r.attachmentId || l.kind != r.kind || l.text != r.text {
                return false
            }
        }
        return true
    }
}

/// Orchestrates composer draft attachments, vision gating, encrypted vault staging (0 network),
/// DeepSeek paid cloud OCR with durable `.inFlight`-before-network barrier (converging interrupts
/// and restarts to `.unknown` with zero automatic retries and blocking `.incomplete`), and
/// zero-cost offline `LocalDocumentTextExtractor` extraction for non-DeepSeek profiles or local mode.
public actor AiAttachmentConversation {
    public static let ocrRecordsFileName = "ocr_records_v1.json"

    public let ocrRecordsFileURL: URL
    private let attachmentsDirectory: URL
    private let attachmentVault: AiAttachmentVault
    private let imageVault: AiPrivateImageVault
    private let keyStore: AiKeyStore
    private let ocrClient: AiDocumentOcrClient?
    private let localExtractor: LocalDocumentTextExtractor
    private let diagnostics: AiDiagnosticRecorder
    private let nowMs: @Sendable () -> Int64

    private var drafts: [AiPreparedAttachment] = []
    private var ocrRecords: [String: AiOcrRecord] = [:]
    private var activeTasks: [String: Task<AiPreparedAttachment, Error>] = [:]
    private var activeGeneration: UInt64 = 1

    public init(
        sandbox: StorageSandbox,
        attachmentVault: AiAttachmentVault,
        imageVault: AiPrivateImageVault,
        keyStore: AiKeyStore,
        ocrClient: AiDocumentOcrClient? = nil,
        localExtractor: LocalDocumentTextExtractor = LocalDocumentTextExtractor(),
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.attachmentsDirectory = sandbox.aiDirectory
            .appendingPathComponent("attachments", isDirectory: true)
            .standardizedFileURL
        self.ocrRecordsFileURL = attachmentsDirectory
            .appendingPathComponent(Self.ocrRecordsFileName)
        self.attachmentVault = attachmentVault
        self.imageVault = imageVault
        self.keyStore = keyStore
        self.ocrClient = ocrClient
        self.localExtractor = localExtractor
        self.diagnostics = diagnostics
        self.nowMs = nowMs

        // Reconcile any persisted `.inFlight` paid OCR records from a prior crash/restart into `.unknown`.
        var loaded = Self.loadOcrRecordsSync(at: self.ocrRecordsFileURL)
        var mutated = false
        let ts = nowMs()
        for (id, var record) in loaded where record.status == .inFlight {
            record.status = .unknown
            record.updatedAtMs = ts
            loaded[id] = record
            mutated = true
        }
        self.ocrRecords = loaded
        if mutated {
            _ = try? Self.persistOcrRecordsSync(loaded, to: self.ocrRecordsFileURL, directory: self.attachmentsDirectory)
            diagnostics.record(.ocrUnknown, protocolKind: .deepseekOfficial)
        }
    }

    public func allDrafts() -> [AiPreparedAttachment] {
        drafts
    }

    public func ocrRecord(for attachmentId: String) -> AiOcrRecord? {
        ocrRecords[attachmentId]
    }

    public func allOcrRecords() -> [String: AiOcrRecord] {
        ocrRecords
    }

    // MARK: - Staging (Strictly 0 Network Calls)

    /// Stages a still image after vision-capability check, EXIF/GPS/IPTC/XMP strip, and `<= 1 MiB` JPEG transcode.
    /// Stores ciphertext in `AiPrivateImageVault` with 0 network calls.
    @discardableResult
    public func stageImage(
        data: Data,
        displayName: String,
        profile: AiProviderProfile
    ) async throws -> AiPreparedAttachment {
        guard AiModelPolicy.supportsVision(for: profile) else {
            throw AiFailure(kind: .visionUnsupported)
        }

        let processed = try AiAttachmentImages.processImage(data)
        try AiAttachmentDraftLimits.validateAddition(existing: drafts, addingBytes: processed.jpegData.count)

        let id = AiAttachmentDraftLimits.makeAttachmentId(prefix: "img")
        do {
            try await imageVault.store(id: id, imageData: processed.jpegData, profileId: profile.id)
        } catch {
            throw AiFailure(kind: .storage)
        }

        let attachment = AiPreparedAttachment(
            id: id,
            kind: .image,
            displayName: displayName,
            mimeType: processed.mimeType,
            byteCount: processed.jpegData.count,
            imageWidth: processed.width,
            imageHeight: processed.height,
            sha256Hex: processed.sha256Hex
        )
        drafts.append(attachment)
        return attachment
    }

    /// Stages a plain-text attachment (`<= 128 KiB`, strict UTF-8, zero BiDi/control chars) into `AiAttachmentVault`.
    @discardableResult
    public func stageText(
        data: Data,
        displayName: String,
        fileExtension: String? = nil,
        profile: AiProviderProfile
    ) async throws -> AiPreparedAttachment {
        let validated = try AiAttachmentDocuments.validateTextAttachment(data, fileExtension: fileExtension)
        try AiAttachmentDraftLimits.validateAddition(existing: drafts, addingBytes: validated.utf8Data.count)

        let id = AiAttachmentDraftLimits.makeAttachmentId(prefix: "txt")
        do {
            try await attachmentVault.store(id: id, data: validated.utf8Data, profileId: profile.id)
        } catch {
            throw AiFailure(kind: .storage)
        }

        let attachment = AiPreparedAttachment(
            id: id,
            kind: .text,
            displayName: displayName,
            mimeType: validated.mimeType,
            byteCount: validated.utf8Data.count,
            sha256Hex: validated.sha256Hex
        )
        drafts.append(attachment)
        return attachment
    }

    /// Validates container & ZIP-bomb safety and stages an encrypted PDF/DOCX/PPTX in `AiAttachmentVault`
    /// with **ZERO network calls**.
    ///
    /// - For `deepseekOfficial` + `.deepSeekCloudOcr`: leaves record in `.staged` awaiting explicit paid confirmation.
    /// - For non-DeepSeek profiles or `.localOffline`: caller may immediately run `extractDocumentLocally(attachmentId:profile:)`
    ///   (or pass `autoExtractOffline: true` to extract offline in the same call with 0 network requests).
    @discardableResult
    public func stageDocument(
        data: Data,
        displayName: String,
        fileExtension: String,
        profile: AiProviderProfile,
        autoExtractOffline: Bool = false
    ) async throws -> AiPreparedAttachment {
        let container = try AiAttachmentDocuments.validateDocumentContainer(data, fileExtension: fileExtension)
        try AiAttachmentDraftLimits.validateAddition(existing: drafts, addingBytes: data.count)

        let id = AiAttachmentDraftLimits.makeAttachmentId(prefix: "doc")
        do {
            try await attachmentVault.store(id: id, data: data, profileId: profile.id)
        } catch {
            throw AiFailure(kind: .storage)
        }

        let track = profile.effectiveDocumentExtractionMode
        let record = AiOcrRecord(
            attachmentId: id,
            profileId: profile.id,
            format: container.format,
            track: track,
            status: .staged,
            updatedAtMs: nowMs()
        )
        ocrRecords[id] = record
        try persistOcrRecords()

        let attachment = AiPreparedAttachment(
            id: id,
            kind: .document,
            displayName: displayName,
            mimeType: container.format.mimeType,
            byteCount: data.count,
            documentFormat: container.format,
            sha256Hex: container.sha256Hex,
            ocrRecord: record
        )
        drafts.append(attachment)

        if autoExtractOffline && track == .localOffline {
            return try await extractDocumentLocally(attachmentId: id, profile: profile)
        }
        return attachment
    }

    // MARK: - Track A: DeepSeek Paid Cloud OCR (`/v1/tools/ocr` with `.inFlight`-Before-Network Barrier)

    /// Executes paid DeepSeek `/v1/tools/ocr` AFTER explicit user confirmation.
    ///
    /// Hard invariants:
    /// 1. Permitted ONLY when `profile.protocolKind == .deepseekOfficial && profile.effectiveDocumentExtractionMode == .deepSeekCloudOcr`.
    /// 2. Refuses automatic replay when record is already `.inFlight` or `.unknown`.
    /// 3. Synchronously persists `AiOcrRecord.status = .inFlight` (`F_FULLFSYNC`) BEFORE invoking network.
    /// 4. Converges any cancellation, timeout, transport failure, or key/profile mutation to `.unknown` (0 retries).
    /// 5. Marks `.incomplete` (blocking automatic send) if provider flags incomplete/truncated or output `> 1 MiB`.
    @discardableResult
    public func confirmDeepSeekCloudOcr(
        attachmentId: String,
        profile: AiProviderProfile,
        expectedRevision: UInt64? = nil,
        sendPermit: @escaping @Sendable () -> Bool = { true }
    ) async throws -> AiPreparedAttachment {
        guard profile.protocolKind == .deepseekOfficial,
              profile.effectiveDocumentExtractionMode == .deepSeekCloudOcr,
              let ocrClient else {
            throw AiFailure(kind: .unsupported)
        }
        guard let draftIndex = drafts.firstIndex(where: { $0.id == attachmentId }),
              drafts[draftIndex].kind == .document,
              let format = drafts[draftIndex].documentFormat,
              var record = ocrRecords[attachmentId],
              record.profileId == profile.id else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        // Never auto-retry an in-flight or unconfirmed `.unknown` paid OCR attempt.
        if record.status == .inFlight || record.status == .unknown {
            throw AiFailure(kind: .ocrUnknown)
        }
        if record.status == .ready, let existing = drafts.first(where: { $0.id == attachmentId }) {
            return existing
        }

        let capturedRevision = expectedRevision ?? keyStore.revision
        guard keyStore.isCurrent(revision: capturedRevision), sendPermit() else {
            throw AiFailure(kind: .cancelled)
        }

        let rawDocumentData: Data
        do {
            guard let loaded = try await attachmentVault.load(id: attachmentId, profileId: profile.id) else {
                throw AiFailure(kind: .storage)
            }
            rawDocumentData = loaded
        } catch let failure as AiFailure {
            throw failure
        } catch {
            throw AiFailure(kind: .storage)
        }

        // BARRIER: Synchronously persist `.inFlight` to disk BEFORE opening any HTTP connection!
        record.track = .deepSeekCloudOcr
        record.status = .inFlight
        record.updatedAtMs = nowMs()
        ocrRecords[attachmentId] = record
        updateDraftOcrRecord(attachmentId: attachmentId, record: record)
        try persistOcrRecords()
        diagnostics.record(.ocrConfirmed, protocolKind: .deepseekOfficial, bytes: rawDocumentData.count)

        let capturedGeneration = activeGeneration
        let task = Task<AiPreparedAttachment, Error> {
            do {
                let result = try await ocrClient.recognizeDocument(
                    data: rawDocumentData,
                    fileExtension: format.rawValue,
                    profileId: profile.id,
                    expectedRevision: capturedRevision,
                    sendPermit: sendPermit
                )
                return try await self.completeDeepSeekCloudOcr(
                    attachmentId: attachmentId,
                    profileId: profile.id,
                    expectedRevision: capturedRevision,
                    expectedGeneration: capturedGeneration,
                    result: result
                )
            } catch {
                await self.convergeDeepSeekOcrToUnknown(
                    attachmentId: attachmentId,
                    expectedGeneration: capturedGeneration
                )
                if let failure = error as? AiFailure, failure.kind == .ocrIncomplete {
                    throw failure
                }
                throw AiFailure(kind: .ocrUnknown)
            }
        }
        activeTasks[attachmentId] = task
        defer { activeTasks.removeValue(forKey: attachmentId) }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func completeDeepSeekCloudOcr(
        attachmentId: String,
        profileId: String,
        expectedRevision: UInt64,
        expectedGeneration: UInt64,
        result: AiDocumentOcrResult
    ) async throws -> AiPreparedAttachment {
        guard activeGeneration == expectedGeneration,
              !Task.isCancelled,
              keyStore.isCurrent(revision: expectedRevision),
              var record = ocrRecords[attachmentId] else {
            await convergeDeepSeekOcrToUnknown(attachmentId: attachmentId, expectedGeneration: expectedGeneration)
            throw AiFailure(kind: .ocrUnknown)
        }

        let utf8Data = Data(result.text.utf8)
        let isOversized = utf8Data.count > AiAttachmentPolicy.maxExtractedTextBytes
        let trimmedEmpty = result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if result.isIncomplete || isOversized || trimmedEmpty {
            record.status = .incomplete
            record.pageCount = result.pages
            record.extractedTextBytes = min(utf8Data.count, AiAttachmentPolicy.maxExtractedTextBytes)
            record.extractedAttachmentId = nil
            record.updatedAtMs = nowMs()
            ocrRecords[attachmentId] = record
            updateDraftOcrRecord(attachmentId: attachmentId, record: record)
            try persistOcrRecords()
            throw AiFailure(kind: .ocrIncomplete)
        }

        let extractedId = "ocr_\(attachmentId)"
        do {
            try await attachmentVault.store(id: extractedId, data: utf8Data, profileId: profileId)
        } catch {
            record.status = .unknown
            record.updatedAtMs = nowMs()
            ocrRecords[attachmentId] = record
            updateDraftOcrRecord(attachmentId: attachmentId, record: record)
            try? persistOcrRecords()
            throw AiFailure(kind: .storage)
        }

        record.status = .ready
        record.extractedAttachmentId = extractedId
        record.pageCount = max(1, result.pages)
        record.extractedTextBytes = utf8Data.count
        record.updatedAtMs = nowMs()
        ocrRecords[attachmentId] = record
        updateDraftOcrRecord(attachmentId: attachmentId, record: record)
        try persistOcrRecords()
        diagnostics.record(.ocrCompleted, protocolKind: .deepseekOfficial, bytes: utf8Data.count)

        guard let updated = drafts.first(where: { $0.id == attachmentId }) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        return updated
    }

    private func convergeDeepSeekOcrToUnknown(
        attachmentId: String,
        expectedGeneration: UInt64
    ) async {
        guard var record = ocrRecords[attachmentId], record.status == .inFlight else {
            return
        }
        record.status = .unknown
        record.extractedAttachmentId = nil
        record.updatedAtMs = nowMs()
        ocrRecords[attachmentId] = record
        if activeGeneration == expectedGeneration {
            updateDraftOcrRecord(attachmentId: attachmentId, record: record)
        }
        _ = try? persistOcrRecords()
        diagnostics.record(.ocrUnknown, protocolKind: .deepseekOfficial)
    }

    // MARK: - Track B: Pure Apple-Native Offline Extraction (0 Network, 0 Fee)

    /// Extracts text locally via `LocalDocumentTextExtractor` (`PDFKit` + `Vision` + pure Swift ZIP/XML),
    /// encrypts the resulting `.ocrText` into `AiAttachmentVault`, and makes 0 network requests.
    /// Available for all non-DeepSeek providers AND when DeepSeek is switched to `.localOffline`.
    @discardableResult
    public func extractDocumentLocally(
        attachmentId: String,
        profile: AiProviderProfile
    ) async throws -> AiPreparedAttachment {
        guard let draftIndex = drafts.firstIndex(where: { $0.id == attachmentId }),
              drafts[draftIndex].kind == .document,
              let format = drafts[draftIndex].documentFormat,
              var record = ocrRecords[attachmentId],
              record.profileId == profile.id else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let rawDocumentData: Data
        do {
            guard let loaded = try await attachmentVault.load(id: attachmentId, profileId: profile.id) else {
                throw AiFailure(kind: .storage)
            }
            rawDocumentData = loaded
        } catch let failure as AiFailure {
            throw failure
        } catch {
            throw AiFailure(kind: .storage)
        }

        record.track = .localOffline
        record.status = .inFlight
        record.updatedAtMs = nowMs()
        ocrRecords[attachmentId] = record
        updateDraftOcrRecord(attachmentId: attachmentId, record: record)
        try persistOcrRecords()

        let capturedGeneration = activeGeneration
        let extractor = localExtractor
        let task = Task<AiPreparedAttachment, Error> {
            do {
                let outcome = try await extractor.extract(data: rawDocumentData, format: format)
                return try await self.completeLocalExtraction(
                    attachmentId: attachmentId,
                    profile: profile,
                    expectedGeneration: capturedGeneration,
                    outcome: outcome
                )
            } catch is CancellationError {
                await self.markLocalExtractionFailedOrUnknown(
                    attachmentId: attachmentId,
                    status: .unknown,
                    expectedGeneration: capturedGeneration
                )
                throw AiFailure(kind: .cancelled)
            } catch let failure as AiFailure {
                let nextStatus: AiOcrStatus = failure.kind == .ocrIncomplete ? .incomplete : .failed
                await self.markLocalExtractionFailedOrUnknown(
                    attachmentId: attachmentId,
                    status: nextStatus,
                    expectedGeneration: capturedGeneration
                )
                throw failure
            } catch {
                await self.markLocalExtractionFailedOrUnknown(
                    attachmentId: attachmentId,
                    status: .failed,
                    expectedGeneration: capturedGeneration
                )
                throw AiFailure(kind: .attachmentInvalid)
            }
        }
        activeTasks[attachmentId] = task
        defer { activeTasks.removeValue(forKey: attachmentId) }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func completeLocalExtraction(
        attachmentId: String,
        profile: AiProviderProfile,
        expectedGeneration: UInt64,
        outcome: LocalDocumentExtractionOutcome
    ) async throws -> AiPreparedAttachment {
        guard activeGeneration == expectedGeneration,
              !Task.isCancelled,
              var record = ocrRecords[attachmentId] else {
            throw AiFailure(kind: .cancelled)
        }

        let utf8Data = Data(outcome.text.utf8)
        if outcome.isIncomplete || utf8Data.isEmpty || utf8Data.count > AiAttachmentPolicy.maxExtractedTextBytes {
            record.track = .localOffline
            record.status = .incomplete
            record.pageCount = outcome.pages
            record.extractedTextBytes = utf8Data.count
            record.extractedAttachmentId = nil
            record.updatedAtMs = nowMs()
            ocrRecords[attachmentId] = record
            updateDraftOcrRecord(attachmentId: attachmentId, record: record)
            try persistOcrRecords()
            throw AiFailure(kind: .ocrIncomplete)
        }

        let extractedId = "ocr_\(attachmentId)"
        do {
            try await attachmentVault.store(id: extractedId, data: utf8Data, profileId: profile.id)
        } catch {
            throw AiFailure(kind: .storage)
        }

        record.track = .localOffline
        record.status = .ready
        record.extractedAttachmentId = extractedId
        record.pageCount = max(1, outcome.pages)
        record.extractedTextBytes = utf8Data.count
        record.updatedAtMs = nowMs()
        ocrRecords[attachmentId] = record
        updateDraftOcrRecord(attachmentId: attachmentId, record: record)
        try persistOcrRecords()
        diagnostics.record(.ocrCompleted, protocolKind: profile.protocolKind, bytes: utf8Data.count)

        guard let updated = drafts.first(where: { $0.id == attachmentId }) else {
            throw AiFailure(kind: .attachmentInvalid)
        }
        return updated
    }

    private func markLocalExtractionFailedOrUnknown(
        attachmentId: String,
        status: AiOcrStatus,
        expectedGeneration: UInt64
    ) async {
        guard var record = ocrRecords[attachmentId] else { return }
        if record.status == .incomplete && status == .incomplete {
            return
        }
        record.track = .localOffline
        record.status = status
        record.extractedAttachmentId = nil
        record.updatedAtMs = nowMs()
        ocrRecords[attachmentId] = record
        if activeGeneration == expectedGeneration {
            updateDraftOcrRecord(attachmentId: attachmentId, record: record)
        }
        _ = try? persistOcrRecords()
    }

    // MARK: - Send Readiness & Decrypted Turn Resolution

    /// Verifies all staged attachments are valid and ready for the active profile before sending.
    /// - Blocks image attachments whenever `profile.capabilities.supportsVision == false`.
    /// - Blocks unextracted, `.inFlight`, `.incomplete`, `.unknown`, or `.failed` documents.
    public func validateDraftsReadyForSend(for profile: AiProviderProfile) throws {
        try AiAttachmentDraftLimits.validateCollection(drafts)

        for draft in drafts {
            switch draft.kind {
            case .image:
                guard AiModelPolicy.supportsVision(for: profile) else {
                    throw AiFailure(kind: .visionUnsupported)
                }

            case .text, .ocrText:
                break

            case .document:
                guard let record = ocrRecords[draft.id] ?? draft.ocrRecord else {
                    throw AiFailure(kind: .ocrIncomplete)
                }
                switch record.status {
                case .ready:
                    guard record.extractedAttachmentId != nil else {
                        throw AiFailure(kind: .ocrIncomplete)
                    }
                case .unknown:
                    throw AiFailure(kind: .ocrUnknown)
                case .staged, .inFlight, .incomplete, .failed:
                    throw AiFailure(kind: .ocrIncomplete)
                }
            }
        }
    }

    /// Loads decrypted inline images and UTF-8 text/OCR blocks for a ready composer turn.
    public func resolveDraftsForTurn(for profile: AiProviderProfile) async throws -> AiResolvedDraftAttachments {
        try validateDraftsReadyForSend(for: profile)

        var images: [AiInlineImagePayload] = []
        var imageIds = Set<String>()
        var textBlocks: [(attachmentId: String, kind: AiAttachmentKind, text: String)] = []

        for draft in drafts {
            switch draft.kind {
            case .image:
                guard let jpegData = try? await imageVault.load(id: draft.id, profileId: profile.id) else {
                    throw AiFailure(kind: .storage)
                }
                images.append(
                    AiInlineImagePayload(
                        mimeType: draft.mimeType,
                        base64Data: jpegData.base64EncodedString()
                    )
                )
                imageIds.insert(draft.id)

            case .text, .ocrText:
                guard let bytes = try? await attachmentVault.load(id: draft.id, profileId: profile.id),
                      let text = String(data: bytes, encoding: .utf8) else {
                    throw AiFailure(kind: .storage)
                }
                textBlocks.append((attachmentId: draft.id, kind: draft.kind, text: text))

            case .document:
                guard let record = ocrRecords[draft.id],
                      record.status == .ready,
                      let extractedId = record.extractedAttachmentId,
                      let bytes = try? await attachmentVault.load(id: extractedId, profileId: profile.id),
                      let text = String(data: bytes, encoding: .utf8) else {
                    throw AiFailure(kind: .storage)
                }
                textBlocks.append((attachmentId: extractedId, kind: .ocrText, text: text))
            }
        }

        return AiResolvedDraftAttachments(
            images: images,
            textBlocks: textBlocks,
            imageAttachmentIds: imageIds
        )
    }

    // MARK: - Cancellation & Cleanup

    public func cancelAllActiveExtractions() async {
        activeGeneration &+= 1
        let running = activeTasks
        activeTasks.removeAll()
        for task in running.values {
            task.cancel()
        }
        var mutated = false
        let ts = nowMs()
        for (id, var record) in ocrRecords where record.status == .inFlight {
            record.status = .unknown
            record.updatedAtMs = ts
            ocrRecords[id] = record
            updateDraftOcrRecord(attachmentId: id, record: record)
            mutated = true
        }
        if mutated {
            _ = try? persistOcrRecords()
        }
    }

    public func removeDraft(id: String) async {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)

        guard let index = drafts.firstIndex(where: { $0.id == id }) else {
            return
        }
        let removed = drafts.remove(at: index)
        switch removed.kind {
        case .image:
            try? await imageVault.delete(id: removed.id)
        case .text, .ocrText:
            try? await attachmentVault.delete(id: removed.id)
        case .document:
            try? await attachmentVault.delete(id: removed.id)
            if let extractedId = ocrRecords[removed.id]?.extractedAttachmentId {
                try? await attachmentVault.delete(id: extractedId)
            }
            // Keep `.unknown` paid OCR audit record on disk if present; remove staged/local/ready cleanly.
            if ocrRecords[removed.id]?.status != .unknown {
                ocrRecords.removeValue(forKey: removed.id)
                _ = try? persistOcrRecords()
            }
        }
    }

    public func clearDrafts() async {
        await cancelAllActiveExtractions()
        let ids = drafts.map(\.id)
        for id in ids {
            await removeDraft(id: id)
        }
    }

    // MARK: - Durable OCR Record Store (`<root>/ai/attachments/ocr_records_v1.json`)

    private func updateDraftOcrRecord(attachmentId: String, record: AiOcrRecord) {
        guard let index = drafts.firstIndex(where: { $0.id == attachmentId }) else { return }
        drafts[index].ocrRecord = record
    }

    private func persistOcrRecords() throws {
        try Self.persistOcrRecordsSync(ocrRecords, to: ocrRecordsFileURL, directory: attachmentsDirectory)
    }

    private static func loadOcrRecordsSync(at url: URL) -> [String: AiOcrRecord] {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            return [:]
        }
        guard let data = try? DurableFileStore.readData(at: url),
              let decoded = try? JSONDecoder().decode([String: AiOcrRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func persistOcrRecordsSync(
        _ records: [String: AiOcrRecord],
        to url: URL,
        directory: URL
    ) throws {
        var dirStat = stat()
        if lstat(directory.path, &dirStat) == 0 {
            if (dirStat.st_mode & S_IFMT) == S_IFLNK {
                throw AiFailure(kind: .storage)
            }
            _ = chmod(directory.path, S_IRWXU)
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                _ = chmod(directory.path, S_IRWXU)
            } catch {
                throw AiFailure(kind: .storage)
            }
        }

        var fileStat = stat()
        if lstat(url.path, &fileStat) == 0, (fileStat.st_mode & S_IFMT) == S_IFLNK {
            throw AiFailure(kind: .storage)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(records)
        } catch {
            throw AiFailure(kind: .storage)
        }
        guard DurableFileStore.writeAtomicDurable(data: data, to: url) else {
            throw AiFailure(kind: .storage)
        }
    }
}
