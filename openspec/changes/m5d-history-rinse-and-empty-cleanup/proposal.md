# Proposal: m5d-history-rinse-and-empty-cleanup

## Why

真机 iPad 历史记录页出现多条 `UNKNOWN · 采样点 0` 记录（底注 `Extraction start rejected by safety gate`）并误标 `[拔杆]` 徽章，且短时手动空放水清洁记录未被 `ShotHistoryStore` 自动过滤，用户也缺少便捷筛选与一键清理存量空记录的入口。经全链路核查，根因包括三点：
1. `AppShellStore.startExtraction` 与 `AppShellStore+M2.startSequencePour`（以及启动前预检中止回退 `.idle` 路径）在零发包安全门禁拦截后调用 `history.abandon(...)`，将未启动记录错写为 `.unknown`，触发「结果未确认」告警条；
2. `ShotHistoryStore` 尚未对齐上游 `ShotHistory.kt` 与 `BrewJournalStore` 的 `< 12s` 短时手动空放水隐藏（`hideRinse`）及确认覆盖时长后的轻量压缩（`compactRinses`）；
3. `HistoryListAndDetailView` 将 App 曲线槽位 `slot == 7` 误判为 `[拔杆]` 徽章，且缺少空记录过滤胶囊、安全一键清理入口与列表行快捷删除菜单。

## What Changes

- **`ShotHistoryStore` 补齐上游空放水对齐、`.notStarted` 终止态与安全批量清理**：
  - 新增 `hideRinse(_:)`（对齐 `RealExtractionClassifier.isShortManualRinse`）、`entries()` 自动过滤可识别短时手动空放水、`allEntriesIncludingHiddenRinses()` 与 `transition()` 内 best-effort `compactRinses`（需同时满足 `hideRinse && hasShortRinseCoverage` 且 `!unrecognizedRows`），同时保持 `retainedSampleIds()` 覆盖全量 `records` 以保护旧样本证据；
  - 新增 `markNotStarted(id:reason:atMs:)` 供零发包启动拦截与启动前预检中止落地 `.notStarted` 并释放 `activeId`；
  - 新增 `emptySampleShotIds()` / `sampleAvailability(for:)`（损坏或不可读样本 TSV 一律保守视为非空，严禁误判）与单次 `F_FULLFSYNC` 原子落盘的 `deleteBatch(ids:)`（拒绝 `unrecognizedRows`、自动跳过 `activeId` 并清理对应样本文件）；
  - 新增纯 Swift `ShotHistoryCleanupPolicy` 统一维护列表可见过滤、安全可清理集合判定（自动排除活跃/未终结、已写品鉴笔记或仍关联未撤销扣豆的记录）与拨杆徽章判定。
- **零发包安全门禁拦截改记 `.notStarted`**：
  - `AppShellStore.startExtraction`（含 Live/Mock 零发包门禁拒绝、启动前急停与 Live 启动前预检回退 `.idle`）与 `AppShellStore+M2.startSequencePour` 零发包拦截路径改调 `history.markNotStarted(...)` 并刷新历史；已发包后的断连、超时或崩溃仍严格保留 `.unknown` 入库。
- **历史页 UI 修正与一键安全清理体验**：
  - 修正详情页 `[拔杆]` 徽章判定为 `hasLeverOpening || entry.slot == 6 || entry.slot == ShotHistoryStore.rightLeverSlot`；
  - 历史列表默认隐藏 `.notStarted` 与可识别短时手动空放水，顶栏新增扁平 `HistoryToolbarStrip`（`.hoyiTypeBoundary()`，按钮热区 `>= 48×48pt`）：提供「隐藏空记录 / 显示全部（已藏 N）」切换胶囊（`history_filter_empty_toggle`）、过滤为空时的「显示全部记录」快捷按钮（`history_show_all_empty_button`）及非萃取锁定时展示的「清理空记录 (N)」按钮（`history_cleanup_empty_button`）与确认弹窗；
  - 列表行补齐 `.contextMenu` 删除入口（走既有 `pendingDeleteEntry` 确认弹窗，萃取锁定或活跃记录时禁用）。

## Non-Goals (Out of Scope)

- 绝不在入库时静默吞掉或自动销毁真正已发包后断连/闪退产生的 `.unknown` 记录；
- 不修改 `BrewJournalStore`、`BeanInventoryStore`、`AppBackupSpec` 23 组备份结构、`LiveRuntimeBridge` 安全门禁或 `OpenHOYI.xcodeproj`；
- 不在历史清理中自动撤销或修改豆仓扣豆账本，凡存在未撤销扣豆或用户品鉴笔记的记录一律保守跳过。

## Capabilities

### New Capabilities
- `history-cleanup`: 历史短时手动空放水自动过滤与压缩、零发包门禁拦截 `.notStarted` 归类、拨杆徽章修正、0 采样点过滤胶囊与带笔记/扣豆保护的一键安全批量清理。

### Modified Capabilities
- （无既有主规格破坏性变更；硬件安全门禁、`.unknown` 持久化证据与 23 组备份协议 100% 保持兼容。）

## Impact

- 影响目标：`HoyiData`（`ShotHistoryStore.swift`）、`HoyiApp`（`AppShellStore.swift`、`AppShellStore+M2.swift`、`HistoryListAndDetailView.swift`）与 `HoyiDataTests`（新增 `ShotHistoryRinseAndCleanupTests.swift`）。
- 零新增 `.swift` 到 `Sources/HoyiApp/`，保持单 Target Universal 自签、6-Tab 与 Release 1 MB 栈安全。
