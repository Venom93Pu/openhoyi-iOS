## Context

`openhoyi-iOS` 已在 `v0.8.0` 完成局域网跨设备全量增量同步与 iCloud 云盘同步，并在 `v0.7.2` 移除 HOYI.AI 默认步数/时长上限。上游 PR `#384` 在 Android 端引入了豆批次软删（`BeanMetadataStore` v4）、纯域层事务撤销（`BeanLifecycleOps`）、HOYI.AI 7 个新提案工具与 `bean_ledger`、同轮 Read-Before-Mutate ID 防幻觉白名单、豆仓手动标记喝完/软删与撤销横幅，以及 Open MCP 的 `set_default_bean` / `delete_bean_batch`。本次设计将上述能力以纯 Swift 6 并发安全方式完整落地到 `HoyiData` / `HoyiAI` / `HoyiNetwork` / `HoyiApp`，并额外打通跨设备同步的 v4 软删传播。

## Goals / Non-Goals

**Goals:**
- 保持 `BeanMetadataStore` v1–v4 严格读写与自动向下兼容（无软删记录时继续写 schema v3，兼容旧版本与安卓备份）。
- 在 `HoyiData` 提供纯 Swift `BeanLifecycleOps`，统一支撑手动 UI、HOYI.AI 卡片确认/撤销、Open MCP `write:beans` 三条写入入口，避免状态分裂。
- HOYI.AI 单轮可并存最多 6 张去重操作卡片；按风险分为“打开表单编辑”“卡片一键应用 + 撤销”“多选勾选 + 红色二次确认 + 撤销”三档；同轮 Read-Before-Mutate 白名单彻底拦截编造 ID。
- 保持 `v0.7.2` 无默认工具步数/总时长上限与 `extraction_history` 大分页（默认 50、上限 200），在其上增量支持 `untilMs` 时间上界过滤。
- 跨设备同步（局域网全量同步 + iCloud 云盘同步）双向传播批次软删标记，且能向后兼容旧版不含 `deleted` 字段的 JSON。
- 所有新增 SwiftUI 卡片与豆仓操作保持 `>= 48×48pt` 点击热区与 `.hoyiTypeBoundary()`，Release `arm64` 栈深度维持 `< 12,000`。

**Non-Goals:**
- 不为 AI 增加任何 BLE/硬件控制能力或免确认写入。
- 不修改不可变豆仓流水 `BeanInventoryStore` 的既有事件（严格 append-only `ADJUST`）。
- 不增加任何第三方分析 SDK 或系统权限。

## Decisions

1. **豆批次软删 schema v4 与跨设备同步兼容**
   - `BatchMetadata` 新增 `deleted: Bool = false` 与 `deletedAtMs: Int64? = nil`；`isV3Only` 判定 `!deleted && deletedAtMs == nil`，仅当至少存在 1 条软删记录时写出 `schema = 4`。
   - `SyncedBatchMetadataPayload` 增加可选 `deleted` / `deletedAtMs`（自定义 `init(from:)` 对旧 JSON 默认 `false`/`nil`），`CloudDriveSyncMerge.mergeBatchMetadata` 按 `deletedAtMs`/`storageStatus` LWW 合并，确保局域网与 iCloud 同步都能准确传播软删与撤销恢复。
2. **共享纯域事务引擎 `BeanLifecycleOps`**
   - 以 `public enum BeanLifecycleOps` 提供 `async throws` 事务函数：`adjustStock` / `undoStockAdjust`、`markDoneBatches` / `restoreBatches` / `softDeleteBatches` / `undoLifecycle`、`setDefaultBean` / `clearDefaultBean` / `undoDefaultBean`、`prepareDose` / `clearPreparation` / `undoPreparation`、`cleanupShots` / `undoShotCleanup`。
   - 所有操作先校验非软删/非萃取中/CAS 余量期望值，再依次追加 `ADJUST` 流水、更新 `BeanMetadataStore`、取消未结算关联备豆、并调用 `reconcileDefaultBeanAfterMutation` 自动将默认豆滚转至同豆下一在库批次或清空。
   - `BrewJournalStore.restore(_:)` 与 `ShotHistoryStore.restore(_:)` 用于无损恢复被清理的单杯记录及原始采样 TSV。
