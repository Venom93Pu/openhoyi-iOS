# Proposal: M6b Native iOS/iPadOS Bar Experience

## Why

完成 M5 全栈生态与 M6a BLE 复同步 / MetricKit 诊断加固后，iPad 横屏桌面中控与 iPhone 随手吧台使用场景仍存在五项高频原生交互缺口：
1. 历史单杯曲线图表仅可静态浏览，缺少与双杯对比一致的无插值实测点拖动探针；
2. 历史萃取列表超过几十杯后缺少关键词搜索、多维筛选（豆种/曲线/评分/笔记与 AI 点评）及命中汇总指标；
3. 全局触觉反馈缺少总开关，且单杯/双杯拖动探针缺少离散步进触觉；
4. 缺少面向 Siri / 快捷指令 / iPhone Action Button 的纯进程内原生 `AppIntents`（查豆仓余量、读最近一杯 AI 点评、直达 HOYI.AI 及安全休眠）；
5. 缺少远距离可读的 Studio 工业风全屏吧台待机看板。

## What Changes

- **单杯历史曲线拖动探针（`HoyiPresentation` + `HoyiApp`）**：新增 `SingleShotScrubProjection` 纯值域吸附与浮卡钳位算法；在 `LiveExtractionCanvasChart`（仅 `isLiveMode == false`）接入水平拖动探针、十字准线与 100% 原始未平滑实测值浮卡（严格区分净液重确认/估算/原始秤重）。
- **历史记录搜索、多维筛选与汇总（`HoyiPresentation` + `HoyiApp`）**：新增 `ShotHistoryFilterEngine`，在 `HistoryListAndDetailView` 中叠加与 M5d 空记录过滤正交的搜索框、评分/豆种/曲线/笔记筛选条与单行 Studio 汇总栏。
- **全局触觉总开关与探针触觉（`HoyiApp`）**：以本机非备份 `UserDefaults` 键 `openhoyi_haptics_enabled`（默认 `true`）统一门控全应用触觉修饰器，在设置页右栏提供开关，并在单杯/双杯探针切换实测索引时触发离散 `.selection` 触觉。
- **进程内 `AppIntents`（`HoyiPresentation` + `HoyiApp`）**：新增 `BarStandbyPolicy`、`AppIntentLiveBridge` 与 4 个安全意图（`CheckBeanInventoryIntent`、`GetLatestShotReviewIntent`、`OpenHoyiAdvisorIntent`、`SleepCoffeeMachineIntent`）及 `OpenHoyiAppShortcuts`。
- **Studio 工业风吧台待机看板（`HoyiPresentation` + `HoyiApp`）**：新增 `BarStandbyDashboardView` 全屏覆盖层与首页入口按钮，适配 iPad 11" 横屏与 iPhone 18 Pro Max 竖/横屏安全区，接入常亮防熄屏并在任意安全风险发生时由 `BarStandbyPolicy.mustDismiss` 立即自动退场。

## Non-Goals / Out-of-Scope

- **明确延后 Magic Keyboard 键盘快捷键**：本里程碑不引入外接键盘快捷键绑定。
- **严禁新增任何 App Extension / Widget / Live Activity Target**、不增新 Entitlement、不接 CloudKit、不引入第三方埋点。
- **严禁修改 23 组跨端备份枚举 `PreferenceGroup`**：触觉总开关仅存本机非备份 `UserDefaults`。
- **严禁通过快捷指令暴露加热、启停萃取或急停写操作**：仅开放复用 12 门禁保守休眠路径的 `SleepCoffeeMachineIntent`。

## Impact

- 保持单 Target Universal 个人自签配额（`TARGETED_DEVICE_FAMILY = "1,2"`）与全部硬件安全红线（固件 `1.1.3`–`1.1.6`、`0xBFFF`、`0x80` 蒸汽隔离、`F_FULLFSYNC`、`UNKNOWN` 禁重发）100% 不变。
- 所有新增 SwiftUI 静态分区均采用 `.hoyiTypeBoundary()` 与 `>= 48×48pt` 触控目标，守住真机 1 MB 主线程栈深预算。
