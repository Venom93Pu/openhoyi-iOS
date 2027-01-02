# Proposal: OpenAI Responses 无状态推理链回传与历史工具透明度增强

## Why
真机使用 OpenAI 官方 `gpt-6.3-astra`（`https://api.openai.com/v1`、`思考: 高`）进行单杯深度复盘时，请求路由至 `/v1/responses` 无状态模式（`store: false`），但仍连续触发 17–153 次 `extraction_history`（全部 `isError: false`）。根因有二：
1. `OpenAIResponsesAdapter` 未发送 `"include": ["reasoning.encrypted_content"]`，也未采集和按原序回传响应中的 `type: "reasoning"` 加密推理项，导致模型每调一次工具就彻底丢失上一轮推理记忆，反复“失忆重查”；
2. `extraction_history` 未把空字符串过滤值归一化为 `nil`、未把 `DomainReadOnlyQuery` 的 `invalid_arguments` 映射为 `isError: true`、未返回 `unfilteredTotal`/`allRecordsReturned`，且 `ai.tool_executed` 诊断事件缺少脱敏参数键名与结果分类。

## What Changes
- **OpenAI Responses API 无状态加密推理链连续性**：`OpenAIResponsesAdapter` 在开启思考时携带 `"include": ["reasoning.encrypted_content"]`，`OpenAIResponsesSseCollector` 原样采集含非空 `encrypted_content` 的 `type: "reasoning"` 输出项，仅在当前轮工具调用循环内紧贴对应助手消息/`function_call` 之前原序回传，落盘持久化前自动剥离以防跨设备/换 Key 引发 400 或体积膨胀。
- **非侵入式软去重与工具完全保留**：不摘除任何工具、不强制切换 `tools: []`、不给列表查询设置人为次数上限；仅在已有 `already_fetched` 与 `repeated_tool_error_guard` 基础上，为“无过滤全库历史已完整返回后再次无过滤重查”提供温和的 `all_history_already_fetched` 缓存提示（带过滤查询、分页与所有其他读取/提案工具始终畅通）。
- **工具过滤归一化、错误透传与脱敏可观测性**：`extraction_history` 归一化空白过滤词为 `nil`、返回 `unfilteredTotal` 与 `allRecordsReturned` 及 0 匹配提示，并将 `invalid_arguments` 映射为 `isError: true`；`AiDiagnostics` 增补严格封闭枚举/键名/计数的零 PII 诊断字段，`AiStreamProgressView` 区分已复用/缓存步骤图标。

## Non-Goals / Out-of-Scope
- 不改用服务端有状态 `store: true` / `previous_response_id`（坚持本地零服务端留存隐私边界）。
- 不摘除模型工具列表，不收紧 `AiRequestBudgetConfiguration.unlimited` 全局默认配置，不影响实时 `current_status`、联网搜索、多条件历史筛选或写提案确认流。
- 不修改 BLE 硬件安全门禁、设备布局或任何付费 Entitlements 边界。
