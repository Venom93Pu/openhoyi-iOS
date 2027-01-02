## ADDED Requirements

### Requirement: Tool Harness 2.0 Single-Call Shot Review Dossier, Compact Telemetry, and Zero-Timestamp Normalization
`AiToolRegistry` SHALL 新增本地只读工具 `shot_review_dossier`（保持全部既有 23 个本地工具与 `extraction_samples` 12 列契约，使本地工具为 24 个、`deepseekOfficial` 为 25 个），单次汇总单杯元数据、物理诊断、一致性评分、曲线配方、豆档案、`ExtractionSamplesProjection.compactColumnarTelemetry` 紧凑列式遥测、机况与 `AiShotVideoReviewMetadata` 并登记已读 ID 满足先读后改，严守 `selectedHistoryId` 与零控机边界；`extraction_history` MUST 将 `<= 0` 的时间戳参数归为 `nil`，精简版系统提示词 SHALL 引导优先单次调用该工具。

#### Scenario: Single-call shot_review_dossier returns unified bundle with compact telemetry and enforces scope
- **GIVEN** 一杯含 400 个采样点、关联豆与曲线以及已标定无底录像的历史记录，且会话聚焦该 `selectedHistoryId`
- **WHEN** 模型调用 `shot_review_dossier(shotId:)`，随后尝试对另一杯调用 `shot_review_dossier` 或对当前杯发起 `propose_brew_review`
- **THEN** 当前杯调用 SHALL 单次返回完整字段且紧凑遥测保留关键物理点并显著压缩体积，已读 ID 自动登记使后续提案通过校验；越界 `shotId` MUST 被拒绝且全程零直写与零 BLE 控制

#### Scenario: Zero or negative timestamp filters in extraction_history normalize to unfiltered nil
- **GIVEN** 历史库内存在多条有效萃取记录，且模型（如 OpenAI Responses 严格模式）调用 `extraction_history` 传入 `sinceMs: 0`、`untilMs: 0` 或负值 `updatedSinceMs`
- **WHEN** `AiToolRegistry` 解析过滤参数并查询 `DomainReadOnlyQuery`
- **THEN** 所有 `<= 0` 的时间戳过滤参数 MUST 归一化为 `nil` 并正常返回匹配记录，绝不因 `untilMs == 0` 误返空列表

#### Scenario: Tightened system prompt prioritizes shot_review_dossier while keeping safety and locale contracts
- **GIVEN** `AiPromptTemplates.buildSystemPrompt` 生成中文或英文系统提示词
- **WHEN** 检查提示词内容与 `AiToolName.localToolNames` 声明
- **THEN** 提示词 SHALL 明确指导单杯复盘首调 `shot_review_dossier`、保留零控机/先读后改/`localeIsZh` 规则并缩减冗余字数（单测验证，真实线上 Provider 延迟归为待真实 Key 验收）

### Requirement: Parallel Read-Only Tool Batch Execution Preserving Order, Dedup, and Budget Safety
当单轮模型响应携带多个工具调用（`toolCalls.count > 1`）时，`AiChatEngine` SHALL 识别连续只读查询工具批（严格排除 `propose_*` 与 `present_curve_cards`）并在预算与轮内去重预检后以 Swift 6 结构化并发（`withTaskGroup`）并行执行，结果回填、`toolPreviews` 与 `AiStreamEvent` MUST 严格维持原始 `toolCalls` 下标顺序，同时保持全部去重缓存、预算计账与零硬件写入边界；所有提案与变更草稿工具 MUST 保持原序严格串行执行。

#### Scenario: Concurrent read-only tool batch preserves exact call ordering and dedup accounting
- **GIVEN** 模型在一轮内同时返回 3 个带不同模拟异步延迟的只读工具调用（含一条等价重复查询）
- **WHEN** `AiChatEngine` 调度执行该批工具调用
- **THEN** 非重复只读调用 SHALL 并发完成（总耗时低于串行之和），返回给协议历史的 `toolResults` 与事件流 MUST 严格保持原始调用顺序，且重复查询仍命中去重软缓存

#### Scenario: Mixed read-only and proposal tool calls serialize proposal actions without hardware side effects
- **GIVEN** 模型在同一轮中混合返回只读查询与 `propose_curve_changes` / `propose_bean_changes` 提案调用
- **WHEN** `AiChatEngine` 分组执行该轮工具调用
- **THEN** 提案类工具 MUST 按原始顺序逐个串行校验并进入 `awaiting_editor`，绝不并发竞态写入或触发任何硬件控机操作

