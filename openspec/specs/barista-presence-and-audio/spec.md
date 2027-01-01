# barista-presence-and-audio Specification

## Purpose
定义 v0.11.0 吧台活体中控本机偏好存储隔离、三温区自学习锅炉预热 ETA 与前台轻音/后台本地通知、三档纯内存 PCM 声学与触觉萃取雷达、以及 5×7 点阵 OLED 护眼暗屏与选项 2A 放杯分层唤醒规范。

## Requirements

### Requirement: Device-Local Barista Presence Preferences and Sandbox Isolation
`HoyiData` 的 `BaristaPresencePreferencesStore` SHALL 将 6 项本机偏好（热透 `0`、提醒 `.chime`、雷达 `.keyEvents`、暗屏 `5` 分、放杯唤醒 `true`、落点 `.home`）与 3 温区斜率存于本机分组 `"barista_presence_v1"` 与 `"preheat_slope_v1"`，严格隔离 `live/` 与 `mock-sandbox/`，非法值安全回退或钳位 `2.0...40.0`。`PreferenceGroup.allCases`（23 组）、`AppBackupSpec.allPreferences` 与 `schemaVersion = 1` 同步契约 MUST 保持零改动。

#### Scenario: Corrupt raw values fall back safely and live/mock sandboxes stay isolated
- **WHEN** 向 `"barista_presence_v1"` 写入越界值（`preheat_soak_minutes = 99`、`bar_standby_dim_after_minutes = 7`）与超界斜率（`0.1`、`NaN`），并分别在 `live` 与 `mock` 沙盒保存不同配置
- **THEN** 读取时静默回退默认值且斜率钳位至 `2.0...40.0`，双沙盒互不串扰，`PreferenceGroup.allCases.count == 23` 且两分组均不在跨端备份白名单内。

### Requirement: Self-Learning Boiler Preheat ETA, Optional Soak, and In-Place Geometry Invariants
`PreheatEtaEstimator` SHALL 仅消费 `0x40` 修正冲煮锅炉温度（加热且待机未休眠未萃取），基于三温区 EMA 斜率（`<55/55..<80/>=80°C`，`alpha=0.25`，`2.0...40.0`）在升温 `>= 15s` 且 `>= +0.80°C` 后输出融合阻尼 ETA，降温时显示降温态，并衔接 20s 稳温与可选冲煮头热透（`0/5/8/10` 分钟，失稳超 10s 暂停，可跳过，不伪装实测温）。原位升级 `BoilerStabilityBadgeView` 与 `PreheatShellStatusCard` MUST 保持 `BoilerTemperatureDialView` `±0.5pt` 锁高及侧栏 `0pt` 单行语义（被动升温维持 `.standby`）。实机冷机斜率收敛标为 `待真机验收`。

#### Scenario: Cold start waits 15 seconds, learns zone slopes, and preserves rail card semantics
- **WHEN** 冷机从 `28°C` 加热至 `93°C`（期间经历降温目标测试、开启 5 分钟热透并在失稳 11 秒后恢复及手动跳过）且处于被动升温态
- **THEN** 前 15 秒输出 `.estimating`，达门槛后输出平滑 ETA 并在 20s 单调段更新对应温区斜率；热透按规则暂停/跳过；`PreheatShellStatusCard` 维持单行 `90pt`/`82pt` 且 `PreheatShellMode` 仍为 `.standby`。

### Requirement: Deduplicated Foreground Chime and Option 1A Background Preheat Notification
单次冷机预热周期（曾低于目标 `>= 5.0°C`）首次抵达 `.ready` 时 SHALL 仅提醒一次，`±1°C` 微调或短暂失稳 MUST 不重复触发。前台活跃时通过后台串行音频队列播轻音（或轻音+语音）且不发横幅；仅当 `scenePhase != .active` 且处于 `live` 真实模式（Mock 沙盒严禁发送）时，通过 `UNUserNotificationCenter` 发送单条固定标识 `"openhoyi.preheat.ready"` 本地通知（零额外 Entitlements）。系统通知权限 MUST 仅在用户显式开启提醒时惰性申请，拒绝时降级为仅前台轻音并展示平静说明。锁屏与手表送达标为 `待真机验收`。

