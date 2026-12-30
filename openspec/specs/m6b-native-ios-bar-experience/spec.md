# m6b-native-ios-bar-experience Specification

## Purpose
规范 OpenHOYI iOS / iPadOS（M6b）的原生吧台与交互体验升级：单杯历史曲线无插值原始实测点拖动探针、历史记录关键词搜索与多维筛选及 Studio 汇总、本机非备份全局触觉总开关与探针离散触觉、纯进程内安全 AppIntents（Siri / 快捷指令 / Action Button，不新增 Extension 也不暴露高危控机）、以及支持安全事件即时强制退场的 Studio 工业风吧台待机看板（明确延后 Magic Keyboard 快捷键）。全部硬件安全门禁、23 组跨端备份契约与单 Target Universal 自签边界保持 100% 守恒。

## Requirements

### Requirement: Single-Shot Historical Curve Raw Scrub Probe
历史单杯曲线图表（`LiveExtractionCanvasChart` 且 `isLiveMode == false`）SHALL 支持通过 `SingleShotScrubProjection` 水平拖动吸附至最近实测 `ShotPoint`，MUST 展示 100% 原始未平滑实测数值（不受 `1€ Filter` 展示平滑影响且严禁跨 `beverageSegmentId` 插值），并明确标注净液重确认/估算或原始秤重来源；实时萃取图表（`isLiveMode == true`）MUST 保持零拖动手势开销。

#### Scenario: Scrubbing snaps to raw observed sample without interpolation
- **WHEN** 用户在历史详情单杯曲线上拖动至任意时间戳且展示平滑处于开启状态
- **THEN** 探针吸附到最近实测 `ShotPoint`，浮卡显示该点未平滑原始压力/流速/温度与诚实液重来源标签，清除按钮（`>= 48×48pt`）可一键退出探针态。

### Requirement: History Search, Multi-Dimensional Filter, and Studio Summary
历史记录页 SHALL 提供与 M5d 空记录隐藏正交的关键词搜索（`history_search_field`）及评分、豆种、曲线、笔记/AI 点评多维筛选（`ShotHistoryFilterEngine`），并在任一筛选激活且命中记录非空时通过 `history_summary_bar` 展示命中杯数、均时、均液（优先净液重）与好评数，同时保留 M5d 既有全部无障碍标识与操作行为。

#### Scenario: Combined search and facet filter updates summary and supports clean reset
- **WHEN** 用户在历史列表输入关键词或选择评分/豆种/曲线筛选条件
- **THEN** 列表在 M5d 可见记录基础上执行二次过滤并更新 Studio 汇总栏；命中为空时展示独立「清除筛选」按钮而不破坏 M5d 空记录恢复入口。

### Requirement: Local-Only Global Haptics Toggle and Discrete Scrub Haptics
应用 SHALL 通过本机非备份 `UserDefaults` 键 `openhoyi_haptics_enabled`（默认 `true`，严禁修改 23 组 `AppBackupSpec`）全局门控所有 `.hoyiHaptic` 触觉反馈，在设置页右栏提供 `settings_haptics_toggle` 开关，并在历史单杯与双杯对比拖动探针跨越不同实测索引时触发离散 `.selection` 触觉。

#### Scenario: Disabling global haptics suppresses feedback without altering backup schema
- **WHEN** 用户在设置页关闭 `settings_haptics_toggle` 后执行按钮点击或曲线拖动
- **THEN** 全应用触觉修饰器停止触发系统触觉且 23 组跨端备份结构保持完全不变（真实触感需真机验收，开关状态在双模拟器 XCUITest 与单测验证）。

### Requirement: In-Process Safe AppIntents with Strict Live Isolation and 12-Gate Sleep
应用 MUST 以单 Target 纯进程内方式提供 4 项 `AppIntents` 及 `OpenHoyiAppShortcuts`（零 App Extension、零 CloudKit、零新 Entitlement）：`CheckBeanInventoryIntent` 与 `GetLatestShotReviewIntent` MUST 严格只读 `StorageSandbox.live` 且绝不混读或写入盘文件；`OpenHoyiAdvisorIntent` 激活前台打开最近一杯 AI 分析；`SleepCoffeeMachineIntent` MUST 仅在活跃 `.live` 模式且通过 12 项原始门禁与 `LiveRuntimeBridge.canAcceptRemoteSleepCommand()` 时执行 `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`，严禁暴露加热/萃取/急停，Mock 或阻断态返回诚实拒绝文案。

#### Scenario: Conservative sleep intent refuses in Mock or blocked live states
- **WHEN** 用户经 Siri、快捷指令或 Action Button 触发 `SleepCoffeeMachineIntent`，而应用处于 Mock 模式、断连或任一 12 项硬件门禁未通过
- **THEN** 意图绝不发送任何蓝牙写命令，并经 `BarStandbyPolicy.formatSleepRefusal` 返回明确诚实的拒绝说明（真实 Siri/Action Button 唤起与真机休眠待真机验收）。

### Requirement: Studio Bar Standby Dashboard with Mandatory Safety Preemption
应用 SHALL 提供全屏 Studio 5×7 点阵双锅炉吧台待机看板（`bar_standby_dashboard`），适配 iPad 11" 横屏双栏与 iPhone 18 Pro Max 竖/横屏灵动岛与底部安全区，遵循 `0x80` 蒸汽遥测隔离、`<1` 杯暖金高亮与 `IdleTimerPolicy` 前景常亮，并由 `BarStandbyPolicy.mustDismiss` 在任意阻断告警（`0xBFFF`）、下行无响应、活跃或物理拨杆萃取及安全恢复横幅出现时 MUST 立即自动关闭，且全部按钮满足 `>= 48×48pt` 与 `.hoyiTypeBoundary()` 栈深防护。

#### Scenario: Blocking safety condition immediately dismisses Bar Standby Dashboard
- **WHEN** 吧台待机看板处于展示状态期间出现阻断告警、下行无响应、主动或左右拨杆被动萃取、或未确认安全恢复横幅
- **THEN** `AdaptiveRootShell` 依据 `BarStandbyPolicy.mustDismiss == true` 立即关闭看板，绝不遮挡硬件安全告警或恢复操作（双模拟器验证开闭/尺寸，真机 BLE 告警联调待真机验收）。

### Requirement: Deferred Scope Guard for Magic Keyboard Shortcuts
本里程碑 MUST 明确排除外接 Magic Keyboard 键盘快捷键实现与绑定，避免引入未批准的桌面快捷键行为或干扰文本输入焦点。

#### Scenario: No Magic Keyboard shortcut commands are registered in M6b
- **WHEN** 检查 M6b 交付代码与根视图修饰器
- **THEN** 仓库不包含新增外接键盘快捷键注册，相关能力继续作为未来可选排期延后处理。
