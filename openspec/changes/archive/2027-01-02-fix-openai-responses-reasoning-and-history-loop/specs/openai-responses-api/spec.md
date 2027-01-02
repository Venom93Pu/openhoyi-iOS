## ADDED Requirements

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
