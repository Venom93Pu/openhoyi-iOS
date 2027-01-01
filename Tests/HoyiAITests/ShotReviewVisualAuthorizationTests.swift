import Foundation
import HoyiData
import Testing
@testable import HoyiAI

@Suite("ShotReview Visual Grant v2 & ModelId Vision Gate")
struct ShotReviewVisualAuthorizationTests {
    // MARK: - Helpers

    private final class FlakyWriteVault: CredentialVault, @unchecked Sendable {
        private let inner = InMemoryCredentialVault()
        private let lock = NSLock()
        private var _failWrite = false
        private var _failDelete = false

        var failWrite: Bool {
            get { lock.withLock { _failWrite } }
            set { lock.withLock { _failWrite = newValue } }
        }

        var failDelete: Bool {
            get { lock.withLock { _failDelete } }
            set { lock.withLock { _failDelete = newValue } }
        }

        func read(key: String) throws -> Data? {
            try inner.read(key: key)
        }

        func write(_ value: Data, forKey key: String) throws {
            if failWrite {
                throw CredentialVaultError.osStatus(-25300)
            }
            try inner.write(value, forKey: key)
        }

        func delete(key: String) throws {
            if failDelete {
                throw CredentialVaultError.osStatus(-25300)
            }
            try inner.delete(key: key)
        }

        func allKeys() throws -> Set<String> {
            try inner.allKeys()
        }
    }

