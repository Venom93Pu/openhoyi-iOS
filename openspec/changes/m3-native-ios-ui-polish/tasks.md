# Tasks: M3 原生 iOS / iPadOS 界面精修

## 1. Track A: 设计系统基石（`HoyiPresentation` + `HoyiApp/Theme`）

- [x] 1.1 更新 `HoyiFontPolicy` 与 `HoyiTypography`：切换运行期 UI 字体至原生 `PingFang SC` + `SF Pro`（表盘与实时遥测数字通过 `fontDescriptor.withDesign(.rounded)` + `nil` 回退提供 `SF Pro Rounded` 与 `.monospacedDigit()`），保留 `uiFont(size:weight:language:)` 向后兼容签名（新增 `rounded: Bool = false` 以无缝兼容 `PosterCardRenderer`）；白名单字重确定性映射至标准命名常量（`300->.light`/`400->.regular`/`500->.medium`/`550->.semibold`/`700->.bold`）；新增 `.caption`（`12/17, 400`）与 `.metricHero`（`28/34, 700`）角色并在 `resolvePortraitSpec` 补齐 `case (28, 34):`（narrow `24/30`、portrait `26/32`）；在 `HoyiTypographyModifier` 接线 `resolvePortraitSpec` 并消除单行控件多余 `lineSpacing`；严禁删除字体文件或修改 `sync_upstream_assets.py` / `Config/Info.plist` / `HoyiFontPolicy.fontResourceName`/`fontSha256`；更新并运行 `swift test --filter LayoutAndThemePolicyTests`。
- [x] 1.2 新增 `HoyiSurfaceStyles.swift` 与 `StudioDotMatrixView.swift`：封装三层表面深度 Modifier（含照片壁纸护读与 `accessibilityReduceTransparency` 降级）、全量 `.continuous` 同心圆角、`HoyiHairlineDivider`（`1/displayScale`）、`HoyiGroupedSection`、6 类语义 `HoyiButtonStyle`（`makeBody` 内嵌私有 `View` 读 `@Environment(\.accessibilityReduceMotion)` 与 `hoyiTheme`；`.row` 禁缩放）、`HoyiMotion.microPress`（`timingCurve(0.23, 1, 0.32, 1, duration: 0.12)`，禁 `ease-in`）、仅绑定显式操作触发器的 `.sensoryFeedback` 辅助，以及纯 SwiftUI `Canvas` 5×7 LED 点阵渲染器 `StudioDotMatrixView`（Studio 启用 / Classic 回退 `SF Pro Rounded`）；运行 `swift test` 与 `xcodebuild` 验证 0 告警编译。

## 2. Track B: 通透壳层、首页 Bento 重塑与萃取驾驶舱

- [x] 2.1 重构 `AdaptiveRootShell.swift` 与 `PreheatShellStatusCard.swift`：注入 `hoyiIsPortrait` 与 `hoyiIsNarrow`（`fullWindowWidth < 500`）环境；Rail/顶栏/底栏启用 `.hoyiChromeMaterial`（保留外沿 `.ignoresSafeArea` 防灵动岛/Home Indicator 白缝）与 Hairline 分割线；单枚清晰 `MOCK` 徽章且省略宽屏 Rail 冗余顶栏；非紧凑 Rail 底部停靠 `PreheatShellStatusCard` + 固定高度 `84pt` 电子秤状态卡并保证 `preheat_rail_card` 高度/宽/`minY` 严格 `0pt` 差值；底栏维持 `TaskNavigationModel` 最多 6 Tab 与 `nav_bottom_*` ID，去笨重方框改为原生轻着色图标+标签（iPhone 18 Pro Max `1.1×` EN 不截断，iPad 竖屏单格 `<=112pt` 居中）。
- [x] 2.2 重塑 `HomeView.swift` 与 `BoilerTemperatureDialView.swift`：移除冗余的 `task_brew_machine_readings` 2×2 读数卡片；Studio 风格采用纯白/深色方圆仪表卡（5×7 LED 点阵温度 + 细热力进度条 + `.caption` `theme.pressure` 读数 + 底部 Level-2 灰槽 `− | 目标 | +` 严守原位回读零位移），Classic 风格保留精修圆形表盘；遥测失鲜指示（`>1500ms`）置于 `brew_dial_face` 之外；横屏采用 40/60 上半区 + 底部全宽 4 卡 `[A–D]` 预设条（粉彩字母徽章、完整曲线名不截断），竖屏采用居中单栏（`<=720pt`）+ `2×2` `[A–D]` 预设网格，完整保留全部 BLE 热修安全卡与 `home_*` ID。
- [x] 2.3 精修 `ExtractionView.swift`、`LiveExtractionCanvasChart.swift` 与 `ExtractionDynamicIslandView.swift`：4 实时指标卡片改无内框 Tonal + 锁定语义色条 + Studio 5×7 点阵 / Classic `.metricHero`；Canvas 曲线去硬方框改柔和虚线网格、分段垂直压力渐变底纹与 `.allScales` 宽图右缘防重叠实时数值胶囊；底部急停 Dock 启用 `.hoyiChromeMaterial`（保留 `.ignoresSafeArea(edges: .bottom)`）+ Hairline 与分级触觉反馈，保留 7 级灵动岛 `.continuous` 圆角、`0pt` 空闲高度与全部 BLE 热修门禁及 ID。

