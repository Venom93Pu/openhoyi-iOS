# Proposal: M5g AI History Reconciliation & Authoritative Metadata

## Why

Real-device testing on `v0.5.2-m5f` exposed two read-only history gaps for HOYI.AI:
1. `BrewJournalStore.reconcileRecent(_:)` was never called in `AppShellStore`, so shots present only in `ShotHistoryStore` disappeared from `extraction_history` while `extraction_samples` succeeded—forcing AI to guess preset slots from raw telemetry.
2. `DomainReadOnlyQuery.extractionHistory` omitted `curveName`, `slot`, `slotLabel`, `stopReason`, `endedAtEpochMs`, and `elapsedMs`, and lacked prompt guidance explaining that trailing `brewing: true` `0x80` sample rows are normal once `extraction_history` reports `ENDED`.

## What Changes

- Add `BrewJournalObservation(from: ShotHistoryEntry)` and wire `BrewJournalStore.reconcileRecent(_:)` into `AppShellStore.refreshHistory()` plus read-only merge fallbacks in both HOYI.AI (`AppShellStore+M5bAI`) and Open MCP (`OpenMcpToolRegistry`), excluding `.notStarted` entries.
- Extend `DomainReadOnlyQuery.extractionHistory` additively with `curveName`, `slot`, `slotLabel`, `stopReason`, `endedAtEpochMs`, and `elapsedMs` (preserving 100% of existing keys and schemas).
- Align `AiPromptTemplates` and `AiToolRegistry` descriptions with exact `extraction_history` JSON keys and explicitly clarify that completion state (`status`, `stopReason`) comes from `extraction_history` rather than expecting a trailing `brewing: false` row in `extraction_samples`.

## Impact

- Purely read-only / journal-reconciliation improvement; zero BLE, machine-control, or hardware safety-gate changes.
- Strictly backward-compatible with all existing `BrewJournalStore`, `ShotHistoryStore`, `HoyiAI`, and `HoyiNetwork` Open MCP consumers.
