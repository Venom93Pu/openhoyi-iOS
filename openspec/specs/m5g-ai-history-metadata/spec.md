# m5g-ai-history-metadata Specification

## Purpose
Ensure every persisted non-`NOT_STARTED` extraction record in `ShotHistoryStore` is reconciled into `BrewJournalStore` and exposed with authoritative curve name, slot identity, completion status, and stop reason across both HOYI.AI and Open MCP read-only tools.

## Requirements

### Requirement: Automatic Shot History to Brew Journal Reconciliation
The app SHALL reconcile non-`NOT_STARTED` entries from `ShotHistoryStore` into `BrewJournalStore` during history refresh without overwriting existing user tasting notes, and read-only AI and Open MCP history queries MUST include non-`NOT_STARTED` `ShotHistoryStore` entries via read-only merge fallback if not yet reconciled.

#### Scenario: Legacy shot missing from BrewJournalStore remains visible to AI
- **WHEN** a finished shot exists in `ShotHistoryStore` with `status == .ended` and `curveId == "factory-v3-012"` before `BrewJournalStore` has observed it
- **THEN** history reconciliation imports its observation while preserving any existing user notes, and `extraction_history` returns that shot with `status: "ENDED"` and its authoritative `curveId`.

### Requirement: Authoritative Curve, Slot, and Stop Metadata in Extraction History
`DomainReadOnlyQuery.extractionHistory` SHALL retain all existing JSON fields and additively emit `curveName`, `slot`, `slotLabel`, `stopReason`, `endedAtEpochMs`, and `elapsedMs` for both HOYI.AI and Open MCP consumers.

#### Scenario: Completed quantitative shot exposes slot label and stop reason
- **WHEN** `DomainReadOnlyQuery.extractionHistory` projects an ended shot with `curveId == "factory-v3-012"`, `slot == 7`, `reason == "TARGET_WEIGHT"`, and `curveDisplayNames["factory-v3-012"] == "中烘 Slayer 式定量"`
- **THEN** the item includes `"curveName": "中烘 Slayer 式定量"`, `"slot": 7`, `"slotLabel": "app_custom"`, and `"stopReason": "TARGET_WEIGHT"` alongside all existing fields.

### Requirement: Prompt Guidance for Authoritative History Status and Slot Identity
`AiPromptTemplates.buildSystemPrompt` MUST reference exact `extraction_history` JSON field names and instruct the model to rely on `extraction_history` for authoritative `curveId`/`curveName`/`slot`/`slotLabel`/`status`/`stopReason` rather than guessing preset slots or mistaking a trailing `brewing: true` sample row for an incomplete recording.

#### Scenario: Focused single-shot prompt cites exact metadata fields and end-of-shot semantics
- **WHEN** `AiPromptTemplates.buildSystemPrompt` is generated for a focused `selectedHistoryId` in Chinese or English
- **THEN** the prompt names `curveId`, `curveName`, `slotLabel`, `status`, and `stopReason`, and states that a trailing `brewing: true` row in `extraction_samples` is normal `0x80` telemetry rather than a missing shot end.
