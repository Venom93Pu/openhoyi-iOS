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
