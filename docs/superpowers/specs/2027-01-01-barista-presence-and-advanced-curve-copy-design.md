# 第一期设计文档：吧台活体中控（Barista Presence & Audio Suite）+ 高级曲线编辑器措辞与清晰度升级

- **日期**：2027-01-01
- **目标版本**：`v0.11.0`（Phase 1）
- **仓库**：`Venom93Pu/openhoyi-iOS`（纯 Swift 6 / SwiftUI，单 Target Universal iPad + iPhone 自签）
- **前置参考**：已确认的交互原型 `phase1-barista-presence-ui-design-v2.html`、上游 `boolean93/openhoyi` `advanced_weight_curves.xml`（中英）及实拍界面措辞

---

## 1. 意图与背景（Intent & Why）

在 `v0.10.0` 完成 1–20 段液重优先高级曲线与豆单研磨推荐后，本阶段聚焦提升每日吧台实操的「仪器生命感」与「参数可读性」：

1. **开机预热不再干等**：现网虽有 `BoilerStabilityTracker` 20 秒温稳提示，但冷机升温阶段缺少预计到温时间与前后台到温提醒；引入按温区自学习的预热倒计时、可选冲煮头热透计时以及前台轻音 + 后台本地通知，在不破坏现有表盘几何的前提下让开机等待可预期、可安心离开吧台（甚至手机锁屏揣兜）。
2. **拉萃时解放双眼盯无底手柄**：提取时眼睛更应关注无底粉碗液柱与通道表现而非死盯图表；通过极简、克制的纯内存 PCM 声学与触觉提示（「听音辨萃」），让用户在首滴、热切切段、异常偏快和最后 3g 倒数时仅凭听觉即可掌握萃取状态。
3. **长期桌面摆台护眼且随手即醒**：iPad 长期放在咖啡机旁容易刺眼或有 OLED 烧屏顾虑；在现有「吧台看板」基础上增加纯黑 5×7 LED 点阵护眼暗屏与防误触的「蓝牙秤放杯唤醒」，做到平时静默省电、点屏回看板、放杯直接进入备萃。
4. **高级曲线编辑器文案降噪提清**：对齐上游经过实机打磨的清晰中文/英文措辞与信息层级，消除偏技术腔表述（如“停止累计液重”“安全护栏”“控制方式”），并补齐编辑器内快捷套用 4 套内置高级模板能力（不搬运上游单段内的大号点阵目标数值，保留紧凑步进直输体验）。

---

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）
- **预热倒计时原位融合**：不改变 `BoilerTemperatureDialView` 固定表盘高度（维持 `±0.5pt` `brew_dial_face` 锁高）与左侧预热导航卡 `0pt` 几何不变式；升级双锅炉正下方既有 `BoilerStabilityBadgeView` 胶囊槽，提供「预热中 → 锅炉稳温中 → 冲煮头热透（可选）→ 已就绪」全链路自然口语显示、前台轻音提醒与后台/锁屏本地通知。
- **听音辨萃安全克制**：支持「仅关键点（默认）/ 完整提示 / 静音」三档，萃取页顶栏 `48×48pt` 一键切换；使用纯内存生成的轻量 PCM 短音，跑在独立后台串口音频队列，`.ambient + .mixWithOthers` 绝不打断音乐播放、绝不阻塞 `@MainActor` 与底部急停按钮。
- **5×7 点阵护眼暗屏与分层唤醒**：基于现有 `BarStandbyDashboardView` 扩展闲置自动暗屏（纯黑 `#000000` + 无熄灭底点 5×7 点阵 + 低亮度 + 60s 像素微移）；点屏/主机唤醒先回明亮态吧台看板，蓝牙秤放杯（暗屏与明亮态看板下均生效、抗桌震防误触）直接退出看板进入备萃页，唤醒/退后台无条件恢复原亮度，且安全告警零延迟强制退暗屏。
- **高级曲线编辑器措辞与模板体验对齐上游**：全面采用清晰自然的中英双语措辞、2×2 顶部概要格、`传统 | 高级` 紧凑切换胶囊、`套用模板 ▾` 快捷弹窗、`仅 App ⓘ` 说明、动作实时解释副文、紧凑范围胶囊、末段/非末段差异化切段文案与单行折叠「安全兜底」（保留既有 `HoyiNumericStepperRow` 与全部 XCUITest 辅助标识）。

