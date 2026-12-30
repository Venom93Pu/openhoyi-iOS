## Context

M5a 已落地并归档，仓库现拥有纯 Swift 6 多模块拓扑（`HoyiProtocol`、`HoyiSession`、`HoyiDiagnostics`、`HoyiData`、`HoyiPresentation`、`HoyiBluetooth`、`HoyiApp`），且在 `Sources/HoyiData/DomainBridge/` 落成了 `DomainReadOnlyQuery`、`ExtractionSamplesProjection`（固定 12 列兼容 `v5`）、`DomainProposalModels`、`DomainCurveProposalValidator`、`DomainActionProposalValidator`、`DomainEditorDraftTokens`（含 `invalidateAll()`）以及原子故障闭锁的 `ShotReviewAttemptsStore`（读写 `files/ai_automatic_shot_review_attempts_v1.json`）。经用户终审拍板采用**方案 3（四协议原生多 Provider 架构）**，动因与非目标见 `proposal.md`。

## Goals / Non-Goals

**Goals:**
- 新增零第三方网络/LLM SDK 的纯 Swift 6 SwiftPM 目标 `HoyiAI` 与 `HoyiAITests`，并列依赖 `HoyiData`（复用 `DomainBridge/` 与 `ShotReviewAttemptsStore`），与 `HoyiBluetooth` 及未来 M5c `HoyiNetwork` 零编译耦合。
- 构建统一规范层（`AiCanonicalTurnRequest` / `AiStreamEvent` / `AiToolCall` / `AiToolResult`）与 4 个原生线协议适配器（`deepseekOfficial`、`openAICompatible`、`anthropicNative`、`geminiNative`），共享全部本地工具、4 类防 ABA 草稿提案、200k 无损压缩与自动 3 行单杯点评。
- 在 `HoyiData` 补齐 `StorageSandbox.aiDirectory`（`0700` + `isExcludedFromBackup = true`）与 `AppBackupSpec.excludedArtifacts`（补 `"ai/"`），将多 Provider Profile 非敏感配置落盘 `<root>/ai/provider_profiles_v1.json`，按 Profile 隔离 Keychain 槽位并保持 Android 23 组 ZIP 备份零破坏。
- 提供 `AiProviderCapabilities` 能力矩阵优雅降级（`web_search` 仅 `deepseekOfficial` 暴露；文档提取按 Provider 路由至 DeepSeek `/v1/tools/ocr` 付费确认条或 Apple 原生离线 `LocalDocumentTextExtractor`），完善 `AppBackupEngine.restoreBackup` 并发取消/重载与全离线 4 协议 `AiMockDemoEngine`。
- 保持单 Target Universal 6 项主导航不变，交付双栏/全屏 HOYI.AI 工作台、顶栏 Provider+Model 切换胶囊、多 Profile 管理与测试连接页、历史 3 行点评卡与萃取 `0pt` 状态点，全量扁平化满足 Release `arm64` 栈深度门禁。

**Non-Goals:**
- 严禁向 `HoyiAI` 传入 `LiveRuntimeBridge`、`GattQueue`、`ExtractionController` 或任何可写 Store 引用；4 类协议均严禁直接控机或静默落盘。
- 不实现 M5c `HoyiNetwork`（BeanShelf LAN / Open MCP）、方向 4 打印机或任何第三方 RUM/埋点/HTTP·LLM SDK。
- 不新增第 24 组 `PreferenceGroup`；`/files` 保持受控隔离客户端默认不开放聊天上传。

## Decisions

