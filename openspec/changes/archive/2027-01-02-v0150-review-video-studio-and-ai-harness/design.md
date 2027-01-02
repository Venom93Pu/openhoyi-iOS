# Design: v0.15.0 复盘影像工作室、Tool Harness 2.0 与单杯独立会话

## 1. 架构总览与模块边界

本变更严格遵循纯 Swift 6 分层架构，零 BLE 写句柄、零第三方依赖、不改动 23 组 `PreferenceGroup` 与核心备份 Schema：

- **`HoyiData`**（纯 Foundation，无 UIKit/AVFoundation 依赖）：
  - `ExtractionSamplesProjection.compactColumnarTelemetry(points:maxSamples:)`：为单次复盘包生成紧凑 8 列（`tMs/p/mf/w/temp/sw/sf/bw`）列式遥测，保留首尾、首滴、峰压与通道尖峰点并按需均匀下采样，使 300–2000 点单杯全貌稳定控制在 `< 14 KiB`，同时 100% 保持既有 `extraction_samples` 12 列与 `maxOutputChars = 32_000` 契约不变。
  - `ShotReviewMomentExtractor`：无状态纯算法模块，从中文/英文 AI 点评、报告与对话中提取带上下文语义的 `ShotReviewVideoMoment`（`highlight`/`deviation`/`neutral`），并在已标定片段信息不足时回退至物理诊断与阶段标记锚点。
- **`HoyiAI`**（协议、工具编排与加密本地存储）：
  - `AiReadOnlyDataSource` 新增 `AiShotVideoReviewMetadata` 与默认返回 `nil` 的 `shotVideoReviewMetadata(shotId:)`，避免破坏任何现有测试桩。
  - `AiToolRegistry` 升级至 24 个本地工具（`deepseekOfficial` 25 个含 `web_search`），新增 `shot_review_dossier` 单次汇总工具并在 `extraction_history` 中将 `sinceMs`/`untilMs`/`updatedSinceMs <= 0` 归一化为 `nil`。
  - `AiChatEngine` 引入连续只读工具批量并发（`withTaskGroup`）及 `activeSessionScopeShotId` 单杯会话路由；`AiSessionStore` 扩展单杯独立加密槽与槽位发现能力；`AiProtocolHistory` 与 `PortableAiSessionSync` 支持全局/单杯会话及有界去 EXIF 预览图跨设备同步。
- **`HoyiPresentation`**（纯跨平台展示模型）：
  - `AiReportShareModels` 新增 `AiReportShareOptions.includeShotVideoKeyframes`（默认 `true`）、`AiReportPosterKeyframeSpec` 与 `selectPosterKeyframes(from:maxCount:)`（上限 4 帧，优先异常与亮点并兼顾时间分布）。
- **`HoyiApp`**（SwiftUI + CoreGraphics/AVFoundation 视图层）：
  - 历史视频播放器、HOYI.AI 对话气泡/证据条/片段复核弹窗/关键帧灯箱、1080px 长图关键帧渲染器与历史页内可展开原生 Markdown 报告阅读器。

## 2. 关键设计决策

### 2.1 Tool Harness 2.0：单次汇总、并发只读与零值归零
- **`shot_review_dossier` 单次基线**：单次调用原子返回 `shot`、`physicsDiagnostics`、`consistencyReport`（复用 `ShotConsistencyScorer` 单一真源）、`curveRecipe`、`beanDetail`、`telemetry`（紧凑列式）、`machineContext` 与 `shotVideo`（含 `timelineCalibrated` 与 `#1..#9` 标定秒数）。执行时同步将已读 `shotId`/`beanId`/`curveId` 登记至提案状态机，使后续 `propose_*` 草稿卡无需重复只读往返即可通过「先读后改」门禁。若存在 `selectedHistoryId`，严格校验单杯隔离边界。
- **`<= 0` 时间戳归一化**：OpenAI Responses 严格 JSON Schema 会将省略的可选整型填为 `0`。`executeExtractionHistory` 在入查询前统一将 `sinceMs`/`untilMs`/`updatedSinceMs` 中 `<= 0` 的值折叠为 `nil`，彻底消除 `untilMs=0` 误返零条的历史检索缺陷。
- **并发只读批处理**：`AiChatEngine` 在单轮返回多个 `toolCalls` 时，通过 `isParallelizableReadOnlyTool(_:)` 识别连续只读工具组（严格排除 `propose_*` 与 `present_curve_cards`）。完成预算与轮内去重预检后以 `withTaskGroup` 并发执行，按原始下标收集结果、顺序回放 `AiStreamEvent` 与 `toolPreviews`，并保证 Swift 6 严格并发零警告；任何提案工具保持原序严格串行。
- **精简提示词与标定视觉引导**：压缩 `AiPromptTemplates.buildSystemPrompt` 冗余重复描述，明确单杯复盘首调 `shot_review_dossier(shotId)`，仅在需 10Hz 窗口细节时再调 `extraction_samples`；同时在 `timelineCalibrated == true` 时指导模型引用与 `#1..#9` 拼图一致的精确秒数，未标定时严禁臆造时间对齐。