#### Scenario: Foreground chime deduplicates with background notification and cold launch never prompts
- **WHEN** App 冷启动、Mock 模式下完成冷机预热、Live 模式下做 `±1°C` 微调，或用户在后台等待冷机首次抵达 `.ready`
- **THEN** 冷启动零权限弹窗；Mock 与 `±1°C` 微调均零通知；Live 后台首次就绪仅发送 1 条 `"openhoyi.preheat.ready"` 通知，切回前台不再重复播音。

### Requirement: Three-Mode Pure-Memory PCM Acoustic and Haptic Espresso Radar
`BrewAcousticRadarEngine` 与 `BrewAcousticSynthPlayer` SHALL 覆盖单曲线、高级热切与物理拨杆萃取（自动跳过 `CurveSequence`），支持 `keyEvents`（默认）/`full`/`off` 三档，并采用 `< 150 KB` 纯内存 WAV 在独立后台串行队列以 `.ambient + .mixWithOthers` 播放，绝不阻塞 `@MainActor` 与急停按钮。`keyEvents` 播报首滴、热切切段、最后 `3/2/1g` 倒数与自然完成（启用鼓励人声时自动让渡）；`full` 额外支持 Ghost 偏离与独立线性阻力 `R = P / Q_in` 骤降提醒（热切或降压后 `2.5s` 抑制，共享 `5s` 冷却上限 `2` 次）。萃取页顶栏提供 `48×48pt` 三态胶囊。真机混音与触感标为 `待真机验收`。

#### Scenario: 9-to-6 bar hot-switch suppresses channeling while steady-pressure drop alerts
- **WHEN** `full` 模式下高级曲线执行 `9 → 6 bar` 热切导致 `R = P / Q_in` 瞬降 `> 40%`，随后在稳压阶段过 `2.5s` 后再次发生 `> 40%` 阻力骤降，且另有手冲序列运行
- **THEN** 热切后 `2.5s` 内仅发 `.stageSwitch` 不误报通道；稳压骤降触发 `.channelingWarning` 并进入 `5s` 冷却；手冲序列全程零提示音。

### Requirement: 5x7 LED Dot-Matrix OLED Dim Standby, Safe Brightness Restore, and Option 2A Cup Wake
`BarStandbyDashboardView` SHALL 支持闲置自动（`0/3/5/10/15` 分钟，默认 `5` 分钟）或手动进入纯黑 `#000000` 5×7 无底点点阵暗屏（`showOffDots: false`，60s `±4pt` 防烧屏微移，适配 iPad 与 iPhone 18 Pro Max 安全区且分区包裹 `.hoyiTypeBoundary()`）。`ScreenBrightnessController` MUST 首次捕获 `savedBrightness` 并仅在高于 `0.12` 时降暗，且任何退出/告警/退后台/`onDisappear` 均无条件归还。选项 2A 分层唤醒 MUST 使暗屏点屏或主机唤醒先回明亮看板，暗屏或明亮看板下稳定放杯（`+10g` 连续 `>= 2` 帧 `>= 300ms` 且帧差 `<= 5g`，过滤单帧尖峰/桌震/拿杯）退看板进入首页或萃取页，`BarStandbyPolicy.mustDismiss` 0ms 强退。真机亮度恢复与实秤抗桌震标为 `待真机验收`。

#### Scenario: Two-tier wake, vibration rejection, brightness restoration, and safety override
- **WHEN** 屏幕由 `0.65` 降暗至 `0.12` 后分别发生单帧 `+15g` 桌震、轻点屏幕、退后台、稳定放杯 `+140g` 或 `0xBFFF` 阻断告警
- **THEN** 桌震保持暗屏；点屏恢复 `0.65` 并回明亮看板；放杯恢复 `0.65` 并按配置退看板进备萃；退后台与 `0xBFFF` 告警 0ms 恢复 `0.65` 并立即强制解除暗屏/看板。
