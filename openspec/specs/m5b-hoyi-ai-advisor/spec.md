# m5b-hoyi-ai-advisor Specification

## Purpose
规范 OpenHOYI iOS / iPadOS M5b（`HoyiAI` 四协议原生多 Provider 顾问与自动单杯点评）的原生传输安全、ATS/SSRF 防线、按 Profile 隔离的 Keychain 与解耦版本号、200k 无损压缩、零直写 15/16 工具与防 ABA 提案、去 EXIF 图片与双轨文档提取、自动 3 行单杯点评、4 协议离线 Mock 及 Universal 6-Tab 工作台，确保硬件安全门禁与真机 1 MB 栈安全零降级。

## Requirements

### Requirement: Four Native Wire-Protocol Adapters, ATS Local Networking, SSRF Defense, and Strict SSE
`HoyiAI` SHALL 以纯 Swift 6 实现规范层与 4 个原生适配器：`deepseekOfficial`（4 硬编码 HTTPS）、`openAICompatible`（仅显式局域网 HTTP 放行 loopback/RFC1918/`.local` 且空 Key 省略 `Authorization`）、`anthropicNative`（Messages SSE + `message_stop`）与 `geminiNative`（Key MUST 仅走 `x-goog-api-key` 头严禁入 URL，无 `[DONE]` 须见有效 `finishReason` 后正常 EOF，兼容有/无 `functionCall.id` 并回传 `thoughtSignature`）。`Info.plist` MUST 仅增 `NSAllowsLocalNetworking = true`（禁 `NSAllowsArbitraryLoads`），全协议禁重定向、拒 `169.254.169.254` 与公网 HTTP、非 400 读 0 字节、仅写前重试 `<=5` 次。

#### Scenario: Gemini header-only key, no-DONE EOF termination, and LAN Ollama empty-key ATS compliance
- **GIVEN** `geminiNative` 流缺少 `finishReason` 提前 EOF 或携带无 `id` 的 `functionCall` 与 `thoughtSignature`，或 `openAICompatible` 开启局域网 HTTP 且 Key 为空指向 `http://192.168.1.50:11434/v1`
- **WHEN** `AiEndpointPolicy`、`AiSafeTransport` 与适配器处理请求和 SSE
- **THEN** Gemini Key 仅在 `x-goog-api-key` 头不入 URL，无 `finishReason` 提前 EOF 报协议失败，`functionResponse` 与 `thoughtSignature` 精确往返；局域网无 Key 请求省略 `Authorization` 头并在 `NSAllowsLocalNetworking` 下直连，仍校验 `revision` 与 `sendPermit()` 且拦截 `169.254.169.254`、公网 HTTP 与任意 `3xx` 重定向

#### Scenario: Truncated SSE or length finish never executes partial tools across all four protocols
- **GIVEN** DeepSeek/OpenAI 缺 `[DONE]`、Anthropic 缺 `message_stop` 或任意协议因长度截断携带残缺工具调用
- **WHEN** 原生适配器解析流事件
- **THEN** 缺终结标记一律失败不落盘历史，长度截断返回 `AiPartialCompletion` 且零工具执行，拒答/安全拦截优先于普通正文

### Requirement: Per-Profile Keychain Isolation, Decoupled Revision vs CredentialEpoch, and 23-Group Backup Compatibility
`StorageSandbox` SHALL 新增 `0700` + `isExcludedFromBackup = true` 的 `aiDirectory`（`<root>/ai/`），`AppBackupSpec.excludedArtifacts` MUST 补录 `"ai/"`；多 Provider 非敏感配置落盘 `<root>/ai/provider_profiles_v1.json`，严禁新增第 24 组备份偏好。Live 各 Profile Key 存于独立设备本地 Keychain 槽，Mock 仅用内存仓。切换 Provider/Model、改 Base URL 或改删 Key MUST 递增进程 `revision` 秒断在途请求与提案；仅改删某 Profile 的 Key 或 `baseURL` 时 MUST 轮换该 Profile 独立 `credentialEpoch`（正常切模型不轮换，防毁会话与误撤点评）；缺主密钥密文 MUST 故障闭锁。

#### Scenario: Switching models aborts in-flight requests without destroying sessions or shot-review grant
- **GIVEN** 用户已保存 DeepSeek 与 Claude 加密会话及自动单杯点评授权，当前有在途流式请求
- **WHEN** 用户在顶栏正常切换 `DeepSeek Flash ↔ V4 Pro` 或 `DeepSeek ↔ Claude`
- **THEN** 进程 `revision` 递增立即取消在途请求与未保存提案，但各 Profile 的 `credentialEpoch` 保持不变，既有加密会话槽、附件与自动单杯点评授权 100% 完好

