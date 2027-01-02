## MODIFIED Requirements

### Requirement: On-Device Visual Smart Auto-Alignment & Semantic Anchor Sync
`ShotVideoAutoAligner` 与 `ShotVideoActivityExtractor` SHALL 以 4×4 抗混叠降采样提取低分辨率网格，扣除每帧全局自动曝光与白平衡漂移，按全片持续显著度自锁定液柱像素区（兼容横竖屏、偏心机位与旋转录像），扣除背景安静区微震底噪后，融合活动包络与启停跃变导数互相关（NCC）计算偏移与诚实置信度，并记录零 PII 的 `shot_video.auto_align` 诊断事件；对真正全画面无局部对比的剧烈晃动、静态遮挡或过短录像 MUST 诚实拒改；新录片段仅在未手动调整、高置信度且偏移落于安全窗内时自动应用；`ShotVideoAlignmentAnchors` SHALL 支持按首滴/停泵精确反算偏移并兼容持久化。

#### Scenario: Visual auto-aligner recovers sub-second offset accurately and rejects camera shake honestly
- **GIVEN** 一组带蓝牙秤流速遥测或无秤压力×流量遥测的 28 秒萃取曲线，以及真实偏移 `+650ms` / `-450ms` 的有效液柱视觉活动序列、外框等于中心运动的剧烈晃动序列与静态全黑序列
- **WHEN** 调用 `ShotVideoAutoAligner.estimateAlignment`
- **THEN** 有效序列 MUST 在 `±100ms` 误差内恢复偏移并输出对应置信度；剧烈晃动与静态遮挡序列 MUST 诚实返回 `low` 或 `insufficientSignal` 且 `suggestedDeltaMs == 0`

#### Scenario: Self-locking ROI and vibration-floor subtraction align off-center rotated steady-plateau shots
- **GIVEN** 一组 32×32 低分辨率视频网格序列，其中偏心窄液柱仅占约 5% 画面且持续 20 秒平稳出液平台，同时叠加全局自动曝光/闪烁漂移、均匀震动泵微震底噪与 1 秒短时阴影干扰，且真实时间偏移为 `+650ms`
- **WHEN** 经 `ShotVideoActivityGridReducer.reduce` 与 `ShotVideoAutoAligner.estimateAlignment` 计算对齐结果
- **THEN** 算法 MUST 自动锁定偏心液柱区、扣除全局曝光与震动底噪并融合启停导数 NCC，在 `±100ms` 内恢复 `+650ms` 偏移且输出 `high` 置信度与正 `edgeCorrelation`

#### Scenario: Semantic anchor alignment snaps current video frame to telemetry first-drip or pump-stop exactly
- **GIVEN** 某杯历史记录检测到 `firstDripMs = 6400`、`pumpStopMs = 27600`，录像硬件 `videoStartOffsetMs = 400`，用户将视频停在首滴出现的 `6500ms` 画面
- **WHEN** 通过 `ShotVideoAlignmentAnchors.manualAdjustMs` 对齐到曲线首滴
- **THEN** 计算得到的 `manualOffsetAdjustMs` MUST 等于 `-500`，使对齐后 `effectiveVideoStartOffsetMs + 6500 == 6400` 且原子保存后自动清理旧关键帧缓存
