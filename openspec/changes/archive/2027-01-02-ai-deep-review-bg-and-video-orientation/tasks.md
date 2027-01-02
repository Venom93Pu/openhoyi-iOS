# Tasks: AI 深度复盘历史查询根治、关窗后台保活与无底录像横竖屏修复

## 1. OpenSpec 规格与基线校验
- [x] 1.1 创建 `openspec/changes/ai-deep-review-bg-and-video-orientation/` 下的 `proposal.md`、`design.md`、`specs/*/spec.md`、`tasks.md`
- [x] 1.2 运行 `openspec validate --all --strict --no-interactive` 确认 0 报错 0 警告

## 2. Workstream 1：AI 深度复盘历史查询、复现度与防循环护栏（`HoyiData`、`HoyiAI`、`HoyiNetwork`、`HoyiApp`）
- [x] 2.1 在 `DomainReadOnlyQuery` 增补 `shotId` 与 `focusedShotId` 参数支持、脱敏 `invalidArgumentsJSON(detail:)`，以及共享只读复现度计算辅助器（复用 `ShotConsistencyScorer`）
- [x] 2.2 在 `AiReadOnlyDataSource` 与 `AppShellStore+M5bAI` 暴露 `pinnedGhostShotId()`；在 `AiToolRegistry` 接入 `shotId` 过滤、方案 A 跨杯只读对比（保留写提案严格单杯锁定）、真实 `consistencyByShotId` 计算注入、单页采样/物理诊断缓存与清晰报错提示
- [x] 2.3 在 `OpenMcpToolRegistry` 同步 `list_extraction_history` 的 `shotId` 参数与 `consistencyByShotId` 注入，确保 HOYI.AI 与 Open MCP 1:1 同源
- [x] 2.4 在 `AiChatEngine` 增加同轮只读工具重复调用与连续报错温和拦截护栏（不破坏 `.unlimited` 默认预算），并同步更新 `AiPromptTemplates`（中/英双语）
- [x] 2.5 为 `HoyiDataTests`、`HoyiAITests`、`HoyiNetworkTests` 补充回归单元测试

## 3. Workstream 2：AI 关窗后台运行提示与有界 iOS 切后台保活（`HoyiApp`）
- [x] 3.1 在 `AppAiCoordinator` 与 `AppShellStore+M5bAI` 维护 `isWorkbenchPresented`、`AiBackgroundActivityState`（`.idle` / `.running` / `.unreadCompleted` / `.unreadFailed`），运行中无参重开保留 `activeContextShotId`
- [x] 3.2 在 `AppAiCoordinator` 接入有界 `UIApplication.shared.beginBackgroundTask("OpenHOYI.AiActiveTurn")` 并经 `HoyiAppMain` 的 `scenePhase` 路由触发与幂等释放
- [x] 3.3 在 `HomeView`、`BeansWorkbenchView`、`CurvesM1PickerView`、`ExtractionView` 复用统一 `0pt` 抖动紧凑指示组件，呈现后台运行态与未读完成/失败圆点

## 4. Workstream 3：无底录像全链路横竖屏修复（`HoyiData`、`HoyiAI`、`HoyiApp`）
- [x] 4.1 在 `ShotMediaModels` 与 `ShotMediaStore` 增补向后兼容的 `displayRotationDegrees`（`0/90/180/270`）及原子更新 + 关键帧缓存失效方法
- [x] 4.2 提取可单测的相机录制方向锁状态机（`ShotCameraRotationLockPolicy`），在 `LocalAVShotCameraSource`、`ShotCameraCompanionView`、`ShotCaptureCoordinator` 接入 iOS 17+ `AVCaptureDevice.RotationCoordinator` 同步预览与录制输出（录制期冻结维度），并顺手修复 `ShotCameraQRScannerViewController` 预览方向
- [x] 4.3 在 `ShotVideoPlaybackPanelView` 实现真实显示宽高比自适应视口、非破坏性 90° 一键旋转按钮与无损相册导出旋转；在 `ShotVideoContactSheetRenderer` 与 `AppAiCoordinator` 联动旋转 3×3 关键帧拼图并纳入签名失效键
- [x] 4.4 为 `HoyiDataTests`（`ShotMediaRecord` 兼容解码与存储更新）和 `HoyiAITests`（`ShotVideoContactSheetRenderer` 旋转后像素维度与渲染）补充单元测试

## 5. 全链路验证与收口
- [x] 5.1 运行 `swift test`（覆盖 `HoyiDataTests`、`HoyiAITests`、`HoyiNetworkTests`、`HoyiPresentationTests` 等全部 SwiftPM 目标）
- [x] 5.2 运行 `xcodegen generate` 与 iOS Simulator 编译验证（`xcodebuild build`），以及受影响套件的双模拟器分片 UI 测试（`bash scripts/run_dual_sim_uitests.sh --suite M5bAiWorkbenchUITests,M8ShotVideoCaptureUITests --workers 2`）
- [x] 5.3 运行 `openspec validate --all --strict --no-interactive` 与 `python3 scripts/audit_public_safety.py`，确认 0 报错 0 泄露
