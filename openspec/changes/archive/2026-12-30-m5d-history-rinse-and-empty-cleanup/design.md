# Design: m5d-history-rinse-and-empty-cleanup

## Context

实机 iPad 验证中，在安全门禁拦截启动（例如休眠、预热未就绪、遥测过期等零发包拦截）后，历史列表出现了多条 `UNKNOWN · 采样点 0` 且误挂 `[拔杆]` 徽章的记录；同时日常冲煮前的短时手动空放水也会残留在历史列表中。此前 `BrewJournalStore` 已按上游语义对齐 `RealExtractionClassifier.isShortManualRinse` 与 `hasShortRinseCoverage`，但 `ShotHistoryStore` 与历史浏览层尚未同步补齐。

## Goals / Non-Goals

**Goals:**
- 让零发包启动拦截与启动前预检中止准确落为 `.notStarted` 并在历史列表默认隐藏，消除误报的「结果未确认」告警条。
- 在 `ShotHistoryStore` 中对齐上游短时手动空放水隐藏（`hideRinse`）与覆盖时长确认后的 best-effort 压缩（`compactRinses`），同时保护 `retainedSampleIds()`、损坏侧车及 `unrecognizedRows`。
- 保持真正已发包后的 `.unknown` 历史记录完整落盘与默认可见，为用户提供一键隐藏空记录胶囊和带多重安全护栏的一键批量清理。
- 修复 `[拔杆]` 徽章将 `slot == 7` 误判的问题，并补齐历史列表行 `.contextMenu` 删除入口。

**Non-Goals:**
- 不静默销毁已发包后的 `.unknown` 记录；不删除含品鉴笔记或有效未撤销扣豆的记录；不修改既有备份 TSV / 侧车磁盘格式。

## Decisions

### 1. `ShotHistoryStore` 短时手动空放水隐藏、压缩与 `.notStarted` 终态
- **决定**：
  - `hideRinse(_ entry:)` 严格复用 `timingReadable && RealExtractionClassifier.isShortManualRinse(curveId:ended:seconds:interrupted:)`；`entries()` 默认过滤 `hideRinse`，`allEntriesIncludingHiddenRinses()` 暴露完整 `records`，`retainedSampleIds()` 继续覆盖全部 `records` 以保护缺少短覆盖证明的旧样本证据。
  - `transition()` 在先持久化含时间侧车的新状态并清除终态 `activeId` 后，若 `!unrecognizedRows && hideRinse(updated) && hasShortRinseCoverage(coverageMs: updated.observedSampleCoverageMs)`，执行 best-effort `compactRinses([updated])` 重写 `entries_v1.tsv` 并清理该短放水的样本文件；压缩失败绝不抛出，避免影响主路径。
  - 新增 `markNotStarted(id:reason:atMs:)`，仅当 `activeId == id` 时调用 `transition(status: .notStarted, reason: reason, weightHundredthsGram: nil, atMs: atMs, timing: nil)` 并释放 `activeId`。

### 2. 保守样本检测与单次 `F_FULLFSYNC` 原子批量删除
- **决定**：
  - `sampleAvailability(for ids:)` 与 `emptySampleShotIds()` 仅在确认样本 TSV 缺失（`ENOENT`）或为合法 `v1..v5` 头部且 0 行数据点时判定为「0 采样点」；对任意 0 字节截断、超限、非 UTF-8、未知表头或 I/O 报错文件一律保守视为「非空」，绝不误删损坏证据。
  - `deleteBatch(ids:)` 先检查 `timingReadable` 与 `!unrecognizedRows`，自动剔除 `activeId`，单次 `DurableFileStore.writeAtomicDurable`（`F_FULLFSYNC`）原子重写 `entries_v1.tsv`（保留时间侧车不丢），落盘成功后再 best-effort 删除对应样本文件并返回实际删除 ID 列表。

