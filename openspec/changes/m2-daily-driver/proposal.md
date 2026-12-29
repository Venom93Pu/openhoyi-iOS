# Proposal: M2 完整日常主力版（曲线、豆仓、复盘对比、海报与双向备份）

## Why
M1 已验证 HOYI 核心协议、硬件安全门禁、双端模拟器运行与单 Target 自签基线。M2 将把应用推进到咖啡台日常主力可用状态：补齐自定义曲线与多段序列编排、豆仓二进制账本与今日豆单、复盘笔记与双杯五指标零插值对比、瓷白/曜黑海报与采样 CSV 导出、跨栏对齐照片壁纸、14 音频语音反馈，以及与 Android 端双向兼容的全量 ZIP 备份和沙盒外 5 份轮转，确保免费 7 天自签续签或跨设备迁移数据零丢失。

## What Changes
- **自定义曲线、多段序列与分享导入**：新增 `CustomCurveStore`（`custom_curves_v1.json` 含 6 秒撤销软删）、`CurveSequenceStore`（`curve_sequences_v1.json` + 10 套只读预设）、`CurveUsageLedger`、`PresetSlots` 绑定与 `CurveLibrary`；新增二维码/剪贴板/口令/`openhoyi://curve` 与零 SSRF xBloom 导入；将自定义压力/变流与 `SequenceExecutionController` 接线至 `AppShellStore` 与 `LiveRuntimeBridge`。
- **豆仓账本、备豆延迟扣减与今日豆单**：实现与 Android 逐字节兼容（含 MUTF-8 与尾部 SHA-256）的 `bean_inventory_v1.bin`、v3 侧车 `bean_metadata_v1.json`（养豆期/单杯成本）、`bean_preparation_v1.json`（`RealExtractionClassifier` 反冲洗过滤 + 2 小时被动拨杆认领 + 退豆）与 `today_bean_menu`。
- **复盘、双杯五指标对比、海报工作台与 CSV**：实现 `brew_journal_v1.json`（schema 1–5）、严格零插值双杯 5 指标（压力/水量/温度/秤重/净液重，拒绝跨段净重差值 `NET_SEGMENTS`）、Porcelain/Obsidian 全彩 `ShotShare`/`CurveShare` 离屏海报与标准 6 列采样 CSV 导出。
- **壁纸、14 音频反馈与双向全量备份**：实现 `page_background`（`solid`/`mist`/`slate`/`photo:<uuid>`，10–32% 强度，去 EXIF 2048px/4MP 归一化，跨栏坐标对齐与实底护眼）、14 段流速启发式萃取完成语音反馈（默认关）、`AppBackupEngine`（11 核心文件 + 22 偏好组 + `LegacyHistory`/`LegacyCurve` 无损透传 + 零凭据泄漏 + 沙盒外 5 份自动轮转与 `PERMISSION_LOST`）。

## Capabilities

### New Capabilities
- `m2-daily-driver`: 涵盖自定义曲线与多段序列管理/导入/编排、MUTF-8 二进制豆仓账本与延迟扣减、品鉴复盘与双杯五指标零插值对比、Porcelain/Obsidian 全彩海报与 CSV 导出、跨栏对齐壁纸与 14 音频反馈，以及 Android 双向兼容全量 ZIP 备份与沙盒外 5 份轮转。

### Modified Capabilities
- 无（M1 硬件安全门禁、协议白名单、Universal 布局断点与不可变语义色维持零降级）。

## Out of Scope（Non-Goals）
- M3 能力：纯 C `CLzma1` 与 Supvan T50 Pro BLE 打印、AirPrint 小票、`DeviceHub`、HOYI.AI（DeepSeek SSE/OCR/16 工具）、BeanShelf 9 端点同步与 Open MCP 服务端。
- 旧版 Android UniApp（`LegacyHistory`/`LegacyCurve`）文件导入器与旧版页面（仅在存储和备份 ZIP 中无损透传原文件）。
- 第三方统计/RUM、App Extension、CloudKit、Classic BT SPP/TCP 9100 打印，以及向 `boolean93/openhoyi` 的任何推送。

## Impact
- 扩展 `HoyiProtocol`、`HoyiData`、`HoyiPresentation`、`HoyiBluetooth` 与 `HoyiApp`，不新增第二个 App Target，保持单 Target Universal 自签配额与 `live/` / `mock-sandbox/` 物理隔离。
