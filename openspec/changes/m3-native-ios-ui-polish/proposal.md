# Proposal: M3 原生 iOS / iPadOS 界面精修（设计系统、通透壳层与首页重塑）

## Why
M1 与 M2 已完整落地协议逐字节对齐、硬件安全门禁、多段序列、豆仓账本、双杯对比与双向备份，但当前界面沿袭 Android Material 3 移植习惯：全仓存在 160 处 `1pt` `theme.border` 套框描边、373 处非连续圆角、152 处无按压与触觉反馈的 `.buttonStyle(.plain)`、`resolvePortraitSpec` 竖屏字阶未接线、Chrome 全实底缺乏通透材质、`HomeView` 左栏双表盘与 2×2 读数卡片信息完全重复，且 `Curves` / `Beans` / `Settings` 在 iPad 11 寸与 iPhone 18 Pro Max 上空间节奏欠佳。本变更在不降级任何硬件安全门禁与视觉不变量的前提下，将全应用升级为原生 Apple HIG 质感。

## What Changes
- **原生字体与排版体系升级**：将运行期 UI 字体由打包的 `NotoSansSC` 切换为 iOS / iPadOS 原生 `PingFang SC` + `SF Pro`（表盘与实时遥测主数值采用 `SF Pro Rounded` 等宽数字），完整保留独立三档应用字号（`0.9x/1.0x/1.1x`、隔离系统 Dynamic Type）、逻辑字重白名单（`300/400/500/550/700`）及既有资产同步脚本兼容性；正式接入 `HoyiFontPolicy.resolvePortraitSpec`（含新增 `.metricHero` 映射）并清理 `11pt` `.navBottomLabel` 滥用。
- **表面层级、连续同心圆角、按压态与触觉反馈**：以柔和表面深度、纯色调内嵌格与 `1/displayScale` Hairline 替代泛滥的 `1pt` 硬边框；全量采用 `.continuous` 同心圆角；统一语义 `HoyiButtonStyle` 按压反馈与频率受控的 iOS 17 `.sensoryFeedback` 触觉，同步适配 `accessibilityReduceMotion` 与 `accessibilityReduceTransparency`。
- **原生自适应壳层与首页/工作台重塑**：导航 Rail、顶底栏与萃取 Dock 启用原生 `Material` 通透材质（照片壁纸保留实底/高遮罩护读）；移除 `HomeView` 重复的 2×2 温压读数卡并升级表盘压力可读性与 Bento 布局；升级 `ExtractionView` 实时指标视觉主焦与曲线画布；统一 `Curves` 横屏 `360pt` Master-Detail 比例与窄屏 Tab 内钻入详情；消除 `Beans` 窄屏双顶栏；将 `AppSettingsM1View`、`MachineSettingsView` 与编辑 Sheet 升级为 iOS Inset Grouped 风格。

## Capabilities

### New Capabilities
- `m3-native-ios-ui-polish`: 覆盖原生系统排版（`PingFang SC`/`SF Pro`/`SF Pro Rounded`）、三层表面深度与连续同心圆角、语义按钮与触觉/动效频率门禁、通透自适应壳层与多端空间节奏、首页去重 Bento 仪表盘与工作台原生化精修。

### Modified Capabilities
- `m1-core-controller`: 更新 `Immutable Visual Semantics, Independent Typography, and Safety UI` 需求，将默认运行期 UI 字体明确为原生 iOS / iPadOS `PingFang SC` + `SF Pro`（保留全部不可变语义色、独立三档字号、字重白名单、`0pt` 预热卡几何、锅炉原位回读与安全禁 Toast 红线，且不破坏资产同步契约）。

## Out of Scope（Non-Goals）
- 新增业务协议、蓝牙状态机变更、备份 Schema 变更、Supvan 打印、AI / BeanShelf / Open MCP 能力。
- 破坏或放宽任一硬件安全门禁、不可变语义色、`>= 48×48pt` 触控热区、单 Target 自签边界或 `live/` / `mock-sandbox/` 隔离。
- 删除上游资产同步脚本中的字体校验或依赖 Mobbin MCP 外部联网的探索性单屏改版（留作后续可选单屏 `--explore` 迭代）。

## Impact
- 仅涉及 `HoyiPresentation`（排版角色、竖屏映射与表面策略）、`HoyiApp`（Theme、Shell、Home、Extraction、Curves、Beans、History、Devices/Settings）与对应单测/模拟器 UITest；保持单一 Universal Target，零第三方依赖引入。
