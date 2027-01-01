import Foundation
import HoyiData

/// Snapshot of the dual-gated automatic shot review authorization state (telemetry + opt-in visual Grant v2).
public struct ShotReviewAuthorizationSnapshot: Equatable, Sendable, CustomStringConvertible {
    public let enabledInPreferences: Bool
    public let boundProfileId: String?
    public let hasValidKeychainGrant: Bool
    public let epochMatches: Bool
    public let revocationUnconfirmed: Bool
    public let consentRevision: UInt64
    public let visualEnabledInPreferences: Bool
    public let boundBaseURL: String?
    public let hasValidVisualKeychainGrant: Bool
    public let baseURLMatches: Bool
    public let effectiveModelSupportsVision: Bool

    public var isAuthorized: Bool {
        !revocationUnconfirmed
            && enabledInPreferences
            && boundProfileId != nil
            && hasValidKeychainGrant
            && epochMatches
    }

    public var isVisualAuthorized: Bool {
        isAuthorized
            && visualEnabledInPreferences
            && hasValidVisualKeychainGrant
            && baseURLMatches
            && effectiveModelSupportsVision
    }

    public init(
        enabledInPreferences: Bool,
        boundProfileId: String?,
        hasValidKeychainGrant: Bool,
        epochMatches: Bool,
        revocationUnconfirmed: Bool,
        consentRevision: UInt64,
        visualEnabledInPreferences: Bool = false,
        boundBaseURL: String? = nil,
        hasValidVisualKeychainGrant: Bool = false,
        baseURLMatches: Bool = false,
        effectiveModelSupportsVision: Bool = false
    ) {
        self.enabledInPreferences = enabledInPreferences
        self.boundProfileId = boundProfileId
        self.hasValidKeychainGrant = hasValidKeychainGrant
        self.epochMatches = epochMatches
        self.revocationUnconfirmed = revocationUnconfirmed
        self.consentRevision = consentRevision
        self.visualEnabledInPreferences = visualEnabledInPreferences
        self.boundBaseURL = boundBaseURL
        self.hasValidVisualKeychainGrant = hasValidVisualKeychainGrant
        self.baseURLMatches = baseURLMatches
        self.effectiveModelSupportsVision = effectiveModelSupportsVision
    }

    public var description: String {
        "ShotReviewAuthorizationSnapshot(authorized=\(isAuthorized), visualAuthorized=\(isVisualAuthorized), revocationUnconfirmed=\(revocationUnconfirmed), consentRevision=\(consentRevision))"
    }
}

public enum ShotReviewPreferencesError: Error, Equatable, Sendable {
    case invalidProfileId
    case revocationUnconfirmedMustBeCleared
    case authorizationWriteFailed
    case revocationFailed
}

