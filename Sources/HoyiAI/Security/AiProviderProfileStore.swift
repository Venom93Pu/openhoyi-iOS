import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct AiProviderProfilesSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var profiles: [AiProviderProfile]
    public var activeProfileId: String
    public var shotReviewProfileId: String?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        profiles: [AiProviderProfile],
        activeProfileId: String,
        shotReviewProfileId: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.profiles = profiles
        self.activeProfileId = activeProfileId
        self.shotReviewProfileId = shotReviewProfileId
    }
}

public enum AiProviderProfileStoreError: Error, Equatable, Sendable {
    case symlinkDetected
    case invalidProfile(String)
    case profileNotFound(String)
    case cannotDeleteBuiltInDefault
    case corruptedStore
    case persistenceFailed
}

/// Non-sensitive remote profile payload synced from `coffee-hub/v1/ai_profiles.json`
/// pairing an `AiProviderProfile` with its optional `(keyRevision, keyUpdatedAtMs)` metadata.
public struct RemoteAiProfileSyncBatchItem: Equatable, Sendable {
    public let profile: AiProviderProfile
    public let keyRevision: String?
    public let keyUpdatedAtMs: Int64?

    public init(
        profile: AiProviderProfile,
        keyRevision: String? = nil,
        keyUpdatedAtMs: Int64? = nil
    ) {
        self.profile = profile
        self.keyRevision = keyRevision
        self.keyUpdatedAtMs = keyUpdatedAtMs
    }
}

/// Summary returned by `AiProviderProfileStore.applyRemoteSyncProfiles(upserts:deletedProfileIds:)`.
public struct RemoteAiProfileApplyResult: Equatable, Sendable {
    public let upsertedProfileIds: Set<String>
    public let deletedProfileIds: Set<String>
    public let protectedBuiltInDefaultDeletionIgnored: Bool
    public let rotatedCredentialEpochProfileIds: Set<String>

    public init(
        upsertedProfileIds: Set<String>,
        deletedProfileIds: Set<String>,
        protectedBuiltInDefaultDeletionIgnored: Bool,
        rotatedCredentialEpochProfileIds: Set<String>
    ) {
        self.upsertedProfileIds = upsertedProfileIds
        self.deletedProfileIds = deletedProfileIds
        self.protectedBuiltInDefaultDeletionIgnored = protectedBuiltInDefaultDeletionIgnored
        self.rotatedCredentialEpochProfileIds = rotatedCredentialEpochProfileIds
    }
}

