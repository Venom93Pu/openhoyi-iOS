# settings-grouped-navigation Specification

## Purpose
定义 OpenHOYI 设置页 5 分组信息架构与 Universal 双端自适应导航规范（iPad 横屏/宽屏 `268pt` 左侧边栏 + 单组滚动详情、iPhone 竖屏/窄分屏分组目录 + `NavigationStack` 二级页），确保全部既有设置控件完整保留、浅 SwiftUI 类型树与双端触控/安全区红线达标。

## Requirements

### Requirement: Five-Category Grouped Settings IA and Universal Adaptive Navigation
设置页 `AppSettingsM1View` SHALL 将原 17 张平铺卡片收敛为 5 个固定语义分组，并在每项展示实时状态摘要：`外观与显示`（`Appearance & Display`）、`吧台与音效`（`Bar & Sound`）、`HOYI.AI 顾问`（`HOYI.AI Advisor`）、`同步与备份`（`Sync & Backup`）、`系统与诊断`（`System & Diagnostics`）。宽屏/iPad 横屏（`decision.twoPaneAllowed == true`，即 `width >= 840pt && height >= 360pt`）MUST 对齐设备中心采用固定 `268pt` 左侧分组边栏 + 竖向细线 + 仅渲染当前分组的右侧滚动详情区；窄屏/iPhone 竖屏（含 iPhone 18 Pro Max `440×956pt` 与 `390×844pt`）MUST 展示 5 项分组目录并通过 `NavigationStack` 推入二级详情页，尺寸变化时平滑同步选中分组。

#### Scenario: iPad landscape renders 268pt sidebar and single active detail pane
- **GIVEN** 在 iPad 横屏或宽窗口（`decision.twoPaneAllowed == true`）进入设置页
- **WHEN** 用户在左侧 `268pt` 分组边栏依次点击 5 个分组
- **THEN** 右侧详情区 SHALL 仅渲染当前选中分组的卡片集合，切换即时响应且左侧边栏高亮状态与实时副标题摘要保持同步

#### Scenario: iPhone portrait uses grouped NavigationStack overview and reconciles selection on rotation
- **GIVEN** 在 iPhone 18 Pro Max 竖屏（`440×956pt`）或窄分屏打开设置页
- **WHEN** 用户点击「吧台与音效」推入二级详情页，再旋转至宽屏或返回目录
- **THEN** 窄屏下 MUST 展示 5 项分组概览并推入带返回按钮的二级详情页；旋转至宽屏时 SHALL 清空栈路径并保持「吧台与音效」处于选中态，不丢失上下文且不遮挡灵动岛与底部安全区

### Requirement: Settings Category Control Parity, Shallow Type Depth, and Safety Boundaries
5 分组重构 MUST 完整保留既有全部设置控件、独立字号「预览/应用」提交边界、23 组跨端 `PreferenceGroup` 零改动契约、Live/Mock 沙盒物理隔离与备份恢复忙态门禁，并保留跨页深链能力（如「设置 → HOYI.AI 顾问」直达设备中心 `.camera`，或设备中心快捷跳转设置分组）。全部交互控件 MUST 满足实测 `>= 48×48pt` 触控热区、固定小按钮组零 `LazyVGrid`、所有静态分区边界包裹 `.hoyiTypeBoundary()` 以通过 Release `arm64` 栈深审计（`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000`），且全量中英双语文案 MUST 自然清晰、零内部枚举词。

#### Scenario: All existing settings capabilities remain accessible with safe touch targets and shallow stack depth
- **GIVEN** 在 iPad 与 iPhone 双模拟器运行 `M2SettingsAndBackupUITests`、`M5bAiWorkbenchUITests`、`M6bExperienceUITests`、`M8ShotVideoCaptureUITests` 并执行 Release `arm64` 栈审
- **WHEN** 遍历 5 个分组中的外观壁纸、字号预览/应用、三种音效试听、HOYI.AI 开关、局域网/iCloud/ZIP 备份恢复及运行模式/诊断导出
- **THEN** 既有全部功能与安全门禁 SHALL 在对应分组内完整可用，所有控件满足 `>= 48×48pt` 且 Release `arm64` 栈审满足 `DEMANGLE_BAILOUTS = 0` 与 `MAX_DEMANGLED < 12,000`