/// Dual-gated authorization store for automatic 3-line shot review (Grant v2, backward-compatible with v1):
/// 1. Non-backed-up preference group `prefs/ai_automatic_shot_review_setting_v1.json`
///    bound to the target review Profile's `credentialEpoch` (and `bound_base_url` when visual is enabled).
/// 2. Keychain / `CredentialVault` slot `ai.auto_shot_review.grant.v1` storing a v1 or v2 JSON grant:
///    - Telemetry grant binds `(profileId, credentialEpoch)`.
///    - Opt-in visual auto-review grant (`version == 2`, `visualAuthorized == true`) additionally binds
///      `normalizedBaseURL` and requires vision capability on the effective shot-review model.
///
/// Key decoupling & safety invariants:
/// - Both telemetry and visual default to OFF; legacy v1 grants decode with `visualAuthorized == false`.
/// - Normal active chat model/provider switches (`AiKeyStore.notifyActiveSelectionChanged()`)
///   do NOT rotate `credentialEpoch`, so existing telemetry authorization stays intact.
/// - Switching `shotReviewProfileId`, editing `baseURL`, rotating the API key (`credentialEpoch`),
///   or switching to a text-only model immediately invalidates/resets `visualAuthorized` to `false`.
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
    private static let keyVisualEnabled = "visual_enabled"
    private static let keyBoundBaseURL = "bound_base_url"
    private static let keyRevocationUnconfirmed = "revocation_unconfirmed"
    private static let keyUpdatedAtMs = "updated_at_ms"

    private struct KeychainGrantPayload: Codable, Equatable, Sendable {
        let version: Int
        let profileId: String
        let epoch: String
        let visualAuthorized: Bool
        let normalizedBaseURL: String?

        init(
            version: Int,
            profileId: String,
            epoch: String,
            visualAuthorized: Bool = false,
            normalizedBaseURL: String? = nil
        ) {
            self.version = version
            self.profileId = profileId
            self.epoch = epoch
            self.visualAuthorized = visualAuthorized
            self.normalizedBaseURL = normalizedBaseURL
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let version = try container.decode(Int.self, forKey: .version)
            self.version = version
            self.profileId = try container.decode(String.self, forKey: .profileId)
            self.epoch = try container.decode(String.self, forKey: .epoch)
            if version >= 2 {
                self.visualAuthorized = try container.decodeIfPresent(Bool.self, forKey: .visualAuthorized) ?? false
                self.normalizedBaseURL = try container.decodeIfPresent(String.self, forKey: .normalizedBaseURL)
            } else {
                self.visualAuthorized = false
                self.normalizedBaseURL = nil
            }
        }
    }

    public static let revocationWarningZh = "自动单杯点评撤销未完全确认，出于隐私保护已暂停自动点评，请点击重试撤销。"
    public static let revocationWarningEn = "Automatic shot review revocation could not be confirmed across both secure stores. Automatic reviews remain paused; please retry revocation."

    public static func normalizedBaseURL(for profile: AiProviderProfile) -> String {
        let raw: String
        switch profile.protocolKind {
        case .deepseekOfficial:
            raw = AiEndpointPolicy.deepSeekChatURLString
        case .openAICompatible, .anthropicNative, .geminiNative:
            raw = profile.effectiveBaseURL ?? profile.protocolKind.defaultBaseURL ?? ""
        }
        return normalizeBaseURLString(raw)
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

    /// Evaluates the dual-gate telemetry authorization status for either an explicit target profile ID
    /// or the currently bound profile. Because no live `AiProviderProfile` (and its current `baseURL` /
    /// vision capability) is supplied here, visual authorization fails closed (`isVisualAuthorized == false`);
    /// call `snapshot(forProfile:)` or `isVisualAuthorized(forProfile:)` to evaluate visual opt-in.
    public func snapshot(forProfileId expectedProfileId: String? = nil) async -> ShotReviewAuthorizationSnapshot {
        await evaluateSnapshot(expectedProfileId: expectedProfileId, profile: nil)
    }

    /// Evaluates both telemetry and opt-in visual authorization against a live `AiProviderProfile`,
    /// strictly verifying `(profile.id, normalizedBaseURL(for: profile), credentialEpoch)` and effective
    /// shot-review vision capability. Automatically clears stale visual authorization if the bound
    /// profile's endpoint or vision capability changed.
    public func snapshot(forProfile profile: AiProviderProfile) async -> ShotReviewAuthorizationSnapshot {
        await evaluateSnapshot(expectedProfileId: profile.id, profile: profile)
    }

    public func isAuthorized(forProfileId profileId: String) async -> Bool {
        await snapshot(forProfileId: profileId).isAuthorized
    }

    public func isVisualAuthorized(forProfile profile: AiProviderProfile) async -> Bool {
        await snapshot(forProfile: profile).isVisualAuthorized
    }

    /// Grants dual telemetry authorization bound specifically to `profileId` and its current `credentialEpoch`.
    /// Explicitly leaves opt-in visual auto-review disabled (`visualAuthorized == false`) until `enableVisual(forProfile:)` is granted.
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

        let payload = KeychainGrantPayload(
            version: 2,
            profileId: profileId,
            epoch: epoch,
            visualAuthorized: false,
            normalizedBaseURL: nil
        )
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
            Self.keyVisualEnabled: .bool(false),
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

    /// Grants opt-in visual auto-review authorization (Grant v2) bound to `(profile.id, normalizedBaseURL, credentialEpoch)`.
    /// Requires active telemetry authorization on `profile.id`, `!revocationUnconfirmed`, and a vision-capable
    /// effective shot-review model.
    @discardableResult
    public func enableVisual(forProfile profile: AiProviderProfile) async throws -> ShotReviewAuthorizationSnapshot {
        guard AiProviderProfile.isValidProfileId(profile.id) else {
            throw ShotReviewPreferencesError.invalidProfileId
        }
        if await isRevocationUnconfirmed() {
            throw ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared
        }

        let telemetrySnapshot = await snapshot(forProfileId: profile.id)
        guard telemetrySnapshot.isAuthorized else {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let effectiveModelId = AiModelPolicy.effectiveShotReviewModelId(for: profile)
        guard AiModelPolicy.supportsVision(for: profile, modelId: effectiveModelId) else {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let normalizedBase = Self.normalizedBaseURL(for: profile)
        guard !normalizedBase.isEmpty else {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let epoch: String
        do {
            epoch = try keyStore.credentialEpoch(forProfileId: profile.id)
        } catch {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let previousGrantBytes = try? vault.read(key: Self.grantAccount)
        let payload = KeychainGrantPayload(
            version: 2,
            profileId: profile.id,
            epoch: epoch,
            visualAuthorized: true,
            normalizedBaseURL: normalizedBase
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let encodedGrant = try encoder.encode(payload)
            try vault.write(encodedGrant, forKey: Self.grantAccount)
        } catch {
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let entries: [String: PreferenceValue] = [
            Self.keyEnabled: .bool(true),
            Self.keyBoundProfileId: .string(profile.id),
            Self.keyBoundEpoch: .string(epoch),
            Self.keyVisualEnabled: .bool(true),
            Self.keyBoundBaseURL: .string(normalizedBase),
            Self.keyRevocationUnconfirmed: .bool(false),
            Self.keyUpdatedAtMs: .long(max(0, nowMs())),
        ]
        do {
            try await writePreferenceEntries(entries)
        } catch {
            // Roll back Keychain grant to its prior telemetry-only state.
            do {
                if let previousGrantBytes, !previousGrantBytes.isEmpty {
                    try vault.write(previousGrantBytes, forKey: Self.grantAccount)
                } else {
                    try vault.delete(key: Self.grantAccount)
                }
            } catch {
                inMemoryRevocationUnconfirmed = true
            }
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        inMemoryRevocationUnconfirmed = false
        _consentRevision &+= 1
        return await snapshot(forProfile: profile)
    }

    /// Revokes opt-in visual auto-review authorization while preserving any active telemetry grant.
    /// Immediately bumps `consentRevision`; if clearing either Keychain or preferences fails, latches
    /// `revocationUnconfirmed = true` and throws `.revocationFailed`.
    @discardableResult
    public func disableVisual() async throws -> ShotReviewAuthorizationSnapshot {
        _consentRevision &+= 1

        let existingEntries = (try? await preferencesStore.readEntries(group: Self.preferenceGroup)) ?? [:]
        let prefEnabled: Bool
        if case .bool(let flag) = existingEntries[Self.keyEnabled] {
            prefEnabled = flag
        } else {
            prefEnabled = false
        }
        let boundProfileId: String?
        if case .string(let pid) = existingEntries[Self.keyBoundProfileId],
           AiProviderProfile.isValidProfileId(pid) {
            boundProfileId = pid
        } else {
            boundProfileId = nil
        }
        let boundEpoch: String?
        if case .string(let ep) = existingEntries[Self.keyBoundEpoch], !ep.isEmpty {
            boundEpoch = ep
        } else {
            boundEpoch = nil
        }

        var keychainUpdated = false
        do {
            if let grant = readKeychainGrant() {
                if prefEnabled, let boundProfileId, let boundEpoch,
                   grant.profileId == boundProfileId, grant.epoch == boundEpoch {
                    let downgraded = KeychainGrantPayload(
                        version: 2,
                        profileId: grant.profileId,
                        epoch: grant.epoch,
                        visualAuthorized: false,
                        normalizedBaseURL: nil
                    )
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    let encoded = try encoder.encode(downgraded)
                    try vault.write(encoded, forKey: Self.grantAccount)
                } else {
                    try vault.delete(key: Self.grantAccount)
                }
            }
            keychainUpdated = true
        } catch {
            keychainUpdated = false
        }

        var prefsEntries: [String: PreferenceValue] = [
            Self.keyEnabled: .bool(prefEnabled && keychainUpdated),
            Self.keyVisualEnabled: .bool(false),
            Self.keyRevocationUnconfirmed: .bool(!keychainUpdated),
            Self.keyUpdatedAtMs: .long(max(0, nowMs())),
        ]
        if let boundProfileId {
            prefsEntries[Self.keyBoundProfileId] = .string(boundProfileId)
        }
        if let boundEpoch {
            prefsEntries[Self.keyBoundEpoch] = .string(boundEpoch)
        }

        var prefsCleared = false
        do {
            try await writePreferenceEntries(prefsEntries)
            prefsCleared = true
        } catch {
            prefsCleared = false
        }

        if !keychainUpdated || !prefsCleared {
            inMemoryRevocationUnconfirmed = true
            throw ShotReviewPreferencesError.revocationFailed
        }

        inMemoryRevocationUnconfirmed = false
        return await snapshot(forProfileId: boundProfileId)
    }

    /// Revokes BOTH the Keychain grant (telemetry + visual) and the preference gate.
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
            Self.keyVisualEnabled: .bool(false),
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

    private func evaluateSnapshot(
        expectedProfileId: String?,
        profile: AiProviderProfile?
    ) async -> ShotReviewAuthorizationSnapshot {
        let entries = (try? await preferencesStore.readEntries(group: Self.preferenceGroup)) ?? [:]

        let prefEnabled: Bool
        if case .bool(let flag) = entries[Self.keyEnabled] {
            prefEnabled = flag
        } else {
            prefEnabled = false
        }

        let prefVisualEnabled: Bool
        if case .bool(let flag) = entries[Self.keyVisualEnabled] {
            prefVisualEnabled = flag
        } else {
            prefVisualEnabled = false
        }

        let prefRevocationUnconfirmed: Bool
        if case .bool(let flag) = entries[Self.keyRevocationUnconfirmed] {
            prefRevocationUnconfirmed = flag
        } else {
            prefRevocationUnconfirmed = false
        }
        var effectiveRevocationUnconfirmed = inMemoryRevocationUnconfirmed || prefRevocationUnconfirmed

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

        let boundBaseURL: String?
        if case .string(let rawBase) = entries[Self.keyBoundBaseURL] {
            let normalized = Self.normalizeBaseURLString(rawBase)
            boundBaseURL = normalized.isEmpty ? nil : normalized
        } else {
            boundBaseURL = nil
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
           (grant.version == 1 || grant.version == 2),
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

        let effectiveModelSupportsVision: Bool
        let baseURLMatches: Bool
        var hasValidVisualGrant: Bool
        var effectiveVisualEnabled = prefVisualEnabled && profileMatchesTarget
        var effectiveBoundBaseURL = boundBaseURL

        if let profile {
            let effectiveModelId = AiModelPolicy.effectiveShotReviewModelId(for: profile)
            effectiveModelSupportsVision = AiModelPolicy.supportsVision(for: profile, modelId: effectiveModelId)
            let liveNormalizedBase = Self.normalizedBaseURL(for: profile)
            if let grant,
               hasValidGrant,
               grant.version == 2,
               grant.visualAuthorized,
               let grantBase = grant.normalizedBaseURL,
               !grantBase.isEmpty,
               let boundBaseURL,
               grantBase == boundBaseURL {
                hasValidVisualGrant = true
                baseURLMatches = (!liveNormalizedBase.isEmpty && grantBase == liveNormalizedBase)
            } else {
                hasValidVisualGrant = false
                baseURLMatches = false
            }

            // Auto-reset persisted visual grant when the bound profile's endpoint, epoch, or vision capability drifted,
            // ensuring reverting baseURL later cannot resurrect a stale visual opt-in without re-consent.
            // If clearing Keychain or preferences fails, latch revocationUnconfirmed alarm semantics.
            if profileMatchesTarget,
               !effectiveRevocationUnconfirmed,
               (prefVisualEnabled || grant?.visualAuthorized == true),
               (!baseURLMatches || !effectiveModelSupportsVision || !epochMatches) {
                let clearedCleanly = await clearStaleVisualAuthorizationLocked(
                    prefEnabled: prefEnabled,
                    boundProfileId: boundProfileId,
                    boundEpoch: boundEpoch,
                    grant: grant
                )
                if !clearedCleanly {
                    effectiveRevocationUnconfirmed = true
                }
                effectiveVisualEnabled = false
                effectiveBoundBaseURL = nil
                hasValidVisualGrant = false
            }
        } else {
            effectiveModelSupportsVision = false
            baseURLMatches = false
            if let grant,
               hasValidGrant,
               grant.version == 2,
               grant.visualAuthorized,
               let grantBase = grant.normalizedBaseURL,
               !grantBase.isEmpty,
               let boundBaseURL,
               grantBase == boundBaseURL {
                hasValidVisualGrant = true
            } else {
                hasValidVisualGrant = false
            }
        }

        return ShotReviewAuthorizationSnapshot(
            enabledInPreferences: prefEnabled && profileMatchesTarget,
            boundProfileId: boundProfileId,
            hasValidKeychainGrant: hasValidGrant,
            epochMatches: epochMatches,
            revocationUnconfirmed: effectiveRevocationUnconfirmed,
            consentRevision: _consentRevision,
            visualEnabledInPreferences: effectiveVisualEnabled,
            boundBaseURL: effectiveBoundBaseURL,
            hasValidVisualKeychainGrant: hasValidVisualGrant,
            baseURLMatches: baseURLMatches,
            effectiveModelSupportsVision: effectiveModelSupportsVision
        )
    }

    private func clearStaleVisualAuthorizationLocked(
        prefEnabled: Bool,
        boundProfileId: String?,
        boundEpoch: String?,
        grant: KeychainGrantPayload?
    ) async -> Bool {
        _consentRevision &+= 1

        var keychainCleared = false
        if let grant {
            let downgraded = KeychainGrantPayload(
                version: 2,
                profileId: grant.profileId,
                epoch: grant.epoch,
                visualAuthorized: false,
                normalizedBaseURL: nil
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                let encoded = try encoder.encode(downgraded)
                try vault.write(encoded, forKey: Self.grantAccount)
                keychainCleared = true
            } catch {
                keychainCleared = false
            }
        } else {
            keychainCleared = true
        }

        var prefsEntries: [String: PreferenceValue] = [
            Self.keyEnabled: .bool(prefEnabled && keychainCleared),
            Self.keyVisualEnabled: .bool(false),
            Self.keyRevocationUnconfirmed: .bool(!keychainCleared),
            Self.keyUpdatedAtMs: .long(max(0, nowMs())),
        ]
        if let boundProfileId {
            prefsEntries[Self.keyBoundProfileId] = .string(boundProfileId)
        }
        if let boundEpoch {
            prefsEntries[Self.keyBoundEpoch] = .string(boundEpoch)
        }

        var prefsCleared = false
        do {
            try await writePreferenceEntries(prefsEntries)
            prefsCleared = true
        } catch {
            prefsCleared = false
        }

        if !keychainCleared || !prefsCleared {
            inMemoryRevocationUnconfirmed = true
            return false
        }
        return true
    }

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
