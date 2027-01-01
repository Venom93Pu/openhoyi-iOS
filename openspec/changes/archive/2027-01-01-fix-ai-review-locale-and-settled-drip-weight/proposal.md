# Change: Align Automatic AI Shot Review Language with App Locale & Record Settled Post-Stop Drip Weight

## Why
Real-hardware brewing on iPad with OpenAI Official and Predictive Stop-by-Weight enabled surfaced two UX/data-fidelity bugs:
1. **AI Auto-Review Language Mismatch**: `ShotReviewWire.systemPrompt` is hardcoded in English with no locale directive, so when the app runs in Simplified Chinese (`zh-Hans`), providers like OpenAI/Claude/Gemini return English automatic shot reviews inside Chinese UI cards.
2. **Premature Pump-Stop Weight Persisted Instead of Final Settled Yield**: When Predictive Stop-by-Weight (or target-weight stop) stops the pump early (e.g., at `34.5 g` for a `36.0 g` target), `AppShellStore` records `ShotHistoryStore` / `BrewJournalStore` final weight and fires automatic AI review immediately at pump stop—before the 3.5-second post-stop drip finishes (`+1.5 g -> 36.0 g`). `PostStopDripObserver` observes the settled weight solely for `AdaptiveStopLagStore` and never updates the persisted shot record, samples, or AI review input.

## What Changes
- **Locale-Matched AI Prompts (`HoyiAI`, `HoyiApp`)**:
  - Add `ShotReviewWire.systemPrompt(localeIsZh:)` and `localeIsZh` + optional `finalSettledWeightHundredthsGram` parameters to `ShotReviewWire.buildPayload(...)`, `AutomaticShotReviewController.reviewShotIfEligible(...)`, and `AiMockDemoEngine.generateSyntheticShotReview(...)`.
  - Wire `AppAiCoordinator` to pass live `localeIsZhProvider()` into automatic shot reviews (both Live and Mock) and add explicit reply-language directives to `AiPromptTemplates.buildSystemPrompt(...)`.
- **Non-Blocking Post-Stop Settled Weight Recording (`HoyiSession`, `HoyiBluetooth`, `HoyiData`, `HoyiApp`)**:
  - Extend `PostStopDripObserver` with `PostStopSettledWeight` and `PostStopDripResolution`: still enforce strict lag-learning rejection gates (`AdaptiveStopLagStore` untouched on cup lift, slow flow, or non-target-weight stops), while capturing safe final settled cup weight (`settledNetHundredthsGram` and `settledRawHundredthsGram`) across normal 3.5s settle, slow-flow settle, and early cup-removal peak (never accepting abnormal spikes or scale-epoch jumps).
  - Surface `isPostStopDripObserving` and `completedPostStopDripResolution` on `LiveRuntimeSnapshot` (strictly non-blocking, zero BLE writes, decoupled from `isShotActiveOrUnsettled` and `machineWritePendingBusy`).
  - Add atomic `ShotHistoryStore.updateFinalWeight(id:weightHundredthsGram:)` and `BrewJournalStore.updateFinalWeight(id:weightHundredthsGram:)` (preserving user tasting notes and `notesUpdatedAtMs`).
  - Coordinate `AppShellStore` so shots finalizing while `postStopDripObserver` is active persist immediately (zero hardware/UI blocking), update final weight + append one `brewing=false` post-stop settled `ShotPoint` once the drip settles, refresh history UI, and fire automatic AI shot review + cloud/LAN sync with the authoritative settled weight (or flush immediately if a new shot starts or timeout fires).

## Impact
- Affected modules: `HoyiSession`, `HoyiBluetooth`, `HoyiData`, `HoyiAI`, `HoyiApp`, and corresponding unit test targets.
- Zero breaking changes to backup/sync schemas, existing TSV sample formats, or BLE safety gates.
