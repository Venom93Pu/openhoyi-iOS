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

/// Portable plaintext AI conversation slot (`(profileId, modelId)`), stripped of all binary media
/// and secret material, preserving text history, tool records, structured curve/shot references,
/// and action proposal payloads.
public struct PortableAiSessionRecord: Codable, Equatable, Sendable {
    public let slotKey: String
    public let profileId: String
    public let modelId: String
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String
    public let summaryCheckpoint: String?
    public let compactedCount: Int
    public let messages: [PortableAiCanonicalMessage]
    public let transcript: [AiTranscriptMessage]

    public init(
        profileId: String,
        modelId: String,
        updatedAtMs: Int64,
        updatedByDeviceId: String,
        summaryCheckpoint: String? = nil,
        compactedCount: Int = 0,
        messages: [PortableAiCanonicalMessage] = [],
        transcript: [AiTranscriptMessage] = []
    ) {
        self.slotKey = Self.makeSlotKey(profileId: profileId, modelId: modelId)
        self.profileId = profileId
        self.modelId = modelId
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
        self.summaryCheckpoint = summaryCheckpoint
        self.compactedCount = max(0, compactedCount)
        self.messages = messages
        self.transcript = transcript
    }

    public static func makeSlotKey(profileId: String, modelId: String) -> String {
        "\(profileId)::\(modelId)"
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
/// - Decrypts ONLY locally readable `AiSessionStore` slots via this device's `AiKeyStore`.
/// - Strips 100% of image binaries (`AiInlineImagePayload`) and NEVER reads `AiPrivateImageVault`
///   or `AiAttachmentVault` (raw PDF/DOCX/PPTX files never enter sync).
/// - Scrubs accidental inline `data:image/...;base64,...`, `data:application/pdf;base64,...`,
///   and API key tokens as defense-in-depth.
/// - NEVER serializes API keys, `credentialEpoch`, or Keychain master keys.
/// - On import, re-encrypts merged sessions with the receiving device's OWN `AiKeyStore.loadOrCreateMasterKey`
///   and OWN per-profile `credentialEpoch` through `AiSessionStore.save(...)`, strictly preserving
///   fail-closed semantics (never overwriting or deleting `.unreadable` local slots).
public actor PortableAiSessionSync: CloudDriveAiSyncBridge {
    public static let localStateFileName = "ai_sync_state_v1.json"

    private struct LocalAiSyncState: Codable, Equatable, Sendable {
        struct TrackedSlot: Codable, Equatable, Sendable {
            let profileId: String
            let modelId: String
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

    private var localStateDirectoryURL: URL {
        sandbox.rootDirectory.appendingPathComponent(CloudDriveSyncSpec.localSyncStateDirectoryName, isDirectory: true)
    }

    private var localStateFileURL: URL {
        localStateDirectoryURL.appendingPathComponent(Self.localStateFileName)
    }

    public init(
        sandbox: StorageSandbox,
        sessionStore: AiSessionStore,
        profileStore: AiProviderProfileStore,
        extraKnownSlotsProvider: @escaping @Sendable () async -> [(profileId: String, modelId: String)] = { [] }
    ) {
        self.sandbox = sandbox
        self.sessionStore = sessionStore
        self.profileStore = profileStore
        self.extraKnownSlotsProvider = extraKnownSlotsProvider
    }

    /// Registers a `(profileId, modelId)` slot so historical slots remain discoverable after model switches.
    public func registerKnownSlot(profileId: String, modelId: String) {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else { return }
        var state = loadLocalState()
        let key = PortableAiSessionRecord.makeSlotKey(profileId: profileId, modelId: modelId)
        if state.slots[key] == nil {
            state.slots[key] = LocalAiSyncState.TrackedSlot(
                profileId: profileId,
                modelId: modelId,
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

        // 2. Discover candidate `(profileId, modelId)` slots and export ONLY readable decrypted sessions.
        let candidates = await collectCandidateSlots(snapshot: snap, localState: localState)
        var sessionRecords: [PortableAiSessionRecord] = []

        for (profileId, modelId) in candidates {
            let slotKey = PortableAiSessionRecord.makeSlotKey(profileId: profileId, modelId: modelId)
            let loadResult: AiSessionLoadResult
            do {
                loadResult = try await sessionStore.load(forProfileId: profileId, modelId: modelId)
            } catch {
                continue
            }

            switch loadResult {
            case .loaded(let plaintext):
                guard let session = try? AiChatSessionSnapshot.decode(from: plaintext) else {
                    continue
                }
                let candidateRecord = Self.sanitizeSnapshotToPortable(
                    session,
                    deviceId: deviceId,
                    updatedAtMs: max(session.updatedAtMs, nowMs)
                )
                let contentHash = try Self.portableContentHash(candidateRecord)
                if let existing = localState.slots[slotKey],
                   !existing.contentHash.isEmpty,
                   existing.contentHash == contentHash {
                    sessionRecords.append(PortableAiSessionRecord(
                        profileId: candidateRecord.profileId,
                        modelId: candidateRecord.modelId,
                        updatedAtMs: existing.updatedAtMs,
                        updatedByDeviceId: existing.updatedByDeviceId,
                        summaryCheckpoint: candidateRecord.summaryCheckpoint,
                        compactedCount: candidateRecord.compactedCount,
                        messages: candidateRecord.messages,
                        transcript: candidateRecord.transcript
                    ))
                } else {
                    let effectiveTs = max(session.updatedAtMs, nowMs)
                    localState.slots[slotKey] = LocalAiSyncState.TrackedSlot(
                        profileId: profileId,
                        modelId: modelId,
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
                        updatedAtMs: effectiveTs,
                        updatedByDeviceId: deviceId,
                        summaryCheckpoint: candidateRecord.summaryCheckpoint,
                        compactedCount: candidateRecord.compactedCount,
                        messages: candidateRecord.messages,
                        transcript: candidateRecord.transcript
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

        let doc = PortableAiSyncDocument(
            schemaVersion: CloudDriveSyncSpec.schemaVersion,
            deviceId: deviceId,
            updatedAtMs: nowMs,
            profiles: profileRecords.sorted { $0.profile.id < $1.profile.id },
            activeProfileId: localState.activeProfileId,
            activeProfileUpdatedAtMs: localState.activeProfileUpdatedAtMs,
            shotReviewProfileId: localState.shotReviewProfileId,
            shotReviewProfileUpdatedAtMs: localState.shotReviewProfileUpdatedAtMs,
            profileTombstones: Array(localState.profileTombstones.values).sorted { $0.id < $1.id },
            sessions: sessionRecords.sorted { $0.slotKey < $1.slotKey },
            sessionTombstones: Array(localState.sessionTombstones.values).sorted { $0.id < $1.id }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(doc)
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

        // 2. Apply merged portable sessions by re-encrypting with THIS device's master key & credentialEpoch.
        for (slotKey, record) in merged.sessions.sorted(by: { $0.key < $1.key }) {
            guard AiProviderProfile.isValidProfileId(record.profileId), !record.modelId.isEmpty else {
                continue
            }
            let targetHash = (try? Self.portableContentHash(record)) ?? ""

            let currentLoad = (try? await sessionStore.load(forProfileId: record.profileId, modelId: record.modelId)) ?? .empty
            switch currentLoad {
            case .unreadable:
                // FAIL-CLOSED: strictly never overwrite an unreadable local session!
                continue

            case .loaded(let existingPlaintext):
                if let existingSnap = try? AiChatSessionSnapshot.decode(from: existingPlaintext) {
                    let existingPortable = Self.sanitizeSnapshotToPortable(
                        existingSnap,
                        deviceId: localDeviceId,
                        updatedAtMs: existingSnap.updatedAtMs
                    )
                    let existingHash = (try? Self.portableContentHash(existingPortable)) ?? ""
                    if existingHash == targetHash {
                        localState.slots[slotKey] = LocalAiSyncState.TrackedSlot(
                            profileId: record.profileId,
                            modelId: record.modelId,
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
            guard let (profileId, modelId) = Self.parseSlotKey(slotKey) else { continue }
            let loadResult = (try? await sessionStore.load(forProfileId: profileId, modelId: modelId)) ?? .empty
            if case .loaded = loadResult {
                if (try? await sessionStore.clearReadableSlot(forProfileId: profileId, modelId: modelId)) != nil {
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
    /// - Scrubs any accidental inline base64 data URIs or API key strings.
    /// - Preserves full text context, reasoning summaries, tool calls/results, `curveCardIds`, and `actionCardPayloads`.
    public static func sanitizeSnapshotToPortable(
        _ snapshot: AiChatSessionSnapshot,
        deviceId: String,
        updatedAtMs: Int64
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

        let portableTranscript: [AiTranscriptMessage] = snapshot.transcript.map { row in
            AiTranscriptMessage(
                id: row.id,
                role: row.role,
                text: scrubSensitiveAndBinaryInlineContent(row.text),
                reasoningSummary: row.reasoningSummary.map(scrubSensitiveAndBinaryInlineContent),
                isPartial: row.isPartial,
                createdAtMs: row.createdAtMs,
                attachmentCount: row.attachmentCount,
                toolCallCount: row.toolCallCount,
                curveCardIds: row.curveCardIds,
                actionCardPayloads: row.actionCardPayloads.map(scrubSensitiveAndBinaryInlineContent)
            )
        }

        return PortableAiSessionRecord(
            profileId: snapshot.profileId,
            modelId: snapshot.modelId,
            updatedAtMs: max(snapshot.updatedAtMs, updatedAtMs),
            updatedByDeviceId: deviceId,
            summaryCheckpoint: snapshot.protocolHistory.summaryCheckpoint.map(scrubSensitiveAndBinaryInlineContent),
            compactedCount: snapshot.protocolHistory.compactedCount,
            messages: portableMessages,
            transcript: portableTranscript
        )
    }

    /// Reconstructs a valid `AiChatSessionSnapshot` (with zero binary images) ready for local encryption.
    public static func reconstructSessionSnapshot(
        from portable: PortableAiSessionRecord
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
        let snapshot = AiChatSessionSnapshot(
            profileId: portable.profileId,
            modelId: portable.modelId,
            protocolHistory: history,
            transcript: portable.transcript,
            updatedAtMs: portable.updatedAtMs
        )
        try snapshot.validateTranscriptBounds()
        return snapshot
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
            AiProviderProfile.isValidProfileId(rec.profileId) && !rec.modelId.isEmpty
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

    private func writeReencryptedSession(_ record: PortableAiSessionRecord) async throws -> Bool {
        let snapshot: AiChatSessionSnapshot
        let encoded: Data
        do {
            snapshot = try Self.reconstructSessionSnapshot(from: record)
            encoded = try snapshot.encodedData()
        } catch {
            return false
        }
        do {
            try await sessionStore.save(
                payload: encoded,
                forProfileId: record.profileId,
                modelId: record.modelId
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
    ) async -> [(profileId: String, modelId: String)] {
        var seen = Set<String>()
        var result: [(String, String)] = []

        func add(_ profileId: String, _ modelId: String) {
            guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else { return }
            let key = PortableAiSessionRecord.makeSlotKey(profileId: profileId, modelId: modelId)
            if seen.insert(key).inserted {
                result.append((profileId, modelId))
            }
        }

        for profile in snapshot.profiles {
            add(profile.id, profile.modelId)
            if profile.protocolKind == .deepseekOfficial {
                for dsModel in AiDeepSeekModel.allCases {
                    add(profile.id, dsModel.rawValue)
                }
            }
        }
        for slot in localState.slots.values {
            add(slot.profileId, slot.modelId)
        }
        for (pid, mid) in await extraKnownSlotsProvider() {
            add(pid, mid)
        }
        return result
    }

    private static func parseSlotKey(_ slotKey: String) -> (profileId: String, modelId: String)? {
        guard let range = slotKey.range(of: "::") else { return nil }
        let profileId = String(slotKey[..<range.lowerBound])
        let modelId = String(slotKey[range.upperBound...])
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else { return nil }
        return (profileId, modelId)
    }

    private static func portableContentHash(_ record: PortableAiSessionRecord) throws -> String {
        let normalized = PortableAiSessionRecord(
            profileId: record.profileId,
            modelId: record.modelId,
            updatedAtMs: 0,
            updatedByDeviceId: "",
            summaryCheckpoint: record.summaryCheckpoint,
            compactedCount: record.compactedCount,
            messages: record.messages,
            transcript: record.transcript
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
