# Tasks: M2 完整日常主力版（曲线、豆仓、复盘对比、海报与双向备份）

详细分步实施计划（含接口签名、Review Focus 与 TDD 步骤）见 [2026-12-29-m2-daily-driver.md](../../../docs/superpowers/plans/2026-12-29-m2-daily-driver.md)。

## 1. M2-A: 纯 SwiftPM 数据、账本、对比与备份内核（`swift test` 独立可验）

- [ ] 1.1 扩展 `HoyiProtocol` 与 `HoyiData` 基础能力：实现 `ModifiedUTF8`、`CanonicalJSONChecksum`（UTF-16 码元计数与排序）、10 套只读预设 `CurveSequenceCatalog`、`CustomCurveAdapter`/`CustomPressureCurveAdapter`、`CustomCurveFingerprint`、`StorageSandbox`（`files/` 与 `page-backgrounds/`）及全部 22 组 `PreferenceGroup` + `curves.selected` 平滑迁移；运行 `swift test --filter 'CurveCatalogAndStoreTests|HoyiDataM1Tests'` 验证通过。
- [ ] 1.2 实现 `HoyiData` 曲线与序列存储：`CustomCurveStore`（`custom_curves_v1.json` 含 6 秒撤销软删与 `clearedBindings`）、`CurveSequenceStore`（`curve_sequences_v1.json`）、`CurveUsageLedger`（`curve_usage_v1.tsv`）、`PresetSlots`（`<id>#<uuid>` 与 `empty`）及统一 `CurveLibrary`；运行 `swift test --filter CurveCatalogAndStoreTests` 验证通过。
- [ ] 1.3 实现 `HoyiProtocol` `XBloomLinkParser` 与零 SSRF `XBloomCurveImporter`（3 个硬编码 HTTPS 端点、禁重定向、8s/1MiB 限制、茶饮/温差拒绝与单曲线/序列映射）及统一口令/URL/JSON/QR 解码路由；运行 `swift test --filter XBloomAndShareImportTests` 验证通过。
- [ ] 1.4 实现 `HoyiData` 豆仓核心：`BeanInventoryStore`（`bean_inventory_v1.bin` 大端 MUTF-8、v1/v2 读、v2 写、幂等 `eventId`、尾部 SHA-256 与损坏保原）、`BeanMetadataStore`（`bean_metadata_v1.json` v1..v3、字段级 `updatedAt`、养豆期与单杯成本）及 `TodayBeanMenuStore`；运行 `swift test --filter BeanInventoryAndMetadataTests` 验证通过。
- [ ] 1.5 实现 `HoyiData` 延迟扣减与冲煮日志：`BeanPreparationStore`（`bean_preparation_v1.json`）、`RealExtractionClassifier`（反冲洗与 `<12s` 空放过滤）、`shot-dose:<id>` / `shot-revert:<id>` 幂等结算与 2 小时被动拨杆认领、`BrewJournalStore`（`brew_journal_v1.json` schema 1..5）及 4 个无损透传文档容器（`legacy_history.json`、`legacy_curves.json`、`bean_sync_links_v1.json`、`ai_automatic_shot_review_attempts_v1.json`）；运行 `swift test --filter BeanPreparationAndJournalTests` 验证通过。
- [ ] 1.6 实现 `HoyiPresentation` M2 纯策略层：双杯 5 指标零插值对比投影（`ComparisonProjection` / `ComparisonDifferences` 含 `NET_SEGMENTS` 拒算）、`ShotShare` / `CurveShare` Porcelain/Obsidian 海报模型与 6 列 POSIX `ShotCsvExporter`、`WallpaperPolicy`（`solid`/`mist`/`slate`/`photo:<uuid>` `10..32%`）及 14 音频流速分档 `BrewFeedbackTracker`；运行 `swift test --filter 'ComparisonAndShareTests|WallpaperAndAudioPolicyTests'` 验证通过。
- [ ] 1.7 实现 `HoyiData` 双向全量备份引擎：`AppBackupEngine`（`openhoyi-app-backup` `schemaVersion=1`、`manifest.json` SHA-256、11 核心文件 + 22 偏好组 + `ShotHistoryStore` ↔ `prefs/shot_history.json` 桥接、零凭据泄漏、10k/32MiB/256MiB 限额、路径穿越/symlink 拦截、事务回滚与 5 份自动轮转逻辑）；运行 `swift test --filter AppBackupEngineTests` 与全量 `swift test` 验证通过。

## 2. M2-B: Bluetooth 序列接线、Universal SwiftUI 界面与双端模拟器验收

- [ ] 2.1 扩展 `HoyiBluetooth` `LiveRuntimeBridge` 与 `HoyiApp` `AppShellStore`：接入 `customPressureStartPermit`、`customCurveStartPermit`、`SequenceExecutionController` 多段执行循环（含 Mock `startSequencePour` 与段间 `0x11 brewWait`，真机 BLE 路径标注「待真机验收」）、`BeanPreparationStore` 延迟结算/退豆与 `P3_UNCONFIRMED_DOSE` 灵动岛、`openhoyi://curve` 与 xBloom URL 路由；运行 `swift test --filter 'HoyiBluetoothTests|HoyiSessionTests'` 与 `xcodebuild` 验证通过。
- [ ] 2.2 实现 `HoyiApp` 曲线/序列编辑器与导入工作台：扩展 `CurvesM1PickerView` 支持全部曲线与 10 套预设/用户序列、新建与编辑压力/变流自定义曲线、`AUTO_POUR` / `CUSTOM_GROUP` 序列编辑器、6 秒撤销删除条、QR 扫码（`AVCaptureSession` + `Vision`）/ 剪贴板 / xBloom 导入预览与冲突另存；运行 `xcodebuild` 验证双 Scheme 0 Swift 告警编译。
- [ ] 2.3 实现 `HoyiApp` 豆仓与复盘对比工作台：落地豆仓（`BEANS` Tab：列表/详情、批次入库/调整/归档、养豆期与单杯成本、今日豆单、一键备豆与退豆）、历史品鉴复盘编辑与双杯 5 指标零插值叠加对比页（含触摸 Scrub 与 `NET_SEGMENTS` 说明）、`ShotShare` / `CurveShare` CoreGraphics 1080px 离屏海报工作台与采样 CSV 分享导出；运行 `xcodebuild` 验证双 Scheme 0 Swift 告警编译。
- [ ] 2.4 实现 `HoyiApp` 跨栏对齐壁纸、14 音频反馈与沙盒外 5 份备份设置页：实现照片壁纸选取/去 EXIF 2048px 4MP 归一化/窗口坐标对齐与实底护底、`AVAudioPlayer` `.duckOthers` 14 音频播报器与试听、`UIDocumentPickerViewController` 外部文件夹 Security-Scoped Bookmark 授权、`NSFileCoordinator` 5 份自动备份轮转与 `PERMISSION_LOST` 常驻横幅；运行 `xcodebuild` 验证通过。
- [ ] 2.5 扩展 `HoyiAppUITests` 并完成双端模拟器全量验收与门禁收尾：在 **iPad Pro 13-inch (M5)** 与 **iPhone 18 Pro Max**（横/竖屏 × 中/英 × `1.1×` 字号 × 照片壁纸）跑通 M2 全链路 Mock XCUITest 与逐像素视觉 QA，跑通全量 `swift test`、`openspec validate --all --strict --no-interactive`、`plutil -lint Config/Info.plist` 与 `python3 scripts/audit_public_safety.py`（0 命中），归档 `m2-daily-driver` OpenSpec 并明确标注真机硬件待验收项。
