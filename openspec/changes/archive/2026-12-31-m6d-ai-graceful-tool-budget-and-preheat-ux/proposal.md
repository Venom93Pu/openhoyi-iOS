# Change Proposal: m6d-ai-graceful-tool-budget-and-preheat-ux

## Why
真机使用 v0.6.0-m6 暴露出两类高影响体验缺陷：
1. **HOYI.AI 高推理模型工具循环触顶丢弃结果**：OpenAI 官方开启高思考分析单杯萃取时，`extraction_samples` 工具 schema 未标明 `limit` 默认 500 易触发小步分页，且 `AiChatEngine` 在第 17 次工具调用直接抛出 `.toolLimit` 丢弃已收集的全部证据，导致对话无任何回复。
2. **点击预热后误报「上一条机器指令正在等待回读」**：`LiveRuntimeBridge` 将正常热平衡等温态 `BrewPreparation.State.waitingTemp` 混入 `machineWritePendingBusy` 与萃取启动恢复阻塞判断，导致点击预热后 `ExtractionView` 立即误显等待回读警告并隐藏「取消预热」按钮。

## What Changes
- **HoyiAI 工具预算与优雅收尾**：
  - 将每轮工具调用上限由 `16` 提升至 `32`，并将单轮总超时与读超时调整为 `240s` / `60s` 以适配高推理模型；保留 `50` 次模型请求与 `16 MiB` 累计字节硬熔断防止失控扣费。
  - 当单轮工具额度用尽时，`AiChatEngine` 不再直接抛错清空结果，而是为超出额度的工具调用返回可恢复的 `tool_budget_reached` 结果，并以 `tools: []` 发起一次最终综合回答请求；仅当上游适配器无视 `tools: []` 继续返回工具调用时才以 `.toolLimit` 熔断。
  - 为 `extraction_samples`、`extraction_history`、`bean_inventory` 补齐分页默认值/上限说明，并在系统提示词中明确单次读取大页、避免无谓遍历 100 条工厂曲线；在 `AiDiagnostics` 新增非敏感闭集事件 `ai.tool_executed` / `ai.tool_budget_finalizing`。
- **预热状态与在途 BLE 写入隔离**：
  - 在 `LiveRuntimeBridge` 中将真正等待 GATT/协议回读的在途写指令（`isAnyImmediateWriteInFlight`，仅含 `.writing`/`.cancelling` 及设置/休眠/清零写入）与正常预热等温态（`.waitingTemp`）分离；`machineWritePendingBusy` 与萃取启动门禁仅受真正写指令阻塞，不再把 `.waitingTemp` 误报为「上一条机器指令正在等待回读」。
  - `hasBlockingMachineWriteRecovery` 同步复用 `MachineRecoveryWarningPolicy` 区分正常预热与真正的异常/孤儿 `brewWait` 恢复记录；保留对改温、设置写入、休眠、后台刷新及 Open MCP 远控的完整互斥保护。
  - 优化 `ExtractionView` 预热中提示文案与主按钮状态（「正在预热至 XX°C…」+「取消预热」）。

## Impact
- 受影响模块：`HoyiAI`、`HoyiBluetooth`、`HoyiApp`、`HoyiAITests`、`HoyiBluetoothTests`。
- 安全与兼容边界：零控机、零直写盘、零隐私入日志、硬件固件白名单与所有安全恢复门禁保持严格不变。