#### Scenario: Rotating one profile key or Base URL isolates only that profile and keeps 23-group backup intact
- **GIVEN** 用户修改某 Profile 的 API Key 或 `baseURL`，并执行 `AppBackupEngine` 导出/恢复
- **WHEN** `AiKeyStore` 轮换该 Profile 专属 `credentialEpoch` 且备份引擎打包数据
- **THEN** 仅该 Profile 的旧密文、附件 AAD 与绑定点评授权被精确隔离（不影响其他 Profile）；ZIP 严格保持 23 组且永不含 `ai/` 或 Key，同时无损往返 `ai_reasoning.json` 与点评账本

### Requirement: Capability Matrix, Lossless 200k Compaction, and Zero-Write 15/16 Tools with Anti-ABA Proposals
`HoyiAI` SHALL 严格零直写、零控机，复用 `HoyiData/DomainBridge/` 提供 15 个本地工具，仅对 `deepseekOfficial` 额外声明 `web_search`（`<=4`/轮，公网 URL 过滤）。`AiWireJSON.ensureVisionAllowed` MUST 通过 `AiModelPolicy.supportsVision(for:request.profile, modelId:request.modelId)` 按有效执行模型判定视觉能力，不支持时阻断图片附件且绝不静默切模型。达 `>=200k` tokens、协议 `>=75%` 或内联图 `>=6 MiB` 时 MUST 单次无工具摘要压缩，失败抛 `.compactFailed` 不删历史；4 类防 ABA 提案返回 `awaiting_editor` 手动保存。

#### Scenario: Non-DeepSeek provider hides web_search while keeping all 15 local tools and anti-ABA proposals
- **GIVEN** 当前激活 `anthropicNative`、`geminiNative` 或 `openAICompatible` Profile
- **WHEN** `AiToolRegistry` 构建工具声明并执行曲线/豆仓/编排/复盘草稿提案
- **THEN** 工具声明不含 `web_search`（精确 15 个工具），所有提案均经 `DomainBridge` 校验 revision/baseline 与防 ABA，绝不直写磁盘或控机

#### Scenario: 200k compaction failure preserves complete history across all providers
- **GIVEN** 任一 Provider 会话触发 200k 单次无工具摘要压缩
- **WHEN** 压缩请求超时、响应超 `12,000` 字符或落盘失败
- **THEN** 返回 `.compactFailed`，原有对话行与协议消息 100% 完整保留且不自动重试

#### Scenario: DeepSeek v4-pro chat profile allows deepseek-flash vision request while blocking v4-pro images
- **GIVEN** 用户激活的 `deepseekOfficial` Profile 主聊天模型为 `deepseek-v4-pro`（纯文本），同时发起以 `deepseek-flash` 或 `deepseek-v4-pro` 为 `request.modelId` 的带图请求
- **WHEN** `AiWireJSON.ensureVisionAllowed(for:)` 校验请求
- **THEN** `modelId == "deepseek-flash"` SHALL 通过视觉校验放行，而 `modelId == "deepseek-v4-pro"` MUST 立即阻断图片附件且绝不静默切换模型

### Requirement: EXIF-Stripped Images and Dual-Track Document Text Extraction (DeepSeek Paid OCR vs Native Offline)
多模态附件 SHALL 限单条 `<=3` 个/`<=20 MiB`、加密仓 `<=128` 项/`<=64 MiB`。图片（JPEG/PNG/WebP 与 iOS HEIC/HEIF 转码）MUST 拒动图、降采样 `<=3200px / 6 MP`、剥离全部 EXIF/GPS/IPTC/XMP 并二分输出 JPEG `<=1 MiB`；文本 `<=128 KiB` 拒控制与双向覆盖符。PDF/DOCX/PPTX（`<=10 MiB`，拒 `.doc/.ppt`）MUST 先本地做容器与 ZIP 炸弹校验落仓（零网络）：`deepseekOfficial` 保留底部付费确认条并先落盘 `.inFlight` 再调 `/v1/tools/ocr`（中断收敛 `.unknown` 不重发）；其余 Provider 及免费本地模式使用原生离线 `LocalDocumentTextExtractor`（`PDFKit`+`Vision`+ZIP/XML）提取文本。

#### Scenario: Non-DeepSeek provider extracts PDF and DOCX offline at zero cost after ZIP-bomb check
- **GIVEN** 当前使用 Claude、Gemini 或 OpenAI 兼容 Profile，用户附加扫描版 PDF 或 DOCX 文档（或伪造 ZIP 炸弹）
- **WHEN** `AiAttachmentDocuments` 校验容器并调用 `LocalDocumentTextExtractor`
- **THEN** ZIP 炸弹被立即拒绝且发生 0 次网络请求；合法 PDF/DOCX 在本机通过 `PDFKit`/`Vision`/XML 离线提取正文落加密仓，0 额外 OCR 费用

