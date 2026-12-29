# Design: M3 原生 iOS / iPadOS 界面精修

## Context
M1 与 M2 已建立稳定的零 UI 内核（`HoyiProtocol`/`HoyiSession`/`HoyiData`/`HoyiPresentation`）及单 Target Universal SwiftUI 壳层（`HoyiApp`）。对 M2 主线源码（`Sources/HoyiApp` 与 `Sources/HoyiPresentation`）的量化审计发现，当前 UI 层存在明显的跨平台移植噪声：160 处 `theme.border` `1pt` 描边、373 处默认圆弧 `RoundedRectangle`、152 处无反馈 `.buttonStyle(.plain)`、0 处触觉反馈、仅 1 处 `Material`、0 处 `resolvePortraitSpec` 调用以及 `HomeView` 温压读数重复展示。本设计在不改动业务状态机、数据格式、资产同步脚本或硬件安全契约的前提下，分四条无文件冲突轨道完成系统性 Apple HIG 原生化重构。

## Goals / Non-Goals

**Goals:**
- 以原生 `PingFang SC` + `SF Pro` + `SF Pro Rounded`（tabular digits）取代运行期加载的打包中文字体，改善中英混排与仪器数字锐度，同时 100% 维持 `0.9x/1.0x/1.1x` 独立字阶、`300/400/500/550/700` 逻辑字重白名单以及上游资产脚本兼容性。
- 建立集中式 SwiftUI 设计系统组件层（`HoyiSurfaceStyles.swift` / `HoyiButtonStyles.swift` / `HoyiMotionPolicy.swift`），系统性消除「万事套框（Everything's a Card / Wireframe Borders）」与「无反馈按压」反模式。
- 精细校准 **iPad Pro 11-inch (`1194×834` / `834×1194`)**、**iPad Pro 13-inch** 与 **iPhone 18 Pro Max (`440×956` / `956×440`)** 的视觉比例、导航材质、表单分组与信息密度。
- 完整保留 M1/M2 所有 `accessibilityIdentifier` 契约、Settings 双栏控件归属与单测基准色，实现零回归迁移。

**Non-Goals:**
- 不改变 `TaskLayoutMetrics` 的核心导航/双栏断点（Rail: `!portrait && width >= 600pt`, `80..104pt`；Two-Pane: `width >= 840pt && height >= 360pt`）。
- 不改变 4 阶段曲线色、4 实时指标色、告警/急停红及 Studio 基准 `page`/`surface`/`primary` Hex。
- 不删除字体资产文件，不修改 `scripts/sync_upstream_assets.py`、`scripts/test_sync_upstream_assets.py`、`Config/Info.plist`（`UIAppFonts`）或 `HoyiFontPolicy.fontResourceName`/`fontSha256`。
- 不引入 iOS 18+/26+ 独占编译门槛（保持 `IPHONEOS_DEPLOYMENT_TARGET = 17.0` 完整兼容）。

## Decisions