1. **统一规范层 + 四协议原生适配器拓扑（零第三方 SDK）**
   - **决策**：在 `Sources/HoyiAI/Transport/` 建立规范消息与流事件契约（`AiCanonicalTurnRequest`、`AiStreamEvent`、`AiToolCall`、`AiToolResult`、`AiProviderWireAdapter`）及 4 个纯 Swift 6 原生适配器，由 `AiChatEngine`、`AiContextCompactor`、`AiToolRegistry` 与 `AutomaticShotReviewController` 统一消费：
     1. **`deepseekOfficial`（默认，100% 对齐上游）**：硬编码 4 个官方 HTTPS 端点（`/chat/completions`、`/v1/tools/search`、`/v1/tools/ocr`、隔离 `/files`），`Authorization: Bearer`，模型目录 `deepseek-flash`（视觉）/ `deepseek-v4-pro`（纯文本，绝不探测 `GET /models` 或静默降级），携带 `thinking: enabled` + `reasoning_effort` + `safety_check: high`，严格校验单 `choice[0]`、合法 `finish_reason` + 精确 `data: [DONE]`。
     2. **`openAICompatible`（通用 OpenAI 兼容）**：内置预设（OpenAI 官方 / OpenRouter / 硅基流动 / 阿里百炼 / Kimi / 智谱 / 局域网 Ollama-LM Studio + 自定义），支持用户配置 `baseURL`、`modelId`、`supportsVision`、`supportsReasoningEffort`、`allowLocalNetworkHTTP` 与 Keychain `apiKey`（仅显式启用局域网 HTTP Ollama/LM Studio 时允许空 Key）；标准 Chat Completions SSE（`tools`、`tool_calls` 分片连续下标拼装、兼容 `delta.reasoning_content` 与 `delta.reasoning`、`image_url` data URI、`finish_reason` + `[DONE]` 严格校验）。
     3. **`anthropicNative`（Anthropic Claude 原生 Messages API）**：默认 `https://api.anthropic.com/v1/messages`（可选自定义 HTTPS Base URL），请求头 `x-api-key` + `anthropic-version: 2023-06-01`；完整状态机校验 `message_start` / `content_block_start`（`text`/`thinking`/`tool_use`）/ `content_block_delta`（`text_delta`/`thinking_delta`/`signature_delta`/`input_json_delta`）/ `content_block_stop` / `message_delta` / 强制终结 `message_stop`（缺 `message_stop` 或遇 `error` 失败闭锁）；`AiReasoningEffort` 映射为 `thinking.budget_tokens`（保障 `max_tokens > budget_tokens`，压缩与自动点评关闭 thinking），原生 `base64` 图片块与 `tool_use`↔`tool_result` 往返（保留 thinking `signature`）。
     4. **`geminiNative`（Google Gemini 原生 GenerateContent SSE）**：默认 `https://generativelanguage.googleapis.com/v1beta/models/<model>:streamGenerateContent?alt=sse`（可选自定义 HTTPS Base URL，`model` 严校 `[A-Za-z0-9._-]{1,128}`）；**API Key 严格仅走请求头 `x-goog-api-key`，严禁拼入 URL query 防日志与错误泄露**；解析 `candidates[0].content.parts`（`text`、`thought: true` 思考增量、`functionCall`↔`functionResponse`、`inlineData` 图片、`usageMetadata`）、`thinkingConfig` 映射自 `AiReasoningEffort`，拒答优先拦截 `promptFeedback.blockReason` 及 `SAFETY`/`RECITATION`/`PROHIBITED_CONTENT`，要求有效终结 `finishReason`（`MAX_TOKENS` 转 `AiPartialCompletion` 零工具执行，缺终结原因失败闭锁）。
   - **备选方案**：仅支持 OpenAI 兼容层或引入第三方聚合 SDK → **否决**，OpenAI 兼容层无法保真 Claude 原生 `thinking`/`tool_use` 与 Gemini 原生 `thought`/`functionCall` 语义，且第三方 SDK 违背零外部依赖与全链路安全审计红线。

2. **统一传输安全、SSRF 防线与错误零泄露（`AiSafeTransport` & `AiEndpointPolicy`）**
   - **决策**：全部 4 类协议强制复用 `URLSessionConfiguration.ephemeral`（禁 Cache/Cookie/CredentialStorage、TLS 1.2+、`httpAdditionalHeaders = nil`）+ `URLSessionTaskDelegate` 无条件 `willPerformHTTPRedirection -> nil` 禁止任意重定向（防止 `Authorization`/`x-api-key`/`x-goog-api-key` 随 `3xx` 泄漏）。
   - **SSRF 与明文防线**：`deepseekOfficial` 精确匹配 4 个硬编码 HTTPS URL 不可改；自定义 Base URL 强制 `https://`、禁 userinfo/query/fragment、默认拒绝 loopback/RFC1918 及一切 link-local 云元数据地址（`169.254.0.0/16`、`169.254.169.254`、`fe80::/10`、`0.0.0.0`、`::`）；**仅** `openAICompatible` 显式勾选 `allowLocalNetworkHTTP` 时允许 `http://` 访问 `localhost`/`127.0.0.1`/`::1`/RFC1918 私网/`.local`，严禁公网明文 HTTP 与任何 `169.254.169.254` 等元数据地址。
   - **零泄露与重试**：凭证明文仅在通过 `keyStillCurrent()` + `sendPermit()` 后注入请求头并由 `memset_s` 擦除临时缓冲；HTTP `!= 400` 读取 0 字节直接映射（`401/403 -> .auth`、`402/429 -> .rateLimit`、其余 `-> .network`）；仅 HTTP `400` 在 `<= 2s` / `<= 4,096 B` / 嵌套 `<= 16` 内映射到闭集 `AiProviderReason`/`AiProviderParameter`；敏感类型全脱敏 `CustomStringConvertible`；`AiDiagnosticRecorder` 仅向 `TraceStore` 写闭集事件；仅写前连接失败允许最多 5 次 `1/2/4/8/16s` 退避，进入写边界或收到任意 HTTP 状态码永不重试（OCR/上传/自动点评零重试）。