3. **HOYI.AI 工具体系、Read-Before-Mutate 与卡片分级**
   - `AiToolName` 扩展为 23 个本地工具（11 读 + 1 推荐卡片 + 11 提案，DeepSeek 官方再加 `web_search` 共 24 个）：新增 `bean_ledger`、`propose_bean_stock_adjust`、`propose_bean_lifecycle`、`propose_bean_preparation`、`propose_shot_cleanup`、`propose_curve_meta`、`propose_delete_curve_or_sequence`、`propose_preset_slot`。
   - `AiProposalSessionCoordinators` 放宽至单轮最多 6 张不重复卡片（按 `DomainActionCard.fingerprint` 去重，不再限制同域仅 1 张），并在内部维护同轮 `seenBatchIds` / `seenBeanIds` / `seenShotIds` / `seenCurveIds` / `seenSequenceIds` 白名单；每次只读工具返回成功后由 `AiToolRegistry` 自动登记可见 ID（单杯复盘作用域亦自动登记 `selectedHistoryId` / `authorizedShotId`），`enforceSeenAllowlist` 在 `AiToolRegistry` 实时对话默认开启。
   - 提案失败时返回清洗后的 `error` 字段（`<= 240` 字符，不含密钥/路径），让模型能自主纠正参数错误。
   - 卡片执行分三档：表单类（`beanCreate/AddBatch/Flavor/Edit`、`sequence*`、`brewReview`）沿用原生编辑器手点保存；轻量直接应用类（`beanStockAdjust`、`beanMarkDone`、`beanRestore`、`beanDefault`、`beanPreparation`、`curveMeta`、`presetSlot`）卡片点击确认直接经 `AppShellStore` 执行并展示「撤销」按钮；破坏性操作类（`beanDelete`、`shotCleanup`、`curveDelete`）提供逐项勾选（多条时）+ 红色系统确认弹窗 + 卡片内「撤销」按钮。
4. **Open MCP `write:beans` 与 BeanShelf 对齐**
   - `OpenMcpToolRegistry` 新增可选 `defaultBeanPreference: DefaultBeanPreferenceStore?`，在 `list_beans`/`get_bean_detail` 自动过滤软删批次并输出 `isDefaultBean` / `defaultBean`，新增 `set_default_bean` 与 `delete_bean_batch`（均需 `write:beans` 作用域并写入审计日志与触发 `onLocalDataMutated`）。
   - `BeanShelfSyncBackend` 导出时跳过未关联软删批次；已关联软删批次在 `buildLocalBeanSnapshot` 输出 `balanceMg = 0`、`storageStatus = DONE`、`archived = true`，入站合并时对本地已软删批次锁死 `archived = true` 与 `DONE`。

## Risks / Trade-offs

- **旧单测对工具数量的断言**：`HoyiAITests` 与 `OpenMcpTests` 中可能存在硬编码 `15/16` 或 `26` 工具数量断言 -> 同步更新对应合约测试并新增覆盖全部新工具与防幻觉白名单的回归用例。
- **SwiftUI 栈深度风险**：新增多类 AI 卡片体视图若嵌套过深容易推高 Release `arm64` 符号长度 -> 将每类 v2 卡片体拆分为独立轻量结构体并在 `AiActionProposalCardView` 各分支边界加 `.hoyiTypeBoundary()`，最终以 `audit_release_stack_depth.py` 实测把关。
- **跨设备同步向后兼容**：老设备导出 `beans.json` 不含 `deleted` 字段 -> `SyncedBatchMetadataPayload` 使用自定义 `Codable` `decodeIfPresent` 默认 `false`/`nil`，确保零反序列化失败。
