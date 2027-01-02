## ADDED Requirements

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
