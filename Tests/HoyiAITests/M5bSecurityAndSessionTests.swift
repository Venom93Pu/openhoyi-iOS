import CryptoKit
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiSession

@Suite("M5b Task 2: Core Multi-Provider Models, Per-Profile Keychain Revision/Epoch Decoupling & Encrypted Vaults")
struct M5bSecurityAndSessionTests {
    private func makeTempDir(prefix: String = "m5b-sec") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private func makeSandbox(mode: AppRuntimeMode = .mock) throws -> (base: URL, sandbox: StorageSandbox) {
        let base = try makeTempDir(prefix: "m5b-sec-sb")
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    // MARK: - 1. Protocols, Capabilities, Presets & Policies

    @Test("capabilityMatrixEnforcesDeepSeekExclusiveSearchAndCloudOcrAndModelVisionPolicy")
    func capabilityMatrixEnforcesDeepSeekExclusiveSearchAndCloudOcrAndModelVisionPolicy() {
        let flash = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        #expect(flash.protocolKind == .deepseekOfficial)
        #expect(flash.id == AiProviderPresetCatalog.builtInDeepSeekProfileId)
        #expect(flash.capabilities.supportsVision == true)
        #expect(flash.capabilities.supportsReasoningEffort == true)
        #expect(flash.capabilities.supportsWebSearch == true)
        #expect(flash.capabilities.supportsCloudOcr == true)
        #expect(flash.capabilities.contextWindowTokens == AiContextPolicy.workingWindowTokens)
        #expect(flash.effectiveBaseURL == nil)
        #expect(flash.allowsEmptyApiKey == false)

        let pro = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .v4Pro)
        #expect(pro.capabilities.supportsVision == false)
        #expect(pro.capabilities.supportsWebSearch == true)
        #expect(pro.capabilities.supportsCloudOcr == true)
        #expect(AiModelPolicy.effectiveShotReviewModelId(for: pro) == AiDeepSeekModel.flash.rawValue)

        // All 10 presets present and valid.
        let presets = AiProviderPresetCatalog.allPresets
        #expect(presets.count >= 10)
        #expect(presets.contains(where: { $0.id == "deepseek-official" }))
        #expect(presets.contains(where: { $0.id == "openai-official" }))
        #expect(presets.contains(where: { $0.id == "openrouter" }))
        #expect(presets.contains(where: { $0.id == "siliconflow" }))
        #expect(presets.contains(where: { $0.id == "dashscope" }))
        #expect(presets.contains(where: { $0.id == "kimi" }))
        #expect(presets.contains(where: { $0.id == "zhipu" }))
        #expect(presets.contains(where: { $0.id == "lan-ollama" && $0.allowLocalNetworkHTTP }))
        #expect(presets.contains(where: { $0.id == "anthropic-claude" && $0.protocolKind == .anthropicNative }))
        #expect(presets.contains(where: { $0.id == "google-gemini" && $0.protocolKind == .geminiNative }))

        // Non-DeepSeek protocols MUST NEVER advertise web_search or cloud OCR, even if documentExtractionMode requested it.
        for proto in [AiProviderProtocol.openAICompatible, .anthropicNative, .geminiNative] {
            let profile = AiProviderProfile(
                id: "custom-\(proto.rawValue)",
                name: "Test \(proto.rawValue)",
                protocolKind: proto,
                baseURL: proto.defaultBaseURL,
                modelId: proto == .geminiNative ? "gemini-2.5-flash" : "model-1",
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: true,
                contextWindowTokens: 128_000,
                documentExtractionMode: .deepSeekCloudOcr,
                isBuiltInDefault: false
            )
            #expect(profile.capabilities.supportsWebSearch == false)
            #expect(profile.capabilities.supportsCloudOcr == false)
            #expect(profile.effectiveDocumentExtractionMode == .localOffline)
            #expect(profile.allowLocalNetworkHTTP == (proto == .openAICompatible))
            #expect(profile.allowsEmptyApiKey == (proto == .openAICompatible))
        }

        // Gemini modelId strict validation against path traversal / query injection.
        #expect(AiModelPolicy.isValidModelId("gemini-2.5-flash", protocolKind: .geminiNative) == true)
        #expect(AiModelPolicy.isValidModelId("gemini-2.5-pro_preview.01", protocolKind: .geminiNative) == true)
        #expect(AiModelPolicy.isValidModelId("../evil", protocolKind: .geminiNative) == false)
        #expect(AiModelPolicy.isValidModelId("gemini?key=secret", protocolKind: .geminiNative) == false)
        #expect(AiModelPolicy.isValidModelId("models/gemini", protocolKind: .geminiNative) == false)
        #expect(AiModelPolicy.isValidModelId(String(repeating: "a", count: 129), protocolKind: .geminiNative) == false)
    }