### 2.2 单杯独立加密会话、可视图证与跨设备同步
- **文件命名与 AAD 绑定**：全局槽保持 `slot-<slotSlug>.v1` 不变；单杯槽采用 `shot-<shotIdSlug>-<slotSlug>.v1`（`shotIdSlug` 为 `SHA256(shotId)` 前 16 位十六进制，且入口先过 `ExtractionSamplesProjection.isValidShotId` 阻断路径穿越）。AES-256-GCM AAD 在 `(profileId, credentialEpoch)` 基础上追加 `":shot:\(shotId)"`，确保密文既无法跨杯重放，也无法重放进全局槽。
- **删杯级联清理与跨端发现**：前缀 `shot-<shotIdSlug>-*.v1`（及对应 `.bak`）允许 `deleteSessions(forShotScopeId:)` 在无需枚举历史 `(profileId, modelId)` 的前提下一次性 O(files) 清理全部单杯密文，且逐项拒绝符号链接；同时通过槽位注册与目录枚举支持 `PortableAiSessionSync` 自动发现全部可读单杯会话。
- **跨端同步单杯会话与墓碑**：`PortableAiSessionRecord` 新增向后兼容的 `shotScopeId: String?`（自定义解码缺省为 `nil`，完全兼容旧版 `ai_sessions.json`）；槽键按 `shotScopeId == nil` 保持 `"\(profileId)::\(modelId)"`，非空时采用 `"\(profileId)::\(modelId)::shot::\(shotScopeId)"`。导出与导入经由现有 LAN / iCloud Drive / 原生私有 iCloud `ai_sessions.json` 通道双向拉平全局与单杯会话，接收端使用本机 `AiKeyStore` 主密钥 + `credentialEpoch` + 单杯 AAD 重新加密落盘，并对清空/删除的单杯会话生成并遵守删除墓碑。
- **有界去 EXIF 图证预览跨端同步**：
  - `AiTranscriptMessage.attachmentPreviews`（`[AiTranscriptAttachmentRef]`）使用 `decodeIfPresent ?? []` 向后兼容旧会话，本地密文仅存轻量引用、绝不嵌入 base64；
  - `PortableAiSessionSync` 导出时保留 `attachmentPreviews`，并将去 EXIF 压缩后的有界 JPEG 预览图（单张二进制 `<= 220 KB`）按 `attachment.id` 放入 `PortableAiSessionRecord.syncedAttachmentPayloads`，整体严格受 `CloudDriveSyncSpec.maxJsonFileBytes` 预算门禁控制（触近预算时优先淘汰最旧预览载荷）；
  - `PortableAiCanonicalMessage` 继续 100% 剥离原始 `AiInlineImagePayload` 提示词二进制（保持 `strippedImageCount` 语义不变），正文 API Key 正则与内联 `data:...;base64,...` 清洗规则保持 100% 完好；
  - 接收端严格校验 JPEG 魔数（`0xFF 0xD8 0xFF`）与大小上限（`<= 260 KB`），拒绝符号链接并以 `0o700` + `isExcludedFromBackup = true` 写入 `<sandbox>/ai/synced_previews/<id>.jpg`，再将导入后的 `AiTranscriptAttachmentRef.relativeMediaPath` 重写为该相对路径，使 iPad 与 iPhone 均可直接查看、缩放、保存和分享全部同步图证。

### 2.3 复盘影像工作室（时间轴锚点、原位慢放与灯箱）
- **严格时间提取与诚实退化**：`ShotReviewMomentExtractor` 仅在 `isTimelineCalibrated == true && clipDurationMs > 0` 时工作；未标定或无有效时长一律返回 `[]`。正则精确识别 `7.4s`/`14.2秒`/`0:14`/`12.5-15.0s` 等中英格式，负向过滤 `°C`/`bar`/`g`/`g/s`/`ml/s`/`%`/`1:2`/`ms`/`RPM`/`格` 等非时间单位；按 `videoTimeMs = shotElapsedMs - effectiveVideoStartOffsetMs` 严格检查落在 `[0, clipDurationMs]`（绝不 `clamp`）；`1,200ms` 窗口内按 `.deviation > .highlight > .neutral` 去重；AI 文本少于 2 个有效锚点时自动由物理诊断与阶段标记补足至最多 4 个。
- **历史时间轴联动**：`ShotVideoPlaybackPanelView` 在播放进度条上方/内部绘制可点击 AI 锚点图钉，播放或曲线横滑落入任意锚点 `±1.2s` 时在底部叠加单行实时诊断字幕；全程保留 UIKit `HorizontalChartScrubOverlay` 首帧让渡纵滑且不触发外部游标回环。
- **HOYI.AI 原位片段复核与灯箱**：点击对话证据条或已保存报告缩略图，可原位弹出 `0.5× ±2.0s` 局部循环慢放复核弹窗（自动定位至 `[videoTimeMs - 2000, videoTimeMs + 2000]` 并尊重 `displayRotationDegrees`），点击气泡内 3×3 拼图、同步预览图或用户照片附件即开 1-tap 可缩放灯箱；本地视频已淘汰或未标定时诚实隐藏/禁用而不展示残缺入口。

