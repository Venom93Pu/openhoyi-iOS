# Proposal: 方案 B — 48×48 紧凑 ROI、点选记忆粉碗液柱区、物理因果窗与仅克重秤迷你出液曲线

## Why
用户在真实 iPad / iPhone 上使用 `v0.14.4` 对吧台远距机位录像（DiFluid 仅克重蓝牙秤 + 不锈钢机身人物反光 + 仅占画面约 1% 的窄液柱）执行「智能对齐」时，`shot_video.auto_align` 日志显示震动误报已消除（`shake = 0.021`），但仍偏移了约 3.5 秒（`deltaMs = -3550`、`总偏移 = -3.1s`，`ncc = 0.429`、`edgeNcc = 0.140`），且「同屏校准」迷你曲线在仅克重秤上回退绘制了预浸泡泵进水流速。根因包括：
1. `32×32` + `Top-48`（5.3% 画面）与开场 `0–1s` 基线对远距 1% 窄液柱过大，被金属机身人物反光与开场点按动作抢占；
2. 已标定片段开放 `±5.0s` 无因果边界搜索，允许负向大偏移裁掉嘈杂开场 0–3s 制造低边缘伪峰（`edgeNcc = 0.140`）；
3. 缺少「点一下画面里的粉碗/液柱位置并按机位自动记忆」的交互式聚焦能力；
4. `ShotVideoSyncMiniCurveView` 未对仅报克重的蓝牙秤按净液重求导绘制出液流速。

## What Changes
- **48×48 自动模式 + 轻点粉碗/液柱锁定并记忆 ROI**：
  - `ShotVideoActivityExtractor` 默认升级为 `48×48`（`2×2` 抗混叠均值），并支持针对用户点选的显示坐标系 ROI（严格经 `preferredTransform` + `displayRotationDegrees` 逆变换映射回 `CVPixelBuffer` 原始像素，兼容横竖屏、旋转与黑边）执行单遍 `16×16` 局部高精提取 + `24×24` 全帧外部背景去闪烁与防抖参考；
  - `ShotVideoActivityGridReducer` 默认 `Top-16`（约 0.75% 画面）、长片段采用 `1.0s–2.2s` 延迟静默基线并压制开场已抖动背景；
  - `ShotCaptureCoordinator` 在本机非备份 `shot_camera_v1` 中按镜头来源（`sourceKind`）持久化记忆点选的 `ShotVideoStreamRoi`；智能对齐优先尝试记忆 ROI，若机位移动未达标自动回退全帧自动模式。
- **物理因果窗 + 强边缘相关门禁 + 全量诊断字段**：
  - `ShotVideoAutoAligner` 对已硬件标定片段收紧至 `±2.0s` 搜索与 `effectiveOffsetMs ∈ [-1.0s, +3.5s]` 因果边界，`.high` 要求 `edgeCorrelation >= 0.30`、`.medium` 要求 `edgeCorrelation >= 0.22`，彻底杜绝低边缘伪峰乱跳；诊断事件补充 `baseOff`、`cal`、`envNcc`、`roi`。
- **同屏校准交互与仅克重秤出液曲线修复**：
  - `ShotVideoAlignmentSheetView` 在视频覆盖栏新增零额外高度开销的「框选液柱 / 已锁液柱」与清除按钮，支持轻点画面直接放置/移动暖金虚线液柱框；
  - `ShotVideoAlignmentAnchors.outflowSeries(points:)` 为 DiFluid 等仅报克重蓝牙秤按净液重求导生成出液流速曲线，让迷你曲线绿线从「首滴」起跳、至「停泵」回落。

## Non-Goals / Out-of-Scope
- 不引入云端视觉、第三方 CV 库或修改 23 组同步 `PreferenceGroup` 与持久化备份 Schema。
