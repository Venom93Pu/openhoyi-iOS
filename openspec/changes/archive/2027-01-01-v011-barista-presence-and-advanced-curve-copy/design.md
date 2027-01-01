# Design: v0.11.0 吧台活体中控与高级曲线编辑器措辞升级

本设计依据已评审通过的 `docs/superpowers/specs/2027-01-01-barista-presence-and-advanced-curve-copy-design.md` 与 `docs/superpowers/plans/2027-01-01-barista-presence-and-advanced-curve-copy.md`，采用「原位融合」架构落地四项 Phase 1 能力，零新增 Tab、零额外 Entitlements、零硬件安全降级。

---

## 1. 安全底线、同步隔离与几何红线

### 1.1 明确排除与零降级约束
- **零埋点 / 零打印 / 单 Target 自签**：严禁引入第三方 RUM/统计 SDK 或实体打印；维持 `TARGETED_DEVICE_FAMILY = "1,2"` 单 App Target 与零新增 Apple Entitlements（本地通知仅依赖系统 `UserNotifications` 框架与既有 `UIBackgroundModes = [bluetooth-central]`）。
- **硬件安全不变量**：固件 `1.1.3`–`1.1.6` 控机门禁、`0xBFFF` 告警阻断掩码、`Unknown` 零重试、`F_FULLFSYNC` 先 marker 后 record 屏障、`0x08` 拨杆高级曲线拦截与 `BarStandbyPolicy.mustDismiss` 最高优先级保持 100% 不变。音频雷达与预热估算均为纯只读旁听，绝不发控机指令或干预停泵。
- **23 组跨平台同步隔离（Untouched Contract）**：
  - 严禁修改 `PreferenceGroup.allCases`（锁定 23 组）、`AppBackupSpec.allPreferences` 与 `schemaVersion = 1` 跨端同步契约。
  - 新增 6 项吧台本机偏好与 3 温区升温斜率档案独立存放于 `HoyiData` 本机非备份分组 `"barista_presence_v1"` 与 `"preheat_slope_v1"`，严格随 `StorageSandbox` 区分 `live/` 与 `mock-sandbox/`，避免台式 iPad 暗屏/放杯偏好覆盖随身 iPhone，且零影响 Android ZIP 双向互通。
- **几何、交互与栈深红线**：
  - `BoilerTemperatureDialView` 维持 `±0.5pt` `brew_dial_face` 锁高，绝不调整表盘高度；
  - `PreheatShellStatusCard` 维持 `0pt` 几何不变式（常规 `90pt` / 紧凑 `82pt`，单行状态 + 单 `48pt` 按钮，绝不新增第二行副文）；
  - 所有新增交互控件实测热区 `>= 48×48pt`；
  - 所有新增/重构视图静态分区边界统一包裹 `.hoyiTypeBoundary()`，严禁在固定小按钮组使用 `LazyVGrid`，Release `arm64` 必须通过 `scripts/audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS == 0`、`MAX_DEMANGLED < 12,000`）。

---

## 2. 模块接口与状态机设计

### 2.1 `HoyiData`：本机偏好与三温区斜率持久化（`Sources/HoyiData/BaristaPresencePreferences.swift`）
- 枚举定义（均符合 `String, CaseIterable, Equatable, Hashable, Sendable`）：
  - `PreheatReadyAlertMode`: `.off = "off"`, `.chime = "chime"`, `.chimeVoice = "chime_voice"`
  - `BrewAcousticRadarMode`: `.off = "off"`, `.keyEvents = "key_events"`, `.full = "full"`
  - `CupWakeDestination`: `.home = "home"`, `.extraction = "extraction"`
- 模型定义：
  - `BaristaPresenceSettings`：`preheatSoakMinutes: Int = 0`（白名单 `0, 5, 8, 10`）、`preheatReadyAlertMode: PreheatReadyAlertMode = .chime`、`brewAcousticRadarMode: BrewAcousticRadarMode = .keyEvents`、`barStandbyDimAfterMinutes: Int = 5`（白名单 `0, 3, 5, 10, 15`）、`barStandbyCupWakeEnabled: Bool = true`、`barStandbyCupWakeDestination: CupWakeDestination = .home`。
  - `PreheatSlopeProfile`：`lowZoneRateCPerMin = 12.0`、`midZoneRateCPerMin = 15.0`、`highZoneRateCPerMin = 8.0`、`lowSamples = 0`、`midSamples = 0`、`highSamples = 0`、`static let defaultPrior`、`static let rateBounds: ClosedRange<Double> = 2.0...40.0`。
