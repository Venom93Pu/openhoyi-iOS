# Design: m6d-ai-graceful-tool-budget-and-preheat-ux

## 1. HOYI.AI 优雅工具预算收尾与防误分页

### 根因
- 真实诊断包 `trace-0008.jsonl` 显示 OpenAI 官方高思考单杯复盘单轮发起 17 次 `200 OK` 请求（每步 ~3s）后触达 `maxToolCallsPerTurn = 16`，随后 `AiChatEngine` 抛出 `AiFailure(kind: .toolLimit)`，整轮工作与上下文全部丢弃。
- `AiToolRegistry` 对 `extraction_samples` 的 `offset`/`limit` 缺少 schema 描述（未写明默认与上限均为 `500`），导致模型倾向于传小分页拉取 300+ 行采样。

### 设计
1. **预算常数 (`AiChatPolicy`)**：
   - `maxToolCallsPerTurn`: `16 -> 32`
   - `readTimeoutSeconds`: `30 -> 60`
   - `turnWallTimeoutSeconds`: `120 -> 240`
   - 硬上限维持：`maxModelRequestsPerTurn = 50`、`maxLoopStepsPerTurn = 104`、`maxCumulativeToolBytes = 16 MiB`。
2. **优雅汇总收尾 (`AiChatEngine`)**：
   - 在工具循环中维护 `toolBudgetExhausted: Bool`。
   - 处理 `completion.toolCalls` 时：
     - 若上一轮已在 `toolBudgetExhausted == true`（且本次请求已传 `tools: []`），模型仍返回 `.toolCalls`，则直接抛出 `AiFailure(kind: .toolLimit)` 作为硬熔断。
     - 否则逐个尝试 `budget.tryConsumeToolCall()`（或剩余额度判断）：在额度内正常执行并记录隐私安全诊断事件 `ai.tool_executed`（仅记录闭集枚举 `tool` 与 `isError`）；超出额度的剩余调用不执行、直接生成与 `toolCallId` 1:1 对应的 `{"status":"tool_budget_reached","dataOnly":true}` 工具结果（保持 OpenAI Chat/Responses、Anthropic、Gemini 协议历史完全合法）。
     - 一旦执行完该批后 `remainingToolCalls == 0`，置 `toolBudgetExhausted = true`、记录 `ai.tool_budget_finalizing`，并在下一轮模型请求传入 `tools: []`（并在 `systemPrompt` 追加一次性收尾指令要求基于已收集证据输出完整中文/英文结论），保证用户始终拿到完整回答。
3. **工具 Schema 与提示词引导**：
   - `extraction_samples` 显式声明 `limit` 支持 `1..500` 且默认 `500`，单杯完整采样应省略或传 `500` 一次读完。
   - `AiPromptTemplates` 强调已获 `curveId` 时直接调用 `custom_curve_document(id:)`，禁止翻页遍历 100 条工厂曲线。

## 2. 预热等温态（`.waitingTemp`）与在途写回读（`machineWritePendingBusy`）解耦

### 根因
- `LiveRuntimeBridge.isAnyControlWriteInFlight()` 包含 `brewPreparation.state == .waitingTemp`，并直接映射为 `LiveRuntimeSnapshot.machineWritePendingBusy`。
- `AppShellStore.startBlockReason` 在 `machineWriteBusy == true` 时优先返回 `"上一条机器指令正在等待回读，请稍候片刻。"`，不仅误报，还会屏蔽 `ExtractionView` 底部 `startBlockStatusCard` 的预热进度与「取消预热」按钮。
- `LiveRuntimeBridge.hasBlockingMachineWriteRecovery` 也将正常 `.waitingTemp` 下的 `.brewWait` 当作阻塞恢复项，使 `startExtraction` 中已有的 `if brewPreparation.state == .ready || brewPreparation.state == .waitingTemp { brewPreparation.consumed() }` 成为死代码。

### 设计
1. **`LiveRuntimeBridge` 双谓词拆分**：
   - `isAnyImmediateWriteInFlight()`：仅包含真正等待 GATT 写入或立即协议回读的操作（`settingsTracker`/`cupResetTracker`/`sleepNowTracker`/`sleepScheduleTracker` 活跃、`interPour*`、`staleSettingRefreshInFlight`、`recoveryReadbackRefreshInFlight`、`brewPreparation.state == .writing || .cancelling`）。
   - `isAnyControlWriteInFlight()`：`isAnyImmediateWriteInFlight() || brewPreparation.state == .waitingTemp`。
2. **精确接线**：
   - `LiveRuntimeSnapshot.machineWritePendingBusy` 使用 `isAnyImmediateWriteInFlight()`。
   - `diagnoseRecoveryBlock()`、`startExtraction` / `startSequence` 的 `beforeDispatch` 使用 `isAnyImmediateWriteInFlight()`；Studio 温差门禁仍由 `studioTemperatureMismatch` 严格守护。
   - `hasBlockingMachineWriteRecovery` 对 `.brewWait` 通过 `MachineRecoveryWarningPolicy.warningKind` 判断（正常 `.writing`/`.waitingTemp`/`.ready` 且无 `brewRecoveryClearFailed` 时不视作异常恢复故障；`.unknown`、进程重启孤儿、清除失败仍严格阻塞）。
   - `startPreheat` 在 `.waitingTemp` 且目标温度相同时幂等 `adoptProfile` 返回 `nil`，目标不同时返回明确「正在预热中，请先取消当前预热」。
   - 设置写入、休眠、杯数清零、后台主动刷新、Open MCP 远控门禁（`hasRawUnconfirmedMachineWriteState` / `remoteSleepGateSnapshot`）以及 `computeRawUnconfirmedMachineWriteKind` 继续使用完整的 `isAnyControlWriteInFlight()`，安全边界零降级。
3. **`ExtractionView` 预热中状态呈现**：
   - 当 `blockedReason == nil` 且 `store.preheatSnapshot.isWarming` 时，状态卡显示实时温度预热进度（如「正在预热至 92°C（当前 93.4°C），达温后即可启动萃取。」）与「取消预热」按钮，主按钮显示「正在预热至 92°C…」。
