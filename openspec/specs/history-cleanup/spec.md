# history-cleanup Specification

## Purpose
规范 OpenHOYI iOS / iPadOS 历史记录层的短时手动空放水自动过滤与压缩、零发包启动拦截 `.notStarted` 归类、拨杆徽章准确性、0 采样点隐藏胶囊与带笔记/扣豆保护的一键安全批量清理。

## Requirements

### Requirement: Short Manual Rinse Filtering and Compaction in ShotHistoryStore
`ShotHistoryStore` SHALL 在 `timingReadable` 为真时按 `RealExtractionClassifier.isShortManualRinse` 自动过滤 `< 12s` 短时手动空放水（`entries()` 隐藏，`allEntriesIncludingHiddenRinses()` 与 `retainedSampleIds()` 保留全量记录以护旧样本证据）。`transition()` 完成终态持久化且满足 `hideRinse && hasShortRinseCoverage` 且 `!unrecognizedRows` 时 MUST 执行 best-effort `compactRinses` 并清理对应样本；`unrecognizedRows` 或缺失短覆盖证明时 MUST 不重写丢弃记录。

#### Scenario: Proven short manual rinse is hidden and compacted while ambiguous rinse retains evidence
- **GIVEN** `ShotHistoryStore` 处于 `timingReadable == true` 且 `!unrecognizedRows`
- **WHEN** 分别结束一条 `manual` `5s` 含 `5_000ms` 覆盖的短放水与一条 `manual` `5s` 但无短覆盖证明（`sampleCoverageMs == nil`）的记录
- **THEN** 两条记录均不出现在 `entries()`；前者被 best-effort 压缩出 `records` 并清理样本，后者仍保留在 `allEntriesIncludingHiddenRinses()` 与 `retainedSampleIds()` 中

#### Scenario: Long manual shot, interrupted shot, or unrecognized-row store is never compacted
- **GIVEN** 手动萃取达到 `>= 12s`、发生时间中断（`interrupted == true`），或历史文件存在 `unrecognizedRows`
- **WHEN** 调用 `entries()` 与 `transition()`
- **THEN** 有效长手动萃取与中断记录保留于 `entries()`；存在 `unrecognizedRows` 时绝不执行 `compactRinses` 覆写磁盘

### Requirement: Zero-Packet Start Rejection Recorded as NOT_STARTED While Preserving Dispatched UNKNOWN
`ShotHistoryStore` SHALL 提供 `markNotStarted(id:reason:atMs:)` 将活跃记录终结为 `.notStarted` 并释放 `activeId`。`AppShellStore.startExtraction`、`AppShellStore+M2.startSequencePour` 及 Live 启动前预检中止回退 `.idle` 路径在零发包拦截时 MUST 调 `markNotStarted` 而非 `abandon`；真正发包后的断连、超时或崩溃 MUST 继续保留 `.unknown` 入库，严禁入库时静默销毁。

#### Scenario: Pre-dispatch safety gate rejection writes NOT_STARTED and stays hidden by default
- **GIVEN** 启动单曲线或序列萃取前被安全门禁拦截、启动前急停或预检中止（零 BLE 启动包下发）
- **WHEN** 调用 `markNotStarted(id:reason:atMs:)` 并刷新历史列表
- **THEN** 记录以 `.notStarted` 落盘且 `activeId` 释放，默认不出现在 `visibleHistoryEntries` 且不触发「结果未确认」告警条

#### Scenario: Post-dispatch disconnect or crash retains UNKNOWN record intact
- **GIVEN** 启动指令已发包后发生断连、超时或冷重启恢复
- **WHEN** 调用 `abandon(...)` 或重新打开 `ShotHistoryStore`
- **THEN** 记录以 `.unknown` 完整保留落盘并在默认历史列表中可见，绝不静默销毁