### 2.2 非目标（Non-Goals）
- 不在本期开发第二至第四期规划（手工拨杆克隆高级曲线、盲测实验台、P-Q 相平面、养豆图谱、咖啡因账本、局域网客人扫码点单、视频叠 HUD）。
- 不新增 App Extension、Widget、Live Activity 或任何 Apple Entitlements；不引入第三方音频库、统计埋点（RUM）或实体打印。
- 不改变任何咖啡机 BLE 协议帧、固件 `1.1.3`–`1.1.6` 控机白名单、`0xBFFF` 阻断掩码、`Unknown` 零重试、`F_FULLFSYNC` 持久化屏障与 `0x08` 拨杆高级曲线拦截。
- 不把锅炉温度传感器读数伪装为冲煮头实测温度；所有热透计时均如实标明为习惯计时且可随时跳过。

### 2.3 反目标（Anti-Goals：出现即视为失败）
- 预热倒计时刚开机几秒就胡乱跳动，或破坏 `BoilerTemperatureDialView` 的 `±0.5pt` 高度锁定 / `PreheatShellStatusCard` 的 `0pt` 几何不变式与 `brewWait` 取消/休眠安全语义。
- 冷启动时就突兀弹出 iOS 系统通知授权框，或在 Mock 沙盒、前台已播音后重复发后台本地通知。
- 声学雷达在静音模式下仍出声、在正常 9→6 bar 降压热切时误报通道、打断用户的 Apple Music / 播客，或在音频硬件繁忙时卡住底部红色急停按钮。
- 护眼暗屏在退回桌面、锁屏、杀进程或唤醒后没有归还系统亮度，导致 iPad 卡在 12% 极暗亮度；或在 `0xBFFF` 安全告警时遮挡提醒；或因磨豆机桌震误亮屏。
- 高级曲线编辑器重构后突破 Release `arm64` 栈深度红线（要求 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`），或丢失已有非零 `末段液重补偿` 的编辑入口与 XCUITest 兼容标识。

---

## 3. 架构路线对比与选型（Approaches）

| 维度 | 方案 A：原位融合派（**已选定**） | 方案 B：独立专屏派（已否决） |
|---|---|---|
| **预热倒计时** | 原位升级双锅炉下方 `BoilerStabilityBadgeView` 胶囊 + 同步 0pt 左侧预热卡 + 吧台看板 | 新增全屏「晨间热机」专页 |
| **听音辨萃** | 萃取页顶栏增加一颗 `48×48pt` 三态声波胶囊，主图表与急停零位移 | 新增独立无图表「盲操大字雷达页」 |
| **护眼暗屏** | 直接演进自现有 `BarStandbyDashboardView`，复用 `BarStandbyPolicy.mustDismiss` | 另起独立屏保窗口与独立状态机 |
| **取舍与理由** | 零新增 Tab、不破坏肌肉记忆、不与顶部恢复提醒/豆单争抢空间，视图树最浅最安全 | 视觉更戏剧化，但页面跳转割裂、易与其他横幅冲突且抬高 SwiftUI 栈深 |

---

## 4. 详细功能与交互设计

### 4.1 模块 A：自学习预热就绪倒计时（`PreheatEtaEstimator` + `BoilerStabilityBadgeView` + 后台本地通知）

#### 4.1.1 物理模型与自学习算法（纯 Swift，置于 `HoyiPresentation` / `HoyiData`）
- **数据来源**：仅消费 `0x40` `IdleTelemetry` 经 `0x83` 温补修正后的 `0.01°C` 冲煮锅炉温度，且仅当 `heatingEnabled == true && coffeeState == .ready && sleepRaw != 1 && !shotActive`。
- **三温区 EMA 斜率表**（存于本机非备份本地存储，与蓝牙设备身份同级，绝不跨不同物理机器同步）：
  - 低温区 `B0`：`< 55.0°C`（默认先验 `12.0 °C/min`）
  - 中温区 `B1`：`55.0°C ..< 80.0°C`（默认先验 `15.0 °C/min`）
  - 高温区 `B2`：`>= 80.0°C`（默认先验 `8.0 °C/min`）
- **防抖与样本门槛**：
  - 连续加热启动后，至少累计 **15 秒** 且温升 `>= +0.80°C` 时才输出具体 `MM:SS` 倒计时；此前输出 `.estimating`（`预热中 · 估算中` / `Heating · Estimating`），杜绝开机瞬态乱跳。
  - 若处于降温（目标温低于当前温 `> 0.50°C`），不显示升温倒计时，改为 `降温中 · 当前 94.2°C → 90°C` / `Cooling · 94.2°C → 90°C`。
  - **实时与历史融合**：检测到单调温升段（`>= 20s` 且无断流/调温打断）后，以 EMA（`alpha = 0.25`，斜率钳位 `2.0...40.0 °C/min`）更新对应温区斜率；剩余秒数按跨越温区逐段积分，并以 `0.6 × 实时 20s 滑窗斜率 + 0.4 × 历史温区斜率` 融合，对展示 ETA 做阻尼平滑（每 5 秒最大允许反向跳升 `<= 15s`）。
- **四阶段状态机与自然口语文案**（中/英双语）：
  1. **加热升温中（`.heating`）**：
     - 胶囊主文：`预热中 · 约 03:18 到温` / `Heating · ~03:18`（初期：`预热中 · 估算中` / `Heating · Estimating`）
     - 宽屏副文：`· 约 14.2°C/分` / `· ~14.2°C/min`
  2. **锅炉 20s 稳温确认（`.stabilizing`）**：
     - 无缝沿用现有 `BoilerStabilityTracker`（±0.50°C 连续 20s）
     - 胶囊主文：`锅炉稳温中 · 剩 8s` / `Stabilizing · 8s`；副文：`· 温度正在收稳` / `· Settling at target`
  3. **可选冲煮头热透计时（`.soaking`）**：
     - 仅当用户开启热透时长（`关闭(默认) / 5 / 8 / 10 分钟`）时在锅炉首次进入 `.boilerStable` 后启动倒计时；若中途脱离 ±0.50°C 超过 10 秒则暂停计时，恢复稳温后继续；手动点「跳过」或开始萃取立即结束热透。
     - 胶囊主文：`锅炉已稳 · 冲煮头热透 02:45` / `Boiler Ready · Soak 02:45`；副文：`· 可随时跳过直接冲`；末尾附紧凑 `跳过` 按钮。
  4. **就绪（`.ready`）**：
     - 未开热透：`已就绪 · 93.0°C` + 宽屏副文 `· 锅炉温稳（冲煮头未另计热透）`（坚守物理诚实红线）。
     - 完成热透：`已就绪 · 93.0°C` + 宽屏副文 `· 锅炉已稳且热透完成`。

#### 4.1.2 `PreheatShellStatusCard` 0pt 左侧预热卡边界（*架构裁决*）
- 严格遵守 `PreheatShellStatusCard.railCard` 锁死高度（常规 `90pt` / 紧凑 `82pt`）与单行状态文本 + 单 `48pt` 按钮结构，**绝不强行拆出第二行副文**，确保 `1.1×` 大字号与 `CoreBrewFlowUITests` / `M5cDeviceHubLanUITests` 的 `±0.5pt` 硬断言 100% 稳定：
  - **主动 Studio `brewWait` 预热（`PreheatShellMode == .warming`）**：将原有单行 `● 预热` 原位替换为紧凑等宽 `● 46°·~3m`（琥珀点，热透中为 `● 热透 2m`），按钮维持「取消预热」且休眠严格沿用 `chainCancelPreheatThenSleep`。
  - **开机被动升温（`brewHeating == true && brewPreparationState == .idle` 且存在有效 ETA）**：仅在单行状态位显示 `● 46°·~3m`（平静绿点或中性点），**`PreheatShellMode` 严格维持 `.standby`**，按钮维持「休眠」，绝不改变 `brewWait` 取消与休眠门禁语义。

#### 4.1.3 前台轻音 + 后台/锁屏本地通知（已确认选项 1A）
- **交互入口**：轻点 `BoilerStabilityBadgeView` 胶囊弹出轻量 Popover，可即时切换「冲煮头热透计时：关闭 / 5 / 8 / 10 分钟」与「到点提醒：轻音风铃（默认）/ 风铃 + 轻声语音 / 关闭」（同时在设置页同步可见）。
- **一次加热周期仅提醒 1 次**：仅在从冷态（温度曾低于目标 `>= 5°C`）首次抵达 `.ready` 且当前未在萃取时触发；修改 `±1°C` 微调不触发。
- **前后台双通道去重（零额外 Entitlement）**：
  - **前台活跃（`scenePhase == .active`）**：走后台串行音频队列播极轻双音风铃（若选 `chime_voice` 则追加 `AVSpeechSynthesizer` 轻声播报「冲煮锅炉 93 度已就绪」），不发重复横幅通知。
  - **后台 / 锁屏（`scenePhase != .active` 且处于 Live 真实连接模式，Mock 绝不发通知）**：依靠现有 `UIBackgroundModes = [bluetooth-central]` 持续收到的 `0x40` 遥测判定抵达 `.ready` 后，通过 `UNUserNotificationCenter` 发送单条即时本地通知（固定标识 `openhoyi.preheat.ready`，标题「OpenHOYI · 预热已就绪」，正文「冲煮锅炉已稳定在 93.0°C，可以开始萃取」），支持 iPhone 锁屏与 Apple Watch 震动提醒。
  - **权限礼貌申请**：**绝不在 App 冷启动时申请通知权限**；仅当用户在 Popover 或设置页显式开启/切换非关闭的到温提醒（且当前通知权限为 `.notDetermined`）时温和请求授权；若用户拒绝通知权限，优雅退化为「仅前台轻音提醒」，在设置项下附一行平静说明（「系统通知未开启，后台将不会推送提醒」），绝不反复弹框。

---

### 4.2 模块 B：「听音辨萃」盲操声学 / 触觉雷达（`BrewAcousticRadar`）

- **适用萃取范围（*架构裁决*）**：覆盖 **App 单曲线萃取**、**高级曲线 1–20 段热切萃取** 以及 **被动物理左/右拨杆萃取**（无底手柄手动控流最受益）；**多段手冲序列（`CurveSequence`）默认不启用**，避免手冲分段停顿误报。
- **三档模式**（开箱默认 **`仅关键点`**）：
  - `off`（静音）：零声音输出；若系统全局触觉开启，iPhone 可在关键点保留极轻 Taptic 触觉。
  - `keyEvents`（**仅关键点 · 默认**）：单杯最多 4–6 声：
    1. **首滴落地**：首次有效净液重 `>= 0.5g`（或连续 2 帧 `>= 0.3g` 且流速 `> 0.1 g/s`），触发清澈单音（~1046Hz，180ms）+ `.softImpact`。
    2. **高级曲线热切切段**：`HotSwitchExecutionController` 每推进至新段，触发柔和五度双音（523Hz → 784Hz，240ms）+ `.selection`。
    3. **最后 3g 倒数**：存在目标液重（传统或高级曲线末段 `.weight`）且剩余液重依次跨过 `<= 3.0g`、`<= 2.0g`、`<= 1.0g` 时触发递升轻拍（740 / 830 / 988Hz，每档各 1 声不重复）。
    4. **萃取完成**：自然停泵/目标达标结束，若未启用既有鼓励人声（`BrewFeedbackAudioPlayer`）则播一声温柔收尾音；若已启用鼓励人声则直接交由原播放器接管，绝不双音频打架。
  - `full`（完整雷达）：在 `keyEvents` 基础上增加两类温和预警（温和低频双脉冲 311Hz → 294Hz，共享 **5 秒冷却窗口**，单杯最多 2 次）：
    - **Ghost 流速偏离（*架构裁决*）**：存在 Ghost 参考轨且已过首滴 +3s；有蓝牙秤且参考轨含 `.flow` 时用**杯口液流（`scaleFlow`，g/s）**对比，否则退回 `0x80` **泵水流速（`waterFlow`，mL/s）**对比；相对偏差 `> 35%` 且持续 `>= 1.5s` 时提醒。
    - **粉饼阻力骤降通道提醒（*架构裁决*）**：完全独立于是否有 Ghost（无秤也可基于 `0x80` 泵流独立工作），与现网 `ShotPhysicsDiagnostics.swift` 保持一致采用线性粉饼阻力 **`R = P / Q_in`**（门禁：`P >= 1.5 bar && Q_in >= 0.3 mL/s`，且已过首滴 +3s 或萃取时长 `>= 8s`）；当 1.5s 滑窗内阻力骤降 `> 40%` 时提醒；**任何高级曲线热切切段或压力目标主动下调后的 `2.5s` 内自动抑制并重置基线**，杜绝 9→6 bar 正常降压误报通道。
- **音频架构与安全底线**：
  - 纯 Swift 启动时生成 44.1kHz 16-bit mono WAV `Data`（15ms 淡入淡出无爆音，总内存 `< 150 KB`，零外部素材文件）。
  - 运行于独立后台串行 `DispatchQueue`（复用 `BrewFeedbackAudioPlayer` 的线程隔离模式），`AVAudioSession` 为 `.ambient` + `.mixWithOthers`，绝不中断 Apple Music/播客，绝不阻塞 `@MainActor` 与底部急停红键；纯只读旁听，绝不干预停泵。
- **萃取页 UI 落点**：
  - 仅在 `ExtractionView` 顶栏右侧加一颗 `48×48pt` 紧凑三态胶囊（`雷达 · 关键点` / `雷达 · 完整` / `雷达 · 静音`），点按顺序循环切换即时生效；发声时胶囊内 3 根微竖条轻跳 ~0.8s，不改动 4 项实时大数、6+1 曲线与底部急停红键。

---

### 4.3 模块 C：5×7 点阵 OLED 护眼暗屏 + 分层放杯唤醒（`BarStandbyDimPolicy` + `CupWakeDetector`）

- **自动进入护眼暗屏**：
  - 依托现有全屏 `BarStandbyDashboardView`；默认闲置 **5 分钟** 自动切入护眼暗屏（可选 `关闭 / 3 / 5 / 10 / 15 分钟`），同时在标准吧台看板底栏提供「暗屏」按钮一键进入。
  - 进入前提：`BarStandbyDashboardView` 可见、无交互满设定时长、且 `BarStandbyPolicy.mustDismiss == false`。
- **5×7 LED 点阵 OLED 极简视觉**：
  - 纯黑 `#000000` 全屏衬底，**关闭未点亮网格底点**（`showOffDots: false`，整屏发光面积 `< 3%`）；居中展示现网同源 5×7 LED 点阵双锅炉读数（冲煮 `#D6D3CD`、蒸汽 `#78756F`），顶部极淡状态行显示预热倒计时/就绪态与蓝牙秤在线呼吸绿点，底部单行弱对比度展示时间 + 默认豆与剩余杯数；每 **60 秒** 整体按 Lissajous 轨迹平滑微移 `±4pt` 防烧屏。