3. **沙盒物理隔离、按 Profile 隔离 Keychain、零破坏 23 组备份与 `epoch`/`revision` 瞬断**
   - **决策**：`StorageSandbox` 新增 `aiDirectory`（`<root>/ai/`，`0o700` + `URLResourceValues.isExcludedFromBackup = true`）并纳入 `allSubdirectories`；`AppBackupSpec.excludedArtifacts` 补录 `"ai/"`（保留既有跨端明细）。
   - **多 Profile 存储边界**：非敏感 Profile 配置落盘 `<root>/ai/provider_profiles_v1.json`（含 `protocolKind`、`baseURL`、`modelId`、能力开关、`activeProfileId`、`shotReviewProfileId`，严禁包含 API Key），**绝不新增第 24 组 `PreferenceGroup`**，保证 Android 23 组备份、`files/ai_automatic_shot_review_attempts_v1.json` 与 `prefs/ai_reasoning.json` 100% 互通。
   - **按 Profile 独立 Keychain 与瞬断**：Live 复用 `KeychainCredentialVault(service: "io.openhoyi.ipad.live")`（`AfterFirstUnlockThisDeviceOnly` + `kSecAttrSynchronizable = false`），为每个 Profile 分配独立键 `ai.provider.<profileId>.api_key.v1`（默认 DeepSeek 槽对齐 `deepseek.api_key.v1`），另存 `ai.session.master_key.v1`、`ai.attachments.master_key.v1`、`ai.auto_shot_review.grant.v1`；Mock 使用内存 `InMemoryCredentialVault` 绝不读 Live Keychain。凡切换 Provider/Model/Base URL 或保存/删除任意 Profile Key，均在锁内递增进程级 `revision: UInt64`、轮换非备份偏好 `"ai_credentials_v1"` 的 `epoch` UUID，锁外秒断所有在途请求并使全部待确认提案与 `CompletionShotReview` 票据失效。加密会话（`<root>/ai/session/ai_current_session_v1`，AES-256-GCM + `epoch` AAD，`<= 32 MiB`）与附件仓在密文缺主密钥时故障闭锁，须经 `preserveUnreadable()` 隔离回读校验成功方可新开会话。

4. **能力矩阵优雅降级（`AiProviderCapabilities`）与双轨文档文字提取**
   - **决策**：
     - **`web_search`**：仅 `deepseekOfficial` 声明并执行 `/v1/tools/search`（`<= 4` 次/轮，公网 `http/https` 过滤，超限可恢复 `search_budget_exhausted`）；其余 3 类 Provider 自动不向模型声明 `web_search`，仍完整拥有 15 个本地只读查询、`present_curve_cards`（`writes: false`）与 4 类防 ABA 草稿提案工具。
     - **图片视觉**：严格依据当前 Profile `supportsVision`（DeepSeek Pro 与关闭视觉的自定义 Profile 在输入区禁用图片入口且发送边界拒含图请求，绝不静默切模型）；所有图片（JPEG/PNG/WebP + iOS HEIC/HEIF 转码）经 `ImageIO`/`CoreGraphics` 拒动图、降采样 `<= 3200px / 6 MP`、零保留 EXIF/GPS/IPTC/XMP、二分输出 JPEG `<= 1 MiB`。
     - **文档文字提取**：所有 PDF/DOCX/PPTX（`<= 10 MiB`，拒 `.doc/.ppt`）先过本地容器与 ZIP 炸弹校验（`<= 512` 项、文件名 `<= 256` 无路径穿越、解压 `<= 32 MiB` 且 `<= 200×`）落加密仓（零网络）：
       - `deepseekOfficial`（云端 OCR 模式）：保留底部自然中文付费确认条，确认后**先持久化 `AiOcrRecord(.inFlight)` 再发 `/v1/tools/ocr`**（通用名 `document.<ext>`），中断/重启收敛 `.unknown` 严禁自动重发，`.incomplete` 阻止自动发送；
       - 其余 3 类 Provider（以及用户可选免费本地模式）：调用 **`LocalDocumentTextExtractor`**（原生 `PDFKit` 文本层 + 扫描页 `Vision` `VNRecognizeTextRequest` 中英文识别 + 纯 Swift `zlib`+`XMLParser` 提取 DOCX/PPTX 正文），0 费用全离线产出 `<= 1 MiB` `.ocrText` 加密副本后再计入 200k 上下文预算发往当前模型。

