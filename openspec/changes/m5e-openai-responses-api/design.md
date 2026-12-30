# Design: m5e-openai-responses-api

## Context

`HoyiAI` 已有四种原生协议适配器（`DeepSeekOfficialAdapter`、`OpenAICompatibleAdapter`、`AnthropicNativeAdapter`、`GeminiNativeAdapter`），均由 `AiWireAdapterFactory` 构建并共享 `AiSafeTransport`（临时会话、零重定向、密钥洗零、非 400 零字节读、400 闭合集脱敏）。实机验证发现 `OpenAI 官方` 配置下 `gpt-6.2-sol` 携带 15 项 HOYI.AI 工具请求 `/v1/chat/completions` 触发 HTTP 400，需要原生对接 OpenAI `/v1/responses` 流式接口。

## Goals / Non-Goals

**Goals:**
- 让用户现有 `OpenAI 官方`（`protocolKind == .openAICompatible`）配置零迁移直连 `/v1/responses`，同时支持任意显式配置 `/responses` 路径的兼容网关。
- 严格遵循无状态隐私（`store: false`）、扁平工具定义、`call_id` 精确回传与 `reasoning.effort` 合规下发（永不发 `"none"`）。
- 实现 Fail-Closed 严格 Responses SSE 状态机，完整覆盖增量文本、推理摘要、多工具参数拼接、无 delta 仅 `done` 回填、`usage`、`incomplete(max_output_tokens)` 零工具截断与 `refusal`/错误映射。
- 100% 保持 `gpt-4.1`、`gpt-4o`、`gpt-5`、`gpt-5-mini`、`o3`、`o4-mini` 及 OpenRouter/硅基流动/阿里百炼/Kimi/智谱/Ollama/LM Studio 原 `/v1/chat/completions` 零回归。

**Non-Goals:**
- 不新增独立 `AiProviderProtocol` 协议分支，不改动 UI 表单或本地存储结构。
- 不使用 `previous_response_id` 或任何服务端状态持久化特性。

## Decisions

### 1. 路由判定与端点解析（零配置破坏）
- **决定**：
  - `OpenAICompatibleAdapter.usesResponsesAPI(baseURL:modelId:)` 按以下两条规则判定：
    1. 规范化后的 `baseURL`（`nil`/空串回落 `https://api.openai.com/v1`）路径去除尾斜杠后以 `/responses` 结尾；或
    2. 解析后 host（去尾点小写）为 `api.openai.com` 或 `*.openai.com`（拒绝 `evil-openai.com` 等仿冒域名），且去除可选 `openai/` 前缀后的小写 `modelId` 匹配：`gpt-6*`、`gpt-7*`（按边界防误伤 `gpt-60`/`gpt-70`）、`*-codex*`（含 `codex-*`）、`o3-pro*`、`o4-pro*`、`gpt-5-pro*`、`gpt-5.*-pro*`。
  - 当命中路由时，`OpenAICompatibleAdapter.buildURLRequest` 与 `streamTurn` 透明委派给 `OpenAIResponsesAdapter(transport: transport)`，自动覆盖 `AiChatEngine`、`testConnection`、`AutomaticShotReviewController` 与 `AiContextCompactor` 全链路。
  - `AiEndpointPolicy.resolveResponsesURL(for:modelIdOverride:)` 复用 `AiModelPolicy.isValidModelId` 与 `validateCustomBaseURL` 全部 SSRF/HTTPS/LAN 校验：路径以 `/responses` 结尾原样保留；以 `/chat/completions` 结尾替换为 `/responses`；`api.openai.com` 空/根路径拼 `/v1/responses`；其余拼 `<path>/responses`。