- **亮度礼貌管理（绝不卡黑屏）**：
  - 进暗屏前记录当前窗口所在屏幕的 `UIScreen.brightness` 为 `savedBrightness`（仅保存首次未降暗前原始值），平滑降至 `0.12`（若原亮度本就 `<= 0.12` 则保持不动）；
  - 任何离开暗屏路径（点屏/放杯/主机唤醒/告警/`scenePhase != .active` 退后台/`onDisappear`）均立即无条件恢复 `savedBrightness` 并清空暂存值。
- **分层唤醒机制（已确认选项 2A）**：
  - **层级 1 — 暗屏回亮至明亮态吧台看板**：处于暗屏时，**轻点屏幕任意处**或**咖啡机由休眠唤醒（`sleepRaw: 1 -> 0`）**，立即恢复 `savedBrightness` 并切回明亮态 `BarStandbyDashboardView`（同时重置闲置暗屏计时器），确保看板底栏的预热、休眠、退出按钮随时可点。
  - **层级 2 — 蓝牙秤放杯直接退出看板进入备萃**：`CupWakeDetector` 在 **`BarStandbyDashboardView` 的暗屏态与明亮态下均开启监听**（当用户开启 `bar_standby_cup_wake_enabled` 且蓝牙秤在线）：
    - 进入看板或解除暗屏/状态稳定 `2.0s` 后，将连续 2 帧波动 `<= 0.5g` 的秤重锁为基线 `W₀`（支持秤上本来就放着接水盘/温杯，缓慢漂移 `< 0.3g/s` 时平滑跟随）。
    - 当连续 `>= 2` 帧（跨度 `>= 300ms`）满足 `W - W₀ >= +10.0g` 且帧间差 `<= 5.0g`（已落稳）时，触发 `.cupPlaced`：立即恢复亮度、关闭 `BarStandbyDashboardView`，并按 `bar_standby_cup_wake_destination` 落回 **首页中控（默认）** 或 **萃取页（可选开关）**；单帧尖峰或 `< 10g` 磨豆机/敲粉盒桌震完全忽略。
  - **层级 3 — 安全最高优先级**：完全沿用 `BarStandbyPolicy.mustDismiss`——出现任何 `0xBFFF` 阻断告警、控制无响应、主动/被动物理拨杆拉萃（`0x80`）或安全恢复横幅时，**0ms 延迟恢复原亮度并强制退出暗屏与整个吧台看板**。

