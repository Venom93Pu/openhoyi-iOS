# Design: v0.13.0 硬核萃取实验台（Extraction Lab）

## Context

详见仓库内完整设计稿 `docs/superpowers/specs/2027-01-01-extraction-lab-v0130-design.md`。本期建立在 `main`（`ba401aa` / `v0.12.1`）基线之上，严格遵守 5 分组设置零膨胀、单一主按钮与单一 AI 入口收口、以及历史无底视频双向游标契约。

## Decisions

1. **三档纯函数曲线拟合（`HoyiData/LeverToAutoCurveFitter.swift`）**：基于零相位平滑 `P(t)`/`Q_in(t)` 提取连续低流静置为 `.bloom`，对其余区段按 L2 误差自底向上合并至精简（3–4 段）/均衡（5–8 段，默认）/精细（最多 16 段），逐段映射动作（`.pressureConstant`/`.pressureFollow`/`.flow`/`.bloom`），仅当存在 `beverageHundredthsGram` 净液重证据时生成严格递增 `.weight` 切段，否则显式降级 `.water`/`.time`；全量通过 `AdvancedCurveProfile.validate()` 与 `HotSwitchFramePolicy.permits()` 后再预填进入 `AdvancedCurveEditorView`。
2. **沙盒隔离盲测存储与防剧透投影（`HoyiData/BlindCuppingStore.swift`）**：在 `StorageSandbox` 新增 `blindCuppingDirectory`（`<root>/blind_cupping_v1/`，POSIX `0o700` + `isExcludedFromBackup = true` + 拒绝符号链接），不触碰 23 组 `PreferenceGroup` 与跨端同步白名单；非 `.revealed` 状态下视图投影层强制抹除真值参数；揭晓时固化各杯 `BlindCupShotSnapshot` 防止 30 天历史滚动裁剪后变空壳，并支持幂等追加豆单 `brewNotes` 与合并写入 `BrewJournalNotes`。
3. **P–Q 相平面视频联动与复现度评分（`HoyiPresentation` + `HoyiData`）**：`ShotPhasePortraitProjection` 复用 `ShotPhysicsDiagnostics` 零相位平滑轨迹、通道尖峰与原始观测读数，画布复用 `HorizontalChartScrubOverlay` 与 `HistoryListAndDetailView` 既有的 `videoCursorElapsedMs` / `chartScrubSeekRequest` 实现曲线↔视频双向游标；`ShotConsistencyScorer` 按「同曲线 Ghost → 同豆同曲线近 5 杯中位 → 诚实 `.insufficientBaseline`」计算 0–100 分与 4 项漂移归因，并 1:1 暴露给 `DomainReadOnlyQuery` 与 `AiPromptTemplates`。
4. **Universal 双端响应式与浅类型树**：所有新增视图与分区均包裹 `.hoyiTypeBoundary()`，固定小按钮组使用非懒加载 `HStack`/`VStack`（禁用 `LazyVGrid`），可滚动模态弹窗添加 `.interactiveDismissDisabled(true)`，触控区实测 `>= 48×48pt`，历史详情保持唯一主按钮「海报 / CSV」与唯一 AI 复盘按钮。

## Verification Boundaries

- **SwiftPM 单测**：全覆盖 `LeverToAutoCurveFitterTests`、`ShotConsistencyAndPhaseTests`、`BlindCuppingStoreTests` 及既有全量套件。
- **双模拟器 Mock UI 测试**：在 iPad 11" 横屏与 iPhone 18 Pro Max 竖屏运行 `M9ExtractionLabUITests` 及回归套件（`--workers 2`）。
- **门禁**：`openspec validate --all --strict --no-interactive`、Release `arm64` 栈审、`python3 scripts/audit_public_safety.py`。
- **待真机验收**：克隆高级曲线在实体 HOYI 上的多段热切实际压力跟踪表现、实体连续盲测出杯与蓝牙秤协同体验。
