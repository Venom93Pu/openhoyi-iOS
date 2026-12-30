# Design: M5g AI History Reconciliation & Authoritative Metadata

## Architecture & Data Flow

1. **Authoritative History Reconciliation (`ShotHistoryStore` -> `BrewJournalStore`)**:
   - `BrewJournalObservation.init(shotHistoryEntry:)` converts any `ShotHistoryEntry` into a validated `BrewJournalObservation`, clamping legacy out-of-range fields safely (`slot` in `1...9`, `observedSampleCoverageMs > 0`, `endedAtMs >= startedAtMs`, `elapsedMs >= 0`, `observedMachineElapsedSeconds` in `0...65_535`) so reconciliation never aborts on legacy records.
   - `AppShellStore.refreshHistory()` reconciles non-`.notStarted` `ShotHistoryStore` entries into `BrewJournalStore.reconcileRecent(_:)` (which preserves existing user `BrewJournalNotes` and non-regression invariants) and updates `brewJournalEntries`.
   - Both `AppShellStore+M5bAI.extractionHistoryEntries()` and `OpenMcpToolRegistry` (`list_extraction_history`, `get_extraction_samples`) additionally perform a read-only in-memory merge with non-`.notStarted` `ShotHistoryStore` entries so even pre-reconcile queries never drop a saved shot.

2. **Additive `extraction_history` Projection (`DomainReadOnlyQuery`)**:
   - Add optional `curveDisplayNames: [String: String] = [:]` to `DomainReadOnlyQuery.extractionHistory(...)`.
   - Emit additive keys on each item while keeping all 18 existing keys intact:
     - `curveName`: resolved from `curveDisplayNames[obs.curveId]` or built-in passive fallback (`manual` / `lever-auto`), else `null`.
     - `slot`: integer `obs.slot` (`1...9`) or `null`.
     - `slotLabel`: closed-set deterministic label (`A`..`E`, `left_lever_manual`, `app_custom`, `preset_8`, `right_lever_auto`) or `null`.
     - `stopReason`: trimmed `obs.reason` (max 120 UTF-16 chars) or `null`.
     - `endedAtEpochMs`: `obs.endedAtMs` or `null`.
     - `elapsedMs`: `obs.elapsedMs` or `null`.

3. **Prompt & Tool Description Alignment (`HoyiAI`)**:
   - Update `AiPromptTemplates.buildSystemPrompt` (zh + en) to reference exact JSON keys (`curveId`, `curveName`, `slot`, `slotLabel`, `status`, `stopReason`, `observedDurationSeconds`, `elapsedMs`, `finalWeightGrams`, `beanId`, `beanName`, `doseGrams`, `grind`, `taste`, `nextAdjustment`, `rating`).
   - Instruct the model that:
     - When `extraction_history` provides explicit `curveId`/`curveName`/`slot`/`slotLabel`, treat that record as authoritative and read `custom_curve_document(id: curveId)` directly rather than guessing other preset slots.
     - Authoritative completion (`status`, `stopReason`, duration) comes from `extraction_history`; `extraction_samples` captures in-shot `0x80` frames only, so a trailing `brewing: true` sample row is expected protocol behavior and MUST NOT be misread as an uncaptured shot end.