### 2.4 长图无底关键帧与历史原生报告阅读器
- **1080px 长图关键帧区块**：`AiReportShareWorkbenchView` 在关联萃取存在就绪且已标定本地视频时默认开启 `includeShotVideoKeyframes`；`AiReportPosterRenderer` 异步抽取最多 4 帧（应用 `preferredTransform` + `displayRotationDegrees` 正向旋转、压印时间戳与状态标签、零 EXIF），置于报告头部/曲线之间，整体高度继续严格受 `<= 16,000px` 防 OOM 上限约束。
- **历史页内原生 Markdown 阅读器**：`HistoryListAndDetailView` 的「已保存的 AI 分析报告」升级为默认折叠预览 + 页内可展开原生渲染（复用 `AiMarkdownContentView` / `AiMarkdownInlineTextView` 支持可选中文本与表格，无 API Key 亦可离线阅读），展开后附带本地无底图证缩略条，并提供清晰三按钮分流：
  1. **展开 / 收起**（页内原生阅读，不跳页）；
  2. **继续本杯对话**（直达 `shotScopeId == entry.id` 的单杯独立 HOYI.AI 会话，无需重贴上下文）；
  3. **导出长图**（打开 `AiReportShareWorkbenchView`）。

## 3. 隐私、沙盒隔离与同步红线

- **零硬件写权限**：上述所有新增工具、提取器、渲染器、弹窗与协调器扩展严禁持有 BLE 写句柄或调用任何控机命令。
- **沙盒物理隔离**：Live 与 Mock 的 `ai/`（含 `shot-*.v1` 与 `ai/synced_previews/`）与 `shot_media/` 保持 `0o700` + `isExcludedFromBackup = true` 且隔离于各自沙盒根目录下，Mock 模式零外网请求、零写入 `live/`。
- **跨端同步清晰白/黑名单**：
  - **允许跨端同步**：全局与单杯 AI 会话文本/墓碑（`ai_sessions.json`）、去 EXIF 有界预览图（`syncedAttachmentPayloads` 受 `maxJsonFileBytes` 严格封顶）与独立文本报告（`ai_reports.json`）；
  - **严格禁止跨端同步/入备份**：咖啡机密码与配对令牌、AI API Key（仅走独立可选共享 iCloud 钥匙串且默认关闭）、原始 MP4 视频（`shot_media/`）、原始未压缩 `AiInlineImagePayload` 提示词图像二进制与 `ai/` 本地加密目录（仍排除出 ZIP 备份）。

## 4. Universal 适配与真机 1 MB 栈深度防线

- **防栈溢出**：所有新增或扩展视图（时间轴锚点条、底部诊断字幕、原位慢放弹窗、关键帧灯箱、气泡图证缩略行、历史页内可展开 Markdown 报告卡）外层与复杂条件分区均包裹 `.hoyiTypeBoundary()`，确保 Release `arm64` 符号审计满足 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`。
- **Universal 布局约束**：全交互控件触控热区 `>= 48×48pt`；时间戳、计数、模型名等使用 `Text(verbatim:)` 与 `.monospacedDigit()`；禁止在 440pt 紧凑横屏与卡片内使用 `LazyVGrid`；可滚动编辑/复核 Sheet 严守 iPad 11" 横屏双栏与 iPhone 18 Pro Max 灵动岛/Home Indicator 安全区。

## 5. 验证边界

- **单测已验（SwiftPM `swift test`）**：`shot_review_dossier` 捆绑与作用域校验、`<= 0` 时间戳归一化、`compactColumnarTelemetry` 压缩率与里程碑保留、`withTaskGroup` 并发有序性、单杯加密槽与 AAD 防重放/级联删除、`PortableAiSessionSync` 单杯槽导出导入/墓碑/有界去 EXIF JPEG 预览图校验与预算裁剪/`AiInlineImagePayload` 剥离与 API Key 脱敏、`ShotReviewMomentExtractor` 双语提取/去重/拒伪单位/不截断/物理回退、`AiReportShareOptions.includeShotVideoKeyframes` 与 `selectPosterKeyframes`。
- **模拟器已验（双端 iPad 11" + iPhone 18 Pro Max）**：Mock 沙盒下的历史时间轴锚点与字幕、原位慢放弹窗与拼图灯箱、报告页内展开阅读与三动作分流、含无底关键帧长图预览与安全区/热区回归、Release `arm64` 栈审与公开安全审计。
- **待真机 / 真实 Key 验收**：真实多 Provider 线上 API 并发工具调用延迟、真机双端 LAN/iCloud 实时同步单杯会话与预览图、长图保存到真机系统相册授权流程、物理相机/无线伴侣实录无底视频的真机端到端校准复盘。