5. **200k 无损压缩、15/16 零直写工具与 4 类防 ABA 提案（复用 `HoyiData/DomainBridge/`）**
   - **决策**：`AiContextCompactor` 以保守估算 `32 + (ascii+1)/2 + nonAscii`（图 `1024`、文本/OCR `size+512`，取 `max(local, reportedIn+reportedOut)`）在达 `>= min(200_000, profileWorkingBudget)` 或协议 `>= 75%`（`3 MiB`/`32,768` 条）或内联图 `>= 6 MiB` 时触发，保留最近 1 轮原文、超大历史工具输出（`> 2048` 字符）占位省略回退，调用当前同 Provider/Model 单次无工具摘要（`thinkingEnabled = false`, `max_tokens: 2048`, `60s`），核验 `<= 12,000` 字符并原子 checkpoint 后继续；失败抛 `.compactFailed` 绝不静默删历史或重试。
   - 4 类草稿提案（单轮 `<= 1` 曲线 + `<= 2` 动作每域至多 1 张，总待确认 `<= 2`，统一返回 `{"status":"awaiting_editor","saved":false}`）全部经 `HoyiData/DomainBridge/` `DomainCurveProposalValidator`（含 `transcribe_screenshot` 重复键扫描 + `sourceAttachmentId` 校验 + schema 3 映射与双秤态 `StartPolicy`）、`DomainActionProposalValidator`（25 字段豆基线 / `defaultCurveId` / `> 2.0 bar` 通道警示 / `selectedHistoryId`）与 `DomainEditorDraftTokens` 打开原生编辑器手动保存。

6. **多 Provider 自动单杯点评与 `AppBackupEngine.restoreBackup` 并发屏障**
   - **决策**：`AutomaticShotReviewController` 使用当前激活 Provider/Model（`deepseekOfficial` 默认 `deepseek-flash`，亦支持在管理页指定独立点评 Profile）对确认无中断 `ENDED` 且采样落盘后的萃取执行单次无工具请求（无插值抽稀 `<= 96` 实测点，绝不发笔记/豆名/粉重/曲线名/ID，`thinkingEnabled = false`，`max_tokens: 350`，`45s`，`<= 32 KiB`，零重试），联网前同步 `ShotReviewAttemptsStore.reserve(shotId)` 落盘 `PENDING` 永不重放，严格校验 3 槽单行 JSON（每槽 `1..115` 合 `<= 360` 不截断）落盘 `files/ai_automatic_shot_review_attempts_v1.json`。双门控授权（`prefs/ai_automatic_shot_review_setting_v1.json` + Keychain Grant）在双撤销失败时置 `revocationUnconfirmed` 常驻红警。
   - **备份恢复互斥**：`AppShellStore.restoreBackup(from:)` 在执行 `AppBackupEngine.restoreBackup` 前同步调用 `aiCoordinator.prepareForBackupRestore()`（取消全部在途点评/对话/压缩/OCR 并阻止晚到回写，同步清理 `DomainEditorDraftTokens.shared.invalidateAll()`、`AiProposalSessionCoordinators.cancelAll()`、`CompletionShotReview.invalidate()`），恢复后执行 `reloadAfterBackupRestore()` 重载 `ShotReviewAttemptsStore`、`publishRetained` 与 `PreferenceGroup.aiReasoning`。

