# Tasks: HOYI.AI 上下文压缩防死锁降级与内部字段名隐藏

## 1. OpenSpec 规格与门禁
- [x] 1.1 创建工作分支 `fix/ai-compaction-resilience-and-field-redaction` 并编写 `proposal.md`、`design.md`、`specs/m5b-hoyi-ai-advisor/spec.md`、`tasks.md`
- [x] 1.2 运行 `openspec validate --all --strict --no-interactive` 确认 0 错 0 警

## 2. `HoyiAI` 核心策略、诊断、传输与压缩加固
- [x] 2.1 更新 `Sources/HoyiAI/Core/AiChatPolicy.swift`：`compactionMaxTokens = 4_096`、`compactionReadTimeoutSeconds = 60`、`compactionTimeoutSeconds = 90`
- [x] 2.2 更新 `Sources/HoyiAI/Core/AiDiagnostics.swift` 与 `Sources/HoyiAI/Core/AiErrorPresentation.swift`：新增封闭事件 `ai.compaction_degraded` 及降级模式字段，并将 `.compactFailed` 回退文案改为自然温和的网络/服务提示
- [x] 2.3 更新 `Sources/HoyiAI/Transport/AiCanonicalWire.swift`、`Sources/HoyiAI/Transport/AiSafeTransport.swift` 及四协议适配器：透传可选 `readTimeoutSeconds` 并在摘要请求中应用 `60s` 读超时 + `90s` 总超时
- [x] 2.4 重构 `Sources/HoyiAI/Agent/AiContextCompactor.swift`：
  - 新增 `AiCompactionDegradation`、`AiCompactionOutcome`、`AiCompactionCooldown`、`prepareOrDegrade` 与 `localTrim`
  - 修复 `estimateContextTokens` / `assess` 避免对 `reportedInput` 重复叠加系统提示词与 `schemaTokens`，同时计入本轮新输入与硬上限判定 `exceedsHardLimits`
  - 支持 `finishReason == .length` 及超长非空摘要句/行界安全截断（`trimSummaryAtBoundary` + `truncatedSummaryMarker`）
  - 补齐三阶段渐进瘦身（大工具输出 → 全部工具输出与超长历史正文 → 剔除最旧原始轮次）
  - 确保 `.cancelled` / `.key` / `.auth` / `.rateLimit` 原样透传
- [x] 2.5 更新 `Sources/HoyiAI/Agent/AiChatEngine.swift`：在 `sendTurn` 接入 `prepareOrDegrade` 与会话级 `AiCompactionCooldown`（重置/切会话清理冷却、记录 `ai.compaction_degraded`、硬上限裁切或软跳过后正常继续主回答）
- [x] 2.6 更新 `Sources/HoyiAI/Agent/AiPromptTemplates.swift`：摘要 Prompt 上限收紧至 `3,000` 字符；中英双语系统提示词均补充严禁露出内部 JSON 字段名、工具名与程序枚举的规则

## 3. `HoyiApp` UI 隐藏技术压缩文案与资源清理
- [x] 3.1 更新 `Sources/HoyiApp/AI/AiStreamProgressView.swift` 与 `Sources/HoyiApp/AI/AiWorkbenchView.swift`：后台压缩期间复用正常等待/思考态，隐藏内部压缩术语，保留 `ai_sidebar_context_budget_card` 兼容性
- [x] 3.2 清理 `Sources/HoyiApp/Resources/Localizable.xcstrings` 中未引用的 `ai_compaction_running` 与 `ai_compaction_saved` 文案

## 4. 测试与验证门禁
- [x] 4.1 在 `Tests/HoyiAITests/` 更新既有断言并补齐单测覆盖：软阈值失败静默跳过与 3 轮/20k 冷却、连续追问不死锁、硬上限本地滑窗裁切（含加密持久化往返与主回答成功）、`finishReason == .length` 句界截断、`SUMMARY_TOKENS == 4_096` 与 `3,000` 字 Prompt、`60s` 读超时透传、`auth`/`key`/`rateLimit` 透传、单条超大新输入拦截、`reportedInput` 不重复叠加 schema、三阶段渐进瘦身、中英系统提示词禁露内部字段名
- [x] 4.2 运行 `swift test --filter HoyiAITests` 与全量 `swift test`（0 错）
- [x] 4.3 运行双模拟器定向 UI 测试 `bash scripts/run_dual_sim_uitests.sh --suite M5bAiWorkbenchUITests`
- [x] 4.4 运行 `openspec validate --all --strict --no-interactive` 与 `python3 scripts/audit_public_safety.py`（全绿 0 命中）
