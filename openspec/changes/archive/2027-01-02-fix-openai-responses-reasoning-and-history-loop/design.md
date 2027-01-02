# Design: OpenAI Responses Encrypted Reasoning Replay & History Tool Clarity

## 1. OpenAI Responses API Stateless Reasoning Continuity (`HoyiAI`)
- **Request encoding (`OpenAIResponsesAdapter.buildURLRequest`)**:
  - When `request.thinkingEnabled && request.profile.capabilities.supportsReasoningEffort` and `effort != "none"`, set `payload["reasoning"] = ["effort": effort]` AND `payload["include"] = ["reasoning.encrypted_content"]`.
  - When thinking is disabled, omit both `reasoning` and `include` (preserving `testConnection` and non-thinking payload hygiene).
- **SSE collection (`OpenAIResponsesSseCollector`)**:
  - Track `type == "reasoning"` output items observed in `response.output_item.done` and `response.completed.response.output`, ordered by `output_index` / insertion order and deduplicated by item `id` (or `output_index`).
  - Retain only items containing a non-empty string `encrypted_content`, keeping verbatim fields (`type: "reasoning"`, `encrypted_content`, `summary` defaulting to `[]`, plus optional `id` and `status`), bounded by `512 KiB` per turn and `maxResponseBytes` accounting.
  - Serialize retained items as a canonical JSON array string into `AiCanonicalCompletion.responsesReasoningItemsJSON` -> `AiCanonicalMessage.responsesReasoningItemsJSON` (optional `Codable` decoded via `decodeIfPresent` for 100% backward compatibility).
- **Safe Same-Turn Replay & Commit Stripping**:
  - In `OpenAIResponsesAdapter.encodeInputItems`, determine `lastUserIndex = messages.lastIndex(where: { $0.role == .user })`.
  - Only for `.assistant` messages at `index > lastUserIndex` that ALSO emit at least one following item (`!msg.text.isEmpty || !msg.toolCalls.isEmpty`), parse `msg.responsesReasoningItemsJSON` and emit those verbatim `reasoning` dictionaries IMMEDIATELY BEFORE the assistant's `message` / `function_call` items. Never emit an orphaned `reasoning` item and never emit `reasoning_content`.
  - Before `AiChatEngine` persists `workingHistory` into `AiSessionStore`, clear `responsesReasoningItemsJSON` on all messages so encrypted blobs never bloat the 3 MiB session cap, never enter LAN/iCloud portable sync, and never trigger cross-key/cross-org 400 errors on future sessions.

## 2. Non-Destructive Soft Deduplication (`AiChatEngine`)
- Preserve 100% of declared tools in `turnRequest.tools` under default `AiRequestBudgetConfiguration.unlimited` — never prune individual tools and never force `tools: []` due to soft cache hits.
- Soft cache guards (returning structured `dataOnly: true` JSON without removing any tool):
  1. `already_fetched`: Exact canonicalized stored read-only query (with empty/whitespace/null filters stripped) already succeeded in this turn.
  2. `all_history_already_fetched`: An unfiltered `extraction_history` query at `offset == 0` already succeeded with `allRecordsReturned == true` (`!truncated`), and the model issues another unfiltered `extraction_history` call in the same turn. Explicitly filtered `extraction_history` queries (`shotId`, `curveId`, `beanId`, `beanQuery`, etc.) continue to execute freely.
  3. `repeated_tool_error_guard`: Existing soft guard after 3 consecutive errors on the same tool.

## 3. Extraction History Normalization, Error Honesty & Sanitized Diagnostics
- Normalize empty/whitespace-only string filters (`shotId`, `curveId`, `beanId`, `beanQuery`) to `nil` in `AiToolRegistry.executeExtractionHistory` and `OpenMcpToolRegistry.executeListExtractionHistory` (`DomainReadOnlyQuery`).
- Map `status == "invalid_arguments"` from `DomainReadOnlyQuery.extractionHistory` and `ExtractionSamplesProjection.readAsync` to `isError: true`.
- Emit `unfilteredTotal: entries.count`, `allRecordsReturned: Bool` (true when unfiltered, `offset == 0`, `!truncated`), and a concise `hint` when `matching.isEmpty && !entries.isEmpty`.
- Add strictly closed-set, zero-PII diagnostic fields to `AiDiagnosticRecorder` (`outcome`, `argKeys`, `itemCount`, `totalCount`, `usedResponsesAPI`, `replayedReasoningCount`) and `isGuarded: Bool` to `AiToolStepPreview` / `AiStreamProgressView`.
