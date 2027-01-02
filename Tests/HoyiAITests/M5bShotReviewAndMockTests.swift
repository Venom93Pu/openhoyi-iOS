import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol

@Suite("M5b Task 7: Multi-Provider Automatic 3-Line Shot Review & Four-Protocol Offline AiMockDemoEngine")
struct M5bShotReviewAndMockTests {
    // MARK: - Test Helpers

    private final class FlakyVault: CredentialVault, @unchecked Sendable {
        private let inner = InMemoryCredentialVault()
        private let lock = NSLock()
        private var _failDelete = false

        var failDelete: Bool {
            get { lock.withLock { _failDelete } }
            set { lock.withLock { _failDelete = newValue } }
        }

        func read(key: String) throws -> Data? {
            try inner.read(key: key)
        }

        func write(_ value: Data, forKey key: String) throws {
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
            .appendingPathComponent("m5b-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    private func makeTransport(keyStore: AiKeyStore, routeId: String) -> AiSafeTransport {
        AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in })
        )
    }

    private func makeSamplePoints(count: Int, includeLever: Bool = true) -> [ShotPoint] {
        (0..<count).map { (idx: Int) -> ShotPoint in
            let elapsedMs = Int64(idx) * 200
            let pressure = min(90, 20 + idx)
            let water = idx * 5
            let weight = idx * 30
            let beverage = idx * 25
            let leverOpening: Int? = includeLever ? 65 : nil
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: 22,
                waterTenthsMl: water,
                temperatureHundredthsC: 9400,
                weightHundredthsGram: weight,
                scaleFlowHundredths: 180,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: beverage,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 10, // Display temp = 93.00°C
                leverOpeningPercent: leverOpening
            )
        }
    }

    private func makeProviderSSE(protocolKind: AiProviderProtocol, responseText: String) -> [Data] {
        let escapedText: String = {
            let encoded = try! JSONSerialization.data(withJSONObject: [responseText], options: [])
            let arrayStr = String(decoding: encoded, as: UTF8.self)
            return String(arrayStr.dropFirst().dropLast())
        }()

        switch protocolKind {
        case .deepseekOfficial, .openAICompatible:
            let chunk1 = "data: {\"choices\":[{\"delta\":{\"content\":\(escapedText)},\"finish_reason\":null}]}\n\n"
            let chunk2 = "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
            let done = "data: [DONE]\n\n"
            return [Data(chunk1.utf8), Data(chunk2.utf8), Data(done.utf8)]

        case .anthropicNative:
            let sse = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_1","usage":{"input_tokens":50}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\(escapedText)}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":42}}

            event: message_stop
            data: {"type":"message_stop"}

            """
            return [Data(sse.utf8)]

        case .geminiNative:
            let sse = """
            data: {"candidates":[{"content":{"role":"model","parts":[{"text":\(escapedText)}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":50,"candidatesTokenCount":40}}

            """
            return [Data(sse.utf8)]
        }
    }

    // MARK: - 1. ShotReviewPreferences Dual Grant, Decoupled Revision/Epoch & `revocationUnconfirmed`

    @Test("shotReviewPreferencesDualGrantSurvivesModelSwitchInvalidatesOnBoundProfileEpochAndFlagsRevocationFailure")
    func shotReviewPreferencesDualGrantSurvivesModelSwitchInvalidatesOnBoundProfileEpochAndFlagsRevocationFailure() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = FlakyVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)

        let deepSeekId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let claudeProfile = AiProviderProfile(
            id: "claude-review",
            name: "Claude Review",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        _ = try await profileStore.upsertProfile(claudeProfile)
        _ = try keyStore.save(apiKey: "sk-deepseek-key-11111111", forProfileId: deepSeekId)
        _ = try keyStore.save(apiKey: "sk-ant-claude-key-22222222", forProfileId: claudeProfile.id)

        // Default OFF
        let initial = await prefs.snapshot(forProfileId: claudeProfile.id)
        #expect(initial.isAuthorized == false)
        #expect(initial.revocationUnconfirmed == false)
        let rev0 = initial.consentRevision

        // Enable bound to claude-review
        let enabled = try await prefs.enable(forProfileId: claudeProfile.id)
        #expect(enabled.isAuthorized == true)
        #expect(enabled.boundProfileId == claudeProfile.id)
        #expect(enabled.consentRevision > rev0)

        // Normal chat model/provider switches MUST NOT invalidate the bound shot-review grant!
        _ = try await profileStore.setActiveModel(profileId: deepSeekId, modelId: AiDeepSeekModel.v4Pro.rawValue)
        _ = try await profileStore.setActiveProfile(id: claudeProfile.id)
        _ = try await profileStore.setActiveProfile(id: deepSeekId)
        #expect(await prefs.isAuthorized(forProfileId: claudeProfile.id) == true)

        // Rotating an UNRELATED profile's key MUST NOT invalidate claude-review's grant!
        _ = try keyStore.save(apiKey: "sk-deepseek-rotated-999999", forProfileId: deepSeekId)
        #expect(await prefs.isAuthorized(forProfileId: claudeProfile.id) == true)

        // Editing the BOUND profile's baseURL rotates its credentialEpoch -> grant immediately invalidates!
        var movedClaude = claudeProfile
        movedClaude.baseURL = "https://anthropic-proxy.example.com"
        _ = try await profileStore.upsertProfile(movedClaude)
        #expect(await prefs.isAuthorized(forProfileId: claudeProfile.id) == false)

        // Re-enable under new epoch, then rotate bound profile's API Key -> invalidates again!
        _ = try await prefs.enable(forProfileId: claudeProfile.id)
        #expect(await prefs.isAuthorized(forProfileId: claudeProfile.id) == true)
        _ = try keyStore.delete(forProfileId: claudeProfile.id)
        #expect(await prefs.isAuthorized(forProfileId: claudeProfile.id) == false)

        // Dual revocation failure sets `revocationUnconfirmed = true`, blocks re-enable, and clears on retry!
        _ = try await prefs.enable(forProfileId: deepSeekId)
        #expect(await prefs.isAuthorized(forProfileId: deepSeekId) == true)
        let revBeforeRevoke = await prefs.currentConsentRevision()

        vault.failDelete = true
        await #expect(throws: ShotReviewPreferencesError.revocationFailed) {
            _ = try await prefs.disable()
        }
        let unconfirmed = await prefs.snapshot(forProfileId: deepSeekId)
        #expect(unconfirmed.isAuthorized == false)
        #expect(unconfirmed.revocationUnconfirmed == true)
        #expect(unconfirmed.consentRevision > revBeforeRevoke)

        await #expect(throws: ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared) {
            _ = try await prefs.enable(forProfileId: deepSeekId)
        }

        // Recovery via retryRevocation once vault delete succeeds
        vault.failDelete = false
        let cleared = try await prefs.retryRevocation()
        #expect(cleared.isAuthorized == false)
        #expect(cleared.revocationUnconfirmed == false)

        // Dual failure (BOTH Keychain delete AND preference write fail) still latches revocationUnconfirmed
        let failBothFlag = AtomicBox(false)
        let dualFailPrefs = ShotReviewPreferences(
            preferencesStore: PreferencesStore(sandbox: sandbox),
            vault: vault,
            keyStore: keyStore,
            prefsWriter: { entries in
                if failBothFlag.get() {
                    throw PreferencesCodecError.persistenceFailed("simulated prefs write error")
                }
                try await PreferencesStore(sandbox: sandbox).writeEntries(entries, group: ShotReviewPreferences.preferenceGroup)
            }
        )
        _ = try await dualFailPrefs.enable(forProfileId: deepSeekId)
        vault.failDelete = true
        failBothFlag.set(true)
        await #expect(throws: ShotReviewPreferencesError.revocationFailed) {
            _ = try await dualFailPrefs.disable()
        }
        #expect(await dualFailPrefs.isRevocationUnconfirmed() == true)
        #expect(await dualFailPrefs.isAuthorized(forProfileId: deepSeekId) == false)
        vault.failDelete = false
        failBothFlag.set(false)
        let dualCleared = try await dualFailPrefs.retryRevocation()
        #expect(dualCleared.revocationUnconfirmed == false)
    }

    // MARK: - 2. ShotReviewWire (Eligibility, <= 96 Non-Interpolated Thinning, Zero PII, Strict 3-Slot JSON)

    @Test("shotReviewWireEnforcesEligibilityNonInterpolated96ThinningZeroPiiAndStrictThreeSlotJson")
    func shotReviewWireEnforcesEligibilityNonInterpolated96ThinningZeroPiiAndStrictThreeSlotJson() throws {
        let points = makeSamplePoints(count: 250, includeLever: true)

        // Eligibility checks
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .ended, observedRunning: true, machineTimingInterrupted: false, pointsCount: 10) == true)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .ended, observedRunning: true, machineTimingInterrupted: nil, pointsCount: 10) == true)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .ended, observedRunning: true, machineTimingInterrupted: true, pointsCount: 10) == false)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .running, observedRunning: true, machineTimingInterrupted: false, pointsCount: 10) == false)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .unknown, observedRunning: true, machineTimingInterrupted: false, pointsCount: 10) == false)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .ended, observedRunning: false, machineTimingInterrupted: false, pointsCount: 10) == false)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .ended, observedRunning: true, machineTimingInterrupted: false, pointsCount: 0) == false)
        #expect(ShotReviewWire.eligible(shotId: "shot-1", status: .ended, observedRunning: true, machineTimingInterrupted: false, pointsCount: 10, isMockMode: true) == false)

        // Non-interpolated thinning to exact 96 real measured points keeping exact endpoints
        let thinned = ShotReviewWire.thinPoints(points)
        #expect(thinned.count == ShotReviewWire.maxPoints)
        #expect(thinned.first == points.first)
        #expect(thinned.last == points.last)
        let originalElapsedSet = Set(points.map(\.elapsedMs))
        for i in 0..<thinned.count {
            #expect(originalElapsedSet.contains(thinned[i].elapsedMs))
            if i > 0 {
                #expect(thinned[i].elapsedMs > thinned[i - 1].elapsedMs)
            }
        }

        // Wire payload contains strictly measured telemetry — zero PII/notes/bean/curve/ID/lever
        let payload = try ShotReviewWire.buildPayload(
            points: points,
            beverageWeightAvailable: true,
            estimatedScaleFlowAvailable: false
        )
        #expect(payload.thinnedPointCount == 96)
        #expect(payload.originalPointCount == 250)
        for forbidden in ["shotId", "curveId", "curveName", "bean", "dose", "notes", "lever", "scaleWeightGrams", "estimatedScaleFlowGramsPerSecond"] {
            #expect(!payload.jsonString.contains(forbidden))
        }
        #expect(payload.jsonString.contains("beverageWeightGrams"))
        #expect(payload.jsonString.contains("pressureBar"))

        // Strict 3-slot JSON parser (zero truncation!)
        let validRaw = #"{"good":"前段建压线性稳定","deviation":"尾段流速略偏快","nextCup":"研磨调细半格复测"}"#
        let parsed = try #require(ShotReviewWire.parseThreeSlotJSON(validRaw))
        #expect(parsed.good == "前段建压线性稳定")
        #expect(parsed.joinedText == "前段建压线性稳定\n尾段流速略偏快\n研磨调细半格复测")

        // Reject multi-line, missing key, extra key, duplicate key, >115 slot, control/BiDi chars
        #expect(ShotReviewWire.parseThreeSlotJSON(#"{"good":"line1\nline2","deviation":"ok","nextCup":"ok"}"#) == nil)
        #expect(ShotReviewWire.parseThreeSlotJSON(#"{"good":"ok","deviation":"ok"}"#) == nil)
        #expect(ShotReviewWire.parseThreeSlotJSON(#"{"good":"ok","deviation":"ok","nextCup":"ok","extra":"no"}"#) == nil)
        #expect(ShotReviewWire.parseThreeSlotJSON(#"{"good":"a","good":"b","deviation":"ok","nextCup":"ok"}"#) == nil)
        let over115 = String(repeating: "a", count: 116)
        #expect(ShotReviewWire.parseThreeSlotJSON("{\"good\":\"\(over115)\",\"deviation\":\"ok\",\"nextCup\":\"ok\"}") == nil)
        #expect(ShotReviewWire.parseThreeSlotJSON("{\"good\":\"ok\\u202E\",\"deviation\":\"ok\",\"nextCup\":\"ok\"}") == nil)
    }

    // MARK: - 3. Multi-Provider AutomaticShotReviewController Across All 4 Native Adapters

    @Test("automaticShotReviewControllerReservesPendingBeforeNetworkAcrossAllFourProvidersAndNeverReplays")
    func automaticShotReviewControllerReservesPendingBeforeNetworkAcrossAllFourProvidersAndNeverReplays() async throws {
        let profiles: [AiProviderProfile] = [
            // DeepSeek V4 Pro active profile MUST still execute shot review on `deepseek-flash`!
            AiProviderPresetCatalog.defaultDeepSeekProfile(model: .v4Pro),
            AiProviderProfile(
                id: "openai-review",
                name: "OpenAI Compat",
                protocolKind: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                modelId: "gpt-4.1",
                supportsVision: true,
                supportsReasoningEffort: true
            ),
            AiProviderProfile(
                id: "claude-review",
                name: "Claude Native",
                protocolKind: .anthropicNative,
                baseURL: "https://api.anthropic.com",
                modelId: "claude-sonnet-4-20250514",
                supportsVision: true,
                supportsReasoningEffort: true
            ),
            AiProviderProfile(
                id: "gemini-review",
                name: "Gemini Native",
                protocolKind: .geminiNative,
                baseURL: "https://generativelanguage.googleapis.com",
                modelId: "gemini-2.5-flash",
                supportsVision: true,
                supportsReasoningEffort: true
            ),
        ]

        let points = makeSamplePoints(count: 140)

        for profile in profiles {
            let (base, sandbox) = try makeSandbox()
            defer { try? FileManager.default.removeItem(at: base) }

            let vault = InMemoryCredentialVault()
            let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
            let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
            if !profile.isBuiltInDefault {
                _ = try await profileStore.upsertProfile(profile)
            } else {
                _ = try await profileStore.setActiveModel(profileId: profile.id, modelId: profile.modelId)
            }
            try await profileStore.setShotReviewProfile(id: profile.id)
            _ = try keyStore.save(apiKey: "sk-valid-shot-review-key-1234", forProfileId: profile.id)

            let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)
            _ = try await prefs.enable(forProfileId: profile.id)

            let attemptsStore = ShotReviewAttemptsStore(sandbox: sandbox)
            let shotId = "shot-\(profile.protocolKind.rawValue.replacingOccurrences(of: "_", with: "-"))"
            await attemptsStore.publishRetained([shotId])

            let routeId = "auto-review-\(profile.protocolKind.rawValue)-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }

            let attemptsFileURL = await attemptsStore.fileURL
            let sawPendingOnDiskBeforeNetwork = AtomicBox(false)
            let verifiedWireConstraints = AtomicBox(false)

            let validReply = #"{"good":"前段建压稳定","deviation":"尾段流速稍快","nextCup":"微调研磨半格"}"#
            let sseChunks = makeProviderSSE(protocolKind: profile.protocolKind, responseText: validReply)

            AiStubURLProtocol.register(routeId: routeId) { req in
                // Assert PENDING is ALREADY durably written on disk BEFORE network response returns!
                if let diskData = try? Data(contentsOf: attemptsFileURL),
                   let parsed = try? JSONSerialization.jsonObject(with: diskData) as? [String: Any],
                   let row = parsed[shotId] as? [String: Any],
                   (row["status"] as? String) == "PENDING" {
                    sawPendingOnDiskBeforeNetwork.set(true)
                }

                // Verify toolless, thinking=false, maxTokens=350, and Gemini header-only key
                if let bodyObj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] {
                    let hasTools = bodyObj["tools"] != nil
                    switch profile.protocolKind {
                    case .deepseekOfficial:
                        let modelOK = (bodyObj["model"] as? String) == AiDeepSeekModel.flash.rawValue
                        let maxTokOK = (bodyObj["max_tokens"] as? Int) == AiChatPolicy.shotReviewMaxTokens
                        let thinkDisabled = (bodyObj["thinking"] as? [String: Any])?["type"] as? String == "disabled"
                        verifiedWireConstraints.set(!hasTools && modelOK && maxTokOK && thinkDisabled)
                    case .openAICompatible:
                        let maxTokOK = (bodyObj["max_completion_tokens"] as? Int) == AiChatPolicy.shotReviewMaxTokens
                            && bodyObj["max_tokens"] == nil
                        verifiedWireConstraints.set(!hasTools && maxTokOK && bodyObj["reasoning_effort"] == nil)
                    case .anthropicNative:
                        let maxTokOK = (bodyObj["max_tokens"] as? Int) == AiChatPolicy.shotReviewMaxTokens
                        verifiedWireConstraints.set(!hasTools && maxTokOK && bodyObj["thinking"] == nil)
                    case .geminiNative:
                        let genCfg = bodyObj["generationConfig"] as? [String: Any]
                        let maxTokOK = (genCfg?["maxOutputTokens"] as? Int) == AiChatPolicy.shotReviewMaxTokens
                        let headerKey = req.headers["x-goog-api-key"] == "sk-valid-shot-review-key-1234"
                        let noUrlKey = !(req.url?.absoluteString.contains("key=") ?? true)
                        verifiedWireConstraints.set(!hasTools && maxTokOK && genCfg?["thinkingConfig"] == nil && headerKey && noUrlKey)
                    }
                }
                return .sse(chunks: sseChunks)
            }

            let controller = AutomaticShotReviewController(
                attemptsStore: attemptsStore,
                preferences: prefs,
                profileStore: profileStore,
                keyStore: keyStore,
                transport: makeTransport(keyStore: keyStore, routeId: routeId)
            )

            let outcome = await controller.reviewShotIfEligible(
                shotId: shotId,
                status: .ended,
                observedRunning: true,
                machineTimingInterrupted: false,
                points: points
            )

            #expect(sawPendingOnDiskBeforeNetwork.get() == true)
            #expect(verifiedWireConstraints.get() == true)
            guard case .finalized(let result) = outcome else {
                Issue.record("Expected finalized READY outcome for \(profile.protocolKind)")
                continue
            }
            #expect(result.status == .ready)
            #expect(result.text == "前段建压稳定\n尾段流速稍快\n微调研磨半格")

            // Verify disk ledger passes PassthroughDocumentValidator
            let diskData = try Data(contentsOf: attemptsFileURL)
            try PassthroughDocumentValidator.validateShotReviewAttempts(diskData)

            // Re-running same shotId NEVER replays network!
            let replayOutcome = await controller.reviewShotIfEligible(
                shotId: shotId,
                status: .ended,
                observedRunning: true,
                machineTimingInterrupted: false,
                points: points
            )
            #expect(replayOutcome == .alreadyAttemptedOrUnretained)
            #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)
        }
    }

    @Test("automaticShotReviewRejectsInvalidOutputAsFailedNeverReplaysPendingAndHandlesKeyMutationAndBackupRestoreBarrier")
    func automaticShotReviewRejectsInvalidOutputAsFailedNeverReplaysPendingAndHandlesKeyMutationAndBackupRestoreBarrier() async throws {
        let (base, sandbox) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let deepSeekId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        _ = try keyStore.save(apiKey: "sk-shot-review-test-key-9999", forProfileId: deepSeekId)

        let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)
        _ = try await prefs.enable(forProfileId: deepSeekId)

        let attemptsStore = ShotReviewAttemptsStore(sandbox: sandbox)
        let points = makeSamplePoints(count: 40)

        // 1. Multi-line / overlong output -> FAILED (never truncated)
        let routeBad = "review-bad-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeBad) }
        AiStubURLProtocol.register(routeId: routeBad) { _ in
            let badOutput = #"{"good":"line1\nline2","deviation":"ok","nextCup":"ok"}"#
            return .sse(chunks: self.makeProviderSSE(protocolKind: .deepseekOfficial, responseText: badOutput))
        }
        await attemptsStore.publishRetained(["shot-bad-json", "shot-crash-pending", "shot-key-mut", "shot-restore-race"])
        let controllerBad = AutomaticShotReviewController(
            attemptsStore: attemptsStore,
            preferences: prefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: makeTransport(keyStore: keyStore, routeId: routeBad)
        )
        let badOutcome = await controllerBad.reviewShotIfEligible(
            shotId: "shot-bad-json",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points
        )
        #expect(badOutcome == .finalized(ShotReviewResult(status: .failed, text: nil)))
        #expect(await attemptsStore.read(shotId: "shot-bad-json") == ShotReviewResult(status: .failed, text: nil))

        // 2. Crash-left PENDING entry on disk is NEVER replayed!
        #expect(await attemptsStore.reserve(shotId: "shot-crash-pending") == true)
        let crashOutcome = await controllerBad.reviewShotIfEligible(
            shotId: "shot-crash-pending",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points
        )
        #expect(crashOutcome == .alreadyAttemptedOrUnretained)
        #expect(AiStubURLProtocol.recordedRequests(for: routeBad).count == 1)

        // 3. Mid-flight key mutation converts reserved review to UNKNOWN
        let routeKeyMut = "review-keymut-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeKeyMut) }
        AiStubURLProtocol.register(routeId: routeKeyMut) { _ in
            // Rotate key right before returning SSE payload so transport/controller sees stale revision!
            _ = try? keyStore.save(apiKey: "sk-shot-review-rotated-8888", forProfileId: deepSeekId)
            return .sse(chunks: self.makeProviderSSE(
                protocolKind: .deepseekOfficial,
                responseText: #"{"good":"ok","deviation":"ok","nextCup":"ok"}"#
            ))
        }
        let controllerKeyMut = AutomaticShotReviewController(
            attemptsStore: attemptsStore,
            preferences: prefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: makeTransport(keyStore: keyStore, routeId: routeKeyMut)
        )
        let keyMutOutcome = await controllerKeyMut.reviewShotIfEligible(
            shotId: "shot-key-mut",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points
        )
        #expect(keyMutOutcome == .finalized(ShotReviewResult(status: .unknown, text: nil)))
        #expect(await attemptsStore.read(shotId: "shot-key-mut") == ShotReviewResult(status: .unknown, text: nil))

        // Re-authorize under rotated epoch for backup-restore concurrency barrier test
        _ = try await prefs.enable(forProfileId: deepSeekId)

        // 4. `cancelAllForBackupRestore()` cancels in-flight review and NEVER overwrites swapped ledger!
        let routeRestore = "review-restore-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeRestore) }

        let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
        let releaseNetwork = DispatchSemaphore(value: 0)
        AiStubURLProtocol.register(routeId: routeRestore) { _ in
            enteredContinuation.yield()
            enteredContinuation.finish()
            _ = releaseNetwork.wait(timeout: .now() + 2.0)
            return .sse(chunks: self.makeProviderSSE(
                protocolKind: .deepseekOfficial,
                responseText: #"{"good":"stale","deviation":"stale","nextCup":"stale"}"#
            ))
        }

        let controllerRestore = AutomaticShotReviewController(
            attemptsStore: attemptsStore,
            preferences: prefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: makeTransport(keyStore: keyStore, routeId: routeRestore)
        )

        let inFlightTask = Task {
            await controllerRestore.reviewShotIfEligible(
                shotId: "shot-restore-race",
                status: .ended,
                observedRunning: true,
                machineTimingInterrupted: false,
                points: points
            )
        }

        // Wait asynchronously until request has reserved PENDING and entered network stub
        var sawEnter = false
        for await _ in enteredStream {
            sawEnter = true
            break
        }
        #expect(sawEnter == true)

        // Simulate backup restore barrier: cancel all active reviews, swap disk ledger, then unblock stub
        let cancelTask = Task {
            await controllerRestore.cancelAllForBackupRestore()
        }
        // Release stub slightly after cancellation begins
        releaseNetwork.signal()
        await cancelTask.value
        let restoreOutcome = await inFlightTask.value
        #expect(restoreOutcome == .cancelledForBackupRestore)

        // Swap disk file with restored ledger and reload
        let restoredLedgerBytes = Data(#"{"restored-shot-1":{"status":"READY","text":"恢复亮点\n恢复偏差\n恢复建议"}}"#.utf8)
        let attemptsFileURL = await attemptsStore.fileURL
        try restoredLedgerBytes.write(to: attemptsFileURL)
        await attemptsStore.reloadFromDisk()

        #expect(await attemptsStore.read(shotId: "restored-shot-1")?.status == .ready)
        #expect(await attemptsStore.read(shotId: "shot-restore-race") == nil)

        // 5. Mock mode gate on AutomaticShotReviewController skips without touching network or ledger
        let mockGatedController = AutomaticShotReviewController(
            attemptsStore: attemptsStore,
            preferences: prefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: makeTransport(keyStore: keyStore, routeId: routeRestore),
            isMockMode: true
        )
        let mockSkipped = await mockGatedController.reviewShotIfEligible(
            shotId: "shot-mock-gated",
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: points
        )
        #expect(mockSkipped == .skipped)
    }

    // MARK: - 4. CompletionShotReview One-Shot Exact Ticket

    @Test("completionShotReviewEnforcesExactShotIdOneShotAndInvalidation")
    func completionShotReviewEnforcesExactShotIdOneShotAndInvalidation() async {
        let store = CompletionShotReview()

        let ticket = await store.issue(completionShotId: "shot-exact-42", keyRevision: 7)
        #expect(ticket != nil)
        #expect(await store.peek()?.completionShotId == "shot-exact-42")

        // Wrong shotId never consumes or substitutes
        #expect(await store.consume(completionShotId: "shot-other-99", currentKeyRevision: 7) == nil)
        #expect(await store.peek()?.completionShotId == "shot-exact-42")

        // Exact shotId consumes once; second consume returns nil
        let consumed = await store.consume(completionShotId: "shot-exact-42", ticketId: ticket?.ticketId, currentKeyRevision: 7)
        #expect(consumed == ticket)
        #expect(await store.consume(completionShotId: "shot-exact-42", currentKeyRevision: 7) == nil)

        // Key revision mismatch invalidates cleanly
        _ = await store.issue(completionShotId: "shot-rev-check", keyRevision: 8)
        #expect(await store.consume(completionShotId: "shot-rev-check", currentKeyRevision: 9) == nil)
        #expect(await store.peek() == nil)

        // Explicit invalidate() clears ticket immediately
        _ = await store.issue(completionShotId: "shot-inv-check", keyRevision: 10)
        await store.invalidate()
        #expect(await store.peek() == nil)
    }

    // MARK: - 5. Four-Protocol Offline `AiMockDemoEngine`

    @Test("mockDemoEngineRunsOfflineAcrossFourProtocolsEnforces16Vs15ToolsVisionBlockFourProposalsAndSyntheticReview")
    func mockDemoEngineRunsOfflineAcrossFourProtocolsEnforces16Vs15ToolsVisionBlockFourProposalsAndSyntheticReview() async throws {
        // Live sandbox MUST be rejected unconditionally!
        let (liveBase, liveSandbox) = try makeSandbox(mode: .live)
        defer { try? FileManager.default.removeItem(at: liveBase) }
        #expect(throws: AiFailure(kind: .unsupported)) {
            _ = try AiMockDemoEngine(sandbox: liveSandbox)
        }

        // Mock sandbox offline demo
        let (mockBase, mockSandbox) = try makeSandbox(mode: .mock)
        defer { try? FileManager.default.removeItem(at: mockBase) }

        let engine = try AiMockDemoEngine(sandbox: mockSandbox)
        let profiles = await engine.allProfiles()
        #expect(profiles.count == 4)

        // Verify all 4 demo protocols and exact 25 vs 24 tool matrix (including shot_review_dossier)
        let deepSeek = try await engine.selectProfile(id: AiMockDemoEngine.deepSeekDemoProfileId)
        #expect(deepSeek.protocolKind == .deepseekOfficial)
        #expect(AiMockDemoEngine.availableToolNames(for: deepSeek).count == 25)
        #expect(AiMockDemoEngine.availableToolNames(for: deepSeek).contains("web_search"))
        #expect(AiMockDemoEngine.availableToolNames(for: deepSeek).contains("shot_review_dossier"))

        for otherId in [
            AiMockDemoEngine.openAIDemoProfileId,
            AiMockDemoEngine.claudeDemoProfileId,
            AiMockDemoEngine.geminiDemoProfileId,
        ] {
            let other = try await engine.selectProfile(id: otherId)
            let tools = AiMockDemoEngine.availableToolNames(for: other)
            #expect(tools.count == 24)
            #expect(!tools.contains("web_search"))
            #expect(tools.contains("shot_review_dossier"))
        }

        // Vision blocking: switch DeepSeek demo to `deepseek-v4-pro` -> blocks image attachments
        _ = try await engine.selectProfile(id: AiMockDemoEngine.deepSeekDemoProfileId)
        let v4Pro = try await engine.setModel(profileId: AiMockDemoEngine.deepSeekDemoProfileId, modelId: AiDeepSeekModel.v4Pro.rawValue)
        #expect(v4Pro.capabilities.supportsVision == false)
        await #expect(throws: AiFailure(kind: .visionUnsupported)) {
            _ = try await engine.runDemoTurn(prompt: "看图识豆", hasImageAttachment: true)
        }
        _ = try await engine.setModel(profileId: AiMockDemoEngine.deepSeekDemoProfileId, modelId: AiDeepSeekModel.flash.rawValue)

        // Dual-track OCR simulation: DeepSeek paid confirmation vs Claude free offline extraction
        let dsStage = await engine.simulateDocumentExtraction(fileName: "guide.pdf", format: .pdf, userConfirmedCloudOcr: false)
        guard case .awaitingDeepSeekPaidConfirmation(let zhBanner, let enBanner) = dsStage else {
            Issue.record("Expected DeepSeek paid confirmation prompt before confirm")
            return
        }
        #expect(!zhBanner.contains("IN_FLIGHT") && !zhBanner.contains("UNKNOWN") && !zhBanner.contains("READY"))
        #expect(!enBanner.contains("IN_FLIGHT"))

        let dsConfirmed = await engine.simulateDocumentExtraction(fileName: "guide.pdf", format: .pdf, userConfirmedCloudOcr: true)
        guard case .extracted(let dsTrack, let dsPages, _, _, _) = dsConfirmed else {
            Issue.record("Expected extracted DeepSeek OCR demo after confirm")
            return
        }
        #expect(dsTrack == .deepSeekCloudOcr && dsPages == 2)

        let claude = try await engine.selectProfile(id: AiMockDemoEngine.claudeDemoProfileId)
        let claudeDoc = await engine.simulateDocumentExtraction(fileName: "slides.pptx", format: .pptx, profile: claude)
        guard case .extracted(let localTrack, let localPages, let localText, let localBannerZh, _) = claudeDoc else {
            Issue.record("Expected instant free offline extraction for Claude demo")
            return
        }
        #expect(localTrack == .localOffline && localPages == 2)
        #expect(localText.contains("[Slide 1]"))
        #expect(localBannerZh.contains("免费离线"))

        // Trigger all 4 real DomainBridge proposals and verify manual Save via DomainEditorDraftTokens into mock-sandbox/
        let emittedEvents = AtomicBox<[AiStreamEvent]>([])

        // 1) Custom Curve proposal -> save via DomainEditorDraftTokens
        let curveTurn = try await engine.runDemoTurn(
            prompt: "帮我生成一条柔和变压曲线",
            proposalDomain: .customCurve,
            onEvent: { ev in emittedEvents.modify { $0.append(ev) } }
        )
        #expect(!emittedEvents.get().isEmpty)
        let curveProposal = try #require(curveTurn.curveProposal)
        let curveToken = try #require(curveTurn.curveDraftToken)
        let savedCurve = try await engine.stores.draftTokens.saveCurve(
            token: curveToken,
            edited: curveProposal.after,
            store: engine.stores.curveStore
        )
        #expect(await engine.stores.curveStore.find(id: savedCurve.id) == savedCurve)

        // 2) Bean Entry proposal -> commit via DomainEditorDraftTokens
        let beanTurn = try await engine.runDemoTurn(prompt: "新增豆仓批次", proposalDomain: .beanEntry)
        let beanProposal = try #require(beanTurn.beanProposal)
        let beanToken = try #require(beanTurn.beanDraftToken)
        #expect(beanProposal.defaultCurveId == "factory-v3-001")
        let beanCommitted = try await engine.stores.draftTokens.commitBean(token: beanToken) {
            let batch = BeanBatch(
                id: "mock-batch-001",
                bean: Bean(id: "mock-bean-001", name: beanProposal.beanName),
                initialMg: beanProposal.initialMg ?? 250_000
            )
            _ = try await engine.stores.beanInventory.addBatch(
                eventId: "mock-evt-001",
                batch: batch
            )
        }
        #expect(beanCommitted == true)
        #expect(await engine.stores.beanInventory.batches().count == 1)

        // 3) Curve Sequence proposal -> save via DomainEditorDraftTokens
        let seqTurn = try await engine.runDemoTurn(prompt: "创建变温手冲编排", proposalDomain: .curveSequence)
        let seqProposal = try #require(seqTurn.sequenceProposal)
        let seqToken = try #require(seqTurn.sequenceDraftToken)
        let savedSeq = try await engine.stores.draftTokens.saveSequence(
            token: seqToken,
            edited: seqProposal.after,
            store: engine.stores.sequenceStore
        )
        #expect(await engine.stores.sequenceStore.find(id: savedSeq.id) == savedSeq)

        // 4) Brew Review proposal -> save via DomainEditorDraftTokens
        let reviewTurn = try await engine.runDemoTurn(prompt: "写一份出杯复盘", proposalDomain: .brewReview)
        let reviewProposal = try #require(reviewTurn.reviewProposal)
        let reviewToken = try #require(reviewTurn.reviewDraftToken)
        let reviewSaved = try await engine.stores.draftTokens.saveReview(
            token: reviewToken,
            edited: reviewProposal.after,
            journal: engine.stores.brewJournal
        )
        #expect(reviewSaved == true)
        #expect(await engine.stores.brewJournal.find(id: reviewProposal.shotId)?.notes.rating == 5)

        // Synthetic 3-line shot review persisted in mock-sandbox/ and validated by PassthroughDocumentValidator
        let syntheticResult = try await engine.generateSyntheticShotReview(
            shotId: "mock-shot-review-99",
            points: makeSamplePoints(count: 120)
        )
        #expect(syntheticResult.status == .ready)
        #expect(syntheticResult.text?.components(separatedBy: "\n").count == 3)

        let mockLedgerURL = await engine.stores.shotReviewAttempts.fileURL
        #expect(mockLedgerURL.path.contains("mock-sandbox"))
        let mockLedgerBytes = try Data(contentsOf: mockLedgerURL)
        try PassthroughDocumentValidator.validateShotReviewAttempts(mockLedgerBytes)

        // Verify English locale synthetic review matches English app language and passes strict 3-slot parser.
        let englishResult = try await engine.generateSyntheticShotReview(
            shotId: "mock-shot-review-en-100",
            points: makeSamplePoints(count: 60),
            localeIsZh: false
        )
        #expect(englishResult.status == .ready)
        let enText = try #require(englishResult.text)
        #expect(enText.contains("Peak pressure"))
        #expect(!enText.contains("亮点"))
    }

    @Test("shotReviewWireMatchesAppLocaleZhAndEnAndIncludesFinalSettledWeightGrams")
    func shotReviewWireMatchesAppLocaleZhAndEnAndIncludesFinalSettledWeightGrams() throws {
        let points = makeSamplePoints(count: 24)

        let zhPayload = try ShotReviewWire.buildPayload(
            points: points,
            localeIsZh: true,
            finalSettledWeightHundredthsGram: 3_600
        )
        #expect(zhPayload.systemPrompt.contains("简体中文"))
        #expect(zhPayload.systemPrompt.contains("finalSettledWeightGrams"))
        #expect(zhPayload.userPrompt.contains("简体中文"))
        #expect(zhPayload.jsonString.contains(#""finalSettledWeightGrams":36"#))

        let enPayload = try ShotReviewWire.buildPayload(
            points: points,
            localeIsZh: false,
            finalSettledWeightHundredthsGram: 3_620
        )
        #expect(enPayload.systemPrompt.contains("English"))
        #expect(enPayload.userPrompt.contains("English"))
        #expect(enPayload.jsonString.contains(#""finalSettledWeightGrams":36.2"#))

        // Interactive HOYI.AI chat prompt also carries explicit reply-language rule for both locales.
        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        #expect(AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: true).contains("简体中文"))
        #expect(AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: false).contains("English"))
    }
}
