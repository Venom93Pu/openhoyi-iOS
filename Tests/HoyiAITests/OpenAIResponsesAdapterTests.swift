import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiDiagnostics

@Suite("M5e: OpenAI Responses API (/v1/responses) Routing, Wire Encoding, Strict SSE & Multi-Turn Tool Loop")
struct OpenAIResponsesAdapterTests {
    // MARK: - Helpers

    private actor FakeToolExecutor: AiToolExecutor {
        let handler: @Sendable (AiToolCall, AiToolExecutionContext) async -> AiToolResult
        private var executedCalls: [AiToolCall] = []

        init(handler: @escaping @Sendable (AiToolCall, AiToolExecutionContext) async -> AiToolResult) {
            self.handler = handler
        }

        nonisolated func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
            AiToolRegistry.toolDeclarations(for: capabilities)
        }

        func beginTurn() async {}

        func execute(call: AiToolCall, context: AiToolExecutionContext) async -> AiToolResult {
            executedCalls.append(call)
            return await handler(call, context)
        }

        func recordedCalls() -> [AiToolCall] {
            executedCalls
        }
    }

    private func makeSandbox(prefix: String = "oai-resp") throws -> (base: URL, sandbox: StorageSandbox, keyStore: AiKeyStore) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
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

    private func makeOpenAIGpt6Profile(
        id: String = "openai-gpt6-sol",
        baseURL: String? = "https://api.openai.com/v1",
        modelId: String = "gpt-6.2-sol",
        supportsVision: Bool = true,
        supportsReasoningEffort: Bool = true,
        allowLocalNetworkHTTP: Bool = false
    ) -> AiProviderProfile {
        AiProviderProfile(
            id: id,
            name: "OpenAI 官方",
            protocolKind: .openAICompatible,
            baseURL: baseURL,
            modelId: modelId,
            supportsVision: supportsVision,
            supportsReasoningEffort: supportsReasoningEffort,
            allowLocalNetworkHTTP: allowLocalNetworkHTTP
        )
    }

    // MARK: - 1. Routing Matrix & Endpoint Resolution

    @Test("usesResponsesAPIRoutesOfficialModernModelsAndExplicitResponsesURLsWhilePreservingLegacyGateways")
    func usesResponsesAPIRoutesOfficialModernModelsAndExplicitResponsesURLsWhilePreservingLegacyGateways() {
        // 1. Official api.openai.com & *.openai.com with Responses-series models -> true.
        let responsesModels = [
            "gpt-6",
            "gpt-6.2-sol",
            "GPT-6.2-SOL",
            "gpt-6.2-astra",
            "gpt-6-mini",
            "gpt-7",
            "gpt-7.1-preview",
            "o3-pro",
            "o3-pro-2025-06-10",
            "o4-pro",
            "o4-pro-2026-01",
            "gpt-5-pro",
            "gpt-5-pro-2025-10-06",
            "gpt-5.2-pro",
            "gpt-5.4-pro-2026-03",
            "gpt-5-codex",
            "gpt-5.1-codex-mini",
            "codex-mini-latest",
            "openai/gpt-6.2-sol",
            "openai/o3-pro",
            "openai/gpt-5.2-pro",
        ]
        for model in responsesModels {
            #expect(OpenAICompatibleAdapter.usesResponsesAPI(baseURL: "https://api.openai.com/v1", modelId: model) == true)
            #expect(OpenAICompatibleAdapter.usesResponsesAPI(baseURL: "https://us.api.openai.com/v1", modelId: model) == true)
            #expect(OpenAICompatibleAdapter.usesResponsesAPI(baseURL: nil, modelId: model) == true)
        }

        // 2. Explicit /responses base URL routes any model (including third-party & LAN gateways) to Responses API.
        let explicitResponsesCases: [(String, String)] = [
            ("https://gateway.example.com/v1/responses", "gpt-4.1"),
            ("https://gateway.example.com/v1/responses/", "custom-model"),
            ("https://openrouter.ai/api/v1/responses", "openai/gpt-5-mini"),
            ("http://192.168.1.50:11434/v1/responses", "qwen2.5:14b"),
            ("https://api.openai.com/v1/responses", "gpt-4o"),
        ]
        for (url, model) in explicitResponsesCases {
            #expect(OpenAICompatibleAdapter.usesResponsesAPI(baseURL: url, modelId: model) == true)
        }

        // 3. Legacy OpenAI models & third-party Chat Completions gateways MUST remain false.
        let chatCompletionsCases: [(String?, String)] = [
            ("https://api.openai.com/v1", "gpt-4.1"),
            ("https://api.openai.com/v1", "gpt-4o"),
            ("https://api.openai.com/v1", "gpt-5"),
            ("https://api.openai.com/v1", "gpt-5-mini"),
            ("https://api.openai.com/v1", "gpt-5-nano"),
            ("https://api.openai.com/v1", "gpt-5.2"),
            ("https://api.openai.com/v1", "gpt-5.2-prompt"),
            ("https://api.openai.com/v1", "o3"),
            ("https://api.openai.com/v1", "o3-mini"),
            ("https://api.openai.com/v1", "o4-mini"),
            ("https://api.openai.com/v1", "gpt-60"),
            ("https://api.openai.com/v1", "gpt-70"),
            ("https://openrouter.ai/api/v1", "openai/gpt-6.2-sol"),
            ("https://openrouter.ai/api/v1", "gpt-6.2-sol"),
            ("https://api.siliconflow.cn/v1", "deepseek-ai/DeepSeek-V3"),
            ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-max"),
            ("https://api.moonshot.cn/v1", "moonshot-v1-128k"),
            ("https://open.bigmodel.cn/api/paas/v4", "glm-4.5"),
            ("http://192.168.1.50:11434/v1", "qwen2.5:14b"),
            ("https://evil-openai.com/v1", "gpt-6.2-sol"),
            ("https://gateway.example.com/v1/myresponses", "gpt-6.2-sol"),
        ]
        for (url, model) in chatCompletionsCases {
            #expect(OpenAICompatibleAdapter.usesResponsesAPI(baseURL: url, modelId: model) == false)
        }
    }

    @Test("resolveResponsesURLHandlesAllPathFormsAndEnforcesSsrfAndLanRedLines")
    func resolveResponsesURLHandlesAllPathFormsAndEnforcesSsrfAndLanRedLines() throws {
        func resolve(
            _ baseURL: String?,
            modelId: String = "gpt-6.2-sol",
            allowLan: Bool = false
        ) throws -> String {
            let profile = makeOpenAIGpt6Profile(
                baseURL: baseURL,
                modelId: modelId,
                allowLocalNetworkHTTP: allowLan
            )
            return try AiEndpointPolicy.resolveResponsesURL(for: profile).absoluteString
        }

        #expect(try resolve(nil) == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/v1") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/v1/") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/v1/responses") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/v1/responses/") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/v1/chat/completions") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/v1/chat/completions/") == "https://api.openai.com/v1/responses")
        #expect(try resolve("https://api.openai.com/custom-prefix") == "https://api.openai.com/custom-prefix/responses")
        #expect(try resolve("https://gateway.example.com/v1/responses") == "https://gateway.example.com/v1/responses")
        #expect(try resolve("https://gateway.example.com/api/chat/completions") == "https://gateway.example.com/api/responses")
        #expect(try resolve("https://gateway.example.com") == "https://gateway.example.com/responses")
        #expect(try resolve("http://192.168.1.50:11434/v1/responses", allowLan: true) == "http://192.168.1.50:11434/v1/responses")

        // Blocked SSRF / plaintext public HTTP / opt-out LAN / non-openAI protocol.
        let blockedURLs: [(String, Bool)] = [
            ("http://api.openai.com/v1", false),
            ("http://api.openai.com/v1", true),
            ("http://169.254.169.254/v1/responses", true),
            ("https://169.254.169.254/v1/responses", true),
            ("http://192.168.1.50:11434/v1/responses", false),
            ("https://user:pass@api.openai.com/v1", false),
            ("https://api.openai.com/v1?key=leak", false),
        ]
        for (raw, allowLan) in blockedURLs {
            #expect(throws: AiFailure(kind: .endpointBlocked)) {
                _ = try resolve(raw, allowLan: allowLan)
            }
        }

        let dsProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        #expect(throws: AiFailure(kind: .endpointBlocked)) {
            _ = try AiEndpointPolicy.resolveResponsesURL(for: dsProfile)
        }
    }

    // MARK: - 2. Wire Request Encoding & Stateless Privacy

    @Test("requestEncodingEmitsStatelessPayloadFlatToolsMultimodalInputMultiTurnToolIdsAndNoNoneEffort")
    func requestEncodingEmitsStatelessPayloadFlatToolsMultimodalInputMultiTurnToolIdsAndNoNoneEffort() throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let transport = AiSafeTransport(keyStore: keyStore)
        let compatAdapter = OpenAICompatibleAdapter(transport: transport)

        let profile = makeOpenAIGpt6Profile(modelId: "gpt-6.2-sol")
        let allHoyiTools = AiToolRegistry.toolDeclarations(for: profile.capabilities)
        #expect(allHoyiTools.count >= 14)

        let history: [AiCanonicalMessage] = [
            AiCanonicalMessage(
                role: .user,
                text: "分析这杯萃取",
                images: [AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "QUFB")]
            ),
            AiCanonicalMessage(
                role: .assistant,
                text: "我先查询最近一次记录。",
                reasoningContent: "private chain that must not be serialized",
                toolCalls: [
                    AiToolCall(
                        id: "local_1",
                        providerCallId: "call_resp_001",
                        name: "get_machine_status",
                        argumentsJSON: #"{"include_telemetry":true}"#
                    ),
                ]
            ),
            AiCanonicalMessage(
                role: .tool,
                text: "",
                toolResults: [
                    AiToolResult(
                        toolCallId: "local_1",
                        providerCallId: "call_resp_001",
                        name: "get_machine_status",
                        contentJSON: #"{"status":"ok","tempC":93.2}"#
                    ),
                ]
            ),
        ]

        // A. Thinking enabled + expectJSONObject = true + all HOYI.AI tools -> routed transparently via OpenAICompatibleAdapter.
        let reqThinking = try compatAdapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: profile,
                modelId: "gpt-6.2-sol",
                systemPrompt: "你是 OpenHOYI 专业咖啡顾问",
                messages: history,
                tools: allHoyiTools,
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 4_096,
                expectJSONObject: true
            )
        )
        #expect(reqThinking.url?.absoluteString == "https://api.openai.com/v1/responses")
        let bodyData = try #require(reqThinking.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])

        #expect((body["model"] as? String) == "gpt-6.2-sol")
        #expect((body["stream"] as? Bool) == true)
        #expect((body["store"] as? Bool) == false)
        #expect((body["max_output_tokens"] as? Int) == 4_096)
        #expect((body["instructions"] as? String) == "你是 OpenHOYI 专业咖啡顾问")
        // Forbidden legacy Chat Completions fields MUST be absent.
        #expect(body["messages"] == nil)
        #expect(body["max_tokens"] == nil)
        #expect(body["max_completion_tokens"] == nil)
        #expect(body["reasoning_effort"] == nil)
        #expect(body["response_format"] == nil)

        // Reasoning effort only emits effort ("high"), never "none", and requests encrypted_content for stateless replay.
        let reasoning = try #require(body["reasoning"] as? [String: Any])
        #expect((reasoning["effort"] as? String) == "high")
        let include = try #require(body["include"] as? [String])
        #expect(include == ["reasoning.encrypted_content"])

        // JSON object text format.
        let textObj = try #require(body["text"] as? [String: Any])
        let formatObj = try #require(textObj["format"] as? [String: Any])
        #expect((formatObj["type"] as? String) == "json_object")

        // Flat tools schema (NO nested "function" object!).
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools.count == allHoyiTools.count)
        for tool in tools {
            #expect((tool["type"] as? String) == "function")
            #expect((tool["name"] as? String)?.isEmpty == false)
            #expect(tool["parameters"] as? [String: Any] != nil)
            #expect(tool["function"] == nil)
        }

        // Ordered input array: user message (input_text + input_image), assistant message (output_text), function_call, function_call_output.
        let input = try #require(body["input"] as? [[String: Any]])
        #expect(input.count == 4)

        let userItem = input[0]
        #expect((userItem["type"] as? String) == "message")
        #expect((userItem["role"] as? String) == "user")
        let userContent = try #require(userItem["content"] as? [[String: Any]])
        #expect(userContent.count == 2)
        #expect((userContent[0]["type"] as? String) == "input_text")
        #expect((userContent[0]["text"] as? String) == "分析这杯萃取")
        #expect((userContent[1]["type"] as? String) == "input_image")
        #expect((userContent[1]["image_url"] as? String) == "data:image/jpeg;base64,QUFB")

        let assistantMsgItem = input[1]
        #expect((assistantMsgItem["type"] as? String) == "message")
        #expect((assistantMsgItem["role"] as? String) == "assistant")
        #expect(assistantMsgItem["reasoning_content"] == nil)
        let assistantContent = try #require(assistantMsgItem["content"] as? [[String: Any]])
        #expect(assistantContent.count == 1)
        #expect((assistantContent[0]["type"] as? String) == "output_text")
        #expect((assistantContent[0]["text"] as? String) == "我先查询最近一次记录。")

        let fnCallItem = input[2]
        #expect((fnCallItem["type"] as? String) == "function_call")
        #expect((fnCallItem["call_id"] as? String) == "call_resp_001")
        #expect((fnCallItem["name"] as? String) == "get_machine_status")
        #expect((fnCallItem["arguments"] as? String) == #"{"include_telemetry":true}"#)

        let fnOutputItem = input[3]
        #expect((fnOutputItem["type"] as? String) == "function_call_output")
        #expect((fnOutputItem["call_id"] as? String) == "call_resp_001")
        #expect((fnOutputItem["output"] as? String) == #"{"status":"ok","tempC":93.2}"#)

        // B. Thinking disabled -> omit `reasoning` completely (NEVER send `"effort": "none"`!), omit empty `instructions` and `text`.
        let reqNoThink = try compatAdapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: profile,
                modelId: "gpt-6.2-sol",
                systemPrompt: "",
                messages: [AiCanonicalMessage(role: .user, text: "hello")],
                tools: [],
                thinkingEnabled: false,
                reasoningEffort: .low,
                maxTokens: 512,
                expectJSONObject: false
            )
        )
        let noThinkBodyData = try #require(reqNoThink.httpBody)
        let noThinkBody = try #require(JSONSerialization.jsonObject(with: noThinkBodyData) as? [String: Any])
        #expect(noThinkBody["reasoning"] == nil)
        #expect(noThinkBody["include"] == nil)
        #expect(noThinkBody["instructions"] == nil)
        #expect(noThinkBody["tools"] == nil)
        #expect(noThinkBody["text"] == nil)
        #expect((noThinkBody["store"] as? Bool) == false)

        // C. Vision guard still blocks images when supportsVision == false.
        let noVisionProfile = makeOpenAIGpt6Profile(modelId: "gpt-6.2-sol", supportsVision: false)
        #expect(throws: AiFailure(kind: .visionUnsupported)) {
            _ = try compatAdapter.buildURLRequest(
                for: AiCanonicalTurnRequest(
                    profile: noVisionProfile,
                    systemPrompt: nil,
                    messages: [
                        AiCanonicalMessage(
                            role: .user,
                            text: "look",
                            images: [AiInlineImagePayload(mimeType: "image/png", base64Data: "AAAA")]
                        ),
                    ],
                    tools: [],
                    thinkingEnabled: false,
                    reasoningEffort: .low,
                    maxTokens: 128
                )
            )
        }
    }

    // MARK: - 3. Responses SSE Full Lifecycle (Text, Reasoning, Multi-Tool, Done-Only, Usage)

    @Test("sseStreamsReasoningTextMultiToolArgumentsAndUsageAccurately")
    func sseStreamsReasoningTextMultiToolArgumentsAndUsageAccurately() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let profile = makeOpenAIGpt6Profile(id: "gpt6-sse-happy")
        try keyStore.save(apiKey: "sk-openai-responses-happy-1234", forProfileId: profile.id)

        let routeId = "resp-happy-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        // Notice non-zero output_index (0 = reasoning, 1 = message, 2 & 3 = function_calls) and trailing [DONE].
        let sse = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_1","status":"in_progress"}}

        event: response.in_progress
        data: {"type":"response.in_progress","response":{"id":"resp_1","status":"in_progress"}}

        event: response.output_item.added
        data: {"type":"response.output_item.added","output_index":0,"item":{"id":"rs_1","type":"reasoning","summary":[]}}

        event: response.reasoning_summary_text.delta
        data: {"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"delta":"先检查"}

        event: response.reasoning_text.delta
        data: {"type":"response.reasoning_text.delta","item_id":"rs_1","output_index":0,"delta":"机器与豆仓"}

        event: response.output_item.added
        data: {"type":"response.output_item.added","output_index":1,"item":{"id":"msg_1","type":"message","role":"assistant","content":[]}}

        event: response.output_text.delta
        data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":1,"delta":"正在读取"}

        event: response.output_text.delta
        data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":1,"delta":"状态…"}

        event: response.output_text.done
        data: {"type":"response.output_text.done","item_id":"msg_1","output_index":1,"text":"正在读取状态…"}

        event: response.output_item.done
        data: {"type":"response.output_item.done","output_index":1,"item":{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"正在读取状态…"}]}}

        event: response.output_item.added
        data: {"type":"response.output_item.added","output_index":2,"item":{"id":"fc_1","type":"function_call","call_id":"call_a","name":"get_machine_status","arguments":""}}

        event: response.function_call_arguments.delta
        data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":2,"delta":"{\\"detail\\":"}

        event: response.function_call_arguments.delta
        data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":2,"delta":"true}"}

        event: response.function_call_arguments.done
        data: {"type":"response.function_call_arguments.done","item_id":"fc_1","output_index":2,"name":"get_machine_status","arguments":"{\\"detail\\":true}"}

        event: response.output_item.done
        data: {"type":"response.output_item.done","output_index":2,"item":{"id":"fc_1","type":"function_call","call_id":"call_a","name":"get_machine_status","arguments":"{\\"detail\\":true}"}}

        event: response.output_item.added
        data: {"type":"response.output_item.added","output_index":3,"item":{"id":"fc_2","type":"function_call","call_id":"call_b","name":"list_beans","arguments":""}}

        event: response.output_item.done
        data: {"type":"response.output_item.done","output_index":3,"item":{"id":"fc_2","type":"function_call","call_id":"call_b","name":"list_beans","arguments":"{\\"limit\\":5}"}}

        event: response.completed
        data: {"type":"response.completed","response":{"id":"resp_1","status":"completed","output":[{"id":"fc_1","type":"function_call","call_id":"call_a","name":"get_machine_status","arguments":"{\\"detail\\":true}"},{"id":"fc_2","type":"function_call","call_id":"call_b","name":"list_beans","arguments":"{\\"limit\\":5}"}],"usage":{"input_tokens":120,"output_tokens":45,"output_tokens_details":{"reasoning_tokens":18}}}}

        data: [DONE]

        """
        // Split across arbitrary tiny chunks to stress SSE framer boundary handling.
        let rawBytes = Data(sse.utf8)
        let chunks: [Data] = stride(from: 0, to: rawBytes.count, by: 37).map { start in
            rawBytes.subdata(in: start..<min(start + 37, rawBytes.count))
        }
        AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: chunks) }

        let eventsBox = AtomicBox<[AiStreamEvent]>([])
        let adapter = OpenAICompatibleAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
        let completion = try await adapter.streamTurn(
            AiCanonicalTurnRequest(
                profile: profile,
                systemPrompt: "sys",
                messages: [AiCanonicalMessage(role: .user, text: "check")],
                tools: [
                    AiCanonicalToolDeclaration(name: "get_machine_status", description: "status", parametersJSONSchema: #"{"type":"object"}"#),
                    AiCanonicalToolDeclaration(name: "list_beans", description: "beans", parametersJSONSchema: #"{"type":"object"}"#),
                ],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 1_024
            ),
            expectedRevision: keyStore.revision,
            sendPermit: { true }
        ) { ev in
            eventsBox.modify { $0.append(ev) }
        }

        #expect(completion.finishReason == .toolCalls)
        #expect(completion.text == "正在读取状态…")
        #expect(completion.reasoningContent == "先检查机器与豆仓")
        #expect(completion.usage == AiTokenUsage(inputTokens: 120, outputTokens: 45, reasoningTokens: 18))
        #expect(completion.toolCalls.count == 2)
        #expect(completion.toolCalls[0] == AiToolCall(id: "call_a", providerCallId: "call_a", name: "get_machine_status", argumentsJSON: #"{"detail":true}"#))
        #expect(completion.toolCalls[1] == AiToolCall(id: "call_b", providerCallId: "call_b", name: "list_beans", argumentsJSON: #"{"limit":5}"#))

        let events = eventsBox.get()
        #expect(events.contains(.reasoningDelta("先检查")))
        #expect(events.contains(.reasoningDelta("机器与豆仓")))
        #expect(events.contains(.textDelta("正在读取")))
        #expect(events.contains(.textDelta("状态…")))
        #expect(events.contains(.toolCallDelta(index: 0, id: "call_a", name: "get_machine_status")))
        #expect(events.contains(.toolCallDelta(index: 1, id: "call_b", name: "list_beans")))
        #expect(events.contains(.usage(AiTokenUsage(inputTokens: 120, outputTokens: 45, reasoningTokens: 18))))
    }

    @Test("sseSupportsDoneOnlyMessageAndCompletedOutputFallbackWithoutDeltas")
    func sseSupportsDoneOnlyMessageAndCompletedOutputFallbackWithoutDeltas() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let profile = makeOpenAIGpt6Profile(id: "gpt6-done-only", modelId: "gpt-6.2-astra")
        try keyStore.save(apiKey: "sk-openai-done-only-1234", forProfileId: profile.id)

        let routeId = "resp-done-only-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        // No `event:` lines (JSON top-level `type` only), no text/argument deltas — only `output_item.done` & `response.completed`.
        let sse = """
        data: {"type":"response.output_item.done","output_index":0,"item":{"id":"msg_done","type":"message","role":"assistant","content":[{"type":"output_text","text":"直接完成文本"}]}}

        data: {"type":"response.completed","response":{"id":"resp_done","status":"completed","output":[{"id":"msg_done","type":"message","role":"assistant","content":[{"type":"output_text","text":"直接完成文本"}]},{"id":"fc_only_completed","type":"function_call","call_id":"call_late","name":"list_curves","arguments":"{}"}],"usage":{"input_tokens":12,"output_tokens":7}}}

        """
        AiStubURLProtocol.register(routeId: routeId) { _ in .sse(chunks: [Data(sse.utf8)]) }

        let eventsBox = AtomicBox<[AiStreamEvent]>([])
        let adapter = OpenAICompatibleAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))
        let completion = try await adapter.streamTurn(
            AiCanonicalTurnRequest(
                profile: profile,
                systemPrompt: nil,
                messages: [AiCanonicalMessage(role: .user, text: "hi")],
                tools: [],
                thinkingEnabled: false,
                reasoningEffort: .low,
                maxTokens: 256
            ),
            expectedRevision: keyStore.revision,
            sendPermit: { true }
        ) { ev in
            eventsBox.modify { $0.append(ev) }
        }

        #expect(completion.finishReason == .toolCalls)
        #expect(completion.text == "直接完成文本")
        #expect(completion.toolCalls.count == 1)
        #expect(completion.toolCalls[0] == AiToolCall(id: "call_late", providerCallId: "call_late", name: "list_curves", argumentsJSON: "{}"))
        #expect(eventsBox.get().contains(.textDelta("直接完成文本")))
    }

    // MARK: - 4. Incomplete, Refusal, Error, Truncated EOF & Tool Validation Guards

    @Test("incompleteMaxOutputTokensReturnsPartialCompletionWithZeroToolsAndRefusalAndErrorsThrowCorrectKinds")
    func incompleteMaxOutputTokensReturnsPartialCompletionWithZeroToolsAndRefusalAndErrorsThrowCorrectKinds() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }
        let profile = makeOpenAIGpt6Profile(id: "gpt6-guards")
        try keyStore.save(apiKey: "sk-openai-guards-1234", forProfileId: profile.id)

        let routeId = "resp-guards-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let adapter = OpenAICompatibleAdapter(transport: makeTransport(keyStore: keyStore, routeId: routeId))

        func makeReq(maxResponseBytes: Int = AiChatPolicy.maxResponseBytes) -> AiCanonicalTurnRequest {
            AiCanonicalTurnRequest(
                profile: profile,
                systemPrompt: nil,
                messages: [AiCanonicalMessage(role: .user, text: "test")],
                tools: [],
                thinkingEnabled: false,
                reasoningEffort: .low,
                maxTokens: 256,
                maxResponseBytes: maxResponseBytes
            )
        }

        // 1. response.incomplete(max_output_tokens) with truncated partial tool call -> .length + AiPartialCompletion + ZERO tools!
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            event: response.output_text.delta
            data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"delta":"部分回复"}

            event: response.output_item.added
            data: {"type":"response.output_item.added","output_index":1,"item":{"id":"fc_cut","type":"function_call","call_id":"call_cut","name":"list_curves","arguments":""}}

            event: response.function_call_arguments.delta
            data: {"type":"response.function_call_arguments.delta","item_id":"fc_cut","output_index":1,"delta":"{\\"broken"}

            event: response.incomplete
            data: {"type":"response.incomplete","response":{"id":"resp_inc","status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"usage":{"input_tokens":50,"output_tokens":256}}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        let partial = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        #expect(partial.finishReason == .length)
        #expect(partial.toolCalls.isEmpty)
        #expect(partial.partialCompletion?.text == "部分回复")
        #expect(partial.usage == AiTokenUsage(inputTokens: 50, outputTokens: 256, reasoningTokens: 0))

        // 2. response.incomplete(content_filter) -> .refused.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [Data("data: {\"type\":\"response.incomplete\",\"response\":{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"content_filter\"}}}\n\n".utf8)])
        }
        await #expect(throws: AiFailure(kind: .refused)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 3. response.refusal.delta + response.completed -> .refused.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            event: response.refusal.delta
            data: {"type":"response.refusal.delta","delta":"I cannot help with that."}

            event: response.completed
            data: {"type":"response.completed","response":{"status":"completed","output":[]}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        await #expect(throws: AiFailure(kind: .refused)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 4. response.output_item.done containing message refusal part -> .refused.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            data: {"type":"response.output_item.done","output_index":0,"item":{"id":"msg_ref","type":"message","role":"assistant","content":[{"type":"refusal","refusal":"blocked"}]}}

            data: {"type":"response.completed","response":{"status":"completed","output":[]}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        await #expect(throws: AiFailure(kind: .refused)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 5. response.failed with rate_limit -> .rateLimit; policy -> .refused; generic -> .protocol.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [Data("data: {\"type\":\"response.failed\",\"response\":{\"status\":\"failed\",\"error\":{\"code\":\"rate_limit_exceeded\",\"message\":\"Too many requests\"}}}\n\n".utf8)])
        }
        await #expect(throws: AiFailure(kind: .rateLimit)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [Data("event: error\ndata: {\"type\":\"error\",\"error\":{\"code\":\"policy_violation\",\"message\":\"Disallowed by safety policy\"}}\n\n".utf8)])
        }
        await #expect(throws: AiFailure(kind: .refused)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [Data("data: {\"type\":\"response.failed\",\"response\":{\"status\":\"failed\",\"error\":{\"code\":\"server_error\",\"message\":\"upstream boom\"}}}\n\n".utf8)])
        }
        await #expect(throws: AiFailure(kind: .protocol)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 6. Truncated EOF without response.completed/incomplete (even with [DONE]) -> Fail-Closed .protocol!
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [
                Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"半截输出\"}\n\n".utf8),
                Data("data: [DONE]\n\n".utf8),
            ])
        }
        await #expect(throws: AiFailure(kind: .protocol)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 7. Exceeding maxToolCallsPerTurn -> .toolLimit.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            var lines: [String] = []
            for idx in 0..<(AiChatPolicy.maxToolCallsPerTurn + 1) {
                lines.append("data: {\"type\":\"response.output_item.done\",\"output_index\":\(idx),\"item\":{\"id\":\"fc_\(idx)\",\"type\":\"function_call\",\"call_id\":\"call_\(idx)\",\"name\":\"list_curves\",\"arguments\":\"{}\"}}\n\n")
            }
            lines.append("data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[]}}\n\n")
            return .sse(chunks: [Data(lines.joined().utf8)])
        }
        await #expect(throws: AiFailure(kind: .toolLimit)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 8. Malformed JSON arguments or empty call_id -> .protocol.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            data: {"type":"response.output_item.done","output_index":0,"item":{"id":"fc_bad","type":"function_call","call_id":"call_bad","name":"list_curves","arguments":"not-json"}}

            data: {"type":"response.completed","response":{"status":"completed","output":[]}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        await #expect(throws: AiFailure(kind: .protocol)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            data: {"type":"response.output_item.done","output_index":0,"item":{"id":"fc_empty_id","type":"function_call","call_id":"","name":"list_curves","arguments":"{}"}}

            data: {"type":"response.completed","response":{"status":"completed","output":[]}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        await #expect(throws: AiFailure(kind: .protocol)) {
            _ = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }

        // 8b. SSE `event:` header works even when JSON omits top-level `type`.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            event: response.output_text.delta
            data: {"item_id":"msg_ev","output_index":0,"delta":"来自event头"}

            event: response.completed
            data: {"response":{"status":"completed","output":[]}}

            """
            return .sse(chunks: [Data(sse.utf8)])
        }
        let headerOnly = try await adapter.streamTurn(makeReq(), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        #expect(headerOnly.finishReason == .stop)
        #expect(headerOnly.text == "来自event头")

        // 9. Response bytes cap enforced.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let big = String(repeating: "x", count: 1_200)
            return .sse(chunks: [
                Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"\(big)\"}\n\n".utf8),
                Data("data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[]}}\n\n".utf8),
            ])
        }
        await #expect(throws: AiFailure(kind: .protocol)) {
            _ = try await adapter.streamTurn(makeReq(maxResponseBytes: 1_024), expectedRevision: keyStore.revision, sendPermit: { true }, onEvent: { _ in })
        }
    }

    // MARK: - 5. testConnection & HTTP 400 Classification for Responses API

    @Test("testConnectionRoutesGpt6ToResponsesEndpointAndHttp400ClassifiesInputAndInstructionsSafely")
    func testConnectionRoutesGpt6ToResponsesEndpointAndHttp400ClassifiesInputAndInstructionsSafely() async throws {
        let (base, _, keyStore) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: base) }

        let profile = makeOpenAIGpt6Profile(id: "oai-gpt6-ping", modelId: "gpt-6.2-sol")
        try keyStore.save(apiKey: "sk-openai-gpt6-ping-1234", forProfileId: profile.id)

        let routeId = "gpt6-ping-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        AiStubURLProtocol.register(routeId: routeId) { _ in
            let sse = """
            event: response.output_text.delta
            data: {"type":"response.output_text.delta","item_id":"msg_ping","output_index":0,"delta":"OK"}

            event: response.completed
            data: {"type":"response.completed","response":{"id":"resp_ping","status":"completed","output":[],"usage":{"input_tokens":6,"output_tokens":2}}}

            """
            return .sse(chunks: [Data(sse.utf8)])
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
        #expect(sent.url?.absoluteString == "https://api.openai.com/v1/responses")
        let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect((body["store"] as? Bool) == false)
        #expect((body["max_output_tokens"] as? Int) == 256)
        #expect(body["reasoning"] == nil)
        #expect(body["tools"] == nil)

        // testConnection also handles response.incomplete(max_output_tokens) cleanly with zero tools.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .sse(chunks: [
                Data("data: {\"type\":\"response.incomplete\",\"response\":{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"max_output_tokens\"},\"usage\":{\"input_tokens\":6,\"output_tokens\":256}}}\n\n".utf8),
            ])
        }
        let lengthPing = try await transport.testConnection(
            profile: profile,
            expectedRevision: keyStore.revision,
            sendPermit: { true }
        )
        #expect(lengthPing.finishReason == .length)
        #expect(lengthPing.toolCalls.isEmpty)

        // Transport red line preserved on Responses endpoint: HTTP 302 redirect is strictly blocked.
        AiStubURLProtocol.register(routeId: routeId) { _ in
            .redirect(statusCode: 302, location: "https://evil.example.com/steal")
        }
        await #expect(throws: AiFailure(kind: .redirectBlocked, httpStatus: 302)) {
            _ = try await transport.testConnection(
                profile: profile,
                expectedRevision: keyStore.revision,
                sendPermit: { true }
            )
        }

        // HTTP 400 closed-set classification for Responses API parameters without leaking raw text.
        let inputParam400 = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"type":"invalid_request_error","param":"input","message":"Invalid input item RAW_SECRET_INPUT"}}"#.utf8)
        )
        #expect(inputParam400.providerParameter == .messages)
        #expect(!inputParam400.userFacingMessageZh.contains("RAW_SECRET_INPUT"))

        let instructions400 = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"type":"invalid_request_error","param":"instructions","message":"Invalid instructions RAW_SECRET_INST"}}"#.utf8)
        )
        #expect(instructions400.providerParameter == .messages)
        #expect(!instructions400.userFacingMessageZh.contains("RAW_SECRET_INST"))

        let inputImage400 = AiHttpErrorPolicy.makeBadRequestFailure(
            body: Data(#"{"error":{"type":"invalid_request_error","param":"input[0].content[1].image_url","message":"Invalid image"}}"#.utf8)
        )
        #expect(inputImage400.providerParameter == .image)
    }

    // MARK: - 6. End-to-End AiChatEngine Multi-Turn Tool Loop Over Responses API

    @Test("chatEngineCompletesMultiTurnToolCallLoopOverOpenAIResponsesAPIWithAllHoyiTools")
    func chatEngineCompletesMultiTurnToolCallLoopOverOpenAIResponsesAPIWithAllHoyiTools() async throws {
        let (base, sandbox, keyStore) = try makeSandbox(prefix: "resp-e2e-loop")
        defer { try? FileManager.default.removeItem(at: base) }

        let traceStore = TraceStore(directory: sandbox.tracesDirectory)
        let diagnostics = AiDiagnosticRecorder(traceStore: traceStore)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore, diagnostics: diagnostics)
        let usageStore = AiUsageStore(sandbox: sandbox)

        let profile = makeOpenAIGpt6Profile(id: "openai-gpt6-e2e", modelId: "gpt-6.2-sol")
        _ = try await profileStore.upsertProfile(profile)
        _ = try await profileStore.setActiveProfile(id: profile.id)
        try keyStore.save(apiKey: "sk-openai-e2e-loop-test-1234", forProfileId: profile.id)

        let routeId = "resp-e2e-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let requestCounter = AtomicBox(0)

        AiStubURLProtocol.register(routeId: routeId) { _ in
            let step = requestCounter.modify { count -> Int in
                count += 1
                return count
            }
            if step == 1 {
                // Round 1: model streams reasoning + requests 2 local HOYI.AI tools.
                let sse = """
                event: response.reasoning_summary_text.delta
                data: {"type":"response.reasoning_summary_text.delta","item_id":"rs_e2e_1","output_index":0,"delta":"查看设备状态与豆仓"}

                event: response.output_item.added
                data: {"type":"response.output_item.added","output_index":1,"item":{"id":"fc_e2e_1","type":"function_call","call_id":"call_hoyi_1","name":"get_machine_status","arguments":""}}

                event: response.function_call_arguments.delta
                data: {"type":"response.function_call_arguments.delta","item_id":"fc_e2e_1","output_index":1,"delta":"{}"}

                event: response.output_item.done
                data: {"type":"response.output_item.done","output_index":1,"item":{"id":"fc_e2e_1","type":"function_call","call_id":"call_hoyi_1","name":"get_machine_status","arguments":"{}"}}

                event: response.output_item.added
                data: {"type":"response.output_item.added","output_index":2,"item":{"id":"fc_e2e_2","type":"function_call","call_id":"call_hoyi_2","name":"list_beans","arguments":"{\\"include_archived\\":false}"}}

                event: response.output_item.done
                data: {"type":"response.output_item.done","output_index":2,"item":{"id":"fc_e2e_2","type":"function_call","call_id":"call_hoyi_2","name":"list_beans","arguments":"{\\"include_archived\\":false}"}}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_e2e_1","status":"completed","output":[],"usage":{"input_tokens":320,"output_tokens":42,"output_tokens_details":{"reasoning_tokens":15}}}}

                """
                return .sse(chunks: [Data(sse.utf8)])
            } else {
                // Round 2: model receives function_call_output items and produces final answer.
                let sse = """
                event: response.output_text.delta
                data: {"type":"response.output_text.delta","item_id":"msg_e2e_2","output_index":0,"delta":"机器 93°C 已就绪，"}

                event: response.output_text.delta
                data: {"type":"response.output_text.delta","item_id":"msg_e2e_2","output_index":0,"delta":"建议用浅烘埃塞豆 18g 萃取。"}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_e2e_2","status":"completed","output":[],"usage":{"input_tokens":480,"output_tokens":30,"output_tokens_details":{"reasoning_tokens":5}}}}

                """
                return .sse(chunks: [Data(sse.utf8)])
            }
        }

        let transport = makeTransport(keyStore: keyStore, routeId: routeId)
        let toolExecutor = FakeToolExecutor { call, _ in
            switch call.name {
            case "get_machine_status":
                return AiToolResult(
                    toolCallId: call.id,
                    providerCallId: call.providerCallId,
                    name: call.name,
                    contentJSON: #"{"boilerTempC":93.0,"ready":true}"#
                )
            default:
                return AiToolResult(
                    toolCallId: call.id,
                    providerCallId: call.providerCallId,
                    name: call.name,
                    contentJSON: #"{"beans":[{"name":"Ethiopia Washed","roast":"light"}]}"#
                )
            }
        }

        let engine = AiChatEngine(
            profileStore: profileStore,
            keyStore: keyStore,
            sessionStore: sessionStore,
            usageStore: usageStore,
            transport: transport,
            toolExecutor: toolExecutor,
            diagnostics: diagnostics
        )

        let outcome = try await engine.sendTurn(
            AiTurnInput(
                text: "现在机器状态如何？给我推荐一把萃取方案",
                thinkingEnabled: true,
                reasoningEffort: .high,
                localeIsZh: true
            )
        )

        #expect(outcome.isPartial == false)
        #expect(outcome.assistantMessage.text == "机器 93°C 已就绪，建议用浅烘埃塞豆 18g 萃取。")
        #expect(outcome.usage == AiTokenUsage(inputTokens: 800, outputTokens: 72, reasoningTokens: 20))

        let executedTools = await toolExecutor.recordedCalls()
        #expect(executedTools.map(\.id) == ["call_hoyi_1", "call_hoyi_2"])
        #expect(executedTools.map(\.providerCallId) == ["call_hoyi_1", "call_hoyi_2"])

        let recorded = AiStubURLProtocol.recordedRequests(for: routeId)
        #expect(recorded.count == 2)
        #expect(recorded[0].url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(recorded[1].url?.absoluteString == "https://api.openai.com/v1/responses")

        // Verify Round 1 payload carries flat HOYI.AI tools & store=false.
        let req1Body = try #require(JSONSerialization.jsonObject(with: recorded[0].body) as? [String: Any])
        #expect((req1Body["store"] as? Bool) == false)
        let req1Tools = try #require(req1Body["tools"] as? [[String: Any]])
        #expect(req1Tools.count == AiToolRegistry.toolDeclarations(for: profile.capabilities).count)
        #expect(req1Tools.allSatisfy { ($0["type"] as? String) == "function" && $0["function"] == nil })

        // Verify Round 2 payload sends exact `function_call` + `function_call_output` pairs back with zero `reasoning_content`.
        let req2Body = try #require(JSONSerialization.jsonObject(with: recorded[1].body) as? [String: Any])
        #expect((req2Body["store"] as? Bool) == false)
        let req2Input = try #require(req2Body["input"] as? [[String: Any]])
        // Expected order: user message, function_call #1, function_call #2, function_call_output #1, function_call_output #2.
        #expect(req2Input.count == 5)
        #expect((req2Input[0]["type"] as? String) == "message")
        #expect((req2Input[1]["type"] as? String) == "function_call")
        #expect((req2Input[1]["call_id"] as? String) == "call_hoyi_1")
        #expect((req2Input[2]["type"] as? String) == "function_call")
        #expect((req2Input[2]["call_id"] as? String) == "call_hoyi_2")
        #expect((req2Input[3]["type"] as? String) == "function_call_output")
        #expect((req2Input[3]["call_id"] as? String) == "call_hoyi_1")
        #expect((req2Input[3]["output"] as? String) == #"{"boilerTempC":93.0,"ready":true}"#)
        #expect((req2Input[4]["type"] as? String) == "function_call_output")
        #expect((req2Input[4]["call_id"] as? String) == "call_hoyi_2")
        for item in req2Input {
            #expect(item["reasoning_content"] == nil)
        }
    }

    @Test("responsesStatelessToolLoopIncludesAndReplaysEncryptedReasoningItemsWithinTurnOnlyAndStripsOnPersist")
    func responsesStatelessToolLoopIncludesAndReplaysEncryptedReasoningItemsWithinTurnOnlyAndStripsOnPersist() async throws {
        let (base, sandbox, keyStore) = try makeSandbox(prefix: "resp-enc-reason")
        defer { try? FileManager.default.removeItem(at: base) }

        let traceStore = TraceStore(directory: sandbox.tracesDirectory)
        let diagnostics = AiDiagnosticRecorder(traceStore: traceStore)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore, diagnostics: diagnostics)
        let usageStore = AiUsageStore(sandbox: sandbox)

        let profile = makeOpenAIGpt6Profile(id: "openai-gpt63-astra", modelId: "gpt-6.3-astra")
        _ = try await profileStore.upsertProfile(profile)
        _ = try await profileStore.setActiveProfile(id: profile.id)
        try keyStore.save(apiKey: "sk-openai-gpt63-test-1234", forProfileId: profile.id)

        let routeId = "resp-enc-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }
        let requestCounter = AtomicBox(0)

        AiStubURLProtocol.register(routeId: routeId) { _ in
            let step = requestCounter.modify { c -> Int in c += 1; return c }
            if step == 1 {
                let sse = """
                event: response.output_item.done
                data: {"type":"response.output_item.done","output_index":0,"item":{"id":"rs_astra_01","type":"reasoning","status":"completed","summary":[{"type":"summary_text","text":"查单杯历史"}],"encrypted_content":"gAAAAAB_ENCRYPTED_REASONING_TOKEN_01"}}

                event: response.output_item.done
                data: {"type":"response.output_item.done","output_index":1,"item":{"id":"fc_astra_01","type":"function_call","call_id":"call_astra_1","name":"extraction_history","arguments":"{\\"shotId\\":\\"shot-1\\"}"}}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_astra_1","status":"completed","output":[{"id":"rs_astra_01","type":"reasoning","status":"completed","summary":[{"type":"summary_text","text":"查单杯历史"}],"encrypted_content":"gAAAAAB_ENCRYPTED_REASONING_TOKEN_01"},{"id":"fc_astra_01","type":"function_call","call_id":"call_astra_1","name":"extraction_history","arguments":"{\\"shotId\\":\\"shot-1\\"}"}],"usage":{"input_tokens":200,"output_tokens":35,"output_tokens_details":{"reasoning_tokens":20}}}}

                """
                return .sse(chunks: [Data(sse.utf8)])
            } else {
                let sse = """
                event: response.output_text.delta
                data: {"type":"response.output_text.delta","item_id":"msg_astra_2","output_index":0,"delta":"复盘完成。"}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_astra_2","status":"completed","output":[],"usage":{"input_tokens":350,"output_tokens":20,"output_tokens_details":{"reasoning_tokens":8}}}}

                """
                return .sse(chunks: [Data(sse.utf8)])
            }
        }

        let transport = AiSafeTransport(
            keyStore: keyStore,
            diagnostics: diagnostics,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in try Task.checkCancellation() })
        )
        let toolExecutor = FakeToolExecutor { call, _ in
            AiToolResult(
                toolCallId: call.id,
                providerCallId: call.providerCallId,
                name: call.name,
                contentJSON: #"{"dataOnly":true,"items":[{"shotId":"shot-1"}],"status":"available","total":1,"truncated":false}"#
            )
        }

        let engine = AiChatEngine(
            profileStore: profileStore,
            keyStore: keyStore,
            sessionStore: sessionStore,
            usageStore: usageStore,
            transport: transport,
            toolExecutor: toolExecutor,
            diagnostics: diagnostics
        )

        let outcome = try await engine.sendTurn(
            AiTurnInput(text: "深度复盘这杯", thinkingEnabled: true, reasoningEffort: .high, localeIsZh: true)
        )
        #expect(outcome.assistantMessage.text == "复盘完成。")

        let recorded = AiStubURLProtocol.recordedRequests(for: routeId)
        #expect(recorded.count == 2)

        // Round 1 includes `reasoning.encrypted_content`.
        let req1Body = try #require(JSONSerialization.jsonObject(with: recorded[0].body) as? [String: Any])
        #expect((req1Body["include"] as? [String]) == ["reasoning.encrypted_content"])

        // Round 2 replays the verbatim `reasoning` item immediately BEFORE `function_call`, followed by `function_call_output`.
        let req2Body = try #require(JSONSerialization.jsonObject(with: recorded[1].body) as? [String: Any])
        #expect((req2Body["include"] as? [String]) == ["reasoning.encrypted_content"])
        let req2Input = try #require(req2Body["input"] as? [[String: Any]])
        #expect(req2Input.count == 4)
        #expect((req2Input[0]["type"] as? String) == "message")
        #expect((req2Input[1]["type"] as? String) == "reasoning")
        #expect((req2Input[1]["id"] as? String) == "rs_astra_01")
        #expect((req2Input[1]["encrypted_content"] as? String) == "gAAAAAB_ENCRYPTED_REASONING_TOKEN_01")
        #expect((req2Input[2]["type"] as? String) == "function_call")
        #expect((req2Input[2]["call_id"] as? String) == "call_astra_1")
        #expect((req2Input[3]["type"] as? String) == "function_call_output")
        #expect((req2Input[3]["call_id"] as? String) == "call_astra_1")

        // Persisted session MUST strip ephemeral encrypted reasoning items before disk save.
        for msg in outcome.session.protocolHistory.messages {
            #expect(msg.responsesReasoningItemsJSON == nil)
        }

        // Older-turn encrypted reasoning MUST NOT be replayed after a subsequent user message.
        let adapter = OpenAIResponsesAdapter(transport: transport)
        let crossTurnReq = try adapter.buildURLRequest(
            for: AiCanonicalTurnRequest(
                profile: profile,
                systemPrompt: "sys",
                messages: [
                    AiCanonicalMessage(role: .user, text: "turn 1"),
                    AiCanonicalMessage(
                        role: .assistant,
                        text: "answer 1",
                        responsesReasoningItemsJSON: #"[{"encrypted_content":"gAAAAAB_STALE","id":"rs_old","summary":[],"type":"reasoning"}]"#
                    ),
                    AiCanonicalMessage(role: .user, text: "turn 2"),
                ],
                tools: [],
                thinkingEnabled: true,
                reasoningEffort: .high,
                maxTokens: 256
            )
        )
        let crossBodyData = try #require(crossTurnReq.httpBody)
        let crossBody = try #require(JSONSerialization.jsonObject(with: crossBodyData) as? [String: Any])
        let crossInput = try #require(crossBody["input"] as? [[String: Any]])
        #expect(crossInput.allSatisfy { ($0["type"] as? String) != "reasoning" })

        // Verify sanitized diagnostics recorded Responses API flag & replayed reasoning count with zero encrypted blob leakage.
        let traceFiles = try FileManager.default.contentsOfDirectory(at: sandbox.tracesDirectory, includingPropertiesForKeys: nil)
        let allTraceText = try traceFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        #expect(allTraceText.contains(#""responsesApi":"true""#))
        #expect(allTraceText.contains(#""replayedReasoning":"1""#))
        #expect(!allTraceText.contains("gAAAAAB_ENCRYPTED_REASONING_TOKEN_01"))
    }
}
