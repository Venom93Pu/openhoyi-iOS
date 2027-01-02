# Proposal: HOYI.AI 上下文压缩防死锁降级与内部字段名隐藏

## Why

对齐上游 `boolean93/openhoyi` PR `#389`（`00d6e1f`），解决 `openhoyi-iOS` 长对话（特别是 `v0.15.0` 无底视觉复盘与单杯持久对话）触发上下文摘要压缩时的三类真实体验缺陷：

1. **压缩失败导致会话死锁**：当前 `AiContextCompactor.compact` 与 `AiChatEngine.sendTurn` 在摘要超时、`finishReason == .length`、响应超长或 5xx 错误时直接抛出 `.compactFailed` 并中止整轮提问，会话跨过软/硬阈值后可能持续无法发出新消息。
2. **摘要请求自身易触发截断与超时**：当前 `compactionMaxTokens = 2_048`、总超时 `60s`、摘要 Prompt 限 `12,000` 字且仅有一阶段工具输出省略，同时 `reportedInput` 估算未隔离新消息增量与系统提示词。
3. **技术文案与内部字段名外露**：流式进度条在后台压缩期间暴露技术压缩提示，且中英系统提示词尚未显式禁止向用户回复 `observedDurationSeconds`、`elapsedMs`、`shotId`、`extraction_history` 等内部标识。

## What Changes

- **静默降级与防反复扣费冷却**：在 `HoyiAI` 引入 `AiCompactionCooldown`、`AiContextCompactor.prepareOrDegrade` 与 `localTrim`：软阈值失败静默跳过并冷却（至少 3 轮或净增 20,000 tokens）；超硬上限且压缩失败时静默按最早完整轮次本地滑窗裁切协议上下文（完整保留可见 `transcript`）；仅 `.cancelled` / `.key` / `.auth` / `.rateLimit` 与单条超大新输入照常报错。
- **摘要请求与估算加固**：`compactionMaxTokens` 升至 `4_096`，摘要读超时 `60s` / 总超时 `90s`，摘要系统提示词上限收紧为 `3,000` 字；接受 `finishReason == .length` 或超长非空摘要并按句/行界安全截断附截断标记；补齐三阶段渐进瘦身；修正 `reportedInput` 投影计算避免重复叠加系统提示词/工具 Schema 并正确计入本轮新消息。
- **UI 隐身与内部字段禁露**：后台压缩期间 `AiStreamProgressView` 统一复用正常思考/等待态，清理未使用的 `ai_compaction_running` / `ai_compaction_saved` 文案，`.compactFailed` 回退为自然网络提示；中英系统提示词显式禁止向用户输出内部 JSON 字段名、工具名与程序枚举。
- **封闭诊断**：`AiDiagnosticEvent` 新增 `ai.compaction_degraded`（仅记录封闭枚举 `skipped_soft` / `local_trim` 与错误类别/HTTP 状态，零正文/凭证）。

## Non-Goals / Out-of-Scope

- 不改动 BLE 咖啡机/电子秤协议、状态机、控制写入、停止门禁或离线萃取记录格式。
- 不修改加密会话持久化 Schema（`AiSessionCodec` / `PortableAiSessionSync` 保持 100% 向后兼容）或 23 组偏好备份清单。
- 不包含 PR `#388`（BeanShelf LAN 删杯退豆）及其他未合并上游 PR。
- 不新增第三方依赖、不执行真实付费 API Key 线上调用（归为待真实 Key 验收）。
