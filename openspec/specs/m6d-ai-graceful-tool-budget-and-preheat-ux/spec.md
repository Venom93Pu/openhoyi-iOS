# m6d-ai-graceful-tool-budget-and-preheat-ux Specification

## Purpose
保障 HOYI.AI 高推理模型多步查表不因固定 16 次工具上限直接报错丢弃结果（提升预算、补齐采样分页引导、触顶时自动以 `tools: []` 优雅收尾输出结论并保留硬熔断），同时彻底解耦咖啡机正常预热等温态（`.waitingTemp`）与在途 BLE 写回读标志（`machineWritePendingBusy`），消除预热期间的误报并保持完整硬件安全门禁。

## Requirements

### Requirement: Graceful Tool-Budget Finalization Without Discarding Evidence
`AiRequestBudgetConfiguration` SHALL default all 6 limits (`maxToolCalls`, `maxWebSearches`, `maxModelRequests`, `maxLoopSteps`, `maxCumulativeToolBytes`, `wallTimeoutSeconds`) to `nil` (unlimited) with `180s` stream read timeout while keeping user cancellation and 200k compaction. When explicit finite limits are passed, `AiChatEngine` MUST still emit `tool_budget_reached` for overflow calls, run one `tools: []` synthesis pass, and throw `.toolLimit` only if ignored.

#### Scenario: Reaching tool budget triggers final synthesis answer with tools disabled
- **WHEN** a caller supplies a finite `maxToolCalls` budget, the model exhausts it during a multi-step tool loop, and then responds with `.stop` once `tools` is empty
- **THEN** `AiChatEngine` SHALL execute at most `maxToolCalls` tool invocations, emit protocol-valid `tool_budget_reached` outputs for overflow calls, issue one final synthesis request with `tools: []`, and commit the final answer without throwing `.toolLimit`

#### Scenario: Misbehaving provider ignoring empty tools still trips hard tool-limit fuse
- **WHEN** a finite budget triggers final synthesis with `tools: []` and a provider still returns `.toolCalls`
- **THEN** `AiChatEngine` MUST execute zero additional tools and SHALL throw `AiFailure(kind: .toolLimit)`

#### Scenario: Default unlimited configuration completes deep analysis without artificial cutoff
- **WHEN** `AiChatEngine` runs with default `AiRequestBudgetConfiguration.unlimited` across `>100` tool calls (including `web_search`, large payloads, and `>600s` simulated wall time) without user cancellation
- **THEN** `AiChatEngine` SHALL NOT trigger `tool_budget_reached`, `.toolLimit`, `.requestLimit`, or wall `.timeout`, while user cancellation MUST still abort immediately (live network long-reasoning verified on device)

### Requirement: Clear Pagination Schema Guidance and Sanitized Tool Diagnostics
`AiToolRegistry` and `DomainReadOnlyQuery` SHALL enforce matching pagination limits for `extraction_history` (`limit` `1..200`, default `50`) and `extraction_samples` (`limit` `1..500`, default `500`), aligned 1:1 with `AiPromptTemplates` to prevent small-page tool loops. `AiDiagnosticRecorder` MUST record only closed-set non-sensitive `ai.tool_executed` and `ai.tool_budget_finalizing` events with enum tool names and boolean/numeric metadata.

#### Scenario: Tool diagnostics omit prompts and user payloads
- **WHEN** `AiChatEngine` executes local tools or enters tool-budget finalization
- **THEN** trace diagnostics SHALL record only closed-set `AiToolName` raw values, step counts, and boolean error flags without prompts, notes, or provider payloads

#### Scenario: History pagination schema matches runtime query defaults and maximum
- **WHEN** a model queries `extraction_history` without an explicit `limit` or requests up to `200` records
- **THEN** `DomainReadOnlyQuery` SHALL default to `50` records and cap at `200`, matching `AiToolRegistry` schema and `AiPromptTemplates` guidance

### Requirement: Separate Thermal Preheat Waiting From In-Flight Write Readback
`LiveRuntimeBridge` SHALL exclude normal thermal preheat waiting (`BrewPreparation.State.waitingTemp`) from `machineWritePendingBusy` and extraction-start write-in-flight blocks while MUST preserving in-flight write blocking for `.writing`/`.cancelling`, Studio temperature mismatch gating, genuine `.brewWait` unknown/orphan recovery blocks, and remote Open MCP sleep exclusion.

#### Scenario: Starting preheat does not trigger false waiting-readback block in ExtractionView
- **WHEN** `startPreheat` GATT write succeeds and `brewPreparation.state` enters `.waitingTemp`
- **THEN** `LiveRuntimeSnapshot.machineWritePendingBusy` MUST be `false` so `AppShellStore.startBlockReason` does not report a waiting-readback error and `ExtractionView` displays active preheat warming status with the cancel-preheat control

#### Scenario: In-band extraction start consumes active waitingTemp while non-extraction writes stay blocked
- **WHEN** `brewPreparation.state` is `.waitingTemp` and boiler temperature is already within Studio target tolerance
- **THEN** `startExtraction` SHALL be permitted and consume active preheat cleanly, while setting writes, sleep commands, proactive background settings refresh, and remote MCP sleep MUST remain blocked until preheat finishes or is cancelled