    @Test("keyCodecValidationAndMemoryScrubAndRedactedDescriptions")
    func keyCodecValidationAndMemoryScrubAndRedactedDescriptions() {
        #expect(AiKeyCodec.isValid("1234567") == false) // < 8
        #expect(AiKeyCodec.isValid("sk-12345678") == true)
        #expect(AiKeyCodec.isValid(String(repeating: "x", count: 512)) == true)
        #expect(AiKeyCodec.isValid(String(repeating: "x", count: 513)) == false)
        #expect(AiKeyCodec.isValid("sk-has space-1234") == false)
        #expect(AiKeyCodec.isValid("sk-newline\n1234") == false)
        #expect(AiKeyCodec.isValid("sk-中文-123456") == false)

        var secretBytes = Array("sk-top-secret-key-9999".utf8)
        AiKeyCodec.scrub(&secretBytes)
        #expect(secretBytes.isEmpty)

        // Redacted CustomStringConvertible across sensitive types
        let failure = AiFailure(kind: .badRequest, httpStatus: 400, providerReason: .invalidRequest, providerParameter: .model)
        #expect(!failure.description.contains("sk-"))
        #expect(!failure.userFacingMessageZh.contains("IN_FLIGHT"))
        #expect(!failure.userFacingMessageZh.contains("UNKNOWN"))
        #expect(!failure.userFacingMessageZh.contains("READY"))
        #expect(!failure.userFacingMessageZh.contains("revision"))

        let profile = AiProviderProfile(
            id: "corp-custom",
            name: "Private Gateway",
            protocolKind: .openAICompatible,
            baseURL: "https://secret-gateway.example.net/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: false
        )
        #expect(!profile.description.contains("secret-gateway.example.net"))
    }

    // MARK: - 2. Per-Profile Keychain Isolation & Decoupled Revision vs CredentialEpoch

