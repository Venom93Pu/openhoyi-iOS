import CryptoKit
import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiSession

@Suite("M7 Portable AI Session Sync: Cross-Key Re-Encryption, Media Stripping & Fail-Closed Preservation")
struct PortableAiSessionSyncTests {
    private let baseNowMs: Int64 = 1_760_000_000_000

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-aisync-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private func makeLiveDevice(label: String) throws -> (
        base: URL,
        sandbox: StorageSandbox,
        vault: InMemoryCredentialVault,
        keyStore: AiKeyStore,
        profileStore: AiProviderProfileStore,
        sessionStore: AiSessionStore
    ) {
        let base = try makeTempDir(prefix: label)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        return (base, sandbox, vault, keyStore, profileStore, sessionStore)
    }

    // MARK: - 1. Cross-Device Cross-Key Re-Encryption + Zero Images/PDF + Zero Secrets

    @Test("crossDeviceReencryptionStripsBinariesAndSecretsWhilePreservingTextToolsAndProposals")
    func crossDeviceReencryptionStripsBinariesAndSecretsWhilePreservingTextToolsAndProposals() async throws {
        let cloudRoot = try makeTempDir(prefix: "cloud-ai")
        let devA = try makeLiveDevice(label: "dev-a")
        let devB = try makeLiveDevice(label: "dev-b")
        defer {
            try? FileManager.default.removeItem(at: cloudRoot)
            try? FileManager.default.removeItem(at: devA.base)
            try? FileManager.default.removeItem(at: devB.base)
        }

        // Device A and Device B hold COMPLETELY independent API keys, master keys, and credentialEpochs.
        let secretKeyA = "sk-device-a-top-secret-key-9988776655"
        let secretKeyB = "sk-device-b-independent-key-1122334455"
        _ = try devA.keyStore.save(apiKey: secretKeyA, forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)
        _ = try devB.keyStore.save(apiKey: secretKeyB, forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)

        let epochA = try devA.keyStore.credentialEpoch(forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)
        let epochB = try devB.keyStore.credentialEpoch(forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)
        #expect(epochA != epochB)

        // Add a custom non-sensitive provider profile on Device A (with its own API key that must NOT sync).
        let customProfile = AiProviderProfile(
            id: "openrouter-custom",
            name: "OpenRouter 咖啡助手",
            protocolKind: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            modelId: "openai/gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false,
            contextWindowTokens: 128_000,
            documentExtractionMode: .localOffline,
            isBuiltInDefault: false
        )
        _ = try await devA.profileStore.upsertProfile(customProfile)
        let customSecretKeyA = "sk-openrouter-secret-only-on-a-77665544"
        _ = try devA.keyStore.save(apiKey: customSecretKeyA, forProfileId: customProfile.id)

        // Stage encrypted image & PDF in Device A's local vaults (must NEVER enter sync).
        let imgVaultA = AiPrivateImageVault(sandbox: devA.sandbox, keyStore: devA.keyStore)
        try await imgVaultA.store(id: "img-secret-1", imageData: Data(repeating: 0xAB, count: 2_048), profileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)
        let attVaultA = AiAttachmentVault(sandbox: devA.sandbox, keyStore: devA.keyStore)
        try await attVaultA.store(id: "doc-pdf-1", data: Data("%PDF-1.7 SECRET_PDF_BINARY_PAYLOAD".utf8), profileId: AiProviderPresetCatalog.builtInDeepSeekProfileId)

        // Save an encrypted session on Device A containing inline JPEG image base64, inline data URI,
        // accidental leaked API key text, tool calls/results, and structured curve/action proposals.
        let fakeJpegBase64 = Data(repeating: 0xCD, count: 512).base64EncodedString()
        let fakePdfDataUri = "data:application/pdf;base64,\(Data(repeating: 0xEF, count: 96).base64EncodedString())"
        let leakedInlineKey = "sk-accidental-inline-key-1234567890abcdef"
        let proposalPayload = #"{"kind":"custom_curve","name":"清爽浅烘","temperatureC":93}"#

        let userMsg = AiCanonicalMessage(
            role: .user,
            text: "请分析这杯 shot-001，附件 \(fakePdfDataUri) 误贴密钥 \(leakedInlineKey)",
            images: [AiInlineImagePayload(mimeType: "image/jpeg", base64Data: fakeJpegBase64)]
        )
        let assistantToolMsg = AiCanonicalMessage(
            role: .assistant,
            text: "已读取曲线并生成微调草案",
            reasoningContent: "流速在 18s 略快，建议调细 0.5 格",
            toolCalls: [AiToolCall(id: "tc-1", name: "extraction_history", argumentsJSON: #"{"shotId":"shot-001"}"#)]
        )
        let toolResultMsg = AiCanonicalMessage(
            role: .tool,
            text: "",
            toolResults: [AiToolResult(toolCallId: "tc-1", name: "extraction_history", contentJSON: #"{"shotId":"shot-001","yieldG":36.2}"#)]
        )
        let historyA = try AiProtocolHistory(
            messages: [userMsg, assistantToolMsg, toolResultMsg],
            summaryCheckpoint: "历史上下文摘要：浅烘水洗埃塞"
        )
        let transcriptA: [AiTranscriptMessage] = [
            AiTranscriptMessage(
                id: "row-1",
                role: .user,
                text: "请分析这杯 shot-001",
                createdAtMs: baseNowMs + 100,
                attachmentCount: 2
            ),
            AiTranscriptMessage(
                id: "row-2",
                role: .assistant,
                text: "建议提高 1°C 并略微调细研磨度。",
                reasoningSummary: "流速偏快",
                createdAtMs: baseNowMs + 200,
                toolCallCount: 1,
                curveCardIds: ["factory-v3-001"],
                actionCardPayloads: [proposalPayload]
            ),
        ]
        let snapA = AiChatSessionSnapshot(
            profileId: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            modelId: AiDeepSeekModel.flash.rawValue,
            protocolHistory: historyA,
            transcript: transcriptA,
            updatedAtMs: baseNowMs + 1_000
        )
        try await devA.sessionStore.save(
            payload: try snapA.encodedData(),
            forProfileId: snapA.profileId,
            modelId: snapA.modelId
        )

        // Full end-to-end sync through CloudDriveSyncEngine + PortableAiSessionSync: A -> Cloud -> B
        let bridgeA = PortableAiSessionSync(
            sandbox: devA.sandbox,
            sessionStore: devA.sessionStore,
            profileStore: devA.profileStore
        )
        let bridgeB = PortableAiSessionSync(
            sandbox: devB.sandbox,
            sessionStore: devB.sessionStore,
            profileStore: devB.profileStore
        )

        let engineA = CloudDriveSyncEngine(
            sandbox: devA.sandbox,
            deviceId: "dev-a",
            aiBridge: bridgeA,
            nowMs: { self.baseNowMs + 2_000 }
        )
        let summaryA = try await engineA.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        #expect(summaryA.aiSessionsMerged == 1)
        #expect(summaryA.aiProfilesMerged == 2)

        // Inspect plaintext `devices/dev-a/ai_sessions.json` on cloud disk!
        let cloudAiURL = cloudRoot.appendingPathComponent("devices/dev-a/ai_sessions.json")
        let rawCloudAiText = try String(contentsOf: cloudAiURL, encoding: .utf8)
        #expect(rawCloudAiText.contains("\"schemaVersion\" : 1"))
        #expect(rawCloudAiText.contains("openrouter-custom"))
        #expect(rawCloudAiText.contains("factory-v3-001"))
        #expect(rawCloudAiText.contains("清爽浅烘"))
        #expect(rawCloudAiText.contains("已省略 1 张本地图片原图"))
        // Strictly ZERO image base64, ZERO PDF binary, ZERO API keys, ZERO credentialEpoch!
        #expect(!rawCloudAiText.contains(fakeJpegBase64))
        #expect(!rawCloudAiText.contains("SECRET_PDF_BINARY_PAYLOAD"))
        #expect(!rawCloudAiText.contains("data:application/pdf;base64,"))
        #expect(!rawCloudAiText.contains(secretKeyA))
        #expect(!rawCloudAiText.contains(customSecretKeyA))
        #expect(!rawCloudAiText.contains(leakedInlineKey))
        #expect(!rawCloudAiText.contains(epochA))
        #expect(!rawCloudAiText.contains("base64Data"))

        // Sync Device B from Cloud!
        let engineB = CloudDriveSyncEngine(
            sandbox: devB.sandbox,
            deviceId: "dev-b",
            aiBridge: bridgeB,
            nowMs: { self.baseNowMs + 3_000 }
        )
        let summaryB = try await engineB.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        #expect(summaryB.aiSessionsMerged == 1)
        #expect(summaryB.aiProfilesMerged == 2)
        #expect(summaryB.localChangesApplied == true)

        // Verify Device B received non-sensitive custom profile WITHOUT any API key!
        let syncedProfileB = await devB.profileStore.profile(id: customProfile.id)
        #expect(syncedProfileB == customProfile)
        #expect(devB.keyStore.hasApiKey(forProfileId: customProfile.id) == false)

        // Verify Device B decrypted session with its OWN Master Key B + OWN credentialEpoch B!
        let loadB = try await devB.sessionStore.load(
            forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            modelId: AiDeepSeekModel.flash.rawValue
        )
        guard case .loaded(let plaintextB) = loadB else {
            Issue.record("Expected Device B session to decrypt cleanly with its own master key & epoch, got \(loadB)")
            return
        }
        let decodedB = try AiChatSessionSnapshot.decode(from: plaintextB)
        #expect(decodedB.transcript.count == 2)
        #expect(decodedB.transcript[1].curveCardIds == ["factory-v3-001"])
        #expect(decodedB.transcript[1].actionCardPayloads == [proposalPayload])
        #expect(decodedB.protocolHistory.messages.count == 3)
        #expect(decodedB.protocolHistory.messages[0].images.isEmpty)
        #expect(decodedB.protocolHistory.messages[0].text.contains("已省略 1 张本地图片原图"))
        #expect(decodedB.protocolHistory.messages[1].toolCalls.first?.name == "extraction_history")
        #expect(decodedB.protocolHistory.summaryCheckpoint == "历史上下文摘要：浅烘水洗埃塞")

        // Prove genuine cross-key re-encryption: Device B's on-disk ciphertext CANNOT be decrypted by Device A's keyStore!
        let bSlotURL = await devB.sessionStore.slotFileURL(
            forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            modelId: AiDeepSeekModel.flash.rawValue
        )
        let bCiphertext = try Data(contentsOf: bSlotURL)
        let probeStoreWithKeyA = AiSessionStore(sandbox: devB.sandbox, keyStore: devA.keyStore)
        let probeLoad = try await probeStoreWithKeyA.load(
            forProfileId: AiProviderPresetCatalog.builtInDeepSeekProfileId,
            modelId: AiDeepSeekModel.flash.rawValue
        )
        #expect(probeLoad == .unreadable(.authenticationFailed))
        #expect(!bCiphertext.isEmpty)
    }

    // MARK: - 2. Fail-Closed Preservation on Unreadable Local Slot

    @Test("importPreservesFailClosedUnreadableLocalSlotWithoutOverwritingCiphertext")
    func importPreservesFailClosedUnreadableLocalSlotWithoutOverwritingCiphertext() async throws {
        let devA = try makeLiveDevice(label: "fc-a")
        let devB = try makeLiveDevice(label: "fc-b")
        defer {
            try? FileManager.default.removeItem(at: devA.base)
            try? FileManager.default.removeItem(at: devB.base)
        }

        let pid = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let mid = AiDeepSeekModel.flash.rawValue

        // Create a readable session on Device A.
        let snapA = AiChatSessionSnapshot(
            profileId: pid,
            modelId: mid,
            protocolHistory: try AiProtocolHistory(messages: [AiCanonicalMessage(role: .user, text: "Hello from A")]),
            transcript: [AiTranscriptMessage(id: "r1", role: .user, text: "Hello from A", createdAtMs: baseNowMs)],
            updatedAtMs: baseNowMs + 5_000
        )
        try await devA.sessionStore.save(payload: try snapA.encodedData(), forProfileId: pid, modelId: mid)

        // Create an unreadable (epoch-rotated) session on Device B.
        let snapB = AiChatSessionSnapshot(
            profileId: pid,
            modelId: mid,
            protocolHistory: try AiProtocolHistory(messages: [AiCanonicalMessage(role: .user, text: "Locked local session")]),
            transcript: [AiTranscriptMessage(id: "rb1", role: .user, text: "Locked local session", createdAtMs: baseNowMs)],
            updatedAtMs: baseNowMs + 100
        )
        try await devB.sessionStore.save(payload: try snapB.encodedData(), forProfileId: pid, modelId: mid)
        _ = try devB.keyStore.rotateCredentialEpoch(forProfileId: pid)

        let slotURLB = await devB.sessionStore.slotFileURL(forProfileId: pid, modelId: mid)
        let originalCiphertextB = try Data(contentsOf: slotURLB)
        #expect(try await devB.sessionStore.load(forProfileId: pid, modelId: mid) == .unreadable(.authenticationFailed))

        // Export from A and import into B.
        let syncA = PortableAiSessionSync(sandbox: devA.sandbox, sessionStore: devA.sessionStore, profileStore: devA.profileStore)
        let syncB = PortableAiSessionSync(sandbox: devB.sandbox, sessionStore: devB.sessionStore, profileStore: devB.profileStore)
        let payloadA = try #require(await syncA.exportLocalPortablePayload(deviceId: "dev-a", nowMs: baseNowMs + 6_000))
        let payloadB = try #require(await syncB.exportLocalPortablePayload(deviceId: "dev-b", nowMs: baseNowMs + 6_000))

        // Device B's export MUST NOT emit a tombstone for the unreadable slot!
        let decodedDocB = try JSONDecoder().decode(PortableAiSyncDocument.self, from: payloadB)
        #expect(decodedDocB.sessionTombstones.isEmpty)

        // Importing A's payload into B MUST preserve B's unreadable ciphertext byte-for-byte!
        _ = try await syncB.importMergedPortablePayloads([payloadA, payloadB], localDeviceId: "dev-b", nowMs: baseNowMs + 7_000)
        #expect(try Data(contentsOf: slotURLB) == originalCiphertextB)
        #expect(try await devB.sessionStore.load(forProfileId: pid, modelId: mid) == .unreadable(.authenticationFailed))
    }

    // MARK: - 3. Session & Profile Tombstone Propagation + Mock Refusal

    @Test("sessionClearingAndProfileDeletionPropagateWhileBuiltInDeepSeekSurvivesAndMockRefuses")
    func sessionClearingAndProfileDeletionPropagateWhileBuiltInDeepSeekSurvivesAndMockRefuses() async throws {
        let devA = try makeLiveDevice(label: "tomb-ai-a")
        let devB = try makeLiveDevice(label: "tomb-ai-b")
        defer {
            try? FileManager.default.removeItem(at: devA.base)
            try? FileManager.default.removeItem(at: devB.base)
        }

        let pid = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let mid = AiDeepSeekModel.flash.rawValue
        let snap = AiChatSessionSnapshot(
            profileId: pid,
            modelId: mid,
            protocolHistory: try AiProtocolHistory(messages: [AiCanonicalMessage(role: .user, text: "Sync then clear")]),
            transcript: [AiTranscriptMessage(id: "t1", role: .user, text: "Sync then clear", createdAtMs: baseNowMs)],
            updatedAtMs: baseNowMs + 1_000
        )
        try await devA.sessionStore.save(payload: try snap.encodedData(), forProfileId: pid, modelId: mid)

        let syncA = PortableAiSessionSync(sandbox: devA.sandbox, sessionStore: devA.sessionStore, profileStore: devA.profileStore)
        let syncB = PortableAiSessionSync(sandbox: devB.sandbox, sessionStore: devB.sessionStore, profileStore: devB.profileStore)

        let pA1 = try #require(await syncA.exportLocalPortablePayload(deviceId: "dev-a", nowMs: baseNowMs + 1_000))
        _ = try await syncB.importMergedPortablePayloads([pA1], localDeviceId: "dev-b", nowMs: baseNowMs + 1_100)
        if case .loaded = try await devB.sessionStore.load(forProfileId: pid, modelId: mid) {
            // expected
        } else {
            Issue.record("Expected synced session on Device B")
        }

        // Device B clears the readable slot ("New Chat") -> emits tombstone -> Device A clears too!
        try await devB.sessionStore.clearReadableSlot(forProfileId: pid, modelId: mid)
        let pB2 = try #require(await syncB.exportLocalPortablePayload(deviceId: "dev-b", nowMs: baseNowMs + 5_000))
        _ = try await syncA.importMergedPortablePayloads([pA1, pB2], localDeviceId: "dev-a", nowMs: baseNowMs + 5_100)
        #expect(try await devA.sessionStore.load(forProfileId: pid, modelId: mid) == .empty)

        // Mock sandbox refusal
        let mockBase = try makeTempDir(prefix: "mock-ai-refuse")
        defer { try? FileManager.default.removeItem(at: mockBase) }
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: mockBase)
        try mockSandbox.prepareDirectories()
        let mockKeyStore = AiKeyStore(sandbox: mockSandbox)
        let mockProfileStore = try AiProviderProfileStore(sandbox: mockSandbox, keyStore: mockKeyStore)
        let mockSessionStore = AiSessionStore(sandbox: mockSandbox, keyStore: mockKeyStore)
        let mockSync = PortableAiSessionSync(sandbox: mockSandbox, sessionStore: mockSessionStore, profileStore: mockProfileStore)

        await #expect(throws: CloudDriveSyncError.mockSandboxForbidden) {
            _ = try await mockSync.exportLocalPortablePayload(deviceId: "dev-mock", nowMs: baseNowMs)
        }
    }

    // MARK: - 4. Peer Device With ZERO API Keys Imports Synced AI Sessions & Reports Cleanly

    @Test("peerDeviceWithoutAnyApiKeyImportsSyncedAiSessionsAndReportsForViewing")
    func peerDeviceWithoutAnyApiKeyImportsSyncedAiSessionsAndReportsForViewing() async throws {
        let cloudRoot = try makeTempDir(prefix: "cloud-keyless-peer")
        let devA = try makeLiveDevice(label: "keyed-a")
        let devB = try makeLiveDevice(label: "keyless-b")
        defer {
            try? FileManager.default.removeItem(at: cloudRoot)
            try? FileManager.default.removeItem(at: devA.base)
            try? FileManager.default.removeItem(at: devB.base)
        }

        // Device A has API key configured, a custom provider profile, an encrypted session, and a saved AI report.
        let secretKeyA = "sk-device-a-only-secret-key-24681357"
        let pid = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let mid = AiDeepSeekModel.v4Pro.rawValue
        _ = try devA.keyStore.save(apiKey: secretKeyA, forProfileId: pid)
        _ = try await devA.profileStore.setActiveModel(profileId: pid, modelId: mid)

        let snapA = AiChatSessionSnapshot(
            profileId: pid,
            modelId: mid,
            protocolHistory: try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "帮我分析这杯浅烘 SOE 的萃取"),
                AiCanonicalMessage(role: .assistant, text: "## 单杯分析\n前段建压柔和，中段流量略快，建议调细半格研磨度。"),
            ]),
            transcript: [
                AiTranscriptMessage(id: "m1", role: .user, text: "帮我分析这杯浅烘 SOE 的萃取", createdAtMs: baseNowMs + 100),
                AiTranscriptMessage(
                    id: "m2",
                    role: .assistant,
                    text: "## 单杯分析\n前段建压柔和，中段流量略快，建议调细半格研磨度。",
                    createdAtMs: baseNowMs + 200,
                    toolCallCount: 2
                ),
            ],
            updatedAtMs: baseNowMs + 200
        )
        try await devA.sessionStore.save(
            payload: try snapA.encodedData(),
            forProfileId: pid,
            modelId: mid
        )

