import CryptoKit
import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Strict API key validation and secure memory zeroization helpers.
public enum AiKeyCodec {
    public static let minLength = 8
    public static let maxLength = 512

    /// Validates that an API key consists strictly of 8...512 visible ASCII bytes (`0x21...0x7E`).
    public static func isValid(_ raw: String) -> Bool {
        let utf8 = raw.utf8
        guard (minLength...maxLength).contains(utf8.count) else {
            return false
        }
        for byte in utf8 {
            guard (33...126).contains(byte) else {
                return false
            }
        }
        return true
    }

    public static func isValidBytes(_ bytes: [UInt8]) -> Bool {
        guard (minLength...maxLength).contains(bytes.count) else {
            return false
        }
        for byte in bytes {
            guard (33...126).contains(byte) else {
                return false
            }
        }
        return true
    }

    /// Securely scrubs temporary credential bytes using `memset_s` on Darwin.
    public static func scrub(_ bytes: inout [UInt8]) {
        let count = bytes.count
        if count > 0 {
            bytes.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                #if canImport(Darwin)
                _ = memset_s(base, count, 0, count)
                #else
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for idx in 0..<count {
                    ptr[idx] = 0
                }
                #endif
            }
        }
        bytes.removeAll(keepingCapacity: false)
    }

    public static func scrub(_ data: inout Data) {
        let count = data.count
        if count > 0 {
            data.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                #if canImport(Darwin)
                _ = memset_s(base, count, 0, count)
                #else
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for idx in 0..<count {
                    ptr[idx] = 0
                }
                #endif
            }
        }
        data = Data()
    }
}

public enum AiKeyStoreError: Error, Equatable, Sendable {
    case invalidProfileId
    case invalidApiKey
    case missingApiKey
    case staleRevision
    case failedWrite
    case vaultUnavailable
}

/// Manages per-profile Keychain/in-memory API key slots, master encryption keys,
/// process-monotonic cancellation `revision`, and decoupled per-profile `credentialEpoch` UUIDs.
///
/// Critical security & UX invariants:
/// - Normal provider/model switches call `notifyActiveSelectionChanged()`, incrementing ONLY
///   `revision` (aborting in-flight requests and pending proposals immediately) WITHOUT rotating
///   any profile's `credentialEpoch`, preserving encrypted sessions and auto-review grants.
/// - Saving/deleting a profile's API key or editing its `baseURL` rotates ONLY that profile's
///   `credentialEpoch` AND increments `revision`.
/// - Mutation observers always fire OUTSIDE the internal lock to guarantee deadlock-free callbacks.
public final class AiKeyStore: @unchecked Sendable, CustomStringConvertible {
    public static let defaultDeepSeekKeychainAccount = "deepseek.api_key.v1"
    public static let sessionMasterKeyAccount = "ai.session.master_key.v1"
    public static let attachmentsMasterKeyAccount = "ai.attachments.master_key.v1"
    public static let autoShotReviewGrantAccount = "ai.auto_shot_review.grant.v1"
    public static let credentialsPrefsGroup = "ai_credentials_v1"

    private static let sharedKeychainSyncEnabledPrefKey = "shared_keychain_sync_enabled"

