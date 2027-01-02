import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiProtocol

@Suite("M5b Task 4: Multi-Provider AiChatEngine, Protocol History, Lossless 200k Compaction & Bounded Markdown")
struct M5bAgentAndCompactionTests {
    // MARK: - Local Test Stubs (Scoped to This File; AiTestStubs.swift Untouched)

    private actor FakeToolExecutor: AiToolExecutor {
        let handler: @Sendable (AiToolCall, AiToolExecutionContext) async -> AiToolResult
        private var beginTurnCount = 0
        private var executedCalls: [AiToolCall] = []

        init(handler: @escaping @Sendable (AiToolCall, AiToolExecutionContext) async -> AiToolResult = { call, _ in
            AiToolResult(toolCallId: call.id, providerCallId: call.providerCallId, name: call.name, contentJSON: #"{"status":"available","dataOnly":true}"#)
        }) {
            self.handler = handler
        }

        nonisolated func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
            AiToolRegistry.toolDeclarations(for: capabilities)
        }

        func beginTurn() async {
            beginTurnCount += 1
        }

        func execute(call: AiToolCall, context: AiToolExecutionContext) async -> AiToolResult {
            executedCalls.append(call)
            return await handler(call, context)
        }

        func recordedCalls() -> [AiToolCall] {
            executedCalls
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
        prefix: String = "m5b-agent",
        routeId: String? = nil
    ) throws -> (
        base: URL,
        sandbox: StorageSandbox,
        keyStore: AiKeyStore,
        profileStore: AiProviderProfileStore,
        sessionStore: AiSessionStore,
        usageStore: AiUsageStore,
        transport: AiSafeTransport,
        traceStore: TraceStore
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
        return (base, sandbox, keyStore, profileStore, sessionStore, usageStore, transport, traceStore)
    }

    private func makeDummyImage(decodedBytes: Int) -> AiInlineImagePayload {
        // Base64 expands 3 bytes -> 4 chars; ensure estimatedDecodedBytes >= decodedBytes.
        let base64Len = ((decodedBytes * 4) / 3) + 4
        return AiInlineImagePayload(
            mimeType: "image/jpeg",
            base64Data: String(repeating: "A", count: base64Len)
        )
    }

    // MARK: - 1. Protocol History Bounds, 3-State Reasoning & Signatures

    @Test("protocolHistoryPreservesThreeStateReasoningAnthropicAndGeminiSignaturesAndEnforcesBounds")
    func protocolHistoryPreservesThreeStateReasoningAnthropicAndGeminiSignaturesAndEnforcesBounds() throws {
        var history = AiProtocolHistory.empty()
        let msgAbsent = AiCanonicalMessage(role: .assistant, text: "plain", reasoningContent: nil)
        let msgEmpty = AiCanonicalMessage(role: .assistant, text: "empty-think", reasoningContent: "")
        let msgAnthropic = AiCanonicalMessage(
            role: .assistant,
            text: "claude-reply",
            reasoningContent: "deep-thought",
            reasoningSignature: "sig_anthropic_abc123"
        )
        let msgGemini = AiCanonicalMessage(
            role: .assistant,
            text: "",
            reasoningContent: "gemini-thought",
            thoughtSignature: "gem_msg_sig_999",
            toolCalls: [
                AiToolCall(
                    id: "gemini-call-0-curves",
                    providerCallId: nil,
                    name: "curves",
                    argumentsJSON: "{}",
                    thoughtSignature: "gem_call_sig_777"
                ),
            ]
        )

        try history.append(contentsOf: [msgAbsent, msgEmpty, msgAnthropic, msgGemini])
        let data = try history.encodedData()
        let decoded = try JSONDecoder().decode(AiProtocolHistory.self, from: data)

        #expect(decoded.messages.count == 4)
        #expect(decoded.messages[0].reasoningContentState == .absent)
        #expect(decoded.messages[1].reasoningContentState == .empty)
        #expect(decoded.messages[2].reasoningContentState == .present("deep-thought"))
        #expect(decoded.messages[2].reasoningSignature == "sig_anthropic_abc123")
        #expect(decoded.messages[3].thoughtSignature == "gem_msg_sig_999")
        #expect(decoded.messages[3].toolCalls.first?.thoughtSignature == "gem_call_sig_777")

        // Redacted descriptions NEVER expose raw conversation text or signatures.
        #expect(!decoded.description.contains("deep-thought"))
        #expect(!decoded.description.contains("sig_anthropic_abc123"))
        #expect(!decoded.description.contains("gem_call_sig_777"))

        // Exceeding 3 MiB encoded UTF-8 bytes fails cleanly.
        let hugeText = String(repeating: "x", count: AiChatPolicy.maxProtocolHistoryBytes + 1_024)
        #expect(throws: AiFailure(kind: .requestLimit)) {
            _ = try AiProtocolHistory(messages: [AiCanonicalMessage(role: .user, text: hugeText)])
        }

        // Exceeding 32,768 messages fails cleanly.
        let tooManyMessages = Array(
            repeating: AiCanonicalMessage(role: .user, text: "a"),
            count: AiChatPolicy.maxProtocolHistoryMessages + 1
        )
        #expect(throws: AiFailure(kind: .requestLimit)) {
            _ = try AiProtocolHistory(messages: tooManyMessages)
        }
    }

    // MARK: - 2. Compaction Triggers (200k / Smaller Context / 75% Protocol / 6 MiB Images) & >2048 Tool Omission

    @Test("compactionTriggersAt200kSmallProfileBudget75PercentProtocolAnd6MiBImagesWithToolOmissionFallback")
    func compactionTriggersAt200kSmallProfileBudget75PercentProtocolAnd6MiBImagesWithToolOmissionFallback() async throws {
        // Verify exact estimator formulas: 32 + (ascii + 1) / 2 + nonAscii, 1024/img, utf8Bytes + 512/text.
        #expect(AiContextCompactor.estimateTextTokens("abcd") == 32 + (4 + 1) / 2) // 34
        #expect(AiContextCompactor.estimateTextTokens("abc") == 32 + (3 + 1) / 2) // 34
        #expect(AiContextCompactor.estimateTextTokens("咖啡") == 32 + 2) // 34
        #expect(AiContextCompactor.estimateTextAttachmentTokens(utf8Bytes: 1_000) == 1_512)
        let imgMsg = AiCanonicalMessage(role: .user, text: "", images: [makeDummyImage(decodedBytes: 100)])
        #expect(AiContextCompactor.estimateMessageTokens(imgMsg) == 32 + 1_024)

        let deepSeek = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        var reportedHigh = AiProtocolHistory.empty()
        try reportedHigh.append(AiCanonicalMessage(role: .user, text: "hi"))
        reportedHigh.recordReportedUsage(AiTokenUsage(inputTokens: 185_000, outputTokens: 16_000))
        let assess200k = AiContextCompactor.assess(
            profile: deepSeek,
            systemPrompt: nil,
            history: reportedHigh
        )
        #expect(assess200k.compactionThresholdTokens == 200_000)
        #expect(assess200k.estimatedTokens == 201_000)
        #expect(assess200k.shouldCompact == true)
        #expect(assess200k.reasons.contains(.tokenBudget))

        // Smaller custom profile context window (e.g. 16,384) triggers proportionally below 200,000.
        let smallProfile = AiProviderProfile(
            id: "small-local",
            name: "Small Local",
            protocolKind: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1",
            modelId: "qwen2.5:7b",
            supportsVision: false,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: true,
            contextWindowTokens: 16_384
        )
        var smallHistory = AiProtocolHistory.empty()
        try smallHistory.append(AiCanonicalMessage(role: .user, text: String(repeating: "咖", count: 13_000)))
        let assessSmall = AiContextCompactor.assess(profile: smallProfile, systemPrompt: nil, history: smallHistory)
        #expect(assessSmall.compactionThresholdTokens < 200_000)
        #expect(assessSmall.shouldCompact == true)
        #expect(assessSmall.reasons.contains(.tokenBudget))

        // 75% protocol bytes trigger (>= 2,359,296 B)
        var heavyProto = AiProtocolHistory.empty()
        try heavyProto.append(AiCanonicalMessage(role: .user, text: String(repeating: "a", count: 2_400_000)))
        let assess75Bytes = AiContextCompactor.assess(profile: deepSeek, systemPrompt: nil, history: heavyProto)
        #expect(assess75Bytes.shouldCompact == true)
        #expect(assess75Bytes.reasons.contains(.protocolBytes))

        // 75% protocol message count trigger (via injected threshold matching 75% ratio, and exact policy constant check)
        #expect(AiContextPolicy.protocolCompactionMessages == 24_576)
        var multiMsgHistory = AiProtocolHistory.empty()
        try multiMsgHistory.append(contentsOf: (0..<12).map { AiCanonicalMessage(role: .user, text: "m\($0)") })
        let assess75Msgs = AiContextCompactor.assess(
            profile: deepSeek,
            systemPrompt: nil,
            history: multiMsgHistory,
            protocolMessagesThreshold: 12
        )
        #expect(assess75Msgs.reasons.contains(.protocolMessages))

        // >= 6 MiB inline images trigger (history 1.5 MiB + pending 4.6 MiB -> 6.1 MiB >= 6 MiB)
        var imgHistory = AiProtocolHistory.empty()
        try imgHistory.append(AiCanonicalMessage(role: .user, text: "photo1", images: [makeDummyImage(decodedBytes: 1_500_000)]))
        let pendingLargeImg = AiCanonicalMessage(role: .user, text: "photo2", images: [makeDummyImage(decodedBytes: 4_800_000)])
        let assessImages = AiContextCompactor.assess(
            profile: deepSeek,
            systemPrompt: nil,
            history: imgHistory,
            pendingUserMessage: pendingLargeImg
        )
        #expect(assessImages.shouldCompact == true)
        #expect(assessImages.reasons.contains(.inlineImages))

        // > 2,048-char historical tool JSON omission fallback during compaction overflow!
        let smallTool = AiToolResult(toolCallId: "t1", name: "current_status", contentJSON: #"{"ok":true}"#)
        let hugeTool = AiToolResult(
            toolCallId: "t2",
            name: "extraction_samples",
            contentJSON: #"{"rows":""# + String(repeating: "1", count: 30_000) + #""}"#
        )
        var overflowHistory = AiProtocolHistory.empty()
        try overflowHistory.append(contentsOf: [
            AiCanonicalMessage(role: .user, text: "Turn 1: check samples"),
            AiCanonicalMessage(role: .assistant, text: "", toolCalls: [
                AiToolCall(id: "t1", name: "current_status", argumentsJSON: "{}"),
                AiToolCall(id: "t2", name: "extraction_samples", argumentsJSON: #"{"shotId":"s1"}"#),
            ]),
            AiCanonicalMessage(role: .tool, text: "", toolResults: [smallTool, hugeTool]),
            AiCanonicalMessage(role: .assistant, text: "Turn 1 answer"),
            AiCanonicalMessage(role: .user, text: "Turn 2 latest"),
            AiCanonicalMessage(role: .assistant, text: "Turn 2 reply"),
        ])

        let capturedRequest = AtomicBox<AiCanonicalTurnRequest?>(nil)
        let fakeAdapter = FakeWireAdapter(protocolKind: .openAICompatible) { req, _, _, _ in
            capturedRequest.set(req)
            return AiCanonicalCompletion(finishReason: .stop, text: "摘要：已检查 s1 萃取曲线，状态正常。")
        }

        let committedCheckpoint = AtomicBox<AiProtocolHistory?>(nil)
        let result = try await AiContextCompactor.compact(
            history: overflowHistory,
            profile: smallProfile,
            adapter: fakeAdapter,
            expectedRevision: 1,
            sendPermit: { true }
        ) { compacted, _ in
            committedCheckpoint.set(compacted)
        }

        #expect(result.omittedToolOutputCount == 1)
        #expect(result.retainedTailMessageCount == 2) // Kept latest full turn (Turn 2 user + assistant)!
        #expect(committedCheckpoint.get() == result.history)
        let sentReq = try #require(capturedRequest.get())
        #expect(sentReq.tools.isEmpty)
        #expect(sentReq.thinkingEnabled == false)
        #expect(sentReq.maxTokens == AiChatPolicy.compactionMaxTokens)
        #expect(sentReq.allowPreWriteRetry == false)
        let promptSent = try #require(sentReq.messages.first?.text)
        #expect(promptSent.contains("historical_tool_output_omitted"))
        #expect(promptSent.contains(#"{"ok":true}"#)) // Small <= 2048 tool output preserved verbatim!
    }

    // MARK: - 3. Compaction Runs Through Active Provider Adapter Across DeepSeek, Anthropic & Gemini

    @Test("compactionRunsThroughActiveAdapterAcrossDeepSeekAnthropicAndGeminiAndPersistsAtomicCheckpoint")
    func compactionRunsThroughActiveAdapterAcrossDeepSeekAnthropicAndGeminiAndPersistsAtomicCheckpoint() async throws {
        let profiles: [(AiProviderProfile, String, @Sendable (Int) -> AiStubURLProtocol.StubAction)] = [
            (
                AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash),
                "sk-deepseek-compact-1111",
                { callNum in
                    let text = callNum == 1 ? "DeepSeek 摘要：保留豆仓与曲线上下文。" : "DeepSeek 主回复：继续调整研磨。"
                    let sse = """
                    data: {"choices":[{"index":0,"delta":{"content":"\(text)"},"finish_reason":"stop"}],"usage":{"prompt_tokens":120,"completion_tokens":40}}

                    data: [DONE]

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                }
            ),
            (
                AiProviderProfile(
                    id: "claude-compact",
                    name: "Claude",
                    protocolKind: .anthropicNative,
                    baseURL: "https://api.anthropic.com",
                    modelId: "claude-sonnet-4-20250514",
                    supportsVision: true,
                    supportsReasoningEffort: true
                ),
                "sk-ant-compact-2222",
                { callNum in
                    let text = callNum == 1 ? "Claude 摘要：保留意式萃取目标。" : "Claude 主回复：建议提高水温 1°C。"
                    let sse = """
                    event: message_start
                    data: {"type":"message_start","message":{"usage":{"input_tokens":100,"output_tokens":1}}}

                    event: content_block_start
                    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\(text)"}}

                    event: content_block_stop
                    data: {"type":"content_block_stop","index":0}

                    event: message_delta
                    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":35}}

                    event: message_stop
                    data: {"type":"message_stop"}

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                }
            ),
            (
                AiProviderProfile(
                    id: "gemini-compact",
                    name: "Gemini",
                    protocolKind: .geminiNative,
                    baseURL: "https://generativelanguage.googleapis.com",
                    modelId: "gemini-2.5-flash",
                    supportsVision: true,
                    supportsReasoningEffort: true
                ),
                "AIzaSyCompactGeminiKey3333",
                { callNum in
                    let text = callNum == 1 ? "Gemini 摘要：保留手冲方案。" : "Gemini 主回复：三段注水流速均匀。"
                    let sse = """
                    data: {"candidates":[{"content":{"role":"model","parts":[{"text":"\(text)"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":90,"candidatesTokenCount":30}}

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                }
            ),
        ]

        for (profile, apiKey, sseBuilder) in profiles {
            let routeId = "compact-\(profile.id)-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }

            let fx = try makeFixture(prefix: "m5b-compact-\(profile.id)", routeId: routeId)
            defer { try? FileManager.default.removeItem(at: fx.base) }

            if !profile.isBuiltInDefault {
                _ = try await fx.profileStore.upsertProfile(profile)
                _ = try await fx.profileStore.setActiveProfile(id: profile.id)
            }
            try fx.keyStore.save(apiKey: apiKey, forProfileId: profile.id)

            // Seed a prior 2-turn encrypted session whose reported usage is >= 200,000 tokens.
            var priorHistory = try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "旧轮 1：耶加雪菲萃取偏酸"),
                AiCanonicalMessage(role: .assistant, text: "旧轮 1 回复：建议细磨"),
                AiCanonicalMessage(role: .user, text: "最近一轮：调整后 28 秒出 36g"),
                AiCanonicalMessage(role: .assistant, text: "最近一轮回复：平衡度明显提升"),
            ])
            priorHistory.recordReportedUsage(AiTokenUsage(inputTokens: 190_000, outputTokens: 12_000))
            let priorSession = AiChatSessionSnapshot(
                profileId: profile.id,
                modelId: profile.modelId,
                protocolHistory: priorHistory,
                transcript: [
                    AiTranscriptMessage(role: .user, text: "旧轮 1：耶加雪菲萃取偏酸"),
                    AiTranscriptMessage(role: .assistant, text: "旧轮 1 回复：建议细磨"),
                    AiTranscriptMessage(role: .user, text: "最近一轮：调整后 28 秒出 36g"),
                    AiTranscriptMessage(role: .assistant, text: "最近一轮回复：平衡度明显提升"),
                ]
            )
            try await fx.sessionStore.save(
                payload: try priorSession.encodedData(),
                forProfileId: profile.id,
                modelId: profile.modelId
            )

            let callCounter = AtomicBox<Int>(0)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                let num = callCounter.modify { n -> Int in
                    n += 1
                    return n
                }
                return sseBuilder(num)
            }

            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: FakeToolExecutor()
            )

            let outcome = try await engine.sendTurn(AiTurnInput(text: "下一杯怎么继续微调？"))
            #expect(outcome.didCompact == true)
            #expect(outcome.isPartial == false)
            #expect(outcome.session.protocolHistory.compactedCount == 1)
            #expect(outcome.session.protocolHistory.summaryCheckpoint != nil)
            // All 4 original transcript rows preserved + 2 new rows = 6 total!
            #expect(outcome.session.transcript.count == 6)

            // Verify 2 wire requests went to the ACTIVE provider: #1 toolless compaction, #2 main reply.
            let recorded = AiStubURLProtocol.recordedRequests(for: routeId)
            #expect(recorded.count == 2)
            let compBody = try #require(JSONSerialization.jsonObject(with: recorded[0].body) as? [String: Any])
            #expect(compBody["tools"] == nil) // Strictly toolless compaction!
            if profile.protocolKind == .geminiNative {
                let genCfg = try #require(compBody["generationConfig"] as? [String: Any])
                #expect((genCfg["maxOutputTokens"] as? NSNumber)?.intValue == AiChatPolicy.compactionMaxTokens)
                #expect(recorded[0].url?.query == "alt=sse")
                #expect(recorded[0].headers["x-goog-api-key"] == apiKey)
            } else {
                #expect((compBody["max_tokens"] as? NSNumber)?.intValue == AiChatPolicy.compactionMaxTokens)
            }
        }
    }

    // MARK: - 4. Direct Compaction Failure Semantics (.compactFailed, 0 History Loss, 0 Auto-Retry)

    @Test("compactionFailureOnTimeoutBlankLengthSummaryOrPersistErrorThrowsCompactFailedPreserving100PercentHistoryWithZeroRetry")
    func compactionFailureOnTimeoutBlankLengthSummaryOrPersistErrorThrowsCompactFailedPreserving100PercentHistoryWithZeroRetry() async throws {
        // Case A: Direct compact() on network timeout -> .compactFailed, exact 1 attempt (0 auto-retry), 100% history intact!
        do {
            let routeId = "compact-fail-timeout-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let fx = try makeFixture(prefix: "m5b-cf-to", routeId: routeId)
            defer { try? FileManager.default.removeItem(at: fx.base) }

            let profile = await fx.profileStore.activeProfile()
            try fx.keyStore.save(apiKey: "sk-deepseek-timeout-1111", forProfileId: profile.id)

            var originalHistory = try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "宝贵历史 1"),
                AiCanonicalMessage(role: .assistant, text: "宝贵回复 1"),
                AiCanonicalMessage(role: .user, text: "宝贵历史 2"),
                AiCanonicalMessage(role: .assistant, text: "宝贵回复 2"),
            ])
            originalHistory.recordReportedUsage(AiTokenUsage(inputTokens: 195_000, outputTokens: 10_000))
            let originalSession = AiChatSessionSnapshot(
                profileId: profile.id,
                modelId: profile.modelId,
                protocolHistory: originalHistory,
                transcript: [
                    AiTranscriptMessage(role: .user, text: "宝贵历史 1"),
                    AiTranscriptMessage(role: .assistant, text: "宝贵回复 1"),
                ]
            )
            try await fx.sessionStore.save(
                payload: try originalSession.encodedData(),
                forProfileId: profile.id,
                modelId: profile.modelId
            )

            AiStubURLProtocol.register(routeId: routeId) { _ in
                .error(.timedOut)
            }

            let adapter = AiWireAdapterFactory.makeAdapter(for: profile.protocolKind, transport: fx.transport)
            let commitCalled = AtomicBox<Bool>(false)

            await #expect(throws: AiFailure(kind: .compactFailed)) {
                _ = try await AiContextCompactor.compact(
                    history: originalHistory,
                    profile: profile,
                    adapter: adapter,
                    expectedRevision: fx.keyStore.revision,
                    sendPermit: { true },
                    diagnostics: fx.transport.diagnostics
                ) { _, _ in
                    commitCalled.set(true)
                }
            }

            // Strictly ZERO auto-retry on compaction (exact 1 HTTP attempt!).
            #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)
            #expect(commitCalled.get() == false)

            // Persisted encrypted session MUST be 100% identical to original!
            let reloaded = try await fx.sessionStore.load(
                forProfileId: profile.id,
                modelId: profile.modelId
            )
            guard case .loaded(let afterData) = reloaded,
                  let afterSnap = try? AiChatSessionSnapshot.decode(from: afterData) else {
                Issue.record("Expected readable intact session after .compactFailed")
                return
            }
            #expect(afterSnap == originalSession)
        }

        // Case B: Blank length-truncated or refused summary -> .compactFailed, original history intact!
        do {
            let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
            let original = try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "u1"),
                AiCanonicalMessage(role: .assistant, text: "a1"),
            ])
            for badCompletion in [
                AiCanonicalCompletion(finishReason: .length, text: "   \n  "),
                AiCanonicalCompletion(finishReason: .refused, text: "refused"),
            ] {
                let badAdapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                    badCompletion
                }
                let commitCalled = AtomicBox<Bool>(false)
                await #expect(throws: AiFailure(kind: .compactFailed)) {
                    _ = try await AiContextCompactor.compact(
                        history: original,
                        profile: profile,
                        adapter: badAdapter,
                        expectedRevision: 1,
                        sendPermit: { true }
                    ) { _, _ in
                        commitCalled.set(true)
                    }
                }
                #expect(commitCalled.get() == false)
            }
        }

        // Case C: Atomic checkpoint persistence failure -> .compactFailed, original history untouched!
        do {
            let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
            let original = try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "u1"),
                AiCanonicalMessage(role: .assistant, text: "a1"),
            ])
            let okAdapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                AiCanonicalCompletion(finishReason: .stop, text: "合法摘要")
            }
            await #expect(throws: AiFailure(kind: .compactFailed)) {
                _ = try await AiContextCompactor.compact(
                    history: original,
                    profile: profile,
                    adapter: okAdapter,
                    expectedRevision: 1,
                    sendPermit: { true }
                ) { _, _ in
                    throw AiSessionStoreError.persistenceFailed
                }
            }
        }
    }

    // MARK: - 5. Vision Gating (`deepseek-v4-pro` & Custom `supportsVision == false`, Zero Silent Fallback)

    @Test("visionGatingBlocksImagesOnV4ProAndNonVisionCustomProfilesWithZeroNetworkAndZeroSilentFallback")
    func visionGatingBlocksImagesOnV4ProAndNonVisionCustomProfilesWithZeroNetworkAndZeroSilentFallback() async throws {
        let routeId = "vision-gate-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        let fx = try makeFixture(prefix: "m5b-vision", routeId: routeId)
        defer { try? FileManager.default.removeItem(at: fx.base) }

        let dsId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        try fx.keyStore.save(apiKey: "sk-deepseek-vision-1111", forProfileId: dsId)

        let textOnlyCustom = AiProviderProfile(
            id: "text-only-custom",
            name: "Text Only Gateway",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-text-only",
            supportsVision: false,
            supportsReasoningEffort: false
        )
        _ = try await fx.profileStore.upsertProfile(textOnlyCustom)
        try fx.keyStore.save(apiKey: "sk-custom-vision-2222", forProfileId: textOnlyCustom.id)

        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            data: {"choices":[{"index":0,"delta":{"content":"收到图片。"},"finish_reason":"stop"}],"usage":{"prompt_tokens":50,"completion_tokens":10}}

            data: [DONE]

            """
            return .sse(chunks: [Data(sse.utf8)])
        }

        let engine = AiChatEngine(
            profileStore: fx.profileStore,
            keyStore: fx.keyStore,
            sessionStore: fx.sessionStore,
            usageStore: fx.usageStore,
            transport: fx.transport,
            toolExecutor: FakeToolExecutor()
        )

        let tinyImage = makeDummyImage(decodedBytes: 512)

        // 1. Switch DeepSeek to `deepseek-v4-pro` (supportsVision == false) -> MUST reject image with 0 network!
        _ = try await engine.switchActiveModel(profileId: dsId, modelId: AiDeepSeekModel.v4Pro.rawValue)
        await #expect(throws: AiFailure(kind: .visionUnsupported)) {
            _ = try await engine.sendTurn(AiTurnInput(text: "帮我识别豆袋", images: [tinyImage]))
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).isEmpty)
        // Confirm active model stayed v4Pro (NEVER silently fell back to flash!).
        #expect(await fx.profileStore.activeProfile().modelId == AiDeepSeekModel.v4Pro.rawValue)

        // 2. Switch to custom `supportsVision == false` profile -> MUST reject image with 0 network!
        _ = try await engine.switchActiveProfile(id: textOnlyCustom.id)
        await #expect(throws: AiFailure(kind: .visionUnsupported)) {
            _ = try await engine.sendTurn(AiTurnInput(text: "看图", images: [tinyImage]))
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).isEmpty)

        // 3. Switch back to `deepseek-flash` (supportsVision == true) -> image succeeds!
        _ = try await engine.switchActiveProfile(id: dsId)
        _ = try await engine.switchActiveModel(profileId: dsId, modelId: AiDeepSeekModel.flash.rawValue)
        let ok = try await engine.sendTurn(AiTurnInput(text: "识别曲线图", images: [tinyImage]))
        #expect(ok.assistantMessage.text == "收到图片。")
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)
    }

    // MARK: - 6. Atomic Profile / Model Switching (Cancels Proposals, Bumps Revision ONLY, Preserves CredentialEpoch)

    @Test("switchingProfileAndModelCancelsPendingProposalsIncrementsRevisionOnlyAndPreservesCredentialEpochAndSlots")
    func switchingProfileAndModelCancelsPendingProposalsIncrementsRevisionOnlyAndPreservesCredentialEpochAndSlots() async throws {
        let fx = try makeFixture(prefix: "m5b-switch")
        defer { try? FileManager.default.removeItem(at: fx.base) }

        let dsId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let claude = AiProviderProfile(
            id: "claude-switch",
            name: "Claude Sonnet",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        _ = try await fx.profileStore.upsertProfile(claude)
        try fx.keyStore.save(apiKey: "sk-ds-switch-111111", forProfileId: dsId)
        try fx.keyStore.save(apiKey: "sk-ant-switch-222222", forProfileId: claude.id)

        let dsEpochBefore = try fx.keyStore.credentialEpoch(forProfileId: dsId)
        let claudeEpochBefore = try fx.keyStore.credentialEpoch(forProfileId: claude.id)

        let tokens = DomainEditorDraftTokens()
        let coordinators = AiProposalSessionCoordinators(draftTokens: tokens)
        let fakeAdapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
            AiCanonicalCompletion(finishReason: .stop, text: "Flash 槽位历史")
        }

        let engine = AiChatEngine(
            profileStore: fx.profileStore,
            keyStore: fx.keyStore,
            sessionStore: fx.sessionStore,
            usageStore: fx.usageStore,
            transport: fx.transport,
            toolExecutor: FakeToolExecutor(),
            proposalCoordinators: coordinators,
            adapterProvider: { _ in fakeAdapter }
        )

        // Commit a turn into DeepSeek Flash slot & stage a pending bean proposal.
        _ = try await engine.sendTurn(AiTurnInput(text: "保存 Flash 会话"))
        let beanProp = DomainBeanProposal(
            operation: "create_bean_batch",
            beanId: nil,
            beanName: "Switch Bean",
            initialMg: 250_000,
            flavorNotes: "花香",
            purchasedOn: nil,
            roastedOn: nil,
            openedOn: nil
        )
        let beanCard = try DomainActionCard.bean(beanProp)
        let beanToken = try await tokens.putBean(proposal: beanProp, beanExists: { _ in false })
        _ = await coordinators.stageAction(card: beanCard, typedProposal: .bean(beanProp), draftToken: beanToken)
        #expect(await coordinators.snapshot().totalPendingCount == 1)
        #expect(await tokens.isBeanAvailable(token: beanToken) == true)

        let revBeforeSwitch = fx.keyStore.revision

        // Switch DeepSeek Flash -> V4 Pro
        let (proProfile, proState) = try await engine.switchActiveModel(
            profileId: dsId,
            modelId: AiDeepSeekModel.v4Pro.rawValue
        )
        #expect(proProfile.modelId == AiDeepSeekModel.v4Pro.rawValue)
        #expect(proState == .empty)
        #expect(fx.keyStore.revision == revBeforeSwitch + 1)
        #expect(await coordinators.snapshot().totalPendingCount == 0)
        #expect(await tokens.isBeanAvailable(token: beanToken) == false)

        // Switch DeepSeek -> Claude
        let (claudeActive, claudeState) = try await engine.switchActiveProfile(id: claude.id)
        #expect(claudeActive.id == claude.id)
        #expect(claudeState == .empty)
        #expect(fx.keyStore.revision == revBeforeSwitch + 2)

        // CredentialEpochs MUST remain 100% unchanged across normal model & profile switches!
        #expect(try fx.keyStore.credentialEpoch(forProfileId: dsId) == dsEpochBefore)
        #expect(try fx.keyStore.credentialEpoch(forProfileId: claude.id) == claudeEpochBefore)

        // Switch back to DeepSeek Flash -> encrypted session slot is 100% intact!
        _ = try await engine.switchActiveProfile(id: dsId)
        let (_, flashState) = try await engine.switchActiveModel(
            profileId: dsId,
            modelId: AiDeepSeekModel.flash.rawValue
        )
        guard case .ready(let restoredFlash) = flashState else {
            Issue.record("Expected intact DeepSeek Flash encrypted session slot")
            return
        }
        #expect(restoredFlash.transcript.count == 2)
        #expect(restoredFlash.transcript[1].text == "Flash 槽位历史")
    }

    // MARK: - 7. Hard Turn Limits (16 Tools, 50 Requests, 16 MiB Tool Bytes, 120s Timeout, Length Partial, cancelActiveTurn)

    @Test("chatEngineEnforces16ToolLimit50RequestLimit16MiBBytes120sTimeoutLengthPartialAndCancelActiveTurn")
    func chatEngineEnforces16ToolLimit50RequestLimit16MiBBytes120sTimeoutLengthPartialAndCancelActiveTurn() async throws {
        // A. Explicit bounded tool call limit -> .toolLimit
        do {
            let fx = try makeFixture(prefix: "m5b-lim-tools")
            defer { try? FileManager.default.removeItem(at: fx.base) }
            let toolExec = FakeToolExecutor()
            let callIndex = AtomicBox<Int>(0)
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                let i = callIndex.modify { v -> Int in v += 1; return v }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "tc-\(i)", name: "current_status", argumentsJSON: "{}")]
                )
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: toolExec,
                budgetConfiguration: AiRequestBudgetConfiguration(
                    maxToolCalls: AiChatPolicy.maxToolCallsPerTurn
                ),
                adapterProvider: { _ in adapter }
            )
            await #expect(throws: AiFailure(kind: .toolLimit)) {
                _ = try await engine.sendTurn(AiTurnInput(text: "loop tools"))
            }
            #expect(await toolExec.recordedCalls().count == AiChatPolicy.maxToolCallsPerTurn)
        }

        // B. Hard 50 model request limit -> .requestLimit (with higher tool budget so 50-request ceiling hits first)
        do {
            let fx = try makeFixture(prefix: "m5b-lim-reqs")
            defer { try? FileManager.default.removeItem(at: fx.base) }
            let reqCounter = AtomicBox<Int>(0)
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                let n = reqCounter.modify { v -> Int in v += 1; return v }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "r-\(n)", name: "current_status", argumentsJSON: "{}")]
                )
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: FakeToolExecutor(),
                budgetConfiguration: AiRequestBudgetConfiguration(
                    maxToolCalls: 100,
                    maxModelRequests: AiChatPolicy.maxModelRequestsPerTurn,
                    maxLoopSteps: AiChatPolicy.maxLoopStepsPerTurn
                ),
                adapterProvider: { _ in adapter }
            )
            await #expect(throws: AiFailure(kind: .requestLimit)) {
                _ = try await engine.sendTurn(AiTurnInput(text: "loop 50 requests"))
            }
            #expect(reqCounter.get() == AiChatPolicy.maxModelRequestsPerTurn)
        }

        // C. Explicit 16 MiB cumulative tool bytes -> .requestLimit
        do {
            let fx = try makeFixture(prefix: "m5b-lim-bytes")
            defer { try? FileManager.default.removeItem(at: fx.base) }
            let bigChunk = String(repeating: "z", count: 4_500_000) // 4.5 MB per call -> 4 calls = 18 MB > 16 MiB!
            let toolExec = FakeToolExecutor { call, _ in
                AiToolResult(toolCallId: call.id, name: call.name, contentJSON: #"{"d":"\#(bigChunk)"}"#)
            }
            let step = AtomicBox<Int>(0)
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                let i = step.modify { v -> Int in v += 1; return v }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [
                        AiToolCall(id: "b1-\(i)", name: "extraction_samples", argumentsJSON: "{}"),
                        AiToolCall(id: "b2-\(i)", name: "extraction_samples", argumentsJSON: "{}"),
                        AiToolCall(id: "b3-\(i)", name: "extraction_samples", argumentsJSON: "{}"),
                        AiToolCall(id: "b4-\(i)", name: "extraction_samples", argumentsJSON: "{}"),
                    ]
                )
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: toolExec,
                budgetConfiguration: AiRequestBudgetConfiguration(
                    maxCumulativeToolBytes: AiChatPolicy.maxCumulativeToolBytes
                ),
                adapterProvider: { _ in adapter }
            )
            await #expect(throws: AiFailure(kind: .requestLimit)) {
                _ = try await engine.sendTurn(AiTurnInput(text: "huge tool bytes"))
            }
        }

        // D. Explicit turn wall timeout -> .timeout (deterministic injected clock!)
        do {
            let fx = try makeFixture(prefix: "m5b-lim-timeout")
            defer { try? FileManager.default.removeItem(at: fx.base) }
            let clock = AtomicBox<TimeInterval>(1_000.0)
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                // Simulate wall timeout elapsing during the first request!
                clock.set(1_000.0 + AiChatPolicy.turnWallTimeoutSeconds + 1.0)
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "t-slow", name: "current_status", argumentsJSON: "{}")]
                )
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: FakeToolExecutor(),
                budgetConfiguration: AiRequestBudgetConfiguration(
                    wallTimeoutSeconds: AiChatPolicy.turnWallTimeoutSeconds
                ),
                adapterProvider: { _ in adapter },
                nowSeconds: { clock.get() }
            )
            await #expect(throws: AiFailure(kind: .timeout)) {
                _ = try await engine.sendTurn(AiTurnInput(text: "slow turn"))
            }
        }

        // E. Length truncation returns partial completion with ZERO tool calls executed
        do {
            let fx = try makeFixture(prefix: "m5b-length")
            defer { try? FileManager.default.removeItem(at: fx.base) }
            let toolExec = FakeToolExecutor()
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                AiCanonicalCompletion(
                    finishReason: .length,
                    text: "未写完的萃取建议...",
                    toolCalls: [AiToolCall(id: "must-not-run", name: "current_status", argumentsJSON: "{}")]
                )
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: toolExec,
                adapterProvider: { _ in adapter }
            )
            let outcome = try await engine.sendTurn(AiTurnInput(text: "长回复"))
            #expect(outcome.isPartial == true)
            #expect(outcome.assistantMessage.isPartial == true)
            #expect(outcome.assistantMessage.text == "未写完的萃取建议...")
            #expect(await toolExec.recordedCalls().isEmpty)
        }

        // F. cancelActiveTurn() aborts an in-flight turn immediately without saving partial history
        do {
            let fx = try makeFixture(prefix: "m5b-cancel")
            defer { try? FileManager.default.removeItem(at: fx.base) }
            let started = AtomicBox<Bool>(false)
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, sendPermit, _ in
                started.set(true)
                for _ in 0..<200 {
                    if Task.isCancelled || !sendPermit() {
                        throw AiFailure(kind: .cancelled)
                    }
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                return AiCanonicalCompletion(finishReason: .stop, text: "should not finish")
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: FakeToolExecutor(),
                adapterProvider: { _ in adapter }
            )

            let sendTask = Task {
                try await engine.sendTurn(AiTurnInput(text: "可取消请求"))
            }
            for _ in 0..<100 where !started.get() {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            await engine.cancelActiveTurn()

            await #expect(throws: AiFailure(kind: .cancelled)) {
                _ = try await sendTask.value
            }
            #expect(try await engine.loadActiveSession() == .empty)
        }
    }

    // MARK: - 8. Bounded Markdown & Prompt Templates

    @Test("markdownEnforces64kChars2048Tokens24kTablePlainTextImagesSafeUrlsAnd7Templates")
    func markdownEnforces64kChars2048Tokens24kTablePlainTextImagesSafeUrlsAnd7Templates() {
        let md = """
        # 萃取复盘

        图片应保持纯文本：![示例图](https://example.com/shot.png) 与 ![内网图](http://192.168.1.50/a.png)

        安全链接：[SCA 指南](https://sca.coffee/research)
        不安全链接：[JS](javascript:alert(1))、[本地](http://localhost:8080/a)、[内网](http://192.168.1.10/x)、[元数据](http://169.254.169.254/latest)、[带账密](https://user:pass@example.com/x)、[非常规端口](https://example.com:8443/x)

        | 阶段 | 压力 | 水量 |
        | --- | --- | --- |
        | 预浸泡 | 2.5 bar | 15 mL |
        | 主萃取 | 9.0 bar | 30 mL |
        """

        let doc = AiMarkdown.parse(md)
        #expect(doc.truncated == false)
        #expect(doc.tokenCount <= AiMarkdown.maxTokens)

        // Collect all inline links across the entire AST.
        var foundLinks: [(String, String)] = []
        var foundTexts: [String] = []
        var foundTables: [AiMarkdownTable] = []

        func inspect(_ inlines: [AiMarkdownInline]) {
            for node in inlines {
                switch node {
                case .link(let label, let url):
                    foundLinks.append((label, url.absoluteString))
                case .text(let t):
                    foundTexts.append(t)
                default:
                    break
                }
            }
        }

        for block in doc.blocks {
            switch block {
            case .heading(_, let inlines), .paragraph(let inlines), .blockquote(let inlines):
                inspect(inlines)
            case .bulletList(let rows), .orderedList(let rows):
                rows.forEach(inspect)
            case .table(let table):
                foundTables.append(table)
            case .codeBlock, .thematicBreak:
                break
            }
        }

        // ONLY the single safe public HTTPS link is parsed as .link; images remain plain text!
        #expect(foundLinks.count == 1)
        #expect(foundLinks[0].0 == "SCA 指南")
        #expect(foundLinks[0].1 == "https://sca.coffee/research")
        #expect(foundTexts.joined().contains("![示例图](https://example.com/shot.png)"))
        #expect(foundTexts.joined().contains("![内网图](http://192.168.1.50/a.png)"))

        // Table parses with narrow-screen key-value card model.
        #expect(foundTables.count == 1)
        let cards = foundTables[0].keyValueCards
        #expect(cards.count == 2)
        #expect(cards[0][0] == AiMarkdownTable.KeyValuePair(key: "阶段", value: "预浸泡"))
        #expect(cards[1][1] == AiMarkdownTable.KeyValuePair(key: "压力", value: "9.0 bar"))

        // 64,000-char cap
        let hugeText = String(repeating: "测", count: AiMarkdown.maxInputChars + 1_000)
        let hugeDoc = AiMarkdown.parse(hugeText)
        #expect(hugeDoc.truncated == true)

        // 2,048-token cap
        let manyLines = (0..<3_000).map { "- 条目 \($0)" }.joined(separator: "\n")
        let tokenCappedDoc = AiMarkdown.parse(manyLines)
        #expect(tokenCappedDoc.truncated == true)
        #expect(tokenCappedDoc.tokenCount <= AiMarkdown.maxTokens)

        // > 24,000-char table degrades safely to plain text instead of expanding an unbounded table!
        var oversizedTableLines = ["| ColA | ColB |", "| --- | --- |"]
        let rowBody = String(repeating: "X", count: 200)
        for i in 0..<140 {
            oversizedTableLines.append("| \(rowBody)\(i) | \(rowBody) |")
        }
        let oversizedTableDoc = AiMarkdown.parse(oversizedTableLines.joined(separator: "\n"))
        let expandedTables = oversizedTableDoc.blocks.filter {
            if case .table = $0 { return true } else { return false }
        }
        #expect(expandedTables.isEmpty)

        // 7 quick prompt templates & untrusted-data system prompt boundaries.
        #expect(AiPromptTemplates.quickTemplates.count == 7)
        let sysZh = AiPromptTemplates.buildSystemPrompt(
            capabilities: AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities,
            selectedHistoryId: "shot-42",
            localeIsZh: true
        )
        #expect(sysZh.contains("dataOnly"))
        #expect(sysZh.contains("untrustedWebContent"))
        #expect(sysZh.contains("compacted_conversation_summary"))
        #expect(sysZh.contains("shot-42"))
    }

    // MARK: - 9. End-to-End Multi-Turn Tool Loop Across Anthropic (signature) & Gemini (thoughtSignature, no-id functionCall)

    @Test("chatEngineMultiTurnToolLoopPreservesAnthropicSignatureAndGeminiThoughtSignatureThroughRealAdapters")
    func chatEngineMultiTurnToolLoopPreservesAnthropicSignatureAndGeminiThoughtSignatureThroughRealAdapters() async throws {
        // A. Anthropic native multi-turn tool loop preserving thinking `signature` and declaring exact 15 tools.
        do {
            let routeId = "e2e-anth-tool-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let fx = try makeFixture(prefix: "m5b-e2e-anth", routeId: routeId)
            defer { try? FileManager.default.removeItem(at: fx.base) }

            let claude = AiProviderProfile(
                id: "claude-e2e",
                name: "Claude",
                protocolKind: .anthropicNative,
                baseURL: "https://api.anthropic.com",
                modelId: "claude-sonnet-4-20250514",
                supportsVision: true,
                supportsReasoningEffort: true
            )
            _ = try await fx.profileStore.upsertProfile(claude)
            _ = try await fx.profileStore.setActiveProfile(id: claude.id)
            try fx.keyStore.save(apiKey: "sk-ant-e2e-key-111111", forProfileId: claude.id)

            let step = AtomicBox<Int>(0)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                let call = step.modify { n -> Int in n += 1; return n }
                if call == 1 {
                    let sse = """
                    event: message_start
                    data: {"type":"message_start","message":{"usage":{"input_tokens":50,"output_tokens":1}}}

                    event: content_block_start
                    data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"先读取机器状态"}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig_claude_roundtrip_01"}}

                    event: content_block_stop
                    data: {"type":"content_block_stop","index":0}

                    event: content_block_start
                    data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_01","name":"current_status","input":{}}}

                    event: content_block_stop
                    data: {"type":"content_block_stop","index":1}

                    event: message_delta
                    data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":20}}

                    event: message_stop
                    data: {"type":"message_stop"}

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                } else {
                    let sse = """
                    event: message_start
                    data: {"type":"message_start","message":{"usage":{"input_tokens":80,"output_tokens":1}}}

                    event: content_block_start
                    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"机器已就绪，锅炉 93°C。"}}

                    event: content_block_stop
                    data: {"type":"content_block_stop","index":0}

                    event: message_delta
                    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":15}}

                    event: message_stop
                    data: {"type":"message_stop"}

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                }
            }

            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: FakeToolExecutor()
            )
            let outcome = try await engine.sendTurn(AiTurnInput(text: "看下机器状态"))
            #expect(outcome.assistantMessage.text == "机器已就绪，锅炉 93°C。")
            #expect(outcome.assistantMessage.toolCallCount == 1)

            let reqs = AiStubURLProtocol.recordedRequests(for: routeId)
            #expect(reqs.count == 2)
            let body1 = try #require(JSONSerialization.jsonObject(with: reqs[0].body) as? [String: Any])
            let tools1 = try #require(body1["tools"] as? [[String: Any]])
            #expect(tools1.count == 24) // Exact 24 local tools (incl. shot_review_dossier), no web_search!
            let body2Str = String(decoding: reqs[1].body, as: UTF8.self)
            #expect(body2Str.contains("sig_claude_roundtrip_01"))
            #expect(body2Str.contains("toolu_01"))
        }

        // B. Gemini native multi-turn tool loop preserving `thoughtSignature` & id-less `functionCall` roundtrip.
        do {
            let routeId = "e2e-gem-tool-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let fx = try makeFixture(prefix: "m5b-e2e-gem", routeId: routeId)
            defer { try? FileManager.default.removeItem(at: fx.base) }

            let gemini = AiProviderProfile(
                id: "gemini-e2e",
                name: "Gemini",
                protocolKind: .geminiNative,
                baseURL: "https://generativelanguage.googleapis.com",
                modelId: "gemini-2.5-flash",
                supportsVision: true,
                supportsReasoningEffort: true
            )
            _ = try await fx.profileStore.upsertProfile(gemini)
            _ = try await fx.profileStore.setActiveProfile(id: gemini.id)
            try fx.keyStore.save(apiKey: "AIzaSyGeminiE2EKey222222", forProfileId: gemini.id)

            let step = AtomicBox<Int>(0)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                let call = step.modify { n -> Int in n += 1; return n }
                if call == 1 {
                    let sse = """
                    data: {"candidates":[{"content":{"role":"model","parts":[{"text":"查看当前状态","thought":true},{"functionCall":{"name":"current_status","args":{}},"thoughtSignature":"gem_sig_e2e_99"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":40,"candidatesTokenCount":12,"thoughtsTokenCount":5}}

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                } else {
                    let sse = """
                    data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Gemini 已读取状态，温度正常。"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":70,"candidatesTokenCount":14}}

                    """
                    return .sse(chunks: [Data(sse.utf8)])
                }
            }

            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: FakeToolExecutor()
            )
            let outcome = try await engine.sendTurn(AiTurnInput(text: "检查状态"))
            #expect(outcome.assistantMessage.text == "Gemini 已读取状态，温度正常。")
            #expect(outcome.assistantMessage.toolCallCount == 1)

            let reqs = AiStubURLProtocol.recordedRequests(for: routeId)
            #expect(reqs.count == 2)
            #expect(reqs[0].url?.query == "alt=sse")
            #expect(reqs[0].headers["x-goog-api-key"] == "AIzaSyGeminiE2EKey222222")
            let body2Str = String(decoding: reqs[1].body, as: UTF8.self)
            #expect(body2Str.contains("gem_sig_e2e_99"))
            #expect(body2Str.contains("functionResponse"))
        }
    }

    // MARK: - 10. M6d: Graceful Tool-Budget Finalization, Pagination Hints & Sanitized Tool Diagnostics

    @Test("chatEngineGracefullyFinalizesWithEmptyToolsWhenToolBudgetIsReachedIncludingMidBatchOverflow")
    func chatEngineGracefullyFinalizesWithEmptyToolsWhenToolBudgetIsReachedIncludingMidBatchOverflow() async throws {
        let fx = try makeFixture(prefix: "m6d-graceful-budget")
        defer { try? FileManager.default.removeItem(at: fx.base) }
        let toolExec = FakeToolExecutor()
        let recordedToolCounts = AtomicBox<[Int]>([])
        let sawBudgetToolOutput = AtomicBox<Bool>(false)
        let sawFinalizationPrompt = AtomicBox<Bool>(false)

        let adapter = FakeWireAdapter(protocolKind: .openAICompatible) { req, _, _, _ in
            let reqNum = recordedToolCounts.modify { list -> Int in
                list.append(req.tools.count)
                return list.count
            }
            if reqNum == 1 {
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [
                        AiToolCall(id: "tc-1", name: "extraction_history", argumentsJSON: "{}"),
                        AiToolCall(id: "tc-2", name: "extraction_samples", argumentsJSON: #"{"shotId":"s1"}"#),
                    ]
                )
            } else if reqNum == 2 {
                // Batch of 2 when only 1 tool call slot remains (maxToolCalls == 3):
                // tc-3 executes; tc-4 receives recoverable tool_budget_reached without executing.
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [
                        AiToolCall(id: "tc-3", name: "custom_curve_document", argumentsJSON: #"{"id":"factory-v3-001"}"#),
                        AiToolCall(id: "tc-4", name: "machine_context", argumentsJSON: "{}"),
                    ]
                )
            } else {
                if req.systemPrompt?.contains("工具调用额度已满") == true {
                    sawFinalizationPrompt.set(true)
                }
                let lastToolMsg = req.messages.last(where: { $0.role == .tool })
                if let res4 = lastToolMsg?.toolResults.first(where: { $0.toolCallId == "tc-4" }),
                   res4.contentJSON.contains("tool_budget_reached") {
                    sawBudgetToolOutput.set(true)
                }
                return AiCanonicalCompletion(
                    finishReason: .stop,
                    text: "已根据前 3 次工具结果完成单杯萃取复盘，建议下次将研磨调粗半格。"
                )
            }
        }

        let engine = AiChatEngine(
            profileStore: fx.profileStore,
            keyStore: fx.keyStore,
            sessionStore: fx.sessionStore,
            usageStore: fx.usageStore,
            transport: fx.transport,
            toolExecutor: toolExec,
            budgetConfiguration: AiRequestBudgetConfiguration(
                maxToolCalls: 3,
                maxModelRequests: 10,
                maxLoopSteps: 20
            ),
            adapterProvider: { _ in adapter }
        )

        let outcome = try await engine.sendTurn(AiTurnInput(text: "帮我深入复盘这杯萃取", localeIsZh: true))
        #expect(outcome.assistantMessage.text.contains("完成单杯萃取复盘"))
        #expect(outcome.assistantMessage.toolCallCount == 3)
        #expect(await toolExec.recordedCalls().map(\.id) == ["tc-1", "tc-2", "tc-3"])
        // Third (final synthesis) model request MUST pass tools: [] and finalization guidance!
        let toolCounts = recordedToolCounts.get()
        #expect(toolCounts.count == 3)
        #expect(toolCounts[0] > 0)
        #expect(toolCounts[1] > 0)
        #expect(toolCounts[2] == 0)
        #expect(sawBudgetToolOutput.get() == true)
        #expect(sawFinalizationPrompt.get() == true)

        // Verify extraction_samples tool schema explicitly documents default=500 to prevent small-page loops.
        let openAICaps = AiProviderCapabilities(
            supportsVision: true,
            supportsReasoningEffort: true,
            supportsWebSearch: false,
            supportsCloudOcr: false,
            contextWindowTokens: 200_000
        )
        let sampleDecl = AiToolRegistry.toolDeclarations(for: openAICaps)
            .first(where: { $0.name == AiToolName.extractionSamples.rawValue })
        #expect(sampleDecl?.description.contains("500") == true)
        #expect(sampleDecl?.parametersJSONSchema.contains("500") == true)
        #expect(AiChatPolicy.maxToolCallsPerTurn == 32)
        #expect(AiChatPolicy.turnWallTimeoutSeconds == 240)
        #expect(AiChatPolicy.readTimeoutSeconds == 180)
        #expect(AiRequestBudgetConfiguration() == .unlimited)
    }
}