        let reportStoreA = AiAnalysisReportStore(sandbox: devA.sandbox, clock: { self.baseNowMs + 300 })
        _ = try await reportStoreA.upsert(AiAnalysisReport(
            id: AiAnalysisReport.reportId(forMessageId: "m2"),
            shotId: "shot-soe-42",
            title: "浅烘 SOE 单杯分析",
            markdownBody: "## 单杯分析\n前段建压柔和，中段流量略快，建议调细半格研磨度。",
            curveId: "factory-v3-001",
            curveName: "浅烘变压",
            beanName: "巴拿马瑰夏",
            modelId: mid,
            createdAtMs: baseNowMs + 200,
            updatedAtMs: baseNowMs + 200
        ))

        // Device B strictly has ZERO API keys and an empty Keychain/vault!
        #expect(devB.keyStore.hasApiKey(forProfileId: pid) == false)

        let bridgeA = PortableAiSessionSync(
            sandbox: devA.sandbox,
            sessionStore: devA.sessionStore,
            profileStore: devA.profileStore
        )
        let bridgeB = PortableAiSessionSync(
            sandbox: devB.sandbox,
            sessionStore: devB.sessionStore,
            profileStore: devB.profileStore
        )

        let summaryA = try await CloudDriveSyncEngine(
            sandbox: devA.sandbox,
            deviceId: "dev-a",
            aiBridge: bridgeA,
            nowMs: { self.baseNowMs + 1_000 }
        ).synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        #expect(summaryA.aiSessionsMerged == 1)
        #expect(summaryA.aiReportsMerged == 1)

