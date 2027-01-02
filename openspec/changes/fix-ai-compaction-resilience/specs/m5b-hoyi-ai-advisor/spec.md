## MODIFIED Requirements

### Requirement: Capability Matrix, Lossless 200k Compaction, and Zero-Write 15/16 Tools with Anti-ABA Proposals
`HoyiAI` SHALL 严格零直写、零控机，复用 `HoyiData/DomainBridge/` 提供 15 个本地工具，仅对 `deepseekOfficial` 额外声明 `web_search`（`<=4`/轮，公网 URL 过滤）。`AiWireJSON.ensureVisionAllowed` MUST 通过 `AiModelPolicy.supportsVision(for:request.profile, modelId:request.modelId)` 按有效执行模型判定视觉能力，不支持时阻断图片附件且绝不静默切模型。达 `>=200k` tokens、协议 `>=75%` 或内联图 `>=6 MiB` 时 MUST 单次无工具摘要压缩（0 自动重试），失败按弹性降级规则处理且不删可见聊天记录；4 类防 ABA 提案返回 `awaiting_editor` 手动保存。

#### Scenario: Non-DeepSeek provider hides web_search while keeping all 15 local tools and anti-ABA proposals
- **GIVEN** 当前激活 `anthropicNative`、`geminiNative` 或 `openAICompatible` Profile
- **WHEN** `AiToolRegistry` 构建工具声明并执行曲线/豆仓/编排/复盘草稿提案
- **THEN** 工具声明不含 `web_search`（精确 15 个工具），所有提案均经 `DomainBridge` 校验 revision/baseline 与防 ABA，绝不直写磁盘或控机

#### Scenario: 200k compaction failure preserves complete history across all providers
- **GIVEN** 任一 Provider 会话触发单次无工具摘要压缩且底层摘要请求超时或返回服务异常
- **WHEN** `AiContextCompactor.compact` 或 `prepareOrDegrade` 处理失败
- **THEN** 严格执行 0 次自动重试，原有可见对话记录 100% 完整保留且不触发任何硬件写入

#### Scenario: DeepSeek v4-pro chat profile allows deepseek-flash vision request while blocking v4-pro images
- **GIVEN** 用户激活的 `deepseekOfficial` Profile 主聊天模型为 `deepseek-v4-pro`（纯文本），同时发起以 `deepseek-flash` 或 `deepseek-v4-pro` 为 `request.modelId` 的带图请求
- **WHEN** `AiWireJSON.ensureVisionAllowed(for:)` 校验请求
- **THEN** `modelId == "deepseek-flash"` SHALL 通过视觉校验放行，而 `modelId == "deepseek-v4-pro"` MUST 立即阻断图片附件且绝不静默切换模型

## ADDED Requirements

### Requirement: Resilient Silent Context Compaction Degradation, Cooldown, and Local Sliding-Window Trim
当上下文达到压缩阈值且未超硬上限时，单次无工具摘要失败 SHALL 静默跳过当轮压缩继续回答并写入内存冷却（同会话槽至少间隔 3 轮即 6 条可见消息或上下文净增 `>= 20,000` tokens 才再尝试）；超过硬上限且摘要失败时 MUST 静默执行 `localTrim` 仅从 `AiProtocolHistory` 裁去最早完整轮次并保留 100% 可见聊天记录，附 `localTrimMarker` 原子落盘后继续回答；仅 `.cancelled`、`.key`、`.auth`、`.rateLimit` 与单条新输入超硬上限 MUST 显式透传报错，降级事件记封闭诊断 `ai.compaction_degraded`，全程零硬件写入。

#### Scenario: Soft-threshold compaction failure skips silently, cools down follow-up turns, and still answers
- **GIVEN** 当前会话估算上下文高于软压缩阈值但低于硬上限，且摘要接口返回 HTTP 500 或超时
- **WHEN** 用户连续发送首轮及紧随的追问，随后再推进至少 3 轮对话
- **THEN** 首轮 SHALL 仅请求 1 次摘要、记录 `ai.compaction_degraded(skipped_soft)` 并正常完成主回答且保留完整历史；冷却期内追问 MUST 发起 0 次摘要请求并直接完成主回答；满 3 轮或净增 `>= 20,000` tokens 后冷却自动解除

#### Scenario: Hard-limit compaction failure trims oldest protocol turns locally without deleting visible chat
- **GIVEN** 多轮会话因早期大消息或附件超过硬上限且摘要接口返回 HTTP 502
- **WHEN** `AiChatEngine` 通过 `prepareOrDegrade` 准备本轮上下文
- **THEN** 引擎 MUST 仅裁去最早完整轮次的协议消息并附 `localTrimMarker` 落盘，所有可见聊天记录 100% 保留且主回答正常完成，加密会话往返解码无误

