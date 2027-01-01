# Change Proposal: v0.12.1 音频试听根因修复、设置页 5 分组重构与 AI 复盘全流程收口

## Why

v0.12.0 上线后日常使用暴露出三类直接体验断点：其一，旧版鼓励音效误用 Apple 禁止的 `.ambient + .duckOthers` 抛出 `OSStatus -50` 并被静默吞掉，且两套播放器均用 `.ambient` 在静音键开启时完全无声、预热风铃仅 260ms 低振幅无 DAC 前导，按钮亦无播放态与零音量提示；其二，设置页累计 17 张平铺卡片导致 iPad/iPhone 查找成本过高；其三，AI 自动点评总开关藏在二级弹窗，无底视频附带开关在设备中心与设置页重复，历史详情页同屏出现两个 AI 复盘主按钮且来源胶囊写死「仅曲线数据」，个人打星条「冲后快评」与 AI 自动点评重名混淆。本期一次性完成底层音频根治、设置页 5 分组重构与 AI 复盘单轨收口。

## What Changes

- **统一音频会话与试听修复（`HoyiPresentation` / `HoyiApp/Media`）**：
  - 新增纯 Swift 音频策略与引用计数租约 `AudioSessionPolicy.swift`，以及共享 `HoyiAudioSessionCoordinator` 统一管理 `AVAudioSession.sharedInstance()`；两套播放器全面升级为合法 `.playback` + `[.mixWithOthers]`（预热风铃、听音辨萃、放杯）与 `.playback` + `[.mixWithOthers, .duckOthers]`（鼓励语音），静音键下仍可清晰发声且不中断背景音乐，零新增权限。
  - `BrewAcousticWaveBank` 补充 `35 ms` DAC 唤醒前导、清晰无削波振幅（`0.56–0.68`）与约 `420 ms` 温润双音预热风铃；新增「试听萃取轻音（首滴 → 换段 → 收尾）」；两套播放器升级 `@Observable` 实时播放态、跨路试听互斥，并在系统媒体音量 `< 3%` 时展示原位提示。
- **设置页 5 分组信息架构重构（`HoyiApp/Devices`）**：
  - 对齐「设备中心」骨架，将 17 张平铺设置收敛为 5 个语义分组：`外观与显示`、`吧台与音效`、`HOYI.AI 顾问`、`同步与备份`、`系统与诊断`。
  - iPad 横屏/宽屏（`decision.twoPaneAllowed == true`）采用固定 `268pt` 左侧分组边栏 + 右侧当前组详情；iPhone 竖屏及窄分屏采用分组目录 + `NavigationStack` 二级页，所有分区严格保持 `.hoyiTypeBoundary()` 浅类型树与 `>= 48×48pt` 触控热区。
- **AI 复盘与无底视频全流程收口及文案净化（`HoyiApp/AI` / `Camera` / `History` / `Extraction`）**：
  - 「设置 → HOYI.AI 顾问」三段式收口：模型能力徽章（`支持看图` / `仅文本`）、直接外露自动三行点评总开关（`settings_ai_auto_review_toggle`）及下方视觉子开关（保留 Keychain Grant v2 隐私确认与撤销红警）、全 App 唯一的深度复盘无底关键帧开关及「去配置镜头 →」直达设备中心 `.camera`。
  - 移除「设备中心 → 镜头」重复 AI 开关（改 Calm 引导文案），移除历史视频卡片重复按钮 `history_video_ai_review_button`，统一收口至唯一主按钮 `history_ai_deep_analysis_button`（按有录像+视觉/纯文本/无录像动态展示标签）与动态来源胶囊（`曲线 + 无底画面` / `仅曲线`）；出杯完成弹层补齐录像交接提示；手写打星条由「冲后快评 / 保存快评」更名为「个人冲后速记 / 保存速记」。

## Non-Goals / Out-of-Scope

- 不改动任何咖啡机/电子秤 BLE 协议、固件 `1.1.3`–`1.1.6` 控机白名单、`0xBFFF` 告警阻断掩码、`Unknown` 禁重试与 `F_FULLFSYNC` 持久化屏障。
- 不修改 23 组跨端 `PreferenceGroup`、`AppBackupSpec`、`schemaVersion = 1` 同步契约或 `ai_automatic_shot_review_attempts_v1.json` 账本 Schema。
- 不引入第三方统计/RUM、实体打印、额外 App Target/Extension、付费 Apple Entitlements 或麦克风录音权限。
- 不改变既有无底录拍协议（`OpenHOYI Shot Camera v1`）或视频存储淘汰策略；真机静音键播音/混音、蓝牙扬声器 DAC 与真机镜头硬件标注为「待真机验收」。

## Capabilities

### New Capabilities
- `settings-grouped-navigation`: 设置页 5 分组信息架构与 Universal 双端自适应导航（iPad `268pt` 边栏 + 详情双栏 / iPhone 竖屏分组目录 + `NavigationStack` 二级页），保留全量既有设置项、浅类型树与触控/安全区红线。

### Modified Capabilities
- `barista-presence-and-audio`: 两套播放器接入共享引用计数 `HoyiAudioSessionCoordinator`，统一合法 `.playback` 混音/闪避策略，补齐 35ms DAC 前导与清晰振幅、听音辨萃试听、`@Observable` 播放态与 `< 3%` 零音量提示。
- `shot-video-capture-and-ai-review`: 收口设置页 HOYI.AI 驾驶舱（外露自动点评总开关与唯一视频附带开关，移除镜头页重复开关）、历史详情唯一动态 AI 复盘按钮与动态来源胶囊（移除视频卡片重复按钮）、出杯录像交接提示及个人冲后速记更名。

## Impact

- **受影响目标**：`HoyiPresentation`、`HoyiApp`、`Tests/HoyiPresentationTests`、`UITests/HoyiAppUITests`（零改动 `HoyiProtocol`、`HoyiSession`、`HoyiBluetooth`、`HoyiData`、`HoyiNetwork`、`HoyiAI` 核心协议与存储 Schema）。
- **质量与安全门禁**：维持单 Target 自签（`TARGETED_DEVICE_FAMILY = "1,2"`）、Release `arm64` 栈深审计（`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000`）、`openspec validate --all --strict --no-interactive` 0 报错 0 警告、`python3 scripts/audit_public_safety.py` 0 命中。
- **验证边界**：SwiftPM 单测（含 `AudioSessionPolicyTests`）+ iPad/iPhone 18 Pro Max 双模拟器 Mock UI 测试验证交互与布局；实体机静音键发声、CoreAudio 后台音乐混音/闪避及蓝牙扬声器起音标为 `待真机验收`。
