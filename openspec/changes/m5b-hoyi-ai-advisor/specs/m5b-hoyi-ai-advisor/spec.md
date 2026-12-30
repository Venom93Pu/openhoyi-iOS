## Purpose
规范 OpenHOYI iOS / iPadOS M5b（`HoyiAI` 四协议原生多 Provider 顾问与自动单杯点评）的原生传输安全与 SSRF 防线、按 Profile 隔离的 Keychain 与沙盒边界、200k 无损压缩、零直写 15/16 工具与防 ABA 提案、去 EXIF 图片与双轨文档提取、自动 3 行单杯点评、4 协议离线 Mock 及 Universal 6-Tab 工作台，确保硬件安全门禁与真机 1 MB 栈安全零降级。

## ADDED Requirements

### Requirement: Four Native Wire-Protocol Adapters, SSRF Defense, No-Redirect Ephemeral Transport, and Strict SSE
`HoyiAI` SHALL 以纯 Swift 6 实现统一规范层与 4 个原生线协议适配器：`deepseekOfficial`（4 硬编码官方 HTTPS 端点）、`openAICompatible`（含常见云端及局域网 Ollama/LM Studio 预设）、`anthropicNative`（Messages SSE + `x-api-key` + `anthropic-version: 2023-06-01`）与 `geminiNative`（GenerateContent SSE，Key MUST 仅走 `x-goog-api-key` 头严禁入 URL query）。全协议 MUST 用 `ephemeral` 会话并禁重定向；仅 `openAICompatible` 显式勾选时放行私网/loopback/`.local` HTTP，严禁公网 HTTP 与 `169.254.169.254` 等元数据地址；非 400 读 0 字节，仅写前连接失败重试 `<=5` 次，且 SSE 必须见终结标记。

#### Scenario: Gemini never leaks API key in URL query and SSRF blocks link-local metadata
- **GIVEN** 用户配置 `geminiNative` Profile 与自定义 Base URL，或 `openAICompatible` 勾选局域网 HTTP 后输入 `http://169.254.169.254/v1` 或公网 `http://example.com/v1`
- **WHEN** `AiEndpointPolicy` 与 `AiSafeTransport` 构建并发起请求
- **THEN** Gemini Key 仅存在于 `x-goog-api-key` 请求头且 URL query 零 Key 出现；`169.254.169.254` 与公网明文 HTTP 被直接拒绝；任何 `3xx` 重定向被无条件阻断

#### Scenario: Strict terminal markers and length finish guard all four SSE parsers
- **GIVEN** 任意协议 SSE 在缺少终结帧（`[DONE]` / `message_stop` / 终结 `finishReason`）时 EOF，或以长度截断携带残缺工具调用
- **WHEN** 对应原生协议适配器解析流事件
- **THEN** 缺终结帧一律报协议失败不落盘历史，长度截断返回 `AiPartialCompletion` 且零工具执行，拒答/安全拦截优先于普通正文

### Requirement: Per-Profile Keychain Isolation, Sandbox Exclusion, 23-Group Backup Compatibility, and Instant Abort
`StorageSandbox` SHALL 新增 `0700` 且 `isExcludedFromBackup = true` 的 `aiDirectory`（`<root>/ai/`），`AppBackupSpec.excludedArtifacts` MUST 补录 `"ai/"`。多 Provider 非敏感配置 MUST 落盘 `<root>/ai/provider_profiles_v1.json`，严禁新增第 24 组备份偏好。Live 各 Profile Key、主密钥与自动点评 Grant MUST 存于独立设备本地 Keychain 槽（禁 iCloud），Mock 仅用内存仓绝不读 Live Keychain。切换 Provider/Model/Base URL 或改删 Key MUST 递增 `revision`、轮换 `epoch` 并秒断一切在途请求与提案；缺主密钥密文 MUST 故障闭锁。

#### Scenario: Switching provider or rotating key instantly aborts active tasks without breaking 23-group backup
- **GIVEN** 当前有在途流式对话或自动单杯点评，且 `provider_profiles_v1.json` 存有多组 Profile
- **WHEN** 用户切换激活 Provider、修改 Base URL/Key 或执行 `AppBackupEngine` 导出/恢复
- **THEN** `revision` 递增、`epoch` 轮换，全部在途任务与草稿令牌立即取消失效；ZIP 备份严格维持 23 组且永不含 `ai/` 或任何 Key，同时无损往返 `ai_reasoning.json` 与点评账本

