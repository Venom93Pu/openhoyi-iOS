# Design: HOYI.AI 上下文压缩防死锁降级与内部字段名隐藏

## 1. 架构与模块范围

本次变更严格限定在 `HoyiAI`（核心策略、压缩器、引擎、传输、提示词、诊断）与 `HoyiApp/AI`（流式进度与侧栏提示文案），零触碰 `HoyiProtocol`、`HoyiBluetooth`、`HoyiSession`、`HoyiData` 持久化 Schema 与 23 组备份偏好。

## 2. 上下文估算与硬上限判定

- **`AiContextCompactor.estimateContextTokens` / `assess`**：
  - 本地侧估算 `local = systemPrompt + schemaTokens(可选) + history.messages + pendingUserMessage + pendingTextAttachmentBytes`。
  - 远端回报侧估算 `reportedProjection = reported > 0 ? (reported + pendingMessageTokens + pendingAttachmentTokens) : 0`，因为上轮 `lastReportedInputTokens` 已涵盖系统提示词、工具 Schema 与历史协议消息，绝不重复叠加 `systemPrompt` 或 `schemaTokens`，同时准确计入本轮新增用户输入与附件。
  - `AiCompactionAssessment` 新增 `exceedsHardLimits: Bool`（结合 `estimatedTokens > workingBudgetTokens`、`protocolBytes >= maxProtocolHistoryBytes * 7 / 8`、`protocolMessages >= maxProtocolHistoryMessages - 64`、`inlineImageBytes > hardInlineImageBytes`）。

## 3. 静默降级状态机与本地滑窗裁切

- **`AiCompactionDegradation`（封闭枚举）**：`.skippedSoft` / `.localTrim`。
- **`AiCompactionCooldown`**：按 `(profileId, modelId, shotScopeId)` 在内存中记录软阈值失败时的 `(transcriptCount, estimatedTokens)`，满足 `transcriptDelta < 6 && tokenGrowth < 20_000` 时跳过当轮软压缩；在成功压缩、本地滑窗裁切、新建会话、解封不可读会话或切换/重置对应会话时清理。
- **`AiContextCompactor.prepareOrDegrade(...)`**：
  1. 若未触发压缩，直接返回原 `history`。
  2. 若仍在硬上限内且命中冷却，直接返回 `.skippedSoft`（0 次网络请求）。
  3. 触发单次无工具摘要压缩（仍严格 `allowPreWriteRetry = false`，0 次自动重试）：
     - 遇到 `.cancelled` / `.key` / `.auth` / `.rateLimit` 立即原样向上透传，绝不吞掉鉴权、额度或取消信号。
     - 其他压缩失败（超时、5xx、响应不合法、落盘异常等）：
       - **未超硬上限**：写入 `cooldown`，记录 `ai.compaction_degraded(mode: skipped_soft)`，原样返回既有 `history` 继续执行主回答。
       - **已超硬上限**：调用 `localTrim(...)` 仅从 `AiProtocolHistory` 剥离最早完整轮次（跳过既有 `<compacted_conversation_summary>` 锚点对以避免重复嵌套），并附加 `localTrimMarker`；若连空历史 + 本轮新输入仍超硬上限，抛出 `.inputTooLarge` 显式拦截。裁切结果执行 best-effort 原子检查点落盘（期间仍守卫 `sendPermit()` 与 `expectedRevision`），清理冷却，记录 `ai.compaction_degraded(mode: local_trim)`，主回答照常继续。可见 `transcript` 100% 保留。

## 4. 摘要请求加固、三阶段瘦身与句界安全截断

- **常数与传输超时**：
  - `AiChatPolicy.compactionMaxTokens = 4_096`（原 `2_048`）。
  - `AiChatPolicy.compactionReadTimeoutSeconds = 60`、`AiChatPolicy.compactionTimeoutSeconds = 90`（原 `60`）。
  - `AiCanonicalTurnRequest` 与 `AiSafeTransport.executeStream` 增加可选 `readTimeoutSeconds: TimeInterval? = nil`，缺省沿用既有行为，摘要请求显式传 `readTimeoutSeconds: 60` + `timeoutSeconds: 90`。
- **三阶段渐进输入瘦身**：
  1. 阶段 1：省略 `> 2_048` UTF-16 字符的历史工具输出。
  2. 阶段 2：省略全部历史工具输出（`maxChars: 0`），并将历史用户消息中的超长文本/文档段落截断为占位说明。
  3. 阶段 3：按完整轮次从最旧轮向较近旧轮逐步剔除原始历史（保留最新一轮待摘要旧对话），并在摘要上下文注入 `summaryOmittedOldTurnsNote`。
- **句/行界安全截断**：
  - `compact` 接受 `.stop` 与 `.length`（仍拒绝 `.toolCalls`、`.refused`、非空 `toolCalls` 或空白正文）。
  - 当 `finishReason == .length` 或 `rawSummary.utf16.count > maxCompactionSummaryChars` 时，调用 `trimSummaryAtBoundary` 在安全 Unicode 边界截断并回溯至最后一个句/行分隔符（`\n`、`。`、`！`、`？`、`；`、`.`、`!`、`?`、`;`，且保留比例 `>= 40%`），末尾拼接 `truncatedSummaryMarker`，保证结果非空且 `<= 12,000` UTF-16 字符。
  - `AiPromptTemplates.compactionSystemPrompt` 与 `renderForCompaction` 要求摘要控制在 `3,000` 字符以内。

## 5. UI 静默化与系统提示词防泄露

- **`AiStreamProgressView`**：当 `preview.isCompacting || preview.phase == .compacting` 时，图标、标题与预算条复用正常「正在思考 / Thinking…」等待态，不再向用户显示“正在压缩对话/整理上下文摘要”等内部技术状态；保留 `AiStreamPhase.compacting` 与 `isCompacting` 字段确保 API 与内部状态机向后兼容。
- **`AiWorkbenchView`**：保留 `ai_sidebar_context_budget_card` 及其 `accessibilityIdentifier`（兼容既有 iPad 双栏 UITest），更新副文案为平滑自动衔接描述，不暴露技术性压缩失败提示。
- **`AiErrorPresentation` 与 `Localizable.xcstrings`**：保留 `AiFailureKind.compactFailed` 枚举值，将其回退文案调整为温和的网络/服务重试提示；移除未引用的 `ai_compaction_running` 与 `ai_compaction_saved` 键值。
- **`AiPromptTemplates.buildSystemPrompt`**：在中英双语系统提示词中均补充显式红线，禁止直接向用户输出内部 JSON 字段名、工具名或程序枚举（明示 `observedDurationSeconds`、`elapsedMs`、`shotId`、`curveId`、`beanId`、`batchId`、`extraction_history`、`extraction_samples`、`bean_inventory`、`shot_review_dossier` 等反例），统一改用自然咖啡与界面术语。

## 6. 栈深与多端兼容

- 所有 UI 修改仅涉及轻量文案与条件分支，不增加嵌套 SwiftUI 泛型层级，维持 `.hoyiTypeBoundary()`；iPad 11" 横屏双栏与 iPhone 18 Pro Max 竖/横屏安全区及 `>= 48×48pt` 触控热区零回归。