### 2. 无状态请求编码（`OpenAIResponsesAdapter`）
- **决定**：
  - 顶层必填：`model`、`stream: true`、`store: false`、`max_output_tokens: request.maxTokens`、`input`（有序项数组）；`instructions` 仅在 `systemPrompt` 非空时写入。
  - `input` 映射：`.user` → `{"type":"message","role":"user","content":[input_text?, input_image...]}`（`input_image.image_url` 为 `"data:<mime>;base64,<b64>"` 字符串，且受 `ensureVisionAllowed` 保护）；`.assistant` → 非空文本输出 `output_text` 消息项，每个 `toolCall` 输出 `{"type":"function_call","call_id": call.providerCallId ?? call.id, "name":..., "arguments":...}`（绝不输出 `reasoning_content`）；`.tool` → 每个 `toolResult` 输出 `{"type":"function_call_output","call_id": res.providerCallId ?? res.toolCallId, "output": res.contentJSON}`。
  - 扁平 `tools`：`{"type":"function","name":...,"description":...,"parameters":schema}`，绝不嵌套 `"function"`。
  - `reasoning`：仅在 `thinkingEnabled && profile.capabilities.supportsReasoningEffort` 时写入 `["effort": request.reasoningEffort.openAIWireValue]`（严禁写入 `"none"`，亦不盲目下发可能触发组织校验 400 的 `summary` 字段）。
  - `text`：仅在 `expectJSONObject == true` 时写入 `["format": ["type": "json_object"]]`。

### 3. 严格 Responses SSE 状态机（`OpenAIResponsesSseCollector`）
- **决定**：
  - 复用 `AiSseLineReader` 强制 `maxWireStreamBytes` 与 `maxResponseBytes` 上限；同时兼容 SSE `event:` 与 JSON 顶层 `"type"`。
  - 维护去重文本状态（防止 `output_text.delta` + `output_text.done` + `output_item.done` 重复拼接）与按 `item_id` / `call_id` / `output_index` 联合索引的 `ToolCallDraft` 槽位（因为 `output_index` 可被 `reasoning`/`message` 占用而不必从 0 开始）。
  - `response.completed` 提取 `usage`（含 `output_tokens_details.reasoning_tokens`）、核对 `response.output` 中可能遗漏的 `function_call`/`refusal`、进入 `.completed` 终态；`response.incomplete` 在 `max_output_tokens` 时返回 `.length`（`AiPartialCompletion`，强制 0 工具执行），在 `content_filter` 时抛 `.refused`，其余抛 `.protocol`；`response.failed`/`error` 分别映射 `rate_limit` → `.rateLimit`、`content_filter`/`policy` → `.refused`、其余 `.protocol`。
  - 兼容可选尾帧 `data: [DONE]`；未观测到 `response.completed` 或 `response.incomplete` 即 EOF 时 Fail-Closed 抛 `.protocol`。
  - 全部 `AiToolCall` 保存 `id = call_id` 与 `providerCallId = call_id`，严格校验 `<= AiChatPolicy.maxToolCallsPerTurn`、非空 `call_id`/`name` 与合法 JSON Object 参数。

### 4. HTTP 400 闭合集参数识别（`AiHttpErrorPolicy`）
- **决定**：在 `classifyParameter` 中补充 Responses API 参数 `input`（`input`、`input[...]`、`input.*`）与 `instructions` 映射到 `.messages`，同时保持 `image`/`tool`/`file` 优先识别，避免误分类 `input_image` 或 `input_schema`。

## Risks / Trade-offs

- **[Risk] 既有回归测试曾以 `gpt-6.2-sol` 断言 Chat Completions 载荷** → Mitigation：同步调整 `OpenAICompatibleRegressionTests` 中 Chat Completions 回归用例改用 `gpt-5`，保留 `usesMaxCompletionTokens` 覆盖并在 `OpenAIResponsesAdapterTests` 完整验证 `gpt-6.2-sol` 的 Responses 路径。
- **[Risk] 网关省略 delta 仅发 `done` 或附加 `data: [DONE]`** → Mitigation：状态机显式支持 `output_item.done` / `function_call_arguments.done` / `response.completed.output` 兜底补齐且去重，并安全接受终态后的可选 `[DONE]`。
- **[Risk] 真实 OpenAI 线上账户与真机 iPad 工具闭环验证边界** → Mitigation：本变更在 `HoyiAITests` 通过离线确定性 `AiStubURLProtocol` 完成单测与 `AiChatEngine` 多轮工具闭环验收；真机连接 OpenAI 线上 `gpt-6.2-sol` 实测标注为「待真机联调验收」。
