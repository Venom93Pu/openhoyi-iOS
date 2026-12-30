# Design: M6b Native iOS/iPadOS Bar Experience

## Architecture Overview

M6b 将纯值域计算与策略全部下沉至 `HoyiPresentation`（可在 macOS `swift test` 下零模拟器全量回归），UI 与系统框架桥接留在单 Target `HoyiApp` 内：

1. **`HoyiPresentation` 纯值域层**：
   - `Chart/SingleShotScrubProjection.swift`：对历史 `ShotPoint` 序列执行最近时间戳吸附（零插值、绝不跨 `beverageSegmentId` 插值），独立于 `1€ Filter` 展示平滑直接输出原始实测值与净液重来源枚举（`.confirmed` / `.estimated` / `.rawScaleFallback` / `.none`），并提供浮卡水平防溢出定位计算。
   - `ShotHistoryFilterEngine.swift`：与 M5d 空记录隐藏正交的关键词/评分/豆种/曲线/笔记筛选引擎，以及基于已结束萃取的均时、均液（优先净液重并诚实标记原始秤重回退）与评分计数汇总器。
   - `BarStandbyPolicy.swift`：统一维护吧台待机看板强制退场谓词 `mustDismiss(...)`、结合 `IdleTimerPolicy` 的前景常亮谓词 `shouldKeepScreenAwake(...)` 以及 3 类 `AppIntents` 中英文自然对话格式化器。

2. **`HoyiApp` 交互与系统集成层**：
   - `Extraction/LiveExtractionCanvasChart.swift` & `History/DualShotComparisonView.swift`：仅在 `!isLiveMode && scrubEnabled` 时挂载单杯水平拖动手势、准线、离散索引切换触觉与独立 `.hoyiTypeBoundary()` 浮卡/控制条；实时萃取曲线保持零手势开销。
   - `Theme/HoyiSurfaceStyles.swift` & `Devices/AppSettingsM1View.swift`：基于 `@AppStorage("openhoyi_haptics_enabled")` 在 `HoyiHapticModifier` 统一门控全局触觉并补充 `.warning` 角色，在设置页右栏新增 `settings_haptics_toggle`，零修改 `AppBackupSpec`。
   - `History/HistoryListAndDetailView.swift`：挂载扁平化 `HistorySearchAndFilterStrip` 与 `HistoryFilterSummaryStrip`（均加 `.hoyiTypeBoundary()`），保留 M5d 全部无障碍标识与操作链路。
   - `Intents/AppIntentLiveBridge.swift` & `Intents/HoyiAppIntents.swift`（`#if canImport(AppIntents)`）：纯进程内桥接 4 个安全意图与 `OpenHoyiAppShortcuts`。只读查询优先读活跃 Live Store，冷启动或 Mock 模式下直接以零写入方式只读解析 `StorageSandbox.live`，绝不触发恢复写盘或混读 `mock-sandbox/`；休眠意图强制要求 `.live` 模式并通过 12 项原始门禁 + `LiveRuntimeBridge.canAcceptRemoteSleepCommand()`，调用 `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`。
   - `Home/BarStandbyDashboardView.swift`、`Home/HomeView.swift` & `Shell/AdaptiveRootShell.swift`：在根壳层挂载全屏 Studio 5×7 点阵双锅炉待机看板，尊重 iPhone 18 Pro Max 灵动岛/底部指示条与 iPad 11" 横屏安全区；一旦触发 `BarStandbyPolicy.mustDismiss` 立即强制关闭并归还主界面告警/恢复横幅可见性。

## Safety & Performance Guardrails

- **安全告警零遮挡**：任何阻断级硬件告警（`0xBFFF`）、下行无响应、活跃/未落稳萃取（含左右物理拨杆被动萃取）或未确认恢复横幅均立即触发 `BarStandbyPolicy.mustDismiss == true`。
- **硬件写权限最小化**：`AppIntents` 绝不暴露加热、预热、启停萃取或急停，且 `SleepCoffeeMachineIntent` 在 Mock 模式、断连或任一门禁不满足时仅返回诚实拒绝文案。
- **1 MB 真机栈深与触控底线**：全部新增卡片/条带/覆盖层拆分扁平子视图并加 `.hoyiTypeBoundary()`；全部按钮/开关满足 `>= 48×48pt`；数字/ID 合理使用 `Text(verbatim:)`。

## Verification Boundaries

- **单测已验（macOS SwiftPM）**：`SingleShotScrubProjection`、`ShotHistoryFilterEngine`、`BarStandbyPolicy` 全部边界条件与格式化输出。
- **Mock / 双模拟器已验（iPad 11" + iPhone 18 Pro Max）**：`M6bExperienceUITests` 覆盖吧台看板横竖屏开关与触控尺寸、历史搜索与重置、全局触觉开关切换；Release `arm64` 栈深审计验证 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`。
- **待真机验收**：物理真机 Taptic Engine 触觉体感、Siri 语音与 iPhone Action Button 真实唤起 `AppIntents`、以及真实咖啡机 BLE 连接下的 `SleepCoffeeMachineIntent` 12 门禁休眠与待机看板实机告警自动退场。