### 3. 纯 Swift `ShotHistoryCleanupPolicy` 共享策略（零重复 + 可单测）
- **决定**：在 `ShotHistoryStore.swift` 同文件内提供无状态 `ShotHistoryCleanupPolicy`：
  - `visibleEntries`：默认隐藏 `.notStarted`；当 `hideEmptySamples == true` 时额外隐藏非活跃、非未终结（`!status.isUnsettled`）且属于 `emptySampleIds` 的条目。
  - `activeBeanDeductedShotIds`：扫描 `BeanInventoryStore` 流水事件中 `kind == .consume && deltaMg < 0 && eventId.hasPrefix("shot-dose:")` 且不存在对应 `shot-revert:<shotId>` 的有效扣豆集合，并一并保护当前 `BeanPreparationDose.shotId`。
  - `cleanableEmptyShotIds`：仅选出满足「非 `activeShotId`、`!status.isUnsettled`、`journalNotes == nil || == BrewJournalNotes()`、不在 `activeBeanDeductedShotIds` 中，且 `status == .notStarted || emptySampleIds.contains(id)`」的条目。
  - `isLeverShot(slot:hasLeverOpening:)`：`hasLeverOpening || slot == 6 || slot == ShotHistoryStore.rightLeverSlot`。

### 4. `AppShellStore` 零发包门禁归类与并发权威清理
- **决定**：
  - `startExtraction`（Live/Mock 发包前门禁拒发、启动前急停、沙盒切换及 Live `refreshLiveSnapshot` 中启动前预检回退 `.idle` 且 `!observedRunning`）与 `startSequencePour` 零发包拦截路径统一改调 `history.markNotStarted(...)` 并刷新历史；已发包后的断连/异常仍走 `abandon(...)` 保留 `.unknown`。
  - `AppShellStore.cleanEmptyHistoryEntries()` 在 `!isNavigationLocked` 下实时回读 `ShotHistoryStore`、`BrewJournalStore`、`BeanInventoryStore` 与 `BeanPreparationStore` 权威状态再计算可清理 ID，避免基于过期 UI 缓存误删。

### 5. `HistoryListAndDetailView` 扁平工具栏与 1 MB 栈安全
- **决定**：
  - 新增独立扁平 `struct HistoryToolbarStrip` 并以 `.hoyiTypeBoundary()` 隔离泛型深度，按钮均满足 `>= 48×48pt` 触控区。
  - 过滤后列表为空但存在非 `.notStarted` 记录时，保留工具栏并提供「显示全部记录」快捷按钮（`history_show_all_empty_button`）；清理按钮在存在可清理记录且非萃取锁定时展示并弹出明确确认弹窗；列表行补齐 `.contextMenu` 删除入口（萃取锁定或活跃记录时禁用）。

## Risks / Trade-offs

- **[Risk] 存量历史已含用户品鉴笔记或有效扣豆但样本文件缺失** → Mitigation：`ShotHistoryCleanupPolicy.cleanableEmptyShotIds` 与 `cleanEmptyHistoryEntries()` 双重核验权威 `BrewJournalNotes` 与未撤销 `shot-dose:` 流水，严格跳过保护。
- **[Risk] 样本 TSV 文件损坏被误当成 0 采样点清理** → Mitigation：`hasConfirmedZeroSamples` 对任何 I/O 异常、非法编码、0 字节截断、超限或未知表头一律保守返回 `false`（视为非空）。
- **[Risk] 既有测试在 `ShotHistoryStore` 写入短手动记录** → Mitigation：`isShortManualRinse` 严格要求显式 `observedMachineElapsedSeconds in 1..<12` 且 `interrupted != true`，未传时间证据的既有单测（如 500 条上限测试）100% 零回归。
- **[Risk] 真实硬件零发包拦截与物理拨杆短空放水需实机复验** → Mitigation：在 `HoyiDataTests` 全覆盖状态机与策略边界，并在文档与汇报中如实标注「单测/Mock 已验，真机零发包门禁与物理拨杆短放水待真机验收」。
