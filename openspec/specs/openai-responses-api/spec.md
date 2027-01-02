# openai-responses-api Specification

## Purpose
规范 OpenHOYI iOS / iPadOS（`HoyiAI`）原生 OpenAI Responses API（`/v1/responses`）自动路由、端点安全校验、无状态请求编码、严格流式 SSE 状态机及多轮工具调用闭环；不触碰 BLE 硬件控制安全门禁与 iPad/iPhone 布局边界（本变更由离线单测验真，线上真机联调另行标注待验收）。

## Requirements

### Requirement: Automatic OpenAI Responses API Routing Without Breaking Legacy Configurations
`OpenAICompatibleAdapter` SHALL 提供 `usesResponsesAPI(baseURL:modelId:)`，仅当 `protocolKind == .openAICompatible` 且 `baseURL` 路径以 `/responses` 结尾，或 `host` 为 `api.openai.com`/`*.openai.com` 且去可选 `openai/` 前缀后的小写模型匹配 `gpt-6*`、`gpt-7*`、`*-codex*`、`o3-pro*`、`o4-pro*`、`gpt-5-pro*`、`gpt-5.*-pro*` 时自动委派 `OpenAIResponsesAdapter`。其余模型与三方网关 MUST 保持 `/v1/chat/completions`。

#### Scenario: Official GPT-6+ and pro/codex models or explicit responses URLs route to Responses API
- **GIVEN** 配置为 `openAICompatible`，且使用 `api.openai.com` 搭配 `gpt-6.2-sol`、`gpt-6.2-astra`、`o3-pro`、`gpt-5-pro`、`gpt-5.2-pro`、`gpt-5-codex`，或使用任意以 `/responses` 结尾的网关地址
- **WHEN** 调用 `OpenAICompatibleAdapter.usesResponsesAPI(baseURL:modelId:)` 与 `buildURLRequest(for:)`
- **THEN** 判定为 `true` 并委派 `OpenAIResponsesAdapter` 生成 `/responses` 请求

#### Scenario: Legacy OpenAI models and third-party gateways remain on Chat Completions
- **GIVEN** 配置为 `api.openai.com` 搭配 `gpt-4.1`、`gpt-4o`、`gpt-5`、`gpt-5-mini`、`o3`、`o4-mini`，或 OpenRouter、硅基流动、阿里百炼、Kimi、智谱、Ollama 与仿冒域名 `evil-openai.com`
- **WHEN** 调用 `OpenAICompatibleAdapter.usesResponsesAPI(baseURL:modelId:)`
- **THEN** 判定为 `false` 并 100% 沿用 `/v1/chat/completions` 契约

### Requirement: Responses Endpoint Resolution Preserving SSRF and Transport Security
`AiEndpointPolicy` SHALL 提供 `resolveResponsesURL(for:modelIdOverride:)`，完整复用 `validateCustomBaseURL` 的 HTTPS、SSRF 黑名单与显式局域网 HTTP 边界校验：路径以 `/responses` 结尾原样保留，以 `/chat/completions` 结尾替换为 `/responses`，`api.openai.com` 空或根路径拼 `/v1/responses`，其余拼 `<path>/responses`。传输层 MUST 复用 `AiSafeTransport.executeStream` 保持零重定向、密钥洗零与非 400 零字节读红线。

#### Scenario: Base URLs resolve deterministically while SSRF and plaintext public HTTP stay blocked
- **GIVEN** 合法 OpenAI 官方地址（空路径、`/v1`、`/v1/chat/completions`）、显式 `/v1/responses` 网关地址，以及 `http://example.com/v1` 或 `http://169.254.169.254/v1` 等非法地址
- **WHEN** 调用 `AiEndpointPolicy.resolveResponsesURL(for:modelIdOverride:)`
- **THEN** 合法地址准确解析为对应 `/responses` 端点，非法或未授权地址一律抛出 `AiFailure(kind: .endpointBlocked)`

### Requirement: Stateless OpenAI Responses Wire Request Encoding
`OpenAIResponsesAdapter` SHALL 编码严格无状态请求：固定 `stream: true`、`store: false`、`max_output_tokens`，非空系统提示写入 `instructions`，`input` 按序编码用户 `input_text`/`input_image`、助手 `output_text`/`function_call` 与工具 `function_call_output`（绝不输出 `reasoning_content`），`tools` 采用扁平 `function` 结构。`reasoning` MUST 仅在开启思考且模型支持时发送 `effort` 且永不发 `"none"`；`expectJSONObject` 映射 `text.format`。

