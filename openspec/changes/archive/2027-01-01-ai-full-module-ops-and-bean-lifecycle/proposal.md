## Why

上游 OpenHOYI 在 PR `#384` 中将 HOYI.AI 从“仅创建/编辑 4 类草稿”升级为覆盖豆仓、历史记录、自定义曲线、编排序列与首页槽位的全模块确认式操作，同时引入豆批次软删（`BeanMetadataStore` schema v4）、共享事务与无损撤销（`BeanLifecycleOps`）、手工“标记喝完 / 删除批次”以及 Open MCP `set_default_bean` / `delete_bean_batch` 补齐。将这些能力原生同步到 `openhoyi-iOS`，可让 iPad 与 iPhone 用户直接通过对话或豆仓详情完成库存校准、批量归档/软删、误萃清理并随时撤销，同时打通局域网与 iCloud 跨设备软删同步。

## What Changes

- **豆仓 v4 软删与共享事务撤销（`HoyiData`）**：`BeanMetadataStore` 升级支持 schema v4（`deleted`、`deletedAtMs`，无删除记录时自动降级写 v3 保持向下兼容）；`BrewJournalStore` / `ShotHistoryStore` 增加无损 `restore(_:)`；新增 `BeanLifecycleOps` 事务引擎（库存校准、标记喝完/恢复/软删、默认豆切换、备豆、历史误萃清理+退豆与完整无损撤销）；跨设备同步模型 `SyncedBatchMetadataPayload` 同步支持 `deleted`/`deletedAtMs`。
- **HOYI.AI 全模块确认操作与防幻觉护栏（`HoyiData/DomainBridge` + `HoyiAI`）**：扩展 `DomainActionCard` 与 `AiProposalSessionCoordinators` 支持单轮最多 6 张防重卡片与全量 v2 卡片类型；新增 `bean_ledger` 只读工具与 7 个提案工具（`propose_bean_stock_adjust`、`propose_bean_lifecycle`、`propose_bean_preparation`、`propose_shot_cleanup`、`propose_curve_meta`、`propose_delete_curve_or_sequence`、`propose_preset_slot`）；启用同轮 Read-Before-Mutate ID 白名单、`edit_bean_batch`/`propose_brew_review` 显式 `null` 清空、`lastGrind`、结构化字段报错回传及 `extraction_history` `untilMs` 区间查询（同时保留 `v0.7.2` 无默认轮次/步数上限能力）。
- **BeanShelf 与 Open MCP 同步补齐（`HoyiNetwork`）**：BeanShelf 导出自动过滤未关联软删批次，已关联软删批次以 `DONE + archived=true + balanceMg=0` 导出且不改不可变流水索引；Open MCP `list_beans`/`get_bean_detail` 过滤软删并暴露 `isDefaultBean`/`defaultBean`，在 `write:beans` 下新增 `set_default_bean` 与 `delete_bean_batch`。
- **豆仓与 AI 卡片交互升级（`HoyiApp`）**：全仓豆子视图/解析器过滤软删批次；修复剩余批次全部归档时的空态与总克重统计问题；豆批次详情新增「标记喝完」与「删除批次」（红字确认弹窗）并在豆仓顶栏展示 6 秒可撤销条；AI 对话卡片按风险分级提供「一键应用 + 卡片内撤销」与「多选勾选 + 红色确认弹窗 + 撤销」，所有新视图通过 `.hoyiTypeBoundary()` 守护真机栈深度。

## Non-Goals / Out-of-Scope

- 绝不开放 AI 直接控机（启动/停止萃取、改温、连接/断开蓝牙、休眠）或未经用户确认的静默落盘。
- 绝不物理修改或删改不可变 `BeanInventoryStore` 流水历史（所有校准、清零、退豆与撤销均追加 `ADJUST` 事件）。
- 不允许删除内置工厂曲线（`factory-v3-*`）或内置手冲预设（`seq-preset-*`），不提供通配符 `deleteAll`。
- 不引入第三方统计/埋点（RUM/TDEM）或新增 Apple Entitlements / Extension Target。

## Capabilities

### New Capabilities
- `ai-full-module-ops-and-bean-lifecycle`: 涵盖豆批次 v4 软删、共享事务与无损撤销、HOYI.AI 全模块确认式操作与防幻觉白名单、豆仓手工归档/删除与空态修复，以及 BeanShelf / Open MCP 补齐。

### Modified Capabilities
- 无现有主规格需要破坏性重写；本变更与 `lan-full-peer-sync`、`icloud-drive-sync` 与现有 AI/豆仓能力完全向下兼容。

## Impact

- 涉及模块：`Sources/HoyiData/`、`Sources/HoyiAI/`、`Sources/HoyiNetwork/`、`Sources/HoyiApp/` 及对应 `Tests/`、`UITests/`。
- 保持单 Target Universal 免费自签边界与真机 `arm64` 栈深度门禁（`DEMANGLE_BAILOUTS == 0`、`MAX_DEMANGLED < 12,000`）。