---

### 4.4 模块 D：高级曲线编辑器措辞与清晰度升级（对齐上游 `advanced_weight_curves.xml`，不搬大号点阵数值）

在保持 Schema 4 模型、`HoyiNumericStepperRow`（键盘直输 + `>=48×48pt` 步进）、`.hoyiTypeBoundary()` 栈深防护与全部既有 XCUITest `accessibilityIdentifier` 兼容的前提下，升级 [AdvancedCurveEditorView.swift](../../../Sources/HoyiApp/Curves/AdvancedCurveEditorView.swift)、[CustomCurveEditorView.swift](../../../Sources/HoyiApp/Curves/CustomCurveEditorView.swift) 与 [HoyiLocalization.swift](../../../Sources/HoyiPresentation/HoyiLocalization.swift)：

1. **统一顶部模式切换与快捷胶囊行**：
   - 高级与传统编辑器右上角统一升级为紧凑分段胶囊 **`传统 | 高级`**（`Classic | Advanced`）：
     - 高级模式点「传统」触发 `assessDowngrade` 无损直切或有损确认弹窗（保留 `advanced_curve_switch_to_traditional_button` 标识）；
     - 传统模式点「高级」触发无损升级（**架构裁决**：替代 `CustomCurveEditorView` 内独立的 `upgradeToAdvancedCard`，将 `custom_curve_upgrade_to_advanced_button` 标识保留在「高级」分段上，且完全保留原有 `语义向导 | 专业分段` 控件以兼容 `M2CurvesAndSequencesUITests`）。
   - 高级编辑器顶栏下方单行 3 枚轻胶囊：`[ 未分类 ▾ ]`（烘焙分类快速菜单）、`[ 套用模板 ▾ ]`（内置 4 套高级模板，选中后弹窗确认「套用『XX』将替换当前全部阶段，是否继续？」并一键替换）、`[ 仅 App ⓘ ]`（点击弹出清晰人话解释）。