- 存储类 `BaristaPresencePreferencesStore: Sendable`：
  - `static let settingsGroupName = "barista_presence_v1"`、`static let slopeGroupName = "preheat_slope_v1"`；
  - `init(preferences: PreferencesStore)`、`loadSettings() async -> BaristaPresenceSettings`、`saveSettings(_:) async throws`、`loadSlopeProfile() async -> PreheatSlopeProfile`、`saveSlopeProfile(_:) async throws`；
  - 编解码双向校验：非法/越界原始值（如 `preheat_soak_minutes = 99`、`bar_standby_dim_after_minutes = 7`、`NaN`/越界斜率）安全回退默认或钳位至 `2.0...40.0`，不抛异常崩溃。

### 2.2 `HoyiPresentation`：五大纯 Swift 状态机与文案策略（零 UIKit / CoreAudio 依赖）

#### A. 自学习预热 ETA 状态机（`PreheatEtaEstimator.swift`）
- `PreheatPhase`: `.unavailable` | `.cooling(currentC:targetC:)` | `.estimating(currentC:targetC:)` | `.heating(etaSeconds:rateCPerMin:currentC:targetC:)` | `.stabilizing(remainingSeconds:currentC:targetC:)` | `.soaking(remainingSeconds:totalSeconds:currentC:targetC:)` | `.ready(currentC:targetC:completedSoak:)`
- `PreheatEtaSnapshot`：`phase`、`railInlineStatusText(language:) -> String?`、`shouldFireReadyAlert: Bool`、`alertCycleId: UInt64`、`updatedSlopeProfile: PreheatSlopeProfile?`
- `PreheatEtaEstimator`：`init(slopeProfile: PreheatSlopeProfile = .defaultPrior)`、`mutating func update(boilerTempHundredthsC:targetTempC:heatingEnabled:coffeeReady:isAsleep:isShotActive:stability:soakMinutes:nowMs:) -> PreheatEtaSnapshot`、`mutating func skipSoak(nowMs:)`、`mutating func reset()`
- 核心物理约束：
  - 仅消费 `0x40` 经 `0x83` 温补修正后的 `0.01°C` 冲煮锅炉温度，且仅当 `heatingEnabled && coffeeReady && !isAsleep && !isShotActive`；
  - 三温区：`B0 < 55.0°C`（`12.0`）、`B1 55.0..<80.0°C`（`15.0`）、`B2 >= 80.0°C`（`8.0 °C/min`）；
  - 防抖起算门槛：连续升温 `>= 15_000 ms` 且温升 `>= +0.80°C`（`+80` hundredths）前输出 `.estimating`；降温分支（当前温高于目标 `> 0.50°C`）输出 `.cooling`；
  - EMA 学习：单调温升段 `>= 20_000 ms` 且无断流/调温打断时按 `alpha = 0.25` 更新对应温区斜率（钳位 `2.0...40.0 °C/min`）；跨温区分段积分并与实时 20s 滑窗按 `0.6 × live + 0.4 × zone` 融合，阻尼限制每 `5_000 ms` 反向跳升 `<= 15s`；
  - 冲煮头热透（`.soaking`）：衔接既有 `BoilerStabilityTracker` 20s 稳温；仅当 `soakMinutes > 0` 启动；脱离 `±0.50°C` 超 `10_000 ms` 暂停计时、回稳继续；手动跳过或开始萃取立即结束；未开热透时诚实标明「锅炉温稳（冲煮头未另计热透）」；
  - 冷机武装门槛：仅当本周期内温度曾低于目标 `>= 5.0°C`（`500` hundredths）且首次抵达 `.ready`（当前未在萃取）时置 `shouldFireReadyAlert = true` 并递增 `alertCycleId`；`±1°C` 微调与短暂 `< 10s` 波动绝不重复提醒。