    private func makeSandbox(mode: AppRuntimeMode = .mock) throws -> (base: URL, sandbox: StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("shot-review-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    private func makeSamplePoints(count: Int = 40) -> [ShotPoint] {
        (0..<count).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx * 500),
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: idx * 3,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: idx * 20,
                scaleFlowHundredths: 180,
                brewing: true,
                beverageHundredthsGram: idx * 18,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }
    }

    private func makeOpenAIStyleReviewSSE(good: String, deviation: String, nextCup: String) -> [Data] {
        let reviewObj: [String: String] = [
            "good": good,
            "deviation": deviation,
            "nextCup": nextCup,
        ]
        let reviewData = try! JSONSerialization.data(withJSONObject: reviewObj, options: [.sortedKeys])
        let reviewStr = String(decoding: reviewData, as: UTF8.self)
        let escapedArr = try! JSONSerialization.data(withJSONObject: [reviewStr], options: [])
        let escaped = String(String(decoding: escapedArr, as: UTF8.self).dropFirst().dropLast())
        return [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\(escaped)},\"finish_reason\":null}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n".utf8),
            Data("data: [DONE]\n\n".utf8),
        ]
    }

    // MARK: - 1. ModelId-Aware Vision Gate (DeepSeek v4-pro + deepseek-flash)

    @Test("DeepSeek v4-pro chat profile allows deepseek-flash auto-review vision via modelId check")
    func testDeepSeekV4ProAllowsFlashVisionRequest() throws {
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .v4Pro)
        #expect(profile.capabilities.supportsVision == false)
        #expect(AiModelPolicy.supportsVision(for: profile, modelId: AiDeepSeekModel.v4Pro.rawValue) == false)
        #expect(AiModelPolicy.supportsVision(for: profile, modelId: AiDeepSeekModel.flash.rawValue) == true)

        let dummyImage = AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AA==")

        let flashRequest = AiCanonicalTurnRequest(
            profile: profile,
            modelId: AiDeepSeekModel.flash.rawValue,
            systemPrompt: "s",
            messages: [AiCanonicalMessage(role: .user, text: "hi", images: [dummyImage])],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low
        )
        #expect(throws: Never.self) {
            try AiWireJSON.ensureVisionAllowed(for: flashRequest)
        }

        // Building a real DeepSeek URLRequest on v4-pro profile targeting deepseek-flash MUST succeed
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let keyStore = AiKeyStore(sandbox: sandbox, vault: InMemoryCredentialVault())
        let adapter = DeepSeekOfficialAdapter(transport: AiSafeTransport(keyStore: keyStore))
        let urlRequest = try adapter.buildURLRequest(for: flashRequest)
        let bodyText = String(decoding: urlRequest.httpBody ?? Data(), as: UTF8.self)
        #expect(bodyText.contains("\"model\":\"deepseek-flash\""))
        #expect(bodyText.contains("image_url"))

        // Attempting to attach an image when executing on deepseek-v4-pro MUST still be blocked
        let v4ProRequest = AiCanonicalTurnRequest(
            profile: profile,
            modelId: AiDeepSeekModel.v4Pro.rawValue,
            systemPrompt: "s",
            messages: [AiCanonicalMessage(role: .user, text: "hi", images: [dummyImage])],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low
        )
        #expect(throws: AiFailure(kind: .visionUnsupported)) {
            try AiWireJSON.ensureVisionAllowed(for: v4ProRequest)
        }
    }

    // MARK: - 2. Review Focus #4: Keychain Grant v2 Auto-Reset on BaseURL / Profile / Epoch / Vision Changes

    @Test("Review Focus #4: Visual auto-review grant auto-resets on baseURL change, profile switch, or API key epoch rotation")
    func testVisualAutoReviewAutoResetsOnBaseUrlOrProfileChange() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = FlakyWriteVault()
        let keyStore = AiKeyStore(sandbox: sandbox, vault: vault)
        let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)

        var localProfile = AiProviderProfile(
            id: "ollama_local",
            name: "Local Ollama",
            protocolKind: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1",
            modelId: "llava",
            supportsVision: true,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: true,
            contextWindowTokens: 32_000
        )

        // Enabling visual before telemetry is enabled MUST fail closed
        await #expect(throws: ShotReviewPreferencesError.authorizationWriteFailed) {
            _ = try await prefs.enableVisual(forProfile: localProfile)
        }

        // Enable telemetry first -> telemetry authorized, visual still OFF by default
        let telemetrySnap = try await prefs.enable(forProfileId: localProfile.id)
        #expect(telemetrySnap.isAuthorized == true)
        #expect(telemetrySnap.isVisualAuthorized == false)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == false)

        // Explicitly opt-in to visual auto-review
        let visualSnap = try await prefs.enableVisual(forProfile: localProfile)
        #expect(visualSnap.isAuthorized == true)
        #expect(visualSnap.isVisualAuthorized == true)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)

        // Trailing-slash normalization keeps the same endpoint valid
        var slashVariant = localProfile
        slashVariant.baseURL = "http://127.0.0.1:11434/v1/"
        #expect(await prefs.isVisualAuthorized(forProfile: slashVariant) == true)

        // Switching baseURL to a cloud endpoint MUST invalidate & auto-reset visual authorization immediately!
        localProfile.baseURL = "https://api.openai.com/v1"
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == false)

        // Reverting back to the old Ollama URL MUST NOT resurrect the cleared visual grant!
        var revertedLocal = localProfile
        revertedLocal.baseURL = "http://127.0.0.1:11434/v1"
        #expect(await prefs.isVisualAuthorized(forProfile: revertedLocal) == false)

        // Re-enabling visual on cloud profile, then rotating API key epoch MUST invalidate visual authorization!
        _ = try await prefs.enableVisual(forProfile: localProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)
        _ = try keyStore.save(apiKey: "sk-new-rotated-key-1234", forProfileId: localProfile.id)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == false)

        // Switching to a different profile ID MUST NOT inherit visual authorization
        _ = try await prefs.enable(forProfileId: localProfile.id)
        _ = try await prefs.enableVisual(forProfile: localProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)

        let otherCloudProfile = AiProviderProfile(
            id: "openai_other",
            name: "Other Cloud",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        #expect(await prefs.isVisualAuthorized(forProfile: otherCloudProfile) == false)

        // Switching bound profile to a text-only model resets visual authorization
        var textOnlyProfile = localProfile
        textOnlyProfile.supportsVision = false
        #expect(await prefs.isVisualAuthorized(forProfile: textOnlyProfile) == false)
        await #expect(throws: ShotReviewPreferencesError.authorizationWriteFailed) {
            _ = try await prefs.enableVisual(forProfile: textOnlyProfile)
        }

        // disableVisual() turns off visual while preserving active telemetry authorization
        _ = try await prefs.enableVisual(forProfile: localProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)
        let afterDisableVisual = try await prefs.disableVisual()
        #expect(afterDisableVisual.isAuthorized == true)
        #expect(afterDisableVisual.isVisualAuthorized == false)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == false)

        // Failed Keychain write during disableVisual() MUST trigger revocationUnconfirmed alarm semantics!
        _ = try await prefs.enableVisual(forProfile: localProfile)
        vault.failWrite = true
        await #expect(throws: ShotReviewPreferencesError.revocationFailed) {
            _ = try await prefs.disableVisual()
        }
        let alarmSnap = await prefs.snapshot(forProfile: localProfile)
        #expect(alarmSnap.revocationUnconfirmed == true)
        #expect(alarmSnap.isAuthorized == false)
        #expect(alarmSnap.isVisualAuthorized == false)
        await #expect(throws: ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared) {
            _ = try await prefs.enableVisual(forProfile: localProfile)
        }

        vault.failWrite = false
        let recovered = try await prefs.retryRevocation()
        #expect(recovered.revocationUnconfirmed == false)
    }

    @Test("Keychain write failure during baseURL-drift auto-reset latches revocationUnconfirmed alarm and blocks controller")
    func testBaseUrlDriftAutoResetKeychainFailureLatchesRevocationUnconfirmedAlarm() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = FlakyWriteVault()
        let keyStore = AiKeyStore(sandbox: sandbox, vault: vault)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)
        let attemptsStore = ShotReviewAttemptsStore(sandbox: sandbox)
        await attemptsStore.publishRetained(["shot-drift-alarm-1"])

        let localProfile = AiProviderProfile(
            id: "ollama_drift",
            name: "Local Ollama Drift",
            protocolKind: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1",
            modelId: "llava",
            supportsVision: true,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: true,
            contextWindowTokens: 32_000
        )
        _ = try await profileStore.upsertProfile(localProfile)
        try await profileStore.setShotReviewProfile(id: localProfile.id)
        _ = try await prefs.enable(forProfileId: localProfile.id)
        _ = try await prefs.enableVisual(forProfile: localProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)

        // Simulate Keychain write failure right when baseURL drifts to a cloud endpoint
        vault.failWrite = true
        var cloudMoved = localProfile
        cloudMoved.baseURL = "https://api.openai.com/v1"
        let driftSnap = await prefs.snapshot(forProfile: cloudMoved)
        #expect(driftSnap.revocationUnconfirmed == true)
        #expect(driftSnap.isAuthorized == false)
        #expect(driftSnap.isVisualAuthorized == false)
        #expect(await prefs.isRevocationUnconfirmed() == true)

        // Reverting back to the original Ollama URL MUST NOT resurrect the unconfirmed Keychain grant
        vault.failWrite = false
        let revertedSnap = await prefs.snapshot(forProfile: localProfile)
        #expect(revertedSnap.revocationUnconfirmed == true)
        #expect(revertedSnap.isAuthorized == false)
        #expect(revertedSnap.isVisualAuthorized == false)

        // Re-enabling MUST remain blocked until retryRevocation() clears both stores
        await #expect(throws: ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared) {
            _ = try await prefs.enable(forProfileId: localProfile.id)
        }
        await #expect(throws: ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared) {
            _ = try await prefs.enableVisual(forProfile: localProfile)
        }

        // AutomaticShotReviewController MUST immediately skip with zero network calls when revocationUnconfirmed is latched
        let routeId = "drift-alarm-route-\(UUID().uuidString)"
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .error(.cannotConnectToHost)
        }
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let transport = AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in })
        )
        let controller = AutomaticShotReviewController(
            attemptsStore: attemptsStore,
            preferences: prefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: transport,
            isMockMode: false
        )
        let skippedOutcome = await controller.reviewShotIfEligible(
            shotId: "shot-drift-alarm-1",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: makeSamplePoints(),
            localeIsZh: true,
            visualContactSheet: AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AQIDBA=="),
            visualTimelineCalibrated: true
        )
        #expect(skippedOutcome == .skipped)
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).isEmpty)

        // Retry revocation cleanly recovers the alarm state
        let cleared = try await prefs.retryRevocation()
        #expect(cleared.revocationUnconfirmed == false)
        #expect(cleared.isAuthorized == false)
        #expect(cleared.isVisualAuthorized == false)

        // Direct controller TOCTOU test: telemetry grant epoch matches, visual grant bound_base_url drifted,
        // and Keychain fails write right when controller enters reviewShotIfEligible (without prior snapshot call).
        // Atomic snapshot(forProfile:) MUST latch revocationUnconfirmed and return .skipped with zero network!
        await attemptsStore.publishRetained(["shot-drift-alarm-1", "shot-toctou-2"])
        _ = try await prefs.enable(forProfileId: localProfile.id)
        var oldEndpointCopy = localProfile
        oldEndpointCopy.baseURL = "http://127.0.0.1:11435/v1"
        _ = try await prefs.enableVisual(forProfile: oldEndpointCopy)
        vault.failWrite = true
        let toctouOutcome = await controller.reviewShotIfEligible(
            shotId: "shot-toctou-2",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: makeSamplePoints(),
            localeIsZh: true,
            visualContactSheet: AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AQIDBA=="),
            visualTimelineCalibrated: true
        )
        #expect(toctouOutcome == .skipped)
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).isEmpty)
        #expect(await prefs.isRevocationUnconfirmed() == true)
        vault.failWrite = false
        _ = try await prefs.retryRevocation()

        // Also verify preference-write failure during baseURL-drift auto-reset latches revocationUnconfirmed
        let failPrefsBox = AtomicBox(false)
        let flakyPrefs = ShotReviewPreferences(
            preferencesStore: PreferencesStore(sandbox: sandbox),
            vault: vault,
            keyStore: keyStore,
            prefsWriter: { entries in
                if failPrefsBox.get() {
                    throw PreferencesCodecError.persistenceFailed("simulated prefs drift reset failure")
                }
                try await PreferencesStore(sandbox: sandbox).writeEntries(entries, group: ShotReviewPreferences.preferenceGroup)
            }
        )
        _ = try await flakyPrefs.enable(forProfileId: localProfile.id)
        _ = try await flakyPrefs.enableVisual(forProfile: localProfile)
        failPrefsBox.set(true)
        var secondDrift = localProfile
        secondDrift.baseURL = "https://other.example.com/v1"
        let prefsFailSnap = await flakyPrefs.snapshot(forProfile: secondDrift)
        #expect(prefsFailSnap.revocationUnconfirmed == true)
        #expect(prefsFailSnap.isAuthorized == false)
        #expect(prefsFailSnap.isVisualAuthorized == false)
    }

    // MARK: - 3. Legacy Keychain Grant v1 Backward Compatibility

    @Test("Legacy v1 Keychain grant loads with telemetry authorized and visualAuthorized == false")
    func testLegacyV1GrantDefaultsVisualOff() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(sandbox: sandbox, vault: vault)
        let prefsStore = PreferencesStore(sandbox: sandbox)
        let prefs = ShotReviewPreferences(preferencesStore: prefsStore, vault: vault, keyStore: keyStore)

        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        let epoch = try keyStore.credentialEpoch(forProfileId: profile.id)

        // Write raw legacy v1 Keychain payload (without visualAuthorized or normalizedBaseURL fields)
        let legacyGrantJSON = #"{"epoch":"\#(epoch)","profileId":"\#(profile.id)","version":1}"#
        try vault.write(Data(legacyGrantJSON.utf8), forKey: ShotReviewPreferences.grantAccount)

        // Write legacy v1 preference entries (without visual_enabled or bound_base_url)
        try await prefsStore.writeEntries(
            [
                "enabled": .bool(true),
                "bound_profile_id": .string(profile.id),
                "bound_epoch": .string(epoch),
                "revocation_unconfirmed": .bool(false),
                "updated_at_ms": .long(1_700_000_000_000),
            ],
            group: ShotReviewPreferences.preferenceGroup
        )

        let snapById = await prefs.snapshot(forProfileId: profile.id)
        #expect(snapById.isAuthorized == true)
        #expect(snapById.isVisualAuthorized == false)

        let snapByProfile = await prefs.snapshot(forProfile: profile)
        #expect(snapByProfile.isAuthorized == true)
        #expect(snapByProfile.isVisualAuthorized == false)
        #expect(await prefs.isVisualAuthorized(forProfile: profile) == false)
    }

    // MARK: - 4. AutomaticShotReviewController Visual Opt-In & Silent Telemetry-Only Fallback

    @Test("AutomaticShotReviewController attaches visual contact sheet only when authorized and vision-supported, else silently falls back to telemetry-only")
    func testAutomaticShotReviewControllerVisualAttachmentAndFallback() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(sandbox: sandbox, vault: vault)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)
        let attemptsStore = ShotReviewAttemptsStore(sandbox: sandbox)
        await attemptsStore.publishRetained(["shot-fallback-1", "shot-visual-2", "shot-text-only-3"])

        // Configure DeepSeek Official chat model as v4-pro (text-only chat, deepseek-flash vision auto-review!)
        let deepSeekId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        _ = try await profileStore.setActiveModel(profileId: deepSeekId, modelId: AiDeepSeekModel.v4Pro.rawValue)
        _ = try keyStore.save(apiKey: "sk-deepseek-visual-1111", forProfileId: deepSeekId)
        _ = try await prefs.enable(forProfileId: deepSeekId)

        let routeId = "visual-review-route-\(UUID().uuidString)"
        let sseChunks = makeOpenAIStyleReviewSSE(
            good: "建压平稳且合流居中",
            deviation: "尾段流速略偏快",
            nextCup: "研磨调细半格观察首滴"
        )
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(statusCode: 200, chunks: sseChunks)
        }
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        let transport = AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in })
        )
        let controller = AutomaticShotReviewController(
            attemptsStore: attemptsStore,
            preferences: prefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: transport,
            isMockMode: false
        )

        let points = makeSamplePoints()
        let dummySheet = AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AQIDBA==")

        // Case A: visual NOT authorized -> MUST silently fall back to telemetry-only (NO image on wire!)
        let outcomeFallback = await controller.reviewShotIfEligible(
            shotId: "shot-fallback-1",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points,
            localeIsZh: true,
            visualContactSheet: dummySheet,
            visualTimelineCalibrated: true
        )
        if case .finalized(let result) = outcomeFallback {
            #expect(result.status == .ready)
        } else {
            Issue.record("Expected finalized(.ready) fallback outcome, got \(outcomeFallback)")
        }
        let fallbackReqBody = String(
            decoding: try #require(AiStubURLProtocol.recordedRequests(for: routeId).last?.body),
            as: UTF8.self
        )
        #expect(!fallbackReqBody.contains("image_url"))
        #expect(!fallbackReqBody.contains("AQIDBA=="))

        // Case B: visual authorized on DeepSeek v4-pro profile -> auto-review runs on deepseek-flash WITH image!
        let deepSeekProfile = await profileStore.effectiveShotReviewProfile()
        _ = try await prefs.enableVisual(forProfile: deepSeekProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: deepSeekProfile) == true)

        let outcomeVisual = await controller.reviewShotIfEligible(
            shotId: "shot-visual-2",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points,
            localeIsZh: true,
            visualContactSheet: dummySheet,
            visualTimelineCalibrated: false
        )
        if case .finalized(let result) = outcomeVisual {
            #expect(result.status == .ready)
        } else {
            Issue.record("Expected finalized(.ready) visual outcome, got \(outcomeVisual)")
        }
        let visualReqBody = String(
            decoding: try #require(AiStubURLProtocol.recordedRequests(for: routeId).last?.body),
            as: UTF8.self
        )
        #expect(visualReqBody.contains("\"model\":\"deepseek-flash\""))
        #expect(visualReqBody.contains("image_url"))
        #expect(visualReqBody.contains("AQIDBA=="))
        #expect(visualReqBody.contains("timelineCalibrated: false"))
        #expect(visualReqBody.contains("V+XX.Xs"))

        // Case C: text-only OpenAI-compatible profile -> silently falls back to telemetry-only even if visualContactSheet passed
        let textOnlyOpenAI = AiProviderProfile(
            id: "openai-text-only",
            name: "Text Only",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-text-only",
            supportsVision: false,
            supportsReasoningEffort: false
        )
        _ = try await profileStore.upsertProfile(textOnlyOpenAI)
        try await profileStore.setShotReviewProfile(id: textOnlyOpenAI.id)
        _ = try keyStore.save(apiKey: "sk-openai-text-1111", forProfileId: textOnlyOpenAI.id)
        _ = try await prefs.enable(forProfileId: textOnlyOpenAI.id)

        let outcomeTextOnly = await controller.reviewShotIfEligible(
            shotId: "shot-text-only-3",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points,
            localeIsZh: false,
            visualContactSheet: dummySheet,
            visualTimelineCalibrated: true
        )
        if case .finalized(let result) = outcomeTextOnly {
            #expect(result.status == .ready)
        } else {
            Issue.record("Expected finalized(.ready) text-only fallback outcome, got \(outcomeTextOnly)")
        }
        let textOnlyBody = String(
            decoding: try #require(AiStubURLProtocol.recordedRequests(for: routeId).last?.body),
            as: UTF8.self
        )
        #expect(!textOnlyBody.contains("image_url"))
    }

    // MARK: - 5. AiPromptTemplates Bottomless Visual Review Guidelines (zh-Hans & en)

    @Test("AiPromptTemplates includes concise zh-Hans & en bottomless visual review guidelines and honesty rules")
    func testPromptTemplatesIncludeBottomlessVisualGuidelines() {
        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: "shot-v1", localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: "shot-v1", localeIsZh: false)

        #expect(zhPrompt.contains("无底手柄"))
        #expect(zhPrompt.contains("#1..#9"))
        #expect(zhPrompt.contains("timelineCalibrated: false"))
        #expect(zhPrompt.contains("V+XX.Xs"))
        #expect(zhPrompt.contains("严禁编造"))

        #expect(enPrompt.contains("Bottomless-portafilter"))
        #expect(enPrompt.contains("#1..#9"))
        #expect(enPrompt.contains("timelineCalibrated: false"))
        #expect(enPrompt.contains("V+XX.Xs"))
        #expect(enPrompt.contains("NEVER fabricate"))
    }
}