2. **2×2 顶部概要 Bento 格**（曲线名称行内可编辑）：
   - `设定温度`（`93 °C ▾`，附说明「咖啡机硬件整杯共用唯一水温，萃取中途不切温」）、`阶段数`（`2 / 20`）、`切段方式`（`液重优先` / `时间/水量`）、`本杯目标`（`36 g` / `末段时长` / `末段注水`）。
3. **单段编辑卡清晰化（不搬运大号点阵目标数值）**：
   - 卡头：`第 X / N 段` + 右侧清晰文字按钮 `复制本段` / `删除本段`（红字），同时保留上/下一段与前移/后移（`>=48×48pt`）；
   - **动作区**：标签 `本段动作` + 右侧实时一句自然解释（`压力闭环恒定` / `平滑线性过渡` / `泵流速闭环恒定` / `停泵静置排气`）；单行 4 等分胶囊 `[ 恒压 | 跟随 | 恒流 | 闷蒸 ]`；
   - **目标数值区**：不引入上游大号 5×7 点阵数值，保持现有紧凑清晰的 `HoyiNumericStepperRow`，标签改为短词 **`目标压力`** / **`目标流速`**，附轻量范围胶囊（`1.0–12.0 bar` / `1.0–10.0 mL/s` / `停泵静置`）；闷蒸段提示改为「停水静置闷蒸：水泵暂停且三通阀不泄压，按设定时长自动进入下一段。」。
