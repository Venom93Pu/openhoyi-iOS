# OpenHOYI iOS / iPadOS M6b 原生吧台交互与系统集成架构设计

> **文档状态**：M6b 交付设计基线（对应 OpenSpec 变更 `openspec/changes/m6b-native-ios-bar-experience/`）  
> **工程边界**：纯 Swift 6 严格并发 / SwiftUI 单 Target Universal 仓库（`TARGETED_DEVICE_FAMILY = "1,2"`，覆盖 iPad 11"/13" 横屏桌面中控与 iPhone 18 Pro Max 竖/横屏；零 App Extension、零 CloudKit、零新 Entitlement、零第三方埋点）  
> **明确排除项**：外接 **Magic Keyboard 键盘快捷键明确延后**；不新增第 24 组备份偏好；不开放快捷指令加热/萃取/急停写入。

---

## 1. 五大交付能力与分层拓扑

```mermaid
flowchart TD
    subgraph Pres["HoyiPresentation（纯值域 / macOS SwiftPM 全单测）"]
        P1["SingleShotScrubProjection\n历史单杯零插值原始探针 + 浮卡钳位"]
        P2["ShotHistoryFilterEngine\n多维搜索筛选 + Studio 汇总指标"]
        P3["BarStandbyPolicy\n安全强制退场 + 前景常亮 + AppIntents 话术"]
    end

    subgraph App["HoyiApp（单 Target Universal SwiftUI）"]
        A1["LiveExtractionCanvasChart (!isLiveMode)\n+ DualShotComparisonView 离散探针触觉"]
        A2["HoyiSurfaceStyles + AppSettingsM1View\n本机 openhoyi_haptics_enabled 全局触觉开关"]
        A3["HistoryListAndDetailView\n搜索框 + 多维筛选条 + 汇总栏"]
        A4["Intents/AppIntentLiveBridge + HoyiAppIntents\n4 项进程内 AppIntents + OpenHoyiAppShortcuts"]
        A5["BarStandbyDashboardView + HomeView + AdaptiveRootShell\nStudio 5×7 点阵双锅炉全屏待机看板"]
    end

    A1 --> P1
    A3 --> P2
    A4 --> P3
    A5 --> P3
```

---

## 2. 详细模块设计

### 2.1 单杯历史曲线无插值拖动探针（Slice 1）
- **纯值域算法（`Sources/HoyiPresentation/Chart/SingleShotScrubProjection.swift`）**：
  - 复用 `ChartScrubMath` 约定，对 `ShotPoint` 数组执行最近实测时间戳吸附，严格零插值、绝不跨 `beverageSegmentId` 拼接；
  - 即使设置开启 `1€ Filter` 展示平滑，探针浮卡仍读取 100% 原始实测压力、注水流速、液流速、水温、注水量、净液重（按 `.confirmed` / `.estimated` / `.rawScaleFallback` / `.none` 诚实标注来源）与左拨杆开度（仅 `leverAvailable == true`）；
  - `tooltipFrameOriginX(...)` 根据十字准线左右自动翻转并钳位在绘图区内部。
- **UI 接线（`Sources/HoyiApp/Extraction/LiveExtractionCanvasChart.swift`）**：
  - 保持现有调用签名 100% 源码兼容，新增默认参数 `scrubEnabled: Bool = true`；
  - 仅在 `!isLiveMode && scrubEnabled && !points.isEmpty` 挂载水平拖动手势、准线、高亮实测点与独立 `.hoyiTypeBoundary()` 浮卡/控制条（`history_chart_scrub_bar`、`history_chart_scrub_clear` `>= 48×48pt`），实时萃取模式（`isLiveMode == true`）零开销。

### 2.2 全局触觉总开关与离散探针触觉（Slice 1）
- **本机非备份存储**：使用 `UserDefaults.standard` 键 `"openhoyi_haptics_enabled"`（默认 `true`），严格不触碰 `AppBackupSpec` 23 组跨端备份契约。
- **全局门控**：在 `HoyiSurfaceStyles.swift` 为 `HoyiHapticKind` 补充 `.warning` 角色，并在 `HoyiHapticModifier` 内部通过 `@AppStorage("openhoyi_haptics_enabled")` 统一门控全应用所有触觉调用点；在 `AppSettingsM1View.swift` 右栏新增 `settings_haptics_toggle` 开关（`.hoyiTypeBoundary()`）。
- **离散触觉**：仅当单杯探针 `pointIndex` 或双杯对比 `scrubbedTimeMs` 切换到新实测索引时触发一次 `.selection` 触觉，禁止在连续拖拽手势每帧高频震动。

### 2.3 历史记录搜索、多维筛选与 Studio 汇总（Slice 2）
- **纯值域引擎（`Sources/HoyiPresentation/ShotHistoryFilterEngine.swift`）**：
  - 支持大小写不敏感去首尾空格子串搜索（曲线名、豆名、烘焙商、笔记正文）、精确豆种/曲线筛选、评分筛选（`liked=5` / `neutral=3` / `disliked=1` / `unrated=nil`）以及「仅看含笔记或 AI 点评」开关；
  - `summarize(_:)` 仅对匹配中的 `.ended` 且 `elapsedMs > 0` 记录计算均时，均液优先使用净液重并在回退至原始秤重时显式标记 `usesRawScaleFallback`。
