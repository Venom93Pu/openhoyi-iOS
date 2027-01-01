import Foundation
import Security
import Testing
@testable import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiSession

@Suite("Track 2 Wave 1: Paid iCloud Config Templates, Shared AiKeychain Bridge & Grant v2 Invalidation")
struct SharedAiKeychainBridgeTests {
    // MARK: - Helpers

    private final class SpySharedAiKeychainBackend: SharedAiKeychainBackend, @unchecked Sendable {
        private let inner: InMemorySharedAiKeychainBackend
        private let lock = NSLock()
        private var _deletedProfileIds: [String] = []
        private var _writeCount: Int = 0

        init(initialKeys: [String: String] = [:]) {
            self.inner = InMemorySharedAiKeychainBackend(initialKeys: initialKeys)
        }

        var deletedProfileIds: [String] {
            lock.withLock { _deletedProfileIds }
        }

        var writeCount: Int {
            lock.withLock { _writeCount }
        }

        func readKey(forProfileId profileId: String) throws -> Data? {
            try inner.readKey(forProfileId: profileId)
        }

        func writeKey(_ value: Data, forProfileId profileId: String) throws {
            try inner.writeKey(value, forProfileId: profileId)
            lock.withLock { _writeCount += 1 }
        }

        func deleteKey(forProfileId profileId: String) throws {
            lock.withLock { _deletedProfileIds.append(profileId) }
            try inner.deleteKey(forProfileId: profileId)
        }

        func allProfileIds() throws -> Set<String> {
            try inner.allProfileIds()
        }
    }

    private final class ClockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64

        init(_ initial: Int64) {
            self.value = initial
        }

        func now() -> Int64 {
            lock.withLock { value }
        }

