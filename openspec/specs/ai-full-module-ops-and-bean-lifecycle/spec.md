# ai-full-module-ops-and-bean-lifecycle Specification

## Purpose
定义 OpenHOYI iOS/iPadOS 与上游 PR #384 对齐的豆仓 v4 软删除生命周期、共享事务与无损撤销引擎（`BeanLifecycleOps`）、HOYI.AI 全模块风险分级确认卡片与同轮先读后改（Read-Before-Mutate）门禁、以及 BeanShelf 软删除隔离与 Open MCP 豆仓写工具规格。

## Requirements

### Requirement: BeanMetadataStore v4 Soft-Delete and Cross-Device Sync Compatibility
`BeanMetadataStore` MUST support schema version 4 batch soft-delete fields (`deleted: Bool`, `deletedAtMs: Int64?`) while remaining fully compatible with schema v1–v3, automatically downgrading writes to v3 when no batch is soft-deleted. Cross-device sync (`CloudDriveSyncModels` / `CloudDriveSyncMerge`, powering both LAN Full Sync and iCloud Drive Sync) SHALL propagate `deleted` and `deletedAtMs` while decoding legacy payloads without those keys safely.

#### Scenario: Soft-delete writes schema v4 and restores cleanly to v3
- **WHEN** a batch is soft-deleted via `BeanMetadataStore.setDeleted(batchId:deleted:true)` and later restored via `restore(batchId:)`
- **THEN** the persisted file encodes `schema = 4` with `deleted = true`, `archived = true`, `storageStatus = DONE`, and non-negative `deletedAtMs` while soft-deleted, and automatically encodes `schema = 3` again once no soft-deleted batches remain.

#### Scenario: Cross-device sync propagates soft-delete without breaking legacy payloads
- **WHEN** Device A soft-deletes a bean batch and syncs with Device B over LAN Full Sync or iCloud Drive Sync, or reads a legacy `beans.json` lacking `deleted`
- **THEN** Device B receives `deleted = true` and hides the batch everywhere, while legacy JSON payloads decode cleanly with `deleted = false`.

### Requirement: Shared Transactional BeanLifecycleOps with Lossless Undo and Hardware Safety Guards
`BeanLifecycleOps` in `HoyiData` SHALL execute stock calibrations, batch mark-done/restore/soft-delete, default-bean changes, next-cup preparation, and historical shot cleanup with optional bean refund while returning lossless undo tokens. It MUST NEVER mutate or remove existing `BeanInventoryStore` ledger entries, MUST refuse zeroing/mark-done/soft-delete/shot-cleanup on any batch or shot claimed by an active extraction, and MUST reconcile `DefaultBeanPreferenceStore` rollover/clear and pending `BeanPreparationStore` cancellation consistently.

#### Scenario: Active extraction blocks destructive bean and shot mutations
- **WHEN** a batch is claimed by an unsettled extraction (`shotId != nil && !associated`) or a shot is active in `ShotHistoryStore`
- **THEN** `BeanLifecycleOps` MUST reject `markDoneBatches`, `softDeleteBatches`, zeroing `adjustStock`, and `cleanupShots` without mutating disk state.

#### Scenario: Stock adjust, soft-delete, and shot cleanup undo losslessly
- **WHEN** a user or AI action card executes `adjustStock`, `markDoneBatches`, `softDeleteBatches`, or `cleanupShots(revertBeans: true)` and subsequently invokes its matching undo operation
- **THEN** stock is restored solely via append-only `ADJUST` events, batch metadata and default-bean/preparation state revert cleanly, and cleaned shots + journal notes + sample TSV points are restored via `BrewJournalStore.restore` and `ShotHistoryStore.restore`.