### Requirement: Per-Shot Independent Encrypted Sessions with Shot-Bound AAD, Deletion Cleanup, and Cross-Device Sync
`AiSessionStore` 与 `AiChatEngine` SHALL 支持可选 `shotScopeId` 路由至独立加密会话 `shot-<shotIdSlug>-<slotSlug>.v1`（防路径穿越、AAD 绑定 `":shot:<shotId>"` 拒跨槽重放，兼容 `slot-<slotSlug>.v1`、Live/Mock 隔离及删杯级联清理）。`PortableAiSessionSync` MUST 同步全局与单杯会话（向后兼容 `shotScopeId: String?`、槽键 `::shot::`、墓碑与接收端本地重加密），同时严禁跨端同步咖啡机密码与 API Key。

#### Scenario: Per-shot session isolates conversation history and rejects cross-slot AAD replay
- **GIVEN** 同一 `(profileId, modelId)` 下先后在全局会话与两杯不同 `shotScopeId` 会话中落盘加密历史
- **WHEN** 切换 `activeSessionScopeShotId` 加载各槽，或将杯 A 密文复制到杯 B / 全局槽尝试解密
- **THEN** 全局会话与各单杯会话 SHALL 互不串台且独立持久化；被篡改搬运的密文 MUST 因 AAD 不匹配立即拒绝解密并故障闭锁

#### Scenario: Deleting a shot removes all per-shot encrypted session slots and syncs deletion tombstones cleanly
- **GIVEN** 某杯萃取曾在多个 Provider/Model 下产生多份 `shot-<shotIdSlug>-*.v1` 会话，并在设备 A/B 间通过 `PortableAiSessionSync` 同步
- **WHEN** 用户在设备 A 删除该萃取记录或清空单杯会话并触发跨端同步
- **THEN** 本地匹配的单杯密文与 `.bak` MUST 被彻底清除而不影响全局及其他杯会话；同步载荷 MUST 同步有效单杯会话与删除墓碑，并在接收端以本机主密钥与单杯 AAD 重加密（实机双端同步归为待真机验收）

### Requirement: Human-Viewable Synced AI Attachment Previews Under Strict Privacy and Budget Bounds
`AiTranscriptMessage` 与 `AiTurnInput` SHALL 携带向后兼容 `attachmentPreviews: [AiTranscriptAttachmentRef]`（`decodeIfPresent ?? []`）供气泡缩放查看，本地密文不内嵌图像字节。`PortableAiSessionSync` SHALL 随记录保留 `attachmentPreviews` 并在 `syncedAttachmentPayloads` 中以去 EXIF 有界 JPEG（单图 `<= 220 KB`，严守 `CloudDriveSyncSpec.maxJsonFileBytes` 优先淘汰最旧图）跨端同步；接收端 MUST 校验 JPEG 魔数与 `<= 260 KB`、拒符号链接并落盘 `<sandbox>/ai/synced_previews/`（`0o700`+免备份），同时继续剥离原始 `AiInlineImagePayload` 与密钥。

#### Scenario: Legacy encrypted transcript decodes cleanly while synced previews materialize safely on peer device
- **GIVEN** 磁盘存在缺少 `attachmentPreviews` 的旧加密会话，另有一条附带 3×3 无底拼图与用户照片的新消息经 `PortableAiSessionSync` 导出并在对端设备导入
- **WHEN** 解码旧会话并对新消息执行导出与接收端导入
- **THEN** 旧会话 SHALL 无错解码为 `attachmentPreviews == []`；对端导入 MUST 校验 JPEG 魔数与大小上限，将预览图安全写入 `0o700` 免备份的 `<sandbox>/ai/synced_previews/<id>.jpg` 并更新 `relativeMediaPath` 供缩放分享

#### Scenario: Sync budget guard drops oldest preview payloads first while keeping prompt binaries and secrets excluded
- **GIVEN** 多个会话附带大量预览图逼近 `CloudDriveSyncSpec.maxJsonFileBytes`，且消息文本混入疑似 API Key 或 `data:image/jpeg;base64,...` 以及原始 `AiInlineImagePayload`
- **WHEN** `PortableAiSessionSync` 编码并校验跨设备同步文件
- **THEN** `ai_sessions.json` 总字节 MUST 严格低于上限（优先淘汰最旧预览载荷而不丢正文），`PortableAiCanonicalMessage` MUST 继续剥离原始提示词图并脱敏敏感凭证，且 23 组偏好与 `ai/` 备份排除保持不变