/// Actor persisting non-sensitive multi-provider profiles exclusively in
/// `<root>/ai/provider_profiles_v1.json` (`0o600` inside `0o700` `aiDirectory`, atomic `F_FULLFSYNC`).
///
/// Guarantees:
/// - Zero API keys are ever serialized or stored in this JSON file.
/// - Never creates a 24th `PreferenceGroup`.
/// - Normal provider/model switches increment ONLY `AiKeyStore.revision` (preserving `credentialEpoch`).
/// - Changing a profile's `baseURL` or `protocolKind` rotates ONLY that profile's `credentialEpoch`.
public actor AiProviderProfileStore {
    public static let fileName = "provider_profiles_v1.json"
    public static let maxProfiles = 32
    public static let maxFileBytes = 256 * 1024

    public let fileURL: URL
    private let aiDirectory: URL
    private let keyStore: AiKeyStore
    private var state: AiProviderProfilesSnapshot

    public init(
        sandbox: StorageSandbox,
        keyStore: AiKeyStore
    ) throws {
        self.aiDirectory = sandbox.aiDirectory.standardizedFileURL
        self.fileURL = aiDirectory.appendingPathComponent(Self.fileName)
        self.keyStore = keyStore
        try Self.ensurePrivateAiDirectory(at: aiDirectory)
        if let existing = try Self.loadSnapshotIfPresent(at: fileURL) {
            self.state = Self.normalizedSnapshot(existing)
        } else {
            let initial = Self.defaultSnapshot()
            self.state = initial
            try Self.persistSnapshot(initial, to: fileURL, directory: aiDirectory)
        }
        for profile in self.state.profiles {
            keyStore.recordObservedProfileEndpoint(
                baseURL: profile.effectiveBaseURL,
                protocolKind: profile.protocolKind,
                forProfileId: profile.id,
                overwrite: false
            )
        }
    }

    public func snapshot() -> AiProviderProfilesSnapshot {
        state
    }

    public func allProfiles() -> [AiProviderProfile] {
        state.profiles
    }

    public func activeProfile() -> AiProviderProfile {
        if let match = state.profiles.first(where: { $0.id == state.activeProfileId }) {
            return match
        }
        return state.profiles.first ?? AiProviderPresetCatalog.defaultDeepSeekProfile()
    }

    public func profile(id: String) -> AiProviderProfile? {
        state.profiles.first(where: { $0.id == id })
    }

    public func effectiveShotReviewProfile() -> AiProviderProfile {
        if let designatedId = state.shotReviewProfileId,
           let designated = state.profiles.first(where: { $0.id == designatedId }) {
            return designated
        }
        return activeProfile()
    }

    /// Switches the active profile and increments ONLY `AiKeyStore.revision` (preserving all `credentialEpoch`s).
    @discardableResult
    public func setActiveProfile(id: String) throws -> AiProviderProfile {
        guard let target = state.profiles.first(where: { $0.id == id }) else {
            throw AiProviderProfileStoreError.profileNotFound(id)
        }
        var next = state
        next.activeProfileId = target.id
        try Self.persistSnapshot(next, to: fileURL, directory: aiDirectory)
        state = next
        _ = keyStore.notifyActiveSelectionChanged()
        return target
    }

    /// Switches the model on an existing profile and increments ONLY `AiKeyStore.revision`.
    @discardableResult
    public func setActiveModel(profileId: String, modelId: String) throws -> AiProviderProfile {
        guard let index = state.profiles.firstIndex(where: { $0.id == profileId }) else {
            throw AiProviderProfileStoreError.profileNotFound(profileId)
        }
        let existing = state.profiles[index]
        let trimmedModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AiModelPolicy.isValidModelId(trimmedModel, protocolKind: existing.protocolKind) else {
            throw AiProviderProfileStoreError.invalidProfile("invalid model id")
        }

        let updated = AiProviderProfile(
            id: existing.id,
            name: existing.name,
            protocolKind: existing.protocolKind,
            baseURL: existing.baseURL,
            modelId: trimmedModel,
            supportsVision: existing.protocolKind == .deepseekOfficial
                ? AiModelPolicy.supportsVision(deepSeekModelId: trimmedModel)
                : existing.supportsVision,
            supportsReasoningEffort: existing.supportsReasoningEffort,
            allowLocalNetworkHTTP: existing.allowLocalNetworkHTTP,
            contextWindowTokens: existing.contextWindowTokens,
            documentExtractionMode: existing.documentExtractionMode,
            isBuiltInDefault: existing.isBuiltInDefault
        )

        var next = state
        next.profiles[index] = updated
        try Self.persistSnapshot(next, to: fileURL, directory: aiDirectory)
        state = next
        _ = keyStore.notifyActiveSelectionChanged()
        return updated
    }

    public func setShotReviewProfile(id: String?) throws {
        if let id {
            guard state.profiles.contains(where: { $0.id == id }) else {
                throw AiProviderProfileStoreError.profileNotFound(id)
            }
        }
        var next = state
        next.shotReviewProfileId = id
        try Self.persistSnapshot(next, to: fileURL, directory: aiDirectory)
        state = next
    }

    /// Creates or updates a profile.
    /// - If updating an existing profile whose `baseURL` or `protocolKind` changed, rotates ONLY
    ///   that profile's `credentialEpoch` (and increments `revision`).
    /// - Otherwise, if an existing profile was updated, increments `revision` only.
    @discardableResult
    public func upsertProfile(_ rawProfile: AiProviderProfile) throws -> AiProviderProfile {
        let profile = try Self.validated(rawProfile)
        var next = state

        var shouldRotateEpoch = false
        var shouldNotifySelection = false

        if let index = next.profiles.firstIndex(where: { $0.id == profile.id }) {
            let previous = next.profiles[index]
            let normalizedProfile = AiProviderProfile(
                id: previous.id,
                name: profile.name,
                protocolKind: previous.isBuiltInDefault ? .deepseekOfficial : profile.protocolKind,
                baseURL: previous.isBuiltInDefault ? nil : profile.baseURL,
                modelId: profile.modelId,
                supportsVision: profile.supportsVision,
                supportsReasoningEffort: profile.supportsReasoningEffort,
                allowLocalNetworkHTTP: previous.isBuiltInDefault ? false : profile.allowLocalNetworkHTTP,
                contextWindowTokens: profile.contextWindowTokens,
                documentExtractionMode: profile.documentExtractionMode,
                isBuiltInDefault: previous.isBuiltInDefault
            )
            let baseChanged = Self.canonicalBaseURLForDiff(previous.effectiveBaseURL)
                != Self.canonicalBaseURLForDiff(normalizedProfile.effectiveBaseURL)
            let protocolChanged = previous.protocolKind != normalizedProfile.protocolKind
            shouldRotateEpoch = baseChanged || protocolChanged
            shouldNotifySelection = !shouldRotateEpoch && previous != normalizedProfile
            next.profiles[index] = normalizedProfile
        } else {
            guard next.profiles.count < Self.maxProfiles else {
                throw AiProviderProfileStoreError.invalidProfile("profile limit reached")
            }
            var nonDefault = profile
            nonDefault.isBuiltInDefault = false
            next.profiles.append(nonDefault)
        }

        try Self.persistSnapshot(next, to: fileURL, directory: aiDirectory)
        state = next

        let savedProfile = state.profiles.first(where: { $0.id == profile.id }) ?? profile
        keyStore.recordObservedProfileEndpoint(
            baseURL: savedProfile.effectiveBaseURL,
            protocolKind: savedProfile.protocolKind,
            forProfileId: savedProfile.id,
            overwrite: true
        )

        if shouldRotateEpoch {
            _ = try keyStore.rotateCredentialEpoch(forProfileId: profile.id)
        } else if shouldNotifySelection {
            _ = keyStore.notifyActiveSelectionChanged()
        }
        return savedProfile
    }

    public func deleteProfile(
        id: String,
        deleteFromSharedKeychain: Bool = false
    ) throws {
        guard let index = state.profiles.firstIndex(where: { $0.id == id }) else {
            throw AiProviderProfileStoreError.profileNotFound(id)
        }
        guard !state.profiles[index].isBuiltInDefault else {
            throw AiProviderProfileStoreError.cannotDeleteBuiltInDefault
        }

        var next = state
        next.profiles.remove(at: index)
        if next.activeProfileId == id {
            next.activeProfileId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        }
        if next.shotReviewProfileId == id {
            next.shotReviewProfileId = nil
        }

        try Self.persistSnapshot(next, to: fileURL, directory: aiDirectory)
        state = next
        _ = try keyStore.delete(
            forProfileId: id,
            deleteFromSharedKeychain: deleteFromSharedKeychain
        )
    }

    /// Applies merged non-sensitive remote AI profiles and deletion tombstones from
    /// `coffee-hub/v1/devices/<peer>/ai_profiles.json`.
    ///
    /// - Strictly preserves built-in `deepseek-official` delete & endpoint protection
    ///   (any tombstone targeting `deepseek-official` or an `isBuiltInDefault` profile is ignored).
    /// - Propagates remote `keyRevision`, `baseURL`, and `protocolKind` signals to `AiKeyStore`
    ///   so any key rotation or endpoint drift automatically rotates `credentialEpoch` and
    ///   invalidates `ShotReviewPreferences` Grant v2.
    /// - Deleting a remote non-built-in profile removes ONLY its local private key slot and
    ///   NEVER wipes shared iCloud Keychain items without explicit user confirmation.
    @discardableResult
    public func applyRemoteSyncProfiles(
        upserts: [RemoteAiProfileSyncBatchItem],
        deletedProfileIds: Set<String> = []
    ) throws -> RemoteAiProfileApplyResult {
        var next = state
        var protectedDefaultIgnored = false
        var actuallyDeletedIds = Set<String>()
        var upsertedIds = Set<String>()
        var metadataChangedWithoutRotation = false
        var signals: [RemoteAiProfileSyncSignal] = []

        for rawDeletedId in deletedProfileIds.sorted() {
            if rawDeletedId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
                protectedDefaultIgnored = true
                continue
            }
            guard let existingIndex = next.profiles.firstIndex(where: { $0.id == rawDeletedId }) else {
                continue
            }
            if next.profiles[existingIndex].isBuiltInDefault {
                protectedDefaultIgnored = true
                continue
            }
            next.profiles.remove(at: existingIndex)
            if next.activeProfileId == rawDeletedId {
                next.activeProfileId = AiProviderPresetCatalog.builtInDeepSeekProfileId
            }
            if next.shotReviewProfileId == rawDeletedId {
                next.shotReviewProfileId = nil
            }
            actuallyDeletedIds.insert(rawDeletedId)
        }

        for item in upserts {
            guard !actuallyDeletedIds.contains(item.profile.id) else { continue }
            guard let validated = try? Self.validated(item.profile) else { continue }

            let normalized: AiProviderProfile
            if let existingIndex = next.profiles.firstIndex(where: { $0.id == validated.id }) {
                let previous = next.profiles[existingIndex]
                let isBuiltIn = previous.isBuiltInDefault || previous.id == AiProviderPresetCatalog.builtInDeepSeekProfileId
                normalized = AiProviderProfile(
                    id: previous.id,
                    name: validated.name,
                    protocolKind: isBuiltIn ? .deepseekOfficial : validated.protocolKind,
                    baseURL: isBuiltIn ? nil : validated.baseURL,
                    modelId: validated.modelId,
                    supportsVision: validated.supportsVision,
                    supportsReasoningEffort: validated.supportsReasoningEffort,
                    allowLocalNetworkHTTP: isBuiltIn ? false : validated.allowLocalNetworkHTTP,
                    contextWindowTokens: validated.contextWindowTokens,
                    documentExtractionMode: validated.documentExtractionMode,
                    isBuiltInDefault: isBuiltIn
                )
                if previous != normalized {
                    metadataChangedWithoutRotation = true
                    upsertedIds.insert(normalized.id)
                }
                next.profiles[existingIndex] = normalized
            } else {
                guard next.profiles.count < Self.maxProfiles else { continue }
                let isBuiltIn = validated.id == AiProviderPresetCatalog.builtInDeepSeekProfileId
                normalized = AiProviderProfile(
                    id: validated.id,
                    name: validated.name,
                    protocolKind: isBuiltIn ? .deepseekOfficial : validated.protocolKind,
                    baseURL: isBuiltIn ? nil : validated.baseURL,
                    modelId: validated.modelId,
                    supportsVision: validated.supportsVision,
                    supportsReasoningEffort: validated.supportsReasoningEffort,
                    allowLocalNetworkHTTP: isBuiltIn ? false : validated.allowLocalNetworkHTTP,
                    contextWindowTokens: validated.contextWindowTokens,
                    documentExtractionMode: validated.documentExtractionMode,
                    isBuiltInDefault: isBuiltIn
                )
                next.profiles.append(normalized)
                upsertedIds.insert(normalized.id)
                metadataChangedWithoutRotation = true
            }

            signals.append(
                RemoteAiProfileSyncSignal(
                    profileId: normalized.id,
                    keyRevision: item.keyRevision,
                    keyUpdatedAtMs: item.keyUpdatedAtMs,
                    baseURL: normalized.protocolKind == .deepseekOfficial
                        ? AiEndpointPolicy.deepSeekChatURLString
                        : (normalized.effectiveBaseURL ?? normalized.protocolKind.defaultBaseURL),
                    protocolKind: normalized.protocolKind
                )
            )
        }

        next = Self.normalizedSnapshot(next)
        if next != state {
            try Self.persistSnapshot(next, to: fileURL, directory: aiDirectory)
            state = next
        }

        for deletedId in actuallyDeletedIds.sorted() {
            _ = try keyStore.delete(forProfileId: deletedId, deleteFromSharedKeychain: false)
        }

        let syncResult = try keyStore.applyRemoteProfileSyncSignals(signals)
        if metadataChangedWithoutRotation && syncResult.rotatedProfileIds.isEmpty {
            _ = keyStore.notifyActiveSelectionChanged()
        }

        return RemoteAiProfileApplyResult(
            upsertedProfileIds: upsertedIds,
            deletedProfileIds: actuallyDeletedIds,
            protectedBuiltInDefaultDeletionIgnored: protectedDefaultIgnored,
            rotatedCredentialEpochProfileIds: syncResult.rotatedProfileIds
        )
    }

    // MARK: - Validation & Atomic Durability

    private static func validated(_ profile: AiProviderProfile) throws -> AiProviderProfile {
        guard AiProviderProfile.isValidProfileId(profile.id) else {
            throw AiProviderProfileStoreError.invalidProfile("invalid profile id")
        }
        let trimmedName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.utf16.count <= 80 else {
            throw AiProviderProfileStoreError.invalidProfile("invalid profile name")
        }
        guard AiModelPolicy.isValidModelId(profile.modelId, protocolKind: profile.protocolKind) else {
            throw AiProviderProfileStoreError.invalidProfile("invalid model id")
        }
        return AiProviderProfile(
            id: profile.id,
            name: trimmedName,
            protocolKind: profile.protocolKind,
            baseURL: profile.baseURL,
            modelId: profile.modelId,
            supportsVision: profile.supportsVision,
            supportsReasoningEffort: profile.supportsReasoningEffort,
            allowLocalNetworkHTTP: profile.allowLocalNetworkHTTP,
            contextWindowTokens: profile.contextWindowTokens,
            documentExtractionMode: profile.documentExtractionMode,
            isBuiltInDefault: profile.isBuiltInDefault
        )
    }

    private static func canonicalBaseURLForDiff(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    private static func defaultSnapshot() -> AiProviderProfilesSnapshot {
        AiProviderProfilesSnapshot(
            profiles: [AiProviderPresetCatalog.defaultDeepSeekProfile()],
            activeProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            shotReviewProfileId: nil
        )
    }

    private static func normalizedSnapshot(_ raw: AiProviderProfilesSnapshot) -> AiProviderProfilesSnapshot {
        var profiles = raw.profiles
        if !profiles.contains(where: { $0.id == AiProviderPresetCatalog.builtInDeepSeekProfileId }) {
            profiles.insert(AiProviderPresetCatalog.defaultDeepSeekProfile(), at: 0)
        }
        let activeId = profiles.contains(where: { $0.id == raw.activeProfileId })
            ? raw.activeProfileId
            : AiProviderPresetCatalog.builtInDeepSeekProfileId
        let reviewId = raw.shotReviewProfileId.flatMap { id in
            profiles.contains(where: { $0.id == id }) ? id : nil
        }
        return AiProviderProfilesSnapshot(
            schemaVersion: AiProviderProfilesSnapshot.currentSchemaVersion,
            profiles: profiles,
            activeProfileId: activeId,
            shotReviewProfileId: reviewId
        )
    }

    private static func ensurePrivateAiDirectory(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AiProviderProfileStoreError.symlinkDetected
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AiProviderProfileStoreError.persistenceFailed
            }
            _ = chmod(url.path, S_IRWXU)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(url.path, S_IRWXU)
        } catch {
            throw AiProviderProfileStoreError.persistenceFailed
        }
    }

    private static func loadSnapshotIfPresent(at url: URL) throws -> AiProviderProfilesSnapshot? {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AiProviderProfileStoreError.symlinkDetected
            }
            guard Int(st.st_size) <= maxFileBytes else {
                throw AiProviderProfileStoreError.corruptedStore
            }
        }
        guard let data = try DurableFileStore.readData(at: url) else {
            return nil
        }
        guard data.count <= maxFileBytes else {
            throw AiProviderProfileStoreError.corruptedStore
        }
        do {
            return try JSONDecoder().decode(AiProviderProfilesSnapshot.self, from: data)
        } catch {
            throw AiProviderProfileStoreError.corruptedStore
        }
    }

    private static func persistSnapshot(
        _ snapshot: AiProviderProfilesSnapshot,
        to url: URL,
        directory: URL
    ) throws {
        try ensurePrivateAiDirectory(at: directory)
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw AiProviderProfileStoreError.symlinkDetected
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(snapshot)
        } catch {
            throw AiProviderProfileStoreError.persistenceFailed
        }
        guard data.count <= maxFileBytes,
              DurableFileStore.writeAtomicDurable(data: data, to: url) else {
            throw AiProviderProfileStoreError.persistenceFailed
        }
    }
}
