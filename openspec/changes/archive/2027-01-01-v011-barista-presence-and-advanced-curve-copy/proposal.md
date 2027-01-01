# Change: v0.11.0 吧台活体中控（Barista Presence & Audio Suite）与高级曲线编辑器措辞升级

## Why
完成 `v0.10.0` 1–20 段高级曲线与首页豆单后，日常吧台操作仍存在四处体验断点：冷机预热缺少可预期的到温倒计时与锁屏/后台提醒；拉萃时盯紧图表会分散对无底手柄液柱与通道的观察；iPad 长期亮屏摆台存在夜间刺眼与 OLED 烧屏顾虑且缺乏放杯即醒的备萃衔接；高级曲线编辑器仍残留“停止累计液重”“安全护栏”“控制方式”等工程腔措辞，且缺少编辑器内一键套用 4 套内置高级模板的入口。本期在零破坏既有协议、安全门禁与布局几何的前提下集中补齐上述能力。

## What Changes
- **模块 A（自学习预热就绪倒计时与后台提醒）**：新增 `PreheatEtaEstimator`（三温区 EMA 斜率学习、15 秒防抖起算、降温分支、可选冲煮头热透计时）、原位升级 `BoilerStabilityBadgeView` + Popover、同步 `PreheatShellStatusCard` 单行 `0pt` 状态，以及选项 1A 前台轻音 + 后台/锁屏 `UNUserNotificationCenter` 本地通知（去重且惰性申请权限）。
- **模块 B（听音辨萃声学/触觉雷达）**：新增 `BrewAcousticRadarEngine` 与纯内存 WAV PCM `BrewAcousticSynthPlayer`（独立后台串行音频队列、`.ambient + .mixWithOthers`、三档模式默认 `keyEvents`、支持单曲线/高级热切/物理拨杆、排除手冲序列、含线性阻力 `R = P / Q_in` 通道提醒与热切后 2.5s 抑制）及萃取页顶栏 `48×48pt` 三态切换胶囊。
- **模块 C（5×7 点阵 OLED 护眼暗屏与分层唤醒）**：基于 `BarStandbyDashboardView` 新增 `BarStandbyDimPolicy`、`BarStandbyDimOverlayView`、`ScreenBrightnessController` 与 `CupWakeDetector`，支持纯黑无底点 5×7 点阵、60s `±4pt` 防烧屏微移、安全亮度捕恢复与选项 2A 分层唤醒（点屏/主机唤醒回明亮看板，蓝牙秤放杯直接退看板进入备萃，`BarStandbyPolicy.mustDismiss` 0ms 强退）。
- **模块 D（高级曲线编辑器措辞与清晰度升级）**：新增 `AdvancedCurveEditorCopyPolicy`，对齐上游中英自然措辞、`传统 | 高级` 顶栏胶囊、`套用模板 ▾` 与 `仅 App ⓘ` 胶囊、2×2 概要格、单段动作实时释义、末段/非末段分层切段提示、单行折叠「安全兜底」（非零末段补偿自动展开）及常规编辑「保存并使用 →」双按钮，同时明确不引入大号点阵目标数值。
- **本机偏好存储隔离**：在 `HoyiData` 新增 `BaristaPresencePreferencesStore`（`"barista_presence_v1"`、`"preheat_slope_v1"`），按 `live/` 与 `mock-sandbox/` 严格隔离，完全不改动 23 组跨端 `PreferenceGroup` 与 `schemaVersion = 1` 同步契约。

## Non-Goals / Out-of-Scope
- **零第三方埋点与零实体打印**：严禁引入任何统计/RUM/TDEM SDK，严禁引入热敏小票或标签打印。
- **单 Target 自签与零额外 Entitlements**：维持 `TARGETED_DEVICE_FAMILY = "1,2"` 单 App Target，不新增 App Extension、Widget、Live Activity、Push 或 CloudKit。
- **零协议与安全降级**：不改动咖啡机 BLE 协议帧、固件 `1.1.3`–`1.1.6` 控机白名单、`0xBFFF` 阻断掩码、`Unknown` 禁重试、`F_FULLFSYNC` 持久化屏障与 `0x08` 拨杆高级曲线拦截。
- **范围与诚实边界**：不实现第二至第四期规划（拨杆克隆、盲测、P-Q 相平面、养豆图谱、咖啡因账本、扫码点单、视频 HUD）；不将锅炉温度伪装为冲煮头实测温度；不在高级曲线编辑器引入大号点阵目标读数；实机冷机斜率、CoreAudio 混音/Taptic/锁屏通知、真机亮度恢复与真秤抗桌震标为 `待真机验收`。

## Impact
- 影响模块：`HoyiData`、`HoyiPresentation`、`HoyiApp` 与对应单测/双模拟器 UI 测试（零改动 `HoyiProtocol`、`HoyiSession`、`HoyiBluetooth`、`HoyiAI`、`HoyiNetwork` 与 `PreferenceGroup` 23 组同步契约）。
- 严格维持 `BoilerTemperatureDialView` `±0.5pt` 锁高、`PreheatShellStatusCard` `0pt` 几何不变式、`>= 48×48pt` 触控热区、Release `arm64` 栈深门禁（`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000`）与零敏感信息安全审计。