#### Scenario: Auth, key, rate-limit, and single oversized input errors propagate cleanly without swallowing
- **GIVEN** 摘要请求返回 HTTP 401/403/402/429、密钥版本失效，或单条新输入本身已超过硬工作预算
- **WHEN** `prepareOrDegrade` 或 `localTrim` 执行预检与降级
- **THEN** `.auth`、`.key`、`.rateLimit`、`.cancelled` 与 `.inputTooLarge` MUST 原样向上抛出，绝不静默吞错或损坏既有持久化历史

### Requirement: Hardened Compaction Summary Budgets, Boundary-Safe Truncation, and Three-Stage Input Slimming
`AiChatPolicy` SHALL 将 `compactionMaxTokens` 提至 `4_096`、`compactionReadTimeoutSeconds` 设为 `60s`、`compactionTimeoutSeconds` 设为 `90s`，摘要 Prompt 限 `3,000` 字符以内；摘要响应遇 `finishReason == .length` 或超 `12,000` 字符且非空时 MUST 按句/行边界安全截断并附截断标记采纳（空白/拒答/含工具仍判失败）。输入超摘要预算时 MUST 依次省略超 `2,048` 字符工具输出、省略全部工具输出与超长历史正文、逐步剔除最旧原始轮次并注入提示；`reportedInput` 投影 MUST 计入本轮新输入且不重复叠加系统提示词或工具 Schema。

#### Scenario: Length-truncated non-blank summary trims at sentence boundary and succeeds across providers
- **GIVEN** 摘要请求返回 `finishReason == .length` 且正文含完整句与末尾半截句
- **WHEN** `AiContextCompactor.compact` 校验并采纳摘要
- **THEN** 摘要 MUST 截断至最后完整句/行边界并附截断标记，检查点成功落盘，请求参数满足 `maxTokens == 4_096`、读超时 `60s` 与 `3,000` 字符 Prompt 约束

#### Scenario: Progressive three-stage slimming drops oldest raw turns when tool omission alone overflows
- **GIVEN** 待摘要的多轮纯文本历史即使省略全部工具输出后仍超出 `summaryInputBudget`
- **WHEN** `AiContextCompactor.compact` 构建摘要请求
- **THEN** 压缩器 SHALL 逐步剔除最旧原始轮次、保留较近旧轮并在摘要上下文注入遗漏旧轮说明，使单次摘要请求成功落盘

#### Scenario: Reported token projection avoids double-counting system prompt and schemas while counting pending input
- **GIVEN** 会话带有上轮 `lastReportedInputTokens`（已包含系统提示词与工具 Schema）
- **WHEN** `AiContextCompactor.assess` 叠加系统提示词与可选 `schemaTokens` 估算下轮上下文
- **THEN** `reported` 投影 MUST 不重复叠加 `systemPrompt` 与 `schemaTokens`，同时准确叠加本轮新消息与附件估算

### Requirement: Hidden Technical Compaction Status Copy and Internal Identifier Redaction in AI Replies
后台摘要压缩期间，`AiStreamProgressView` SHALL 复用正常思考/等待态，不再向用户暴露「正在压缩/整理上下文摘要」等内部技术提示，并移除未使用的 `ai_compaction_running` / `ai_compaction_saved` 资源键与技术性失败措辞，同时保持 iPad 双栏 `ai_sidebar_context_budget_card` 与 iPhone（含 iPhone 18 Pro Max）安全区及 `>= 48×48pt` 热区兼容。中英双语系统提示词 MUST 显式禁止直接输出内部 JSON 字段名、工具名或程序枚举（如 `observedDurationSeconds`、`elapsedMs`、`shotId`、`curveId`、`extraction_history`），统一改用自然咖啡与界面术语（单测与双模拟器 UI 验真；真实付费 Key 调用归为待真实 Key 验收）。

#### Scenario: Background compaction renders neutral thinking progress without technical jargon on iPad and iPhone
- **GIVEN** iPad 横屏双栏或 iPhone 18 Pro Max 竖/横屏中 `AiStreamPreview` 进入 `.compacting` / `isCompacting == true`
- **WHEN** `AiStreamProgressView` 渲染实时进度条与展开详情
- **THEN** 界面 SHALL 复用正常思考/等待态文案与视觉指示器，不暴露内部压缩术语或失败计数，同时保持 `ai_sidebar_context_budget_card` 与触控热区无回归

#### Scenario: Bilingual system prompt forbids exposing raw internal JSON field names and tool identifiers
- **GIVEN** `AiPromptTemplates.buildSystemPrompt` 生成中文或英文系统提示词
- **WHEN** 检查提示词内容
- **THEN** 中英文版本均 MUST 明确禁止向用户直接输出 `observedDurationSeconds`、`elapsedMs`、`shotId`、`curveId`、`extraction_history` 等内部字段名与工具标识，并要求转述为自然语言术语
