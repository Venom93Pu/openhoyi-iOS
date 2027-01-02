import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiProtocol

@Suite("PR #389 Parity: Resilient Compaction Degradation, Boundary Trimming, Progressive Slimming & Field Redaction")
struct AiCompactionResilienceTests {
    // MARK: - Local Test Helpers

    private actor EmptyToolExecutor: AiToolExecutor {
        nonisolated func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
            AiToolRegistry.toolDeclarations(for: capabilities)
        }

        func beginTurn() async {}

        func execute(call: AiToolCall, context: AiToolExecutionContext) async -> AiToolResult {
            AiToolResult(
                toolCallId: call.id,
                providerCallId: call.providerCallId,
                name: call.name,
                contentJSON: #"{"status":"available","dataOnly":true}"#
            )
        }
    }

    private struct FakeWireAdapter: AiProviderWireAdapter {
        let protocolKind: AiProviderProtocol
        let handler: @Sendable (
            AiCanonicalTurnRequest,
            UInt64,
            @escaping @Sendable () -> Bool,
            @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion

        func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
            URLRequest(url: URL(string: "https://stub.invalid/fake")!)
        }

        func streamTurn(
            _ request: AiCanonicalTurnRequest,
            expectedRevision: UInt64,
            sendPermit: @escaping @Sendable () -> Bool,
            onEvent: @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion {
            try await handler(request, expectedRevision, sendPermit, onEvent)
        }
    }

    private func makeFixture(
        prefix: String,
        routeId: String? = nil
    ) throws -> (
        base: URL,
        sandbox: StorageSandbox,
        keyStore: AiKeyStore,
        profileStore: AiProviderProfileStore,
        sessionStore: AiSessionStore,
        usageStore: AiUsageStore,
        transport: AiSafeTransport,
        traceStore: TraceStore,
        diagnostics: AiDiagnosticRecorder
    ) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let traceStore = TraceStore(directory: sandbox.tracesDirectory)
        let diagnostics = AiDiagnosticRecorder(traceStore: traceStore)
        let keyStore = AiKeyStore(
            vault: InMemoryCredentialVault(),
            preferencesDirectory: sandbox.preferencesDirectory,
            diagnostics: diagnostics
        )
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore, diagnostics: diagnostics)
        let usageStore = AiUsageStore(sandbox: sandbox)
        let retryPolicy = AiRetryPolicy(sleepNanoseconds: { _ in try Task.checkCancellation() })
        let transport = AiSafeTransport(
            keyStore: keyStore,
            diagnostics: diagnostics,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: routeId.map { [AiStubURLProtocol.routeHeaderName: $0] } ?? [:],
            retryPolicy: retryPolicy
        )
        return (base, sandbox, keyStore, profileStore, sessionStore, usageStore, transport, traceStore, diagnostics)
    }

    private func deepSeekSSE(text: String, finishReason: String = "stop", inputTokens: Int = 120, outputTokens: Int = 40) -> Data {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let sse = """
        data: {"choices":[{"index":0,"delta":{"content":"\(escaped)"},"finish_reason":"\(finishReason)"}],"usage":{"prompt_tokens":\(inputTokens),"completion_tokens":\(outputTokens)}}

        data: [DONE]

        """
        return Data(sse.utf8)
    }

    // MARK: - 1. Length-Truncated & Oversized Summary Trims at Clean Boundary

    @Test("lengthTruncatedNonBlankAndOversizedSummariesTrimAtCleanBoundaryAndUse4096Tokens3000CharPrompt")
    func lengthTruncatedNonBlankAndOversizedSummariesTrimAtCleanBoundaryAndUse4096Tokens3000CharPrompt() async throws {
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        var history = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "第一轮提问"),
            AiCanonicalMessage(role: .assistant, text: "第一轮回答"),
            AiCanonicalMessage(role: .user, text: "第二轮提问"),
            AiCanonicalMessage(role: .assistant, text: "第二轮回答"),
        ])
        history.recordReportedUsage(AiTokenUsage(inputTokens: 200_000, outputTokens: 1_000))

        let raw = "第一轮确认用户偏爱浅烘耶加雪菲。第二轮对比了雪花酥曲线首段 8 秒时限。第三轮正在写但被截断到一半"
        let captured = AtomicBox<AiCanonicalTurnRequest?>(nil)
        let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { req, _, _, _ in
            captured.set(req)
            return AiCanonicalCompletion(finishReason: .length, text: raw)
        }

        let committed = AtomicBox<AiProtocolHistory?>(nil)
        let result = try await AiContextCompactor.compact(
            history: history,
            profile: profile,
            adapter: adapter,
            expectedRevision: 1,
            sendPermit: { true }
        ) { next, _ in
            committed.set(next)
        }

        #expect(result.retainedTailMessageCount == 2)
        #expect(committed.get() == result.history)
        #expect(result.summary.hasPrefix("第一轮确认用户偏爱浅烘耶加雪菲。第二轮对比了雪花酥曲线首段 8 秒时限。"))
        #expect(!result.summary.contains("被截断到一半"))
        #expect(result.summary.hasSuffix(AiContextCompactor.truncatedSummaryMarker))
        #expect(result.summary.utf16.count <= AiChatPolicy.maxCompactionSummaryChars)

        let req = try #require(captured.get())
        #expect(AiChatPolicy.compactionMaxTokens == 4_096)
        #expect(AiChatPolicy.compactionReadTimeoutSeconds == 60)
        #expect(AiChatPolicy.compactionTimeoutSeconds == 90)
        #expect(AiChatPolicy.compactionPromptTargetChars == 3_000)
        #expect(req.maxTokens == 4_096)
        #expect(req.readTimeoutSeconds == 60)
        #expect(req.timeoutSeconds == 90)
        #expect(req.systemPrompt?.contains("at most 3000 characters") == true)

        // Oversized > 12,000-char summary with emoji surrogate pairs at boundary also trims safely.
        let hugeText = String(repeating: "萃取记录☕️。", count: 2_500)
        let oversizedTrimmed = AiContextCompactor.trimSummaryAtBoundary(hugeText)
        #expect(!oversizedTrimmed.isEmpty)
        #expect(oversizedTrimmed.utf16.count <= AiChatPolicy.maxCompactionSummaryChars)
        #expect(oversizedTrimmed.hasSuffix(AiContextCompactor.truncatedSummaryMarker))
    }

    // MARK: - 2. SafeTransport Applies Dedicated 60s Read Timeout & 90s Total Timeout

    @Test("safeTransportAppliesDedicatedCompactionReadTimeout60sAndTotalTimeout90s")
    func safeTransportAppliesDedicatedCompactionReadTimeout60sAndTotalTimeout90s() throws {
        let fx = try makeFixture(prefix: "pr389-timeout")
        defer { try? FileManager.default.removeItem(at: fx.base) }

        let compactionConfig = fx.transport.makeEphemeralConfiguration(
            timeoutSeconds: AiChatPolicy.compactionTimeoutSeconds,
            readTimeoutSeconds: AiChatPolicy.compactionReadTimeoutSeconds
        )
        #expect(compactionConfig.timeoutIntervalForRequest == 60)
        #expect(compactionConfig.timeoutIntervalForResource == 90)

        let defaultConfig = fx.transport.makeEphemeralConfiguration(
            timeoutSeconds: AiChatPolicy.turnWallTimeoutSeconds
        )
        #expect(defaultConfig.timeoutIntervalForRequest == AiChatPolicy.readTimeoutSeconds)
        #expect(defaultConfig.timeoutIntervalForResource == AiChatPolicy.turnWallTimeoutSeconds)
    }

    // MARK: - 3. ReportedInput Does Not Double-Count System Prompt or Tool Schemas

    @Test("reportedInputDoesNotDoubleCountSystemPromptOrToolSchemasAndCountsPendingTurn")
    func reportedInputDoesNotDoubleCountSystemPromptOrToolSchemasAndCountsPendingTurn() throws {
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        var history = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "u1"),
            AiCanonicalMessage(role: .assistant, text: "a1"),
        ])
        history.recordReportedUsage(AiTokenUsage(inputTokens: 160_000, outputTokens: 2_000))

        let pending = AiCanonicalMessage(role: .user, text: "next")
        let systemPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: profile.capabilities, localeIsZh: true)

        let assessDefaultSchema = AiContextCompactor.assess(
            profile: profile,
            systemPrompt: systemPrompt,
            history: history,
            pendingUserMessage: pending,
            schemaTokens: AiContextPolicy.defaultSchemaTokens
        )
        let assessZeroSchema = AiContextCompactor.assess(
            profile: profile,
            systemPrompt: systemPrompt,
            history: history,
            pendingUserMessage: pending,
            schemaTokens: 0
        )

        #expect(assessDefaultSchema.estimatedTokens == assessZeroSchema.estimatedTokens)
        #expect(assessDefaultSchema.estimatedTokens == 162_000 + AiContextCompactor.estimateMessageTokens(pending))
        #expect(assessDefaultSchema.shouldCompact == false)
        #expect(assessDefaultSchema.exceedsHardLimits == false)

        // Large pending user input on top of reported usage MUST be reflected and flag hard limit.
        let largePending = AiCanonicalMessage(role: .user, text: String(repeating: "豆", count: 95_000))
        let assessLargePending = AiContextCompactor.assess(
            profile: profile,
            systemPrompt: systemPrompt,
            history: history,
            pendingUserMessage: largePending
        )
        #expect(assessLargePending.estimatedTokens > AiContextPolicy.maxInputBudgetTokens)
        #expect(assessLargePending.exceedsHardLimits == true)
    }

    // MARK: - 4. Soft-Threshold Failure Silently Skips, Cools Down Follow-Up Turns & Answers Without Deadlock

    @Test("softThresholdCompactionFailureSilentlySkipsCoolsDownAndAnswersWithoutDeadlock")
    func softThresholdCompactionFailureSilentlySkipsCoolsDownAndAnswersWithoutDeadlock() async throws {
        let routeId = "pr389-soft-skip-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let fx = try makeFixture(prefix: "pr389-soft", routeId: routeId)
        defer { try? FileManager.default.removeItem(at: fx.base) }

        let profile = await fx.profileStore.activeProfile()
        try fx.keyStore.save(apiKey: "sk-deepseek-soft-skip-1111", forProfileId: profile.id)

        // Seed history above soft threshold (205k >= 200k) and below hard limit (249k).
        var seededHistory = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "先前的萃取问题"),
            AiCanonicalMessage(role: .assistant, text: "先前的萃取建议"),
        ])
        seededHistory.recordReportedUsage(AiTokenUsage(inputTokens: 204_000, outputTokens: 1_000))
        let seededSnapshot = AiChatSessionSnapshot(
            profileId: profile.id,
            modelId: profile.modelId,
            protocolHistory: seededHistory,
            transcript: [
                AiTranscriptMessage(role: .user, text: "先前的萃取问题"),
                AiTranscriptMessage(role: .assistant, text: "先前的萃取建议"),
            ]
        )
        try await fx.sessionStore.save(
            payload: try seededSnapshot.encodedData(),
            forProfileId: profile.id,
            modelId: profile.modelId
        )

        let summaryAttempts = AtomicBox<Int>(0)
        let mainAttempts = AtomicBox<Int>(0)
        AiStubURLProtocol.register(routeId: routeId) { req in
            let body = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]
            let isSummary = (body["tools"] == nil)
            if isSummary {
                _ = summaryAttempts.modify { count in
                    count += 1
                    return count
                }
                return .data(statusCode: 500, body: Data("summary upstream error".utf8))
            } else {
                let n = mainAttempts.modify { count in
                    count += 1
                    return count
                }
                return .sse(chunks: [self.deepSeekSSE(
                    text: "正常回答 #\(n)",
                    inputTokens: 206_000 + n * 500,
                    outputTokens: 500
                )])
            }
        }

        let engine = AiChatEngine(
            profileStore: fx.profileStore,
            keyStore: fx.keyStore,
            sessionStore: fx.sessionStore,
            usageStore: fx.usageStore,
            transport: fx.transport,
            toolExecutor: EmptyToolExecutor(),
            diagnostics: fx.diagnostics
        )

        // Turn 1: soft compaction fails (500) -> silently skips, records cooldown, main turn STILL answers!
        let first = try await engine.sendTurn(AiTurnInput(text: "刚才的问题"))
        #expect(summaryAttempts.get() == 1)
        #expect(mainAttempts.get() == 1)
        #expect(first.didCompact == false)
        #expect(first.compactionDegradation == .skippedSoft)
        #expect(first.assistantMessage.text == "正常回答 #1")
        #expect(first.session.transcript.count == 4)

        // Closed-set trace diagnostic recorded without exposing prompt text.
        await fx.traceStore.flush()
        let exported = try await fx.traceStore.exportSnapshot()
        let traceText = exported.segments.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        #expect(traceText.contains(AiDiagnosticEvent.compactionDegraded.rawValue))
        #expect(traceText.contains(AiCompactionDegradationMode.skippedSoft.rawValue))
        #expect(traceText.contains("500"))
        #expect(!traceText.contains("刚才的问题"))

        // Turn 2 & Turn 3: within 3-turn cooldown (< 6 visible messages, < 20k token growth) -> ZERO extra summary calls!
        let second = try await engine.sendTurn(AiTurnInput(text: "啥意思，接着说"))
        #expect(summaryAttempts.get() == 1)
        #expect(mainAttempts.get() == 2)
        #expect(second.compactionDegradation == .skippedSoft)
        #expect(second.assistantMessage.text == "正常回答 #2")

        let third = try await engine.sendTurn(AiTurnInput(text: "再确认一次水温"))
        #expect(summaryAttempts.get() == 1)
        #expect(mainAttempts.get() == 3)
        #expect(third.compactionDegradation == .skippedSoft)

        // Turn 4: after 3 complete turns (+6 visible rows since Turn 1 failure), cooldown expires and retries summary once.
        let fourth = try await engine.sendTurn(AiTurnInput(text: "冷却到期后继续"))
        #expect(summaryAttempts.get() == 2)
        #expect(mainAttempts.get() == 4)
        #expect(fourth.compactionDegradation == .skippedSoft)
        #expect(fourth.assistantMessage.text == "正常回答 #4")
    }

    // MARK: - 5. Hard-Limit Failure Silently Trims Oldest Protocol Turns Locally & Preserves Visible Chat

    @Test("hardLimitCompactionFailureSilentlyLocalTrimsOldestTurnsPreservesVisibleChatAndAnswers")
    func hardLimitCompactionFailureSilentlyLocalTrimsOldestTurnsPreservesVisibleChatAndAnswers() async throws {
        let routeId = "pr389-hard-trim-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let fx = try makeFixture(prefix: "pr389-hard", routeId: routeId)
        defer { try? FileManager.default.removeItem(at: fx.base) }

        // Use 16,384 window (workingBudget = 15,564) so Turn 1 oversized text cleanly crosses hard limit.
        let smallProfile = AiProviderProfile(
            id: "small-hard-trim",
            name: "Small Window Profile",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: false,
            supportsReasoningEffort: false,
            contextWindowTokens: 16_384
        )
        _ = try await fx.profileStore.upsertProfile(smallProfile)
        _ = try await fx.profileStore.setActiveProfile(id: smallProfile.id)
        try fx.keyStore.save(apiKey: "sk-openai-hard-trim-1111", forProfileId: smallProfile.id)

        let overHardHistory = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "第一轮超大内容：" + String(repeating: "萃", count: 16_000)),
            AiCanonicalMessage(role: .assistant, text: "第一轮回答"),
            AiCanonicalMessage(role: .user, text: "第二轮问题"),
            AiCanonicalMessage(role: .assistant, text: "第二轮回答"),
            AiCanonicalMessage(role: .user, text: "第三轮问题"),
            AiCanonicalMessage(role: .assistant, text: "第三轮回答"),
        ])
        let initialTranscript: [AiTranscriptMessage] = [
            AiTranscriptMessage(role: .user, text: "第一轮可见问题"),
            AiTranscriptMessage(role: .assistant, text: "第一轮可见回答"),
            AiTranscriptMessage(role: .user, text: "第二轮可见问题"),
            AiTranscriptMessage(role: .assistant, text: "第二轮可见回答"),
            AiTranscriptMessage(role: .user, text: "第三轮可见问题"),
            AiTranscriptMessage(role: .assistant, text: "第三轮可见回答"),
        ]
        let seeded = AiChatSessionSnapshot(
            profileId: smallProfile.id,
            modelId: smallProfile.modelId,
            protocolHistory: overHardHistory,
            transcript: initialTranscript
        )
        try await fx.sessionStore.save(
            payload: try seeded.encodedData(),
            forProfileId: smallProfile.id,
            modelId: smallProfile.modelId
        )

        let summaryAttempts = AtomicBox<Int>(0)
        AiStubURLProtocol.register(routeId: routeId) { req in
            let body = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]
            if body["tools"] == nil {
                _ = summaryAttempts.modify { c in c += 1; return c }
                return .data(statusCode: 502, body: Data("bad gateway".utf8))
            }
            return .sse(chunks: [self.deepSeekSSE(text: "滑窗裁切后正常继续回答")])
        }

        let engine = AiChatEngine(
            profileStore: fx.profileStore,
            keyStore: fx.keyStore,
            sessionStore: fx.sessionStore,
            usageStore: fx.usageStore,
            transport: fx.transport,
            toolExecutor: EmptyToolExecutor(),
            diagnostics: fx.diagnostics
        )

        let outcome = try await engine.sendTurn(AiTurnInput(text: "继续第四轮"))
        #expect(summaryAttempts.get() == 1)
        #expect(outcome.didCompact == true)
        #expect(outcome.compactionDegradation == .localTrim)
        #expect(outcome.assistantMessage.text == "滑窗裁切后正常继续回答")
        // 100% of original 6 visible rows preserved + 2 new rows = 8 total!
        #expect(outcome.session.transcript.count == 8)
        #expect(outcome.session.transcript[0].text == "第一轮可见问题")
        // Only Turn 1 dropped from protocol history; Turns 2 & 3 retained alongside anchor + Turn 4!
        #expect(outcome.session.protocolHistory.summaryCheckpoint?.contains(AiContextCompactor.localTrimMarker) == true)
        let protoTexts = outcome.session.protocolHistory.messages.map(\.text)
        #expect(protoTexts.contains("第二轮问题"))
        #expect(protoTexts.contains("第三轮问题"))
        #expect(!protoTexts.contains(where: { $0.hasPrefix("第一轮超大内容：") }))

        // Encrypted session round-trips cleanly from disk with all visible rows intact.
        let reloaded = try await engine.loadActiveSession()
        guard case .ready(let restored) = reloaded else {
            Issue.record("Expected readable persisted session after localTrim")
            return
        }
        #expect(restored.transcript.count == 8)
        #expect(restored.protocolHistory.summaryCheckpoint?.contains(AiContextCompactor.localTrimMarker) == true)

        await fx.traceStore.flush()
        let exported = try await fx.traceStore.exportSnapshot()
        let traceText = exported.segments.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        #expect(traceText.contains(AiDiagnosticEvent.compactionDegraded.rawValue))
        #expect(traceText.contains(AiCompactionDegradationMode.localTrim.rawValue))
        #expect(!traceText.contains("第一轮超大内容"))
    }

    // MARK: - 6. Auth, Key & Rate-Limit Errors Propagate Instead of Swallowing

    @Test("authKeyAndRateLimitFailuresDuringCompactionPropagateInsteadOfSwallowing")
    func authKeyAndRateLimitFailuresDuringCompactionPropagateInsteadOfSwallowing() async throws {
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        var history = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "u1"),
            AiCanonicalMessage(role: .assistant, text: "a1"),
        ])
        history.recordReportedUsage(AiTokenUsage(inputTokens: 205_000, outputTokens: 0))

        let cases: [(AiFailure, AiFailureKind)] = [
            (AiFailure(kind: .auth, httpStatus: 401), .auth),
            (AiFailure(kind: .auth, httpStatus: 403), .auth),
            (AiFailure(kind: .rateLimit, httpStatus: 402), .rateLimit),
            (AiFailure(kind: .rateLimit, httpStatus: 429), .rateLimit),
            (AiFailure(kind: .key), .key),
            (AiFailure(kind: .cancelled), .cancelled),
        ]

        for (injectedFailure, expectedKind) in cases {
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                throw injectedFailure
            }
            do {
                _ = try await AiContextCompactor.prepareOrDegrade(
                    history: history,
                    visibleMessageCount: 2,
                    scopeKey: "test-scope",
                    profile: profile,
                    systemPrompt: nil,
                    pendingUserMessage: AiCanonicalMessage(role: .user, text: "next"),
                    adapter: adapter,
                    expectedRevision: 1,
                    sendPermit: { true }
                ) { _, _ in }
                Issue.record("Expected \(expectedKind.rawValue) to propagate cleanly")
            } catch let failure as AiFailure {
                #expect(failure.kind == expectedKind)
            }
        }
    }

    // MARK: - 7. Single Oversized New Input Fails Cleanly with InputTooLarge

    @Test("singleOversizedNewInputStillFailsWithInputTooLargeOnLocalTrim")
    func singleOversizedNewInputStillFailsWithInputTooLargeOnLocalTrim() async throws {
        let smallProfile = AiProviderProfile(
            id: "small-oversize-input",
            name: "Small",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: false,
            supportsReasoningEffort: false,
            contextWindowTokens: 16_384
        )
        let history = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "short"),
            AiCanonicalMessage(role: .assistant, text: "reply"),
        ])
        let failingAdapter = FakeWireAdapter(protocolKind: .openAICompatible) { _, _, _, _ in
            throw AiFailure(kind: .network, httpStatus: 500)
        }
        let hugePending = AiCanonicalMessage(role: .user, text: String(repeating: "中", count: 16_000))

        await #expect(throws: AiFailure(kind: .inputTooLarge)) {
            _ = try await AiContextCompactor.prepareOrDegrade(
                history: history,
                visibleMessageCount: 2,
                scopeKey: "oversize",
                profile: smallProfile,
                systemPrompt: nil,
                pendingUserMessage: hugePending,
                adapter: failingAdapter,
                expectedRevision: 1,
                sendPermit: { true }
            ) { _, _ in }
        }
    }

    // MARK: - 8. Three-Stage Progressive Summary Slimming Drops Oldest Raw Turns

    @Test("progressiveThreeStageSummarySlimmingDropsOldestRawTurnsWhenToolsOmissionIsNotEnough")
    func progressiveThreeStageSummarySlimmingDropsOldestRawTurnsWhenToolsOmissionIsNotEnough() async throws {
        let smallProfile = AiProviderProfile(
            id: "small-slimming",
            name: "Small Slimming",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: false,
            supportsReasoningEffort: false,
            contextWindowTokens: 16_384
        )
        // workingBudget = 15,564, maxCompactionInputTokens ~= 10,700.
        // Turn 1 (7,500 chars) + Turn 2 (5,500 chars) = 13,000 > 10,700, while Turn 2 alone fits!
        let history = try AiProtocolHistory(messages: [
            AiCanonicalMessage(role: .user, text: "最旧轮：" + String(repeating: "旧", count: 7_500)),
            AiCanonicalMessage(role: .assistant, text: "old reply 1"),
            AiCanonicalMessage(role: .user, text: "次旧轮：" + String(repeating: "中", count: 5_500)),
            AiCanonicalMessage(role: .assistant, text: "old reply 2"),
            AiCanonicalMessage(role: .user, text: "recent q"),
            AiCanonicalMessage(role: .assistant, text: "recent a"),
        ])

        let captured = AtomicBox<AiCanonicalTurnRequest?>(nil)
        let adapter = FakeWireAdapter(protocolKind: .openAICompatible) { req, _, _, _ in
            captured.set(req)
            return AiCanonicalCompletion(finishReason: .stop, text: "Compressed recent old turns.")
        }

        let result = try await AiContextCompactor.compact(
            history: history,
            profile: smallProfile,
            adapter: adapter,
            expectedRevision: 1,
            sendPermit: { true }
        ) { _, _ in }

        let promptText = try #require(captured.get()?.messages.first?.text)
        #expect(promptText.contains(AiContextCompactor.summaryOmittedOldTurnsNote))
        #expect(promptText.contains("old reply 2"))
        #expect(!promptText.contains("old reply 1"))
        #expect(result.retainedTailMessageCount == 2)
    }

    // MARK: - 9. Bilingual System Prompts Forbid Exposing Internal Field Names & Neutral Fallback Copy

    @Test("bilingualSystemPromptsForbidExposingInternalFieldNamesAndCompactFailedCopyIsNeutral")
    func bilingualSystemPromptsForbidExposingInternalFieldNamesAndCompactFailedCopyIsNeutral() {
        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash).capabilities
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: false)

        for token in ["observedDurationSeconds", "elapsedMs", "shotId", "curveId", "extraction_history", "shot_review_dossier"] {
            #expect(zhPrompt.contains(token))
            #expect(enPrompt.contains(token))
        }
        #expect(zhPrompt.contains("严禁在回复用户时直接露出内部 JSON 英文字段名"))
        #expect(enPrompt.contains("Never expose raw internal JSON field names, tool names, or program identifiers"))

        let compactFailure = AiFailure(kind: .compactFailed)
        #expect(!compactFailure.userFacingMessageZh.contains("压缩"))
        #expect(!compactFailure.userFacingMessageZh.contains("摘要"))
        #expect(!compactFailure.userFacingMessageEn.lowercased().contains("compaction"))
    }
}
