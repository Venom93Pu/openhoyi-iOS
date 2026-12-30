# Proposal: m5e-openai-responses-api

## Why

真机 iPad（`v0.5.0-m5c`）诊断实证显示：用户使用既有 `OpenAI 官方` 配置（`https://api.openai.com/v1`，模型 `gpt-6.2-sol`）时，无工具的「测试连接」在 `/v1/chat/completions` 返回 HTTP 200，但携带 HOYI.AI 15 项本地工具的真实对话发往 `/v1/chat/completions` 被 OpenAI 返回 HTTP 400。原因在于 OpenAI 官方要求 `gpt-6.2-sol` / `gpt-6.2-astra` 等新代模型及 `*-pro` / `*-codex` 专属系列在工具调用与新特性场景走原生 `/v1/responses`（OpenAI Responses API）。

## What Changes

- **无感自动路由（零配置迁移）**：在 `OpenAICompatibleAdapter` 新增 `usesResponsesAPI(baseURL:modelId:)`，仅当 `protocolKind == .openAICompatible` 且 `baseURL` 显式以 `/responses` 结尾，或 `host` 为 `api.openai.com` / `*.openai.com` 且去除可选 `openai/` 前缀后的模型名匹配 `gpt-6*`、`gpt-7*`、`*-codex*`、`o3-pro*`、`o4-pro*`、`gpt-5-pro*`、`gpt-5.*-pro*` 时自动委派给 `OpenAIResponsesAdapter`；其余 OpenAI 兼容模型与网关 100% 保持 `/v1/chat/completions` 不变。
- **Responses API 端点策略**：在 `AiEndpointPolicy` 新增 `resolveResponsesURL(for:modelIdOverride:)`，完整复用现有 SSRF/HTTPS/LAN HTTP 校验红线与模型 ID 校验。
- **原生 `/v1/responses` 适配器与严格 SSE 状态机**：新增 `OpenAIResponsesAdapter` 与 `OpenAIResponsesSseCollector`，强制 `store: false`、`max_output_tokens`、扁平 `tools`、有序 `input`（`input_text` / `input_image` / `output_text` / `function_call` / `function_call_output`）、仅思考开启时发送 `reasoning.effort`（永不发 `"none"`）与 `expectJSONObject` 映射 `text.format.type = "json_object"`；严格解析全部 Responses SSE 事件、Fail-Closed 拦截截断 EOF、`max_output_tokens` 截断零工具返回 `AiPartialCompletion`。
- **HTTP 400 闭合集参数补齐**：在 `AiHttpErrorPolicy` 补齐 Responses API 字段 `input` / `instructions` 到 `.messages` 的安全脱敏映射（既有 `max_output_tokens` / `reasoning` 继续准确分类）。
- **全面单测覆盖**：新增 `OpenAIResponsesAdapterTests.swift` 并同步 `OpenAICompatibleRegressionTests.swift`。

## Non-Goals (Out of Scope)

- 不新增 `AiProviderProtocol` 枚举值、不改配置存储 Schema 或 23 组备份结构，确保老配置装包即用。
- 不启用 OpenAI 服务端有状态对话（`store: true` / `previous_response_id`），坚持隐私无状态传输。
- 不修改 `Sources/HoyiApp/**`、`Sources/HoyiData/**`、`Sources/HoyiNetwork/**`、`UITests/**`、`scripts/**` 或 `OpenHOYI.xcodeproj`。

## Capabilities

### New Capabilities
- `openai-responses-api`: 面向 OpenAI 新代模型及显式 `/responses` 网关的原生 `/v1/responses` 无状态流式 SSE 协议适配与多轮工具调用闭环。

### Modified Capabilities
- （零既有主规格破坏性变更；其余 OpenAI 兼容模型与三方网关 100% 保持既有 `/v1/chat/completions` 契约。）

## Impact

- 影响目标：`HoyiAI`（`Transport/`）与 `HoyiAITests`。
- 保持单 Target Universal 自签边界、既有 BLE 硬件安全门禁与 Release 1 MB 栈安全。
