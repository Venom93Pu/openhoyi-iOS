# m5b-hoyi-ai-advisor Specification

## MODIFIED Requirements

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