### 1. 原生系统字体家族、字重映射与海报/脚本向后兼容
- **决策**：`HoyiTypography` 运行期改用 `UIFont.systemFont`（iOS 自动为中文解析 `PingFang SC`、为西文解析 `SF Pro`），并为表盘温度与实时数值提供 `.rounded` 变体（通过 `UIFont.systemFont(ofSize:weight:).fontDescriptor.withDesign(.rounded)` 派生并保留 `nil` 回退）+ `.monospacedDigit()`。
- **字重映射（适配 `PingFang SC` 离散静态字重与跨平台编译）**：策略层白名单 `HoyiFontPolicy.allowedWeights = [300, 400, 500, 550, 700]` 保持 100% 锁定；运行期映射到标准命名常量：`300 -> .light`、`400 -> .regular`、`500 -> .medium`、`550 -> .semibold`（确保 `550` 在 `PingFang SC` 静态字重体系下明确区分于 `500`，且兼容 `#else` macOS `Font.Weight`）、`700 -> .bold`。SF Symbols 图标字重统一使用标准 `.regular`/`.medium`/`.bold`，与文本逻辑字重白名单职责清晰隔离。
- **调用方与资产脚本向后兼容**：保留 `HoyiTypography.uiFont(size:weight:language:)` 向后兼容签名（新增 `rounded: Bool = false` 默认参数），使 `PosterCardRenderer.swift`（直接调用 `uiFont` 并追加 `kMonospacedNumbersSelector`）零编译改动即可同步切至原生 `PingFang SC`+`SF Pro`；保留 `noto_sans_sc_variable.ttf`、`NotoSansSC-OFL.txt`、`Config/Info.plist` `UIAppFonts`、`sync_upstream_assets.py` 及 `HoyiFontPolicy.fontResourceName`/`fontSha256` 原样不动，确保 M1 Req 1 与全部脚本单测零回归。
- **排版修复**：在 `AdaptiveRootShell` 中注入 `hoyiIsPortrait` 与 `hoyiIsNarrow`（确定式 `fullWindowWidth < 500`）环境变量，使 `HoyiTypographyModifier` 真正调用 `HoyiFontPolicy.resolvePortraitSpec`；新增 `.caption`（`12pt/17pt, 400`）与 `.metricHero`（`28pt/34pt, 700`, rounded）角色，并在 `resolvePortraitSpec` 中补齐 `case (28, 34):`（narrow `24/30`，portrait `26/32`）；单行控件与按钮角色不叠加多余 `lineSpacing`。

### 2. 三层表面深度 + `.continuous` 同心圆角 + `1/displayScale` Hairline
- **决策**：保留 `HoyiDesignMetrics` 与 `HoyiThemeTokens` 公开常量不破坏单测，在 `HoyiApp/Theme/HoyiSurfaceStyles.swift` 新增派生样式层：
  - **Level 0（页面底布）**：`theme.page` / `theme.homePage`（壁纸激活时透明）。
  - **Level 1（主卡片 / 分组容器）**：`RoundedRectangle(cornerRadius: 18, style: .continuous)`（兼容 `cardRadius` 语义）；浅色模式配柔和双层质感（`theme.surface` + 极轻 `0.5pt` 半透明边 `theme.border.opacity(0.45)` + 低弥散微影 `black.opacity(0.045), radius: 8, y: 2`）；深色模式用 `theme.surface` + `0.5pt` 极淡内描边 `Color.white.opacity(0.07)`（无外黑影）；照片壁纸激活时提升表面不透明度至 `0.95` 护读。
  - **Level 2（卡片内嵌子格 / 次级输入底槽）**：`RoundedRectangle(cornerRadius: 12, style: .continuous)`（同心内角视觉协调），**严禁套 `1pt` 描边**，仅用柔和色调填充（浅色 `theme.page`，深色 `theme.card` / `Color.white.opacity(0.06)`；输入框保 `0.5pt` 极轻定位轮廓）。
  - **告警/警告语义容器**：唯一允许保留高辨识度语义描边（`theme.alarm` / `theme.warningBorder`, `1.25pt`）+ 语义实底，强化安全层级对比。
  - **分割线**：统一封装 `HoyiHairlineDivider`，使用 `1.0 / displayScale`（2x 为 `0.5pt`，3x 为 `0.33pt`）配 `theme.border.opacity(0.65)`。

