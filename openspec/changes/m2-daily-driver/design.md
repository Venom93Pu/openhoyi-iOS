# Design: M2 完整日常主力版（曲线、豆仓、复盘对比、海报与双向备份）

## Context
M1（[spec.md](../../../openspec/specs/m1-core-controller/spec.md)）已完成纯 Swift 6 / SwiftUI 单 Target Universal 核心中控、109 项核心单测与 Xcode 27.3 双端模拟器验收。动机与产品定位见 [proposal.md](./proposal.md) 及总体架构 [2026-12-29-ipad-architecture-design.md](../../../docs/superpowers/specs/2026-12-29-ipad-architecture-design.md)。M2 在不增加第二个 App Target、不引入第三方依赖或云同步、且严格维持 `live/` 与 `mock-sandbox/` 物理隔离的前提下，补齐日常主力工作流与 Android 端 100% 双向数据互操作。

## Goals / Non-Goals

**Goals:**
- 100% 字节级兼容 Android `bean_inventory_v1.bin`（MUTF-8、v1/v2、尾部 SHA-256）、UTF-16 规范 JSON SHA-256 文档与 `openhoyi-app-backup`（`schemaVersion = 1`）双向 ZIP 归档。
- 将纯数据、编解码、对比算法、分类器、CSV 生成与备份引擎全部沉在零 UI SwiftPM 模块（`HoyiProtocol` / `HoyiData` / `HoyiPresentation`），先通过 `swift test` 独立验收，再接入 `HoyiBluetooth` 与 `HoyiApp`。
- 完整支持自定义压力/变流曲线、10 套预设 + 用户多段序列、零 SSRF xBloom 导入、豆仓延迟扣减与退豆、双杯 5 指标零插值对比、Porcelain/Obsidian 离屏海报、跨栏对齐壁纸、14 音频反馈及沙盒外 5 份自动备份轮转。

**Non-Goals:**
- M3 外设/AI/局域网能力（`CLzma1`、Supvan BLE、AirPrint、`DeviceHub`、`HoyiAI`、`HoyiNetwork`）。
- 旧版 Android UniApp（`LegacyHistory` / `LegacyCurve`）导入器与旧版页面（仅存储与备份层无损透传）。
- 付费 CloudKit Entitlement、App Extension 或第三方统计埋点。

## Decisions

### 1. 纯 Swift 实现 Java Modified UTF-8（`MUTF-8`）与 UTF-16 规范 JSON 校验和
- **决策**：在 `HoyiData` 中提供独立的 `ModifiedUTF8` 编解码器（`U+0000 -> 0xC0 0x80`，辅助平面码点拆为 6 字节代理对）以及 `CanonicalJSONChecksum`（按 `str.utf16.count` 与 UTF-16 码元字典序生成 SHA-256）。
- **理由**：Android 端 `DataOutputStream.writeUTF` 与 `String.length` 均基于 UTF-16/MUTF-8；若 Swift 使用标准 UTF-8 或 `String.count`，含 emoji（如 `🫘`）的豆名或曲线名在双端导入时会触发 SHA-256 / 解码失败。
- **替代方案**：仅在 iOS 内部使用标准 UTF-8，放弃 Android 互导 → 被排除，违背跨设备迁移目标。

### 2. 存储目录对齐与 `ShotHistoryStore` ↔ `prefs/shot_history.json` 桥接
- **决策**：扩展 `StorageSandbox` 新增 `filesDirectory`（`files/`，存放 11 个核心文档）与 `backgroundsDirectory`（`page-backgrounds/`），全部仍嵌套在 `live/` 或 `mock-sandbox/` 下；`PreferencesStore` 补齐全部 22 组白名单并将 `active_curve_id` 单向平滑迁移至 `curves.selected`；`AppBackupEngine` 在打包/恢复时桥接 `ShotHistoryStore` 的 `entries_v1.tsv`/`machine_timing_evidence_v1.tsv` 与 `prefs/shot_history.json`，同时放宽采样 ID 校验正则至 `[A-Za-z0-9_-]{1,80}` 以兼容 Android 备份。
- **理由**：保持 M1 既有单测和文件结构稳定，同时让生成的 ZIP 归档目录树与 Android `AppBackupArchive` 1:1 逐项一致。

