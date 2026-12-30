# Tasks: m5d-history-rinse-and-empty-cleanup

## 1. OpenSpec & Data Layer (`ShotHistoryStore` & `ShotHistoryCleanupPolicy`)

- [x] 1.1 创建 OpenSpec 变更 `openspec/changes/m5d-history-rinse-and-empty-cleanup/` 并运行 `openspec validate --all --strict --no-interactive` 确认 0 错 0 警
- [x] 1.2 在 `Sources/HoyiData/ShotHistoryStore.swift` 补齐 `hideRinse(_:)`、`entries()` 短放水过滤、`allEntriesIncludingHiddenRinses()`、`transition()` 内 best-effort `compactRinses`、`markNotStarted(id:reason:atMs:)`、保守 `emptySampleShotIds()`/`sampleAvailability(for:)`、单次 `F_FULLFSYNC` `deleteBatch(ids:)` 及纯 Swift `ShotHistoryCleanupPolicy`

## 2. Shell Integration & History UI

- [x] 2.1 在 `Sources/HoyiApp/Shell/AppShellStore.swift` 与 `Sources/HoyiApp/Shell/AppShellStore+M2.swift` 将零发包启动拦截与启动前预检中止路径改调 `history.markNotStarted(...)` 并刷新历史，并在 `MARK: - History` 接入 `emptySampleHistoryIds`、`hideEmptySampleHistory`、`visibleHistoryEntries`、`cleanableEmptyHistoryIds` 与权威核验的 `cleanEmptyHistoryEntries()`
- [x] 2.2 在 `Sources/HoyiApp/History/HistoryListAndDetailView.swift` 修复 `[拔杆]` 徽章条件、新增扁平 `HistoryToolbarStrip`（`.hoyiTypeBoundary()`、`>=48×48pt`、`history_filter_empty_toggle`、`history_cleanup_empty_button`、`history_show_all_empty_button` 与确认弹窗）及列表行 `.contextMenu` 删除入口（萃取锁定时禁用）

## 3. Unit Tests, Simulator Build & Gates

- [x] 3.1 新增 `Tests/HoyiDataTests/ShotHistoryRinseAndCleanupTests.swift` 覆盖短放水隐藏/压缩/旧证据保护、`markNotStarted`、损坏样本 TSV 保守跳过、笔记与未撤销/已撤销扣豆保护、`deleteBatch` 原子落盘与 `unrecognizedRows` 拒绝、以及拨杆徽章条件
- [x] 3.2 执行全量验收门禁：`openspec validate --all --strict --no-interactive`、`swift test --filter "HoyiDataTests|HoyiPresentationTests|HoyiNetworkTests|HoyiAITests"`、`xcodegen generate` + `OpenHOYI-Mock` Simulator 编译、`python3 scripts/audit_public_safety.py --fast` 并以个人身份提交本地分支