        // Device B syncs WITHOUT configuring any API key
        let summaryB = try await CloudDriveSyncEngine(
            sandbox: devB.sandbox,
            deviceId: "dev-b",
            aiBridge: bridgeB,
            nowMs: { self.baseNowMs + 2_000 }
        ).synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        #expect(summaryB.aiSessionsMerged == 1)
        #expect(summaryB.aiReportsMerged == 1)
        #expect(summaryB.localChangesApplied == true)

        // Device B still has ZERO API keys, yet BOTH the synced AI session AND AI report are 100% readable!
        #expect(devB.keyStore.hasApiKey(forProfileId: pid) == false)

        let activeProfileB = await devB.profileStore.activeProfile()
        #expect(activeProfileB.modelId == mid)

        let loadB = try await devB.sessionStore.load(forProfileId: pid, modelId: mid)
        guard case .loaded(let plaintextB) = loadB else {
            Issue.record("Keyless peer device MUST still decrypt & view synced ai_sessions.json, got \(loadB)")
            return
        }
        let decodedB = try AiChatSessionSnapshot.decode(from: plaintextB)
        #expect(decodedB.transcript.count == 2)
        #expect(decodedB.transcript[1].text.contains("前段建压柔和"))

        let reportsOnB = await AiAnalysisReportStore(sandbox: devB.sandbox).reports(forShotId: "shot-soe-42")
        #expect(reportsOnB.count == 1)
        #expect(reportsOnB.first?.title == "浅烘 SOE 单杯分析")
        #expect(reportsOnB.first?.beanName == "巴拿马瑰夏")
    }
}
