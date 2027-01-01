# Change Proposal: v0.13.0 硬核萃取实验台（神杯克隆、控变量盲测与 P–Q 相平面复现度）

## Why

完成 `v0.10.0` 高级液重曲线、`v0.11.0` 吧台活体中控与 `v0.12.0`/`v0.12.1` 无底录拍、5 分组设置与 AI 单轨复盘后，进阶萃取调参仍存在三处断点：其一，左拨杆手拉神杯无法直接拟合克隆为 Schema 4 自动曲线；其二，对比研磨度/水温/曲线/粉水比时缺乏遮蔽差异参数的防剧透盲测工具与豆单沉淀机制；其三，历史回放与双杯对比缺少直观的 P–Q 相平面闭环图（含无底视频双向联动）及跨杯量化复现度评分。

## What Changes

- **左拨杆神杯 → 高级自动曲线克隆（`HoyiData` / `HoyiApp/Curves`）**：新增纯函数 `LeverToAutoCurveFitter`，支持精简（3–4 段）/均衡（5–8 段，默认）/精细（最多 16 段）三档实时拟合，将 `P < 0.8 bar` 低流静置自动映射为 `bloom`，有净液重证据时默认生成单调 `.weight` 切段、无秤历史杯自动降级 `.water`/`.time` 并明示原因，强制通过 `AdvancedCurveProfile.validate()` 与逐段 `HotSwitchFramePolicy.permits()`；预览弹窗展示原始 vs 拟合叠加与误差摘要，确认后以 `prefill` 带入 `AdvancedCurveEditorView`。
- **控变量盲测实验台（`HoyiData` / `HoyiApp/History`）**：从历史顶栏次级入口打开独立全屏 Sheet（零第 6 Tab、零设置分组膨胀），支持现场顺序盲测与历史挑杯盲评双模式、2–3 杯单一控制变量（研磨度/水温/曲线/粉水比）、随机杯序与防剧透脱敏投影；揭晓后原子落盘至沙盒隔离目录 `<sandbox>/blind_cupping_v1/`（含各杯指标快照防 30 天裁剪），可选回写豆单 `brewNotes` 与各杯 `BrewJournalNotes`，结果卡提供唯一 HOYI.AI 深度解读入口。
- **P–Q 相平面图 + 单杯/双杯复现度评分（`HoyiData` / `HoyiPresentation` / `HoyiApp/History` / `HoyiAI`）**：复用 `ShotPhysicsDiagnostics` 与 UIKit `HorizontalChartScrubOverlay`，在单杯主图新增「时间轴 / P–Q 相平面」切换并与 `ShotVideoPlaybackPanelView` 共享双向游标联动；双杯对比新增全宽 A/B P–Q 叠加对比与 A vs B 复现度；单杯复现度按「已钉选同曲线 Ghost → 同豆同曲线近 5 杯中位 → 冷启动待建立基准」诚实计算 0–100 分与 4 项漂移归因，1:1 暴露给 `DomainReadOnlyQuery` 与 HOYI.AI。

## Non-Goals / Out-of-Scope

- 不改动 BLE 协议帧、固件 `1.1.3`–`1.1.6` 控机白名单、`0xBFFF` 告警掩码、`Unknown` 禁重试与 `F_FULLFSYNC` 恢复屏障。
- 不改动 23 组 `PreferenceGroup`、`AppBackupSpec`、`CloudDriveSyncSpec`、`LanFullSyncPathValidator` 或设置页 5 分组（`AppSettingsM1View` 零变更）。
- 不新增 App Target、Extension、Entitlements、第三方埋点、第 6 主导航 Tab 或额外历史详情 AI 按钮；严格 GPL-2.0 独立实现。
- 实机上运行克隆热切曲线的物理跟踪误差与实体连续盲测体验标为「待真机验收」。

## Capabilities

### New Capabilities
- `extraction-lab-v0130`: 硬核萃取实验台规范，覆盖左拨杆神杯 Schema 4 三档拟合克隆、控变量防剧透盲测实验台与独立沙盒持久化、以及视频双向联动 P–Q 相平面图与 0–100 复现度评分。

## Impact

- **受影响目标**：`HoyiData`、`HoyiPresentation`、`HoyiAI`、`HoyiApp`、`Tests/HoyiDataTests`、`Tests/HoyiPresentationTests`、`UITests/HoyiAppUITests`。
- **门禁**：单 Target 自签（`TARGETED_DEVICE_FAMILY = "1,2"`）、`openspec validate --all --strict --no-interactive`、Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000`）、`python3 scripts/audit_public_safety.py` 0 命中。