#### B. 听音辨萃雷达策略（`BrewAcousticRadarPolicy.swift`）
- `BrewAcousticCue`: `.firstDrop`, `.stageSwitch`, `.channelingWarning`, `.finalCountdown3g`, `.finalCountdown2g`, `.finalCountdown1g`, `.shotComplete`
- `BrewRadarShotKind`: `.singleCurve`, `.advancedHotSwitch`, `.passiveLever`, `.pourOverSequence`
- `BrewAcousticRadarEngine`：`beginShot(kind:targetWeightHundredthsGram:ghostTrack:startedAtMs:)`、`noteStageSwitch(stageIndex:nowMs:) -> [BrewAcousticCue]`、`notePressureTargetReduced(nowMs:)`、`observeSample(mode:elapsedMs:nowMs:pressureTenthsBar:waterFlowTenthsMlPerSec:scaleFlowHundredthsGPerSec:beverageWeightHundredthsGram:scaleConnected:) -> [BrewAcousticCue]`、`finishShot(mode:completedNaturally:voiceEncouragementEnabled:) -> [BrewAcousticCue]`
- 核心规则：
  - 适用 `.singleCurve` / `.advancedHotSwitch` / `.passiveLever`；`.pourOverSequence` 始终返回 `[]`；
  - `off`：零声音输出；
  - `keyEvents`（默认）：首滴（`>= 50` cg 或连续 2 帧 `>= 30` cg 且流速 `> 10` cg/s）、热切切段、最后 3g 倒数（`<= 300 / 200 / 100` cg 每档 1 次）、自然完成（若 `voiceEncouragementEnabled == true` 则直接让渡 `BrewFeedbackAudioPlayer`，不双音频叠加）；
  - `full`：额外启用共享 `5_000 ms` 冷却、单杯上限 `2` 次的两类温和预警：
    1. Ghost 偏离：过首滴 `+3_000 ms`，有秤且参考轨含 `.flow` 时比对 `scaleFlow`，否则比对 `0x80` `waterFlow`，相对偏差 `> 35%` 且持续 `>= 1_500 ms` 触发；
    2. 粉饼阻力骤降通道提醒：完全独立于 Ghost（无秤亦可用 `0x80` 泵流工作），与 `ShotPhysicsDiagnostics.swift` 同口径采用线性阻力 **`R = P / Q_in`**（门禁 `P >= 1.5 bar && Q_in >= 0.3 mL/s`，过首滴 `+3_000 ms` 或 `elapsedMs >= 8_000 ms`），`1_500 ms` 滑窗阻力骤降 `> 40%` 触发；**任何热切切段（`noteStageSwitch`）或主动下调目标压力（`notePressureTargetReduced`）后 `2_500 ms` 内自动抑制并重置阻力基线**，彻底消除 9→6 bar 降压误报。

#### C. 放杯唤醒检测器（`CupWakeDetector.swift`）
- `CupWakeEvent`: `.none` | `.cupPlaced(deltaGrams: Double)`
- `CupWakeDetector`：`arm(atMs:)`、`disarm()`、`observeScaleSample(weightHundredthsGram:atMs:) -> CupWakeEvent`
- 防误触状态机：`arm` 后等待 `2_000 ms` 稳定期，将连续 2 帧波动 `<= 50` cg（`0.5g`）的读数锁为基线 `W0`；慢漂 `< 30` cg/s（`0.3 g/s`）平滑跟随；唤醒须连续 `>= 2` 帧、时间跨度 `>= 300 ms`、均满足 `W - W0 >= 1_000` cg（`+10.0g`）且帧间差 `<= 500` cg（`5.0g`）；单帧尖峰、`< 10g` 磨豆机桌震与拿杯负向跳变均不触发，拿杯回稳后重新锁定较低基线以支持再次放杯唤醒。

#### D. 护眼暗屏与选项 2A 分层唤醒策略（`BarStandbyDimPolicy.swift`）
- `BarStandbyDisplayMode`: `.bright`, `.dimmed`；`BarStandbyWakeTrigger`: `.screenTap`, `.machineAwoke`, `.cupPlaced`, `.safetyMustDismiss`；`BarStandbyWakeAction`: `.none`, `.brightenToStandby`, `.exitStandby(destination:)`, `.forceDismissSafety`。
- `BarStandbyBrightnessState`：`private(set) var savedBrightness: Double?`；`beginDim(currentBrightness:targetBrightness:)` 仅在 `savedBrightness == nil` 时首次捕获原始亮度，且仅当 `currentBrightness > targetBrightness`（默认 `0.12`）才返回降暗目标值（绝不把原本更暗的屏幕调亮）；`restore()` 幂等归还并清空 `savedBrightness`。
- `BarStandbyDimPolicy`：`targetDimBrightness = 0.12`、`pixelShiftIntervalSeconds = 60`、`pixelShiftOffsetsPt`（全部落在 `±4pt` 安全区）；`shouldEnterDim(isStandbyVisible:dimAfterMinutes:idleDurationSeconds:mustDismiss:)`；`wakeAction(currentMode:trigger:cupWakeDestination:)` 严格落实**选项 2A**：
  - Tier 1（`.dimmed` 下 `.screenTap` 或 `.machineAwoke`）→ `.brightenToStandby`（恢复亮度回明亮态看板并重置闲置计时）；
  - Tier 2（`.dimmed` 或 `.bright` 看板下 `.cupPlaced`）→ `.exitStandby(destination: cupWakeDestination)`（恢复亮度、关闭看板并落回首页或萃取页）；
  - Tier 3（任意态 `.safetyMustDismiss`）→ `.forceDismissSafety`（0ms 恢复亮度并强制退出看板）。