4. **切段 / 结束条件语义分层与上下文提示**：
   - 非末段标题：**`满足以下条件切入下一段`**；末段标题：**`满足以下条件结束萃取`**；3 选项胶囊 **`出液重 g | 时长 s | 注水量 mL`**；
   - 步进器标签精确区分：末段出液重 **`停机目标`**、非末段出液重 **`累计出液重`**、时长 **`持续时长`**（闷蒸时 `闷蒸静置时长`）、水量 **`本段注水`**；
   - 单行上下文提示：
     - 末段出液重：`末段出液重即本杯自动停机目标，避免双重冲突`
     - 非末段出液重 `<= 2.0g`：`≤ 2.0g 作为首滴/见液触发，润湿后自动转入主萃取`
     - 非末段出液重且前段有液重：`累计出液重自动大于前段（最低 Xg）`
5. **单行折叠「安全兜底」与 `末段液重补偿` 落点（*架构裁决*）**：
   - 收起态单行呈现：**`安全兜底：超时 59s / 上限 93mL（自动兜底 / 已微调） · 微调 ▾`**；展开后含 `单段安全超时`、`单段安全水量上限` 与 `恢复自动推算`；
   - **保留 `末段液重补偿`（`compensationTenthsG`）编辑入口**：在末段（`isFinalStage && exitType == .weight`）的「安全兜底 · 微调」展开区内嵌 `末段液重补偿`（`HoyiNumericStepperRow`，`-100.0...+100.0g`），且**当存量/导入曲线携带非零补偿时自动展开**并在折叠摘要里显示补偿值，既让 95% 零补偿常规编辑保持清爽，又绝不会让非零补偿曲线在校验失败时无法修改。