7. **4 协议离线 `AiMockDemoEngine` 与 Universal 6-Tab 浅类型树 UI**
   - **决策**：Mock 沙盒默认运行全离线 `AiMockDemoEngine`（0 外网、0 费用、物理隔离 `mock-sandbox/` 与 `InMemoryCredentialVault`），内置 4 套预置演示 Profile（DeepSeek / OpenAI 兼容 / Claude 原生 / Gemini 原生），完整走通 4 协议切换、流式思考、15/16 工具差异、`supportsVision` 门禁、4 类提案进 Mock 原生编辑器保存、DeepSeek 云端 OCR 确认条与本地离线提取对比以及合成 3 行自动点评。
   - **UI 与 1 MB 栈安全**：保持 6 项顶层导航不变；工作台顶栏紧凑呈现当前 Provider+Model 切换胶囊（支持一键切换多 Profile 与进入管理页）+ 思考强度胶囊；管理页支持新增/编辑/测试连接/删除多组 Profile（只写 Keychain `SecureField` 切后台清空、显式粘贴）；`AiSettingsSectionCard` 落位于 `AppSettingsM1View` 左栏最底部（`chartDisplayCard` 后）确保双栏 UITest 0 回归；曲线提案复用压蓝/流青 `CurveStageSparklineView`，历史详情内嵌 `AiAutoShotReviewCardView`，萃取页工具钮 6pt 状态点（`0pt` 尺寸不变式）；长对话 `LazyVStack` 绑显式 `.id(...)`，全量新视图扁平拆分并施加 `.hoyiTypeBoundary()`，满足 Release `arm64` 栈审计（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）。

## Risks / Trade-offs

- **[Risk] 4 种线协议（尤其第三方 OpenAI 兼容中转、Anthropic thinking `signature`、Gemini `functionCall`/`thought`）在真实服务存在边角差异** → Mitigation：为 4 类协议各自建立完备 `URLProtocol` 契约单测矩阵，严格校验终结帧与工具 JSON 完整性，拒答与不完整流一律保守收口；同时将 4 类真实 Provider API Key 端到端联网与 OCR 实测标为「待真机/真实 Key 验收」。
- **[Risk] 自定义 Base URL 与局域网 Ollama/LM Studio 放行 HTTP 引入 SSRF 或明文泄密风险** → Mitigation：`AiEndpointPolicy` 强制白名单隔离——非 `openAICompatible` 或未显式开启 `allowLocalNetworkHTTP` 绝不允许 `http://`；即便开启也严禁公网 HTTP 与 `169.254.0.0/16` / `fe80::/10` 等 link-local 元数据地址，且全部协议无条件禁止 HTTP 重定向。
- **[Risk] 扫描版大页 PDF 触发本机 `Vision` OCR 占用较多内存与耗时** → Mitigation：`LocalDocumentTextExtractor` 逐页按上限渲染（单页降采样、页数上限与取消协作检查、1 MiB 正文上限），超时或超限给出明确中文提示不崩溃、不静默截断。
- **[Risk] 多 Profile 管理与工作台 UI 增加 SwiftUI 泛型类型深度** → Mitigation：将 `AiProviderManagerView`、`AiProviderEditorSheet` 与工作台全量拆为扁平 `struct ...: View` 并加 `.hoyiTypeBoundary()`，短列表用 `VStack`，交付前执行 Release `arm64` 符号深度审计。

## Migration Plan

1. 按 `tasks.md` 4 个 Wave 自底向上实施：`HoyiData` 沙盒/备份增量 → `HoyiAI` 核心安全/4 协议适配器/SSRF/200k 压缩/15·16 工具/去 EXIF·双轨文档提取/自动点评/4 协议离线 Mock → `AppShellStore` 恢复互斥与生命周期接线 → `Sources/HoyiApp/AI/` 工作台、多 Profile 管理页与 6-Tab 入口接线 → 双端 XCUITest、Release `arm64` 栈审与公开安全审计。
2. 既有用户数据 100% 向后兼容：`<root>/ai/` 与 `provider_profiles_v1.json` 惰性初始化（默认内置 `deepseekOfficial` Profile），23 组 `PreferenceGroup` 与 Android ZIP 备份零变更，回退不损伤现有数据。
