import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Portable Plaintext AI Sync Schema (`schemaVersion = 1`)

/// Strictly non-sensitive provider profile record synced across devices.
/// Contains ZERO API keys and ZERO `credentialEpoch` values.
public struct PortableAiProviderProfileRecord: Codable, Equatable, Sendable {
    public let profile: AiProviderProfile
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(profile: AiProviderProfile, updatedAtMs: Int64, updatedByDeviceId: String) {
        self.profile = profile
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

/// Binary-free canonical protocol message synced across devices.
/// All inline image binaries (`AiInlineImagePayload.base64Data`) and raw PDF/Office files
/// are stripped; only text context, structured tool calls/results, and lightweight placeholders remain.
public struct PortableAiCanonicalMessage: Codable, Equatable, Sendable {
    public let role: AiCanonicalRole
    public let text: String
    public let strippedImageCount: Int
    public let reasoningContent: String?
    public let reasoningSignature: String?
    public let thoughtSignature: String?
    public let toolCalls: [AiToolCall]
    public let toolResults: [AiToolResult]

    public init(
        role: AiCanonicalRole,
        text: String,
        strippedImageCount: Int = 0,
        reasoningContent: String? = nil,
        reasoningSignature: String? = nil,
        thoughtSignature: String? = nil,
        toolCalls: [AiToolCall] = [],
        toolResults: [AiToolResult] = []
    ) {
        self.role = role
        self.text = text
        self.strippedImageCount = max(0, strippedImageCount)
        self.reasoningContent = reasoningContent
        self.reasoningSignature = reasoningSignature
        self.thoughtSignature = thoughtSignature
        self.toolCalls = toolCalls
        self.toolResults = toolResults
    }
}

/// Portable plaintext AI conversation slot (`(profileId, modelId)` or per-shot
/// `(profileId, modelId, shotScopeId)`), keeping canonical messages 100% binary-free while
/// preserving text history, tool records, structured curve/shot references, action proposal
/// payloads, and optional bounded JPEG attachment preview payloads (`syncedAttachmentPayloads`).
public struct PortableAiSessionRecord: Codable, Equatable, Sendable {
    public let slotKey: String
    public let profileId: String
    public let modelId: String
    public let shotScopeId: String?
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String
    public let summaryCheckpoint: String?
    public let compactedCount: Int
    public let messages: [PortableAiCanonicalMessage]
    public let transcript: [AiTranscriptMessage]
    public let syncedAttachmentPayloads: [String: String]

    private enum CodingKeys: String, CodingKey {
        case slotKey
        case profileId
        case modelId
        case shotScopeId
        case updatedAtMs
        case updatedByDeviceId
        case summaryCheckpoint
        case compactedCount
        case messages
        case transcript
        case syncedAttachmentPayloads
    }

    public init(
        profileId: String,
        modelId: String,
        shotScopeId: String? = nil,
        updatedAtMs: Int64,
        updatedByDeviceId: String,
        summaryCheckpoint: String? = nil,
        compactedCount: Int = 0,
        messages: [PortableAiCanonicalMessage] = [],
        transcript: [AiTranscriptMessage] = [],
        syncedAttachmentPayloads: [String: String] = [:]
    ) {
        self.slotKey = Self.makeSlotKey(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        self.profileId = profileId
        self.modelId = modelId
        self.shotScopeId = shotScopeId
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
        self.summaryCheckpoint = summaryCheckpoint
        self.compactedCount = max(0, compactedCount)
        self.messages = messages
        self.transcript = transcript
        self.syncedAttachmentPayloads = syncedAttachmentPayloads
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let profileId = try c.decode(String.self, forKey: .profileId)
        let modelId = try c.decode(String.self, forKey: .modelId)
        let shotScopeId = try c.decodeIfPresent(String.self, forKey: .shotScopeId)
        self.profileId = profileId
        self.modelId = modelId
        self.shotScopeId = shotScopeId
        self.slotKey = try c.decodeIfPresent(String.self, forKey: .slotKey)
            ?? Self.makeSlotKey(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        self.updatedAtMs = max(0, try c.decode(Int64.self, forKey: .updatedAtMs))
        self.updatedByDeviceId = try c.decode(String.self, forKey: .updatedByDeviceId)
        self.summaryCheckpoint = try c.decodeIfPresent(String.self, forKey: .summaryCheckpoint)
        self.compactedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .compactedCount) ?? 0)
        self.messages = try c.decodeIfPresent([PortableAiCanonicalMessage].self, forKey: .messages) ?? []
        self.transcript = try c.decodeIfPresent([AiTranscriptMessage].self, forKey: .transcript) ?? []
        self.syncedAttachmentPayloads = try c.decodeIfPresent([String: String].self, forKey: .syncedAttachmentPayloads) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(slotKey, forKey: .slotKey)
        try c.encode(profileId, forKey: .profileId)
        try c.encode(modelId, forKey: .modelId)
        try c.encodeIfPresent(shotScopeId, forKey: .shotScopeId)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
        try c.encode(updatedByDeviceId, forKey: .updatedByDeviceId)
        try c.encodeIfPresent(summaryCheckpoint, forKey: .summaryCheckpoint)
        try c.encode(compactedCount, forKey: .compactedCount)
        try c.encode(messages, forKey: .messages)
        try c.encode(transcript, forKey: .transcript)
        if !syncedAttachmentPayloads.isEmpty {
            try c.encode(syncedAttachmentPayloads, forKey: .syncedAttachmentPayloads)
        }
    }

    public static func makeSlotKey(
        profileId: String,
        modelId: String,
        shotScopeId: String? = nil
    ) -> String {
        if let shotScopeId {
            return "\(profileId)::\(modelId)::shot::\(shotScopeId)"
        }
        return "\(profileId)::\(modelId)"
    }
}

/// Per-device plaintext AI sync file (`devices/<deviceId>/ai_sessions.json`).
public struct PortableAiSyncDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let profiles: [PortableAiProviderProfileRecord]
    public let activeProfileId: String?
    public let activeProfileUpdatedAtMs: Int64
    public let shotReviewProfileId: String?
    public let shotReviewProfileUpdatedAtMs: Int64
    public let profileTombstones: [SyncTombstone]
    public let sessions: [PortableAiSessionRecord]
    public let sessionTombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        profiles: [PortableAiProviderProfileRecord] = [],
        activeProfileId: String? = nil,
        activeProfileUpdatedAtMs: Int64 = 0,
        shotReviewProfileId: String? = nil,
        shotReviewProfileUpdatedAtMs: Int64 = 0,
        profileTombstones: [SyncTombstone] = [],
        sessions: [PortableAiSessionRecord] = [],
        sessionTombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.profiles = profiles
        self.activeProfileId = activeProfileId
        self.activeProfileUpdatedAtMs = max(0, activeProfileUpdatedAtMs)
        self.shotReviewProfileId = shotReviewProfileId
        self.shotReviewProfileUpdatedAtMs = max(0, shotReviewProfileUpdatedAtMs)
        self.profileTombstones = profileTombstones
        self.sessions = sessions
        self.sessionTombstones = sessionTombstones
    }
}

public struct MergedPortableAiState: Equatable, Sendable {
    public let profiles: [String: PortableAiProviderProfileRecord]
    public let profileTombstones: [String: SyncTombstone]
    public let activeProfileId: String?
    public let activeProfileUpdatedAtMs: Int64
    public let shotReviewProfileId: String?
    public let shotReviewProfileUpdatedAtMs: Int64
    public let sessions: [String: PortableAiSessionRecord]
    public let sessionTombstones: [String: SyncTombstone]