### 3. 语义按钮样式、频率门禁动效与分级触觉反馈
- **决策**：定义 `HoyiButtonStyle`（`.primary` / `.tinted` / `.subtle` / `.destructiveFilled` / `.destructiveTinted` / `.row`）替代全部裸 `.buttonStyle(.plain)`；`makeBody` 内嵌独立私有 `View` 结构体读取 `@Environment(\.accessibilityReduceMotion)` 与 `@Environment(\.hoyiTheme)`：
  - 按钮按下反馈：`scaleEffect(0.975)` + `opacity(0.86)`，曲线严格采用 `Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)`（强 ease-out，禁用 `ease-in`）；列表行（`.row`）严禁缩放，仅底色高亮（避免 `native-slop` #13 Squish Reflex）。
  - 动效频率门禁：高频操作（Tab 切换、设置开关）**零弹性位移/零横向滑页**；中频操作（按压、选行、过滤切换）`<=150ms`；低频操作（Sheet、面板展开）`.spring(duration: 0.32, bounce: 0.15)`；数值跃迁使用 `.contentTransition(.numericText())`。
  - 触觉分级（`.sensoryFeedback`）：仅绑定显式用户操作计数器/触发器（严禁绑定 10Hz 遥测或滚动偏移）——锅炉 `±1°C`/筛选切换用 `.selection`；快选槽位/加热开关/去皮/备豆用 `.impact(flexibility: .soft)`；开始萃取/预热用 `.impact(weight: .medium)`；急停用 `.impact(weight: .heavy)`；安全阻断报错用 `.error`。
  - 无障碍降级：同步响应 `accessibilityReduceMotion`（关闭缩放与位移，仅保留颜色/透明度）与 `accessibilityReduceTransparency`（所有 `Material` 退回实心 `theme.surface`）。

