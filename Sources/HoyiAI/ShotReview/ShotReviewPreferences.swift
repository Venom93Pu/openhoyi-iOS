import Foundation
import HoyiData

/// Snapshot of the dual-gated automatic shot review authorization state.
public struct ShotReviewAuthorizationSnapshot: Equatable, Sendable, CustomStringConvertible {
    public let enabledInPreferences: Bool
    public let boundProfileId: String?
    public let hasValidKeychainGrant: Bool
    public let epochMatches: Bool
    public let revocationUnconfirmed: Bool
    public let consentRevision: UInt64

    public var isAuthorized: Bool {
        !revocationUnconfirmed
            && enabledInPreferences
            && boundProfileId != nil
            && hasValidKeychainGrant
            && epochMatches
    }

    public init(
        enabledInPreferences: Bool,
        boundProfileId: String?,
        hasValidKeychainGrant: Bool,
        epochMatches: Bool,
        revocationUnconfirmed: Bool,
        consentRevision: UInt64
    ) {
        self.enabledInPreferences = enabledInPreferences
        self.boundProfileId = boundProfileId
        self.hasValidKeychainGrant = hasValidKeychainGrant
        self.epochMatches = epochMatches
        self.revocationUnconfirmed = revocationUnconfirmed
        self.consentRevision = consentRevision
    }

    public var description: String {
        "ShotReviewAuthorizationSnapshot(authorized=\(isAuthorized), revocationUnconfirmed=\(revocationUnconfirmed), consentRevision=\(consentRevision))"
    }
}

public enum ShotReviewPreferencesError: Error, Equatable, Sendable {
    case invalidProfileId
    case revocationUnconfirmedMustBeCleared
    case authorizationWriteFailed
    case revocationFailed
}

