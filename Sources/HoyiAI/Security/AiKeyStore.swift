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

    public static func apiKeyAccount(forProfileId profileId: String) -> String {
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
            return defaultDeepSeekKeychainAccount
        }
        return "ai.provider.\(profileId).api_key.v1"
    }

    public static func epochPreferenceKey(forProfileId profileId: String) -> String {
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
            return "epoch"
        }
        return "epoch_\(profileId)"
    }

    private let lock = NSLock()
    private let vault: any CredentialVault
    private let credentialsPrefsURL: URL
    private let diagnostics: AiDiagnosticRecorder
    private let epochWriteHook: @Sendable (Data, URL) -> Bool

    private var _revision: UInt64 = 1
    private var observers: [UUID: @Sendable (UInt64) -> Void] = [:]

    public init(
        vault: any CredentialVault,
        preferencesDirectory: URL,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder()
    ) {
        self.vault = vault
        self.credentialsPrefsURL = preferencesDirectory.standardizedFileURL
            .appendingPathComponent("\(Self.credentialsPrefsGroup).json")
        self.diagnostics = diagnostics
        self.epochWriteHook = { data, url in
            DurableFileStore.writeAtomicDurable(data: data, to: url)
        }
    }

    public convenience init(
        sandbox: StorageSandbox,
        vault: (any CredentialVault)? = nil,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder()
    ) {
        self.init(
            vault: vault ?? sandbox.makeCredentialVault(),
            preferencesDirectory: sandbox.preferencesDirectory,
            diagnostics: diagnostics
        )
    }

    internal init(
        vault: any CredentialVault,
        preferencesDirectory: URL,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        epochWriteHook: @escaping @Sendable (Data, URL) -> Bool
    ) {
        self.vault = vault
        self.credentialsPrefsURL = preferencesDirectory.standardizedFileURL
            .appendingPathComponent("\(Self.credentialsPrefsGroup).json")
        self.diagnostics = diagnostics
        self.epochWriteHook = epochWriteHook
    }

    public var description: String {
        "AiKeyStore(revision=\(revision))"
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
        let account = Self.apiKeyAccount(forProfileId: profileId)
        guard var data = try? vault.read(key: account) else {
            return false
        }
        defer { AiKeyCodec.scrub(&data) }
        return !data.isEmpty && AiKeyCodec.isValidBytes(Array(data))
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

    /// Saves a validated API key into the profile's isolated vault slot, rotates ONLY that
    /// profile's `credentialEpoch`, increments `revision`, and notifies observers outside lock.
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
            let key = Self.epochPreferenceKey(forProfileId: profileId)
            let newEpoch = UUID().uuidString.lowercased()
            entries[key] = .string(newEpoch)
            try writeCredentialPrefsLocked(entries)

            do {
                try vault.write(keyData, forKey: Self.apiKeyAccount(forProfileId: profileId))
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

    /// Deletes the API key from the profile's isolated vault slot, rotates ONLY that profile's
    /// `credentialEpoch`, increments `revision`, and notifies observers outside lock.
    @discardableResult
    public func delete(forProfileId profileId: String) throws -> UInt64 {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw AiKeyStoreError.invalidProfileId
        }

        let (newRevision, snapshot) = try lock.withLock { () -> (UInt64, [@Sendable (UInt64) -> Void]) in
            do {
                try vault.delete(key: Self.apiKeyAccount(forProfileId: profileId))
            } catch {
                throw AiKeyStoreError.failedWrite
            }

            var entries = try readCredentialPrefsLocked()
            let key = Self.epochPreferenceKey(forProfileId: profileId)
            entries[key] = .string(UUID().uuidString.lowercased())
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

        let account = Self.apiKeyAccount(forProfileId: profileId)
        var rawData: Data?
        do {
            rawData = try vault.read(key: account)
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
}
