## 1. HoyiData: v4 Soft-Delete, Restore, BeanLifecycleOps & Sync Compatibility

- [x] 1.1 Upgrade `Sources/HoyiData/BeanMetadataStore.swift` to schema v4 (`deleted`, `deletedAtMs`, automatic v3 downgrade write, `isDeleted`, `setDeleted`, `markDoneAndArchive`, `restore`).
- [x] 1.2 Add `BrewJournalStore.restore(_:)` in `Sources/HoyiData/BrewJournalStore.swift` and `ShotHistoryStore.restore(_:)` + `find(id:)` / `isActive(id:)` in `Sources/HoyiData/ShotHistoryStore.swift`.
- [x] 1.3 Create `Sources/HoyiData/BeanLifecycleOps.swift` implementing CAS `adjustStock`/`undoStockAdjust`, `markDoneBatches`/`restoreBatches`/`softDeleteBatches`/`undoLifecycle`, `setDefaultBean`/`clearDefaultBean`/`undoDefaultBean`, `prepareDose`/`clearPreparation`/`undoPreparation`, and `cleanupShots`/`undoShotCleanup` with active-extraction and default-bean rollover guards.
- [x] 1.4 Filter soft-deleted batches in `DefaultBeanResolver.swift`, `DomainReadOnlyQuery.swift` (adding `isDefaultBean`, `defaultBean`, `beanLedger`, and `untilMs` on `extractionHistory`), and propagate `deleted`/`deletedAtMs` in `Sync/CloudDriveSyncModels.swift` and `Sync/CloudDriveSyncMerge.swift` with backward-compatible decoding.

## 2. HoyiData/DomainBridge & HoyiAI: Full-Module Proposals, Read-Before-Mutate & 6-Card Cap

- [x] 2.1 Extend `DomainProposalModels.swift` and `DomainActionProposalValidator.swift` with v2 proposal structs/cards (`stockAdjust`, `beanLifecycle`, `defaultBean`, `beanPreparation`, `shotCleanup`, `curveMeta`, `curveDelete`, `presetSlot`), `maxCardsPerTurn = 6`, `lastGrind`, explicit `null` clear on `edit_bean_batch` & `propose_brew_review` (`grind <= 160` single-line), optional `category` on `CustomCurveDocument` proposals, and risk-tier flags (`isLightweightDirectApply`, `isDangerConfirm`, `supportsInlineUndo`).
- [x] 2.2 Upgrade `AiProposalSessionCoordinators.swift` (up to 6 deduplicated cards/turn, same-turn Read-Before-Mutate ID allowlists, sanitized `lastError` surfacing) and `AiReadOnlyDataSource.swift` (snapshots for `beanLedger`, `defaultBean`, active extraction/curve checks, refundable mg, affected preset slots).
- [x] 2.3 Upgrade `AiToolRegistry.swift`, `AiPromptTemplates.swift`, `AiContextPolicy.swift`, and `AiMockDemoEngine.swift` with `bean_ledger` + 7 new proposal tools, automatic ID capture from read tool outputs, `untilMs` on `extraction_history` (preserving `v0.7.2` unlimited budget & high pagination), and updated system prompt & schema token budget.

## 3. HoyiNetwork: BeanShelf Soft-Delete Isolation & Open MCP Parity

- [x] 3.1 Update `Sources/HoyiNetwork/BeanShelf/BeanShelfSyncBackend.swift` to exclude unlinked soft-deleted batches and export linked soft-deleted batches as `DONE + archived=true + balanceMg=0` while locking soft-deleted local batches during inbound LWW merge.
- [x] 3.2 Update `Sources/HoyiNetwork/OpenMCP/OpenMcpToolRegistry.swift` and `Sources/HoyiNetwork/Runtime/LanEcosystemCoordinator.swift` so `list_beans`/`get_bean_detail` filter soft-deleted batches & expose `isDefaultBean`/`defaultBean`, and add `set_default_bean` and `delete_bean_batch` under `write:beans` scope.

## 4. HoyiApp: Beans Lifecycle UI & Risk-Tiered AI Action Cards

- [x] 4.1 Filter soft-deleted batches across `AppShellStore+M2.swift`, `BeansWorkbenchView.swift`, `BeanDetailBentoViews.swift`, `BeanEditorSheets.swift`, `HomeView.swift`, and history/review views; add `lastGrind` editing support; fix all-archived empty state & active gram totals.
- [x] 4.2 Add manual "标记喝完" + Undo and "删除批次" (destructive confirm + 6s top Undo banner on Beans tab) in `BeanDetailBentoViews.swift` / `BeansWorkbenchView.swift` / `AppShellStore+M2.swift`.
- [x] 4.3 Wire v2 direct-apply, destructive confirmation (with multi-item selection), and inline Undo handlers in `AppShellStore+M5bAI.swift`, `AppAiCoordinator.swift`, and `AiActionProposalCardView.swift` with `.hoyiTypeBoundary()` and `>= 48×48pt` targets; regenerate project with `xcodegen generate`.

## 5. Verification, OpenSpec Archive, Packaging & Release v0.9.0

- [x] 5.1 Add unit tests covering `BeanMetadataStore` v4/v3, `BeanLifecycleOps` transactions/undo/guards, `CloudDriveSync` & `BeanShelfSync` soft-delete propagation, `HoyiAI` Read-Before-Mutate + 6 cards + 7 new proposals + `bean_ledger` + `untilMs`, and `OpenMcpToolRegistry` `set_default_bean`/`delete_bean_batch`; pass `swift test` 100%.
- [x] 5.2 Run targeted dual-simulator Mock XCUITests (`bash scripts/run_dual_sim_uitests.sh --suite M2BeansAndHistoryUITests,M5bAiWorkbenchUITests,M5cDeviceHubLanUITests`) on both iPad Pro 11" M5 and iPhone 18 Pro Max.
- [x] 5.3 Archive OpenSpec `ai-full-module-ops-and-bean-lifecycle`, replace `TBD` Purpose, pass `openspec validate --all --strict --no-interactive` and `--archived --strict`.
- [x] 5.4 Build Release `arm64`, pass `python3 scripts/audit_release_stack_depth.py` (`DEMANGLE_BAILOUTS == 0`, `MAX_DEMANGLED < 12,000`), package `build/OpenHOYI-v0.9.0-unsigned.ipa` + `build/SHA256SUMS.txt`, update `README.md` / `README_EN.md` / `website/`, pass `python3 scripts/audit_public_safety.py`, push `origin main`, and publish GitHub Release `v0.9.0`.
