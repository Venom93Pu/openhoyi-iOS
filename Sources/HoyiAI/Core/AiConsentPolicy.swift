import Foundation
import HoyiData

/// Tracks explicit user consent for outbound AI provider requests in the non-backed-up
/// `"ai_consent"` preference group.
public actor AiConsentPolicy {
    public static let preferenceGroup = "ai_consent"
    public static let currentVersion: Int32 = 1

    private let preferencesStore: PreferencesStore

    public init(preferencesStore: PreferencesStore) {
        self.preferencesStore = preferencesStore
    }

    public init(sandbox: StorageSandbox) {
        self.preferencesStore = PreferencesStore(sandbox: sandbox)
    }

    public func hasAcceptedConsent(forProfileId profileId: String) async throws -> Bool {
        guard AiProviderProfile.isValidProfileId(profileId) else { return false }
        let entries = try await preferencesStore.readEntries(group: Self.preferenceGroup)
        let key = versionKey(forProfileId: profileId)
        if case .int(let version) = entries[key] {
            return version >= Self.currentVersion
        }
        return false
    }

    public func recordConsent(
        forProfileId profileId: String,
        acceptedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) async throws {
        guard AiProviderProfile.isValidProfileId(profileId) else { return }
        var entries = try await preferencesStore.readEntries(group: Self.preferenceGroup)
        entries[versionKey(forProfileId: profileId)] = .int(Self.currentVersion)
        entries[timestampKey(forProfileId: profileId)] = .long(max(0, acceptedAtMs))
        try await preferencesStore.writeEntries(entries, group: Self.preferenceGroup)
    }

    public func revokeConsent(forProfileId profileId: String) async throws {
        guard AiProviderProfile.isValidProfileId(profileId) else { return }
        var entries = try await preferencesStore.readEntries(group: Self.preferenceGroup)
        entries.removeValue(forKey: versionKey(forProfileId: profileId))
        entries.removeValue(forKey: timestampKey(forProfileId: profileId))
        try await preferencesStore.writeEntries(entries, group: Self.preferenceGroup)
    }

    public func revokeAll() async throws {
        try await preferencesStore.writeEntries([:], group: Self.preferenceGroup)
    }

    private func versionKey(forProfileId profileId: String) -> String {
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
            return "version"
        }
        return "version_\(profileId)"
    }

    private func timestampKey(forProfileId profileId: String) -> String {
        if profileId == AiProviderPresetCatalog.builtInDeepSeekProfileId {
            return "accepted_at_ms"
        }
        return "accepted_at_ms_\(profileId)"
    }
}