    @Test("normalProviderAndModelSwitchIncrementsRevisionWithoutRotatingCredentialEpochOrBreakingSessions")
    func normalProviderAndModelSwitchIncrementsRevisionWithoutRotatingCredentialEpochOrBreakingSessions() async throws {
        let (base, sandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = sandbox.makeCredentialVault()
        #expect(vault is InMemoryCredentialVault)

        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let attachmentVault = AiAttachmentVault(sandbox: sandbox, keyStore: keyStore)

        let deepSeekId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let claudeProfile = AiProviderProfile(
            id: "claude-main",
            name: "Claude Sonnet",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 200_000,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: false
        )
        _ = try await profileStore.upsertProfile(claudeProfile)

        // Save distinct API keys in isolated per-profile Keychain slots.
        try keyStore.save(apiKey: "sk-deepseek-key-111111", forProfileId: deepSeekId)
        try keyStore.save(apiKey: "sk-ant-claude-key-222222", forProfileId: claudeProfile.id)

        // Verify disk provider_profiles_v1.json contains ZERO API keys.
        let diskJSON = try String(
            contentsOf: sandbox.aiDirectory.appendingPathComponent("provider_profiles_v1.json"),
            encoding: .utf8
        )
        #expect(!diskJSON.contains("sk-deepseek-key-111111"))
        #expect(!diskJSON.contains("sk-ant-claude-key-222222"))

        // Verify vault account keys are strictly isolated.
        let keys = try vault.allKeys()
        #expect(keys.contains("deepseek.api_key.v1"))
        #expect(keys.contains("ai.provider.claude-main.api_key.v1"))

        let dsEpochBefore = try keyStore.credentialEpoch(forProfileId: deepSeekId)
        let claudeEpochBefore = try keyStore.credentialEpoch(forProfileId: claudeProfile.id)
        #expect(dsEpochBefore != claudeEpochBefore)

        // Verify ai_credentials_v1 uses "epoch" for built-in DeepSeek and "epoch_<id>" for others.
        let prefs = PreferencesStore(sandbox: sandbox)
        let credPrefs = try await prefs.readEntries(group: AiKeyStore.credentialsPrefsGroup)
        #expect(credPrefs["epoch"] == .string(dsEpochBefore))
        #expect(credPrefs["epoch_claude-main"] == .string(claudeEpochBefore))

        // Persist encrypted sessions & attachments in BOTH profiles.
        let dsFlashPayload = Data("deepseek-flash-history-v1".utf8)
        let dsProPayload = Data("deepseek-pro-history-v1".utf8)
        let claudePayload = Data("claude-sonnet-history-v1".utf8)
        try await sessionStore.save(payload: dsFlashPayload, forProfileId: deepSeekId, modelId: "deepseek-flash")
        try await sessionStore.save(payload: dsProPayload, forProfileId: deepSeekId, modelId: "deepseek-v4-pro")
        try await sessionStore.save(payload: claudePayload, forProfileId: claudeProfile.id, modelId: claudeProfile.modelId)
        try await attachmentVault.store(id: "att-ds-1", data: Data("ds-att".utf8), profileId: deepSeekId)
        try await attachmentVault.store(id: "att-cl-1", data: Data("cl-att".utf8), profileId: claudeProfile.id)

        // Observe mutation callback & verify callback runs outside lock (re-entering keyStore.revision does not deadlock).
        final class RevCapture: @unchecked Sendable {
            let lock = NSLock()
            var observed: [UInt64] = []
        }
        let capture = RevCapture()
        let observerToken = keyStore.observeMutation { newRev in
            let readInsideCallback = keyStore.revision
            capture.lock.withLock {
                capture.observed.append(newRev)
                capture.observed.append(readInsideCallback)
            }
        }
        defer { keyStore.removeObserver(observerToken) }

        let revBeforeSwitches = keyStore.revision

        // Switch DeepSeek Flash -> V4 Pro -> Claude -> DeepSeek Flash (normal switches!)
        _ = try await profileStore.setActiveModel(profileId: deepSeekId, modelId: "deepseek-v4-pro")
        let revAfterModelSwitch = keyStore.revision
        #expect(revAfterModelSwitch == revBeforeSwitches + 1)

        _ = try await profileStore.setActiveProfile(id: claudeProfile.id)
        let revAfterProviderSwitch = keyStore.revision
        #expect(revAfterProviderSwitch == revAfterModelSwitch + 1)

        _ = try await profileStore.setActiveProfile(id: deepSeekId)
        _ = try await profileStore.setActiveModel(profileId: deepSeekId, modelId: "deepseek-flash")
        #expect(keyStore.revision == revAfterProviderSwitch + 2)

        // Observers fired for every switch without deadlock.
        let observed = capture.lock.withLock { capture.observed }
        #expect(observed.count == 8)

        // CRITICAL INVARIANT: Credential epochs MUST NOT have changed during normal switches!
        #expect(try keyStore.credentialEpoch(forProfileId: deepSeekId) == dsEpochBefore)
        #expect(try keyStore.credentialEpoch(forProfileId: claudeProfile.id) == claudeEpochBefore)

        // All encrypted sessions & attachments remain 100% intact across switches.
        #expect(try await sessionStore.load(forProfileId: deepSeekId, modelId: "deepseek-flash") == .loaded(dsFlashPayload))
        #expect(try await sessionStore.load(forProfileId: deepSeekId, modelId: "deepseek-v4-pro") == .loaded(dsProPayload))
        #expect(try await sessionStore.load(forProfileId: claudeProfile.id, modelId: claudeProfile.modelId) == .loaded(claudePayload))
        #expect(try await attachmentVault.load(id: "att-ds-1", profileId: deepSeekId) == Data("ds-att".utf8))
        #expect(try await attachmentVault.load(id: "att-cl-1", profileId: claudeProfile.id) == Data("cl-att".utf8))
    }

    @Test("rotatingOneProfileKeyOrBaseUrlIsolatesOnlyThatProfileWithoutAffectingOtherProfiles")
    func rotatingOneProfileKeyOrBaseUrlIsolatesOnlyThatProfileWithoutAffectingOtherProfiles() async throws {
        let (base, sandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = sandbox.makeCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let attachmentVault = AiAttachmentVault(sandbox: sandbox, keyStore: keyStore)

        let deepSeekId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        var openaiProfile = AiProviderProfile(
            id: "openai-custom",
            name: "OpenAI Custom",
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
        _ = try await profileStore.upsertProfile(openaiProfile)

        try keyStore.save(apiKey: "sk-ds-original-1234", forProfileId: deepSeekId)
        try keyStore.save(apiKey: "sk-oai-original-5678", forProfileId: openaiProfile.id)

        let dsEpoch0 = try keyStore.credentialEpoch(forProfileId: deepSeekId)
        let oaiEpoch0 = try keyStore.credentialEpoch(forProfileId: openaiProfile.id)

        try await sessionStore.save(payload: Data("ds-secret-chat".utf8), forProfileId: deepSeekId, modelId: "deepseek-flash")
        try await sessionStore.save(payload: Data("oai-secret-chat".utf8), forProfileId: openaiProfile.id, modelId: "gpt-4.1")
        try await attachmentVault.store(id: "att-oai-1", data: Data("oai-blob".utf8), profileId: openaiProfile.id)

        // 1. Rotate DeepSeek API key -> ONLY DeepSeek epoch rotates; OpenAI stays 100% readable!
        let revBeforeKeyRotate = keyStore.revision
        try keyStore.save(apiKey: "sk-ds-rotated-9999", forProfileId: deepSeekId)
        #expect(keyStore.revision == revBeforeKeyRotate + 1)

        let dsEpoch1 = try keyStore.credentialEpoch(forProfileId: deepSeekId)
        #expect(dsEpoch1 != dsEpoch0)
        #expect(try keyStore.credentialEpoch(forProfileId: openaiProfile.id) == oaiEpoch0)

        #expect(try await sessionStore.load(forProfileId: deepSeekId, modelId: "deepseek-flash") == .unreadable(.authenticationFailed))
        #expect(try await sessionStore.load(forProfileId: openaiProfile.id, modelId: "gpt-4.1") == .loaded(Data("oai-secret-chat".utf8)))

        // 2. Edit OpenAI baseURL -> ONLY OpenAI epoch rotates; DeepSeek epoch remains dsEpoch1!
        openaiProfile.baseURL = "https://openrouter.ai/api/v1"
        _ = try await profileStore.upsertProfile(openaiProfile)
        let oaiEpoch1 = try keyStore.credentialEpoch(forProfileId: openaiProfile.id)
        #expect(oaiEpoch1 != oaiEpoch0)
        #expect(try keyStore.credentialEpoch(forProfileId: deepSeekId) == dsEpoch1)

        #expect(try await sessionStore.load(forProfileId: openaiProfile.id, modelId: "gpt-4.1") == .unreadable(.authenticationFailed))
        await #expect(throws: AiVaultError.authenticationFailed) {
            _ = try await attachmentVault.load(id: "att-oai-1", profileId: openaiProfile.id)
        }

        // 3. Built-in DeepSeek profile cannot be deleted, whereas custom profile can be deleted cleanly.
        await #expect(throws: AiProviderProfileStoreError.cannotDeleteBuiltInDefault) {
            try await profileStore.deleteProfile(id: deepSeekId)
        }
        try await profileStore.deleteProfile(id: openaiProfile.id)
        #expect(await profileStore.profile(id: openaiProfile.id) == nil)
        #expect(keyStore.hasApiKey(forProfileId: openaiProfile.id) == false)
    }

    @Test("keyStoreEnforcesStaleRevisionAllowEmptyForLanAndFailClosedEpochPersistence")
    func keyStoreEnforcesStaleRevisionAllowEmptyForLanAndFailClosedEpochPersistence() throws {
        let (base, sandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let ollamaId = "lan-ollama-1"

        // Empty key fails when allowEmpty == false, succeeds with nil bytes when allowEmpty == true.
        let rev0 = keyStore.revision
        #expect(throws: AiKeyStoreError.missingApiKey) {
            _ = try keyStore.withCredentialBytes(forProfileId: ollamaId, expectedRevision: rev0, allowEmpty: false) { _ in 1 }
        }
        let emptyResult = try keyStore.withCredentialBytes(forProfileId: ollamaId, expectedRevision: rev0, allowEmpty: true) { bytes in
            bytes == nil
        }
        #expect(emptyResult == true)

        // Stale revision rejected even when allowEmpty == true.
        _ = keyStore.notifyActiveSelectionChanged()
        #expect(throws: AiKeyStoreError.staleRevision) {
            _ = try keyStore.withCredentialBytes(forProfileId: ollamaId, expectedRevision: rev0, allowEmpty: true) { _ in 1 }
        }

        // Fail-closed when epoch file write fails.
        let failingKeyStore = AiKeyStore(
            vault: InMemoryCredentialVault(),
            preferencesDirectory: sandbox.preferencesDirectory,
            epochWriteHook: { _, _ in false }
        )
        #expect(throws: AiKeyStoreError.failedWrite) {
            try failingKeyStore.save(apiKey: "sk-valid-key-12345", forProfileId: ollamaId)
        }
    }

    // MARK: - 3. AiSessionStore Fail-Closed Missing Master Key, Verified preserveUnreadable & 32 MiB Cap

    @Test("sessionStoreFailsClosedOnMissingMasterKeyUntilVerifiedPreserveUnreadableAndEnforcesHeadroom")
    func sessionStoreFailsClosedOnMissingMasterKeyUntilVerifiedPreserveUnreadableAndEnforcesHeadroom() async throws {
        let (base, sandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let profileId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let modelId = "deepseek-flash"

        let originalPayload = Data("precious-encrypted-conversation-data".utf8)
        try await sessionStore.save(payload: originalPayload, forProfileId: profileId, modelId: modelId)
        #expect(try await sessionStore.load(forProfileId: profileId, modelId: modelId) == .loaded(originalPayload))
        #expect(await sessionStore.hasTurnHeadroom(forProfileId: profileId, modelId: modelId) == true)

        let slotURL = await sessionStore.slotFileURL(forProfileId: profileId, modelId: modelId)
        let rawCiphertextOnDisk = try Data(contentsOf: slotURL)
        #expect(!rawCiphertextOnDisk.isEmpty)

        // Delete session master key from Keychain -> ciphertext now has missing master key!
        try keyStore.deleteMasterKey(account: AiKeyStore.sessionMasterKeyAccount)

        // Load MUST fail closed as .unreadable(.missingMasterKey) and MUST NOT erase or overwrite the file!
        #expect(try await sessionStore.load(forProfileId: profileId, modelId: modelId) == .unreadable(.missingMasterKey))
        #expect(try Data(contentsOf: slotURL) == rawCiphertextOnDisk)

        // Attempting to save a fresh session before preserveUnreadable MUST fail closed!
        await #expect(throws: AiSessionStoreError.unreadableSessionMustBePreserved) {
            try await sessionStore.save(payload: Data("new-session".utf8), forProfileId: profileId, modelId: modelId)
        }
        #expect(try Data(contentsOf: slotURL) == rawCiphertextOnDisk)

        // Calling preserveUnreadable copies bytes durably, verifies byte-for-byte readback, then unlocks fresh writes.
        let preservedURL = try await sessionStore.preserveUnreadable(forProfileId: profileId, modelId: modelId)
        let preservedBytes = try Data(contentsOf: preservedURL)
        #expect(preservedBytes == rawCiphertextOnDisk)
        #expect(!FileManager.default.fileExists(atPath: slotURL.path))

        // Fresh session save now succeeds cleanly with a newly generated master key.
        let freshPayload = Data("fresh-session-after-preserve".utf8)
        try await sessionStore.save(payload: freshPayload, forProfileId: profileId, modelId: modelId)
        #expect(try await sessionStore.load(forProfileId: profileId, modelId: modelId) == .loaded(freshPayload))

        // Tampering ciphertext tag fails closed.
        var tampered = try Data(contentsOf: slotURL)
        tampered[tampered.count - 1] ^= 0xFF
        #expect(DurableFileStore.writeAtomicDurable(data: tampered, to: slotURL))
        #expect(try await sessionStore.load(forProfileId: profileId, modelId: modelId) == .unreadable(.authenticationFailed))

        // Headroom check respects 32 MiB cap.
        #expect(await sessionStore.hasTurnHeadroom(
            forProfileId: profileId,
            modelId: modelId,
            additionalEstimatedBytes: AiChatPolicy.maxSessionEncryptedBytes
        ) == false)
    }

    // MARK: - 4. AiAttachmentVault, AiPrivateImageVault (Magic 0x484F5932 + SHA-256) & Quotas

    @Test("attachmentAndPrivateImageVaultsEnforceAadMagicSha256AndQuotas")
    func attachmentAndPrivateImageVaultsEnforceAadMagicSha256AndQuotas() async throws {
        let (base, sandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileId = AiProviderPresetCatalog.builtInDeepSeekProfileId

        let attVault = AiAttachmentVault(sandbox: sandbox, keyStore: keyStore, maxItems: 2, maxTotalBytes: 4_096)
        try await attVault.store(id: "doc-1", data: Data("hello-doc-1".utf8), profileId: profileId)
        try await attVault.store(id: "doc-2", data: Data("hello-doc-2".utf8), profileId: profileId)
        #expect(try await attVault.load(id: "doc-1", profileId: profileId) == Data("hello-doc-1".utf8))

        // Item count quota exceeded (3rd item when maxItems == 2).
        await #expect(throws: AiVaultError.quotaExceeded) {
            try await attVault.store(id: "doc-3", data: Data("hello-doc-3".utf8), profileId: profileId)
        }
        // Reject invalid attachment id with path traversal.
        await #expect(throws: AiVaultError.invalidIdentifier) {
            try await attVault.store(id: "../evil", data: Data("x".utf8), profileId: profileId)
        }

        // PrivateImageVault: verifies Magic 0x484F5932 ("HOY2") + epoch + SHA-256 + AES-GCM AAD.
        let imageVault = AiPrivateImageVault(sandbox: sandbox, keyStore: keyStore, maxItems: 2, maxTotalBytes: 8_192)
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        try await imageVault.store(id: "img-1", imageData: fakeJPEG, profileId: profileId)
        #expect(try await imageVault.load(id: "img-1", profileId: profileId) == fakeJPEG)

        let imgURL = await imageVault.fileURL(for: "img-1")
        var imgBytes = try Data(contentsOf: imgURL)
        #expect(Array(imgBytes.prefix(4)) == [0x48, 0x4F, 0x59, 0x32]) // 0x484F5932

        // Corrupt magic -> rejected.
        var badMagic = imgBytes
        badMagic[0] = 0x00
        #expect(DurableFileStore.writeAtomicDurable(data: badMagic, to: imgURL))
        await #expect(throws: AiVaultError.corruptedFormat) {
            _ = try await imageVault.load(id: "img-1", profileId: profileId)
        }

        // Restore valid bytes then corrupt ciphertext tag -> rejected.
        imgBytes[imgBytes.count - 1] ^= 0xAA
        #expect(DurableFileStore.writeAtomicDurable(data: imgBytes, to: imgURL))
        await #expect(throws: AiVaultError.authenticationFailed) {
            _ = try await imageVault.load(id: "img-1", profileId: profileId)
        }
    }

    // MARK: - 5. AiUsageStore, AiReasoningEffort, AiConsentPolicy & AiDiagnosticRecorder

    @Test("usageStoreReasoningConsentAndSanitizedDiagnosticsRoundtrip")
    func usageStoreReasoningConsentAndSanitizedDiagnosticsRoundtrip() async throws {
        let (base, sandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: base) }

        // Usage counters
        let usageStore = AiUsageStore(sandbox: sandbox)
        try await usageStore.record(
            profileId: "deepseek-official",
            modelId: "deepseek-flash",
            inputTokens: 1_200,
            outputTokens: 350,
            reasoningTokens: 180,
            ocrPages: 2,
            webSearches: 1,
            atMs: 1_760_000_000_000
        )
        let reloadedUsage = AiUsageStore(sandbox: sandbox)
        let snap = await reloadedUsage.snapshot()
        let entry = try #require(snap.entries["deepseek-official::deepseek-flash"])
        #expect(entry.requestCount == 1)
        #expect(entry.inputTokens == 1_200)
        #expect(entry.outputTokens == 350)
        #expect(entry.reasoningTokens == 180)
        #expect(entry.ocrPages == 2)
        #expect(entry.webSearches == 1)

        // Reasoning effort in PreferenceGroup.aiReasoning
        let prefs = PreferencesStore(sandbox: sandbox)
        #expect(try await AiReasoningEffort.load(from: prefs) == .high)
        try await AiReasoningEffort.max.save(to: prefs)
        #expect(try await AiReasoningEffort.load(from: prefs) == .max)

        // Consent policy in non-backed-up ai_consent
        let consent = AiConsentPolicy(preferencesStore: prefs)
        #expect(try await consent.hasAcceptedConsent(forProfileId: "deepseek-official") == false)
        try await consent.recordConsent(forProfileId: "deepseek-official", acceptedAtMs: 1_760_000_000_000)
        #expect(try await consent.hasAcceptedConsent(forProfileId: "deepseek-official") == true)
        try await consent.revokeConsent(forProfileId: "deepseek-official")
        #expect(try await consent.hasAcceptedConsent(forProfileId: "deepseek-official") == false)

        // Sanitized closed-set diagnostics into TraceStore
        let traceStore = TraceStore(directory: sandbox.tracesDirectory)
        let diagnostics = AiDiagnosticRecorder(traceStore: traceStore)
        diagnostics.record(
            .requestFailed,
            protocolKind: .geminiNative,
            failureKind: .auth,
            httpStatus: 401
        )
        await traceStore.flush()
        let exported = try await traceStore.exportSnapshot()
        let combined = exported.segments.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        #expect(combined.contains("ai.request_failed"))
        #expect(combined.contains("gemini_native"))
        #expect(combined.contains("401"))
    }
}
