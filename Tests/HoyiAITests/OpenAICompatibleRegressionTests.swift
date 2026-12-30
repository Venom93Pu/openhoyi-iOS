import Foundation
import Testing
@testable import HoyiAI
import HoyiData

@Suite("OpenAI-Compatible Protocol Real-Device Regression & Safe Diagnostics")
struct OpenAICompatibleRegressionTests {
    private func makeSandbox() throws -> (base: URL, sandbox: StorageSandbox, keyStore: AiKeyStore) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("oai-compat-reg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let keyStore = AiKeyStore(vault: InMemoryCredentialVault(), preferencesDirectory: sandbox.preferencesDirectory)
        return (base, sandbox, keyStore)
    }

    private func makeTransport(keyStore: AiKeyStore, routeId: String) -> AiSafeTransport {
        AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in try Task.checkCancellation() })
        )
    }

    // MARK: - 1. max_completion_tokens Selection Matrix

    @Test("usesMaxCompletionTokensMatchesOpenAIOfficialEndpointsAndModernModelFamiliesOnly")
    func usesMaxCompletionTokensMatchesOpenAIOfficialEndpointsAndModernModelFamiliesOnly() throws {
        let openAIOfficial = try #require(URL(string: "https://api.openai.com/v1/chat/completions"))
        let openAISubdomain = try #require(URL(string: "https://us.api.openai.com/v1/chat/completions"))
        let openRouter = try #require(URL(string: "https://openrouter.ai/api/v1/chat/completions"))
        let siliconFlow = try #require(URL(string: "https://api.siliconflow.cn/v1/chat/completions"))
        let dashScope = try #require(URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"))
        let kimi = try #require(URL(string: "https://api.moonshot.cn/v1/chat/completions"))
        let zhipu = try #require(URL(string: "https://open.bigmodel.cn/api/paas/v4/chat/completions"))
        let ollama = try #require(URL(string: "http://192.168.1.50:11434/v1/chat/completions"))
        let lookalike = try #require(URL(string: "https://evil-openai.com/v1/chat/completions"))

        // Official api.openai.com / *.openai.com always uses max_completion_tokens across models.
        for model in ["gpt-6.2-sol", "gpt-5", "gpt-5-mini", "gpt-4.1", "gpt-4o", "o3-mini", "o4-mini", "o1"] {
            #expect(OpenAICompatibleAdapter.usesMaxCompletionTokens(url: openAIOfficial, modelId: model) == true)
            #expect(OpenAICompatibleAdapter.usesMaxCompletionTokens(url: openAISubdomain, modelId: model) == true)
        }

        // Third-party gateways serving OpenAI reasoning/new-generation models also use max_completion_tokens.
        let modernOpenAIModels = [
            "gpt-6.2-sol",
            "GPT-6.2-SOL",
            "gpt-6",
            "gpt-5",
            "gpt-5-mini",
            "gpt-5.2",
            "gpt-7",
            "gpt-7.1-preview",
            "o1",
            "o1-mini",
            "o1-preview",
            "o3",
            "o3-mini",
            "o4",
            "o4-mini",
            "chatgpt-4o-latest",
            "openai/o3",
            "openai/o3-mini",
            "openai/gpt-5-mini",
            "openai/gpt-6.2-sol",
            "openai/o3:free",
        ]
        for model in modernOpenAIModels {
            #expect(OpenAICompatibleAdapter.usesMaxCompletionTokens(url: openRouter, modelId: model) == true)
        }

        // Non-OpenAI models on third-party gateways & local servers preserve legacy max_tokens.
        let legacyThirdPartyCases: [(URL, String)] = [
            (openRouter, "openai/gpt-4.1"),
            (siliconFlow, "deepseek-ai/DeepSeek-V3"),
            (dashScope, "qwen-max"),
            (kimi, "moonshot-v1-128k"),
            (zhipu, "glm-4.5"),
            (ollama, "qwen2.5:14b"),
            (ollama, "gpt-oss:20b"),
            (lookalike, "gpt-4.1"),
            (openRouter, "o100-custom"),
            (openRouter, "gpt-60"),
        ]
        for (url, model) in legacyThirdPartyCases {
            #expect(OpenAICompatibleAdapter.usesMaxCompletionTokens(url: url, modelId: model) == false)
        }
    }

    @Test("openAICompatibleWirePayloadEmitsMaxCompletionTokensForOpenAIAndKeepsMaxTokensForThirdPartyGateways")
    func openAICompatibleWirePayloadEmitsMaxCompletionTokensForOpenAIAndKeepsMaxTokensForThirdPartyGateways() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let openAIProfile = AiProviderProfile(
            id: "openai-gpt5",
            name: "OpenAI 官方",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-5",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        try keyStore.save(apiKey: "sk-openai-gpt5-test-1234", forProfileId: openAIProfile.id)

        let routeId = "oai-gpt6-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [
                Data("data: {\"id\":\"chatcmpl-1\",\"error\":null,\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"OK\",\"refusal\":null},\"finish_reason\":null}]}\n\n".utf8),
                Data("data: {\"id\":\"chatcmpl-1\",\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n".utf8),
                Data("data: [DONE]\n\n".utf8),
            ])
        }

        let adapter = OpenAICompatibleAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
        let req = AiCanonicalTurnRequest(
            profile: openAIProfile,
            modelId: openAIProfile.modelId,
            systemPrompt: "espresso assistant",
            messages: [AiCanonicalMessage(role: .user, text: "hello")],
            tools: [],
            thinkingEnabled: true,
            reasoningEffort: .high,
            maxTokens: 2_048
        )
        let completion = try await adapter.streamTurn(req, expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        #expect(completion.finishReason == .stop)
        #expect(completion.text == "OK")

        let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
        let bodyObj = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect((bodyObj["max_completion_tokens"] as? Int) == 2_048)
        #expect(bodyObj["max_tokens"] == nil)
        #expect((bodyObj["reasoning_effort"] as? String) == "high")

        // SiliconFlow and Ollama keep legacy "max_tokens".
        let siliconFlowProfile = AiProviderProfile(
            id: "sf-1",
            name: "硅基流动",
            protocolKind: .openAICompatible,
            baseURL: "https://api.siliconflow.cn/v1",
            modelId: "deepseek-ai/DeepSeek-V3",
            supportsVision: false,
            supportsReasoningEffort: true
        )
        let sfReq = try adapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: siliconFlowProfile,
                systemPrompt: nil,
                messages: [AiCanonicalMessage(role: .user, text: "hi")],
                tools: [],
                thinkingEnabled: false,
                reasoningEffort: .low,
                maxTokens: 1_024
            )
        )
        let sfBodyData = try #require(sfReq.httpBody)
        let sfBody = try #require(JSONSerialization.jsonObject(with: sfBodyData) as? [String: Any])
        #expect((sfBody["max_tokens"] as? Int) == 1_024)
        #expect(sfBody["max_completion_tokens"] == nil)

        let ollamaProfile = AiProviderProfile(
            id: "ollama-1",
            name: "Ollama",
            protocolKind: .openAICompatible,
            baseURL: "http://192.168.1.50:11434/v1",
            modelId: "qwen2.5:14b",
            supportsVision: false,
            supportsReasoningEffort: false,
            allowLocalNetworkHTTP: true
        )
        let ollamaReq = try adapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: ollamaProfile,
                systemPrompt: nil,
                messages: [AiCanonicalMessage(role: .user, text: "hi")],
                tools: [],
                thinkingEnabled: false,
                reasoningEffort: .low,
                maxTokens: 512
            )
        )
        let ollamaBodyData = try #require(ollamaReq.httpBody)
        let ollamaBody = try #require(JSONSerialization.jsonObject(with: ollamaBodyData) as? [String: Any])
        #expect((ollamaBody["max_tokens"] as? Int) == 512)
        #expect(ollamaBody["max_completion_tokens"] == nil)
    }

    // MARK: - 2. Multi-Turn reasoning_content Isolation

    @Test("reasoningContentIsOmittedOnOpenAICompatibleAndPreservedThreeStateOnDeepSeekOfficial")
    func reasoningContentIsOmittedOnOpenAICompatibleAndPreservedThreeStateOnDeepSeekOfficial() throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let transport = AiSafeTransport(keyStore: keyStore)

        let multiTurnMessages: [AiCanonicalMessage] = [
            AiCanonicalMessage(role: .user, text: "turn 1"),
            AiCanonicalMessage(role: .assistant, text: "reply 1", reasoningContent: "deep thought 1"),
            AiCanonicalMessage(role: .user, text: "turn 2"),
            AiCanonicalMessage(role: .assistant, text: "reply 2", reasoningContent: ""),
            AiCanonicalMessage(role: .user, text: "turn 3"),
            AiCanonicalMessage(role: .assistant, text: "reply 3", reasoningContent: nil),
            AiCanonicalMessage(role: .user, text: "turn 4"),
        ]

        // 1. OpenAI-compatible Chat Completions adapter MUST NEVER emit `reasoning_content` in assistant history.
        let oaiProfile = AiProviderProfile(
            id: "oai-multi",
            name: "OpenAI",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-5",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        let oaiAdapter = OpenAICompatibleAdapter(transport: transport)
        let oaiURLReq = try oaiAdapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: oaiProfile,
                systemPrompt: nil,
                messages: multiTurnMessages,
                tools: [],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 1_024
            )
        )
        let oaiBodyData = try #require(oaiURLReq.httpBody)
        let oaiObj = try #require(JSONSerialization.jsonObject(with: oaiBodyData) as? [String: Any])
        let oaiWireMessages = try #require(oaiObj["messages"] as? [[String: Any]])
        for msg in oaiWireMessages {
            #expect(msg["reasoning_content"] == nil)
        }

        // 2. DeepSeek Official adapter preserves the exact 3-state contract (present / empty / absent).
        let dsProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        let dsAdapter = DeepSeekOfficialAdapter(transport: transport)
        let dsURLReq = try dsAdapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: dsProfile,
                systemPrompt: nil,
                messages: multiTurnMessages,
                tools: [],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 1_024
            )
        )
        let dsBodyData = try #require(dsURLReq.httpBody)
        let dsObj = try #require(JSONSerialization.jsonObject(with: dsBodyData) as? [String: Any])
        let dsWireMessages = try #require(dsObj["messages"] as? [[String: Any]])
        #expect(dsWireMessages.count == 7)
        #expect((dsWireMessages[1]["reasoning_content"] as? String) == "deep thought 1")
        #expect((dsWireMessages[3]["reasoning_content"] as? String) == "")
        #expect(dsWireMessages[5]["reasoning_content"] == nil)
    }

    // MARK: - 3. testConnection 256-token Budget & Length Finish Handling

    @Test("testConnectionUses256TokensAndSucceedsOnStopOrLengthFinishReason")
    func testConnectionUses256TokensAndSucceedsOnStopOrLengthFinishReason() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        // A. OpenAI gpt-5 (Chat Completions path) receives max_completion_tokens: 256 and succeeds on finish_reason: "stop".
        do {
            let profile = AiProviderProfile(
                id: "oai-ping-stop",
                name: "OpenAI 官方",
                protocolKind: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                modelId: "gpt-5",
                supportsVision: true,
                supportsReasoningEffort: true
            )
            try keyStore.save(apiKey: "sk-openai-ping-stop-1234", forProfileId: profile.id)
            let routeId = "ping-stop-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [
                    Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"OK\"},\"finish_reason\":\"stop\"}]}\n\n".utf8),
                    Data("data: [DONE]\n\n".utf8),
                ])
            }

            let transport = makeTransport(keyStore: keyStore, routeId: routeId)
            let result = try await transport.testConnection(
                profile: profile,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            #expect(result.finishReason == .stop)
            #expect(result.text == "OK")

            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
            #expect((body["max_completion_tokens"] as? Int) == 256)
            #expect(body["max_tokens"] == nil)
            #expect(body["reasoning_effort"] == nil)
        }

        // B. OpenAI reasoning model finishing with finish_reason: "length" (empty text) still passes testConnection cleanly.
        do {
            let profile = AiProviderProfile(
                id: "oai-ping-length",
                name: "OpenAI o3-mini",
                protocolKind: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                modelId: "o3-mini",
                supportsVision: false,
                supportsReasoningEffort: true
            )
            try keyStore.save(apiKey: "sk-openai-ping-len-1234", forProfileId: profile.id)
            let routeId = "ping-len-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [
                    Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":null},\"finish_reason\":\"length\"}],\"usage\":{\"prompt_tokens\":8,\"completion_tokens\":256,\"completion_tokens_details\":{\"reasoning_tokens\":256}}}\n\n".utf8),
                    Data("data: [DONE]\n\n".utf8),
                ])
            }

            let transport = makeTransport(keyStore: keyStore, routeId: routeId)
            let result = try await transport.testConnection(
                profile: profile,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            #expect(result.finishReason == .length)
            #expect(result.toolCalls.isEmpty)
        }

        // C. Gemini native testConnection uses maxOutputTokens: 256.
        do {
            let profile = AiProviderProfile(
                id: "gem-ping-256",
                name: "Gemini 2.5 Flash",
                protocolKind: .geminiNative,
                baseURL: "https://generativelanguage.googleapis.com",
                modelId: "gemini-2.5-flash",
                supportsVision: true,
                supportsReasoningEffort: true
            )
            try keyStore.save(apiKey: "AIzaSyTestPingGemini256", forProfileId: profile.id)
            let routeId = "ping-gem-\(UUID().uuidString)"
            defer { AiStubURLProtocol.unregister(routeId: routeId) }
            AiStubURLProtocol.register(routeId: routeId) { _ in
                .sse(chunks: [
                    Data("data: {\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"OK\"}]},\"finishReason\":\"STOP\"}]}\n\n".utf8),
                ])
            }

            let transport = makeTransport(keyStore: keyStore, routeId: routeId)
            let result = try await transport.testConnection(
                profile: profile,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            #expect(result.finishReason == .stop)
            let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
            let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
            let genCfg = try #require(body["generationConfig"] as? [String: Any])
            #expect((genCfg["maxOutputTokens"] as? Int) == 256)
        }
    }

    // MARK: - 4. Endpoint Policy Bare OpenAI URL Auto-Completion

    @Test("endpointPolicyAppendsV1ForBareOpenAIOfficialURLWithoutAffectingExistingOrCustomPaths")
    func endpointPolicyAppendsV1ForBareOpenAIOfficialURLWithoutAffectingExistingOrCustomPaths() throws {
        func resolve(_ baseURL: String, modelId: String = "gpt-6.2-sol") throws -> String {
            let profile = AiProviderProfile(
                id: "ep-test",
                name: "Endpoint Test",
                protocolKind: .openAICompatible,
                baseURL: baseURL,
                modelId: modelId,
                supportsVision: true,
                supportsReasoningEffort: true
            )
            return try AiEndpointPolicy.resolveChatURL(for: profile).absoluteString
        }

        #expect(try resolve("https://api.openai.com") == "https://api.openai.com/v1/chat/completions")
        #expect(try resolve("https://api.openai.com/") == "https://api.openai.com/v1/chat/completions")
        #expect(try resolve("https://api.openai.com/v1") == "https://api.openai.com/v1/chat/completions")
        #expect(try resolve("https://api.openai.com/v1/") == "https://api.openai.com/v1/chat/completions")
        #expect(try resolve("https://api.openai.com/v1/chat/completions") == "https://api.openai.com/v1/chat/completions")
        #expect(try resolve("https://api.openai.com/custom-prefix") == "https://api.openai.com/custom-prefix/chat/completions")
        #expect(try resolve("https://gateway.example.com") == "https://gateway.example.com/chat/completions")
    }

    // MARK: - 5. Closed-Set HTTP 400 / 404 Classification & Safe Diagnostics

    @Test("http400ClassifiesMaxCompletionTokensThinkingAndResponsesOnlyModelsWithoutLeakingRawBody")
    func http400ClassifiesMaxCompletionTokensThinkingAndResponsesOnlyModelsWithoutLeakingRawBody() {
        // 1. OpenAI max_tokens unsupported error (must classify as .maxTokens, NOT .invalidModel!)
        let maxTokensBody = Data("""
        {"error":{"message":"Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead. RAW_SECRET_MAXTOK_400","type":"invalid_request_error","param":"max_tokens","code":"unsupported_parameter"}}
        """.utf8)
        let maxTokensFailure = AiHttpErrorPolicy.makeBadRequestFailure(body: maxTokensBody)
        #expect(maxTokensFailure.kind == .badRequest)
        #expect(maxTokensFailure.httpStatus == 400)
        #expect(maxTokensFailure.providerParameter == .maxTokens)
        #expect(maxTokensFailure.providerReason == .invalidRequest)
        #expect(maxTokensFailure.userFacingMessageZh.contains("HTTP 400"))
        #expect(maxTokensFailure.userFacingMessageZh.contains("输出上限"))
        #expect(!maxTokensFailure.userFacingMessageZh.contains("RAW_SECRET_MAXTOK_400"))
        #expect(!maxTokensFailure.userFacingMessageZh.contains("max_tokens"))
        #expect(maxTokensFailure.userFacingMessageEn.contains("HTTP 400"))
        #expect(!maxTokensFailure.userFacingMessageEn.contains("RAW_SECRET_MAXTOK_400"))

        // 2. max_completion_tokens & max_output_tokens recognized both via param and message text.
        let maxCompParam = AiHttpErrorPolicy.classifyBadRequestBody(
            Data(#"{"error":{"type":"invalid_request_error","param":"max_completion_tokens","message":"unknown field"}}"#.utf8)
        )
        #expect(maxCompParam.parameter == .maxTokens)

        let maxCompMsgOnly = AiHttpErrorPolicy.classifyBadRequestBody(
            Data(#"{"error":{"message":"Unrecognized request argument: max_completion_tokens"}}"#.utf8)
        )
        #expect(maxCompMsgOnly.parameter == .maxTokens)

        let maxOutputMsgOnly = AiHttpErrorPolicy.classifyBadRequestBody(
            Data(#"{"error":{"status":"INVALID_ARGUMENT","message":"Invalid value for max_output_tokens"}}"#.utf8)
        )
        #expect(maxOutputMsgOnly.parameter == .maxTokens)

        // 3. reasoning_effort & reasoning recognized as .thinking with actionable guidance.
        let effortBody = Data("""
        {"error":{"message":"Unsupported parameter: 'reasoning_effort' is not supported with this model. RAW_SECRET_THINK_400","type":"invalid_request_error","param":"reasoning_effort","code":"unsupported_parameter"}}
        """.utf8)
        let effortFailure = AiHttpErrorPolicy.makeBadRequestFailure(body: effortBody)
        #expect(effortFailure.providerParameter == .thinking)
        #expect(effortFailure.providerReason == .invalidRequest)
        #expect(effortFailure.userFacingMessageZh.contains("HTTP 400"))
        #expect(effortFailure.userFacingMessageZh.contains("支持深度思考"))
        #expect(!effortFailure.userFacingMessageZh.contains("RAW_SECRET_THINK_400"))
        #expect(!effortFailure.userFacingMessageZh.contains("reasoning_effort"))
        #expect(effortFailure.userFacingMessageEn.contains("HTTP 400"))
        #expect(effortFailure.userFacingMessageEn.contains("Supports Deep Thinking"))

        let reasoningParamOnly = AiHttpErrorPolicy.classifyBadRequestBody(
            Data(#"{"error":{"type":"invalid_request_error","param":"reasoning","message":"invalid reasoning option"}}"#.utf8)
        )
        #expect(reasoningParamOnly.parameter == .thinking)

        let reasoningMsgOnly = AiHttpErrorPolicy.classifyBadRequestBody(
            Data(#"{"error":{"message":"Unrecognized parameter: reasoning"}}"#.utf8)
        )
        #expect(reasoningMsgOnly.parameter == .thinking)

        // 4. OpenAI Responses-API-only & nonexistent models classify as .invalidModel.
        let responsesOnlyFailure = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"message":"This is not a chat model and thus not supported in the v1/chat/completions endpoint. Did you mean to use v1/responses?","type":"invalid_request_error"}}"#.utf8)
        )
        #expect(responsesOnlyFailure.providerReason == .invalidModel)
        #expect(responsesOnlyFailure.userFacingMessageZh.contains("HTTP 400"))
        #expect(responsesOnlyFailure.userFacingMessageZh.contains("模型名称"))

        let reasoningResponsesOnly = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"message":"This reasoning model is only supported in v1/responses and not in v1/chat/completions.","type":"invalid_request_error"}}"#.utf8)
        )
        #expect(reasoningResponsesOnly.providerReason == .invalidModel)
        #expect(reasoningResponsesOnly.providerParameter == nil)

        let noAccessModel = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"message":"The model `gpt-6.2-sol` does not exist or you do not have access to it.","type":"invalid_request_error","code":"model_not_found"}}"#.utf8)
        )
        #expect(noAccessModel.providerReason == .invalidModel)

        // 5. Other HTTP 400 parameters surface safe localized labels (no raw snake_case identifiers).
        let tempFailure = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"type":"invalid_request_error","param":"temperature","message":"Unsupported value"}}"#.utf8)
        )
        #expect(tempFailure.providerParameter == .temperature)
        #expect(tempFailure.userFacingMessageZh.contains("HTTP 400 · 参数：采样温度"))
        #expect(tempFailure.userFacingMessageEn.contains("HTTP 400 · parameter: temperature"))
    }

    @Test("http404ReadsZeroBytesAndDistinguishesPathNotFoundFromNetworkFailureAndEnrichesAuthRateLimit")
    func http404ReadsZeroBytesAndDistinguishesPathNotFoundFromNetworkFailureAndEnrichesAuthRateLimit() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let profile = AiProviderProfile(
            id: "oai-404",
            name: "OpenAI",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-6.2-sol",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        try keyStore.save(apiKey: "sk-openai-404-test-1234", forProfileId: profile.id)

        let routeId = "oai-404-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        // 1. Even if a server sends a 404 body immediately, raw text is never surfaced and HTTP 404 is clearly distinguished.
        let raw404Secret = "RAW_404_SECRET_BODY_NEVER_EXPOSE"
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .data(statusCode: 404, headers: ["Content-Type": "application/json"], body: Data("{\"error\":\"\(raw404Secret)\"}".utf8))
        }
        let transport = makeTransport(keyStore: keyStore, routeId: routeId)
        do {
            _ = try await transport.testConnection(
                profile: profile,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            Issue.record("Expected HTTP 404 to fail")
        } catch let failure as AiFailure {
            #expect(failure.kind == .network)
            #expect(failure.httpStatus == 404)
            #expect(failure.userFacingMessageZh.contains("HTTP 404"))
            #expect(failure.userFacingMessageZh.contains("Base URL"))
            #expect(failure.userFacingMessageZh.contains("模型名称"))
            #expect(!failure.userFacingMessageZh.contains(raw404Secret))
            #expect(failure.userFacingMessageEn.contains("HTTP 404"))
            #expect(failure.userFacingMessageEn.contains("Base URL"))
            #expect(!failure.userFacingMessageEn.contains(raw404Secret))
        }
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 1)

        // 2. Non-400 zero-byte red line preserved for HTTP 404 (cancels immediately upon receiving headers).
        let trapRouteId = "oai-404-trap-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: trapRouteId) }
        let bodyReadTriggered = AtomicBox(false)
        AiStubURLProtocol.register(routeId: trapRouteId) { _ in
            .bodyReadTrap(statusCode: 404, delayMilliseconds: 400) {
                bodyReadTriggered.set(true)
            }
        }
        let trapTransport = makeTransport(keyStore: keyStore, routeId: trapRouteId)
        do {
            _ = try await trapTransport.testConnection(
                profile: profile,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
            Issue.record("Expected HTTP 404 trap to fail")
        } catch let failure as AiFailure {
            #expect(failure.kind == .network)
            #expect(failure.httpStatus == 404)
        }

        try await Task.sleep(for: .milliseconds(450))
        #expect(bodyReadTriggered.get() == false)
        #expect(AiStubURLProtocol.recordedRequests(for: trapRouteId).count == 1)

        // Safe status code enrichment for auth / rateLimit / 5xx without internal enum leakage.
        let auth401 = AiFailure(kind: .auth, httpStatus: 401)
        #expect(auth401.userFacingMessageZh.contains("HTTP 401"))
        #expect(auth401.userFacingMessageEn.contains("HTTP 401"))

        let rate429 = AiFailure(kind: .rateLimit, httpStatus: 429)
        #expect(rate429.userFacingMessageZh.contains("HTTP 429"))
        #expect(rate429.userFacingMessageEn.contains("HTTP 429"))

        let server502 = AiFailure(kind: .network, httpStatus: 502)
        #expect(server502.userFacingMessageZh.contains("HTTP 502"))
        #expect(server502.userFacingMessageEn.contains("HTTP 502"))

        let plainNet = AiFailure(kind: .network)
        #expect(!plainNet.userFacingMessageZh.contains("HTTP 404"))
        #expect(!plainNet.userFacingMessageZh.contains("IN_FLIGHT"))
        #expect(!plainNet.userFacingMessageZh.contains("UNKNOWN"))
    }

    // MARK: - 6. Gemini 3 / Gemini 4 thinkingLevel vs Gemini 2.5 thinkingBudget

    @Test("geminiNativeSwitchesToThinkingLevelForGemini3And4AndPreservesThinkingBudgetForGemini25")
    func geminiNativeSwitchesToThinkingLevelForGemini3And4AndPreservesThinkingBudgetForGemini25() async throws {
        // 1. Model-family detection matrix.
        let gemini4Models = [
            "gemini-4-neon",
            "GEMINI-4-NEON",
            "gemini-4-carbon",
            "gemini-4-hydrogen",
            "gemini-4",
            "gemini-4.0-pro",
            "gemini-helium",
            "gemini-helium-1",
            "gemini-neon",
            "gemini-carbon",
            "gemini-hydrogen",
        ]
        for model in gemini4Models {
            #expect(GeminiNativeAdapter.usesThinkingLevel(modelId: model) == true)
            #expect(GeminiNativeAdapter.supportsXHighThinkingLevel(modelId: model) == true)
        }

        let gemini3Models = [
            "gemini-3",
            "gemini-3-pro",
            "gemini-3-flash",
            "gemini-3.5-flash",
            "gemini-3_preview",
        ]
        for model in gemini3Models {
            #expect(GeminiNativeAdapter.usesThinkingLevel(modelId: model) == true)
            #expect(GeminiNativeAdapter.supportsXHighThinkingLevel(modelId: model) == false)
        }

        let legacyGeminiModels = [
            "gemini-2.5-flash",
            "gemini-2.5-pro",
            "gemini-2.0-flash",
            "gemini-1.5-pro",
            "gemini-30-custom",
        ]
        for model in legacyGeminiModels {
            #expect(GeminiNativeAdapter.usesThinkingLevel(modelId: model) == false)
            #expect(GeminiNativeAdapter.supportsXHighThinkingLevel(modelId: model) == false)
        }

        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let transport = AiSafeTransport(keyStore: keyStore)
        let adapter = GeminiNativeAdapter(transport: transport)

        func thinkingConfig(for modelId: String, effort: AiReasoningEffort) throws -> [String: Any] {
            let profile = AiProviderProfile(
                id: "gem-\(modelId.replacingOccurrences(of: ".", with: "-"))",
                name: "Google Gemini",
                protocolKind: .geminiNative,
                baseURL: "https://generativelanguage.googleapis.com",
                modelId: modelId,
                supportsVision: true,
                supportsReasoningEffort: true
            )
            let urlRequest = try adapter.buildURLRequest(
                for: AiCanonicalTurnRequest(
                    profile: profile,
                    modelId: modelId,
                    systemPrompt: nil,
                    messages: [AiCanonicalMessage(role: .user, text: "espresso recipe")],
                    tools: [],
                    thinkingEnabled: true,
                    reasoningEffort: effort,
                    maxTokens: 1_024
                )
            )
            let bodyData = try #require(urlRequest.httpBody)
            let bodyObj = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let genCfg = try #require(bodyObj["generationConfig"] as? [String: Any])
            return try #require(genCfg["thinkingConfig"] as? [String: Any])
        }

        // 2. Gemini 4 Neon: low -> "low", high -> "high", max -> "xhigh" (NO thinkingBudget!).
        for (effort, expectedLevel) in [
            (AiReasoningEffort.low, "low"),
            (AiReasoningEffort.high, "high"),
            (AiReasoningEffort.max, "xhigh"),
        ] {
            let cfg = try thinkingConfig(for: "gemini-4-neon", effort: effort)
            #expect((cfg["includeThoughts"] as? Bool) == true)
            #expect((cfg["thinkingLevel"] as? String) == expectedLevel)
            #expect(cfg["thinkingBudget"] == nil)
        }

        // 3. Gemini 3.5 Flash: low -> "low", high -> "high", max -> "high" (NO thinkingBudget!).
        for (effort, expectedLevel) in [
            (AiReasoningEffort.low, "low"),
            (AiReasoningEffort.high, "high"),
            (AiReasoningEffort.max, "high"),
        ] {
            let cfg = try thinkingConfig(for: "gemini-3.5-flash", effort: effort)
            #expect((cfg["includeThoughts"] as? Bool) == true)
            #expect((cfg["thinkingLevel"] as? String) == expectedLevel)
            #expect(cfg["thinkingBudget"] == nil)
        }

        // 4. Gemini 2.5 Flash preserves legacy thinkingBudget (NO thinkingLevel!).
        let legacyCfg = try thinkingConfig(for: "gemini-2.5-flash", effort: .high)
        #expect((legacyCfg["includeThoughts"] as? Bool) == true)
        #expect((legacyCfg["thinkingBudget"] as? Int) == AiReasoningEffort.high.geminiThinkingBudgetTokens)
        #expect(legacyCfg["thinkingLevel"] == nil)

        // 5. End-to-end streaming roundtrip on gemini-4-neon sends thinkingLevel and parses thoughtSignature cleanly.
        let neonProfile = AiProviderProfile(
            id: "gem-4-neon-stream",
            name: "Gemini 4 Neon",
            protocolKind: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com",
            modelId: "gemini-4-neon",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        try keyStore.save(apiKey: "AIzaSyGemini4NeonStreamKey123", forProfileId: neonProfile.id)
        let routeId = "gem4-neon-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            data: {"candidates":[{"content":{"role":"model","parts":[{"text":"评估萃取参数","thought":true,"thoughtSignature":"neon_sig_1"}]}}]}

            data: {"candidates":[{"content":{"role":"model","parts":[{"text":"建议水温 93°C","thoughtSignature":"neon_sig_2"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":40,"candidatesTokenCount":18,"thoughtsTokenCount":12}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        let streamAdapter = GeminiNativeAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
        let completion = try await streamAdapter.streamTurn(
            AiCanonicalTurnRequest(
                profile: neonProfile,
                modelId: neonProfile.modelId,
                systemPrompt: nil,
                messages: [AiCanonicalMessage(role: .user, text: "怎么调参数")],
                tools: [],
                thinkingEnabled: true,
                reasoningEffort: .max,
                maxTokens: 1_024
            ),
            expectedRevision: keyStore.revision,
            sendPermit: { true },
            onEvent: { _ in }
        )
        #expect(completion.finishReason == .stop)
        #expect(completion.reasoningContent == "评估萃取参数")
        #expect(completion.text == "建议水温 93°C")
        #expect(completion.thoughtSignature == "neon_sig_2")

        let sent = try #require(AiStubURLProtocol.recordedRequests(for: routeId).first)
        #expect(sent.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-neon:streamGenerateContent?alt=sse")
        let sentBody = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        let sentGenCfg = try #require(sentBody["generationConfig"] as? [String: Any])
        let sentThinking = try #require(sentGenCfg["thinkingConfig"] as? [String: Any])
        #expect((sentThinking["thinkingLevel"] as? String) == "xhigh")
        #expect(sentThinking["thinkingBudget"] == nil)

        // 6. AiHttpErrorPolicy maps Gemini thinkingLevel / thinkingBudget / thinkingConfig 400s to .thinking.
        for fieldName in ["thinkingLevel", "thinkingBudget", "thinkingConfig"] {
            let body = Data("""
            {"error":{"code":400,"status":"INVALID_ARGUMENT","message":"Invalid JSON payload received. Unknown name \\"\(fieldName)\\" at 'generation_config': Cannot find field. RAW_GEM_SECRET"}}
            """.utf8)
            let failure = AiHttpErrorPolicy.makeBadRequestFailure(body: body)
            #expect(failure.kind == .badRequest)
            #expect(failure.httpStatus == 400)
            #expect(failure.providerParameter == .thinking)
            #expect(failure.providerReason == .invalidRequest)
            #expect(failure.userFacingMessageZh.contains("HTTP 400"))
            #expect(failure.userFacingMessageZh.contains("支持深度思考"))
            #expect(!failure.userFacingMessageZh.contains("RAW_GEM_SECRET"))
        }
    }
}