### 4. 通透自适应壳层与多端页面空间校准
- **决策**：
  - **Chrome 材质与边缘安全区**：`AdaptiveRootShell` 的 Rail、顶栏、底栏与 `ExtractionView.bottomActionDock` 启用 `.hoyiChromeMaterial(photoWallpaper:)`（`.regularMaterial` 叠加低透明 `theme.surface`，响应 `accessibilityReduceTransparency` 退回实底，照片壁纸维持高对比 scrim），且必须在对应外沿保留 `.ignoresSafeArea(edges: ...)` 以杜绝灵动岛或 Home Indicator 边沿白缝；Mock 模式下保留单枚清晰的 `MOCK` 徽章，消除重复全宽横幅并省略宽屏 Rail 无全局横幅时的冗余顶栏。
  - **`PreheatShellStatusCard` 零差值守卫与宽屏 Rail 电子秤状态卡**：升级 `.continuous` 圆角与 `0.5pt` 轻边时，`.standby` 与 `.warming` 两态的高度（`128/82`）、内边距、边框宽度与阴影必须严格相等（`0pt` 几何差值）；非紧凑宽屏 Rail 将 `PreheatShellStatusCard` 与固定高度（`84pt`）的电子秤状态卡共同停靠于 Rail 底部，保证 `preheat_rail_card.minY` 跨状态与跨页始终 `0pt` 偏移。
  - **iPad 11" 竖屏（`834×1194pt`）与 iPhone 6-Tab 取舍**：单栏主视图统一套用 `.hoyiReadableContentWidth(720, enabled: isPortrait && !decision.twoPaneAllowed)` 居中；底栏保留支持最多 6 Tab（对齐 `TaskNavigationModel` 且允许隐藏 `Beans`/`Scale` 至核心 4 Tab，保留全部 `nav_bottom_*` ID；iPhone 18 Pro Max `440pt` 每格 `~69pt`、`390pt` 每格 `~61pt` 均 `>=48pt`），去除笨重外框改为原生轻着色图标+标签并核验 `1.1×` EN 不截断，iPad 竖屏单格限宽 `<=112pt` 居中分布。
  - **Home v2 Bento、5×7 点阵仪表与 `[A–D]` 预设卡**：新增纯 SwiftUI `Canvas` 5×7 LED 圆形点阵渲染器 `StudioDotMatrixView`（支持 `0-9 . : - — D + ° C %` 与 `.accessibilityLabel`，Studio 样式启用，Classic 自动回退 `SF Pro Rounded` 等宽数字）。移除左栏冗余的 `task_brew_machine_readings` 2×2 卡片；横屏采用 40/60 上半区（左：OpenHOYI 标题与当前曲线 Hero 卡片含内槽波形、冲煮主按钮、预热/去皮及行内电子秤状态；右：并排双锅炉仪表卡与紧凑功能栏）+ 底部全宽 4 卡 `[A–D]` 预设条（粉彩字母徽章、完整曲线名不截断、`1.5pt` 选中描边），竖屏采用居中单栏 + `2×2` `[A–D]` 预设网格；锅炉卡内压力读数统一升级为 `.caption`（`12pt`, `500`, `theme.pressure`），遥测失鲜提示（`>1500ms`）置于 `brew_dial_face` 之外，严格守护原位回读 `±0.5pt` 断言；萃取驾驶舱画布升级虚线网格、柔和压力面积渐变与宽屏右缘防重叠实时数值胶囊。
  - **今日豆单 Morandi 卡片精修与列表主题身份刷新**：`BeansWorkbenchView` 今日豆单模式采用 5 色 Morandi 柔和顶部色带（约 38% 卡片高度，深色模式低眩光暗化）、Studio 风格 5×7 `D+NN` 烘后天数点阵徽章、余量不足两杯时的「最后一杯」胶囊、6 段烘焙度指示条，并自动隐藏空元数据字段，完整保留 `beans_*` ID 与延迟备豆横幅；同时为 `Beans`/`Curves`/`History` 列表容器绑定显式模式与外观身份（绕过 iOS 26 `LazyVStack` 跨分支/主题缓存冻结）。
  - **Fritsch–Carlson 单调三次样条曲线平滑（`MonotoneCubicSpline`）**：在 `HoyiPresentation` 新增与上游 `LiveChartGeometry.kt` 数学对齐的单调三次埃尔米特样条构造器及单测，统一接入实时萃取画布（含压力渐变填充）、历史回放、双杯对比、首页/曲线库预览与分享海报 5 处绘制；仅在连续有效段内做 C¹ 三次贝塞尔平滑，严格保证零过冲、无伪造极值且跨缺失采样/断档段依旧严格断开零插值。
  - **Curves / Beans / Settings 节奏与 UITest 兼容**：
    - `CurvesM1PickerView` 横屏采用左 **`360pt`**（`compactHome` `300–310pt`）/ 右 `.infinity` Master-Detail（确保 iPad 13" 下 UITest `dx=0.32` 滚动稳定落在左栏内）；保持 `curves_new_custom_button`/`curves_new_sequence_button`/`curves_import_button` 与作用域筛选直接可见（不折进隐藏 Menu）；窄屏改列表优先 + **Tab 内原位钻入 / 内联 `NavigationStack`**（严禁使用遮挡底栏的 `.sheet`，保证 `selectCurve90C()` 选中后可直接点击底部 `brew` Tab）。
    - `BeansWorkbenchView` 窄屏底栏模式下消除与 `topChromeBar` 的双顶栏重叠，保留单行紧凑工具条。
    - `AppSettingsM1View` 与 `MachineSettingsView` 升级为视觉对齐 iOS `.insetGrouped` 的分组列表，且在宽屏双栏下**严格保持既有左右栏控件归属**（左栏：沙盒/外观/壁纸/字号；右栏：语言/反馈/备份/导航/常亮/诊断），确保双栏滚屏 UITest 零回归；所有原生 `Toggle` 绑定 `.tint(theme.switchOn)`。

## Risks / Trade-offs
- **[风险] 去除 `1pt` 边框后在浅色 Studio/照片壁纸下卡片边界变模糊** → [缓解] 浅色实底用微阴影 + `0.5pt` 半透明描边双保险，照片壁纸激活时提升表面不透明度（`0.95`）并保留 `0.5pt` 清晰边缘，在模拟器浅/深/照片壁纸三态逐屏截屏复核。
- **[风险] 按钮或表单结构调整导致 M1/M2 `HoyiAppSimulatorSmokeTests` 定位失效** → [缓解] 冻结全部既有 `accessibilityIdentifier`、控件角色与 Settings 左右栏归属，`Curves` 窄屏禁用 `.sheet` 钻入，并在 Track D 全量回归三端模拟器 UITest。
- **[风险] `HomeView` 移除 2×2 读数卡后压力读数偏弱** → [缓解] 将表盘内压力读数提升至 `.caption`（`12pt`, `500`, `theme.pressure`）并在表盘卡片顶栏提供失鲜徽章，既消除重复又提升远距辨识度。