#### Scenario: DeepSeek cloud OCR persists in-flight barrier before network and never auto-retries
- **GIVEN** 当前使用 `deepseekOfficial` 云端 OCR 模式，用户附加合法 PDF 并在确认提取后中断或重启
- **WHEN** 系统先写 `AiOcrRecord(.inFlight)` 再请求 `/v1/tools/ocr`
- **THEN** 确认前 0 次联网；中断后收敛为结果未知且严禁自动重发，`.incomplete` 阻止自动发送

### Requirement: Multi-Provider Automatic 3-Line Shot Review and Backup-Restore Concurrency Barrier
自动单杯点评 SHALL 默认关闭，需双门控与向后兼容 Keychain Grant v2（区分遥测与默认关闭的 `visualAuthorized`，后者需独立隐私确认并绑定 `(profileId, normalizedBaseURL, credentialEpoch)`，切 Profile/改 `baseURL`/轮换 Key/切纯文本模型时自动归零，保留双撤销红警语义）。对确认 `ENDED` 萃取执行单次无工具请求（`<=96` 实测点，`reserve` 落 `PENDING` 永不重放，3 槽 `1..115` 合 `<=360`）；视觉快评最多等 `10s` 获取拼图，超时或无权静默降级纯遥测。`restoreBackup` 前 MUST 取消在途 AI/点评并失效令牌。

#### Scenario: Backup restore cancels active shot review and reloads restored ledger cleanly
- **GIVEN** 任一 Provider 正在后台执行自动单杯点评且存在未确认草稿提案令牌
- **WHEN** 用户确认执行 `AppBackupEngine.restoreBackup`
- **THEN** 恢复前在途点评与对话立刻取消且禁止回写旧账本，草稿令牌全部失效，恢复后重载账本、`publishRetained` 与 `ai_reasoning`

#### Scenario: Automatic shot review rejects multi-line or overlong output across any provider
- **GIVEN** 已授权自动点评的确认出杯触发当前 Provider 单次无工具调用
- **WHEN** 模型输出多行文本、缺失键或总长超过 `360` UTF-16 字符
- **THEN** 直接标 `FAILED` 落盘而不截断建议，且崩溃遗留 `PENDING` 永不重放

#### Scenario: Visual auto-review Grant v2 resets on baseURL, profile, or API key rotation and defaults off for v1 grants
- **GIVEN** 用户在本地 Ollama 上显式确认开启自动三行视觉快评（Grant v2），随后修改 `baseURL`、切换 `shotReviewProfileId` 或轮换 API Key；或设备存在旧版 Grant v1 授权
- **WHEN** `ShotReviewPreferences.isVisualAuthorized(forProfile:)` 或 `AutomaticShotReviewController` 检查视觉授权
- **THEN** 任何 `baseURL`/Profile/`credentialEpoch` 变更与旧版 Grant v1 均 MUST 使 `isVisualAuthorized == false`，杜绝静默上传无底画面，并自动静默降级为纯遥测三行快评

### Requirement: Four-Protocol Offline Mock Demo, Universal 6-Tab Workbench, Stack Safety, and Verification Boundaries
Mock 模式 SHALL 默认运行全离线 `AiMockDemoEngine`（0 外网、0 费用、隔离 `mock-sandbox/`），支持切换演示 4 类 Provider、4 类提案进 Mock 编辑器保存、云端 OCR/本地提取与合成 3 行点评。UI MUST 保持单 Target 6 项主导航不变，适配 iPad 11" 横屏双栏与 iPhone 18 Pro Max 键盘安全区（顶栏 Provider+Model 切换、多 Profile 管理/测试连接/只写 Key、`>=48×48pt`、压蓝/流青曲线卡、历史 3 行点评卡、萃取 `0pt` 状态点、设置左栏末尾零 UITest 回归、零内部枚举），加 `.hoyiTypeBoundary()` 过 Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）。真实多 Provider API Key 联网与 OCR 实测 MUST 标为「待真机/真实 Key 验收」。

#### Scenario: Mock workbench switches across all four provider protocols and saves drafts offline
- **GIVEN** 应用运行于 Mock 沙盒（iPad 11" 横屏及 iPhone 18 Pro Max 竖屏）
- **WHEN** 用户在顶栏与管理页切换 DeepSeek / OpenAI 兼容 / Claude / Gemini 演示 Profile、触发 4 类提案在 Mock 原生编辑器保存并查看历史 3 行点评
- **THEN** 全程 0 外网请求、0 触碰 Live Keychain 或 `live/`，全部按钮满足 `>=48×48pt` 且安全区零遮挡

#### Scenario: Release quality, stack depth, and public-safety gates pass before merge
- **GIVEN** M5b 全部代码、单测与双端模拟器 UI 测试完成
- **WHEN** 执行 `openspec validate --all --strict --no-interactive`、`swift test`、Release `arm64` 符号深度审计与 `python3 scripts/audit_public_safety.py`
- **THEN** 全部门禁 0 报错、0 警告、0 栈深度超标且 0 公开安全违规