    public static func apiKeyAccount(forProfileId profileId: String) -> String {
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
            return defaultDeepSeekKeychainAccount
        }
        return "ai.provider.\(profileId).api_key.v1"
    }

    public static func profileId(fromLocalVaultAccount account: String) -> String? {
        if account == defaultDeepSeekKeychainAccount {
            return AiProviderPresetCatalog.builtInDeepSeekProfileId
        }
        let prefix = "ai.provider."
        let suffix = ".api_key.v1"
        guard account.hasPrefix(prefix), account.hasSuffix(suffix) else {
            return nil
        }
        let start = account.index(account.startIndex, offsetBy: prefix.count)
        let end = account.index(account.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        let candidate = String(account[start..<end])
        return AiProviderProfile.isValidProfileId(candidate) ? candidate : nil
    }

    public static func epochPreferenceKey(forProfileId profileId: String) -> String {
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
            return "epoch"
        }
        return "epoch_\(profileId)"
    }

    public static func keyRevisionPreferenceKey(forProfileId profileId: String) -> String {
        "key_rev_\(profileId)"
    }

    public static func keyUpdatedAtPreferenceKey(forProfileId profileId: String) -> String {
        "key_updated_at_\(profileId)"
    }

    private static func baseURLHashPreferenceKey(forProfileId profileId: String) -> String {
        "base_url_hash_\(profileId)"
    }

    private static func protocolKindPreferenceKey(forProfileId profileId: String) -> String {
        "protocol_kind_\(profileId)"
    }

    private let lock = NSLock()
    private let vault: any CredentialVault
    private let sharedKeychainBackend: (any SharedAiKeychainBackend)?
    private let credentialsPrefsURL: URL
    private let diagnostics: AiDiagnosticRecorder
    private let nowMs: @Sendable () -> Int64
    private let epochWriteHook: @Sendable (Data, URL) -> Bool

    private var _revision: UInt64 = 1
    private var _sharedKeychainSyncEnabled: Bool = false
    private var pendingSharedSyncProfileIds: Set<String> = []
    private var observers: [UUID: @Sendable (UInt64) -> Void] = [:]

    public init(
        vault: any CredentialVault,
        preferencesDirectory: URL,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        sharedKeychainBackend: (any SharedAiKeychainBackend)? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.vault = vault
        self.sharedKeychainBackend = sharedKeychainBackend
        self.credentialsPrefsURL = preferencesDirectory.standardizedFileURL
            .appendingPathComponent("\(Self.credentialsPrefsGroup).json")
        self.diagnostics = diagnostics
        self.nowMs = nowMs
        self.epochWriteHook = { data, url in
            DurableFileStore.writeAtomicDurable(data: data, to: url)
        }
        self._sharedKeychainSyncEnabled = Self.loadInitialSharedKeychainEnabled(
            from: self.credentialsPrefsURL,
            hasSharedBackend: sharedKeychainBackend != nil
        )
    }

    public convenience init(
        sandbox: StorageSandbox,
        vault: (any CredentialVault)? = nil,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        sharedKeychainBackend: (any SharedAiKeychainBackend)? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.init(
            vault: vault ?? sandbox.makeCredentialVault(),
            preferencesDirectory: sandbox.preferencesDirectory,
            diagnostics: diagnostics,
            sharedKeychainBackend: sharedKeychainBackend,
            nowMs: nowMs
        )
    }

    internal init(
        vault: any CredentialVault,
        preferencesDirectory: URL,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        sharedKeychainBackend: (any SharedAiKeychainBackend)? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        epochWriteHook: @escaping @Sendable (Data, URL) -> Bool
    ) {
        self.vault = vault
        self.sharedKeychainBackend = sharedKeychainBackend
        self.credentialsPrefsURL = preferencesDirectory.standardizedFileURL
            .appendingPathComponent("\(Self.credentialsPrefsGroup).json")
        self.diagnostics = diagnostics
        self.nowMs = nowMs
        self.epochWriteHook = epochWriteHook
        self._sharedKeychainSyncEnabled = Self.loadInitialSharedKeychainEnabled(
            from: self.credentialsPrefsURL,
            hasSharedBackend: sharedKeychainBackend != nil
        )
    }

    public var description: String {
        "AiKeyStore(revision=\(revision), sharedKeychainEnabled=\(isSharedKeychainSyncEnabled))"
    }

    /// Indicates whether a paid shared iCloud Keychain backend has been attached to this store.
    public var isSharedKeychainBackendConfigured: Bool {
        sharedKeychainBackend != nil
    }

    /// Indicates whether opt-in shared iCloud Keychain sync (`coffeehub.ai.keys.v1`) is active.
    /// Defaults to `false` for open-source / free self-signed builds.
    public var isSharedKeychainSyncEnabled: Bool {
        lock.withLock {
            sharedKeychainBackend != nil && _sharedKeychainSyncEnabled
        }
    }

    public var revision: UInt64 {
        lock.withLock { _revision }
    }

    public func isCurrent(revision expectedRevision: UInt64) -> Bool {
        lock.withLock { _revision == expectedRevision }
    }

    @discardableResult
    public func observeMutation(_ observer: @escaping @Sendable (UInt64) -> Void) -> UUID {
        let token = UUID()
        lock.withLock {
            observers[token] = observer
        }
        return token
    }

    public func removeObserver(_ token: UUID) {
        _ = lock.withLock {
            observers.removeValue(forKey: token)
        }
    }

    /// Increments process-monotonic `revision` and notifies observers immediately WITHOUT
    /// rotating any profile's `credentialEpoch`. Used for normal Provider / Model switches.
    @discardableResult
    public func notifyActiveSelectionChanged() -> UInt64 {
        let (newRevision, snapshot) = lock.withLock { () -> (UInt64, [@Sendable (UInt64) -> Void]) in
            _revision &+= 1
            return (_revision, Array(observers.values))
        }
        diagnostics.record(.profileSwitched)
        for observer in snapshot {
            observer(newRevision)
        }
        return newRevision
    }

    public func hasApiKey(forProfileId profileId: String) -> Bool {
        guard AiProviderProfile.isValidProfileId(profileId) else { return false }
        let useShared = lock.withLock { _sharedKeychainSyncEnabled && sharedKeychainBackend != nil }
        let rawData: Data?
        if useShared, let sharedBackend = sharedKeychainBackend {
            rawData = try? sharedBackend.readKey(forProfileId: profileId)
        } else {
            rawData = try? vault.read(key: Self.apiKeyAccount(forProfileId: profileId))
        }
        guard var data = rawData else {
            return false
        }
        defer { AiKeyCodec.scrub(&data) }
        var bytes = Array(data)
        defer { AiKeyCodec.scrub(&bytes) }
        return !bytes.isEmpty && AiKeyCodec.isValidBytes(bytes)
    }

    /// Returns the non-sensitive `keyRevision` UUID tracked for `profileId`, if present.
    public func keyRevision(forProfileId profileId: String) -> String? {
        keyRevisionMetadata(forProfileId: profileId)?.keyRevision
    }

    /// Returns the non-sensitive `keyUpdatedAtMs` timestamp tracked for `profileId`, if present.
    public func keyUpdatedAtMs(forProfileId profileId: String) -> Int64? {
        keyRevisionMetadata(forProfileId: profileId)?.keyUpdatedAtMs
    }

    /// Returns the non-sensitive `(keyRevision, keyUpdatedAtMs)` metadata for `profileId`, if present.
    public func keyRevisionMetadata(forProfileId profileId: String) -> AiKeyRevisionMetadata? {
        guard AiProviderProfile.isValidProfileId(profileId) else { return nil }
        return lock.withLock {
            guard let entries = try? readCredentialPrefsLocked() else { return nil }
            return Self.extractKeyRevisionMetadata(from: entries, profileId: profileId)
        }
    }

    /// Returns non-sensitive key revision metadata for all requested `profileIds` that have been tracked.
    public func allKeyRevisionMetadata(forProfileIds profileIds: [String]) -> [String: AiKeyRevisionMetadata] {
        lock.withLock {
            guard let entries = try? readCredentialPrefsLocked() else { return [:] }
            var result: [String: AiKeyRevisionMetadata] = [:]
            for profileId in profileIds where AiProviderProfile.isValidProfileId(profileId) {
                if let metadata = Self.extractKeyRevisionMetadata(from: entries, profileId: profileId) {
                    result[profileId] = metadata
                }
            }
            return result
        }
    }

    /// Records the canonical endpoint fingerprint (`baseURL` + `protocolKind`) for `profileId`
    /// without rotating `credentialEpoch` or incrementing `revision`. Used by `AiProviderProfileStore`
    /// to establish local baselines for `applyRemoteProfileSyncSignals(_:)`.
    public func recordObservedProfileEndpoint(
        baseURL: String?,
        protocolKind: AiProviderProtocol?,
        forProfileId profileId: String,
        overwrite: Bool = true
    ) {
        guard AiProviderProfile.isValidProfileId(profileId) else { return }
        lock.withLock {
            guard var entries = try? readCredentialPrefsLocked() else { return }
            let hashKey = Self.baseURLHashPreferenceKey(forProfileId: profileId)
            let protoKey = Self.protocolKindPreferenceKey(forProfileId: profileId)
            let canonicalHash = Self.canonicalBaseURLHash(
                baseURL: baseURL,
                protocolKind: protocolKind,
                profileId: profileId
            )

            var dirty = false
            if overwrite || entries[hashKey] == nil {
                if entries[hashKey] != .string(canonicalHash) {
                    entries[hashKey] = .string(canonicalHash)
                    dirty = true
                }
            }
            if let protocolKind, (overwrite || entries[protoKey] == nil) {
                if entries[protoKey] != .string(protocolKind.rawValue) {
                    entries[protoKey] = .string(protocolKind.rawValue)
                    dirty = true
                }
            }
            if dirty {
                try? writeCredentialPrefsLocked(entries)
            }
        }
    }

    /// Returns the persisted lowercase UUID `credentialEpoch` for `profileId`, lazily
    /// initializing and atomically persisting one on first access.
    public func credentialEpoch(forProfileId profileId: String) throws -> String {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw AiKeyStoreError.invalidProfileId
        }
        return try lock.withLock {
            var entries = try readCredentialPrefsLocked()
            let key = Self.epochPreferenceKey(forProfileId: profileId)
            if case .string(let existing) = entries[key], Self.isValidEpochUUID(existing) {
                return existing
            }
            let created = UUID().uuidString.lowercased()
            entries[key] = .string(created)
            try writeCredentialPrefsLocked(entries)
            return created
        }
    }

    public func currentCredentialEpochIfPresent(forProfileId profileId: String) -> String? {
        guard AiProviderProfile.isValidProfileId(profileId) else { return nil }
        return lock.withLock {
            guard let entries = try? readCredentialPrefsLocked(),
                  case .string(let existing) = entries[Self.epochPreferenceKey(forProfileId: profileId)],
                  Self.isValidEpochUUID(existing) else {
                return nil
            }
            return existing
        }
    }

    /// Saves a validated API key into the profile's isolated local vault slot (and into the
    /// shared iCloud Keychain when opt-in shared sync is enabled), rotates ONLY that profile's
    /// `credentialEpoch` and `keyRevision`, increments `revision`, and notifies observers outside lock.
    @discardableResult
    public func save(apiKey: String, forProfileId profileId: String) throws -> UInt64 {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw AiKeyStoreError.invalidProfileId
        }
        guard AiKeyCodec.isValid(apiKey) else {
            throw AiKeyStoreError.invalidApiKey
        }

        var keyBytes = Array(apiKey.utf8)
        defer { AiKeyCodec.scrub(&keyBytes) }
        var keyData = Data(keyBytes)
        defer { AiKeyCodec.scrub(&keyData) }

        let (newRevision, snapshot) = try lock.withLock { () -> (UInt64, [@Sendable (UInt64) -> Void]) in
            var entries = try readCredentialPrefsLocked()
            let epochKey = Self.epochPreferenceKey(forProfileId: profileId)
            let newEpoch = UUID().uuidString.lowercased()
            entries[epochKey] = .string(newEpoch)
            entries[Self.keyRevisionPreferenceKey(forProfileId: profileId)] = .string(UUID().uuidString.lowercased())
            entries[Self.keyUpdatedAtPreferenceKey(forProfileId: profileId)] = .long(max(0, nowMs()))
            try writeCredentialPrefsLocked(entries)

            do {
                try vault.write(keyData, forKey: Self.apiKeyAccount(forProfileId: profileId))
                if _sharedKeychainSyncEnabled, let sharedBackend = sharedKeychainBackend {
                    try sharedBackend.writeKey(keyData, forProfileId: profileId)
                }
            } catch {
                throw AiKeyStoreError.failedWrite
            }

            _revision &+= 1
            return (_revision, Array(observers.values))
        }

        diagnostics.record(.keyMutated)
        diagnostics.record(.epochRotated)
        for observer in snapshot {
            observer(newRevision)
        }
        return newRevision
    }

    /// Deletes the API key from the profile's isolated local vault slot, rotates ONLY that profile's
    /// `credentialEpoch`, increments `revision`, and notifies observers outside lock.
    ///
    /// Pass `deleteFromSharedKeychain: true` ONLY after explicit user confirmation for cross-app deletion;
    /// by default (`false`) shared iCloud Keychain entries remain untouched for companion apps.
    @discardableResult
    public func delete(
        forProfileId profileId: String,
        deleteFromSharedKeychain: Bool = false
    ) throws -> UInt64 {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw AiKeyStoreError.invalidProfileId
        }

        let (newRevision, snapshot) = try lock.withLock { () -> (UInt64, [@Sendable (UInt64) -> Void]) in
            do {
                try vault.delete(key: Self.apiKeyAccount(forProfileId: profileId))
                if deleteFromSharedKeychain, let sharedBackend = sharedKeychainBackend {
                    try sharedBackend.deleteKey(forProfileId: profileId)
                }
            } catch {
                throw AiKeyStoreError.failedWrite
            }

            var entries = try readCredentialPrefsLocked()
            let key = Self.epochPreferenceKey(forProfileId: profileId)
            entries[key] = .string(UUID().uuidString.lowercased())
            if deleteFromSharedKeychain {
                entries[Self.keyRevisionPreferenceKey(forProfileId: profileId)] = .string(UUID().uuidString.lowercased())
                entries[Self.keyUpdatedAtPreferenceKey(forProfileId: profileId)] = .long(max(0, nowMs()))
            }
            try writeCredentialPrefsLocked(entries)

            _revision &+= 1
            return (_revision, Array(observers.values))
        }

        diagnostics.record(.keyMutated)
        diagnostics.record(.epochRotated)
        for observer in snapshot {
            observer(newRevision)
        }
        return newRevision
    }

    /// Rotates ONLY `profileId`'s `credentialEpoch` and increments `revision` (used when
    /// editing a profile's `baseURL` or trust boundary).
    @discardableResult
    public func rotateCredentialEpoch(forProfileId profileId: String) throws -> (revision: UInt64, epoch: String) {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw AiKeyStoreError.invalidProfileId
        }

        let (newRevision, newEpoch, snapshot) = try lock.withLock { () -> (UInt64, String, [@Sendable (UInt64) -> Void]) in
            var entries = try readCredentialPrefsLocked()
            let key = Self.epochPreferenceKey(forProfileId: profileId)
            let rotated = UUID().uuidString.lowercased()
            entries[key] = .string(rotated)
            try writeCredentialPrefsLocked(entries)

            _revision &+= 1
            return (_revision, rotated, Array(observers.values))
        }

        diagnostics.record(.epochRotated)
        for observer in snapshot {
            observer(newRevision)
        }
        return (newRevision, newEpoch)
    }

    /// Executes `body` with a short-lived scrubbed byte slice of the profile's API key,
    /// strictly verifying `expectedRevision` before and after vault retrieval.
    ///
    /// When `allowEmpty == true` (permitted ONLY for opt-in LAN HTTP `openAICompatible`),
    /// an empty/absent vault slot yields `nil` instead of failing `AiKeyCodec`.
    public func withCredentialBytes<T>(
        forProfileId profileId: String,
        expectedRevision: UInt64,
        allowEmpty: Bool = false,
        _ body: ([UInt8]?) throws -> T
    ) throws -> T {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw AiKeyStoreError.invalidProfileId
        }
        guard isCurrent(revision: expectedRevision) else {
            throw AiKeyStoreError.staleRevision
        }

        let useShared = lock.withLock { _sharedKeychainSyncEnabled && sharedKeychainBackend != nil }
        var rawData: Data?
        do {
            if useShared, let sharedBackend = sharedKeychainBackend {
                rawData = try sharedBackend.readKey(forProfileId: profileId)
            } else {
                rawData = try vault.read(key: Self.apiKeyAccount(forProfileId: profileId))
            }
        } catch {
            throw AiKeyStoreError.vaultUnavailable
        }
        defer {
            if var d = rawData {
                AiKeyCodec.scrub(&d)
            }
        }

        guard isCurrent(revision: expectedRevision) else {
            throw AiKeyStoreError.staleRevision
        }

        guard let data = rawData, !data.isEmpty else {
            if allowEmpty {
                return try body(nil)
            }
            throw AiKeyStoreError.missingApiKey
        }

        var bytes = Array(data)
        defer { AiKeyCodec.scrub(&bytes) }

        guard AiKeyCodec.isValidBytes(bytes) else {
            throw AiKeyStoreError.invalidApiKey
        }
        guard isCurrent(revision: expectedRevision) else {
            throw AiKeyStoreError.staleRevision
        }
        return try body(bytes)
    }

    // MARK: - Opt-In Shared iCloud Keychain Sync (`coffeehub.ai.keys.v1`)

    /// Enables opt-in shared iCloud Keychain sync across the union of `profileIds`, local private
    /// API key slots, and shared Keychain slots.
    ///
    /// - If both slots hold differing non-empty keys for any `profileId`, returns per-profile
    ///   `SharedAiKeyConflict` items WITHOUT overwriting either slot and WITHOUT activating shared
    ///   sync yet. Call `resolveSharedKeychainConflicts(_:)` with explicit user decisions to finish.
    /// - If zero conflicts exist, mirrors local-only keys into the shared group, mirrors shared-only
    ///   keys locally (rotating `credentialEpoch` if an existing epoch transitioned from absent key to
    ///   shared key), enables shared sync, and returns `[]`.
    @discardableResult
    public func enableSharedKeychainSync(
        profileIds: [String] = [],
        sharedKeyUpdatedAtMs: [String: Int64] = [:]
    ) throws -> [SharedAiKeyConflict] {
        guard let sharedBackend = sharedKeychainBackend else {
            throw SharedAiKeychainError.unavailable
        }

        let outcome: (
            conflicts: [SharedAiKeyConflict],
            enabledNow: Bool,
            didRotateEpoch: Bool,
            newRevision: UInt64,
            snapshot: [@Sendable (UInt64) -> Void]
        ) = try lock.withLock {
            let candidateIds = try collectUnionProfileIdsLocked(
                explicit: profileIds,
                sharedBackend: sharedBackend
            )
            var entries = try readCredentialPrefsLocked()
            let conflicts = try detectConflictsLocked(
                profileIds: candidateIds,
                entries: entries,
                sharedBackend: sharedBackend,
                sharedKeyUpdatedAtMs: sharedKeyUpdatedAtMs
            )

            if !conflicts.isEmpty {
                pendingSharedSyncProfileIds = candidateIds
                return (conflicts, false, false, _revision, [])
            }

            let rotatedIds = try synchronizeNonConflictingKeysLocked(
                profileIds: candidateIds,
                entries: &entries,
                sharedBackend: sharedBackend
            )
            entries[Self.sharedKeychainSyncEnabledPrefKey] = .bool(true)
            try writeCredentialPrefsLocked(entries)
            _sharedKeychainSyncEnabled = true
            pendingSharedSyncProfileIds.removeAll()
            _revision &+= 1
            return ([], true, !rotatedIds.isEmpty, _revision, Array(observers.values))
        }

        if outcome.enabledNow {
            diagnostics.record(.keyMutated)
            if outcome.didRotateEpoch {
                diagnostics.record(.epochRotated)
            }
            for observer in outcome.snapshot {
                observer(outcome.newRevision)
            }
        }
        return outcome.conflicts
    }

    /// Applies explicit per-profile user resolutions for conflicts returned by
    /// `enableSharedKeychainSync(profileIds:)` and activates shared iCloud Keychain sync.
    ///
    /// - Throws `SharedAiKeychainError.unresolvedConflicts` without mutating either slot if any
    ///   currently conflicting `profileId` lacks a decision.
    /// - Rotates `credentialEpoch` whenever a profile's active local key changes (e.g. `.keepShared`),
    ///   automatically invalidating `ShotReviewPreferences` Grant v2 for that profile.
    /// - Returns the set of `profileId`s whose `credentialEpoch` was rotated.
    @discardableResult
    public func resolveSharedKeychainConflicts(
        _ resolutions: [String: SharedAiKeyConflictResolution],
        profileIds: Set<String> = [],
        sharedKeyMetadata: [String: AiKeyRevisionMetadata] = [:]
    ) throws -> Set<String> {
        guard let sharedBackend = sharedKeychainBackend else {
            throw SharedAiKeychainError.unavailable
        }

        let outcome: (
            rotatedIds: Set<String>,
            newRevision: UInt64,
            snapshot: [@Sendable (UInt64) -> Void]
        ) = try lock.withLock {
            var explicit = Array(pendingSharedSyncProfileIds)
            explicit.append(contentsOf: profileIds)
            explicit.append(contentsOf: resolutions.keys)
            let candidateIds = try collectUnionProfileIdsLocked(
                explicit: explicit,
                sharedBackend: sharedBackend
            )

            var entries = try readCredentialPrefsLocked()
            let currentConflicts = try detectConflictsLocked(
                profileIds: candidateIds,
                entries: entries,
                sharedBackend: sharedBackend,
                sharedKeyUpdatedAtMs: [:]
            )

            let missingDecisions = currentConflicts
                .map(\.profileId)
                .filter { resolutions[$0] == nil }
            if !missingDecisions.isEmpty {
                throw SharedAiKeychainError.unresolvedConflicts(missingDecisions)
            }

            let conflictIds = Set(currentConflicts.map(\.profileId))
            var rotatedIds = Set<String>()
            let nowTimestamp = max(0, nowMs())

            for profileId in candidateIds.sorted() {
                if conflictIds.contains(profileId), let decision = resolutions[profileId] {
                    switch decision {
                    case .keepShared:
                        var sharedData = try readValidSharedKeyData(
                            profileId: profileId,
                            sharedBackend: sharedBackend
                        )
                        defer {
                            if sharedData != nil { AiKeyCodec.scrub(&sharedData!) }
                        }
                        if let sharedData {
                            do {
                                try vault.write(sharedData, forKey: Self.apiKeyAccount(forProfileId: profileId))
                            } catch {
                                throw AiKeyStoreError.failedWrite
                            }
                            entries[Self.epochPreferenceKey(forProfileId: profileId)] = .string(UUID().uuidString.lowercased())
                            if let remoteMeta = sharedKeyMetadata[profileId], !remoteMeta.keyRevision.isEmpty {
                                entries[Self.keyRevisionPreferenceKey(forProfileId: profileId)] = .string(remoteMeta.keyRevision)
                                entries[Self.keyUpdatedAtPreferenceKey(forProfileId: profileId)] = .long(remoteMeta.keyUpdatedAtMs)
                            } else {
                                // Clear any stale local key revision so the next CoffeeHub sync
                                // adopts the shared key's revision rather than overwriting it with
                                // a potentially newer pre-conflict local timestamp.
                                entries.removeValue(forKey: Self.keyRevisionPreferenceKey(forProfileId: profileId))
                                entries.removeValue(forKey: Self.keyUpdatedAtPreferenceKey(forProfileId: profileId))
                            }
                            rotatedIds.insert(profileId)
                        }
                    case .keepLocal:
                        var localData = readValidLocalKeyData(profileId: profileId)
                        defer {
                            if localData != nil { AiKeyCodec.scrub(&localData!) }
                        }
                        if let localData {
                            try sharedBackend.writeKey(localData, forProfileId: profileId)
                            entries[Self.keyRevisionPreferenceKey(forProfileId: profileId)] = .string(UUID().uuidString.lowercased())
                            entries[Self.keyUpdatedAtPreferenceKey(forProfileId: profileId)] = .long(nowTimestamp)
                        }
                    }
                } else {
                    let nonConflictRotated = try synchronizeNonConflictingKeysLocked(
                        profileIds: [profileId],
                        entries: &entries,
                        sharedBackend: sharedBackend
                    )
                    rotatedIds.formUnion(nonConflictRotated)
                }
            }

            entries[Self.sharedKeychainSyncEnabledPrefKey] = .bool(true)
            try writeCredentialPrefsLocked(entries)
            _sharedKeychainSyncEnabled = true
            pendingSharedSyncProfileIds.removeAll()
            _revision &+= 1
            return (rotatedIds, _revision, Array(observers.values))
        }

        diagnostics.record(.keyMutated)
        if !outcome.rotatedIds.isEmpty {
            diagnostics.record(.epochRotated)
        }
        for observer in outcome.snapshot {
            observer(outcome.newRevision)
        }
        return outcome.rotatedIds
    }

    /// Safely detaches from shared iCloud Keychain sync: when currently enabled, copies all active
    /// keys from the shared Keychain into local private `ThisDeviceOnly` vault slots and disables
    /// shared sync. When already disabled, performs a safe no-op without touching local vault keys.
    ///
    /// **CRITICAL INVARIANT**: MUST NEVER delete any item from the shared Keychain group,
    /// preserving credentials for companion apps. Fails closed if reading the shared Keychain throws.
    @discardableResult
    public func disableSharedKeychainSync(profileIds: [String] = []) throws -> Set<String> {
        let outcome: (
            copiedIds: Set<String>,
            didMutate: Bool,
            newRevision: UInt64,
            snapshot: [@Sendable (UInt64) -> Void]
        ) = try lock.withLock {
            var copiedIds = Set<String>()
            let wasEnabled = _sharedKeychainSyncEnabled
            if wasEnabled, let sharedBackend = sharedKeychainBackend {
                var candidateIds = Set(profileIds.filter { AiProviderProfile.isValidProfileId($0) })
                let sharedIds = try sharedBackend.allProfileIds()
                candidateIds.formUnion(sharedIds.filter { AiProviderProfile.isValidProfileId($0) })
                for profileId in candidateIds.sorted() {
                    var sharedData = try readValidSharedKeyData(
                        profileId: profileId,
                        sharedBackend: sharedBackend
                    )
                    defer {
                        if sharedData != nil { AiKeyCodec.scrub(&sharedData!) }
                    }
                    if let sharedData {
                        do {
                            try vault.write(sharedData, forKey: Self.apiKeyAccount(forProfileId: profileId))
                        } catch {
                            throw AiKeyStoreError.failedWrite
                        }
                        copiedIds.insert(profileId)
                    }
                }
            }

            var entries = try readCredentialPrefsLocked()
            let hadPendingOrEnabled = wasEnabled
                || !pendingSharedSyncProfileIds.isEmpty
                || entries[Self.sharedKeychainSyncEnabledPrefKey] == .bool(true)
            if hadPendingOrEnabled {
                entries[Self.sharedKeychainSyncEnabledPrefKey] = .bool(false)
                try writeCredentialPrefsLocked(entries)
                _sharedKeychainSyncEnabled = false
                pendingSharedSyncProfileIds.removeAll()
                _revision &+= 1
                return (copiedIds, true, _revision, Array(observers.values))
            }
            return (copiedIds, false, _revision, [])
        }

        if outcome.didMutate {
            diagnostics.record(.keyMutated)
            for observer in outcome.snapshot {
                observer(outcome.newRevision)
            }
        }
        return outcome.copiedIds
    }

    /// Applies non-sensitive remote profile sync signals (e.g. from `coffee-hub/v1/ai_profiles.json`).
    ///
    /// Whenever a remote peer rotates `keyRevision` (without regressing an older `keyUpdatedAtMs`),
    /// or changes a profile's canonical `baseURL` or `protocolKind`, automatically rotates that
    /// profile's local `credentialEpoch` and increments `revision` — immediately invalidating any
    /// active `ShotReviewPreferences` Grant v2 (both telemetry and visual grants).
    @discardableResult
    public func applyRemoteProfileSyncSignals(
        _ signals: [RemoteAiProfileSyncSignal]
    ) throws -> RemoteAiProfileSyncResult {
        guard !signals.isEmpty else {
            return RemoteAiProfileSyncResult(rotatedProfileIds: [], updatedKeyRevisions: [:])
        }

        let outcome: (
            rotatedIds: Set<String>,
            updatedMeta: [String: AiKeyRevisionMetadata],
            newRevision: UInt64,
            snapshot: [@Sendable (UInt64) -> Void]
        ) = try lock.withLock {
            var entries = try readCredentialPrefsLocked()
            var dirty = false
            var rotatedIds = Set<String>()
            var updatedMeta: [String: AiKeyRevisionMetadata] = [:]
            let fallbackNow = max(0, nowMs())

            for signal in signals {
                let profileId = signal.profileId
                guard AiProviderProfile.isValidProfileId(profileId) else { continue }

                let epochKey = Self.epochPreferenceKey(forProfileId: profileId)
                let hasExistingEpoch: Bool
                if case .string(let existingEpoch) = entries[epochKey], Self.isValidEpochUUID(existingEpoch) {
                    hasExistingEpoch = true
                } else {
                    hasExistingEpoch = false
                }

                var shouldRotate = false

                // 1. Check remote `keyRevision` rotation (with `keyUpdatedAtMs` anti-regression).
                if let rawRev = signal.keyRevision?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawRev.isEmpty {
                    let revKey = Self.keyRevisionPreferenceKey(forProfileId: profileId)
                    let updatedKey = Self.keyUpdatedAtPreferenceKey(forProfileId: profileId)
                    let existingMeta = Self.extractKeyRevisionMetadata(from: entries, profileId: profileId)
                    let incomingTs = signal.keyUpdatedAtMs.map { max(0, $0) }

                    let isStrictlyOlder: Bool
                    if let existingTs = existingMeta?.keyUpdatedAtMs, let incomingTs {
                        isStrictlyOlder = incomingTs < existingTs
                    } else {
                        isStrictlyOlder = false
                    }

                    if !isStrictlyOlder {
                        if let existingMeta {
                            if existingMeta.keyRevision != rawRev {
                                shouldRotate = true
                                let resolvedTs = incomingTs ?? fallbackNow
                                entries[revKey] = .string(rawRev)
                                entries[updatedKey] = .long(resolvedTs)
                                updatedMeta[profileId] = AiKeyRevisionMetadata(
                                    profileId: profileId,
                                    keyRevision: rawRev,
                                    keyUpdatedAtMs: resolvedTs
                                )
                                dirty = true
                            } else if let incomingTs, incomingTs > existingMeta.keyUpdatedAtMs {
                                entries[updatedKey] = .long(incomingTs)
                                updatedMeta[profileId] = AiKeyRevisionMetadata(
                                    profileId: profileId,
                                    keyRevision: rawRev,
                                    keyUpdatedAtMs: incomingTs
                                )
                                dirty = true
                            }
                        } else {
                            if hasExistingEpoch {
                                shouldRotate = true
                            }
                            let resolvedTs = incomingTs ?? fallbackNow
                            entries[revKey] = .string(rawRev)
                            entries[updatedKey] = .long(resolvedTs)
                            updatedMeta[profileId] = AiKeyRevisionMetadata(
                                profileId: profileId,
                                keyRevision: rawRev,
                                keyUpdatedAtMs: resolvedTs
                            )
                            dirty = true
                        }
                    }
                }

                // 2. Check remote `baseURL` or `protocolKind` drift.
                if signal.baseURL != nil || signal.protocolKind != nil {
                    let hashKey = Self.baseURLHashPreferenceKey(forProfileId: profileId)
                    let incomingHash = Self.canonicalBaseURLHash(
                        baseURL: signal.baseURL,
                        protocolKind: signal.protocolKind,
                        profileId: profileId
                    )
                    if case .string(let storedHash) = entries[hashKey] {
                        if storedHash != incomingHash {
                            shouldRotate = true
                            entries[hashKey] = .string(incomingHash)
                            dirty = true
                        }
                    } else {
                        if hasExistingEpoch,
                           profileId != AiProviderPresetCatalog.builtInDeepSeekProfileId {
                            shouldRotate = true
                        }
                        entries[hashKey] = .string(incomingHash)
                        dirty = true
                    }
                }

                if let incomingProtocol = signal.protocolKind {
                    let protoKey = Self.protocolKindPreferenceKey(forProfileId: profileId)
                    if case .string(let storedProto) = entries[protoKey] {
                        if storedProto != incomingProtocol.rawValue {
                            shouldRotate = true
                            entries[protoKey] = .string(incomingProtocol.rawValue)
                            dirty = true
                        }
                    } else {
                        entries[protoKey] = .string(incomingProtocol.rawValue)
                        dirty = true
                    }
                }

                if shouldRotate {
                    entries[epochKey] = .string(UUID().uuidString.lowercased())
                    rotatedIds.insert(profileId)
                    dirty = true
                }
            }

            if dirty {
                try writeCredentialPrefsLocked(entries)
            }

            if !rotatedIds.isEmpty {
                _revision &+= 1
                return (rotatedIds, updatedMeta, _revision, Array(observers.values))
            }
            return (rotatedIds, updatedMeta, _revision, [])
        }

        if !outcome.rotatedIds.isEmpty {
            diagnostics.record(.epochRotated)
            for observer in outcome.snapshot {
                observer(outcome.newRevision)
            }
        }

        return RemoteAiProfileSyncResult(
            rotatedProfileIds: outcome.rotatedIds,
            updatedKeyRevisions: outcome.updatedMeta
        )
    }

    // MARK: - AES-256 Master Key Vault Slots

    /// Loads an existing 256-bit master key from the vault without creating one if absent.
    /// Essential for fail-closed handling when encrypted artifacts exist without their master key.
    public func loadMasterKey(account: String) throws -> SymmetricKey? {
        guard !account.isEmpty else { throw AiKeyStoreError.vaultUnavailable }
        var data: Data?
        do {
            data = try vault.read(key: account)
        } catch {
            throw AiKeyStoreError.vaultUnavailable
        }
        defer {
            if var d = data {
                AiKeyCodec.scrub(&d)
            }
        }
        guard let keyData = data else {
            return nil
        }
        guard keyData.count == 32 else {
            throw AiKeyStoreError.vaultUnavailable
        }
        return SymmetricKey(data: keyData)
    }

    /// Loads an existing 256-bit master key or generates and stores a new one in the vault.
    public func loadOrCreateMasterKey(account: String) throws -> SymmetricKey {
        if let existing = try loadMasterKey(account: account) {
            return existing
        }
        let fresh = SymmetricKey(size: .bits256)
        var raw = fresh.withUnsafeBytes { Data($0) }
        defer { AiKeyCodec.scrub(&raw) }
        do {
            try vault.write(raw, forKey: account)
        } catch {
            throw AiKeyStoreError.failedWrite
        }
        return fresh
    }

    public func deleteMasterKey(account: String) throws {
        guard !account.isEmpty else { throw AiKeyStoreError.vaultUnavailable }
        do {
            try vault.delete(key: account)
        } catch {
            throw AiKeyStoreError.failedWrite
        }
    }

    // MARK: - Credential Epoch Persistence (`prefs/ai_credentials_v1.json`)

    private func readCredentialPrefsLocked() throws -> [String: PreferenceValue] {
        let data: Data?
        do {
            data = try DurableFileStore.readData(at: credentialsPrefsURL)
        } catch {
            throw AiKeyStoreError.failedWrite
        }
        guard let data else {
            return [:]
        }
        do {
            return try PreferencesCodec.decode(data)
        } catch {
            throw AiKeyStoreError.failedWrite
        }
    }

    private func writeCredentialPrefsLocked(_ entries: [String: PreferenceValue]) throws {
        let encoded: Data
        do {
            encoded = try PreferencesCodec.encode(entries)
        } catch {
            throw AiKeyStoreError.failedWrite
        }
        guard epochWriteHook(encoded, credentialsPrefsURL) else {
            throw AiKeyStoreError.failedWrite
        }
    }

    private static func isValidEpochUUID(_ value: String) -> Bool {
        guard value.count == 36, let parsed = UUID(uuidString: value) else { return false }
        return parsed.uuidString.lowercased() == value
    }

    private static func loadInitialSharedKeychainEnabled(
        from prefsURL: URL,
        hasSharedBackend: Bool
    ) -> Bool {
        guard hasSharedBackend,
              let data = try? DurableFileStore.readData(at: prefsURL),
              let entries = try? PreferencesCodec.decode(data),
              case .bool(let enabled) = entries[sharedKeychainSyncEnabledPrefKey] else {
            return false
        }
        return enabled
    }

    private static func extractKeyRevisionMetadata(
        from entries: [String: PreferenceValue],
        profileId: String
    ) -> AiKeyRevisionMetadata? {
        guard case .string(let rev) = entries[keyRevisionPreferenceKey(forProfileId: profileId)],
              !rev.isEmpty else {
            return nil
        }
        let updatedAt: Int64
        if case .long(let ts) = entries[keyUpdatedAtPreferenceKey(forProfileId: profileId)] {
            updatedAt = max(0, ts)
        } else {
            updatedAt = 0
        }
        return AiKeyRevisionMetadata(
            profileId: profileId,
            keyRevision: rev,
            keyUpdatedAtMs: updatedAt
        )
    }

    private static func canonicalBaseURLHash(
        baseURL: String?,
        protocolKind: AiProviderProtocol?,
        profileId: String
    ) -> String {
        let normalized: String
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId
            || protocolKind == .deepseekOfficial {
            normalized = normalizeBaseURLString(AiEndpointPolicy.deepSeekChatURLString)
        } else {
            let effective = baseURL ?? protocolKind?.defaultBaseURL ?? ""
            normalized = normalizeBaseURLString(effective)
        }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func normalizeBaseURLString(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return ""
        }
        var candidate = trimmed
        while candidate.count > 1 && candidate.hasSuffix("/") {
            candidate.removeLast()
        }
        if var components = URLComponents(string: candidate) {
            components.scheme = components.scheme?.lowercased()
            components.host = components.host?.lowercased()
            var path = components.path
            while path.count > 1 && path.hasSuffix("/") {
                path.removeLast()
            }
            if path == "/" {
                path = ""
            }
            components.path = path
            if let rendered = components.string, !rendered.isEmpty {
                return rendered
            }
        }
        return candidate.lowercased()
    }

    private func collectUnionProfileIdsLocked(
        explicit: [String],
        sharedBackend: any SharedAiKeychainBackend
    ) throws -> Set<String> {
        var ids = Set(explicit.filter { AiProviderProfile.isValidProfileId($0) })
        if let localAccounts = try? vault.allKeys() {
            for account in localAccounts {
                if let profileId = Self.profileId(fromLocalVaultAccount: account) {
                    ids.insert(profileId)
                }
            }
        }
        let sharedIds = try sharedBackend.allProfileIds()
        ids.formUnion(sharedIds.filter { AiProviderProfile.isValidProfileId($0) })
        return ids
    }

    private func readValidLocalKeyData(profileId: String) -> Data? {
        guard var data = try? vault.read(key: Self.apiKeyAccount(forProfileId: profileId)),
              !data.isEmpty else {
            return nil
        }
        var bytes = Array(data)
        defer { AiKeyCodec.scrub(&bytes) }
        guard AiKeyCodec.isValidBytes(bytes) else {
            AiKeyCodec.scrub(&data)
            return nil
        }
        return data
    }

    private func readValidSharedKeyData(
        profileId: String,
        sharedBackend: any SharedAiKeychainBackend
    ) throws -> Data? {
        guard var data = try sharedBackend.readKey(forProfileId: profileId),
              !data.isEmpty else {
            return nil
        }
        var bytes = Array(data)
        defer { AiKeyCodec.scrub(&bytes) }
        guard AiKeyCodec.isValidBytes(bytes) else {
            AiKeyCodec.scrub(&data)
            return nil
        }
        return data
    }

    private func detectConflictsLocked(
        profileIds: Set<String>,
        entries: [String: PreferenceValue],
        sharedBackend: any SharedAiKeychainBackend,
        sharedKeyUpdatedAtMs: [String: Int64]
    ) throws -> [SharedAiKeyConflict] {
        var conflicts: [SharedAiKeyConflict] = []
        for profileId in profileIds.sorted() {
            var localData = readValidLocalKeyData(profileId: profileId)
            var sharedData = try readValidSharedKeyData(profileId: profileId, sharedBackend: sharedBackend)
            defer {
                if localData != nil { AiKeyCodec.scrub(&localData!) }
                if sharedData != nil { AiKeyCodec.scrub(&sharedData!) }
            }
            guard let lData = localData, let sData = sharedData else { continue }
            var localBytes = Array(lData)
            var sharedBytes = Array(sData)
            defer {
                AiKeyCodec.scrub(&localBytes)
                AiKeyCodec.scrub(&sharedBytes)
            }
            guard localBytes != sharedBytes else { continue }

            let localUpdated = Self.extractKeyRevisionMetadata(from: entries, profileId: profileId)?.keyUpdatedAtMs
            conflicts.append(
                SharedAiKeyConflict(
                    profileId: profileId,
                    localMaskedHint: AiKeyCodec.maskedHint(for: localBytes),
                    sharedMaskedHint: AiKeyCodec.maskedHint(for: sharedBytes),
                    localKeyUpdatedAtMs: localUpdated,
                    sharedKeyUpdatedAtMs: sharedKeyUpdatedAtMs[profileId]
                )
            )
        }
        return conflicts
    }

    private func synchronizeNonConflictingKeysLocked(
        profileIds: Set<String>,
        entries: inout [String: PreferenceValue],
        sharedBackend: any SharedAiKeychainBackend
    ) throws -> Set<String> {
        var rotatedIds = Set<String>()
        let nowTimestamp = max(0, nowMs())

        for profileId in profileIds.sorted() {
            var localData = readValidLocalKeyData(profileId: profileId)
            var sharedData = try readValidSharedKeyData(profileId: profileId, sharedBackend: sharedBackend)
            defer {
                if localData != nil { AiKeyCodec.scrub(&localData!) }
                if sharedData != nil { AiKeyCodec.scrub(&sharedData!) }
            }

            if let lData = localData, sharedData == nil {
                try sharedBackend.writeKey(lData, forProfileId: profileId)
                let revKey = Self.keyRevisionPreferenceKey(forProfileId: profileId)
                let updatedKey = Self.keyUpdatedAtPreferenceKey(forProfileId: profileId)
                if entries[revKey] == nil {
                    entries[revKey] = .string(UUID().uuidString.lowercased())
                    entries[updatedKey] = .long(nowTimestamp)
                }
            } else if localData == nil, let sData = sharedData {
                do {
                    try vault.write(sData, forKey: Self.apiKeyAccount(forProfileId: profileId))
                } catch {
                    throw AiKeyStoreError.failedWrite
                }
                // Clear any stale local key revision so the adopted shared key's revision wins.
                entries.removeValue(forKey: Self.keyRevisionPreferenceKey(forProfileId: profileId))
                entries.removeValue(forKey: Self.keyUpdatedAtPreferenceKey(forProfileId: profileId))
                let epochKey = Self.epochPreferenceKey(forProfileId: profileId)
                if case .string(let existingEpoch) = entries[epochKey], Self.isValidEpochUUID(existingEpoch) {
                    entries[epochKey] = .string(UUID().uuidString.lowercased())
                    rotatedIds.insert(profileId)
                }
            }
        }
        return rotatedIds
    }
}
