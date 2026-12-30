## Why

M5a 已完成上游 10 项 PR 同步并在 `Sources/HoyiData/DomainBridge/` 落成只读领域投影、4 类防 ABA 提案校验器、一次性编辑器令牌与 `ShotReviewAttemptsStore` 单一事实源。按方案 A（M5a → M5b → M5c）与用户拍板的**方案 3（四协议原生多供应商架构）**，M5b 在零第三方网络/LLM SDK、零直写零控机、单 Target Universal 自签边界下交付纯 Swift 6 `HoyiAI` 模块与双端工作台，原生支持 DeepSeek 官方、OpenAI 兼容、Anthropic Claude 与 Google Gemini 四大线协议及自动 3 行单杯点评。

## What Changes

- **沙盒、ATS 与 23 组备份隔离（`HoyiData` & `Config/Info.plist`）**：在 `StorageSandbox` 新增 `0700` + `isExcludedFromBackup = true` 的 `aiDirectory`（`<root>/ai/`）并纳入 `allSubdirectories`；`AppBackupSpec.excludedArtifacts` 补录 `"ai/"`；多 Provider Profile 非敏感配置落盘 `<root>/ai/provider_profiles_v1.json`，**不增第 24 组备份偏好**，维持 Android 23 组 ZIP 及 `files/ai_automatic_shot_review_attempts_v1.json`、`prefs/ai_reasoning.json` 100% 互通；`Config/Info.plist` 仅增 `NSAppTransportSecurity -> NSAllowsLocalNetworking = true`（严禁 `NSAllowsArbitraryLoads`）支撑局域网 Ollama/LM Studio。
- **四协议原生纯 Swift 6 `HoyiAI` 模块与 `HoyiAITests`**：建立 `AiCanonicalTurnRequest`/`AiStreamEvent`/`AiToolCall`/`AiToolResult` 规范层与四大原生 SSE 适配器（`deepseekOfficial` 4 硬编码端点、`openAICompatible` 含云端与局域网无 Key Ollama/LM Studio、`anthropicNative` Messages SSE、`geminiNative` GenerateContent SSE 且 Key 严禁入 URL 仅走 `x-goog-api-key` 头）；解耦进程 `revision`（切换即秒断在途请求不毁会话）与按 Profile 独立的 `credentialEpoch`（仅改删该 Profile Key 或 Base URL 时轮换隔离）；全协议共守 `ephemeral` + 禁重定向 + SSRF 防线、200k 无损压缩、15 本地零直写工具（DeepSeek 额外开放 `web_search`）、去 EXIF 图片、DeepSeek 云端付费确认 OCR 与 Apple 原生离线 `LocalDocumentTextExtractor`、自动 3 行点评与 4 协议离线 `AiMockDemoEngine`。
- **`AppShellStore` 与 Universal 6-Tab 工作台（`HoyiApp`）**：接入沙盒隔离 AI 协调器、确认出杯自动 3 行点评及 `restoreBackup` 前取消/恢复后重载屏障；保持 6 项主导航不变，交付双栏/全屏工作台、顶栏 Provider+Model 切换、多 Profile 管理/测试连接与只写 Key 页、历史 3 行点评卡与萃取 `0pt` 状态点，全量扁平化加 `.hoyiTypeBoundary()`。

### Non-Goals / Out-of-Scope

- **严格零直接控机与零直写**：不向 `HoyiAI` 传入任何 BLE 控制器或可写 Store，4 类提案仅打开原生编辑器手动保存。
- **不含 M5c `HoyiNetwork`、方向 4 打印机与第三方 SDK**：不实现 BeanShelf/Open MCP、Supvan/AirPrint、任何第三方 RUM/埋点或第三方 HTTP/LLM SDK；严禁在 `Info.plist` 开启 `NSAllowsArbitraryLoads`。
- **`/files` 不默认开放聊天上传**：DeepSeek 文档默认走付费确认 `/v1/tools/ocr`，`/files` 仅保留受控隔离客户端。
- **不降级硬件安全与自签红线**：单 Target Universal（`1,2`）、固件 `1.1.3`–`1.1.6`、`0xBFFF`、`F_FULLFSYNC` 与 `live/`/`mock-sandbox/` 隔离全部守恒。

## Capabilities

### New Capabilities
- `m5b-hoyi-ai-advisor`: 四协议原生多 Provider 纯 Swift 6 `HoyiAI` 模块（DeepSeek 官方 / OpenAI 兼容 / Anthropic Claude / Google Gemini 原生 SSE、ATS `NSAllowsLocalNetworking` + SSRF 与禁重定向传输、按 Profile 隔离 Keychain 与 `revision`/`credentialEpoch` 解耦瞬断、200k 压缩、零直写 15/16 工具与 4 类防 ABA 提案、去 EXIF 图片与云端 OCR/原生离线文档提取、自动 3 行单杯点评、4 协议离线 `AiMockDemoEngine`）及 Universal SwiftUI 工作台与多 Profile 管理界面。

### Modified Capabilities

## Impact

- **工程与配置**：`Package.swift` 新增 `HoyiAI` 与 `HoyiAITests`；`project.yml` 仅在既有 `HoyiApp` 增 `HoyiAI` 依赖；`Config/Info.plist` 仅增 `NSAppTransportSecurity -> NSAllowsLocalNetworking = true`；增量修改 `StorageSandbox.swift`、`AppBackupSpec.swift`、`PreferencesStore.swift`、`AppShellStore` 及入口视图，新增 `Sources/HoyiAI/` 与 `Sources/HoyiApp/AI/`。
- **复用与兼容**：复用 M5a `Sources/HoyiData/DomainBridge/` 与已同步双语键，严格维持 23 组跨端 ZIP 备份零破坏。
- **验收边界**：核心 4 协议解析、SSRF/ATS 门禁、离线提取、备份并发与模拟器 Mock 全链路通过单测与 XCUITest 验收；真实多 Provider API Key 端到端联网、实拍识图、真实云端 OCR、局域网 Ollama/LM Studio 与实机自动点评标为「待真机/真实 Key 验收」。