#### Scenario: Multimodal history, flat tools, and reasoning guard encode accurately
- **GIVEN** 包含系统提示、带图片用户输入、历史助手工具调用、工具返回结果及扁平工具定义的请求，分别在开启与关闭思考下构造载荷
- **WHEN** 调用 `OpenAIResponsesAdapter.buildURLRequest(for:)`
- **THEN** 载荷恒含 `"store": false` 与 `"max_output_tokens"`，图片编码为 `input_image`，工具为扁平结构且无嵌套 `"function"`，历史 `call_id` 精确回传，开启思考写 `reasoning.effort` 而关闭思考完全省略 `reasoning`

### Requirement: Strict Fail-Closed Responses SSE Collector and Multi-Turn Tool Loop
`OpenAIResponsesSseCollector` SHALL 基于 `AiSseLineReader` 强制字节上限并同时兼容 SSE `event:` 与 JSON `"type"`，处理文本与推理增量、多工具参数流式拼接与无 delta `done` 回填、`usage`、`response.incomplete(max_output_tokens)` 零工具返回 `AiPartialCompletion`、`refusal` 抛 `.refused` 与错误分类；未达 `response.completed`/`response.incomplete` 即 EOF MUST 抛 `.protocol`。工具调用 MUST 校验上限、非空 `call_id`/`name` 与 JSON 对象参数。

#### Scenario: Full streaming lifecycle and AiChatEngine multi-turn tool loop succeed offline
- **GIVEN** `AiStubURLProtocol` 返回含推理摘要增量、多工具流式参数（及无 delta 仅 `done` 场景）、`usage` 与 `response.completed` 的 SSE 流，并接入 `AiChatEngine` 与 `testConnection`
- **WHEN** 执行单轮测试连接与多轮本地工具调用闭环（单元测试离线验真，线上真机联调待实机验收）
- **THEN** `testConnection` 走 `/v1/responses` 成功；`AiChatEngine` 正确执行本地工具并在下一轮通过 `function_call` 与 `function_call_output` 回传精确 `call_id` 完成最终回复

#### Scenario: Incomplete output, refusal, tool overflow, and truncated EOF fail safely
- **GIVEN** 流分别以 `response.incomplete(max_output_tokens)`、`refusal`/`content_filter`、超出 `maxToolCallsPerTurn` 工具数或缺失终态事件的截断 EOF 结束
- **WHEN** 经 `OpenAIResponsesSseCollector` 解析终结
- **THEN** `max_output_tokens` 返回 `.length` 的 `AiPartialCompletion` 且强制 0 工具执行，`refusal` 抛 `.refused`，工具超限抛 `.toolLimit`，截断 EOF 抛 `.protocol`

### Requirement: Stateless Reasoning Encrypted Content Continuity Across Tool Calls
`OpenAIResponsesAdapter` SHALL 在 `thinkingEnabled && supportsReasoningEffort` 且 `effort != "none"` 的无状态请求（`store: false`）中同时发送 `"include": ["reasoning.encrypted_content"]`；`OpenAIResponsesSseCollector` MUST 原样采集终态输出中含非空 `encrypted_content` 的 `type: "reasoning"` 项并在同一轮后续工具请求中按原序紧贴对应助手文本或 `function_call` 之前回传，绝不发送孤立推理项或 `reasoning_content`，且落盘持久化会话前 MUST 剥离加密推理块以防跨密钥/跨设备失效。

#### Scenario: Multi-step Responses tool loop includes and replays encrypted reasoning items verbatim before function calls
- **GIVEN** 配置为 `api.openai.com` 搭配 `gpt-6.3-astra` 且开启深度思考（`reasoningEffort: .high`），第一轮 SSE 返回含 `encrypted_content` 的 `type: "reasoning"` 项与 `function_call`
- **WHEN** `AiChatEngine` 执行工具并发起第二轮 `/v1/responses` 请求，随后完成本轮并持久化会话
- **THEN** 第一轮与第二轮请求均 MUST 包含 `"include": ["reasoning.encrypted_content"]`，第二轮 `input` MUST 在 `function_call` 之前原样回传该 `reasoning` 项（含 `id`/`type`/`summary`/`encrypted_content`），且最终持久化到 `AiSessionStore` 的消息 MUST 已剥离加密推理块

#### Scenario: Non-thinking requests and older-turn history never emit include or stale encrypted reasoning items
- **GIVEN** 思考关闭的请求或包含历史旧轮次消息的多轮对话
- **WHEN** 调用 `OpenAIResponsesAdapter.buildURLRequest(for:)`
- **THEN** 思考关闭时 MUST 省略 `reasoning` 与 `include`；开启思考时旧轮次助手消息 MUST 不回传过期的加密推理项，且绝不发送无后续助手项的孤立 `reasoning` 项