### 3. xBloom 零 SSRF 与禁止重定向抓取策略
- **决策**：`XBloomLinkParser`（位于 `HoyiProtocol`）仅解析 `ShareId` / `CollectiveRecipeId` 与区域枚举；网络客户端仅向 3 个硬编码 HTTPS API 端点发起 POST，通过自定义 `URLSessionTaskDelegate` 强制拒绝所有 HTTP 重定向（`completionHandler(nil)`），限 8s 超时、1 MiB 体积与严格 UTF-8。
- **理由**：彻底阻断恶意链接导致的 SSRF、内网探测、明文重定向与超大响应 OOM。

### 4. 纯 Swift `HoyiPresentation` 承载对比投影、壁纸策略与音频分档，UIKit/CoreGraphics 仅封装渲染与播放
- **决策**：将双杯 5 指标零插值投影（`ComparisonProjection` / `ComparisonDifferences`）、海报排版数据模型与 CSV 格式化（`ShotShareModels` / `ShotCsvExporter`）、壁纸强度/护底策略（`WallpaperPolicy`）以及 14 音频流速分档器（`BrewFeedbackTracker`）落在零 UI 模块中通过 `swift test` 穷举测试；`HoyiApp` 仅负责 CoreGraphics 1080px 离屏海报绘制、相册/图片规范化、`AVAudioSession`/`AVAudioPlayer` 播放、`UIDocumentPickerViewController` 外部文件夹 Bookmark 授权及 SwiftUI 视图。
- **理由**：延续 M1 零 UI 内核可测性，确保核心算法 100% 脱离 UIKit 在 CLI 毫秒级回归。

### 5. `LiveRuntimeBridge` 补齐自定义曲线与序列真机下发门控，与 Mock 严格分层验证
- **决策**：为 `LiveRuntimeBridge` 接线 `customPressureStartPermit`、`customCurveStartPermit` 及 `SequenceExecutionController` 编排循环（含段间 `0x11 brewWait` 与 90s 冷却/升温门限），同时保留 `OutboundWritePolicy` 与 `F_FULLFSYNC` 恢复屏障零降级；无真机阶段仅通过单元测试与 Mock 沙盒验收，并在文档与提交记录中显式标注真实 BLE 路径「待真机验收」。

## Risks / Trade-offs
- **[风险] 沙盒外自动备份 Security-Scoped Bookmark 在系统重启或 iCloud Drive 移动目录后失效** → [缓解] 每次刷新、开启或执行自动备份前均做读写探测，遇权限异常立即持久化 `PERMISSION_LOST` 并停用自动调度，UI 展示常驻横幅引导重新授权（禁用瞬态 Toast）。
- **[风险] 照片壁纸叠加半透明背景影响咖啡台远距读数对比度** → [缓解] 强制壁纸可见度上限 `32%`（遮罩 `68..90%`），仪表盘/图表/输入框/告警条保留全实底或高不透明磨砂护底（`ExtractionIslandColors(..., photoWallpaper: true)`）。
- **[风险] ZIP 恢复中途 I/O 失败导致数据半写损坏** → [缓解] 恢复前先校验全量 SHA-256、白名单路径与 `PreferencesCodec`，并捕获当前沙盒内存/磁盘快照；任一步骤失败立即原子回滚至恢复前快照，且萃取/控机进行中硬拒绝备份与恢复操作。
- **[风险] 外部上游 `../openhoyi` 持续更新引起字段偏移** → [缓解] 所有二进制/JSON/备份测试均使用仓内自包含黄金向量与跨端互导测试，不依赖运行期访问 `../openhoyi`。
