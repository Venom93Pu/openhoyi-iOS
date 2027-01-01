# Tasks: v0.13.0 硬核萃取实验台（Extraction Lab）

## 1. 数据引擎、协议拟合与沙盒存储（`HoyiData` / `HoyiPresentation` / `HoyiAI`）

- [ ] 1.1 实现 `Sources/HoyiData/LeverToAutoCurveFitter.swift`（三档拟合、低流 `.bloom` 识别、净液重单调 `.weight` 与无秤 `.water`/`.time` 自动降级、全段 `validate()` + `HotSwitchFramePolicy.permits()` 强校验）并补齐 `Tests/HoyiDataTests/LeverToAutoCurveFitterTests.swift`。
- [ ] 1.2 实现 `Sources/HoyiData/ShotConsistencyScorer.swift`（Ghost 优先 → 同豆同曲线近 5 杯中位 → 冷启动 `.insufficientBaseline` 诚实降级、双杯对比评分与 4 项漂移归因）及 `Sources/HoyiPresentation/Chart/ShotPhasePortraitProjection.swift`（P–Q 平滑轨迹 + 原始零插值读数 + 等阻力线 + 双向游标定位），补齐 `Tests/HoyiDataTests/ShotConsistencyScorerTests.swift` 与 `Tests/HoyiPresentationTests/ShotPhasePortraitProjectionTests.swift`。
- [ ] 1.3 扩展 `Sources/HoyiData/StorageSandbox.swift` 新增 `blindCuppingDirectory`（`0o700`、`isExcludedFromBackup = true`、防符号链接、Live/Mock 隔离），实现 `Sources/HoyiData/BlindCuppingStore.swift`（4 步状态模型、未揭晓脱敏投影、揭晓指标快照、`F_FULLFSYNC` 原子落盘）并补齐 `Tests/HoyiDataTests/BlindCuppingStoreTests.swift`（验证 23 组 `PreferenceGroup` 零改动与跨沙盒隔离）。
- [ ] 1.4 扩展 `Sources/HoyiData/DomainBridge/DomainReadOnlyQuery.swift` 与 `Sources/HoyiAI/Agent/AiPromptTemplates.swift`，1:1 暴露 `consistencyReport` 与盲测复盘上下文说明并补齐单测验证键名一致。

## 2. Shell 状态编排与 Universal SwiftUI 界面（`HoyiApp`）

- [ ] 2.1 新增 `Sources/HoyiApp/Shell/AppShellStore+V013ExtractionLab.swift`：串联单杯复现度计算、左拨杆克隆拟合入口、盲测实验生命周期、幂等回写豆单 `brewNotes` 与 `BrewJournalNotes`，以及结果卡唯一 HOYI.AI 深度解读路由。
- [ ] 2.2 新增 `Sources/HoyiApp/History/ShotPhasePortraitCanvasView.swift` 与 `Sources/HoyiApp/History/ShotConsistencyCardView.swift`，集成至 `HistoryListAndDetailView.swift`（时间轴/P–Q 胶囊切换 + 与 `ShotVideoPlaybackPanelView` 双向游标联动 + 复现度卡 + 次级克隆入口 + 顶栏盲测入口）与 `DualShotComparisonView.swift`（全宽 A/B P–Q 叠加对比 + A vs B 复现度卡）。
- [ ] 2.3 新增 `Sources/HoyiApp/Curves/LeverToAutoCloneSheetView.swift`（三档切换、实测 vs 拟合叠加 `Canvas`、误差摘要、无秤降级提示、`.interactiveDismissDisabled(true)`，一键预填进入 `CurveEditorSheetHost` 高级曲线编辑器）。
- [ ] 2.4 新增 `Sources/HoyiApp/History/BlindCuppingLabSheetView.swift`（现场顺序盲测与历史挑杯盲评双模式、4 步防剧透工作流、盲评速记与偏好勾选、揭晓回写清单、历史实验列表与结果卡唯一 HOYI.AI 解读按钮，`.interactiveDismissDisabled(true)`），保持 `AppSettingsM1View` 5 分组零变更。

## 3. 工程同步、双模拟器 UI 测试与发布门禁

- [ ] 3.1 运行 `xcodegen generate` 同步 Xcode 工程，新增 `UITests/HoyiAppUITests/M9ExtractionLabUITests.swift` 覆盖 iPad 11" 横屏与 iPhone 18 Pro Max 竖屏全部核心流程。
- [ ] 3.2 执行全量 `swift test`、双模拟器分片测试 `bash scripts/run_dual_sim_uitests.sh --suite M9ExtractionLabUITests,M2SettingsAndBackupUITests,M8ShotVideoCaptureUITests --workers 2`、`openspec validate --all --strict --no-interactive`、Release `arm64` 栈审 `python3 scripts/audit_release_stack_depth.py` 与安全审计 `python3 scripts/audit_public_safety.py`，核实 0 错 0 警并标注真机待验边界。
