## MODIFIED Requirements

### Requirement: On-Device Visual Smart Auto-Alignment & Semantic Anchor Sync
`ShotVideoAutoAligner` 与 `ShotVideoActivityExtractor` SHALL 支持 48×48 自动模式（2×2 抗混叠、延迟 1.0–2.2s 基线与紧凑 Top-16 ROI）及用户轻点粉碗/液柱锁定的局部 16×16 高精 ROI（经 `preferredTransform` 与 `displayRotationDegrees` 精确逆映射并在 `shot_camera_v1` 按来源记忆，未命中时自动回退全帧模式）；已硬件标定片段 MUST 受物理因果搜索窗（`±2.0s` 且 `effectiveOffsetMs ∈ [-1.0s, +3.5s]`）与启停导数相关底线约束（`edgeCorrelation < 0.22` 必返 `low` 拒改），并记录含 `baseOff`/`cal`/`envNcc`/`edgeNcc`/`roi` 的零 PII `shot_video.auto_align` 事件；同屏校准 SHALL 支持点选液柱框且对仅克重蓝牙秤按净液重求导绘制出液曲线，`ShotVideoAlignmentAnchors` SHALL 支持首滴/停泵精确反算偏移并兼容持久化。

#### Scenario: Visual auto-aligner recovers sub-second offset accurately and rejects camera shake honestly
- **GIVEN** 一组带蓝牙秤流速遥测或无秤压力×流量遥测的 28 秒萃取曲线，以及真实偏移 `+650ms` / `-450ms` 的有效液柱视觉活动序列、外框等于中心运动的剧烈晃动序列与静态全黑序列
- **WHEN** 调用 `ShotVideoAutoAligner.estimateAlignment`
- **THEN** 有效序列 MUST 在 `±100ms` 误差内恢复偏移并输出对应置信度；剧烈晃动与静态遮挡序列 MUST 诚实返回 `low` 或 `insufficientSignal` 且 `suggestedDeltaMs == 0`

#### Scenario: Self-locking ROI and vibration-floor subtraction align off-center rotated steady-plateau shots
- **GIVEN** 一组低分辨率视频网格序列，其中偏心窄液柱持续 20 秒平稳出液平台，同时叠加全局自动曝光/闪烁漂移、均匀震动泵微震底噪与 1 秒短时阴影干扰，且真实时间偏移为 `+650ms`
- **WHEN** 经 `ShotVideoActivityGridReducer.reduce` 与 `ShotVideoAutoAligner.estimateAlignment` 计算对齐结果
- **THEN** 算法 MUST 自动锁定偏心液柱区、扣除全局曝光与震动底噪并融合启停导数 NCC，在 `±100ms` 内恢复 `+650ms` 偏移且输出 `high` 置信度与正 `edgeCorrelation`

#### Scenario: Pinned stream ROI coordinate mapping, causality bounds, edge gate, and weight-only scale outflow mini curve work end-to-end
- **GIVEN** 用户在旋转 90° 且带黑边的播放视口中点选粉碗液柱并启用局部 `16×16` 裁剪 + 外部背景参考，另有一组仅靠大负偏移裁掉开场帧得到 `edgeNcc < 0.22` 的低边缘伪峰以及一组 DiFluid 仅克重蓝牙秤采样序列
- **WHEN** 执行坐标逆映射、已标定因果窗对齐计算与 `ShotVideoAlignmentAnchors.outflowSeries` 求导
- **THEN** 显示坐标系与原始像素坐标系往返映射 MUST 精确匹配 0°/90°/180°/270° 旋转与黑边；点选局部 ROI MUST 在强外部人物反光干扰下于 `±100ms` 内恢复真实偏移；低边缘伪峰 MUST 返回 `low` 且 `suggestedDeltaMs == 0`；`outflowSeries` MUST 对仅克重秤返回首滴前近零、首滴后上升的杯内出液流速

#### Scenario: Semantic anchor alignment snaps current video frame to telemetry first-drip or pump-stop exactly
- **GIVEN** 某杯历史记录检测到 `firstDripMs = 6400`、`pumpStopMs = 27600`，录像硬件 `videoStartOffsetMs = 400`，用户将视频停在首滴出现的 `6500ms` 画面
- **WHEN** 通过 `ShotVideoAlignmentAnchors.manualAdjustMs` 对齐到曲线首滴
- **THEN** 计算得到的 `manualOffsetAdjustMs` MUST 等于 `-500`，使对齐后 `effectiveVideoStartOffsetMs + 6500 == 6400` 且原子保存后自动清理旧关键帧缓存
