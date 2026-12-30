import Foundation
import Testing
@testable import HoyiAI
import HoyiData

@Suite("M5b Task 3: Four Native Wire-Protocol Adapters, SSRF Firewall, No-Redirect Transport & Strict SSE")
struct M5bTransportAndFourProtocolsTests {
    private func makeSandbox() throws -> (base: URL, sandbox: StorageSandbox, keyStore: AiKeyStore) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("m5b-transport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let keyStore = AiKeyStore(vault: InMemoryCredentialVault(), preferencesDirectory: sandbox.preferencesDirectory)
        return (base, sandbox, keyStore)
    }

    private func makeTransport(
        keyStore: AiKeyStore,
        routeId: String,
        retryDelaysRecorded: AtomicBox<[UInt64]>? = nil
    ) -> AiSafeTransport {
        let retryPolicy = AiRetryPolicy(
            sleepNanoseconds: { ns in
                retryDelaysRecorded?.modify { $0.append(ns) }
                try Task.checkCancellation()
            }
        )
        return AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: retryPolicy
        )
    }

    // MARK: - 1. SSRF Firewall & Endpoint Policy

    @Test("endpointPolicyEnforcesHardcodedDeepSeekHttpsOnlyCloudSsrfBlockAndOptInLanHttp")
    func endpointPolicyEnforcesHardcodedDeepSeekHttpsOnlyCloudSsrfBlockAndOptInLanHttp() throws {
        // DeepSeek rejects ANY custom base URL and always resolves exact official HTTPS URL.
        #expect(throws: AiFailure(kind: .endpointBlocked)) {
            _ = try AiEndpointPolicy.validateCustomBaseURL(
                "https://proxy.example.com/v1",
                protocolKind: .deepseekOfficial,
                allowLocalNetworkHTTP: false
            )
        }
        let dsProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        #expect(try AiEndpointPolicy.resolveChatURL(for: dsProfile).absoluteString == "https://api.deepseek.com/chat/completions")

        // Unconditionally blocked across ALL protocols & ALL flags: metadata / link-local / unspecified / public HTTP / userinfo / query / fragment.
        let alwaysBlocked = [
            "http://example.com/v1",
            "http://169.254.169.254/v1",
            "https://169.254.169.254/v1",
            "http://[::ffff:169.254.169.254]/v1",
            "http://2852039166/v1",
            "http://169.254.0.1/v1",
            "https://169.254.255.254/v1",
            "http://[fe80::1]/v1",
            "https://[fe80::1]/v1",
            "http://0.0.0.0:11434/v1",
            "https://0.0.0.0/v1",
            "http://[::]:11434/v1",
            "https://user:pass@api.openai.com/v1",
            "https://api.openai.com/v1?key=leak",
            "https://api.openai.com/v1#frag",
            "ftp://api.openai.com/v1",
        ]
        for raw in alwaysBlocked {
            for proto in AiProviderProtocol.allCases {
                for allowLan in [false, true] {
                    #expect(throws: AiFailure(kind: .endpointBlocked)) {
                        _ = try AiEndpointPolicy.validateCustomBaseURL(
                            raw,
                            protocolKind: proto,
                            allowLocalNetworkHTTP: allowLan
                        )
                    }
                }
            }
        }

        // Loopback & LAN HTTP rejected on Anthropic, Gemini, and OpenAI-compatible with allowLocalNetworkHTTP == false.
        let lanCandidates = [
            "http://localhost:11434/v1",
            "http://127.0.0.1:11434/v1",
            "http://[::1]:11434/v1",
            "http://192.168.1.50:1234/v1",
            "http://10.0.1.20:11434/v1",
            "http://172.16.8.9:11434/v1",
            "http://mac-studio.local:11434/v1",
        ]
        for raw in lanCandidates {
            #expect(throws: AiFailure(kind: .endpointBlocked)) {
                _ = try AiEndpointPolicy.validateCustomBaseURL(raw, protocolKind: .openAICompatible, allowLocalNetworkHTTP: false)
            }
            #expect(throws: AiFailure(kind: .endpointBlocked)) {
                _ = try AiEndpointPolicy.validateCustomBaseURL(raw, protocolKind: .anthropicNative, allowLocalNetworkHTTP: true)
            }
            #expect(throws: AiFailure(kind: .endpointBlocked)) {
                _ = try AiEndpointPolicy.validateCustomBaseURL(raw, protocolKind: .geminiNative, allowLocalNetworkHTTP: true)
            }
            // Accepted ONLY on openAICompatible && allowLocalNetworkHTTP == true!
            let okURL = try AiEndpointPolicy.validateCustomBaseURL(raw, protocolKind: .openAICompatible, allowLocalNetworkHTTP: true)
            #expect(okURL.scheme == "http")
        }

        // Gemini rejects path-traversal or query-injecting modelId, and never embeds key in URL.
        let badGemini = AiProviderProfile(
            id: "gem-bad",
            name: "Gemini Bad",
            protocolKind: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com",
            modelId: "../v1/evil?key=abc",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        #expect(throws: AiFailure(kind: .endpointBlocked)) {
            _ = try AiEndpointPolicy.resolveChatURL(for: badGemini)
        }
    }

    // MARK: - 2. Empty-Key LAN Ollama, No-Redirect, Zero-Byte != 400, Closed-Set 400, Pre-Write 5x Retry

    @Test("lanOllamaEmptyKeyOmitsAuthorizationHeaderWhileEnforcingRevisionAndSendPermitAndCloudEnforcesKey")
    func lanOllamaEmptyKeyOmitsAuthorizationHeaderWhileEnforcingRevisionAndSendPermitAndCloudEnforcesKey() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let routeId = "lan-ollama-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        let ssePayload = """
        data: {"choices":[{"index":0,"delta":{"content":"你好，本地模型运行正常。"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":8}}

        data: [DONE]

        """
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [Data(ssePayload.utf8)])
        }

        let transport = makeTransport(keyStore: keyStore, routeId: routeId)
        let adapter = OpenAICompatibleAdapter(transport: transport)

        let ollamaProfile = AiProviderProfile(
            id: "ollama-local",
            name: "Local Ollama",
            protocolKind: .openAICompatible,
            baseURL: "http://192.168.1.50:11434/v1",
            modelId: "qwen2.5:14b",
            supportsVision: false,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: true
        )
        let req = AiCanonicalTurnRequest(
            profile: ollamaProfile,
            modelId: ollamaProfile.modelId,
            systemPrompt: nil,
            messages: [AiCanonicalMessage(role: .user, text: "hi")],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: 256
        )

        // 1. Empty Keychain slot succeeds cleanly and sends ZERO Authorization header!
        let rev0 = keyStore.revision
        let completion = try await adapter.streamTurn(req, expectedRevision: rev0, sendPermit: { true }, onEvent: { _ in })
        #expect(completion.finishReason == .stop)
        #expect(completion.text == "你好，本地模型运行正常。")

        let requests = AiStubURLProtocol.recordedRequests(for: routeId)
        #expect(requests.count == 1)
        #expect(requests[0].headers["Authorization"] == nil)
        #expect(requests[0].headers["authorization"] == nil)
        #expect(requests[0].url?.absoluteString == "http://192.168.1.50:11434/v1/chat/completions")

        // 2. Denied sendPermit blocks empty-key LAN request before network!
        await #expect(throws: AiFailure(kind: .cancelled)) {
            _ = try await adapter.streamTurn(req, expectedRevision: rev0, sendPermit: { false }, onEvent: { _ in })
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)

        // 3. Stale revision blocks empty-key LAN request before network!
        _ = keyStore.notifyActiveSelectionChanged()
        await #expect(throws: AiFailure(kind: .cancelled)) {
            _ = try await adapter.streamTurn(req, expectedRevision: rev0, sendPermit: { true }, onEvent: { _ in })
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)

        // 4. HTTPS cloud OpenAI profile with empty key MUST fail immediately with .key (zero network).
        let cloudProfile = AiProviderProfile(
            id: "cloud-openai",
            name: "OpenAI",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true,
            allowLocalNetworkHTTP: false
        )
        let cloudReq = AiCanonicalTurnRequest(
            profile: cloudProfile,
            modelId: cloudProfile.modelId,
            systemPrompt: nil,
            messages: [AiCanonicalMessage(role: .user, text: "hi")],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: 256
        )
        await #expect(throws: AiFailure(kind: .key)) {
            _ = try await adapter.streamTurn(cloudReq, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)
    }

    @Test("transportBlocksAllRedirectsReadsZeroBytesOnNon400Classifies400AndRetriesPreWriteUpTo5Times")
    func transportBlocksAllRedirectsReadsZeroBytesOnNon400Classifies400AndRetriesPreWriteUpTo5Times() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let dsProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        try keyStore.save(apiKey: "sk-deepseek-secret-987654", forProfileId: dsProfile.id)

        let req = AiCanonicalTurnRequest(
            profile: dsProfile,
            modelId: dsProfile.modelId,
            systemPrompt: nil,
            messages: [AiCanonicalMessage(role: .user, text: "ping")],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: 64
        )

        // 1. 301 / 302 / 307 redirects blocked, second host NEVER contacted.
        for code in [301, 302, 307] {
            let routeId = "redir-\(code)-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .redirect(statusCode: code, location: "https://evil-attacker.example.com/steal")
            }
            let adapter = DeepSeekOfficialAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            do {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
                Issue.record("Expected redirect \(code) to fail")
            } catch let failure as AiFailure {
                #expect(failure.kind == .redirectBlocked)
            }
            let recorded = AiStubURLProtocol.recordedRequests(for: routeId)
            #expect(recorded.count == 1)
            #expect(recorded.allSatisfy { $0.url?.host != "evil-attacker.example.com" })
        }

        // 2. HTTP 401/402/429/500 reads ZERO bytes and executes ZERO retries.
        let statusExpectations: [(Int, AiFailureKind)] = [
            (401, .auth),
            (402, .rateLimit),
            (429, .rateLimit),
            (500, .network),
        ]
        for (status, expectedKind) in statusExpectations {
            let routeId = "no-body-\(status)-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let bodyReadTriggered = AtomicBox(false)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .bodyReadTrap(statusCode: status) {
                    bodyReadTriggered.set(true)
                }
            }
            let transport = makeTransport(keyStore: keyStore, routeId: routeId)
            let adapter = DeepSeekOfficialAdapter(transport: transport)
            do {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
                Issue.record("Expected HTTP \(status) to fail")
            } catch let failure as AiFailure {
                #expect(failure.kind == expectedKind)
                #expect(failure.httpStatus == status)
            }
            // Wait slightly past trap timer to ensure delegate cancelled immediately before body arrived.
            try await Task.sleep(for: .milliseconds(190))
            #expect(bodyReadTriggered.get() == false)
            #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1) // 0 retries on any HTTP status!
        }

        // 3. HTTP 400 closed-set classification without leaking raw provider text.
        do {
            let routeId = "err400-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let rawSecretMessage = "INTERNAL_RAW_PROVIDER_BODY_NEVER_EXPOSE_999"
            let body400 = Data("""
            {"error":{"type":"invalid_request_error","code":"context_length_exceeded","param":"messages","message":"\(rawSecretMessage)"}}
            """.utf8)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .data(statusCode: 400, headers: ["Content-Type": "application/json"], body: body400)
            }
            let adapter = DeepSeekOfficialAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            do {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
                Issue.record("Expected HTTP 400 to fail")
            } catch let failure as AiFailure {
                #expect(failure.kind == .badRequest)
                #expect(failure.httpStatus == 400)
                #expect(failure.providerReason == .contextLengthExceeded)
                #expect(failure.providerParameter == .messages)
                #expect(!failure.description.contains(rawSecretMessage))
                #expect(!failure.userFacingMessageZh.contains(rawSecretMessage))
            }
        }

        // 4. Deeply nested HTTP 400 JSON (> 16 nesting depth) falls back cleanly to .unknown without crashing.
        let deepNested = Data((String(repeating: "[", count: 40) + String(repeating: "]", count: 40)).utf8)
        let deepParsed = AiHttpErrorPolicy.classifyBadRequestBody(deepNested)
        #expect(deepParsed.reason == .unknown)

        // 5. Pre-write connect failure retries up to 5 times (delays 1, 2, 4, 8, 16s = 6 total attempts),
        //    and aborts immediately if key/profile revision mutates mid-retry.
        do {
            let routeId = "retry5-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let delays = AtomicBox<[UInt64]>([])
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .error(.cannotConnectToHost)
            }
            let transport = makeTransport(keyStore: keyStore, routeId: routeId, retryDelaysRecorded: delays)
            let adapter = DeepSeekOfficialAdapter(transport: transport)
            do {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
                Issue.record("Expected connect failure after 5 retries")
            } catch let failure as AiFailure {
                #expect(failure.kind == .network)
            }
            #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 6) // 1 initial + 5 retries
            #expect(delays.get() == [1, 2, 4, 8, 16].map { UInt64($0) * 1_000_000_000 })
        }

        // 6. Key mutation during retry sleep cancels remaining retries immediately.
        do {
            let routeId = "retry-abort-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let attempts = AtomicBox(0)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                let n = attempts.modify { $0 += 1; return $0 }
                if n == 2 {
                    _ = keyStore.notifyActiveSelectionChanged()
                }
                return .error(.cannotConnectToHost)
            }
            let transport = makeTransport(keyStore: keyStore, routeId: routeId)
            let adapter = DeepSeekOfficialAdapter(transport: transport)
            let revBefore = keyStore.revision
            await #expect(throws: AiFailure(kind: .cancelled)) {
                _ = try await adapter.streamTurn(req, expectedRevision: revBefore, sendPermit: { true }, onEvent: { _ in })
            }
            #expect(attempts.get() == 2)
        }
    }

    // MARK: - 3. DeepSeek Official Native SSE, WebSearch, OCR & Isolated Files Client

    @Test("deepSeekOfficialStreamsReasoningToolsChecksDoneRefusalLengthAndAuxiliaryClients")
    func deepSeekOfficialStreamsReasoningToolsChecksDoneRefusalLengthAndAuxiliaryClients() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        try keyStore.save(apiKey: "sk-deepseek-official-key-1", forProfileId: profile.id)

        // 1. Happy path: reasoning + content + tool_calls + [DONE]
        do {
            let routeId = "ds-happy-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let chunks = [
                Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"分析\"}}]}\n\n".utf8),
                Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"建议\",\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"curves\",\"arguments\":\"{\\\"cat\"}}]}}]}\n\n".utf8),
                Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"egory\\\":\\\"light\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":25,\"completion_tokens_details\":{\"reasoning_tokens\":12}}}\n\n".utf8),
                Data("data: [DONE]\n\n".utf8),
            ]
            AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: chunks) }

            let adapter = DeepSeekOfficialAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(
                profile: profile,
                modelId: profile.modelId,
                systemPrompt: "sys",
                messages: [AiCanonicalMessage(role: .user, text: "看浅烘曲线")],
                tools: [AiCanonicalToolDeclaration(name: "curves", description: "list", parametersJSONSchema: #"{"type":"object"}"#)],
                thinkingEnabled: true,
                reasoningEffort: .max,
                maxTokens: 1024
            )
            let events = AtomicBox<[AiStreamEvent]>([])
            let completion = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }) { ev in
                events.modify { $0.append(ev) }
            }
            #expect(completion.finishReason == .toolCalls)
            #expect(completion.reasoningContent == "分析")
            #expect(completion.text == "建议")
            #expect(completion.toolCalls.count == 1)
            #expect(completion.toolCalls[0].id == "call_1")
            #expect(completion.toolCalls[0].name == "curves")
            #expect(completion.toolCalls[0].argumentsJSON == #"{"category":"light"}"#)
            #expect(completion.usage == AiTokenUsage(inputTokens: 100, outputTokens: 25, reasoningTokens: 12))

            // Verify outgoing wire payload contains thinking, reasoning_effort, safety_check: high
            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            let bodyObj = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
            #expect(bodyObj["safety_check"] as? String == "high")
            #expect(bodyObj["reasoning_effort"] as? String == "max")
            #expect((bodyObj["thinking"] as? [String: Any])?["type"] as? String == "enabled")
            #expect(sent.headers["Authorization"] == "Bearer sk-deepseek-official-key-1")
        }

        // 2. Missing [DONE] -> fails closed (.protocol)
        do {
            let routeId = "ds-nodone-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"half\"},\"finish_reason\":\"stop\"}]}\n\n".utf8)])
            }
            let adapter = DeepSeekOfficialAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 128)
            await #expect(throws: AiFailure(kind: .protocol)) {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            }
        }

        // 3. Refusal / content_filter preempts normal text
        do {
            let routeId = "ds-refuse-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [
                    Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"partial\",\"refusal\":\"policy\"},\"finish_reason\":\"content_filter\"}]}\n\n".utf8),
                    Data("data: [DONE]\n\n".utf8),
                ])
            }
            let adapter = DeepSeekOfficialAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 128)
            await #expect(throws: AiFailure(kind: .refused)) {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            }
        }

        // 4. finish_reason == length with partial tool call -> AiPartialCompletion with ZERO tool execution
        do {
            let routeId = "ds-length-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [
                    Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"截断前文本\",\"tool_calls\":[{\"index\":0,\"id\":\"call_trunc\",\"type\":\"function\",\"function\":{\"name\":\"curves\",\"arguments\":\"{\\\"broken\"}}]},\"finish_reason\":\"length\"}]}\n\n".utf8),
                    Data("data: [DONE]\n\n".utf8),
                ])
            }
            let adapter = DeepSeekOfficialAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 128)
            let result = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            #expect(result.finishReason == .length)
            #expect(result.toolCalls.isEmpty)
            #expect(result.partialCompletion?.text == "截断前文本")
        }

        // 5. AiWebSearch safeUrl & /v1/tools/search filtering
        #expect(AiWebSearch.safeUrl("https://example.com/coffee") != nil)
        #expect(AiWebSearch.safeUrl("http://127.0.0.1/admin") == nil)
        #expect(AiWebSearch.safeUrl("http://169.254.169.254/latest/meta-data") == nil)
        #expect(AiWebSearch.safeUrl("https://user:pass@example.com/") == nil)
        #expect(AiWebSearch.safeUrl("https://mac.local/x") == nil)
        #expect(AiWebSearch.safeUrl("https://example.com:8443/x") == nil)

        do {
            let routeId = "ds-search-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let searchBody = Data("""
            {"results":[
              {"title":"Safe Guide","url":"https://coffee.example.org/guide","snippet":"93C extraction"},
              {"title":"Bad SSRF","url":"http://169.254.169.254/meta","snippet":"drop me"}
            ]}
            """.utf8)
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .data(statusCode: 200, headers: ["Content-Type": "application/json"], body: searchBody)
            }
            let client = AiWebSearchClient(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let hits = try await client.search(query: "espresso", profileId: profile.id, expectedRevision: keyStore.revision, sendPermit: { true })
            #expect(hits.count == 1)
            #expect(hits[0].url == "https://coffee.example.org/guide")
            #expect(AiStubURLProtocol.recordedRequests(for: routeId).first?.url?.absoluteString == "https://api.deepseek.com/v1/tools/search")
        }

        // 6. AiDocumentOcrClient uses generic document.<ext> and /v1/tools/ocr (0 retries)
        do {
            let routeId = "ds-ocr-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .data(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"text":"Page 1 recipe","pages":1,"incomplete":false}"#.utf8))
            }
            let ocr = AiDocumentOcrClient(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let ocrResult = try await ocr.recognizeDocument(
                data: Data("%PDF-1.4\n...".utf8),
                fileExtension: "pdf",
                profileId: profile.id,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            #expect(ocrResult.text == "Page 1 recipe")
            #expect(ocrResult.pages == 1)
            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            #expect(sent.url?.absoluteString == "https://api.deepseek.com/v1/tools/ocr")
            let bodyText = String(decoding: sent.body, as: UTF8.self)
            #expect(bodyText.contains("filename=\"document.pdf\""))
            #expect(bodyText.contains("text_recognition"))
        }

        // 7. Isolated AiDocumentUploadClient targets /files with rich_layout_recognition & 86400s
        do {
            let routeId = "ds-files-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .data(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"id":"file-xyz-123"}"#.utf8))
            }
            let uploader = AiDocumentUploadClient(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let fileId = try await uploader.uploadDocument(
                data: Data("%PDF-1.4\n...".utf8),
                fileExtension: "pdf",
                profileId: profile.id,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            #expect(fileId == "file-xyz-123")
            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            #expect(sent.url?.absoluteString == "https://api.deepseek.com/files")
            let bodyText = String(decoding: sent.body, as: UTF8.self)
            #expect(bodyText.contains("rich_layout_recognition"))
            #expect(bodyText.contains("86400"))
        }
    }

    // MARK: - 4. OpenAI-Compatible Native SSE

    @Test("openAICompatibleReassemblesToolCallsSupportsReasoningVariantsImageUrlAndStrictDone")
    func openAICompatibleReassemblesToolCallsSupportsReasoningVariantsImageUrlAndStrictDone() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let profile = AiProviderProfile(
            id: "openrouter-1",
            name: "OpenRouter",
            protocolKind: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            modelId: "openai/gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        try keyStore.save(apiKey: "sk-or-v1-test-key-123456", forProfileId: profile.id)

        let routeId = "oai-happy-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let chunks = [
            Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning\":\"step1 \"}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"step2\"}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"done\",\"tool_calls\":[{\"index\":0,\"id\":\"tc_0\",\"type\":\"function\",\"function\":{\"name\":\"bean_inventory\",\"arguments\":\"{\"}}]}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"}\" }}]},\"finish_reason\":\"tool_calls\"}]}\n\n".utf8),
            Data("data: [DONE]\n\n".utf8),
        ]
        AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: chunks) }

        let adapter = OpenAICompatibleAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
        let req = AiCanonicalTurnRequest(
            profile: profile,
            modelId: profile.modelId,
            systemPrompt: "sys",
            messages: [
                AiCanonicalMessage(
                    role: .user,
                    text: "look",
                    images: [AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AAAA")]
                ),
            ],
            tools: [AiCanonicalToolDeclaration(name: "bean_inventory", description: "beans", parametersJSONSchema: #"{"type":"object"}"#)],
            thinkingEnabled: true,
            reasoningEffort: .high,
            maxTokens: 512
        )
        let completion = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        #expect(completion.finishReason == .toolCalls)
        #expect(completion.reasoningContent == "step1 step2")
        #expect(completion.text == "done")
        #expect(completion.toolCalls.count == 1)
        #expect(completion.toolCalls[0].argumentsJSON == "{}")

        let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
        let bodyString = String(decoding: sent.body, as: UTF8.self)
        #expect(bodyString.contains("data:image/jpeg;base64,AAAA"))
        #expect(!bodyString.contains("safety_check"))
    }

    // MARK: - 5. Anthropic Claude Native Messages SSE

    @Test("anthropicNativeParsesThinkingSignatureToolUseMessageStopAndRejectsTruncatedStream")
    func anthropicNativeParsesThinkingSignatureToolUseMessageStopAndRejectsTruncatedStream() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let profile = AiProviderProfile(
            id: "claude-1",
            name: "Claude Sonnet",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true,
            contextWindowTokens: 200_000
        )
        try keyStore.save(apiKey: "sk-ant-api03-secret-key-1234", forProfileId: profile.id)

        // 1. Full thinking + signature + text + tool_use + message_stop
        do {
            let routeId = "ant-happy-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let sse = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","usage":{"input_tokens":42,"output_tokens":1}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"先查曲线"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig_part_1_"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"part_2"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: content_block_start
            data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"正在查询豆仓"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":1}

            event: content_block_start
            data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_123","name":"bean_inventory","input":{}}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"inStock\\":"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"true}"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":2}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":60}}

            event: message_stop
            data: {"type":"message_stop"}

            """
            AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: [Data(sse.utf8)]) }

            let adapter = AnthropicNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(
                profile: profile,
                modelId: profile.modelId,
                systemPrompt: "coffee advisor",
                messages: [
                    AiCanonicalMessage(role: .user, text: "看豆仓"),
                    AiCanonicalMessage(
                        role: .assistant,
                        text: "",
                        reasoningContent: "prev thought",
                        reasoningSignature: "prev_sig_xyz",
                        toolCalls: [AiToolCall(id: "toolu_0", name: "current_status", argumentsJSON: "{}")]
                    ),
                    AiCanonicalMessage(
                        role: .tool,
                        text: "",
                        toolResults: [AiToolResult(toolCallId: "toolu_0", name: "current_status", contentJSON: #"{"ok":true}"#)]
                    ),
                ],
                tools: [AiCanonicalToolDeclaration(name: "bean_inventory", description: "beans", parametersJSONSchema: #"{"type":"object"}"#)],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 2_048
            )

            let completion = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            #expect(completion.finishReason == .toolCalls)
            #expect(completion.reasoningContent == "先查曲线")
            #expect(completion.reasoningSignature == "sig_part_1_part_2")
            #expect(completion.text == "正在查询豆仓")
            #expect(completion.toolCalls.count == 1)
            #expect(completion.toolCalls[0].id == "toolu_123")
            #expect(completion.toolCalls[0].name == "bean_inventory")
            #expect(completion.toolCalls[0].argumentsJSON == #"{"inStock":true}"#)
            #expect(completion.usage == AiTokenUsage(inputTokens: 42, outputTokens: 60, reasoningTokens: 0))

            // Verify headers, max_tokens > budget_tokens, signature & tool_result roundtrip
            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            #expect(sent.headers["x-api-key"] == "sk-ant-api03-secret-key-1234")
            #expect(sent.headers["anthropic-version"] == "2023-06-01")
            #expect(sent.headers["Authorization"] == nil)

            let bodyObj = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
            let thinkingObj = try #require(bodyObj["thinking"] as? [String: Any])
            let budget = try #require(thinkingObj["budget_tokens"] as? Int)
            let maxTokens = try #require(bodyObj["max_tokens"] as? Int)
            #expect(maxTokens > budget)
            let rawBody = String(decoding: sent.body, as: UTF8.self)
            #expect(rawBody.contains("prev_sig_xyz"))
            #expect(rawBody.contains("\"tool_use_id\":\"toolu_0\""))
        }

        // 2. Missing message_stop -> fails closed (.protocol)
        do {
            let routeId = "ant-nostop-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let sse = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_2","usage":{"input_tokens":5}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}

            """
            AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: [Data(sse.utf8)]) }
            let adapter = AnthropicNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 256)
            await #expect(throws: AiFailure(kind: .protocol)) {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            }
        }

        // 3. stop_reason == max_tokens -> AiPartialCompletion with ZERO tool execution
        do {
            let routeId = "ant-maxlen-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let sse = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_3","usage":{"input_tokens":5}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"截断正文"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: content_block_start
            data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_trunc","name":"curves","input":{}}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"incomplete"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":1}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":100}}

            event: message_stop
            data: {"type":"message_stop"}

            """
            AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: [Data(sse.utf8)]) }
            let adapter = AnthropicNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 100)
            let result = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            #expect(result.finishReason == .length)
            #expect(result.toolCalls.isEmpty)
            #expect(result.partialCompletion?.text == "截断正文")
        }
    }

    // MARK: - 6. Google Gemini Native GenerateContent SSE

    @Test("geminiNativeUsesHeaderOnlyKeyNoDoneEofFinishReasonFunctionCallWithOrWithoutIdAndThoughtSignature")
    func geminiNativeUsesHeaderOnlyKeyNoDoneEofFinishReasonFunctionCallWithOrWithoutIdAndThoughtSignature() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let geminiSecret = "AIzaSyTestSecretKey987654321"
        let profile = AiProviderProfile(
            id: "gemini-1",
            name: "Gemini 2.5 Flash",
            protocolKind: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com",
            modelId: "gemini-2.5-flash",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        try keyStore.save(apiKey: geminiSecret, forProfileId: profile.id)

        // 1. Happy path: NO [DONE] sentinel, finishes cleanly on valid finishReason == "STOP" + clean EOF;
        //    handles BOTH functionCall WITHOUT id AND functionCall WITH id, preserving thoughtSignature verbatim!
        do {
            let routeId = "gem-happy-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            let sse = """
            data: {"candidates":[{"content":{"role":"model","parts":[{"text":"思考中","thought":true,"thoughtSignature":"gem_sig_thought_1"}]}}]}

            data: {"candidates":[{"content":{"role":"model","parts":[{"text":"我来查一下","thoughtSignature":"gem_sig_text_2"},{"functionCall":{"name":"curves","args":{"category":"light"}},"thoughtSignature":"gem_sig_fc_noid"},{"functionCall":{"id":"fc_with_id_9","name":"bean_inventory","args":{"limit":5}},"thoughtSignature":"gem_sig_fc_withid"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":88,"candidatesTokenCount":33,"thoughtsTokenCount":14}}

            """
            AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: [Data(sse.utf8)]) }

            let adapter = GeminiNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(
                profile: profile,
                modelId: profile.modelId,
                systemPrompt: "espresso expert",
                messages: [
                    AiCanonicalMessage(
                        role: .user,
                        text: "分析这杯",
                        images: [AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "BBBB")]
                    ),
                ],
                tools: [
                    AiCanonicalToolDeclaration(name: "curves", description: "list", parametersJSONSchema: #"{"type":"object"}"#),
                    AiCanonicalToolDeclaration(name: "bean_inventory", description: "beans", parametersJSONSchema: #"{"type":"object"}"#),
                ],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 1024
            )
            let completion = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            #expect(completion.finishReason == .toolCalls)
            #expect(completion.reasoningContent == "思考中")
            #expect(completion.text == "我来查一下")
            #expect(completion.thoughtSignature == "gem_sig_text_2")
            #expect(completion.usage == AiTokenUsage(inputTokens: 88, outputTokens: 33, reasoningTokens: 14))
            #expect(completion.toolCalls.count == 2)
            #expect(completion.toolCalls[0].providerCallId == nil)
            #expect(completion.toolCalls[0].name == "curves")
            #expect(completion.toolCalls[0].thoughtSignature == "gem_sig_fc_noid")
            #expect(completion.toolCalls[1].providerCallId == "fc_with_id_9")
            #expect(completion.toolCalls[1].id == "fc_with_id_9")
            #expect(completion.toolCalls[1].thoughtSignature == "gem_sig_fc_withid")

            // CRITICAL SECURITY ASSERTION: Gemini API key strictly in x-goog-api-key header, NEVER in URL query!
            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            let urlStr = sent.url?.absoluteString ?? ""
            let queryStr = sent.url?.query ?? ""
            #expect(urlStr == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
            #expect(!queryStr.contains("key="))
            #expect(!urlStr.contains(geminiSecret))
            #expect(sent.headers["x-goog-api-key"] == geminiSecret)
            #expect(sent.headers["Authorization"] == nil)

            // Verify second turn roundtrips thoughtSignature & functionResponse with/without id accurately!
            let routeId2 = "gem-roundtrip-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId2) }
            AiStubURLProtocol.register(routeId: routeId2) { _ in
                .sse(chunks: [Data("data: {\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"最终建议\"}]},\"finishReason\":\"STOP\"}]}\n\n".utf8)])
            }
            let adapter2 = GeminiNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId2))
            let turn2 = AiCanonicalTurnRequest(
                profile: profile,
                modelId: profile.modelId,
                systemPrompt: "espresso expert",
                messages: [
                    AiCanonicalMessage(role: .user, text: "分析这杯"),
                    AiCanonicalMessage(
                        role: .assistant,
                        text: completion.text,
                        reasoningContent: completion.reasoningContent,
                        thoughtSignature: completion.thoughtSignature,
                        toolCalls: completion.toolCalls
                    ),
                    AiCanonicalMessage(
                        role: .tool,
                        text: "",
                        toolResults: [
                            AiToolResult(toolCallId: completion.toolCalls[0].id, providerCallId: completion.toolCalls[0].providerCallId, name: "curves", contentJSON: #"{"items":[]}"#),
                            AiToolResult(toolCallId: completion.toolCalls[1].id, providerCallId: completion.toolCalls[1].providerCallId, name: "bean_inventory", contentJSON: #"{"beans":[]}"#),
                        ]
                    ),
                ],
                tools: [],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 1024
            )
            let finalTurn = try await adapter2.streamTurn(turn2, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            #expect(finalTurn.finishReason == .stop)
            #expect(finalTurn.text == "最终建议")

            let sent2 = try #require(AiStubURLProtocol.recordedRequests(for: routeId2).first)
            let sent2Obj = try #require(JSONSerialization.jsonObject(with: sent2.body) as? [String: Any])
            let contents = try #require(sent2Obj["contents"] as? [[String: Any]])
            #expect(contents.count == 3)
            let modelParts = try #require(contents[1]["parts"] as? [[String: Any]])
            #expect(modelParts.contains(where: { ($0["thoughtSignature"] as? String) == "gem_sig_fc_noid" }))
            #expect(modelParts.contains(where: { ($0["thoughtSignature"] as? String) == "gem_sig_fc_withid" }))

            let toolParts = try #require(contents[2]["parts"] as? [[String: Any]])
            #expect(toolParts.count == 2)
            let fr0 = try #require(toolParts[0]["functionResponse"] as? [String: Any])
            #expect(fr0["name"] as? String == "curves")
            #expect(fr0["id"] == nil) // omitted when original functionCall had no id!
            let fr1 = try #require(toolParts[1]["functionResponse"] as? [String: Any])
            #expect(fr1["name"] as? String == "bean_inventory")
            #expect(fr1["id"] as? String == "fc_with_id_9") // preserved when original functionCall had id!
        }

        // 2. Premature EOF without valid candidates[0].finishReason -> fails closed (.protocol)
        do {
            let routeId = "gem-premature-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [Data("data: {\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"incomplete stream\"}]}}]}\n\n".utf8)])
            }
            let adapter = GeminiNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 128)
            await #expect(throws: AiFailure(kind: .protocol)) {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            }
        }

        // 3. promptFeedback.blockReason or finishReason == SAFETY -> .refused
        for payload in [
            #"{"promptFeedback":{"blockReason":"SAFETY"}}"#,
            #"{"candidates":[{"content":{"role":"model","parts":[{"text":"partial"}]},"finishReason":"SAFETY"}]}"#,
        ] {
            let routeId = "gem-safety-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [Data("data: \(payload)\n\n".utf8)])
            }
            let adapter = GeminiNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 128)
            await #expect(throws: AiFailure(kind: .refused)) {
                _ = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            }
        }

        // 4. finishReason == MAX_TOKENS with partial functionCall -> AiPartialCompletion with ZERO tool execution
        do {
            let routeId = "gem-maxlen-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [Data("data: {\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"超长截断\"},{\"functionCall\":{\"name\":\"curves\",\"args\":{}}}]},\"finishReason\":\"MAX_TOKENS\"}]}\n\n".utf8)])
            }
            let adapter = GeminiNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
            let req = AiCanonicalTurnRequest(profile: profile, modelId: profile.modelId, systemPrompt: nil, messages: [AiCanonicalMessage(role: .user, text: "hi")], tools: [], thinkingEnabled: false, reasoningEffort: .low, maxTokens: 64)
            let result = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
            #expect(result.finishReason == .length)
            #expect(result.toolCalls.isEmpty)
            #expect(result.partialCompletion?.text == "超长截断")
        }
    }

    // MARK: - 7. SSE Chunk-Split Framing, Multi-Protocol 400 Shapes, Vision Guard & Test Connection

    @Test("sseLineReaderHandlesSplitCrLfAndUtf8AndRejectsInvalidUtf8AndCaps")
    func sseLineReaderHandlesSplitCrLfAndUtf8AndRejectsInvalidUtf8AndCaps() throws {
        var reader = AiSseLineReader(maxWireBytes: 4_096, maxLineBytes: 1_024)
        // Split a multi-byte UTF-8 Chinese char ("咖" = E5 92 96) AND a CRLF (\r | \n) across chunks.
        let line1 = Array("data: 咖".utf8)
        let partA = Data(line1.dropLast(1))
        let partB = Data([line1.last!, 0x0D]) // ends on CR
        let partC = Data([0x0A, 0x0D, 0x0A])  // LF completing CRLF, then blank CRLF line

        #expect(try reader.feed(partA).isEmpty)
        #expect(try reader.feed(partB).isEmpty)
        let events = try reader.feed(partC)
        #expect(events == [AiSseEvent(event: nil, data: "咖")])

        // Invalid UTF-8 byte sequence rejected fail-closed.
        var badReader = AiSseLineReader()
        #expect(throws: AiFailure(kind: .protocol)) {
            _ = try badReader.feed(Data([0x64, 0x61, 0x74, 0x61, 0x3A, 0x20, 0xFF, 0xFE, 0x0A]))
        }

        // Wire cap exceeded fails closed.
        var capReader = AiSseLineReader(maxWireBytes: 1_024)
        #expect(throws: AiFailure(kind: .protocol)) {
            _ = try capReader.feed(Data(repeating: 0x41, count: 1_025))
        }
    }

    @Test("httpError400ClassifiesAnthropicAndGeminiShapesAndVisionGuardAndTestConnection")
    func httpError400ClassifiesAnthropicAndGeminiShapesAndVisionGuardAndTestConnection() async throws {
        let anthropic400 = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#.utf8)
        let antClassified = AiHttpErrorPolicy.classifyBadRequestBody(anthropic400)
        #expect(antClassified.reason == .contextLengthExceeded)

        let gemini400 = Data(#"{"error":{"code":400,"status":"INVALID_ARGUMENT","message":"Invalid model specified"}}"#.utf8)
        let gemClassified = AiHttpErrorPolicy.classifyBadRequestBody(gemini400)
        #expect(gemClassified.reason == .invalidModel)

        // Vision blocked at adapter boundary on deepseek-v4-pro without network call.
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let proProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .v4Pro)
        try keyStore.save(apiKey: "sk-deepseek-pro-test-1234", forProfileId: proProfile.id)

        let routeId = "pro-vision-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"OK\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)])
        }

        let transport = makeTransport(keyStore: keyStore, routeId: routeId)
        let proAdapter = DeepSeekOfficialAdapter(transport: transport)
        let imageReq = AiCanonicalTurnRequest(
            profile: proProfile,
            modelId: proProfile.modelId,
            systemPrompt: nil,
            messages: [
                AiCanonicalMessage(
                    role: .user,
                    text: "看图",
                    images: [AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AAAA")]
                ),
            ],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: 64
        )
        await #expect(throws: AiFailure(kind: .visionUnsupported)) {
            _ = try await proAdapter.streamTurn(imageReq, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).isEmpty)

        // testConnection executes minimal bounded ping cleanly.
        let pingCompletion = try await transport.testConnection(
            profile: proProfile,
            expectedRevision: keyStore.revision,
            sendPermit: { true }
        )
        #expect(pingCompletion.finishReason == .stop)
        #expect(pingCompletion.text == "OK")

        // OpenAI-compatible missing [DONE] fails closed & length returns AiPartialCompletion with zero tool execution.
        let oaiProfile = AiProviderProfile(
            id: "oai-edge",
            name: "OAI Edge",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: false,
            supportsReasoningEffort: false
        )
        try keyStore.save(apiKey: "sk-openai-edge-test-5678", forProfileId: oaiProfile.id)
        let oaiRoute = "oai-edge-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: oaiRoute) }
        AiStubURLProtocol.register(routeId: oaiRoute) { _ in
            .sse(chunks: [Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"half\"},\"finish_reason\":\"stop\"}]}\n\n".utf8)])
        }
        let oaiAdapter = OpenAICompatibleAdapter(transport: makeTransport(keyStore: keyStore, routeId: oaiRoute))
        let oaiReq = AiCanonicalTurnRequest(
            profile: oaiProfile,
            modelId: oaiProfile.modelId,
            systemPrompt: nil,
            messages: [AiCanonicalMessage(role: .user, text: "hi")],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: 64
        )
        await #expect(throws: AiFailure(kind: .protocol)) {
            _ = try await oaiAdapter.streamTurn(oaiReq, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        AiStubURLProtocol.register(routeId: oaiRoute) { _ in
            .sse(chunks: [
                Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"截断\",\"tool_calls\":[{\"index\":0,\"id\":\"c1\",\"type\":\"function\",\"function\":{\"name\":\"curves\",\"arguments\":\"{\\\"x\"}}]},\"finish_reason\":\"length\"}]}\n\n".utf8),
                Data("data: [DONE]\n\n".utf8),
            ])
        }
        let oaiLen = try await oaiAdapter.streamTurn(oaiReq, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        #expect(oaiLen.finishReason == .length)
        #expect(oaiLen.toolCalls.isEmpty)
        #expect(oaiLen.partialCompletion?.text == "截断")
    }
}