#### E. 高级曲线编辑器措辞策略（`AdvancedCurveEditorCopyPolicy.swift` & `HoyiLocalization.swift`）
- 集中维护中英双语自然措辞，1:1 对齐上游 `advanced_weight_curves.xml`：顶栏 `传统 | 高级`、辅助胶囊 `未分类 ▾` / `套用模板 ▾` / `仅 App ⓘ`、2×2 概要格、4 动作实时释义（`压力闭环恒定` / `平滑线性过渡` / `泵流速闭环恒定` / `停泵静置排气`）、末段/非末段差异化切段标题与步进器标签（`停机目标` / `累计出液重` / `持续时长` / `闷蒸静置时长` / `本段注水`）、三类上下文单行提示、单行折叠「安全兜底」摘要，以及 `shouldAutoExpandSafetySection(stage:isFinalStage:compensationHundredthsGram:) -> Bool`（末段且 `compensationHundredthsGram != 0` 时返回 `true`）。

### 2.3 `HoyiApp`：原生音频、选项 1A 通知、亮度与 UI 集成
- **`BrewAcousticSynthPlayer.swift`**：启动时纯 Swift 生成 44.1kHz 16-bit mono WAV `Data`（15ms 淡入淡出，总内存 `< 150 KB`，覆盖 `.preheatReadyChime`、7 类 `BrewAcousticCue` 与 `.cupWake`）；全部 `AVAudioSession`（`.ambient + .mixWithOthers`）与 `AVAudioPlayer` 调用运行于独立后台串行 `DispatchQueue`，绝不阻塞 `@MainActor` 与底部红色急停按钮；`.chimeVoice` 模式下追加轻量 `AVSpeechSynthesizer` 播报。
- **`PreheatReadyNotificationBridge.swift`（选项 1A 后台本地通知）**：
  - 封装 `UNUserNotificationCenter.current()`，零额外 Entitlements；
  - `requestAuthorizationIfNotDetermined()` 仅在用户在 Popover 或设置页主动开启/切换非 `.off` 提醒模式时调用，**严禁冷启动弹窗**；
  - `postPreheatReadyNotification(...)` 使用固定 ID `"openhoyi.preheat.ready"`，严格受限于 `scenePhase != .active && runtimeMode == .live`（Mock 沙盒绝不推送，前台已播音通过 `lastNotifiedAlertCycleId` 去重不发横幅）；权限被拒时降级为仅前台轻音并在设置项下展示一行平静说明；回前台或开始萃取时调用 `clearDeliveredPreheatNotification()`。