6. **底部双动作栏与 AI 审核弹窗边界（*架构裁决*）**：
   - 用户常规编辑（`customSaveAction == nil`）时，高级与传统编辑器底部均提供 **`创建曲线`/`保存`** 与 **`保存并使用 →`**（保存后自动设为当前激活曲线）；
   - AI / Open MCP 草稿审核交接（`customSaveAction != nil`，如 `AiEditorHandoffSheets`）维持原有单确认提交按钮，避免 AI 审核弹窗绕过确认直接切换激活曲线。
   - 同步核对 `CurvesM1PickerView`、萃取动态岛提示及 `HoyiV010Strings`，保证全 App 中英文措辞完全一致。

---

## 5. 数据持久化、同步隔离与安全边界（*架构裁决*）

- **严格守住 23 组跨平台同步与 Android ZIP 兼容边界**：
  - 本期新增的 6 项 iOS 吧台专属偏好（`preheat_soak_minutes`、`preheat_ready_alert_mode`、`brew_acoustic_radar_mode`、`bar_standby_dim_after_minutes`、`bar_standby_cup_wake_enabled`、`bar_standby_cup_wake_destination`）统一存放于独立的本机存储 `BaristaPresencePreferences`（与既有 `app_idle_timer`、`brew_predictive_stop` 同级，严格区分 `live/` 与 `mock-sandbox/` 沙盒目录），**不改动 `PreferenceGroup.allCases`（锁定 23 组）与 `schemaVersion = 1` 跨端同步契约**，避免台式 iPad 暗屏/放杯设置覆盖随身 iPhone，且零破坏 Android 双向 ZIP 备份与 `M5bSandboxAndBackupIsolationTests`。
  - 三温区升温斜率样本（`preheat_slope_profile`）同样仅存本机非备份设备存储，绝不跨物理咖啡机同步。