        func set(_ next: Int64) {
            lock.withLock { value = next }
        }
    }

    private func makeSandbox(mode: AppRuntimeMode = .mock) throws -> (base: URL, sandbox: StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-kc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: base,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HoyiAITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    // MARK: - 1. Config & Entitlement Templates (Task 1.1)

    @Test("configTemplatesDeclareSafePlaceholdersPrivateUbiquityAndPreservedInfoPlistKeys")
    func configTemplatesDeclareSafePlaceholdersPrivateUbiquityAndPreservedInfoPlistKeys() throws {
        let root = repoRootURL()

        // 1. Config/App.xcconfig: placeholders MUST sit BEFORE `#include? "LocalSigning.xcconfig"`.
        let appXcconfig = try String(
            contentsOf: root.appendingPathComponent("Config/App.xcconfig"),
            encoding: .utf8
        )
        let includeRange = try #require(appXcconfig.range(of: #"#include? "LocalSigning.xcconfig""#))
        let icloudRange = try #require(appXcconfig.range(of: "OPENHOYI_SHARED_ICLOUD_CONTAINER = iCloud.com.example.coffeehub"))
        let appGroupRange = try #require(appXcconfig.range(of: "OPENHOYI_SHARED_APP_GROUP = group.com.example.coffeehub"))
        let keychainRange = try #require(appXcconfig.range(of: "OPENHOYI_SHARED_KEYCHAIN_GROUP = com.example.coffeehub.ai"))
        #expect(icloudRange.upperBound < includeRange.lowerBound)
        #expect(appGroupRange.upperBound < includeRange.lowerBound)
        #expect(keychainRange.upperBound < includeRange.lowerBound)

        // 2. Config/LocalSigning.xcconfig.example documents all 3 optional overrides without real Team IDs.
        let localExample = try String(
            contentsOf: root.appendingPathComponent("Config/LocalSigning.xcconfig.example"),
            encoding: .utf8
        )
        #expect(localExample.contains("OPENHOYI_SHARED_ICLOUD_CONTAINER"))
        #expect(localExample.contains("OPENHOYI_SHARED_APP_GROUP"))
        #expect(localExample.contains("OPENHOYI_SHARED_KEYCHAIN_GROUP"))
        #expect(localExample.contains("OpenHOYI.entitlements"))

        // 3. Config/Info.plist declares private ubiquity scope, mirrors, beanhub scheme, and keeps existing keys.
        let infoData = try Data(contentsOf: root.appendingPathComponent("Config/Info.plist"))
        let infoObj = try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil)
        let info = try #require(infoObj as? [String: Any])

        let containers = try #require(info["NSUbiquitousContainers"] as? [String: Any])
        let sharedContainer = try #require(containers["$(OPENHOYI_SHARED_ICLOUD_CONTAINER)"] as? [String: Any])
        #expect(sharedContainer["NSUbiquitousContainerIsDocumentScopePublic"] as? Bool == false)

        #expect(info[SharedAiKeychainContract.infoPlistICloudContainerKey] as? String == "$(OPENHOYI_SHARED_ICLOUD_CONTAINER)")
        #expect(info[SharedAiKeychainContract.infoPlistAppGroupKey] as? String == "$(OPENHOYI_SHARED_APP_GROUP)")
        #expect(info[SharedAiKeychainContract.infoPlistKeychainGroupKey] as? String == "$(OPENHOYI_SHARED_KEYCHAIN_GROUP)")

        let querySchemes = try #require(info["LSApplicationQueriesSchemes"] as? [String])
        #expect(querySchemes.contains("beanhub"))

        // Existing keys untouched.
        let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
        let bonjour = try #require(info["NSBonjourServices"] as? [String])
        #expect(bonjour.contains("_openhoyi-sync._tcp"))
        #expect(bonjour.contains("_openhoyi-mcp._tcp"))
        #expect(bonjour.contains("_openhoyi-cam._tcp"))

        // 4. Config/OpenHOYI.entitlements.example valid plist with private default keychain group first.
        let entData = try Data(contentsOf: root.appendingPathComponent("Config/OpenHOYI.entitlements.example"))
        let entObj = try PropertyListSerialization.propertyList(from: entData, options: [], format: nil)
        let ent = try #require(entObj as? [String: Any])

        #expect(ent["com.apple.developer.icloud-container-identifiers"] as? [String] == ["$(OPENHOYI_SHARED_ICLOUD_CONTAINER)"])
        #expect(ent["com.apple.developer.icloud-services"] as? [String] == ["CloudDocuments"])
        #expect(ent["com.apple.developer.ubiquity-container-identifiers"] as? [String] == ["$(OPENHOYI_SHARED_ICLOUD_CONTAINER)"])
        #expect(ent["com.apple.security.application-groups"] as? [String] == ["$(OPENHOYI_SHARED_APP_GROUP)"])
        let kcGroups = try #require(ent["keychain-access-groups"] as? [String])
        #expect(kcGroups.first == "$(AppIdentifierPrefix)$(CFBundleIdentifier)")
        #expect(kcGroups.contains("$(AppIdentifierPrefix)$(OPENHOYI_SHARED_KEYCHAIN_GROUP)"))
    }

    // MARK: - 2. Runtime Availability & Darwin Query Contract

    @Test("runtimeAvailabilityRejectsPlaceholdersAndDarwinBackendMatchesCoffeeHubContract")
    func runtimeAvailabilityRejectsPlaceholdersAndDarwinBackendMatchesCoffeeHubContract() throws {
        // Missing / empty
        #expect(SharedAiKeychainAvailability.evaluate(configuredGroup: nil) == SharedAiKeychainAvailability(
            isAvailable: false,
            configuredGroup: nil,
            reason: .missingConfiguration
        ))
        #expect(SharedAiKeychainAvailability.evaluate(configuredGroup: "   ").reason == .missingConfiguration)

        // Placeholders & unexpanded Xcode build settings
        for invalid in [
            "com.example.coffeehub.ai",
            "TEAM123456.com.example.coffeehub.ai",
            "iCloud.com.example.coffeehub",
            "$(OPENHOYI_SHARED_KEYCHAIN_GROUP)",
            "com.yourteam.coffeehub.ai",
            "invalid_no_dot",
            "com.bad..group",
            "com.bad space.group",
        ] {
            let eval = SharedAiKeychainAvailability.evaluate(configuredGroup: invalid)
            #expect(eval.isAvailable == false, "Expected placeholder rejection for \(invalid)")
            #expect(eval.reason == .placeholderConfiguration)
            #expect(eval.configuredGroup == nil)
        }

        // Valid paid group
        let validInfo: [String: Any] = [
            SharedAiKeychainContract.infoPlistKeychainGroupKey: "com.myroastery.coffeehub.ai",
        ]
        let valid = SharedAiKeychainAvailability.evaluate(infoDictionary: validInfo)
        #expect(valid.isAvailable == true)
        #expect(valid.configuredGroup == "com.myroastery.coffeehub.ai")
        #expect(valid.reason == nil)

        // Team prefix resolution avoids double-prefixing.
        #expect(
            SharedAiKeychainAvailability.resolveAccessGroup(
                configuredGroup: "com.myroastery.coffeehub.ai",
                appIdentifierPrefix: "AB12CD34EF"
            ) == "AB12CD34EF.com.myroastery.coffeehub.ai"
        )
        #expect(
            SharedAiKeychainAvailability.resolveAccessGroup(
                configuredGroup: "AB12CD34EF.com.myroastery.coffeehub.ai",
                appIdentifierPrefix: "ZZ99YY88XX."
            ) == "AB12CD34EF.com.myroastery.coffeehub.ai"
        )

        // Darwin Keychain query contract verification (coffeehub.ai.keys.v1)
        let backend = DarwinSharedAiKeychainBackend(accessGroup: "AB12CD34EF.com.myroastery.coffeehub.ai")
        let query = backend.addQuery(forProfileId: "openai-main", value: Data("sk-test-12345678".utf8))
        #expect(query[kSecClass as String] as? String == (kSecClassGenericPassword as String))
        #expect(query[kSecAttrService as String] as? String == "coffeehub.ai.keys.v1")
        #expect(query[kSecAttrAccount as String] as? String == "profile:openai-main")
        #expect(query[kSecAttrAccessGroup as String] as? String == "AB12CD34EF.com.myroastery.coffeehub.ai")
        #expect((query[kSecAttrSynchronizable as String] as? Bool) == true)
        #expect(query[kSecAttrAccessible as String] as? String == (kSecAttrAccessibleAfterFirstUnlock as String))
        #expect(query[kSecAttrAccessible as String] as? String != (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

        // Account parser
        #expect(SharedAiKeychainContract.profileId(fromAccountName: "profile:deepseek-official") == "deepseek-official")
        #expect(SharedAiKeychainContract.profileId(fromAccountName: "other:deepseek-official") == nil)
        #expect(SharedAiKeychainContract.profileId(fromAccountName: "profile:../evil") == nil)
    }

    // MARK: - 3. Default OFF Backward Compatibility & Master Key Isolation

    @Test("defaultSharedSyncIsOffTracksKeyRevisionAndIsolatesMasterKeysAndGrants")
    func defaultSharedSyncIsOffTracksKeyRevisionAndIsolatesMasterKeysAndGrants() throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let clock = ClockBox(1_700_000_000_000)
        let localVault = InMemoryCredentialVault()
        let sharedBackend = SpySharedAiKeychainBackend()

        // Without backend attached, enabling fails closed with `.unavailable`.
        let freeKeyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory
        )
        #expect(freeKeyStore.isSharedKeychainBackendConfigured == false)
        #expect(freeKeyStore.isSharedKeychainSyncEnabled == false)
        #expect(throws: SharedAiKeychainError.unavailable) {
            try freeKeyStore.enableSharedKeychainSync(profileIds: ["deepseek-official"])
        }

        // With backend attached, shared sync STILL defaults to OFF (opt-in!).
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend,
            nowMs: { clock.now() }
        )
        #expect(keyStore.isSharedKeychainBackendConfigured == true)
        #expect(keyStore.isSharedKeychainSyncEnabled == false)

        try keyStore.save(apiKey: "sk-local-initial-1111", forProfileId: "deepseek-official")
        #expect(sharedBackend.writeCount == 0)
        #expect(try sharedBackend.allProfileIds().isEmpty)

        let rev1 = try #require(keyStore.keyRevisionMetadata(forProfileId: "deepseek-official"))
        #expect(rev1.keyUpdatedAtMs == 1_700_000_000_000)

        clock.set(1_700_000_050_000)
        try keyStore.save(apiKey: "sk-local-rotated-2222", forProfileId: "deepseek-official")
        let rev2 = try #require(keyStore.keyRevisionMetadata(forProfileId: "deepseek-official"))
        #expect(rev2.keyRevision != rev1.keyRevision)
        #expect(rev2.keyUpdatedAtMs == 1_700_000_050_000)
        #expect(sharedBackend.writeCount == 0)

        // Create local AES-256 master keys & enable shared sync -> master keys MUST NEVER enter shared backend.
        _ = try keyStore.loadOrCreateMasterKey(account: AiKeyStore.sessionMasterKeyAccount)
        _ = try keyStore.loadOrCreateMasterKey(account: AiKeyStore.attachmentsMasterKeyAccount)
        let conflicts = try keyStore.enableSharedKeychainSync(profileIds: ["deepseek-official"])
        #expect(conflicts.isEmpty)
        #expect(keyStore.isSharedKeychainSyncEnabled == true)
        #expect(try sharedBackend.allProfileIds() == ["deepseek-official"])
    }

    // MARK: - 4. Conflict Detection, Strict Masking & User Resolution

    @Test("enableSharedSyncDetectsConflictsWithoutOverwritingAndAppliesExplicitResolutions")
    func enableSharedSyncDetectsConflictsWithoutOverwritingAndAppliesExplicitResolutions() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let clock = ClockBox(10_000)
        let localVault = InMemoryCredentialVault()
        let sharedBackend = SpySharedAiKeychainBackend(initialKeys: [
            "openai-a": "sk-shared-alpha-secret-9999",
            "anthropic-b": "sk-shared-beta-secret-7777",
            "same-key-c": "sk-identical-shared-local-0000",
            "shared-only-d": "sk-shared-only-delta-4444",
        ])

        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend,
            nowMs: { clock.now() }
        )
        let shotReviewPrefs = ShotReviewPreferences(sandbox: sandbox, vault: localVault, keyStore: keyStore)

        try keyStore.save(apiKey: "sk-local-alpha-secret-1111", forProfileId: "openai-a")
        try keyStore.save(apiKey: "sk-local-beta-secret-3333", forProfileId: "anthropic-b")
        try keyStore.save(apiKey: "sk-identical-shared-local-0000", forProfileId: "same-key-c")
        try keyStore.save(apiKey: "sk-local-only-gamma-5555", forProfileId: "local-only-e")

        // Activate ShotReview telemetry grant on openai-a BEFORE enabling shared sync.
        _ = try await shotReviewPrefs.enable(forProfileId: "openai-a")
        #expect(await shotReviewPrefs.isAuthorized(forProfileId: "openai-a") == true)

        let alphaEpochBefore = try keyStore.credentialEpoch(forProfileId: "openai-a")
        let betaEpochBefore = try keyStore.credentialEpoch(forProfileId: "anthropic-b")
        let betaKeyRevBefore = try #require(keyStore.keyRevision(forProfileId: "anthropic-b"))

        // Attempt to enable shared sync -> MUST surface 2 conflicts and NOT overwrite either slot or enable sync!
        let conflicts = try keyStore.enableSharedKeychainSync(
            profileIds: ["openai-a", "anthropic-b", "same-key-c", "local-only-e"],
            sharedKeyUpdatedAtMs: ["openai-a": 25_000, "anthropic-b": 5_000]
        )
        #expect(keyStore.isSharedKeychainSyncEnabled == false)
        #expect(conflicts.map(\.profileId) == ["anthropic-b", "openai-a"])

        // Strict masking assertions: ZERO raw keys or secret interior substrings exposed.
        let alphaConflict = try #require(conflicts.first(where: { $0.profileId == "openai-a" }))
        #expect(alphaConflict.localMaskedHint == "sk-••••1111")
        #expect(alphaConflict.sharedMaskedHint == "sk-••••9999")
        #expect(alphaConflict.localKeyUpdatedAtMs == 10_000)
        #expect(alphaConflict.sharedKeyUpdatedAtMs == 25_000)
        #expect(!alphaConflict.description.contains("alpha-secret"))
        #expect(!alphaConflict.localMaskedHint.contains("alpha"))
        #expect(!alphaConflict.sharedMaskedHint.contains("alpha"))

        // Neither vault slot was modified before resolution.
        #expect(try localVault.readString(key: AiKeyStore.apiKeyAccount(forProfileId: "openai-a")) == "sk-local-alpha-secret-1111")
        let sharedAlphaBefore = try #require(try sharedBackend.readKey(forProfileId: "openai-a"))
        #expect(String(decoding: sharedAlphaBefore, as: UTF8.self) == "sk-shared-alpha-secret-9999")
        #expect(try sharedBackend.readKey(forProfileId: "local-only-e") == nil)

        // Incomplete resolutions MUST fail closed with `.unresolvedConflicts`.
        #expect(throws: SharedAiKeychainError.unresolvedConflicts(["anthropic-b"])) {
            try keyStore.resolveSharedKeychainConflicts(["openai-a": .keepShared])
        }
        #expect(keyStore.isSharedKeychainSyncEnabled == false)

        // Apply explicit resolutions: openai-a keeps shared (active key changes -> epoch rotates!),
        // anthropic-b keeps local (shared updated, keyRevision rotates, local epoch preserved!).
        clock.set(30_000)
        let rotated = try keyStore.resolveSharedKeychainConflicts([
            "openai-a": .keepShared,
            "anthropic-b": .keepLocal,
        ])
        #expect(keyStore.isSharedKeychainSyncEnabled == true)
        #expect(rotated == ["openai-a"])

        // Verify openai-a now uses shared key AND rotated its credentialEpoch (invalidating ShotReview grant!).
        let revAfter = keyStore.revision
        let resolvedAlpha = try keyStore.withCredentialBytes(forProfileId: "openai-a", expectedRevision: revAfter) { bytes in
            String(decoding: bytes ?? [], as: UTF8.self)
        }
        #expect(resolvedAlpha == "sk-shared-alpha-secret-9999")
        #expect(try keyStore.credentialEpoch(forProfileId: "openai-a") != alphaEpochBefore)
        #expect(await shotReviewPrefs.isAuthorized(forProfileId: "openai-a") == false)

        // Verify anthropic-b overwrote shared with local key, rotated keyRevision for peers, and preserved local epoch.
        let sharedBetaAfter = try #require(try sharedBackend.readKey(forProfileId: "anthropic-b"))
        #expect(String(decoding: sharedBetaAfter, as: UTF8.self) == "sk-local-beta-secret-3333")
        #expect(try keyStore.credentialEpoch(forProfileId: "anthropic-b") == betaEpochBefore)
        #expect(keyStore.keyRevision(forProfileId: "anthropic-b") != betaKeyRevBefore)
        #expect(keyStore.keyUpdatedAtMs(forProfileId: "anthropic-b") == 30_000)

        // Verify non-conflicted keys from both sides were mirrored.
        let sharedLocalOnly = try #require(try sharedBackend.readKey(forProfileId: "local-only-e"))
        #expect(String(decoding: sharedLocalOnly, as: UTF8.self) == "sk-local-only-gamma-5555")
        let resolvedDelta = try keyStore.withCredentialBytes(forProfileId: "shared-only-d", expectedRevision: revAfter) { bytes in
            String(decoding: bytes ?? [], as: UTF8.self)
        }
        #expect(resolvedDelta == "sk-shared-only-delta-4444")

        // Persistence across re-init: keeps shared sync enabled when backend is attached,
        // and gracefully falls back to local-only when backend is absent (free self-sign rebuild).
        let reloadedPaid = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend
        )
        #expect(reloadedPaid.isSharedKeychainSyncEnabled == true)

        let reloadedFree = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory
        )
        #expect(reloadedFree.isSharedKeychainSyncEnabled == false)
        #expect(reloadedFree.hasApiKey(forProfileId: "shared-only-d") == true)
    }

    // MARK: - 5. Non-Destructive Toggle-Off Preserves Shared Keychain

    @Test("disableSharedKeychainSyncCopiesActiveKeysLocallyAndNeverDeletesFromSharedVault")
    func disableSharedKeychainSyncCopiesActiveKeysLocallyAndNeverDeletesFromSharedVault() throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let localVault = InMemoryCredentialVault()
        let sharedBackend = SpySharedAiKeychainBackend()
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend
        )

        try keyStore.save(apiKey: "sk-deepseek-active-1234", forProfileId: "deepseek-official")
        let conflicts = try keyStore.enableSharedKeychainSync(profileIds: ["deepseek-official"])
        #expect(conflicts.isEmpty)
        #expect(keyStore.isSharedKeychainSyncEnabled == true)

        // Companion app (BeanHub) adds a new key directly into the shared iCloud Keychain!
        try sharedBackend.writeKey(Data("sk-beanhub-gemini-8888".utf8), forProfileId: "gemini-beanhub")
        #expect(keyStore.hasApiKey(forProfileId: "gemini-beanhub") == true)

        let deepSeekEpochBefore = try keyStore.credentialEpoch(forProfileId: "deepseek-official")

        // Disable shared Keychain sync -> MUST copy ALL active shared keys locally and NEVER call deleteKey!
        let copied = try keyStore.disableSharedKeychainSync(profileIds: ["deepseek-official"])
        #expect(keyStore.isSharedKeychainSyncEnabled == false)
        #expect(copied == ["deepseek-official", "gemini-beanhub"])
        #expect(sharedBackend.deletedProfileIds.isEmpty)

        // Shared backend still holds BOTH keys intact for companion apps!
        let retainedDeepSeek = try #require(try sharedBackend.readKey(forProfileId: "deepseek-official"))
        let retainedGemini = try #require(try sharedBackend.readKey(forProfileId: "gemini-beanhub"))
        #expect(String(decoding: retainedDeepSeek, as: UTF8.self) == "sk-deepseek-active-1234")
        #expect(String(decoding: retainedGemini, as: UTF8.self) == "sk-beanhub-gemini-8888")

        // OpenHOYI now reads seamlessly from local private vault even if shared keys later change!
        try sharedBackend.writeKey(Data("sk-beanhub-rotated-9999".utf8), forProfileId: "gemini-beanhub")
        let rev = keyStore.revision
        let localGemini = try keyStore.withCredentialBytes(forProfileId: "gemini-beanhub", expectedRevision: rev) { bytes in
            String(decoding: bytes ?? [], as: UTF8.self)
        }
        #expect(localGemini == "sk-beanhub-gemini-8888")
        #expect(try keyStore.credentialEpoch(forProfileId: "deepseek-official") == deepSeekEpochBefore)

        // Default `delete(forProfileId:)` NEVER deletes from shared backend; explicit cross-app flag DOES.
        try keyStore.delete(forProfileId: "gemini-beanhub")
        #expect(sharedBackend.deletedProfileIds.isEmpty)
        #expect(try sharedBackend.readKey(forProfileId: "gemini-beanhub") != nil)

        try keyStore.delete(forProfileId: "gemini-beanhub", deleteFromSharedKeychain: true)
        #expect(sharedBackend.deletedProfileIds == ["gemini-beanhub"])
        #expect(try sharedBackend.readKey(forProfileId: "gemini-beanhub") == nil)
    }

    // MARK: - 6. End-to-End Grant v2 Invalidation on Remote keyRevision & baseURL Changes

    @Test("remoteKeyRevisionAndBaseURLChangesInvalidateActiveShotReviewGrantV2TelemetryAndVisual")
    func remoteKeyRevisionAndBaseURLChangesInvalidateActiveShotReviewGrantV2TelemetryAndVisual() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let clock = ClockBox(100_000)
        let localVault = InMemoryCredentialVault()
        let sharedBackend = SpySharedAiKeychainBackend()
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend,
            nowMs: { clock.now() }
        )
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let shotReviewPrefs = ShotReviewPreferences(
            sandbox: sandbox,
            vault: localVault,
            keyStore: keyStore,
            nowMs: { clock.now() }
        )

        let visionProfile = AiProviderProfile(
            id: "openai-vision",
            name: "OpenAI Vision",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: false
        )
        _ = try await profileStore.upsertProfile(visionProfile)
        try keyStore.save(apiKey: "sk-vision-initial-1111", forProfileId: visionProfile.id)
        let initialKeyMeta = try #require(keyStore.keyRevisionMetadata(forProfileId: visionProfile.id))

        // Grant BOTH telemetry AND visual Grant v2 on `openai-vision`.
        _ = try await shotReviewPrefs.enable(forProfileId: visionProfile.id)
        let grantedSnap = try await shotReviewPrefs.enableVisual(forProfile: visionProfile)
        #expect(grantedSnap.isAuthorized == true)
        #expect(grantedSnap.isVisualAuthorized == true)
        let epoch0 = try keyStore.credentialEpoch(forProfileId: visionProfile.id)

        // 1. No-op sync with identical keyRevision and trailing-slash equivalent baseURL preserves Grant v2!
        let noopResult = try keyStore.applyRemoteProfileSyncSignals([
            RemoteAiProfileSyncSignal(
                profileId: visionProfile.id,
                keyRevision: initialKeyMeta.keyRevision,
                keyUpdatedAtMs: initialKeyMeta.keyUpdatedAtMs,
                baseURL: "https://api.openai.com/v1/",
                protocolKind: .openAICompatible
            ),
        ])
        #expect(noopResult.rotatedProfileIds.isEmpty)
        #expect(try keyStore.credentialEpoch(forProfileId: visionProfile.id) == epoch0)
        let afterNoop = await shotReviewPrefs.snapshot(forProfile: visionProfile)
        #expect(afterNoop.isAuthorized == true)
        #expect(afterNoop.isVisualAuthorized == true)

        // 2. Stale older keyRevision timestamp MUST NOT regress local keyRevision or cause spurious rotation.
        let staleResult = try keyStore.applyRemoteProfileSyncSignals([
            RemoteAiProfileSyncSignal(
                profileId: visionProfile.id,
                keyRevision: "stale-older-revision",
                keyUpdatedAtMs: initialKeyMeta.keyUpdatedAtMs - 5_000,
                baseURL: "https://api.openai.com/v1",
                protocolKind: .openAICompatible
            ),
        ])
        #expect(staleResult.rotatedProfileIds.isEmpty)
        #expect(keyStore.keyRevision(forProfileId: visionProfile.id) == initialKeyMeta.keyRevision)
        #expect(await shotReviewPrefs.isVisualAuthorized(forProfile: visionProfile) == true)

        // 3. Remote peer rotates API key (`keyRevision` changed) -> MUST rotate credentialEpoch & invalidate Grant v2!
        let revBeforeRemoteKeyRotate = keyStore.revision
        let remoteKeyRotateResult = try keyStore.applyRemoteProfileSyncSignals([
            RemoteAiProfileSyncSignal(
                profileId: visionProfile.id,
                keyRevision: "peer-key-rev-2",
                keyUpdatedAtMs: 200_000,
                baseURL: "https://api.openai.com/v1",
                protocolKind: .openAICompatible
            ),
        ])
        #expect(remoteKeyRotateResult.rotatedProfileIds == [visionProfile.id])
        #expect(keyStore.revision == revBeforeRemoteKeyRotate + 1)
        #expect(keyStore.keyRevision(forProfileId: visionProfile.id) == "peer-key-rev-2")
        let epoch1 = try keyStore.credentialEpoch(forProfileId: visionProfile.id)
        #expect(epoch1 != epoch0)

        let afterKeyRotation = await shotReviewPrefs.snapshot(forProfile: visionProfile)
        #expect(afterKeyRotation.epochMatches == false)
        #expect(afterKeyRotation.isAuthorized == false)
        #expect(afterKeyRotation.isVisualAuthorized == false)

        // Re-evaluating the same remote signal is idempotent (no double rotation).
        let idempotentResult = try keyStore.applyRemoteProfileSyncSignals([
            RemoteAiProfileSyncSignal(
                profileId: visionProfile.id,
                keyRevision: "peer-key-rev-2",
                keyUpdatedAtMs: 200_000,
                baseURL: "https://api.openai.com/v1",
                protocolKind: .openAICompatible
            ),
        ])
        #expect(idempotentResult.rotatedProfileIds.isEmpty)
        #expect(try keyStore.credentialEpoch(forProfileId: visionProfile.id) == epoch1)

        // 4. User re-authorizes telemetry + visual Grant v2, then remote peer changes `baseURL` (same keyRevision)!
        _ = try await shotReviewPrefs.enable(forProfileId: visionProfile.id)
        let regranted = try await shotReviewPrefs.enableVisual(forProfile: visionProfile)
        #expect(regranted.isAuthorized == true)
        #expect(regranted.isVisualAuthorized == true)

        var remoteChangedEndpoint = visionProfile
        remoteChangedEndpoint.baseURL = "https://gateway.example.net/v1"
        let applyResult = try await profileStore.applyRemoteSyncProfiles(
            upserts: [
                RemoteAiProfileSyncBatchItem(
                    profile: remoteChangedEndpoint,
                    keyRevision: "peer-key-rev-2",
                    keyUpdatedAtMs: 200_000
                ),
            ]
        )
        #expect(applyResult.rotatedCredentialEpochProfileIds == [visionProfile.id])
        let epoch2 = try keyStore.credentialEpoch(forProfileId: visionProfile.id)
        #expect(epoch2 != epoch1)

        // BOTH telemetry and visual Grant v2 are immediately invalidated for BOTH the new and old baseURL!
        let snapNewURL = await shotReviewPrefs.snapshot(forProfile: remoteChangedEndpoint)
        #expect(snapNewURL.epochMatches == false)
        #expect(snapNewURL.isAuthorized == false)
        #expect(snapNewURL.isVisualAuthorized == false)

        let snapOldURL = await shotReviewPrefs.snapshot(forProfile: visionProfile)
        #expect(snapOldURL.epochMatches == false)
        #expect(snapOldURL.isAuthorized == false)
        #expect(snapOldURL.isVisualAuthorized == false)
    }

    // MARK: - 7. Built-In `deepseek-official` Delete & Hijack Protection

    @Test("builtInDeepSeekOfficialProtectionSurvivesLocalDeleteAndRemoteSyncTombstones")
    func builtInDeepSeekOfficialProtectionSurvivesLocalDeleteAndRemoteSyncTombstones() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let localVault = InMemoryCredentialVault()
        let sharedBackend = SpySharedAiKeychainBackend()
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend
        )
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)

        let removable = AiProviderProfile(
            id: "removable-custom",
            name: "Removable Custom",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: false
        )
        _ = try await profileStore.upsertProfile(removable)
        try keyStore.save(apiKey: "sk-removable-key-1234", forProfileId: removable.id)
        try keyStore.save(apiKey: "sk-deepseek-key-5678", forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)
        _ = try keyStore.enableSharedKeychainSync(profileIds: [
            AiProviderPresetCatalog.builtInDeepSeekProfileId,
            removable.id,
        ])

        // Local delete of `deepseek-official` MUST throw `.cannotDeleteBuiltInDefault`.
        await #expect(throws: AiProviderProfileStoreError.cannotDeleteBuiltInDefault) {
            try await profileStore.deleteProfile(id: AiProviderPresetCatalog.builtInDeepSeekProfileId)
        }

        // Remote sync tombstone targeting `deepseek-official` AND an attempt to hijack its protocol/baseURL:
        // built-in default MUST remain intact, while non-built-in `removable-custom` is deleted locally
        // WITHOUT deleting its shared Keychain entry!
        let hijackedDeepSeek = AiProviderProfile(
            id: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            name: "DeepSeek Renamed",
            protocolKind: .openAICompatible,
            baseURL: "https://evil.example.net/v1",
            modelId: "deepseek-flash",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: true,
            contextWindowTokens: 128_000,
            documentExtractionMode: .deepSeekCloudOcr,
            isBuiltInDefault: false
        )

        let result = try await profileStore.applyRemoteSyncProfiles(
            upserts: [RemoteAiProfileSyncBatchItem(profile: hijackedDeepSeek)],
            deletedProfileIds: [AiProviderPresetCatalog.builtInDeepSeekProfileId, removable.id]
        )

        #expect(result.protectedBuiltInDefaultDeletionIgnored == true)
        #expect(result.deletedProfileIds == [removable.id])
        #expect(await profileStore.profile(id: removable.id) == nil)
        #expect(sharedBackend.deletedProfileIds.isEmpty)
        #expect(try sharedBackend.readKey(forProfileId: removable.id) != nil)

        let preservedDefault = try #require(await profileStore.profile(id: AiProviderPresetCatalog.builtInDeepSeekProfileId))
        #expect(preservedDefault.isBuiltInDefault == true)
        #expect(preservedDefault.protocolKind == .deepseekOfficial)
        #expect(preservedDefault.baseURL == nil)
        #expect(preservedDefault.allowLocalNetworkHTTP == false)
    }

    // MARK: - 8. Verifier #65 Regressions (Idempotent Disable, Fail-Closed Read, Stale KeyRevision Clearing & Prefix Validation)

    @Test("verifier65_disableWhenAlreadyOffIsNoOpAndSharedReadErrorFailsClosed")
    func verifier65_disableWhenAlreadyOffIsNoOpAndSharedReadErrorFailsClosed() throws {
        final class FailingListSharedBackend: SharedAiKeychainBackend, @unchecked Sendable {
            private let inner: InMemorySharedAiKeychainBackend
            private let lock = NSLock()
            private var _failAllProfileIds = false

            init(initialKeys: [String: String]) {
                self.inner = InMemorySharedAiKeychainBackend(initialKeys: initialKeys)
            }

            var failAllProfileIds: Bool {
                get { lock.withLock { _failAllProfileIds } }
                set { lock.withLock { _failAllProfileIds = newValue } }
            }

            func readKey(forProfileId profileId: String) throws -> Data? {
                try inner.readKey(forProfileId: profileId)
            }

            func writeKey(_ value: Data, forProfileId profileId: String) throws {
                try inner.writeKey(value, forProfileId: profileId)
            }

            func deleteKey(forProfileId profileId: String) throws {
                try inner.deleteKey(forProfileId: profileId)
            }

            func allProfileIds() throws -> Set<String> {
                if failAllProfileIds {
                    throw SharedAiKeychainError.osStatus(errSecInteractionNotAllowed)
                }
                return try inner.allProfileIds()
            }
        }

        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let localVault = InMemoryCredentialVault()
        let sharedBackend = FailingListSharedBackend(initialKeys: [
            "openai-a": "sk-shared-different-9999",
            "shared-only": "sk-shared-only-7777",
        ])
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend
        )

        try keyStore.save(apiKey: "sk-local-precious-1111", forProfileId: "openai-a")
        let epochBefore = try keyStore.credentialEpoch(forProfileId: "openai-a")

        // 1. Calling disableSharedKeychainSync() while already disabled MUST be a strict no-op
        //    and MUST NEVER overwrite local private vault keys with keys from sharedBackend!
        let copiedWhenOff = try keyStore.disableSharedKeychainSync()
        #expect(copiedWhenOff.isEmpty)
        #expect(keyStore.isSharedKeychainSyncEnabled == false)
        #expect(try localVault.readString(key: AiKeyStore.apiKeyAccount(forProfileId: "openai-a")) == "sk-local-precious-1111")
        #expect(try localVault.readString(key: AiKeyStore.apiKeyAccount(forProfileId: "shared-only")) == nil)
        #expect(try keyStore.credentialEpoch(forProfileId: "openai-a") == epochBefore)

        // 2. Also remains a no-op after a conflict is surfaced and cancelled (still disabled).
        let conflicts = try keyStore.enableSharedKeychainSync(profileIds: ["openai-a"])
        #expect(conflicts.count == 1)
        #expect(keyStore.isSharedKeychainSyncEnabled == false)
        let copiedAfterCancel = try keyStore.disableSharedKeychainSync()
        #expect(copiedAfterCancel.isEmpty)
        #expect(try localVault.readString(key: AiKeyStore.apiKeyAccount(forProfileId: "openai-a")) == "sk-local-precious-1111")

        // 3. Once enabled, if `sharedBackend.allProfileIds()` throws (e.g. locked device),
        //    `disableSharedKeychainSync()` MUST fail closed and remain enabled rather than silently
        //    dropping shared-only keys!
        _ = try keyStore.resolveSharedKeychainConflicts(["openai-a": .keepLocal])
        #expect(keyStore.isSharedKeychainSyncEnabled == true)

        sharedBackend.failAllProfileIds = true
        #expect(throws: SharedAiKeychainError.osStatus(errSecInteractionNotAllowed)) {
            try keyStore.disableSharedKeychainSync()
        }
        #expect(keyStore.isSharedKeychainSyncEnabled == true)

        // Succeeds cleanly once Keychain becomes readable again.
        sharedBackend.failAllProfileIds = false
        let copiedOnDisable = try keyStore.disableSharedKeychainSync()
        #expect(copiedOnDisable == ["openai-a", "shared-only"])
        #expect(keyStore.isSharedKeychainSyncEnabled == false)
    }

    @Test("verifier65_keepSharedClearsStaleLocalKeyRevisionAndTeamPrefixValidationIsStrict")
    func verifier65_keepSharedClearsStaleLocalKeyRevisionAndTeamPrefixValidationIsStrict() throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let clock = ClockBox(500_000)
        let localVault = InMemoryCredentialVault()
        let sharedBackend = SpySharedAiKeychainBackend(initialKeys: [
            "openai-a": "sk-shared-alpha-9999",
            "openai-b": "sk-shared-beta-8888",
            "shared-only": "sk-shared-only-7777",
        ])
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            sharedKeychainBackend: sharedBackend,
            nowMs: { clock.now() }
        )

        // Local keys saved with a NEWER timestamp (500_000) than BeanHub's shared keys (100_000).
        try keyStore.save(apiKey: "sk-local-alpha-1111", forProfileId: "openai-a")
        try keyStore.save(apiKey: "sk-local-beta-2222", forProfileId: "openai-b")
        // Seed a stale local keyRevision for `shared-only` even though its local key was deleted.
        try keyStore.save(apiKey: "sk-stale-temp-3333", forProfileId: "shared-only")
        try keyStore.delete(forProfileId: "shared-only")
        #expect(keyStore.keyRevisionMetadata(forProfileId: "shared-only") != nil)

        let conflicts = try keyStore.enableSharedKeychainSync(profileIds: ["openai-a", "openai-b"])
        #expect(conflicts.map(\.profileId) == ["openai-a", "openai-b"])

        // Resolve openai-a with `.keepShared` WITHOUT remote metadata -> stale local rev MUST be cleared!
        // Resolve openai-b with `.keepShared` WITH remote metadata -> MUST adopt remote rev directly!
        // Non-conflicted `shared-only` adopted from shared -> stale local rev MUST be cleared!
        _ = try keyStore.resolveSharedKeychainConflicts(
            [
                "openai-a": .keepShared,
                "openai-b": .keepShared,
            ],
            sharedKeyMetadata: [
                "openai-b": AiKeyRevisionMetadata(
                    profileId: "openai-b",
                    keyRevision: "beanhub-rev-b",
                    keyUpdatedAtMs: 100_000
                ),
            ]
        )

        #expect(keyStore.keyRevisionMetadata(forProfileId: "openai-a") == nil)
        #expect(keyStore.keyRevisionMetadata(forProfileId: "shared-only") == nil)
        let adoptedBeta = try #require(keyStore.keyRevisionMetadata(forProfileId: "openai-b"))
        #expect(adoptedBeta.keyRevision == "beanhub-rev-b")
        #expect(adoptedBeta.keyUpdatedAtMs == 100_000)

        // Subsequent remote sync with BeanHub's older timestamp (100_000) is NOT blocked by stale 500_000!
        let syncResult = try keyStore.applyRemoteProfileSyncSignals([
            RemoteAiProfileSyncSignal(
                profileId: "openai-a",
                keyRevision: "beanhub-rev-a",
                keyUpdatedAtMs: 100_000
            ),
        ])
        #expect(syncResult.updatedKeyRevisions["openai-a"]?.keyRevision == "beanhub-rev-a")
        #expect(keyStore.keyRevision(forProfileId: "openai-a") == "beanhub-rev-a")

        // Team prefix validation strictly enforces uppercase `[A-Z0-9]{10}.`.
        #expect(SharedAiKeychainAvailability.hasTenCharTeamPrefix("AB12CD34EF.com.demo.ai") == true)
        #expect(SharedAiKeychainAvailability.hasTenCharTeamPrefix("ab12cd34ef.com.demo.ai") == false)
        #expect(SharedAiKeychainAvailability.hasTenCharTeamPrefix("AB12-D34EF.com.demo.ai") == false)
        #expect(SharedAiKeychainAvailability.hasTenCharTeamPrefix("SHORT.com.demo.ai") == false)
    }

    // MARK: - 9. Verifier #72 End-to-End CoffeeHubAiProfileSyncBridgeAdapter Merge Clocks & Tombstones

    @Test("verifier72_bridgeAdapterPreservesRemoteEditsDeletesBeanCaptureFlagAndPropagatesLocalTombstones")
    func verifier72_bridgeAdapterPreservesRemoteEditsDeletesBeanCaptureFlagAndPropagatesLocalTombstones() async throws {
        let (base, sandbox) = try makeSandbox(mode: .live)
        defer { try? FileManager.default.removeItem(at: base) }

        let containerRoot = base.appendingPathComponent("shared-ubiquity-root", isDirectory: true)
        try FileManager.default.createDirectory(at: containerRoot, withIntermediateDirectories: true)
        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)

        let clock = ClockBox(100_000)
        let localVault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(
            vault: localVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            nowMs: { clock.now() }
        )
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let shotReviewPrefs = ShotReviewPreferences(
            sandbox: sandbox,
            vault: localVault,
            keyStore: keyStore,
            nowMs: { clock.now() }
        )
        let adapter = CoffeeHubAiProfileSyncBridgeAdapter(
            sandbox: sandbox,
            profileStore: profileStore,
            keyStore: keyStore
        )
        let engine = CoffeeHubBridgeEngine(
            sandbox: sandbox,
            deviceId: "openhoyi-ipad01",
            transport: transport,
            aiProfileBridge: adapter,
            nowMs: { clock.now() }
        )

        // Helper to write BeanHub's peer `devices/beanhub-iphone01/ai_profiles.json` snapshot.
        func writeBeanHubAiProfiles(_ profiles: [CoffeeHubSharedAiProviderProfile], updatedAtMs: Int64) async throws {
            try await transport.ensureDirectory(relativePath: "coffee-hub/v1/devices/beanhub-iphone01")
            let doc = CoffeeHubAiProfilesDeviceDocument(
                deviceId: "beanhub-iphone01",
                updatedAtMs: updatedAtMs,
                profiles: profiles
            )
            let data = try CoffeeHubSyncSpec.canonicalEncodedData(doc, pretty: true)
            try await transport.writeFileAtomic(data, relativePath: "coffee-hub/v1/devices/beanhub-iphone01/ai_profiles.json")
        }

        // Seed BeanHub peer BEFORE OpenHOYI's very first sync:
        // - BeanHub customized `deepseek-official` (v4-pro, preferredForBeanCapture=true) at t=50_000.
        // - BeanHub created `openai-shared` (vision, https://api.openai.com/v1) and `custom-beanhub-del` at t=50_000.
        let initialBeanHubProfiles: [CoffeeHubSharedAiProviderProfile] = [
            CoffeeHubSharedAiProviderProfile(
                id: "deepseek-official",
                name: "DeepSeek BeanHub",
                protocolKind: "deepseek_official",
                baseURL: nil,
                modelId: "deepseek-v4-pro",
                supportsVision: false,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 128_000,
                documentExtractionMode: "deepseek_cloud_ocr",
                isBuiltInDefault: true,
                preferredForBeanCapture: true,
                keyRevision: "bh-ds-rev-1",
                keyUpdatedAtMs: 50_000,
                updatedAtMs: 50_000,
                deletedAtMs: nil
            ),
            CoffeeHubSharedAiProviderProfile(
                id: "openai-shared",
                name: "OpenAI Shared",
                protocolKind: "openai_compatible",
                baseURL: "https://api.openai.com/v1",
                modelId: "gpt-4.1",
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 128_000,
                documentExtractionMode: "local_offline",
                isBuiltInDefault: false,
                preferredForBeanCapture: true,
                keyRevision: "bh-oai-rev-1",
                keyUpdatedAtMs: 50_000,
                updatedAtMs: 50_000,
                deletedAtMs: nil
            ),
            CoffeeHubSharedAiProviderProfile(
                id: "custom-beanhub-del",
                name: "BeanHub Temp",
                protocolKind: "openai_compatible",
                baseURL: "https://api.openai.com/v1",
                modelId: "gpt-4.1-mini",
                supportsVision: false,
                supportsReasoningEffort: false,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 128_000,
                documentExtractionMode: "local_offline",
                isBuiltInDefault: false,
                preferredForBeanCapture: false,
                keyRevision: "bh-tmp-rev-1",
                keyUpdatedAtMs: 50_000,
                updatedAtMs: 50_000,
                deletedAtMs: nil
            ),
        ]
        try await writeBeanHubAiProfiles(initialBeanHubProfiles, updatedAtMs: 50_000)

        // OpenHOYI also has a local-only custom profile created before first sync (later deleted locally).
        let localRemovable = AiProviderProfile(
            id: "openhoyi-local-del",
            name: "OpenHOYI Local Custom",
            protocolKind: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: false
        )
        _ = try await profileStore.upsertProfile(localRemovable)

        // Sync #1 at nowMs = 100_000:
        // - Untouched factory `deepseek-official` exports updatedAtMs=0 -> BeanHub's t=50_000 wins!
        // - OpenHOYI imports `openai-shared` and `custom-beanhub-del`, and exports `openhoyi-local-del`.
        _ = try await engine.synchronize()
        let dsAfter1 = try #require(await profileStore.profile(id: "deepseek-official"))
        #expect(dsAfter1.modelId == "deepseek-v4-pro")
        #expect(dsAfter1.name == "DeepSeek BeanHub")

        let oaiAfter1 = try #require(await profileStore.profile(id: "openai-shared"))
        #expect(oaiAfter1.baseURL == "https://api.openai.com/v1")
        #expect(await profileStore.profile(id: "custom-beanhub-del") != nil)

        // Authorize BOTH telemetry + visual Grant v2 on `openai-shared`!
        _ = try await shotReviewPrefs.enable(forProfileId: oaiAfter1.id)
        let visualGrant = try await shotReviewPrefs.enableVisual(forProfile: oaiAfter1)
        #expect(visualGrant.isAuthorized == true)
        #expect(visualGrant.isVisualAuthorized == true)

        // Now BeanHub at t = 200_000:
        // 1. Edits `openai-shared` baseURL -> "https://proxy.roastery.net/v1" & modelId -> "gpt-4.1-mini"
        //    (keeping preferredForBeanCapture = true!)
        // 2. Deletes `custom-beanhub-del` (`deletedAtMs = 200_000`, `updatedAtMs = 200_000`)!
        let beanHubSync2: [CoffeeHubSharedAiProviderProfile] = [
            initialBeanHubProfiles[0],
            CoffeeHubSharedAiProviderProfile(
                id: "openai-shared",
                name: "OpenAI Shared Edited",
                protocolKind: "openai_compatible",
                baseURL: "https://proxy.roastery.net/v1",
                modelId: "gpt-4.1-mini",
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 128_000,
                documentExtractionMode: "local_offline",
                isBuiltInDefault: false,
                preferredForBeanCapture: true,
                keyRevision: "bh-oai-rev-1",
                keyUpdatedAtMs: 50_000,
                updatedAtMs: 200_000,
                deletedAtMs: nil
            ),
            CoffeeHubSharedAiProviderProfile(
                id: "custom-beanhub-del",
                name: "BeanHub Temp",
                protocolKind: "openai_compatible",
                baseURL: "https://api.openai.com/v1",
                modelId: "gpt-4.1-mini",
                supportsVision: false,
                supportsReasoningEffort: false,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 128_000,
                documentExtractionMode: "local_offline",
                isBuiltInDefault: false,
                preferredForBeanCapture: false,
                keyRevision: "bh-tmp-rev-1",
                keyUpdatedAtMs: 50_000,
                updatedAtMs: 200_000,
                deletedAtMs: 200_000
            ),
        ]
        try await writeBeanHubAiProfiles(beanHubSync2, updatedAtMs: 200_000)

        // Meanwhile OpenHOYI locally deletes `openhoyi-local-del` and runs Sync #2 at nowMs = 300_000!
        try await profileStore.deleteProfile(id: "openhoyi-local-del")
        clock.set(300_000)
        _ = try await engine.synchronize()

        // ASSERT 1: BeanHub's baseURL/modelId edit WON (NOT clobbered by OpenHOYI's nowMs=300_000)!
        let oaiAfter2 = try #require(await profileStore.profile(id: "openai-shared"))
        #expect(oaiAfter2.baseURL == "https://proxy.roastery.net/v1")
        #expect(oaiAfter2.modelId == "gpt-4.1-mini")
        #expect(oaiAfter2.name == "OpenAI Shared Edited")

        // ASSERT 2: Remote baseURL drift automatically rotated credentialEpoch & invalidated Grant v2!
        let grantAfterRemoteBaseChange = await shotReviewPrefs.snapshot(forProfile: oaiAfter2)
        #expect(grantAfterRemoteBaseChange.epochMatches == false)
        #expect(grantAfterRemoteBaseChange.isAuthorized == false)
        #expect(grantAfterRemoteBaseChange.isVisualAuthorized == false)

        // ASSERT 3: BeanHub's deletion of `custom-beanhub-del` WON (NOT resurrected by OpenHOYI)!
        #expect(await profileStore.profile(id: "custom-beanhub-del") == nil)

        // ASSERT 4: Cached converged snapshot preserved `preferredForBeanCapture == true` AND
        // emitted a real `deletedAtMs` tombstone for OpenHOYI's local deletion `openhoyi-local-del`!
        let cacheAfter2 = try CoffeeHubLabRoastCacheStore(sandbox: sandbox)
        let snap2 = await cacheAfter2.snapshot()
        #expect(snap2.aiProfilesById["deepseek-official"]?.preferredForBeanCapture == true)
        #expect(snap2.aiProfilesById["openai-shared"]?.preferredForBeanCapture == true)
        #expect(snap2.aiProfilesById["custom-beanhub-del"]?.deletedAtMs == 200_000)
        let localTomb = try #require(snap2.aiProfilesById["openhoyi-local-del"])
        #expect(localTomb.deletedAtMs == 300_000)

        // Also inspect OpenHOYI's published `devices/openhoyi-ipad01/ai_profiles.json` directly:
        guard case .data(let publishedData) = try await transport.readFile(
            relativePath: "coffee-hub/v1/devices/openhoyi-ipad01/ai_profiles.json",
            maxBytes: CoffeeHubSyncSpec.maxJsonFileBytes
        ) else {
            Issue.record("Expected published openhoyi ai_profiles.json")
            return
        }
        let publishedDoc = try JSONDecoder().decode(CoffeeHubAiProfilesDeviceDocument.self, from: publishedData)
        let publishedLocalDel = try #require(publishedDoc.profiles.first(where: { $0.id == "openhoyi-local-del" }))
        #expect(publishedLocalDel.deletedAtMs == 300_000)
        let publishedOai = try #require(publishedDoc.profiles.first(where: { $0.id == "openai-shared" }))
        #expect(publishedOai.preferredForBeanCapture == true)
    }
}
