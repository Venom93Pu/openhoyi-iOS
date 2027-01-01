# extraction-lab-v0130 Specification

## Purpose
定义 v0.13.0 硬核萃取实验台规范，覆盖左拨杆神杯三档拟合克隆为 Schema 4 高级自动曲线（含无秤诚实降级）、控变量防剧透盲测实验台与独立沙盒持久化、以及与无底视频双向联动的 P–Q 相平面图与 0–100 复现度评分。

## Requirements

### Requirement: Lever-to-Auto Schema 4 Curve Fitting and Honest Scale Degradation
`LeverToAutoCurveFitter` SHALL 将含有效 `0x80` 采样的历史杯确定性拟合为 1–20 段合法 Schema 4 `AdvancedCurveProfile`，支持精简（3–4 段）、均衡（5–8 段，默认）与精细（最多 16 段）三档实时切换并输出压力 RMSE、峰值偏差与反推水温（`75...105°C`）。连续低流静置（`P < 0.8 bar` 且 `Q < 0.6 mL/s` 持续 `>= 2s`）MUST 映射为 `.bloom`；仅存在净液重证据时生成严格递增 `.weight` 切段，无秤源杯 MUST 自动降级为 `.water`/`.time` 并明示；每段 MUST 通过 `AdvancedCurveProfile.validate()` 与 `HotSwitchFramePolicy.permits()` 后以 `prefill` 带入 `AdvancedCurveEditorView`。

#### Scenario: Scaled lever shot fits bloom and monotonic weights while unscaled shot degrades honestly
- **GIVEN** 一杯含 6s 低压静置与净液重 sidecar 的左拨杆历史杯，以及一杯无电子秤净液重记录的历史杯
- **WHEN** 分别按 `.simple`、`.balanced`、`.detailed` 调用 `LeverToAutoCurveFitter.fit`
- **THEN** 有秤杯 SHALL 识别 `.bloom` 闷蒸并输出严格递增 `.weight` 切段，无秤杯 MUST 标记 `degradedWithoutScale == true` 且全段仅使用 `.water`/`.time`；所有产物 MUST 通过 `validate()` 与 `HotSwitchFramePolicy.permits()`

### Requirement: Anti-Spoiler Blind Cupping Lab and Sandbox-Isolated Persistence
控变量盲测实验台 SHALL 由历史页顶栏次级入口打开独立全屏 Sheet（不新增第 6 主导航 Tab 或第 6 设置分组），支持现场顺序盲测与历史挑杯盲评双模式、2–3 杯单一控制变量（研磨度/水温/曲线/粉水比）及随机杯序。未揭晓前视图投影 MUST 强制隐藏差异变量值、真实曲线名与设定水温；揭晓后 `BlindCuppingStore` MUST 原子落盘至 `<sandbox>/blind_cupping_v1/`（`0o700`、`isExcludedFromBackup = true`、拒绝符号链接、Live/Mock 物理隔离、23 组 `PreferenceGroup` 零改动）并固化各杯摘要快照以抵御 30 天历史裁剪，支持幂等回写豆单 `brewNotes` 与各杯 `BrewJournalNotes`，结果卡提供唯一 HOYI.AI 解读按钮。

#### Scenario: Unrevealed session masks controlled variables and revealed snapshot survives history trim
- **GIVEN** 一场 3 杯研磨度盲测实验处于 `.brewing`/`.tasting` 阶段，随后用户完成盲评并点击揭晓保存
- **WHEN** 读取未揭晓与已揭晓阶段的脱敏投影，并在之后从 `ShotHistoryStore` 裁剪掉源杯记录
- **THEN** 未揭晓阶段各杯真值变量与曲线名 MUST 为 `nil`；揭晓后 `<sandbox>/blind_cupping_v1/` 必须隔离于 `live/` 与 `mock-sandbox/`，且 30 天裁剪后各杯摘要快照、豆单结论与 AI 解读上下文 SHALL 保持完整

### Requirement: Video-Synced P-Q Phase Portrait and Honest Consistency Scoring
单杯历史详情主图 SHALL 提供「时间轴 / P–Q 相平面」极简切换，复用 `ShotPhysicsDiagnostics` 与 UIKit `HorizontalChartScrubOverlay`（禁用 SwiftUI `DragGesture`）并与 `ShotVideoPlaybackPanelView` 共享双向游标联动；双杯对比 MUST 提供全宽 A/B P–Q 叠加对比与 A vs B 复现度。`ShotConsistencyScorer` SHALL 按「已钉选同曲线 Ghost → 同豆同曲线近 5 杯中位 → 冷启动待建立基准」顺序计算 0–100 复现度与 4 项漂移归因，有效基准 `< 1` 杯时 MUST 返回 `.insufficientBaseline`（`score == nil`）绝不编分，并 1:1 暴露给 `DomainReadOnlyQuery` 与 HOYI.AI。

#### Scenario: P-Q portrait syncs bidirectionally with video and cold start never fabricates a score
- **GIVEN** 一杯含无底录像与通道尖峰的历史杯，以及一条首次萃取无历史对照的新曲线
- **WHEN** 在单杯详情切换至 P–Q 相平面并横滑游标或播放视频，并对新曲线首杯运行 `ShotConsistencyScorer`
- **THEN** 相平面游标与无底视频帧 MUST 双向同步且纵滑不被拦截；新曲线首杯 MUST 返回 `.insufficientBaseline` 且 `score == nil`，`DomainReadOnlyQuery` 输出键名与 AI 提示词 1:1 一致

### Requirement: Universal Responsive Bounds, Single-CTA Compliance, and Verification Boundaries
新增界面 MUST 遵循 `v0.12.1` 单一主按钮与 5 分组设置零膨胀原则（`AppSettingsM1View` 零变更，历史详情克隆按钮为次级入口且零重复 AI 按钮），适配 iPad 11" 横屏与 iPhone 18 Pro Max（`440×956pt` / `956×440pt`）灵动岛与底部安全区，所有交互控件 `>= 48×48pt`、固定小按钮组零 `LazyVGrid`、可滚动模态 Sheet 加 `.interactiveDismissDisabled(true)`、静态分区包裹 `.hoyiTypeBoundary()` 以通过 Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000`）与公开安全审计；实机克隆曲线热切跟踪精度与实体连续盲测体验 MUST 标注为 `待真机验收`。

#### Scenario: Dual-simulator UI suite, stack audit, and safety gates pass with zero regressions
- **GIVEN** 在 iPad 与 iPhone 18 Pro Max 双模拟器运行 `M9ExtractionLabUITests` 与回归套件，并执行 Release `arm64` 栈审及安全审计
- **WHEN** 覆盖 P–Q 切换、克隆三档进编辑器、盲测 4 步闭环、双杯 A/B 相平面与设置页 5 分组回归检查
- **THEN** 所有触控热区、防误划关、5 分组设置零改动、`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000` 与 `audit_public_safety.py` 0 命中 SHALL 全部通过
