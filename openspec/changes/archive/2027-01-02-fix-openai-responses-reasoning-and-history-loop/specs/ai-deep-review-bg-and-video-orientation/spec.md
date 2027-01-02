## MODIFIED Requirements

### Requirement: In-Turn Duplicate Tool Call Guard & Physics Diagnostics Caching
`AiChatEngine` SHALL 保留默认 `AiRequestBudgetConfiguration.unlimited` 配置与完整工具列表（不摘除任何工具，不因软命中强切 `tools: []`），并对只读存储工具提供非侵入式软缓存：等价参数（忽略空字符串/空值过滤项）重复返回 `already_fetched`；`extraction_history` 无过滤全库已完整返回后再次无过滤查询返回 `all_history_already_fetched`；连续参数报错返回 `repeated_tool_error_guard`；显式带过滤条件查询、合法顺序翻页与实时 `current_status` 均不受限。`AiToolRegistry` 与 `OpenMcpToolRegistry` MUST 复用共享采样/物理诊断缓存。

#### Scenario: Repeated identical extraction_history calls in one turn are intercepted gracefully
- **WHEN** 模型在同一轮内连续两次使用等价参数调用 `extraction_history`
- **THEN** `AiChatEngine` SHALL 仅执行首次底层查询，第二次直接返回可恢复的 `already_fetched` 引导 JSON，且不从 `tools` 列表移除任何工具

#### Scenario: Unfiltered re-query after full history returned gets soft cache while filtered queries and all tools remain available
- **GIVEN** `extraction_history` 已无过滤完整返回全库记录（`allRecordsReturned: true`）
- **WHEN** 模型在同一轮再次发起无过滤 `extraction_history`（如调整 `limit`/`offset`），随后又发起带显式过滤条件的查询或调用其他工具
- **THEN** 重复无过滤查询 MUST 返回温和的 `all_history_already_fetched` 提示，且 `extraction_history` 及全部其余工具 MUST 保持在 `tools` 声明中并正常响应带过滤条件的查询

#### Scenario: Legitimate forward pagination and live current_status polling remain unrestricted
- **GIVEN** 历史记录总数超过单页上限且模型按 `nextOffset` 顺序翻页，或默认无上限模式下模型连续轮询 `current_status`
- **WHEN** 在 `AiChatEngine` 中执行该轮工具调用
- **THEN** 合法顺序翻页、多条件历史筛选与 `current_status` 轮询均 MUST 正常放行且不触发人工次数熔断

## ADDED Requirements

### Requirement: Extraction History Filter Normalization, Error Honesty & Sanitized Tool Diagnostics
`extraction_history`（HOYI.AI）与 `list_extraction_history`（Open MCP）SHALL 将空白过滤字符串归一化为未过滤（`nil`）、将 `invalid_arguments` 结果明确标为 `isError: true`，并在响应中提供 `unfilteredTotal`、`allRecordsReturned` 与 0 匹配引导 `hint`；`AiDiagnosticRecorder` MUST 在 `ai.tool_executed` 与 `ai.request_started` 中仅记录严格封闭集合的零 PII 诊断字段（参数键名、结果分类、条数与 Responses/推理回传标记），且 `AiStreamProgressView` SHALL 区分已复用/缓存步骤。

#### Scenario: Empty-string filters normalize cleanly and zero-match filtered queries expose unfilteredTotal hint
- **WHEN** 模型调用 `extraction_history` 传入空字符串 `curveId: ""` 或传入无匹配过滤条件（库内仍有历史记录）
- **THEN** 空字符串过滤条件 MUST 等价于未过滤返回正常记录；真实无匹配过滤 MUST 返回 `items: []`、`unfilteredTotal > 0` 与引导 `hint`，且诊断日志仅记录脱敏参数键名与封闭结果枚举而绝不写入敏感文本