### Requirement: Conservative Empty-Sample Detection and Atomic Protected Batch Cleanup
`ShotHistoryStore` SHALL 提供 `emptySampleShotIds()`、`sampleAvailability(for:)` 与 `deleteBatch(ids:)`：仅确认样本 TSV 缺失或合法 `v1..v5` 零行文件时视为无采样点，损坏/不可读/0 字节文件 MUST 保守视为非空。`deleteBatch(ids:)` MUST 拒绝 `unrecognizedRows`、自动跳过 `activeId`、单次 `F_FULLFSYNC` 原子落盘并删样本。`ShotHistoryCleanupPolicy` MUST 排除活跃/未终结、含任意 `BrewJournalNotes` 或含未撤销 `shot-dose:` 扣豆的记录。

#### Scenario: Corrupted sample TSV, tasting notes, and un-reverted bean deduction are strictly skipped
- **GIVEN** 历史中存在：纯 0 采样点 `UNKNOWN`、`.notStarted`、损坏样本 TSV、已写品鉴笔记的 0 采样点记录、含未撤销扣豆的 0 采样点记录，以及已撤销扣豆且无笔记的 0 采样点记录
- **WHEN** 计算 `cleanableEmptyShotIds` 并执行 `deleteBatch(ids:)`
- **THEN** 仅纯 0 采样点 `UNKNOWN`、`.notStarted` 与已撤销扣豆且无笔记记录被原子删除，其余含损坏样本、笔记、未撤销扣豆或活跃态记录全部完好保留

#### Scenario: Unrecognized rows block batch deletion atomically
- **GIVEN** `entries_v1.tsv` 含当前版本不可识别行（`unrecognizedRows == true`）
- **WHEN** 调用 `deleteBatch(ids:)`
- **THEN** 抛出 `ShotHistoryError.unrecognizedHistoryRows`，磁盘历史文件与样本文件零改动

### Requirement: Accurate Lever Badge, Empty-Record Filter Capsule, One-Tap Cleanup UI, and Row Context Menu
`HistoryListAndDetailView` SHALL 仅在 `hasLeverOpening || entry.slot == 6 || entry.slot == ShotHistoryStore.rightLeverSlot` 时显示 `[拔杆]` 徽章（App `slot == 7` 绝不误标）。列表顶栏 MUST 渲染扁平 `HistoryToolbarStrip`（`.hoyiTypeBoundary()`，热区 `>= 48×48pt`），提供 `history_filter_empty_toggle`、过滤为空时「显示全部记录」快捷按钮（`history_show_all_empty_button`）及非萃取锁定时展示的 `history_cleanup_empty_button` 与确认弹窗；列表行 MUST 提供 `.contextMenu` 删除入口（萃取锁定时禁用）。

#### Scenario: App curve slot 7 never shows lever badge while slot 6, slot 9, and lever samples do
- **GIVEN** 历史详情加载了 `slot == 7` 普通 App 曲线、`slot == 6` 左拨杆、`slot == 9` 右拨杆以及含 `leverOpeningPercent` 采样点的记录
- **WHEN** 计算拨杆徽章展示条件 `ShotHistoryCleanupPolicy.isLeverShot(slot:hasLeverOpening:)`
- **THEN** `slot == 7` 无拨杆采样时不显示 `[拔杆]`，其余三种拨杆场景均准确显示 `[拔杆]`

#### Scenario: Filter capsule and one-tap cleanup toolbar respect navigation lock and preserve UITest IDs
- **GIVEN** 历史页存在 0 采样点可清理记录并运行于 iPad 横屏双栏或 iPhone 竖屏
- **WHEN** 用户切换 `history_filter_empty_toggle`、触发 `history_cleanup_empty_button` 确认弹窗或长按历史行 `.contextMenu`
- **THEN** 过滤胶囊可一键隐藏与恢复 0 采样点非活跃记录，一键清理仅在非萃取锁定时可用并明确提示保留规则，列表行 `.contextMenu` 走既有确认弹窗且在萃取锁定时禁用，既有 `history_row_*` 与 `history_sample_count_value` 标识完整保留