#### Scenario: Missing session master key fails closed until verified quarantine
- **GIVEN** `<root>/ai/session/ai_current_session_v1` 存在旧密文但 Keychain 缺失主密钥
- **WHEN** `AiSessionStore` 加载会话
- **THEN** 故障闭锁且不覆盖密文；仅用户显式确认 `preserveUnreadable()` 隔离归档并字节回读核验成功后才允许新建密钥与对话

### Requirement: Capability Matrix, Lossless 200k Compaction, and Zero-Write 15/16 Tools with Anti-ABA Proposals
`HoyiAI` SHALL 严格零直写、零控机，复用 `HoyiData/DomainBridge/` 提供 15 个本地只读/选卡/4 类防 ABA 草稿提案工具，并仅对 `deepseekOfficial` 额外声明 `web_search`（`<=4`/轮，公网 URL 过滤）。`supportsVision == false`（含 `deepseek-v4-pro`）MUST 阻断图片附件且绝不静默切模型。达 `>=200k` 估算 tokens、协议 `>=75%` 或内联图 `>=6 MiB` 时 MUST 经当前 Provider 执行单次无工具摘要压缩并原子落盘，失败抛 `.compactFailed` 绝不删历史或重试。4 类提案（含 HOYI 截图重复键扫描与 schema 3 映射）MUST 返回 `awaiting_editor` 并经 `DomainEditorDraftTokens` 手动保存。

#### Scenario: Non-DeepSeek provider hides web_search while keeping all 15 local tools and anti-ABA proposals
- **GIVEN** 当前激活 `anthropicNative`、`geminiNative` 或 `openAICompatible` Profile
- **WHEN** `AiToolRegistry` 构建工具声明并执行曲线/豆仓/编排/复盘草稿提案
- **THEN** 工具声明不含 `web_search`（精确 15 个工具），所有提案均经 `DomainBridge` 校验 revision/baseline 与防 ABA，绝不直写磁盘或控机

#### Scenario: 200k compaction failure preserves complete history across all providers
- **GIVEN** 任一 Provider 会话触发 200k 单次无工具摘要压缩
- **WHEN** 压缩请求超时、响应超 `12,000` 字符或落盘失败
- **THEN** 返回 `.compactFailed`，原有对话行与协议消息 100% 完整保留且不自动重试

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
自动单杯点评 SHALL 默认关闭，需双门控授权（非备份偏好 + Keychain Grant，双撤销失败示常驻红警），使用当前激活 Provider/Model（DeepSeek 默认 `deepseek-flash`，可指定点评 Profile）对确认无中断 `ENDED` 且采样落盘后的萃取执行单次无工具请求：抽稀 `<=96` 实测点（零笔记/豆名/粉重/曲线名/ID），发前经 `ShotReviewAttemptsStore.reserve(shotId)` 落盘 `PENDING` 永不重放，严校 3 槽单行 JSON（每槽 `1..115` 合 `<=360` 不截断）落盘 `files/ai_automatic_shot_review_attempts_v1.json`。`restoreBackup` 前 MUST 取消在途 AI/点评并失效草稿令牌，恢复后重载账本与思考档位。

#### Scenario: Backup restore cancels active shot review and reloads restored ledger cleanly
- **GIVEN** 任一 Provider 正在后台执行自动单杯点评且存在未确认草稿提案令牌
- **WHEN** 用户确认执行 `AppBackupEngine.restoreBackup`
- **THEN** 恢复前在途点评与对话立刻取消且禁止回写旧账本，草稿令牌全部失效，恢复后重载账本、`publishRetained` 与 `ai_reasoning`

#### Scenario: Automatic shot review rejects multi-line or overlong output across any provider
- **GIVEN** 已授权自动点评的确认出杯触发当前 Provider 单次无工具调用
- **WHEN** 模型输出多行文本、缺失键或总长超过 `360` UTF-16 字符
- **THEN** 直接标 `FAILED` 落盘而不截断建议，且崩溃遗留 `PENDING` 永不重放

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
