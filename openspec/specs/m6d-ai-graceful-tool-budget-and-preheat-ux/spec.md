# m6d-ai-graceful-tool-budget-and-preheat-ux Specification

## Purpose
保障 HOYI.AI 高推理模型多步查表不因固定 16 次工具上限直接报错丢弃结果（提升预算、补齐采样分页引导、触顶时自动以 `tools: []` 优雅收尾输出结论并保留硬熔断），同时彻底解耦咖啡机正常预热等温态（`.waitingTemp`）与在途 BLE 写回读标志（`machineWritePendingBusy`），消除预热期间的误报并保持完整硬件安全门禁。

## Requirements

### Requirement: Graceful Tool-Budget Finalization Without Discarding Evidence
`AiChatEngine` SHALL raise the per-turn tool-call budget to 32 (with 240s wall timeout and 60s read timeout) and MUST NOT discard gathered evidence when the budget is reached; it SHALL return recoverable `tool_budget_reached` results for any overflow calls, disable tools (`tools: []`) for one final synthesis request, and throw `AiFailure(kind: .toolLimit)` only if a provider still returns tool calls with tools disabled.

#### Scenario: Reaching tool budget triggers final synthesis answer with tools disabled
- **WHEN** a model exhausts `maxToolCalls` during a multi-step tool loop and responds with a final `.stop` answer once `tools` is empty
- **THEN** `AiChatEngine` SHALL execute at most `maxToolCalls` tool invocations, emit protocol-valid `tool_budget_reached` outputs for any overflow calls in that batch, issue one final synthesis request with `tools: []`, and commit the final answer cleanly without throwing `.toolLimit`

#### Scenario: Misbehaving provider ignoring empty tools still trips hard tool-limit fuse
- **WHEN** a provider still returns `.toolCalls` even after `tools: []` is sent on the final synthesis pass
- **THEN** `AiChatEngine` MUST execute zero additional tools and SHALL throw `AiFailure(kind: .toolLimit)`

### Requirement: Clear Pagination Schema Guidance and Sanitized Tool Diagnostics
`AiToolRegistry` SHALL document `extraction_samples` pagination bounds (`limit` `1..500`, default `500`) to prevent small-page tool loops, and `AiDiagnosticRecorder` SHALL record closed-set non-sensitive `ai.tool_executed` and `ai.tool_budget_finalizing` events containing only enum tool names and boolean/numeric metadata.

#### Scenario: Tool diagnostics omit prompts and user payloads
- **WHEN** `AiChatEngine` executes local tools or enters tool-budget finalization
- **THEN** trace diagnostics SHALL record only closed-set `AiToolName` raw values, step counts, and boolean error flags without prompts, notes, or provider payloads

### Requirement: Separate Thermal Preheat Waiting From In-Flight Write Readback
`LiveRuntimeBridge` SHALL exclude normal thermal preheat waiting (`BrewPreparation.State.waitingTemp`) from `machineWritePendingBusy` and extraction-start write-in-flight blocks while MUST preserving in-flight write blocking for `.writing`/`.cancelling`, Studio temperature mismatch gating, genuine `.brewWait` unknown/orphan recovery blocks, and remote Open MCP sleep exclusion.

#### Scenario: Starting preheat does not trigger false waiting-readback block in ExtractionView
- **WHEN** `startPreheat` GATT write succeeds and `brewPreparation.state` enters `.waitingTemp`
- **THEN** `LiveRuntimeSnapshot.machineWritePendingBusy` MUST be `false` so `AppShellStore.startBlockReason` does not report a waiting-readback error and `ExtractionView` displays active preheat warming status with the cancel-preheat control

#### Scenario: In-band extraction start consumes active waitingTemp while non-extraction writes stay blocked
- **WHEN** `brewPreparation.state` is `.waitingTemp` and boiler temperature is already within Studio target tolerance
- **THEN** `startExtraction` SHALL be permitted and consume active preheat cleanly, while setting writes, sleep commands, proactive background settings refresh, and remote MCP sleep MUST remain blocked until preheat finishes or is cancelled