- **`ScreenBrightnessController.swift`**：`@MainActor` 基于活跃 `UIWindowScene.screen`（兜底 `UIScreen.main`）包装 `BarStandbyBrightnessState`，在点屏、放杯、主机唤醒、`mustDismiss`、`scenePhase != .active` 与 `onDisappear` 均无条件调用 `restoreIfNeeded()`。
- **`AppShellStore+V011BaristaPresence.swift`**（及 `AppShellStore.swift` / `AppShellStore+M2.swift` 最小挂钩）：暴露 `baristaPresenceSettings`、`preheatEtaSnapshot`、`preheatNotificationDenied`、`lastAcousticCue`、`acousticPulseNonce` 及更新/切换/放杯评估/跳过热透/试听与 `selectAndSaveCustomCurve(_:expected:activateAfterSave:)`。
- **核心 UI 改造与兼容边界**：
  - `BoilerStabilityBadgeView`（`MaintenanceWizardSheet.swift` + `HomeView.swift`）：原位展示四阶段文案、内联「跳过」按钮与轻点 Popover（`.hoyiTypeBoundary()`），保留 `boiler_stability_stable_badge` 标识，绝不改变 `BoilerTemperatureDialView` 高度。
  - `PreheatShellStatusCard.swift`：接受可选 `etaInlineText: String?` 原位替换单行状态文本（主动 `brewWait` 维持 `.warming` + `chainCancelPreheatThenSleep`，被动升温严格维持 `.standby` + 休眠语义），保持 `90pt`/`82pt` 与 `0pt` 不变式。
  - `BarStandbyDimOverlayView.swift` + `BarStandbyDashboardView.swift` + `AdaptiveRootShell.swift`：纯黑 `#000000`、`StudioDotMatrixView(..., showOffDots: false)`（`#D6D3CD` / `#78756F`）、60s `±4pt` 微移、底栏「暗屏」入口与 2A 分层唤醒；`SettingsView.swift` 新增「吧台体验与提醒」分区（`.hoyiTypeBoundary()`）。
  - `ExtractionView.swift`：顶栏右侧新增 `48×48pt` `extraction_acoustic_radar_toggle` 三态胶囊与 3 根微竖条发声动画（~0.8s），4 实时指标、6+1 曲线与底部急停按钮零位移。
  - `AdvancedCurveEditorView.swift`、`CustomCurveEditorView.swift`、`CurvesM1PickerView.swift`：**明确不在 `AdvancedCurveEditorView` 内引入大号点阵目标数值**，沿用紧凑 `HoyiNumericStepperRow`（`>= 48×48pt` + 键盘直输）；保留 `advanced_curve_switch_to_traditional_button`、`custom_curve_upgrade_to_advanced_button` 与 `语义向导 | 专业分段` 标识；常规编辑（`customSaveAction == nil && !isEmbeddedStepEditor`）提供「创建曲线/保存」+「保存并使用 →」，AI/Open MCP 审阅交接（`customSaveAction != nil`）保持单确认提交按钮；每静态分区包裹 `.hoyiTypeBoundary()` 且零 `LazyVGrid`。

---

## 3. 验证策略与真机验收边界

| 验证域 | 自动化手段 | 验收状态口径 |
|---|---|---|
| `BaristaPresencePreferencesStore` 默认/容错/沙盒隔离/23 组不变式 | `swift test --filter "BaristaPresencePreferencesTests\|M5bSandboxAndBackupIsolationTests"` | 单测全覆盖 |
| `PreheatEtaEstimator` / `BrewAcousticRadarEngine` / `CupWakeDetector` / `BarStandbyDimPolicy` / `AdvancedCurveEditorCopyPolicy` | `swift test --filter HoyiPresentationTests`（覆盖全部 5 项高危审查点） | 单测全覆盖 |
| 顶栏预热、0pt 侧栏卡、±0.5pt 表盘、曲线双编辑器、AI 交接与吧台看板 | `bash scripts/run_dual_sim_uitests.sh --suite CoreBrewFlowUITests,M2CurvesAndSequencesUITests,M5bAiWorkbenchUITests,M5cDeviceHubLanUITests,M6bExperienceUITests`（iPad + iPhone 18 Pro Max，`--workers 2`） | 模拟器双端 UI 已验 |
| SwiftUI 栈深、OpenSpec 与开源安全门禁 | `scripts/audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS=0`, `MAX_DEMANGLED<12000`）、`openspec validate --all --strict`、`python3 scripts/audit_public_safety.py` | 强门禁 0 违规 |
| 真实 HOYI 咖啡机冷机多周期斜率自学习收敛精度 | 实体机冷机多轮实测 | **`待真机验收`** |
| 真机 CoreAudio 后台混音（不中断音乐/播客）、Taptic 手感与 iPhone 锁屏/Apple Watch 后台 BLE 到温通知 | 实体 iPhone/iPad + Watch 实测 | **`待真机验收`** |
| 真机 iPad/iPhone `UIScreen.brightness` 降暗及切后台/杀进程恢复 | 实体设备实测 | **`待真机验收`** |
| 实体蓝牙秤放杯唤醒与磨豆机桌震抗干扰 | 实体蓝牙秤 + 吧台实测 | **`待真机验收`** |