    public init(
        profiles: [String: PortableAiProviderProfileRecord],
        profileTombstones: [String: SyncTombstone],
        activeProfileId: String?,
        activeProfileUpdatedAtMs: Int64,
        shotReviewProfileId: String?,
        shotReviewProfileUpdatedAtMs: Int64,
        sessions: [String: PortableAiSessionRecord],
        sessionTombstones: [String: SyncTombstone]
    ) {
        self.profiles = profiles
        self.profileTombstones = profileTombstones
        self.activeProfileId = activeProfileId
        self.activeProfileUpdatedAtMs = activeProfileUpdatedAtMs
        self.shotReviewProfileId = shotReviewProfileId
        self.shotReviewProfileUpdatedAtMs = shotReviewProfileUpdatedAtMs
        self.sessions = sessions
        self.sessionTombstones = sessionTombstones
    }
}

// MARK: - Portable AI Session Sync Codec & Re-Encrypting Bridge

/// Portable AI conversation & non-sensitive provider-profile sync codec implementing `CloudDriveAiSyncBridge`.
///
/// Security invariants:
/// - Decrypts ONLY locally readable `AiSessionStore` slots (both global `slot-*.v1` and per-shot `shot-*.v1`)
///   via this device's `AiKeyStore`.
/// - Keeps `PortableAiCanonicalMessage` 100% binary-free (`AiInlineImagePayload` stripped) and NEVER reads
///   `AiAttachmentVault` (raw PDF/DOCX/PPTX files never enter sync).
/// - Syncs viewable `AiTranscriptMessage.attachmentPreviews` as EXIF-stripped bounded JPEG previews
///   (`<= 220 KiB` export / `<= 260 KiB` import, verified `0xFF 0xD8 0xFF` header) under `syncedAttachmentPayloads`,
///   trimming oldest previews first if `ai_sessions.json` approaches `CloudDriveSyncSpec.maxJsonFileBytes`,
///   and materializing imported previews under `<sandbox>/ai/synced_previews/<id>.jpg` (`0o700`, backup-excluded).
/// - Scrubs accidental inline `data:image/...;base64,...`, `data:application/pdf;base64,...`,
///   and API key tokens as defense-in-depth.
/// - NEVER serializes API keys, `credentialEpoch`, or Keychain master keys.
/// - On import, re-encrypts merged sessions with the receiving device's OWN `AiKeyStore.loadOrCreateMasterKey`
///   and OWN per-profile `credentialEpoch` (plus shot AAD for per-shot sessions) through `AiSessionStore.save(...)`,
///   strictly preserving fail-closed semantics (never overwriting or deleting `.unreadable` local slots).
public actor PortableAiSessionSync: CloudDriveAiSyncBridge {
    public static let localStateFileName = "ai_sync_state_v1.json"
    public static let syncedPreviewsRelativeDirectory = "ai/synced_previews"
    public static let maxExportPreviewImageBytes = 220 * 1024
    public static let maxImportPreviewImageBytes = 260 * 1024

    private static let attachmentIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z"#)

    private struct LocalAiSyncState: Codable, Equatable, Sendable {
        struct TrackedSlot: Codable, Equatable, Sendable {
            let profileId: String
            let modelId: String
            let shotScopeId: String?
            var contentHash: String
            var updatedAtMs: Int64
            var updatedByDeviceId: String
        }

        struct TrackedProfile: Codable, Equatable, Sendable {
            var contentHash: String
            var updatedAtMs: Int64
            var updatedByDeviceId: String
        }

        var schemaVersion: Int = CloudDriveSyncSpec.schemaVersion
        var profiles: [String: TrackedProfile] = [:]
        var profileTombstones: [String: SyncTombstone] = [:]
        var activeProfileId: String?
        var activeProfileUpdatedAtMs: Int64 = 0
        var shotReviewProfileId: String?
        var shotReviewProfileUpdatedAtMs: Int64 = 0
        var slots: [String: TrackedSlot] = [:]
        var sessionTombstones: [String: SyncTombstone] = [:]
    }

    private static let inlineBinaryDataURIRegex = try! NSRegularExpression(
        pattern: #"data:(?:image|application/pdf|application/octet-stream)[^;\s"']*;base64,[A-Za-z0-9+/=\r\n]{24,}"#,
        options: [.caseInsensitive]
    )
    private static let apiKeyTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:sk-ant-[A-Za-z0-9_-]{12,}|sk-[A-Za-z0-9_-]{16,}|AIza[A-Za-z0-9_-]{20,})\b"#
    )
    private static let strippedImagePlaceholderMarker = "[附件占位："

    public let sandbox: StorageSandbox
    public let sessionStore: AiSessionStore
    public let profileStore: AiProviderProfileStore
    private let extraKnownSlotsProvider: @Sendable () async -> [(profileId: String, modelId: String)]
    private let previewImageDataProvider: (@Sendable (AiTranscriptAttachmentRef) async -> Data?)?

    private var localStateDirectoryURL: URL {
        sandbox.rootDirectory.appendingPathComponent(CloudDriveSyncSpec.localSyncStateDirectoryName, isDirectory: true)
    }

    private var localStateFileURL: URL {
        localStateDirectoryURL.appendingPathComponent(Self.localStateFileName)
    }

    private var syncedPreviewsDirectoryURL: URL {
        sandbox.aiDirectory
            .appendingPathComponent("synced_previews", isDirectory: true)
            .standardizedFileURL
    }

    public init(
        sandbox: StorageSandbox,
        sessionStore: AiSessionStore,
        profileStore: AiProviderProfileStore,
        extraKnownSlotsProvider: @escaping @Sendable () async -> [(profileId: String, modelId: String)] = { [] },
        previewImageDataProvider: (@Sendable (AiTranscriptAttachmentRef) async -> Data?)? = nil
    ) {
        self.sandbox = sandbox
        self.sessionStore = sessionStore
        self.profileStore = profileStore
        self.extraKnownSlotsProvider = extraKnownSlotsProvider
        self.previewImageDataProvider = previewImageDataProvider
    }

    /// Registers a global or per-shot slot so historical slots remain discoverable after model switches.
    public func registerKnownSlot(
        profileId: String,
        modelId: String,
        shotScopeId: String? = nil
    ) {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else { return }
        if let shotScopeId, !ExtractionSamplesProjection.isValidShotId(shotScopeId) { return }
        var state = loadLocalState()
        let key = PortableAiSessionRecord.makeSlotKey(
            profileId: profileId,
            modelId: modelId,
            shotScopeId: shotScopeId
        )
        if state.slots[key] == nil {
            state.slots[key] = LocalAiSyncState.TrackedSlot(
                profileId: profileId,
                modelId: modelId,
                shotScopeId: shotScopeId,
                contentHash: "",
                updatedAtMs: 0,
                updatedByDeviceId: ""
            )
            try? saveLocalState(state)
        }
    }

    // MARK: - CloudDriveAiSyncBridge

    public func exportLocalPortablePayload(deviceId: String, nowMs: Int64) async throws -> Data? {
        guard sandbox.mode == .live else {
            throw CloudDriveSyncError.mockSandboxForbidden
        }
        guard CloudDriveSyncSpec.isValidDeviceId(deviceId) else {
            throw CloudDriveSyncError.invalidDeviceId(deviceId)
        }

        var localState = loadLocalState()
        let snap = await profileStore.snapshot()

        // 1. Export non-sensitive provider profiles.
        var profileRecords: [PortableAiProviderProfileRecord] = []
        var activeProfileIds = Set<String>()
        let builtInDefault = AiProviderPresetCatalog.defaultDeepSeekProfile()
        for profile in snap.profiles {
            activeProfileIds.insert(profile.id)
            let hash = try Self.hashCodable(profile)
            if let existing = localState.profiles[profile.id], existing.contentHash == hash {
                profileRecords.append(PortableAiProviderProfileRecord(
                    profile: profile,
                    updatedAtMs: existing.updatedAtMs,
                    updatedByDeviceId: existing.updatedByDeviceId
                ))
            } else {
                // Fresh untouched built-in DeepSeek default starts at baseline ts=0 so any peer's
                // customization wins deterministically instead of being clobbered by a newer install.
                let isUntouchedDefault = localState.profiles[profile.id] == nil && profile == builtInDefault
                let stampedTs: Int64 = isUntouchedDefault ? 0 : nowMs
                localState.profiles[profile.id] = LocalAiSyncState.TrackedProfile(
                    contentHash: hash,
                    updatedAtMs: stampedTs,
                    updatedByDeviceId: deviceId
                )
                if let tomb = localState.profileTombstones[profile.id], stampedTs > tomb.deletedAtMs {
                    localState.profileTombstones.removeValue(forKey: profile.id)
                }
                profileRecords.append(PortableAiProviderProfileRecord(
                    profile: profile,
                    updatedAtMs: stampedTs,
                    updatedByDeviceId: deviceId
                ))
            }
        }
        for trackedId in Array(localState.profiles.keys) where !activeProfileIds.contains(trackedId) {
            if trackedId == AiProviderPresetCatalog.builtInDeepSeekProfileId { continue }
            localState.profiles.removeValue(forKey: trackedId)
            localState.profileTombstones[trackedId] = SyncTombstone(
                id: trackedId,
                deletedAtMs: nowMs,
                deletedByDeviceId: deviceId
            )
        }

        if localState.activeProfileId != snap.activeProfileId {
            let isUntouchedDefaultActive = localState.activeProfileId == nil
                && snap.activeProfileId == AiProviderPresetCatalog.builtInDeepSeekProfileId
            localState.activeProfileId = snap.activeProfileId
            localState.activeProfileUpdatedAtMs = isUntouchedDefaultActive ? 0 : nowMs
        }
        if localState.shotReviewProfileId != snap.shotReviewProfileId {
            localState.shotReviewProfileId = snap.shotReviewProfileId
            localState.shotReviewProfileUpdatedAtMs = nowMs
        }

        // 2. Discover candidate global and per-shot slots and export ONLY readable decrypted sessions.
        let candidates = await collectCandidateSlots(snapshot: snap, localState: localState)
        var sessionRecords: [PortableAiSessionRecord] = []

        for descriptor in candidates {
            let profileId = descriptor.profileId
            let modelId = descriptor.modelId
            let shotScopeId = descriptor.shotScopeId
            let slotKey = PortableAiSessionRecord.makeSlotKey(
                profileId: profileId,
                modelId: modelId,
                shotScopeId: shotScopeId
            )
            let loadResult: AiSessionLoadResult
            do {
                loadResult = try await sessionStore.load(
                    forProfileId: profileId,
                    modelId: modelId,
                    shotScopeId: shotScopeId
                )
            } catch {
                continue
            }

            switch loadResult {
            case .loaded(let plaintext):
                guard let session = try? AiChatSessionSnapshot.decode(from: plaintext) else {
                    continue
                }
                let attachmentPayloads = await resolveExportableAttachmentPayloads(for: session)
                let candidateRecord = Self.sanitizeSnapshotToPortable(
                    session,
                    shotScopeId: shotScopeId,
                    deviceId: deviceId,
                    updatedAtMs: max(session.updatedAtMs, nowMs),
                    syncedAttachmentPayloads: attachmentPayloads
                )
                let contentHash = try Self.portableContentHash(candidateRecord)
                if let existing = localState.slots[slotKey],
                   !existing.contentHash.isEmpty,
                   existing.contentHash == contentHash {
                    sessionRecords.append(PortableAiSessionRecord(
                        profileId: candidateRecord.profileId,
                        modelId: candidateRecord.modelId,
                        shotScopeId: candidateRecord.shotScopeId,
                        updatedAtMs: existing.updatedAtMs,
                        updatedByDeviceId: existing.updatedByDeviceId,
                        summaryCheckpoint: candidateRecord.summaryCheckpoint,
                        compactedCount: candidateRecord.compactedCount,
                        messages: candidateRecord.messages,
                        transcript: candidateRecord.transcript,
                        syncedAttachmentPayloads: candidateRecord.syncedAttachmentPayloads
                    ))
                } else {
                    let effectiveTs = max(session.updatedAtMs, nowMs)
                    localState.slots[slotKey] = LocalAiSyncState.TrackedSlot(
                        profileId: profileId,
                        modelId: modelId,
                        shotScopeId: shotScopeId,
                        contentHash: contentHash,
                        updatedAtMs: effectiveTs,
                        updatedByDeviceId: deviceId
                    )
                    if let tomb = localState.sessionTombstones[slotKey], effectiveTs > tomb.deletedAtMs {
                        localState.sessionTombstones.removeValue(forKey: slotKey)
                    }
                    sessionRecords.append(PortableAiSessionRecord(
                        profileId: candidateRecord.profileId,
                        modelId: candidateRecord.modelId,
                        shotScopeId: candidateRecord.shotScopeId,
                        updatedAtMs: effectiveTs,
                        updatedByDeviceId: deviceId,
                        summaryCheckpoint: candidateRecord.summaryCheckpoint,
                        compactedCount: candidateRecord.compactedCount,
                        messages: candidateRecord.messages,
                        transcript: candidateRecord.transcript,
                        syncedAttachmentPayloads: candidateRecord.syncedAttachmentPayloads
                    ))
                }

            case .empty:
                // Only emit a deletion tombstone if this device previously synced non-empty content for this slot.
                if let tracked = localState.slots[slotKey], !tracked.contentHash.isEmpty {
                    localState.slots.removeValue(forKey: slotKey)
                    localState.sessionTombstones[slotKey] = SyncTombstone(
                        id: slotKey,
                        deletedAtMs: nowMs,
                        deletedByDeviceId: deviceId
                    )
                }

            case .unreadable:
                // FAIL-CLOSED: never export, never tombstone, never overwrite unreadable local sessions.
                continue
            }
        }

        try saveLocalState(localState)

        let sortedProfiles = profileRecords.sorted { $0.profile.id < $1.profile.id }
        let sortedProfileTombstones = Array(localState.profileTombstones.values).sorted { $0.id < $1.id }
        let sortedSessionTombstones = Array(localState.sessionTombstones.values).sorted { $0.id < $1.id }
        var sortedSessions = sessionRecords.sorted { $0.slotKey < $1.slotKey }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        func encodeDoc(with sessions: [PortableAiSessionRecord]) throws -> Data {
            let doc = PortableAiSyncDocument(
                schemaVersion: CloudDriveSyncSpec.schemaVersion,
                deviceId: deviceId,
                updatedAtMs: nowMs,
                profiles: sortedProfiles,
                activeProfileId: localState.activeProfileId,
                activeProfileUpdatedAtMs: localState.activeProfileUpdatedAtMs,
                shotReviewProfileId: localState.shotReviewProfileId,
                shotReviewProfileUpdatedAtMs: localState.shotReviewProfileUpdatedAtMs,
                profileTombstones: sortedProfileTombstones,
                sessions: sessions,
                sessionTombstones: sortedSessionTombstones
            )
            return try encoder.encode(doc)
        }

        var encoded = try encodeDoc(with: sortedSessions)
        if encoded.count > CloudDriveSyncSpec.maxJsonFileBytes {
            sortedSessions = Self.trimOldestAttachmentPayloadsToFit(
                sessions: sortedSessions,
                maxBytes: CloudDriveSyncSpec.maxJsonFileBytes,
                encode: encodeDoc
            )
            encoded = try encodeDoc(with: sortedSessions)
        }
        return encoded
    }

    public func importMergedPortablePayloads(
        _ devicePayloads: [Data],
        localDeviceId: String,
        nowMs: Int64
    ) async throws -> CloudDriveAiSyncImportResult {
        guard sandbox.mode == .live else {
            throw CloudDriveSyncError.mockSandboxForbidden
        }
        try sandbox.prepareDirectories()

        var decodedDocs: [PortableAiSyncDocument] = []
        decodedDocs.reserveCapacity(devicePayloads.count)
        let decoder = JSONDecoder()
        for data in devicePayloads {
            guard data.count <= CloudDriveSyncSpec.maxJsonFileBytes else {
                throw CloudDriveSyncError.corruptedPayload("ai_sessions.json exceeds size limit")
            }
            let doc: PortableAiSyncDocument
            do {
                doc = try decoder.decode(PortableAiSyncDocument.self, from: data)
            } catch {
                throw CloudDriveSyncError.corruptedPayload("failed to decode ai_sessions.json")
            }
            guard doc.schemaVersion > 0 else {
                throw CloudDriveSyncError.corruptedPayload("invalid ai_sessions schemaVersion")
            }
            guard doc.schemaVersion <= CloudDriveSyncSpec.schemaVersion else {
                throw CloudDriveSyncError.unsupportedSchemaVersion(doc.schemaVersion)
            }
            decodedDocs.append(doc)
        }

        guard !decodedDocs.isEmpty else {
            return CloudDriveAiSyncImportResult()
        }

        let merged = Self.mergeDocuments(decodedDocs)
        var localState = loadLocalState()
        var localChangesApplied = false

        // 1. Apply merged non-sensitive provider profiles (never touches API keys!).
        let currentSnap = await profileStore.snapshot()
        let currentById = Dictionary(uniqueKeysWithValues: currentSnap.profiles.map { ($0.id, $0) })

        for (profileId, rec) in merged.profiles.sorted(by: { $0.key < $1.key }) {
            let incoming = rec.profile
            if currentById[profileId] != incoming {
                if (try? await profileStore.upsertProfile(incoming)) != nil {
                    localChangesApplied = true
                }
            }
            if let hash = try? Self.hashCodable(incoming) {
                localState.profiles[profileId] = LocalAiSyncState.TrackedProfile(
                    contentHash: hash,
                    updatedAtMs: rec.updatedAtMs,
                    updatedByDeviceId: rec.updatedByDeviceId
                )
            }
        }

        for (deletedProfileId, tomb) in merged.profileTombstones {
            guard deletedProfileId != AiProviderPresetCatalog.builtInDeepSeekProfileId else { continue }
            if currentById[deletedProfileId] != nil {
                if (try? await profileStore.deleteProfile(id: deletedProfileId)) != nil {
                    localChangesApplied = true
                }
            }
            localState.profiles.removeValue(forKey: deletedProfileId)
            localState.profileTombstones[deletedProfileId] = tomb
        }

        let updatedSnap = await profileStore.snapshot()
        if let activeId = merged.activeProfileId,
           merged.activeProfileUpdatedAtMs > localState.activeProfileUpdatedAtMs,
           updatedSnap.activeProfileId != activeId,
           updatedSnap.profiles.contains(where: { $0.id == activeId }) {
            if (try? await profileStore.setActiveProfile(id: activeId)) != nil {
                localChangesApplied = true
            }
            localState.activeProfileId = activeId
            localState.activeProfileUpdatedAtMs = merged.activeProfileUpdatedAtMs
        }
        if merged.shotReviewProfileUpdatedAtMs > localState.shotReviewProfileUpdatedAtMs,
           updatedSnap.shotReviewProfileId != merged.shotReviewProfileId {
            let targetReviewId = merged.shotReviewProfileId.flatMap { id in
                updatedSnap.profiles.contains(where: { $0.id == id }) ? id : nil
            }
            if (try? await profileStore.setShotReviewProfile(id: targetReviewId)) != nil {
                localChangesApplied = true
            }
            localState.shotReviewProfileId = targetReviewId
            localState.shotReviewProfileUpdatedAtMs = merged.shotReviewProfileUpdatedAtMs
        }

        // 2. Apply merged portable sessions (global + per-shot) by re-encrypting with THIS device's
        //    master key, credentialEpoch, and shot AAD.
        for (slotKey, record) in merged.sessions.sorted(by: { $0.key < $1.key }) {
            guard AiProviderProfile.isValidProfileId(record.profileId), !record.modelId.isEmpty else {
                continue
            }
            if let shotId = record.shotScopeId, !ExtractionSamplesProjection.isValidShotId(shotId) {
                continue
            }
            let targetHash = (try? Self.portableContentHash(record)) ?? ""

            let currentLoad = (try? await sessionStore.load(
                forProfileId: record.profileId,
                modelId: record.modelId,
                shotScopeId: record.shotScopeId
            )) ?? .empty
            switch currentLoad {
            case .unreadable:
                // FAIL-CLOSED: strictly never overwrite an unreadable local session!
                continue

            case .loaded(let existingPlaintext):
                if let existingSnap = try? AiChatSessionSnapshot.decode(from: existingPlaintext) {
                    let existingPayloads = await resolveExportableAttachmentPayloads(for: existingSnap)
                    let existingPortable = Self.sanitizeSnapshotToPortable(
                        existingSnap,
                        shotScopeId: record.shotScopeId,
                        deviceId: localDeviceId,
                        updatedAtMs: existingSnap.updatedAtMs,
                        syncedAttachmentPayloads: existingPayloads
                    )
                    let existingHash = (try? Self.portableContentHash(existingPortable)) ?? ""
                    if existingHash == targetHash {
                        localState.slots[slotKey] = LocalAiSyncState.TrackedSlot(
                            profileId: record.profileId,
                            modelId: record.modelId,
                            shotScopeId: record.shotScopeId,
                            contentHash: targetHash,
                            updatedAtMs: record.updatedAtMs,
                            updatedByDeviceId: record.updatedByDeviceId
                        )
                        continue
                    }
                }
                if try await writeReencryptedSession(record) {
                    localChangesApplied = true
                    localState.slots[slotKey] = LocalAiSyncState.TrackedSlot(
                        profileId: record.profileId,
                        modelId: record.modelId,
                        shotScopeId: record.shotScopeId,
                        contentHash: targetHash,
                        updatedAtMs: record.updatedAtMs,
                        updatedByDeviceId: record.updatedByDeviceId
                    )
                }

            case .empty:
                if try await writeReencryptedSession(record) {
                    localChangesApplied = true
                    localState.slots[slotKey] = LocalAiSyncState.TrackedSlot(
                        profileId: record.profileId,
                        modelId: record.modelId,
                        shotScopeId: record.shotScopeId,
                        contentHash: targetHash,
                        updatedAtMs: record.updatedAtMs,
                        updatedByDeviceId: record.updatedByDeviceId
                    )
                }
            }
        }

        // 3. Propagate session tombstones ONLY to readable local slots (fail-closed preserved).
        for (slotKey, tomb) in merged.sessionTombstones {
            localState.sessionTombstones[slotKey] = tomb
            guard let (profileId, modelId, shotScopeId) = Self.parseSlotKey(slotKey) else { continue }
            let loadResult = (try? await sessionStore.load(
                forProfileId: profileId,
                modelId: modelId,
                shotScopeId: shotScopeId
            )) ?? .empty
            if case .loaded = loadResult {
                if (try? await sessionStore.clearReadableSlot(
                    forProfileId: profileId,
                    modelId: modelId,
                    shotScopeId: shotScopeId
                )) != nil {
                    localChangesApplied = true
                }
            }
            localState.slots.removeValue(forKey: slotKey)
        }

        try saveLocalState(localState)

        return CloudDriveAiSyncImportResult(
            sessionsMerged: merged.sessions.count,
            profilesMerged: merged.profiles.count,
            localChangesApplied: localChangesApplied
        )
    }

    // MARK: - Pure Sanitization, Reconstruction & Merge Helpers

    /// Converts an encrypted `AiChatSessionSnapshot` into a portable plaintext record:
    /// - Drops ALL `AiInlineImagePayload` image binaries (`images = []`) and inserts lightweight placeholders.
    /// - Preserves viewable `attachmentPreviews` metadata (scrubbing `title` and clearing source-device
    ///   `vaultKey` / `relativeMediaPath`), attaching optional bounded JPEG preview payloads under
    ///   `syncedAttachmentPayloads`.
    /// - Scrubs any accidental inline base64 data URIs or API key strings.
    /// - Preserves full text context, reasoning summaries, tool calls/results, `curveCardIds`, and `actionCardPayloads`.
    public static func sanitizeSnapshotToPortable(
        _ snapshot: AiChatSessionSnapshot,
        shotScopeId: String? = nil,
        deviceId: String,
        updatedAtMs: Int64,
        syncedAttachmentPayloads: [String: String] = [:]
    ) -> PortableAiSessionRecord {
        let portableMessages: [PortableAiCanonicalMessage] = snapshot.protocolHistory.messages.map { msg in
            let strippedCount = msg.images.count
            var cleanText = scrubSensitiveAndBinaryInlineContent(msg.text)
            if strippedCount > 0 && !cleanText.contains(strippedImagePlaceholderMarker) {
                let placeholder = "\(strippedImagePlaceholderMarker)已省略 \(strippedCount) 张本地图片原图，仅同步文字上下文]"
                cleanText = cleanText.isEmpty ? placeholder : "\(cleanText)\n\(placeholder)"
            }
            let cleanTools = msg.toolCalls.map { call in
                AiToolCall(
                    id: call.id,
                    providerCallId: call.providerCallId,
                    name: call.name,
                    argumentsJSON: scrubSensitiveAndBinaryInlineContent(call.argumentsJSON),
                    thoughtSignature: call.thoughtSignature
                )
            }
            let cleanResults = msg.toolResults.map { res in
                AiToolResult(
                    toolCallId: res.toolCallId,
                    providerCallId: res.providerCallId,
                    name: res.name,
                    contentJSON: scrubSensitiveAndBinaryInlineContent(res.contentJSON),
                    isError: res.isError
                )
            }
            return PortableAiCanonicalMessage(
                role: msg.role,
                text: cleanText,
                strippedImageCount: strippedCount,
                reasoningContent: msg.reasoningContent.map(scrubSensitiveAndBinaryInlineContent),
                reasoningSignature: msg.reasoningSignature,
                thoughtSignature: msg.thoughtSignature,
                toolCalls: cleanTools,
                toolResults: cleanResults
            )
        }

        var referencedAttachmentIds = Set<String>()
        let portableTranscript: [AiTranscriptMessage] = snapshot.transcript.map { row in
            let sanitizedPreviews: [AiTranscriptAttachmentRef] = row.attachmentPreviews.compactMap { ref in
                guard isValidAttachmentId(ref.id) else { return nil }
                referencedAttachmentIds.insert(ref.id)
                return AiTranscriptAttachmentRef(
                    id: ref.id,
                    kind: ref.kind,
                    title: scrubSensitiveAndBinaryInlineContent(ref.title),
                    shotId: ref.shotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil },
                    vaultKey: nil,
                    relativeMediaPath: nil,
                    timelineCalibrated: ref.timelineCalibrated,
                    shotElapsedMs: ref.shotElapsedMs
                )
            }
            return AiTranscriptMessage(
                id: row.id,
                role: row.role,
                text: scrubSensitiveAndBinaryInlineContent(row.text),
                reasoningSummary: row.reasoningSummary.map(scrubSensitiveAndBinaryInlineContent),
                isPartial: row.isPartial,
                createdAtMs: row.createdAtMs,
                attachmentCount: row.attachmentCount,
                toolCallCount: row.toolCallCount,
                curveCardIds: row.curveCardIds,
                actionCardPayloads: row.actionCardPayloads.map(scrubSensitiveAndBinaryInlineContent),
                attachmentPreviews: sanitizedPreviews
            )
        }

        let filteredPayloads = syncedAttachmentPayloads.filter { key, value in
            referencedAttachmentIds.contains(key) && isValidAttachmentId(key) && !value.isEmpty
        }

        return PortableAiSessionRecord(
            profileId: snapshot.profileId,
            modelId: snapshot.modelId,
            shotScopeId: shotScopeId,
            updatedAtMs: max(snapshot.updatedAtMs, updatedAtMs),
            updatedByDeviceId: deviceId,
            summaryCheckpoint: snapshot.protocolHistory.summaryCheckpoint.map(scrubSensitiveAndBinaryInlineContent),
            compactedCount: snapshot.protocolHistory.compactedCount,
            messages: portableMessages,
            transcript: portableTranscript,
            syncedAttachmentPayloads: filteredPayloads
        )
    }

    /// Reconstructs a valid `AiChatSessionSnapshot` (with zero inline prompt binaries) ready for
    /// local encryption, remapping synced attachment preview refs to validated local paths under
    /// `ai/synced_previews/<id>.jpg` when materialized on the receiving device.
    public static func reconstructSessionSnapshot(
        from portable: PortableAiSessionRecord,
        materializedPreviewPaths: [String: String] = [:]
    ) throws -> AiChatSessionSnapshot {
        let canonicalMessages: [AiCanonicalMessage] = portable.messages.map { msg in
            AiCanonicalMessage(
                role: msg.role,
                text: scrubSensitiveAndBinaryInlineContent(msg.text),
                images: [], // Strictly zero binary image payloads imported
                reasoningContent: msg.reasoningContent.map(scrubSensitiveAndBinaryInlineContent),
                reasoningSignature: msg.reasoningSignature,
                thoughtSignature: msg.thoughtSignature,
                toolCalls: msg.toolCalls,
                toolResults: msg.toolResults
            )
        }
        let history = try AiProtocolHistory(
            messages: canonicalMessages,
            summaryCheckpoint: portable.summaryCheckpoint,
            lastReportedInputTokens: 0,
            lastReportedOutputTokens: 0,
            compactedCount: portable.compactedCount
        )
        let cleanTranscript: [AiTranscriptMessage] = portable.transcript.map { row in
            let importedPreviews: [AiTranscriptAttachmentRef] = row.attachmentPreviews.compactMap { ref in
                guard isValidAttachmentId(ref.id) else { return nil }
                return AiTranscriptAttachmentRef(
                    id: ref.id,
                    kind: ref.kind,
                    title: scrubSensitiveAndBinaryInlineContent(ref.title),
                    shotId: ref.shotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil },
                    vaultKey: nil,
                    relativeMediaPath: materializedPreviewPaths[ref.id],
                    timelineCalibrated: ref.timelineCalibrated,
                    shotElapsedMs: ref.shotElapsedMs
                )
            }
            return AiTranscriptMessage(
                id: row.id,
                role: row.role,
                text: scrubSensitiveAndBinaryInlineContent(row.text),
                reasoningSummary: row.reasoningSummary.map(scrubSensitiveAndBinaryInlineContent),
                isPartial: row.isPartial,
                createdAtMs: row.createdAtMs,
                attachmentCount: row.attachmentCount,
                toolCallCount: row.toolCallCount,
                curveCardIds: row.curveCardIds,
                actionCardPayloads: row.actionCardPayloads.map(scrubSensitiveAndBinaryInlineContent),
                attachmentPreviews: importedPreviews
            )
        }
        let snapshot = AiChatSessionSnapshot(
            profileId: portable.profileId,
            modelId: portable.modelId,
            protocolHistory: history,
            transcript: cleanTranscript,
            updatedAtMs: portable.updatedAtMs
        )
        try snapshot.validateTranscriptBounds()
        return snapshot
    }

    public static func isValidAttachmentId(_ id: String) -> Bool {
        guard !id.isEmpty,
              id != ".",
              id != "..",
              !id.contains("\n"),
              !id.contains("\r"),
              !id.contains("/"),
              !id.contains("\\") else {
            return false
        }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return attachmentIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func isValidJpegBytes(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        let start = data.startIndex
        return data[start] == 0xFF
            && data[data.index(after: start)] == 0xD8
            && data[data.index(start, offsetBy: 2)] == 0xFF
    }

    /// Returns the sandbox-scoped file URL `<sandbox>/ai/synced_previews/<id>.jpg` for a valid attachment ID.
    public static func syncedPreviewFileURL(
        forAttachmentId id: String,
        in sandbox: StorageSandbox
    ) -> URL? {
        guard isValidAttachmentId(id) else { return nil }
        return sandbox.aiDirectory
            .appendingPathComponent("synced_previews", isDirectory: true)
            .appendingPathComponent("\(id).jpg")
            .standardizedFileURL
    }

    /// Strips EXIF/XMP/IPTC/COM metadata segments (`APP1`, `APP13`, `COM`) from a valid JPEG
    /// byte stream in pure Foundation without re-encoding pixels.
    public static func stripJpegMetadata(_ data: Data) -> Data? {
        guard isValidJpegBytes(data) else { return nil }
        let bytes = [UInt8](data)
        var out = Data()
        out.reserveCapacity(bytes.count)
        out.append(0xFF)
        out.append(0xD8)

        var idx = 2
        while idx < bytes.count {
            guard bytes[idx] == 0xFF else {
                // Unexpected non-marker bytes before SOS: abort stripping and reject corrupt stream.
                return nil
            }
            while idx < bytes.count && bytes[idx] == 0xFF {
                idx += 1
            }
            guard idx < bytes.count else { break }
            let marker = bytes[idx]
            idx += 1

            // Start of Scan (0xDA) or End of Image (0xD9): append remainder verbatim.
            if marker == 0xDA || marker == 0xD9 {
                out.append(0xFF)
                out.append(marker)
                if idx < bytes.count {
                    out.append(contentsOf: bytes[idx...])
                }
                return out
            }

            // Standalone markers with no length field (TEM 0x01, RST0..RST7 0xD0..0xD7).
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                out.append(0xFF)
                out.append(marker)
                continue
            }

            guard idx + 1 < bytes.count else { return nil }
            let segLen = (Int(bytes[idx]) << 8) | Int(bytes[idx + 1])
            guard segLen >= 2, idx + segLen <= bytes.count else { return nil }

            // Drop APP1 (EXIF/GPS/XMP), APP13 (IPTC/Photoshop), and COM (comments).
            let shouldDrop = (marker == 0xE1) || (marker == 0xED) || (marker == 0xFE)
            if !shouldDrop {
                out.append(0xFF)
                out.append(marker)
                out.append(contentsOf: bytes[idx..<(idx + segLen)])
            }
            idx += segLen
        }
        return out
    }

    /// Deterministically merges portable AI sync documents from all devices (profiles + sessions + tombstones).
    public static func mergeDocuments(_ documents: [PortableAiSyncDocument]) -> MergedPortableAiState {
        let validProfileRecords = documents.flatMap(\.profiles).filter { rec in
            AiProviderProfile.isValidProfileId(rec.profile.id)
                && AiModelPolicy.isValidModelId(rec.profile.modelId, protocolKind: rec.profile.protocolKind)
        }
        let mergedProfiles = CloudDriveSyncMerge.mergeLWW(
            records: validProfileRecords,
            tombstones: documents.flatMap(\.profileTombstones).filter { $0.id != AiProviderPresetCatalog.builtInDeepSeekProfileId },
            id: { $0.profile.id },
            updatedAtMs: \.updatedAtMs,
            updatedByDeviceId: \.updatedByDeviceId,
            contentFingerprint: { (try? Self.hashCodable($0.profile)) ?? $0.profile.id }
        )

        let validSessions = documents.flatMap(\.sessions).filter { rec in
            guard AiProviderProfile.isValidProfileId(rec.profileId), !rec.modelId.isEmpty else {
                return false
            }
            if let shotId = rec.shotScopeId, !ExtractionSamplesProjection.isValidShotId(shotId) {
                return false
            }
            let expectedKey = PortableAiSessionRecord.makeSlotKey(
                profileId: rec.profileId,
                modelId: rec.modelId,
                shotScopeId: rec.shotScopeId
            )
            return rec.slotKey == expectedKey
        }
        let mergedSessions = CloudDriveSyncMerge.mergeLWW(
            records: validSessions,
            tombstones: documents.flatMap(\.sessionTombstones),
            id: \.slotKey,
            updatedAtMs: \.updatedAtMs,
            updatedByDeviceId: \.updatedByDeviceId,
            contentFingerprint: { (try? Self.portableContentHash($0)) ?? $0.slotKey }
        )

        let bestActive = documents
            .filter { $0.activeProfileId != nil && $0.activeProfileUpdatedAtMs > 0 }
            .sorted { lhs, rhs in
                if lhs.activeProfileUpdatedAtMs != rhs.activeProfileUpdatedAtMs {
                    return lhs.activeProfileUpdatedAtMs > rhs.activeProfileUpdatedAtMs
                }
                return rhs.deviceId.utf16.lexicographicallyPrecedes(lhs.deviceId.utf16)
            }
            .first

        let bestShotReview = documents
            .filter { $0.shotReviewProfileUpdatedAtMs > 0 }
            .sorted { lhs, rhs in
                if lhs.shotReviewProfileUpdatedAtMs != rhs.shotReviewProfileUpdatedAtMs {
                    return lhs.shotReviewProfileUpdatedAtMs > rhs.shotReviewProfileUpdatedAtMs
                }
                return rhs.deviceId.utf16.lexicographicallyPrecedes(lhs.deviceId.utf16)
            }
            .first

        return MergedPortableAiState(
            profiles: mergedProfiles.records,
            profileTombstones: mergedProfiles.tombstones,
            activeProfileId: bestActive?.activeProfileId,
            activeProfileUpdatedAtMs: bestActive?.activeProfileUpdatedAtMs ?? 0,
            shotReviewProfileId: bestShotReview?.shotReviewProfileId,
            shotReviewProfileUpdatedAtMs: bestShotReview?.shotReviewProfileUpdatedAtMs ?? 0,
            sessions: mergedSessions.records,
            sessionTombstones: mergedSessions.tombstones
        )
    }

    public static func scrubSensitiveAndBinaryInlineContent(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var text = raw
        let uriRange = NSRange(text.startIndex..<text.endIndex, in: text)
        text = inlineBinaryDataURIRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: uriRange,
            withTemplate: "[已省略二进制附件]"
        )
        let keyRange = NSRange(text.startIndex..<text.endIndex, in: text)
        text = apiKeyTokenRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: keyRange,
            withTemplate: "[REDACTED_KEY]"
        )
        return text
    }

    // MARK: - Internals

    private func resolveExportableAttachmentPayloads(
        for snapshot: AiChatSessionSnapshot
    ) async -> [String: String] {
        var payloads: [String: String] = [:]
        for row in snapshot.transcript {
            for ref in row.attachmentPreviews {
                guard Self.isValidAttachmentId(ref.id), payloads[ref.id] == nil else { continue }
                let rawBytes = await loadLocalPreviewJpegBytes(for: ref)
                guard let rawBytes,
                      Self.isValidJpegBytes(rawBytes) else {
                    continue
                }
                let cleaned = Self.stripJpegMetadata(rawBytes) ?? rawBytes
                guard Self.isValidJpegBytes(cleaned),
                      cleaned.count <= Self.maxExportPreviewImageBytes else {
                    continue
                }
                payloads[ref.id] = cleaned.base64EncodedString()
            }
        }
        return payloads
    }

    private func loadLocalPreviewJpegBytes(for ref: AiTranscriptAttachmentRef) async -> Data? {
        if let provider = previewImageDataProvider, let provided = await provider(ref) {
            return provided
        }
        // Check explicit sandbox-relative path first (if safe and inside sandbox root).
        if let rel = ref.relativeMediaPath,
           let candidateURL = safeSandboxFileURL(relativePath: rel),
           let data = readRegularJpegFile(at: candidateURL, maxBytes: Self.maxImportPreviewImageBytes) {
            return data
        }
        // Fallback: previously materialized `<sandbox>/ai/synced_previews/<id>.jpg`.
        if let syncedURL = Self.syncedPreviewFileURL(forAttachmentId: ref.id, in: sandbox),
           let data = readRegularJpegFile(at: syncedURL, maxBytes: Self.maxImportPreviewImageBytes) {
            return data
        }
        return nil
    }

    private func safeSandboxFileURL(relativePath: String) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("\\"),
              !trimmed.contains(".."),
              !trimmed.contains("\n"),
              !trimmed.contains("\r") else {
            return nil
        }
        let rootPath = sandbox.rootDirectory.standardizedFileURL.path
        let candidate = sandbox.rootDirectory.appendingPathComponent(trimmed).standardizedFileURL
        guard candidate.path.hasPrefix(rootPath + "/") else {
            return nil
        }
        return candidate
    }

    private func readRegularJpegFile(at url: URL, maxBytes: Int) -> Data? {
        var st = stat()
        guard lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) > 0,
              Int64(st.st_size) <= Int64(maxBytes),
              let data = try? DurableFileStore.readData(at: url),
              data.count <= maxBytes,
              Self.isValidJpegBytes(data) else {
            return nil
        }
        return data
    }

    private func materializeSyncedPreviews(
        for record: PortableAiSessionRecord
    ) -> [String: String] {
        var resolvedPaths: [String: String] = [:]
        var referencedIds = Set<String>()
        for row in record.transcript {
            for ref in row.attachmentPreviews where Self.isValidAttachmentId(ref.id) {
                referencedIds.insert(ref.id)
            }
        }
        guard !referencedIds.isEmpty else { return [:] }

        let dirReady = ensureSyncedPreviewsDirectory()
        for id in referencedIds.sorted() {
            let relativePath = "\(Self.syncedPreviewsRelativeDirectory)/\(id).jpg"
            guard let targetURL = Self.syncedPreviewFileURL(forAttachmentId: id, in: sandbox) else {
                continue
            }
            if let base64 = record.syncedAttachmentPayloads[id],
               dirReady,
               let decoded = Data(base64Encoded: base64),
               decoded.count <= Self.maxImportPreviewImageBytes,
               Self.isValidJpegBytes(decoded) {
                let cleaned = Self.stripJpegMetadata(decoded) ?? decoded
                if cleaned.count <= Self.maxImportPreviewImageBytes,
                   Self.isValidJpegBytes(cleaned) {
                    var fileSt = stat()
                    if lstat(targetURL.path, &fileSt) == 0, (fileSt.st_mode & S_IFMT) == S_IFLNK {
                        continue
                    }
                    if DurableFileStore.writeAtomicDurable(data: cleaned, to: targetURL) {
                        _ = chmod(targetURL.path, S_IRUSR | S_IWUSR)
                        var excluded = URLResourceValues()
                        excluded.isExcludedFromBackup = true
                        var mutableURL = targetURL
                        try? mutableURL.setResourceValues(excluded)
                        resolvedPaths[id] = relativePath
                        continue
                    }
                }
            }
            // If payload was omitted (e.g. budget trimmed) but this device already holds the preview, keep link.
            if readRegularJpegFile(at: targetURL, maxBytes: Self.maxImportPreviewImageBytes) != nil {
                resolvedPaths[id] = relativePath
            }
        }
        return resolvedPaths
    }

    private func ensureSyncedPreviewsDirectory() -> Bool {
        let dirURL = syncedPreviewsDirectoryURL
        var dirSt = stat()
        if lstat(dirURL.path, &dirSt) == 0 {
            if (dirSt.st_mode & S_IFMT) != S_IFDIR {
                return false
            }
            _ = chmod(dirURL.path, S_IRWXU)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var mutableURL = dirURL
            try? mutableURL.setResourceValues(excluded)
            return true
        }
        do {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(dirURL.path, S_IRWXU)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var mutableURL = dirURL
            try? mutableURL.setResourceValues(excluded)
            return true
        } catch {
            return false
        }
    }

    static func trimOldestAttachmentPayloadsToFit(
        sessions: [PortableAiSessionRecord],
        maxBytes: Int,
        encode: ([PortableAiSessionRecord]) throws -> Data
    ) -> [PortableAiSessionRecord] {
        struct Candidate {
            let sessionIndex: Int
            let attachmentId: String
            let createdAtMs: Int64
            let sessionUpdatedAtMs: Int64
            let slotKey: String
        }

        var candidates: [Candidate] = []
        for (idx, session) in sessions.enumerated() where !session.syncedAttachmentPayloads.isEmpty {
            var earliestByAttachmentId: [String: Int64] = [:]
            for row in session.transcript {
                for ref in row.attachmentPreviews where session.syncedAttachmentPayloads[ref.id] != nil {
                    if let existing = earliestByAttachmentId[ref.id] {
                        earliestByAttachmentId[ref.id] = min(existing, row.createdAtMs)
                    } else {
                        earliestByAttachmentId[ref.id] = row.createdAtMs
                    }
                }
            }
            for attId in session.syncedAttachmentPayloads.keys {
                candidates.append(Candidate(
                    sessionIndex: idx,
                    attachmentId: attId,
                    createdAtMs: earliestByAttachmentId[attId] ?? session.updatedAtMs,
                    sessionUpdatedAtMs: session.updatedAtMs,
                    slotKey: session.slotKey
                ))
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.createdAtMs != rhs.createdAtMs { return lhs.createdAtMs < rhs.createdAtMs }
            if lhs.sessionUpdatedAtMs != rhs.sessionUpdatedAtMs { return lhs.sessionUpdatedAtMs < rhs.sessionUpdatedAtMs }
            if lhs.slotKey != rhs.slotKey { return lhs.slotKey < rhs.slotKey }
            return lhs.attachmentId < rhs.attachmentId
        }

        var mutablePayloads = sessions.map(\.syncedAttachmentPayloads)
        var current = sessions
        for candidate in candidates {
            mutablePayloads[candidate.sessionIndex].removeValue(forKey: candidate.attachmentId)
            let s = current[candidate.sessionIndex]
            current[candidate.sessionIndex] = PortableAiSessionRecord(
                profileId: s.profileId,
                modelId: s.modelId,
                shotScopeId: s.shotScopeId,
                updatedAtMs: s.updatedAtMs,
                updatedByDeviceId: s.updatedByDeviceId,
                summaryCheckpoint: s.summaryCheckpoint,
                compactedCount: s.compactedCount,
                messages: s.messages,
                transcript: s.transcript,
                syncedAttachmentPayloads: mutablePayloads[candidate.sessionIndex]
            )
            if let encoded = try? encode(current), encoded.count <= maxBytes {
                return current
            }
        }
        return current
    }

    private func writeReencryptedSession(_ record: PortableAiSessionRecord) async throws -> Bool {
        let materializedPaths = materializeSyncedPreviews(for: record)
        let snapshot: AiChatSessionSnapshot
        let encoded: Data
        do {
            snapshot = try Self.reconstructSessionSnapshot(
                from: record,
                materializedPreviewPaths: materializedPaths
            )
            encoded = try snapshot.encodedData()
        } catch {
            return false
        }
        do {
            try await sessionStore.save(
                payload: encoded,
                forProfileId: record.profileId,
                modelId: record.modelId,
                shotScopeId: record.shotScopeId
            )
            return true
        } catch AiSessionStoreError.unreadableSessionMustBePreserved {
            // Preserve fail-closed guarantee strictly.
            return false
        } catch AiSessionStoreError.payloadTooLarge {
            return false
        }
    }

    private func collectCandidateSlots(
        snapshot: AiProviderProfilesSnapshot,
        localState: LocalAiSyncState
    ) async -> [AiSessionSlotDescriptor] {
        var seen = Set<String>()
        var result: [AiSessionSlotDescriptor] = []

        func add(_ profileId: String, _ modelId: String, _ shotScopeId: String?) {
            guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else { return }
            if let shotScopeId, !ExtractionSamplesProjection.isValidShotId(shotScopeId) { return }
            let key = PortableAiSessionRecord.makeSlotKey(
                profileId: profileId,
                modelId: modelId,
                shotScopeId: shotScopeId
            )
            if seen.insert(key).inserted {
                result.append(AiSessionSlotDescriptor(
                    profileId: profileId,
                    modelId: modelId,
                    shotScopeId: shotScopeId
                ))
            }
        }

        for profile in snapshot.profiles {
            add(profile.id, profile.modelId, nil)
            if profile.protocolKind == .deepseekOfficial {
                for dsModel in AiDeepSeekModel.allCases {
                    add(profile.id, dsModel.rawValue, nil)
                }
            }
        }
        for descriptor in await sessionStore.listKnownSlots() {
            add(descriptor.profileId, descriptor.modelId, descriptor.shotScopeId)
        }
        for slot in localState.slots.values {
            add(slot.profileId, slot.modelId, slot.shotScopeId)
        }
        for (pid, mid) in await extraKnownSlotsProvider() {
            add(pid, mid, nil)
        }
        return result
    }

    private static func parseSlotKey(_ slotKey: String) -> (profileId: String, modelId: String, shotScopeId: String?)? {
        let basePart: String
        let shotScopeId: String?
        if let shotRange = slotKey.range(of: "::shot::") {
            basePart = String(slotKey[..<shotRange.lowerBound])
            let rawShotId = String(slotKey[shotRange.upperBound...])
            guard ExtractionSamplesProjection.isValidShotId(rawShotId) else { return nil }
            shotScopeId = rawShotId
        } else {
            basePart = slotKey
            shotScopeId = nil
        }
        guard let range = basePart.range(of: "::") else { return nil }
        let profileId = String(basePart[..<range.lowerBound])
        let modelId = String(basePart[range.upperBound...])
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else { return nil }
        return (profileId, modelId, shotScopeId)
    }

    private static func portableContentHash(_ record: PortableAiSessionRecord) throws -> String {
        let normalized = PortableAiSessionRecord(
            profileId: record.profileId,
            modelId: record.modelId,
            shotScopeId: record.shotScopeId,
            updatedAtMs: 0,
            updatedByDeviceId: "",
            summaryCheckpoint: record.summaryCheckpoint,
            compactedCount: record.compactedCount,
            messages: record.messages,
            transcript: record.transcript,
            syncedAttachmentPayloads: record.syncedAttachmentPayloads
        )
        return try hashCodable(normalized)
    }

    private static func hashCodable<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return CloudDriveSyncSpec.sha256Hex(try encoder.encode(value))
    }

    private func loadLocalState() -> LocalAiSyncState {
        var st = stat()
        if lstat(localStateFileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            return LocalAiSyncState()
        }
        guard let data = try? DurableFileStore.readData(at: localStateFileURL),
              let decoded = try? JSONDecoder().decode(LocalAiSyncState.self, from: data) else {
            return LocalAiSyncState()
        }
        return decoded
    }

    private func saveLocalState(_ state: LocalAiSyncState) throws {
        var dirSt = stat()
        if lstat(localStateDirectoryURL.path, &dirSt) == 0 {
            if (dirSt.st_mode & S_IFMT) == S_IFLNK {
                throw CloudDriveSyncError.symlinkDetected(localStateDirectoryURL.lastPathComponent)
            }
        } else {
            try FileManager.default.createDirectory(
                at: localStateDirectoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(localStateDirectoryURL.path, S_IRWXU)
        }
        var fileSt = stat()
        if lstat(localStateFileURL.path, &fileSt) == 0, (fileSt.st_mode & S_IFMT) == S_IFLNK {
            throw CloudDriveSyncError.symlinkDetected(localStateFileURL.lastPathComponent)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        guard DurableFileStore.writeAtomicDurable(data: data, to: localStateFileURL) else {
            throw CloudDriveSyncError.ioError("failed to save local AI sync state")
        }
    }
}
