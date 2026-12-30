# Design: m4-real-device-ux-and-ble-resilience

## Architecture Overview

本变更按四个低耦合子域垂直落地，同时严守 `AGENTS.md` 安全不变量与 SwiftUI 浅类型树约束（避免真机主线程 1 MB 栈溢出）：

### 1. BLE 遥测隔离、高频推送与流畅回读

- **帧通道彻底隔离**：`LiveRuntimeBridge.handleCoffeeFrame` 仅在 `.idle (0x40)` 与 `.extraction (0x80)` 更新 `lastCoffeeFrame` / `lastCoffeeAtMs`；`.settings (0x83)` 与 `.sleepPart` 只驱动 `SettingsWriteTracker` / `CupResetReadback` / `SleepScheduleTracker` 与 `coffeeSession` 设置缓存，绝不污染遥测帧或触发 `isFresh=false` 闪烁。
- **萃取态蒸汽状态区分**：`MachineHomeReadings` 新增 `steamPausedDuringExtraction: Bool`（当且仅当收到新鲜 `0x80` 时为 `true`）。蒸汽表盘在不伪造任何过期温度读数的前提下，于压力状态行展示温和的 `"萃取中暂停上报"`（英文 `"Paused while brewing"`），真实超时（`>1500ms`）仍严格返回 `.stale`（`"—"` + 提示条）。
- **高频内部驱动 + 事件唤醒 + 10Hz 无丢帧萃取缓冲**：
  - `LiveRuntimeBridge` 内部维护 `100ms` 轻量定时驱动循环（仅在非关闭且已连接/活动时运行）及 `AsyncStream<Void>` 事件唤醒通道；每收到 BLE 帧、写结果或回读确认立即通知监听者。
  - 萃取进行期间，`LiveRuntimeBridge` 在 `handleCoffeeFrame(.extraction)` 处直接将每个采样点追加到有界环形缓冲（上限 4,096 点），供 `AppShellStore` 增量同步，彻底消除 250ms 轮询丢失 60% 采样点的问题。
- **快速连点合并队列 (`BoilerTargetSteps`)**：
  - 移植上游单写主队列语义至 `HoyiSession`：仅合并未发出的最新目标温度意图，已下发的 BLE 写绝不重发；`HomeView` 与 `BoilerTemperatureDialView` 原位展示 `effectiveBrewTargetC` / `effectiveSteamTargetC`（`0pt` 几何位移、无额外提示行）。
  - 任一 `FAILED` / `UNKNOWN` / 断连立刻中止队列并清空未发意图，保留人工核对边界。
- **180s 后台主动刷新 (`AutomaticSettingsRefresh`) 与 `0x01` 空窗宽限**：
  - 在 `HoyiSession` 落地 `AutomaticSettingsRefresh`（`PASSIVE_GRACE_MS = 350`、`AUTO_RETRY_COOLDOWN_MS = 30_000`），仅在清醒空闲、无未决恢复/写操作且距上次 `0x83` 达到阈值（>=160s 或已过期）时触发 1 次有界 `0x01` 刷新。
  - 在 `LiveRuntimeBridge` 维护 `settingsReadbackGapAtMs`（`4s` 宽限窗 / 上一帧 `0x40` <= `5s`），当 `0x01` 回读触发实机短暂暂停 `0x40` 时，不误闪超时条，且用户点开始萃取时自动挂起至下一帧新鲜 `0x40` 到达（最多等待宽限截止，超时明确拦截），绝不跳过新鲜度门禁直接发 `0x02`。

### 2. 咖啡机与蓝牙秤自动连接

- **本机非备份持久化**：使用 `PreferencesStore` 的 `"devices"` 本地分组（不改动 `PreferenceGroup` 22 个跨设备备份枚举），保存 `coffee_address`、`coffee_name`、`coffee_auto_connect`（默认 `true`）、`scale_address`、`scale_name`、`scale_protocol`、`scale_auto_connect`（默认 `true`）。咖啡机 6 位密码继续独占 Keychain。
- **安全门禁与 5 分钟手动断开暂停 (`AutomaticConnectionGate` + `AutoConnectSessionController`)**：
  - 在 `HoyiSession` 定义 `AutomaticConnectionGate`：`.mock` 沙盒恒拒；萃取未决、未确认恢复、手动扫描选设备中均禁止触发；正常 Studio 预热期间允许蓝牙秤独立自动重连。
  - 显式点击「断开连接」为该角色写入 `5 分钟（300,000 ms）` 自动重连暂停；重新手动连接或重开自动重连开关立刻清除暂停。
- **触发时机与 CoreBluetooth 复用**：
  - `CentralManagerCoordinator` 新增蓝牙状态回调，在冷启动 `bootstrap()`、蓝牙进入 `.poweredOn`、前台恢复 `scenePhase == .active` 以及 5 分钟暂停到期时调度自动连接。
  - 直接复用 `LiveRuntimeBridge.connectCoffee` / `connectScale`（底层 `CoreBluetoothGattDriver` 优先 `retrievePeripherals(withIdentifiers:)`，未命中自动走受控扫描回退），并施加角色级最小重试冷却（如 `5s -> 15s -> 30s`），避免无线电风暴。
- **UI 集成**：在 `DeviceConnectionView` 的咖啡机与蓝牙秤分组中提供「自动连接」开关、已记忆设备名称、手动暂停倒计时说明及「立即重连 / 忘记设备」按钮，严守 `>=48×48pt` 触控目标与 `.hoyiTypeBoundary()` 浅类型树约束。

### 3. 曲线与序列编辑器数字直输 (`HoyiNumericStepperRow`)

- 新建 `Sources/HoyiApp/Theme/HoyiNumericStepperRow.swift`，封装 `−` 按钮 + 可直接点击编辑的数值框 + `+` 按钮：
  - 支持 `.integer`（`.numberPad`）、`.tenths`（`.decimalPad`）和 `.signedTenths`（支持正负号按钮切换 + `.decimalPad`，用于提前量 `-100.0…+100.0 g`）。
  - 聚焦时展示原生键盘顶部「完成」按钮；失焦或回车提交时解析数值并按步长/上下界安全钳位，非法或空文本回滚至原值。
- 统一替换 `CustomCurveEditorView`（8 处）与 `CurveSequenceEditorView`（13 处）全部 `stepperRow`。

### 4. 自定义与混合逻辑曲线统一平滑渲染 (`CurveStageSplinePlanner`)

- 在 `HoyiPresentation/Chart/CurveStageSplinePlanner.swift` 建立纯算法规划器，将工厂曲线与自定义曲线统一抽象为规范化阶段 `[CurveStageSegment]`（`startX`, `endX`, `normalizedY`, `isFlow`）：
  - 连续同逻辑段使用 `MonotoneCubicSpline`（Fritsch–Carlson）生成无过冲平滑三次贝塞尔段与垂直渐变面积填充。
  - 跨逻辑边界（压力 `bar` ↔ 流速 `ml/s`）生成一条平滑 C¹ S 型三次贝塞尔桥接段（水平控制点切线，零尖角），附带起点色→终点色渐变元数据与中点交接节点坐标。
- 在 `Sources/HoyiApp/Curves/CurveStageSparklineView.swift` 实现共享 SwiftUI `Canvas` 渲染器，`FactoryCurveSparklineView` 与 `CustomCurveSparklineView` 全部委托给该渲染器；当 `showAxes == true` 且曲线同时包含压力段与流速段时，左侧显示 `12 bar`、右侧显示 `10 ml/s` 与顶部色标图例，既丝滑连接又语义诚实。