### Requirement: HOYI.AI Full-Module Confirmed Operations and Read-Before-Mutate Guardrails
`HoyiAI` and `HoyiData/DomainBridge` SHALL expose `bean_ledger` plus 7 new proposal tools (`propose_bean_stock_adjust`, `propose_bean_lifecycle`, `propose_bean_preparation`, `propose_shot_cleanup`, `propose_curve_meta`, `propose_delete_curve_or_sequence`, `propose_preset_slot`), allow up to 6 deduplicated action cards per turn, support explicit `null` field clearing and `lastGrind` on bean edits and brew reviews, support `untilMs` filtering on `extraction_history` without shrinking `v0.7.2` unlimited turn budgets, and enforce same-turn Read-Before-Mutate ID allowlists while surfacing sanitized validation errors (`<= 240` chars). AI MUST NEVER control hardware or save changes without explicit user confirmation on an action card.

#### Scenario: Unread IDs and wildcard deletes are rejected before staging a card
- **WHEN** the model calls a mutation proposal tool referencing a `batchId`, `beanId`, `shotId`, `curveId`, or `sequenceId` not observed via a read tool in the same turn, or attempts to delete built-in factory curves / preset sequences
- **THEN** `AiToolRegistry` MUST reject the call with `status: "invalid_arguments"` and a concise sanitized `error` message, staging zero action cards.

#### Scenario: Multiple complementary cards coexist in a single turn up to cap
- **WHEN** the model reads inventory and stages both a soft-delete card for an old batch and a create-bean card for a new batch in the same turn
- **THEN** both cards are staged cleanly (up to 6 distinct cards per turn, deduplicated by fingerprint) with zero direct writes until the user confirms each card.

### Requirement: BeanShelf Soft-Delete Isolation and Open MCP Bean Parity
`BeanShelfSyncBackend` SHALL exclude unlinked soft-deleted batches from export and export already-linked soft-deleted batches as `DONE`, `archived = true`, `balanceMg = 0` without altering ledger event indices. `OpenMcpToolRegistry` SHALL filter soft-deleted batches from `list_beans`/`get_bean_detail`, expose `isDefaultBean` and top-level `defaultBean`, and add `set_default_bean` and `delete_bean_batch` strictly gated by `write:beans` scope and audit logging.

#### Scenario: Open MCP write:beans tools enforce scope and soft-delete invariants
- **WHEN** an authorized MCP client invokes `set_default_bean` or `delete_bean_batch` with `write:beans` scope (and an unauthorized read-only client tries the same)
- **THEN** the read-only client is rejected with forbidden scope error, while the authorized client updates default bean or soft-deletes explicit batch IDs via `BeanLifecycleOps` and records an audit log entry.

### Requirement: Responsive Beans Lifecycle UI and Risk-Tiered AI Action Cards
Across both iPad landscape and iPhone portrait/landscape (including iPhone 18 Pro Max) with `>= 48×48pt` touch targets and `.hoyiTypeBoundary()` stack-depth boundaries (`DEMANGLE_BAILOUTS == 0`, `MAX_DEMANGLED < 12,000`), all bean views and resolvers MUST exclude soft-deleted batches, display an empty active-stock state with an archive toggle when only archived batches remain, and expose manual "标记喝完" and "删除批次" (with destructive confirmation and a 6-second top Undo banner) in Bean Detail. AI action cards MUST provide 1-tap apply + inline Undo for lightweight reversible operations and item selection + destructive red confirmation + inline Undo for destructive operations (`BEAN_DELETE`, `SHOT_CLEANUP`, `CURVE_DELETE`).

#### Scenario: All-archived beans show clean empty state and manual delete offers 6s Undo
- **WHEN** all non-deleted batches are marked finished/archived or a user deletes a batch from Bean Detail on iPad or iPhone
- **THEN** the active bean list renders the all-archived empty state with a show-archived toggle without leaking archived grams into active totals, and deleting a batch displays a destructive confirmation followed by a 6-second Undo banner that restores the batch cleanly.

#### Scenario: Software vs real-hardware verification boundary is preserved
- **WHEN** verification and release packaging complete
- **THEN** SwiftPM unit tests, loopback MCP/BeanShelf/LAN sync tests, dual-simulator Mock XCUITests (iPad Pro 11" M5 + iPhone 18 Pro Max), and Release `arm64` stack-depth audit verify software behavior, while live hardware BLE/active-extraction interception and live multi-provider AI API sessions remain explicitly documented as pending physical-device acceptance.
