# Proposal: AI 深度复盘历史查询根治、关窗后台保活与无底录像横竖屏修复

## Why
1. **深度复盘反复查询萃取历史**：从单杯进入 HOYI.AI 深度复盘时，`extraction_history` 被 `selectedHistoryId` 静默锁死在 1 条记录且不接受 `shotId` 参数（报错仅返回黑盒 `invalid_arguments`），同时 `AiToolRegistry` 漏传 `consistencyByShotId` 导致 `consistencyReport` 恒为 `null`；默认不限工具预算又无重复调用护栏，模型为查同豆/同曲线趋势会反复换参重试；非单杯分页时 `buildPhysicsDiagnosticsMap` 串行逐杯全量读盘重算也易造成卡顿。
2. **AI 关窗后台运行体验缺失**：点 `×` 关闭 HOYI.AI 弹窗后任务虽在 `AppAiCoordinator` 内继续运行，但外部各 `HOYI.AI` 入口无“后台分析中/已完成待查看”提示，从首页重开还会清空当前聚焦单杯状态；且切至 iOS 后台缺少有限时长 `beginBackgroundTask` 保活。
3. **无底萃取录像横竖屏方向错位**：`LocalAVShotCameraSource` 将录制管线 `videoOutput.connection.videoRotationAngle` 硬编码为 `90°`（竖屏），横置 iPhone 伴侣或 iPad 拍出的视频被压成 `1080×1920` 竖条且画面侧躺 90°；同时历史回放不支持修正已有错向录像，视口高度也未适配横竖屏比例。

## 变更目标
1. **方案 A 深度复盘历史查询根治**：
   - `extraction_history` 与 Open MCP `list_extraction_history` 新增可选 `shotId` 精准过滤参数，返回清晰脱敏参数错误提示；
   - 单杯深度复盘下允许 `extraction_history` 只读查询同豆/同曲线往期记录（返回 `focusedShotId` 标明主复盘杯），而写提案（`propose_brew_review` / `propose_shot_cleanup`）与 `extraction_samples` 保持既有单杯安全边界（或仅显式授权单杯）；
   - 真正计算并注入 `consistencyByShotId`（复用 `ShotConsistencyScorer` 同曲线 Ghost / 近 5 杯中位基线）至 HOYI.AI 与 Open MCP，并增加采样/诊断只读缓存与引擎级重复调用护栏。
2. **AI 关窗后台运行与短时切后台保活**：
   - 维护弹窗关闭期间的后台流式状态（运行中 / 未读完成 / 未读失败），在首页、曲线、豆仓、萃取等 `HOYI.AI` 入口呈现 `0pt` 抖动紧凑指示，流式期间从无指定单杯入口重开保留当前聚焦上下文；
   - 接入有界 `UIApplication.shared.beginBackgroundTask("OpenHOYI.AiActiveTurn")` 应对短时切后台/锁屏。
3. **无底录像全链路横竖屏修复**：
   - 录制端用 iOS 17+ `AVCaptureDevice.RotationCoordinator` 同步取景预览与录制输出方向，录制期间冻结像素尺寸防 `AVAssetWriter` 崩溃，顺带修齐二维码扫描预览方向；
   - `ShotMediaRecord` 增补向后兼容 `displayRotationDegrees`（`0/90/180/270`），历史回放按真实显示宽高比自适应高度并提供一键 90° 旋转，同步联动 AI 3×3 关键帧拼图与相册无损导出。

## Non-Goals / Out-of-Scope
- 不引入 iOS Background Modes（如音频/位置/静默推送伪保活）或新增 Extension Target，保持单 Target 零多余权限。
- 不改变 BLE 控制门禁、AI 只读零控机零直写边界，不放宽写提案的单杯锁定与人工确认机制。
- 不对历史 `.mp4` 原文件做破坏性原地重编码，旋转状态以 sidecar 元数据无损持久化。
