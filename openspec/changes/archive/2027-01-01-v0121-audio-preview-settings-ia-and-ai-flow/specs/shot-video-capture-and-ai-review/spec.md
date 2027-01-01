# shot-video-capture-and-ai-review Specification

## MODIFIED Requirements

### Requirement: Telemetry-Aligned Keyframe Contact Sheet and HOYI.AI Visual Deep Review
`ShotVideoKeyframePlanner` SHALL 在 `.calibrated` 按物理锚点抽最多 9 帧及 `0–2` 张特写（越界严格跳过不 `clamp`）；`.uncalibrated` MUST 仅均匀压印 `V+XX.Xs`、零遥测/`[!]` 且 `detailFrames = []`。`ShotVideoContactSheetRenderer` MUST 输出去 EXIF `<=1 MiB` JPEG。设置页 `HOYI.AI 顾问` SHALL 统一提供视觉徽章、外露自动点评总开关（`settings_ai_auto_review_toggle`）、Grant v2 视觉子开关及唯一深度附带开关；历史与出杯弹层共用 `history_ai_deep_analysis_button`（动态区分画面/仅曲线）与动态来源胶囊，出杯示录像交接提示，手写条更名「个人冲后速记 / Quick Tasting Note」。

#### Scenario: Calibrated planner skips out-of-range anchors without clamping
- **GIVEN** 一杯 30 秒已校准录像延迟 10 秒开始且仅录 12 秒（覆盖萃取 10s..22s），而 `firstDripSeconds = 5.0`、`peakChannelSpikeSeconds = 25.0` 均落于录制窗口之外
- **WHEN** `ShotVideoKeyframePlanner.plan` 生成关键帧计划
- **THEN** 计划 MUST 跳过 `firstDrip` 与 `channelSpike` 锚点且 `detailFrames` 为空，所有帧的 `videoTimeMs` 严格落于 `[0, 12000]` 并在有效重叠窗均匀补齐，绝不截首尾帧贴错时间戳

#### Scenario: Uncalibrated clip degrades honestly and renderer strips EXIF within 1 MiB
- **GIVEN** 一段标记为 `.uncalibrated` 的合成 MP4 录像
- **WHEN** `ShotVideoKeyframePlanner` 与 `ShotVideoContactSheetRenderer` 规划并渲染拼图
- **THEN** 所有网格仅带 `V+XX.Xs` 水印、`timelineCalibrated == false` 且无通道特写；输出 JPEG MUST 无 EXIF/GPS/XMP 且字节数 `<= 1 MiB`

#### Scenario: HOYI.AI deep review auto-stages contact sheet and degrades on text-only models
- **GIVEN** 某杯历史记录存在就绪录像且默认开启深度复盘自动附带无底关键帧
- **WHEN** 用户点击历史详情页或出杯完成弹层的唯一主按钮 `history_ai_deep_analysis_button`
- **THEN** 视觉模型下按钮 SHALL 显示「含无底画面」并自动将 3×3 拼图（及已校准特写，总附件 `<= 3`）预置到输入框供确认或移除；纯文本模型 MUST 显示「仅曲线」、不附图片并提示纯遥测分析

#### Scenario: Unified HOYI.AI settings cockpit manages auto-review parent/child toggles and single video attach switch
- **GIVEN** 用户打开「设置 → HOYI.AI 顾问」查看模型与自动点评设置
- **WHEN** 用户切换 `settings_ai_auto_review_toggle`、点击 `ai_visual_auto_review_toggle` 或调整 `ai_deep_review_auto_attach_video_toggle`
- **THEN** 界面 SHALL 显示「支持看图 / 仅文本」徽章并直接控制自动三行点评；开启视觉自动点评仍 MUST 弹出 `ai_visual_auto_review_confirm_dialog` 并保留切换服务商/地址/密钥归零与撤销红警；深度复盘附带开关仅保留此处且提供「去配置镜头 →」直达设备中心 `.camera`

#### Scenario: Dynamic source pill, completion video handoff hint, and renamed tasting note stay consistent
- **GIVEN** 萃取完成弹层、历史详情 AI 卡片与萃取页个人打星条处于不同录像/模型状态
- **WHEN** 检查来源胶囊、出杯弹层交接提示与个人打星条文案
- **THEN** 来源胶囊 SHALL 动态呈现「曲线 + 无底画面」或「仅曲线」；出杯弹层有录像时展示清晰交接提示；个人打星条 SHALL 展示「个人冲后速记 / 保存速记」（`Quick Tasting Note / Save Note`）

### Requirement: History Bidirectional Curve-Video Playback and Universal Responsive UI
历史详情页 `ShotVideoPlaybackPanelView` SHALL 通过 `LiveExtractionCanvasChart` 与 UIKit `HorizontalChartScrubOverlay`（禁用 SwiftUI `DragGesture`）实现曲线↔视频双向同步（`0.5×`/`1×`、`±0.5s` 微调、30 天收藏说明、导出、删视频与断线补拉），并移除重复按钮 `history_video_ai_review_button`（统一收口至 `history_ai_deep_analysis_button`）。设备中心 `.camera` MUST 移除 `shot_camera_auto_attach_ai_toggle` 改为指向「设置 → HOYI.AI 顾问」的引导；伴侣页与萃取构图零遮挡急停与左 40% 顶栏。UI MUST 适配 iPad 11" 与 iPhone 18 Pro Max、`>=48×48pt`、`.hoyiTypeBoundary()` 过 `arm64` 栈审，实机硬件标 `待真机验收`。

#### Scenario: History detail synchronizes chart scrubbing and video playback bidirectionally
- **GIVEN** 在 iPad 11" 横屏或 iPhone 18 Pro Max 竖/横屏打开含就绪录像的历史详情页
- **WHEN** 用户通过 `HorizontalChartScrubOverlay` 横滑曲线、切换 `0.5×` 慢放或点击 `±0.5s` 偏移微调并保存
- **THEN** 横滑 SHALL 节流定位视频对应帧，视频播放 SHALL 同步推动曲线竖向游标，偏移微调 SHALL 原子落盘并刷新关键帧缓存，视频卡片内 MUST 无重复 AI 按钮且页面纵滑手势不被拦截

#### Scenario: Universal layout, touch targets, stack depth, and verification boundaries hold in Mock UI tests
- **GIVEN** 在 iPad 与 iPhone 双模拟器运行 `M8ShotVideoCaptureUITests` 及工程发布审计
- **WHEN** 遍历设备中心 `.camera`、全屏伴侣页、萃取构图浮层、历史播放器与统一 AI 复盘入口
- **THEN** `.camera` MUST 不再显示重复开关 `shot_camera_auto_attach_ai_toggle` 而展示指向「设置 → HOYI.AI 顾问」的引导；全部按钮满足 `>= 48×48pt`、灵动岛/安全区与急停按钮零遮挡、Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）与 `audit_public_safety.py` 0 违规，真实相机/USB-C UVC/开源硬件明确标注为待真机验收
