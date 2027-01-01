# barista-presence-and-audio Specification

## MODIFIED Requirements

### Requirement: Three-Mode Pure-Memory PCM Acoustic and Haptic Espresso Radar
`BrewAcousticRadarEngine` 与 `BrewAcousticSynthPlayer` SHALL 覆盖单曲线、高级热切与拨杆萃取（跳过 `CurveSequence`），支持 `keyEvents`/`full`/`off` 三档；纯内存 WAV（`<= 256 KB`，`35 ms` DAC 前导、`>= 15 ms` 淡入淡出、`0.56–0.68` 振幅）MUST 经后台串行队列与 `HoyiAudioSessionCoordinator` 以 `.playback + [.mixWithOthers]` 播放，绝不阻塞主线程与急停，并提供「首滴 → 换段 → 收尾」试听。`keyEvents` 播首滴、换段、最后 `3/2/1g` 与完成（鼓励人声开时让渡）；`full` 增 Ghost 与 `R = P / Q_in` 骤降提醒（切段/降压后 `2.5s` 抑制，`5s` 冷却限 `2` 次）。真机混音标 `待真机验收`。

#### Scenario: 9-to-6 bar hot-switch suppresses channeling while steady-pressure drop alerts
- **WHEN** `full` 模式下高级曲线执行 `9 → 6 bar` 热切导致 `R = P / Q_in` 瞬降 `> 40%`，随后在稳压阶段过 `2.5s` 后再次发生 `> 40%` 阻力骤降，且另有手冲序列运行
- **THEN** 热切后 `2.5s` 内仅发 `.stageSwitch` 不误报通道；稳压骤降触发 `.channelingWarning` 并进入 `5s` 冷却；手冲序列全程零提示音。

#### Scenario: Synthesized cues carry 35 ms DAC lead-in, audible amplitude, and radar preview sequence
- **WHEN** `BrewAcousticWaveBank` 合成全套 9 组提示音并触发 `previewAcousticRadar()`
- **THEN** 每段 WAV 头部 SHALL 包含 `35 ms` 静音前导且峰值不削波（`<= 0.90`），总内存 `<= 256 KB`，试听依次在后台串行队列通过 `.playback + [.mixWithOthers]` 播放 `[.firstDrop, .stageSwitch, .shotComplete]` 且不阻塞主线程。

## ADDED Requirements

### Requirement: Unified Reference-Counted Audio Session Coordinator, Interactive Previews, and Zero-Volume Hint
`HoyiAudioSessionPolicy`、`HoyiAudioSessionLeaseCounter` 与 `HoyiAudioSessionCoordinator` SHALL 统一管理 `AVAudioSession` 引用计数租约（零新增权限）：`BrewAcousticSynthPlayer`（含约 `420 ms` 双音风铃与听音辨萃）MUST 用 `.playback + [.mixWithOthers]`，`BrewFeedbackAudioPlayer` MUST 用 `.playback + [.mixWithOthers, .duckOthers]`，严禁 `.ambient + .duckOthers` 或静音键失效，仅末租约释放时停用会话并通知恢复。两播放器 MUST 暴露 `@Observable` 播放态、跨路试听互斥与再点即停；媒体音量 `< 3%`（`< 0.03`）时原位展示温和提示。真机静音键发声与混音标 `待真机验收`。

#### Scenario: Legal playback session policy eliminates OSStatus -50 and preserves overlapping leases
- **GIVEN** `HoyiAudioSessionPolicy` 校验 `.acousticCueMix` 与 `.encouragementDuck` 角色，且 `HoyiAudioSessionLeaseCounter` 存在两路重叠租约
- **WHEN** 鼓励播放器与合成器依次申请并交错释放租约
- **THEN** 两角色均 MUST 映射为 `.playback`（禁止 `.ambient`），仅 `.encouragementDuck` 附带 `.duckOthers`；首路释放时绝不提前调用 `setActive(false)`，仅在最后一路释放后停用会话并附带 `.notifyOthersOnDeactivation`。

#### Scenario: Preview buttons provide observable playback state, mutual exclusion, and zero-volume hint
- **GIVEN** 用户位于「设置 → 吧台与音效」，分别触发预热提醒、听音辨萃与鼓励音效试听，且系统媒体音量低于 `3%`
- **WHEN** 连续切换不同试听按钮或再次点击正在播放的试听按钮
- **THEN** 启动新一路试听 SHALL 自动停止另一路并实时刷新 `@Observable` 按钮为「正在试听…（点击停止）」，再点立即停止；硬件媒体音量 `< 0.03` 时 SHALL 在原位显示调高系统媒体音量的温和提示，不弹窗阻断。
