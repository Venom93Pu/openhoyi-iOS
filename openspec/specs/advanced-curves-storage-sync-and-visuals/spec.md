# advanced-curves-storage-sync-and-visuals Specification

## Purpose
定义 Schema 4 高级曲线与 `stage-markers-<id>.tsv` 切段标记旁路文件的本地持久化、ZIP 备份、iCloud Drive 与局域网跨端兼容同步、曲线库分类筛选以及切段竖线和 6+3 安全扩展 CSV 的呈现规范。

## Requirements

### Requirement: Schema 4 Persistence, Preset Slots, and Stage-Markers Sidecar
`CustomCurveStore` SHALL 持久化 Schema 4 `draft-*` 并拒绝落盘 `adv-preset-*`；`PresetSlots` MUST 保持 `adv-preset-*` 裸 ID（不拼 `#<uuid>`）并路由至 `.ready(wireSlot: 7, selectCurve: true)`，`CurveLibrary` 与 `CurveUsageLedger` 同步识别。`ShotHistoryStore` SHALL 原样持久化 `STAGE_COMPLETE` 并维护 SHA-256 绑定的 `stage-markers-<id>.tsv`（`# openhoyi-shot-stage-markers-v1`、`<= 512 KiB`），覆写样本前失效、删杯同删并清理 >30 天孤立文件。

#### Scenario: Stage-markers sidecar round-trips with SHA-256 integrity and cleans up on delete
- **WHEN** 一杯 4 段高级曲线萃取保存 `samples-<id>.tsv` 与 `stage-markers-<id>.tsv` 且 `reason = "STAGE_COMPLETE"`，随后删除该杯记录
- **THEN** 仅当 `raw-sha256` 匹配主样本时读回完整切段标记，`STAGE_COMPLETE` 不回退为 `MANUAL`，删除记录时连带移除 `stage-markers-<id>.tsv`。

### Requirement: Backup, iCloud Drive, and LAN Full Sync Backward Compatibility
`AppBackupSpec` MUST 将 `files/shot_samples/stage-markers-[A-Za-z0-9_-]{1,80}\.tsv` 加入白名单以支持双向 ZIP 备份。`CloudDriveSyncModels`、`CloudDriveSyncMerge`、`CloudDriveSyncEngine` 与 `LanFullSyncMirror` SHALL 维持 `schemaVersion = 1` 兼容：在 `SyncedShotShardDocument` 上增可选 `stageMarkersSidecarTSV`（下载校验头行、`<= 512 KiB` 与防符号链接，tombstone 删除同步清除本地 `stage-markers`），在 `curves.json` 合并 Schema 1–4 `draft-*` 并拒绝 `adv-preset-*` 与所有密钥。

#### Scenario: Cross-device sync merges Schema 4 curves and stage markers without breaking older peers
- **WHEN** 新端通过 iCloud Drive 或局域网全量同步发送 Schema 4 `draft-*` 曲线与带 `stageMarkersSidecarTSV` 的单杯分片，同时对端存在不含该字段的旧分片
- **THEN** 新旧分片均在 `schemaVersion = 1` 下正常解码，`stage-markers-<id>.tsv` 无损还原，Schema 4 `draft-*` 按 LWW 合并，任何异常 `adv-preset-*` 记录被过滤。

### Requirement: Advanced Category Filtering, Localization, and Safe Extended CSV
`CurveCategoryFilter` SHALL 按 `ALL`、`ADVANCED`、`SEQUENCE`、`DARK`、`MEDIUM`、`LIGHT`、`SUPER` 排序，其中 `ADVANCED` 匹配内置与用户高级曲线且不破坏烘焙度筛选，`customOnly` MUST 排除 `adv-preset-*`。`ExtractionReference.alignMarkers` SHALL 对齐萃取原点供双杯对比与分享长图绘制切段竖线，且 `formatShotCsv` MUST 在固定 6 列后按存在性依次附加 `beverage_weight_g`、`stage`、`lever_opening_pct`（零热敏/标签打印）。

#### Scenario: Filter separates custom from built-in presets and CSV appends only populated columns
- **WHEN** `CurveSearch` 以 `customOnly = true` 与 `category = .advanced` 过滤，且 `formatShotCsv` 导出含液重与切段标记但无拨杆数据的萃取记录
- **THEN** 内置 `adv-preset-*` 被排除而用户 Schema 4 曲线保留，CSV 表头精确为 `elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c,beverage_weight_g,stage`。

### Requirement: Responsive Advanced Curve UI, Dynamic Island, and Stack-Depth Safety
`AdvancedCurveEditorView`、`CurvesM1PickerView`、`ExtractionView`、`DualShotComparisonView` 与 `ShotShareWorkbenchView` MUST 适配 iPad 横屏与 iPhone（含 iPhone 18 Pro Max），满足 `>= 48×48pt` 触控热区、复用 `HoyiNumericStepperRow`、锁定语义色并在所有静态分区边界加 `.hoyiTypeBoundary()`，使 Release `arm64` 审计维持 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`。`ExtractionIslandPolicy` SHALL 新增 `p1AdvancedScaleDisconnected`（rank 3，CRIT）与 `p2AdvancedScaleRequired`（rank 6，WARN）。

#### Scenario: Unscaled advanced curve surfaces Dynamic Island warning and preserves 0pt idle height
- **WHEN** 需秤高级曲线在无秤状态下进入萃取页、随后运行中掉秤，最终切回普通曲线待机
- **THEN** `ExtractionIslandPolicy` 依次输出 `.p2AdvancedScaleRequired`（`.warn`）与 `.p1AdvancedScaleDisconnected`（rank 3、`.crit`、不可关闭），待机态严格保持 `0pt`。