- **正交组合（`Sources/HoyiApp/History/HistoryListAndDetailView.swift`）**：
  - 先应用 M5d `hideEmptyShots`，再应用 `ShotHistoryFilterEngine`；保留 M5d 既有全部无障碍标识（`history_filter_empty_toggle`、`history_show_all_empty_button`、`history_cleanup_empty_button`、`history_row_<id>` 等）；
  - 提取独立扁平子视图 `HistorySearchAndFilterStrip`（`history_search_field`、`history_filter_rating_menu`、`history_filter_bean_menu`、`history_filter_curve_menu`、`history_filter_notes_toggle`、`history_filter_reset_button`）与 `HistoryFilterSummaryStrip`（`history_summary_bar`），均加 `.hoyiTypeBoundary()` 与 `>= 48×48pt` 触控高度。

### 2.4 进程内 `AppIntents`（Slice 3）
- **零扩展单 Target 实现**：`Sources/HoyiApp/Intents/AppIntentLiveBridge.swift` 与 `HoyiAppIntents.swift`（均以 `#if canImport(AppIntents)` 保护）直接运行于 `HoyiApp` 主进程内，注册 `OpenHoyiAppShortcuts` 供 Siri、快捷指令与 iPhone Action Button 调用。
- **4 项安全意图与隔离红线**：
  1. `CheckBeanInventoryIntent`（`openAppWhenRun = false`）：严格只读 `StorageSandbox.live`（`DefaultBeanPreferenceStore` + `BeanInventoryStore` + `BeanMetadataStore` + `BeanCupEstimate`），绝不混读 `mock-sandbox/` 或写入磁盘；App 处于 Mock 模式时附带诚实提示。
  2. `GetLatestShotReviewIntent`（`openAppWhenRun = false`）：严格只读 `StorageSandbox.live` 最近一杯 `.ended` 萃取与 `ShotReviewAttemptsStore` 3 行 AI 点评；冷启动或 Mock 模式下直接无写入解析 `entries_v1.tsv` 与净液重 sidecar，绝不触发 `ShotHistoryStore.init` 恢复写盘。
  3. `OpenHoyiAdvisorIntent`（`openAppWhenRun = true`）：激活前台，通过 `AppIntentLiveBridge.shared.requestOpenAiLatestShot()` 路由至 `AdaptiveRootShell` 打开最近一杯 HOYI.AI 深入分析（冷启动时自动等待 `store.isBootstrapped` 后消费）。
  4. `SleepCoffeeMachineIntent`（`openAppWhenRun = false`）：仅在 `.live` 模式且活跃连接下复用与 Open MCP 完全一致的 12 项原始门禁快照（`LiveRuntimeBridge.remoteSleepGateSnapshot()`）及二次校验 `canAcceptRemoteSleepCommand()`，执行 `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`；Mock 模式、断连、预热中、萃取中、阻断告警或未确认恢复态一律拒绝并返回 `BarStandbyPolicy.formatSleepRefusal` 诚实说明。

### 2.5 Studio 工业风吧台待机看板（Slice 3）
- **布局与视觉（`Sources/HoyiApp/Home/BarStandbyDashboardView.swift`）**：
  - iPad 11"/13" 横屏与 iPhone 18 Pro Max 横屏采用双栏超大 5×7 LED 点阵（`StudioDotMatrixView(forceMatrix: true)`）冲泡/蒸汽双锅炉仪表面板 + 底部状态/豆仓条；iPhone 竖屏与窄屏采用纵向可滚动双仪表面板，严格避让顶部灵动岛与底部 Home Indicator，禁用 `LazyVGrid`；
  - 蒸汽仪表严格遵守 `0x80` 字节隔离（萃取中显示「萃取中暂停上报」而非伪造过期温度）；默认豆不足 1 杯时以暖金 `theme.tokens.warmGold` 高亮；
  - 底部安全操作栏提供受门禁保护的预热/取消预热、休眠及常驻退出按钮（`bar_standby_exit_button`，全部 `>= 48×48pt`）。
- **安全强制退场与前景防熄屏（`AdaptiveRootShell.swift` + `BarStandbyPolicy.swift`）**：
  - `BarStandbyPolicy.mustDismiss` 在任意阻断告警（`0xBFFF`）、下行无响应、活跃/未落稳萃取（含左右拨杆被动萃取）或安全恢复横幅出现时立即返回 `true` 并关闭看板；
  - 看板展示期间结合 `IdleTimerPolicy` 与 `keepScreenAwakeEnabled` 维持前景屏幕常亮，退出看板或切入后台立即交还 `store.syncIdleTimer()`。

---

## 3. 验证矩阵与诚实边界

| 验证层级 | 覆盖范围 | 验收结论口径 |
|---|---|---|
| macOS SwiftPM 单测 | `M6bSingleShotScrubTests`、`M6bShotHistoryFilterTests`、`M6bBarStandbyAndIntentsTests` 及全仓 8 个测试 Target | 单测已验 |
| iOS Simulator 编译与双模拟器 XCUITest | `xcodebuild`（含 `AppIntents` 元数据提取）+ iPad 11" / iPhone 18 Pro Max 双端 `M6bExperienceUITests` | Mock / 模拟器已验 |
| Release `arm64` 栈深审计与公开安全审计 | `audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS=0`、`MAX_DEMANGLED<12000`）+ `audit_public_safety.py` | 构建与安全审计已验 |
| 真实硬件 & 系统级联调 | 真机 Taptic Engine 手感、Siri / Action Button 唤起 `AppIntents`、真实咖啡机 BLE 12 门禁休眠与待机看板告警自动退场 | **待真机验收** |
