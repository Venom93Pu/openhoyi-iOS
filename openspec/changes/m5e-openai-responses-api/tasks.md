# Tasks: m5e-openai-responses-api

## 1. OpenSpec Specification

- [x] 1.1 创建 OpenSpec 变更 `openspec/changes/m5e-openai-responses-api/` 并运行 `openspec validate --all --strict --no-interactive` 确认 0 错 0 警

## 2. TDD Tests First (`HoyiAITests`)

- [x] 2.1 新建 `Tests/HoyiAITests/OpenAIResponsesAdapterTests.swift`，覆盖路由判定矩阵、端点 URL 解析与 SSRF 护栏、请求编码（`store: false`、`max_output_tokens`、`instructions`、多模态 `input_image`、扁平 `tools`、多轮 `function_call`/`function_call_output`、`reasoning.effort` 永不发 `"none"`、`text.format`）、Responses SSE 全路径、`testConnection`、`AiHttpErrorPolicy` 400 映射及 `AiChatEngine` 多轮工具调用闭环
- [x] 2.2 同步 `Tests/HoyiAITests/OpenAICompatibleRegressionTests.swift` 中以 `gpt-6.2-sol` 测旧 Chat Completions 路径的用例改为 `gpt-5`，确保两条协议路径均获完整回归保护

## 3. Transport Implementation (`HoyiAI`)

- [x] 3.1 在 `Sources/HoyiAI/Transport/AiEndpointPolicy.swift` 实现 `resolveResponsesURL(for:modelIdOverride:)`，完整复用 SSRF/HTTPS/LAN HTTP 校验红线
- [x] 3.2 在 `Sources/HoyiAI/Transport/AiHttpErrorPolicy.swift` 补齐 `input` / `instructions` 参数闭合集映射
- [x] 3.3 新建 `Sources/HoyiAI/Transport/OpenAIResponsesAdapter.swift`，实现 `OpenAIResponsesAdapter` 与严格 Fail-Closed 状态机 `OpenAIResponsesSseCollector`
- [x] 3.4 在 `Sources/HoyiAI/Transport/OpenAICompatibleAdapter.swift` 新增 `usesResponsesAPI(baseURL:modelId:)` 并将命中请求透明委派给 `OpenAIResponsesAdapter`

## 4. Verification & Commit Gates

- [x] 4.1 执行必过验收：`openspec validate --all --strict --no-interactive`、`swift test --filter HoyiAITests`（100% PASS，0 警告）与 `python3 scripts/audit_public_safety.py --fast`（0 findings）
- [x] 4.2 更新本任务清单勾选状态，以个人 Git 身份提交至本地工作分支（严禁 `git push`）