- **SwiftUI 栈深与手势红线**：
  - 所有新增/改造视图分区（`BoilerPreheatPopover`、`BarStandbyDimView`、`AdvancedCurveEditorView` 各分区）全部包裹 `.hoyiTypeBoundary()`，严禁深层泛型容器或 `LazyVGrid`；Release `arm64` 必须通过 `scripts/audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS == 0`、`MAX_DEMANGLED < 12,000`）。

---

## 6. 留给实现者自行拍板的细节（Left to the Builder）

- 纯内存 PCM 波形的具体包络参数（攻击/衰减毫秒数、谐波微调与音量增益校准），只要保证无爆音、轻柔悦耳且不盖过环境音乐。
- `PreheatEtaEstimator`、`BrewAcousticRadar`、`CupWakeDetector` 在 `HoyiPresentation` / `HoyiData` 内部的具体文件拆分与辅助结构体命名。
- 暗屏 60 秒像素微移的 Lissajous 轨迹点表（严格控制在 `±4pt` 安全区内且不裁剪点阵数字）。
- 高级曲线编辑器在 iPad 宽屏分栏与 iPhone 竖屏下 2×2 概要格的细部圆角与间距（遵循既有 `HoyiDesignMetrics` token 体系）。

---

## 7. 验证策略与真机验收边界

- **自动化验证（单测 / Mock / 模拟器已验）**：
  - `HoyiPresentationTests` / `HoyiDataTests`：三温区斜率自学习收敛/降温/断流/15s 起算边界、热透计时暂停与跳过、本地通知去重与权限拒绝降级、`BrewAcousticRadar` 三档事件/线性 `R = P / Q_in` 通道提醒/`2.5s` 热切后抑制/5s 冷却/多段手冲跳过、`CupWakeDetector` 基线锁定/+10g 连续 2 帧唤醒/桌震过滤/安全告警立即退暗屏、以及高级曲线双语文案与模板套用单测。
  - 双模拟器分片 XCUITest（iPad Pro 11" M5 + iPhone 18 Pro Max）：覆盖 `CoreBrewFlowUITests`、`M2CurvesAndSequencesUITests`、`M5bAiWorkbenchUITests`、`M5cDeviceHubLanUITests`、`M6bExperienceUITests` 与新增 Phase 1 交互检查。
  - Release `arm64` 全符号栈深审计（`DEMANGLE_BAILOUTS == 0`、`MAX_DEMANGLED < 12,000`）、`openspec validate --all --strict` 与全量 `python3 scripts/audit_public_safety.py`。
- **明确标注为 `待真机验收`**：
  - 真实 HOYI 咖啡机冷机预热多周期自学习斜率精度；
  - 真机 CoreAudio 后台混音（不中断 Apple Music/播客）、Taptic Engine 实际听感/手感，以及 iPhone 锁屏/Apple Watch 后台 BLE 本地到温通知实测；
  - 真机 iPad/iPhone `UIScreen.brightness` 暗屏降亮与切后台/杀进程恢复表现；
  - 真实蓝牙秤放杯唤醒与磨豆机实机震动抗干扰验证。