## 3. Track C: 三大工作台原生化（Curves / Beans / History & Comparison）

- [x] 3.1 重构 `CurvesM1PickerView.swift` 及 `Sources/HoyiApp/Curves/` 编辑器与导入分享页：横屏改为左 `360pt`（`compactHome` `300–310pt`）/ 右 `.infinity` Master-Detail（保障 iPad 13" 左栏 `dx=0.32` 滚屏）；保持 `curves_new_custom_button`/`curves_new_sequence_button`/`curves_import_button` 与作用域筛选直接可见；窄屏改为列表优先 + **Tab 内原位钻入 / 内联 `NavigationStack`**（禁用 `.sheet`，保障选中后底栏可达）；全量去内层 `1pt` 边框改 Tonal 子格与连续圆角，阶段列表融入 4 阶段色条。
- [x] 3.2 重构 `BeansWorkbenchView.swift` 与 `BeanEditorSheets.swift`：窄屏底栏模式下消除与 `topChromeBar` 的双顶栏重叠，统一单行工具条；升级豆单卡片与今日豆单 Morandi 柔和顶部色带卡片（深色低眩光适配、Studio 5×7 `D+NN` 烘后天数点阵徽章、「最后一杯」胶囊、6 段烘焙度条、隐藏空元数据字段与延迟备豆横幅）；表单 Sheet 升级为原生 Inset Grouped 节奏并保留全部 `beans_*` UITest ID。
- [x] 3.3 重构 `HistoryListAndDetailView.swift`、`DualShotComparisonView.swift` 与 `ShotShareWorkbenchView.swift`：列表行与统计格全面去套框、使用 `SF Pro Rounded` 等宽数字与 `.hoyiRow` 零缩放按压；`BrewJournal` inline 复盘收拢视觉层次；双杯对比精简 A/B 头部选择与 5 指标画布卡片材质，保留零插值与 `NET_SEGMENTS` 契约及全部 `history_*`/`comparison_*` ID。

## 4. Track D: 原生分组设置页与多端模拟器视觉回归验收

- [x] 4.1 重构 `AppSettingsM1View.swift`、`DeviceConnectionView.swift` 与 `MachineSettingsView.swift`：升级为 `HoyiGroupedSection`（iOS Inset Grouped 风格、外置小标题、单行图标+控件+内缩 Hairline 分割），宽屏**严格保留既有左右两栏控件归属**（兼容 UITest 左右栏滚屏），窄屏单栏居中 `<=720pt`，所有 `Toggle` 绑定 `.tint(theme.switchOn)`，保留壁纸实景预览、`PERMISSION_LOST` 常驻条与全部 `settings_*` UITest ID。
- [ ] 4.2 扩展 `UITests/HoyiAppUITests/` 并执行全量门禁验证：在 **iPad Pro 11-inch（横/竖）**、**iPad Pro 13-inch** 与 **iPhone 18 Pro Max（竖/横）** 跑通全量 Mock XCUITest（浅/深、中/英、`1.1×` 字号、照片壁纸、Reduce Transparency/Motion 抽检）并留存 Before/After 截图对账；运行 `swift test`、`xcodebuild` 双 Scheme（0 Swift 告警）、`openspec validate --all --strict --no-interactive`、`plutil -lint Config/Info.plist`、`python3 scripts/test_sync_upstream_assets.py` 与 `python3 scripts/audit_public_safety.py`（0 命中）。
