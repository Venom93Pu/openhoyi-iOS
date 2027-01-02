# ai-report-long-image-share Specification

## Purpose
规范 AI 分析报告高清长图渲染引擎（`AiReportPosterRenderer`，1080px 宽动态高且 `<= 16000px` 防 OOM、CoreText 富文本 Markdown 排版无原始符号残留、瓷白/深黑双主题）与双向可选组合分享工作台（AI 报告分享工作台可选附带 6+1 萃取曲线/豆种品鉴/粉饼状态/署名，历史曲线分享页可选向下延展附带 AI 分析报告），并遵守 `>= 48×48pt` 热区、无 `LazyVGrid`、`Text(verbatim:)`、`.hoyiTypeBoundary()` 与 iPad / iPhone 18 Pro Max 安全区底线。

## Requirements

### Requirement: High-Resolution Dynamic-Height AI Report Long-Image Renderer
`AiReportPosterRenderer` SHALL render `1080px`-wide dynamic-height PNG long images in Porcelain or Obsidian themes, capping height (`<= 16000px`) to prevent OOM while keeping fixed semantic curve colors. It MUST format Markdown headings, bold text, lists, tables, and rules via CoreText/`NSAttributedString` without raw syntax markers, support optional curve, bean/tasting, puck diagnostics, and signature blocks, and provide plain-text export without hardware side effects.

#### Scenario: Long-image renderer formats Markdown and optional shot sections within safe bounds
- **WHEN** `AiReportPosterRenderer` renders a multi-section Markdown analysis report with optional 6+1 curve, bean/tasting card, puck summary, and signature enabled
- **THEN** the output PNG SHALL have `1080px` width and bounded height `<= 16000px`, zero raw `**` or `###` Markdown markers in formatted text, intact semantic pressure/flow colors, and valid plain-text export (unit-tested and verified on dual simulators)

### Requirement: Bidirectional Optional Combined Sharing Between AI Reports and Shot History
`AiReportShareWorkbenchView` SHALL provide async preview, full-screen scroll view, PNG `ShareLink`, Photos save, text copy, and optional curve/bean/puck/signature toggles (with recent-shot picker when unbound). `ShotShareWorkbenchView` and `PosterCardRenderer` SHALL offer an optional toggle appending an AI report below the shot poster. All entries MUST preserve `>= 48x48pt` targets, `.hoyiTypeBoundary()`, `Text(verbatim:)`, zero `LazyVGrid`, and iPad/iPhone 18 Pro Max safe areas.

#### Scenario: Shot share workbench optionally appends associated AI analysis report
- **WHEN** a user opens `ShotShareWorkbenchView` for a shot that has an auto review or persisted AI analysis report and toggles "附带 AI 分析报告" on iPad or iPhone 18 Pro Max
- **THEN** `PosterCardRenderer` SHALL extend the shot poster downward seamlessly with the selected formatted report while preserving `>= 48x48pt` controls and safe areas (Photos album permission flow marked for on-device acceptance)

#### Scenario: AI chat bubble and shot review card open report share workbench with optional shot binding
- **WHEN** a user taps share on an assistant analysis bubble or shot detail review card and toggles optional curve or puck sections
- **THEN** `AiReportShareWorkbenchView` SHALL prefill the focused shot when present or let the user attach a recent shot, re-render asynchronously without blocking UI, and never trigger BLE writes or hardware control

### Requirement: Optional Calibrated Bottomless Video Keyframes in 1080px AI Report Long Image
`AiReportShareOptions` SHALL 新增 `includeShotVideoKeyframes: Bool`（关联萃取具备就绪已标定本地视频时默认开启，否则自动隐藏/禁用），并通过 `selectPosterKeyframes` 选取最多 4 个高价值标定时刻（优先 `.deviation` 与 `.highlight` 并兼顾时序）。`AiReportPosterRenderer` MUST 按 `displayRotationDegrees` 正向抽帧并压印秒数与标签渲染进 `1080px` 瓷白/深黑长图，严格维持 `<= 16000px` 高度防 OOM、去 EXIF、零跨端视频泄露与零硬件副作用。

#### Scenario: Long-image share defaults keyframes ON for calibrated local video and renders up to 4 rotated frames
- **GIVEN** 一杯具备就绪已标定本地无底录像（含 `displayRotationDegrees = 90`）与 AI 分析报告的历史记录
- **WHEN** 用户打开 `AiReportShareWorkbenchView` 检查默认开关并生成高清长图，随后关闭开关重新渲染
- **THEN** `includeShotVideoKeyframes` SHALL 默认为开启并在 `1080px`（`<= 16000px`）长图中渲染最多 4 张正向旋转、带秒数标签的无底关键帧且不含 EXIF；关闭开关后长图立即隐藏关键帧区块（单测与双端模拟器验证，相册写入权限标为待真机验收）

#### Scenario: Shot without ready calibrated video omits keyframe block while preserving bounded 1080px poster rendering
- **GIVEN** 关联萃取无本地录像、录像处于下载失败态或未完成时间轴标定
- **WHEN** `AiReportShareWorkbenchView` 与 `AiReportPosterRenderer` 准备并渲染报告长图
- **THEN** 界面 MUST 不伪造无底关键帧区块或错位秒数，长图其余 Markdown、6+1 曲线与署名排版 SHALL 正常渲染且保持 `1080px` 宽与 `<= 16000px` 高

### Requirement: History Saved AI Reports In-Place Expandable Native Markdown Reader and Three-Action Controls
历史详情页「已保存的 AI 分析报告」SHALL 升级为页内可展开原生 Markdown 阅读器（复用 `AiMarkdownContentView` 支持可选中文本、标题与表格，并在存在本地已标定录像时展示可交互无底图证缩略条，无 API Key 亦可离线阅读）。每条报告卡 MUST 清晰分离三类动作：「展开/收起」、「继续本杯对话」（路由至对应 `shotScopeId` 单杯独立会话）与「导出长图」（进入分享工作台），并严守 `>= 48×48pt`、`Text(verbatim:)`、`.hoyiTypeBoundary()`、无 `LazyVGrid` 与 iPad 11"/iPhone 18 Pro Max 安全区。

#### Scenario: Saved AI report expands inline with native selectable Markdown, tables, and local video evidence thumbnails
- **GIVEN** 某杯历史记录存在至少一条持久化或跨端同步的 `AiAnalysisReport`（含 Markdown 表格与标题），运行于 iPad 11" 横屏或 iPhone 18 Pro Max 竖屏
- **WHEN** 用户点击该报告卡的「展开」控件
- **THEN** 卡片 SHALL 在当前历史详情页内原位展开渲染原生可选中 Markdown 与表格（零原始 `**`/`###` 语法残留），有本地已标定录像时同步展示无底图证缩略条且不强跳长图工作台

#### Scenario: Three-action separation routes Expand, Continue Shot Chat, and Export Long Image cleanly without API key lockouts
- **GIVEN** 设备处于有或无配置 AI API Key 状态，用户浏览历史详情页已保存 AI 报告卡
- **WHEN** 用户分别点击「展开/收起」、「继续本杯对话」与「导出长图」
- **THEN** 「展开/收起」与「导出长图」SHALL 在零 API Key 下完整离线可用；「继续本杯对话」SHALL 携带当前 `shotId` 路由进入该杯独立加密会话且不污染全局会话；全部按钮满足 `>= 48×48pt`、`.hoyiTypeBoundary()` 与安全区零遮挡且绝不触发 BLE 写入
