# Proposal: v0.15.0 复盘影像工作室、Tool Harness 2.0 与单杯独立会话

## Why
当前 HOYI.AI 单杯深度复盘存在四类体验与效能瓶颈：
1. **工具链高频往返与零值误筛**：单杯复盘需串行调用多次只读工具，原始 10Hz 采样易触及 `32,000` 字符分页上限，且 OpenAI Responses 严格模式将缺省可选整型参数填为 `0`，导致 `extraction_history(untilMs: 0)` 返回空列表；
2. **会话串台、图证黑盒与跨端断点**：全部单杯复盘共用全局会话槽易互相污染，已发出的 3×3 无底拼图与照片在聊天气泡中仅显示「附带 N 个附件」无法点开复核，且单杯会话与可视图证未在 iPad/iPhone 间同步；
3. **文字结论与无底录像脱节**：AI 提及的关键秒数无法直接联动回看对应片段，历史视频时间轴缺少 AI 诊断锚点与实时字幕，长图分享也不含无底关键帧；
4. **已保存报告阅读入口割裂**：历史详情页点击已保存 AI 报告直接跳长图导出工作台，缺少页内原生 Markdown 阅读与继续单杯追问的分流入口。

## What Changes
- **Tool Harness 2.0（`HoyiData` + `HoyiAI`）**：新增单次汇总只读工具 `shot_review_dossier`（合入紧凑列式遥测 `compactColumnarTelemetry`、物理诊断、一致性评分、配方、豆档案、机况与视频标定秒数）、`extraction_history` 将 `<= 0` 时间戳过滤归零为 `nil`、连续只读工具批量并发执行（提案工具保持严格串行）及精简系统提示词。
- **单杯独立加密会话、可视图证与跨端同步（`HoyiAI` + `HoyiApp`）**：`AiSessionStore` 与 `AiChatEngine` 支持按 `shotScopeId` 落盘独立加密文件 `shot-<shotIdSlug>-<slotSlug>.v1`（绑定单杯 AAD，删杯级联清理）；`AiTranscriptMessage` 新增向后兼容 `attachmentPreviews` 供气泡内一键放大；`PortableAiSessionSync` 同步全局与单杯会话（含墓碑与接收端本地重加密）以及去 EXIF 有界 JPEG 预览图（`<sandbox>/ai/synced_previews/<id>.jpg`，受 `CloudDriveSyncSpec.maxJsonFileBytes` 预算约束），经 LAN / iCloud Drive / 原生私有 iCloud 拉平跨端体验。
- **复盘影像工作室（`HoyiData` + `HoyiApp`）**：新增纯 Swift `ShotReviewMomentExtractor`（中英时间戳严格提取 + 非时间单位过滤 + 物理锚点回退 + 未标定诚实返回空），在历史播放器提供可点 AI 锚点与 `±1.2s` 底部诊断字幕，在 HOYI.AI 提供原位 `0.5× ±2.0s` 片段回看弹窗、1-tap 关键帧拼图灯箱及标定秒数视觉提示词引导。
- **报告长图无底关键帧与历史原生报告阅读器（`HoyiPresentation` + `HoyiApp`）**：`AiReportShareOptions` 新增 `includeShotVideoKeyframes`（有就绪已标定本地视频时默认开启），在 `1080px`（`<= 16000px`）长图中渲染最多 4 张校准正向无底关键帧；历史页「已保存的 AI 分析报告」升级为页内可展开原生 Markdown 阅读器（可选中文字与表格、局部图证缩略图），清晰分离「展开/收起」「继续本杯对话」「导出长图」三动作。

## Non-Goals / Out-of-Scope
- 不引入任何 BLE 硬件控制/直写权限、第三方云视觉/分析 SDK 或第 24 组备份偏好。
- 不跨端同步咖啡机密码、配对令牌、原始 MP4 录像（`shot_media/`）与未压缩 `AiInlineImagePayload` 提示词原始图；AI API Key 仍严格受可选共享钥匙串开关控制且不入 `ai_sessions.json`。
- 不破坏现有 23 个本地只读/提案工具的 Wire 契约、`extraction_samples` 12 列分页格式或全局会话 `slot-<slug>.v1` 兼容性。

## Impact
- **受影响模块**：`HoyiData`、`HoyiAI`、`HoyiPresentation`、`HoyiApp` 及对应单测/双端模拟器 UI 测试。
- **规格变更**：增量扩展 `m5b-hoyi-ai-advisor`、`shot-video-capture-and-ai-review`、`ai-report-long-image-share`。
- **安全与门禁**：保持零硬件写句柄、Mock/Live 物理隔离、`.hoyiTypeBoundary()` 栈深度红线、iPad 11" 与 iPhone 18 Pro Max 安全区及 `>= 48×48pt` 热区。