/// Dual-gated authorization store for automatic 3-line shot review:
/// 1. Non-backed-up preference group `prefs/ai_automatic_shot_review_setting_v1.json`
///    bound to the target review Profile's `credentialEpoch`.
/// 2. Keychain / `CredentialVault` slot `ai.auto_shot_review.grant.v1` bound to the exact
///    `(profileId, credentialEpoch)` pair.
///
/// Key decoupling & safety invariants:
/// - Default is OFF.
/// - Normal active chat model/provider switches (`AiKeyStore.notifyActiveSelectionChanged()`)
///   do NOT rotate `credentialEpoch`, so existing authorization stays 100% intact.
/// - Saving/deleting the bound review Profile's API key or editing its `baseURL` rotates ONLY
///   that profile's `credentialEpoch`, immediately invalidating the bound grant while leaving
///   unrelated profiles unaffected.
/// - If revoking either the Keychain grant or preference file fails, sets
///   `revocationUnconfirmed = true` (forcing an alarm-red persistent warning and blocking
///   re-authorization until `retryRevocation()` clears both stores cleanly).
/// - Maintains a process-monotonic `consentRevision: UInt64` checked before every ledger write.
public actor ShotReviewPreferences {
    public static let preferenceGroup = "ai_automatic_shot_review_setting_v1"
    public static let grantAccount = AiKeyStore.autoShotReviewGrantAccount

    private static let keyEnabled = "enabled"
    private static let keyBoundProfileId = "bound_profile_id"
    private static let keyBoundEpoch = "bound_epoch"
    private static let keyRevocationUnconfirmed = "revocation_unconfirmed"
    private static let keyUpdatedAtMs = "updated_at_ms"

    private struct KeychainGrantPayload: Codable, Equatable, Sendable {
        let version: Int
        let profileId: String
        let epoch: String
    }

    public static let revocationWarningZh = "自动单杯点评撤销未完全确认，出于隐私保护已暂停自动点评，请点击重试撤销。"
    public static let revocationWarningEn = "Automatic shot review revocation could not be confirmed across both secure stores. Automatic reviews remain paused; please retry revocation."

    private let preferencesStore: PreferencesStore
    private let vault: any CredentialVault
    private let keyStore: AiKeyStore
    private let nowMs: @Sendable () -> Int64
    private let prefsWriter: (@Sendable ([String: PreferenceValue]) async throws -> Void)?

    private var _consentRevision: UInt64 = 1
    private var inMemoryRevocationUnconfirmed: Bool = false

    public init(
        preferencesStore: PreferencesStore,
        vault: any CredentialVault,
        keyStore: AiKeyStore,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.preferencesStore = preferencesStore
        self.vault = vault
        self.keyStore = keyStore
        self.nowMs = nowMs
        self.prefsWriter = nil
    }

    public init(
        sandbox: StorageSandbox,
        vault: any CredentialVault,
        keyStore: AiKeyStore,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.init(
            preferencesStore: PreferencesStore(sandbox: sandbox),
            vault: vault,
            keyStore: keyStore,
            nowMs: nowMs
        )
    }

    internal init(
        preferencesStore: PreferencesStore,
        vault: any CredentialVault,
        keyStore: AiKeyStore,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        prefsWriter: (@Sendable ([String: PreferenceValue]) async throws -> Void)?
    ) {
        self.preferencesStore = preferencesStore
        self.vault = vault
        self.keyStore = keyStore
        self.nowMs = nowMs
        self.prefsWriter = prefsWriter
    }

    public func currentConsentRevision() -> UInt64 {
        _consentRevision
    }

    @discardableResult
    public func bumpConsentRevision() -> UInt64 {
        _consentRevision &+= 1
        return _consentRevision
    }

    public func isRevocationUnconfirmed() async -> Bool {
        if inMemoryRevocationUnconfirmed {
            return true
        }
        guard let entries = try? await preferencesStore.readEntries(group: Self.preferenceGroup) else {
            return false
        }
        if case .bool(let flag) = entries[Self.keyRevocationUnconfirmed] {
            return flag
        }
        return false
    }

    /// Evaluates the full dual-gate authorization status for either an explicit target profile
    /// or the currently bound profile.
    public func snapshot(forProfileId expectedProfileId: String? = nil) async -> ShotReviewAuthorizationSnapshot {
        let entries = (try? await preferencesStore.readEntries(group: Self.preferenceGroup)) ?? [:]

        let prefEnabled: Bool
        if case .bool(let flag) = entries[Self.keyEnabled] {
            prefEnabled = flag
        } else {
            prefEnabled = false
        }

        let prefRevocationUnconfirmed: Bool
        if case .bool(let flag) = entries[Self.keyRevocationUnconfirmed] {
            prefRevocationUnconfirmed = flag
        } else {
            prefRevocationUnconfirmed = false
        }
        let revocationUnconfirmed = inMemoryRevocationUnconfirmed || prefRevocationUnconfirmed

        let boundProfileId: String?
        if case .string(let pid) = entries[Self.keyBoundProfileId],
           AiProviderProfile.isValidProfileId(pid) {
            boundProfileId = pid
        } else {
            boundProfileId = nil
        }

        let boundEpoch: String?
        if case .string(let ep) = entries[Self.keyBoundEpoch], !ep.isEmpty {
            boundEpoch = ep
        } else {
            boundEpoch = nil
        }

        let grant = readKeychainGrant()
        let profileMatchesTarget: Bool
        if let expectedProfileId {
            profileMatchesTarget = (boundProfileId == expectedProfileId)
        } else {
            profileMatchesTarget = (boundProfileId != nil)
        }

        let hasValidGrant: Bool
        if let grant,
           let boundProfileId,
           let boundEpoch,
           profileMatchesTarget,
           grant.version == 1,
           grant.profileId == boundProfileId,
           grant.epoch == boundEpoch {
            hasValidGrant = true
        } else {
            hasValidGrant = false
        }

        let epochMatches: Bool
        if let boundProfileId,
           let boundEpoch,
           let liveEpoch = keyStore.currentCredentialEpochIfPresent(forProfileId: boundProfileId) {
            epochMatches = (liveEpoch == boundEpoch)
        } else {
            epochMatches = false
        }

        return ShotReviewAuthorizationSnapshot(
            enabledInPreferences: prefEnabled && profileMatchesTarget,
            boundProfileId: boundProfileId,
            hasValidKeychainGrant: hasValidGrant,
            epochMatches: epochMatches,
            revocationUnconfirmed: revocationUnconfirmed,
            consentRevision: _consentRevision
        )
    }

    public func isAuthorized(forProfileId profileId: String) async -> Bool {
        await snapshot(forProfileId: profileId).isAuthorized
    }

    /// Grants dual authorization bound specifically to `profileId` and its current `credentialEpoch`.
    @discardableResult
    public func enable(forProfileId profileId: String) async throws -> ShotReviewAuthorizationSnapshot {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw ShotReviewPreferencesError.invalidProfileId
        }
        if await isRevocationUnconfirmed() {
            throw ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared
        }

        let epoch: String
        do {
            epoch = try keyStore.credentialEpoch(forProfileId: profileId)
        } catch {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let payload = KeychainGrantPayload(version: 1, profileId: profileId, epoch: epoch)
        let encodedGrant: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encodedGrant = try encoder.encode(payload)
            try vault.write(encodedGrant, forKey: Self.grantAccount)
        } catch {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let entries: [String: PreferenceValue] = [
            Self.keyEnabled: .bool(true),
            Self.keyBoundProfileId: .string(profileId),
            Self.keyBoundEpoch: .string(epoch),
            Self.keyRevocationUnconfirmed: .bool(false),
            Self.keyUpdatedAtMs: .long(max(0, nowMs())),
        ]
        do {
            try await writePreferenceEntries(entries)
        } catch {
            // Roll back Keychain grant so half-authorized state is never left behind.
            do {
                try vault.delete(key: Self.grantAccount)
            } catch {
                inMemoryRevocationUnconfirmed = true
            }
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        inMemoryRevocationUnconfirmed = false
        _consentRevision &+= 1
        return await snapshot(forProfileId: profileId)
    }

    /// Revokes BOTH the Keychain grant and the preference gate.
    ///
    /// - Immediately increments `consentRevision` before touching storage so any in-flight review aborts.
    /// - If EITHER Keychain deletion OR preference clearing fails, marks `revocationUnconfirmed = true`
    ///   (persisted when prefs are writable, and always latched in memory) and throws `.revocationFailed`.
    @discardableResult
    public func disable() async throws -> ShotReviewAuthorizationSnapshot {
        _consentRevision &+= 1

        var keychainDeleted = false
        do {
            try vault.delete(key: Self.grantAccount)
            keychainDeleted = true
        } catch {
            keychainDeleted = false
        }

        let prefsEntries: [String: PreferenceValue] = [
            Self.keyEnabled: .bool(false),
            Self.keyRevocationUnconfirmed: .bool(!keychainDeleted),
            Self.keyUpdatedAtMs: .long(max(0, nowMs())),
        ]
        var prefsCleared = false
        do {
            try await writePreferenceEntries(prefsEntries)
            prefsCleared = true
        } catch {
            prefsCleared = false
        }

        if !keychainDeleted || !prefsCleared {
            inMemoryRevocationUnconfirmed = true
            throw ShotReviewPreferencesError.revocationFailed
        }

        inMemoryRevocationUnconfirmed = false
        return await snapshot()
    }

    /// Retries dual revocation to clear a prior `revocationUnconfirmed == true` alarm-red state.
    @discardableResult
    public func retryRevocation() async throws -> ShotReviewAuthorizationSnapshot {
        try await disable()
    }

    // MARK: - Helpers

    private func writePreferenceEntries(_ entries: [String: PreferenceValue]) async throws {
        if let prefsWriter {
            try await prefsWriter(entries)
        } else {
            try await preferencesStore.writeEntries(entries, group: Self.preferenceGroup)
        }
    }

    private func readKeychainGrant() -> KeychainGrantPayload? {
        guard let data = try? vault.read(key: Self.grantAccount),
              !data.isEmpty,
              let payload = try? JSONDecoder().decode(KeychainGrantPayload.self, from: data) else {
            return nil
        }
        return payload
    }
}
