# Design: AI Review Locale Parity & Non-Blocking Post-Stop Settled Drip Weight

## 1. AI Language Consistency
- `ShotReviewWire.systemPrompt(localeIsZh: Bool) -> String` generates:
  - `localeIsZh == true`: Simplified Chinese system prompt explicitly requiring `"good"`, `"deviation"`, and `"nextCup"` values to be written in Simplified Chinese (allowing standard physical units such as `bar`, `mL/s`, `°C`, `g`, `s`), keeping exact ASCII JSON keys, `1...115` UTF-16 chars per slot, and `<= 360` total UTF-16 chars.
  - `localeIsZh == false`: English system prompt explicitly requiring concise natural English values.
  - `ShotReviewWire.systemPrompt` remains as `systemPrompt(localeIsZh: false)` for backward compatibility with existing callers/tests.
- `ShotReviewWire.buildPayload` adds defaulted `localeIsZh: Bool = false` and `finalSettledWeightHundredthsGram: Int? = nil`. When `finalSettledWeightHundredthsGram` is provided (`>= 0`), the measured-only JSON includes `"finalSettledWeightGrams": Double(w) / 100.0` so the model uses the settled final cup yield instead of the premature pump-stop reading.
- `AutomaticShotReviewController.reviewShotIfEligible(...)` and `AiMockDemoEngine.generateSyntheticShotReview(...)` accept `localeIsZh` (and `finalSettledWeightHundredthsGram` on the live controller). `AppAiCoordinator` passes `localeIsZhProvider()` dynamically.
- `AiPromptTemplates.buildSystemPrompt(...)` adds an explicit reply-language rule matching `localeIsZh` so interactive HOYI.AI chats never drift from the app's language setting either.

## 2. Non-Blocking Post-Stop Settled Weight Capture
- **Strictly read-only & non-blocking**: `PostStopDripObserver` never sends BLE writes, never holds `shotRecovery`, never sets `isShotActiveOrUnsettled`, and never sets `machineWritePendingBusy`.
- **Decoupled lag learning vs. settled final cup weight**:
  - `PostStopDripObserver` tracks `allowLagLearning: Bool` (true only for `.targetWeight` triggers with `rate >= 0.3 g/s`).
  - On normal 3.5s settle: emits `PostStopSettledWeight` (using 500ms tail average) and, if `allowLagLearning` and `impliedLagMs <= 4000`, emits `PostStopDripObservation` for `AdaptiveStopLagStore`.
  - On early cup lift (`cupRemovedOrNegativeJump`): lag learning rejects as before (`observation == nil`), while if `peakNetHundredthsGram > netAtTriggerHundredthsGram` (strictly within `maxPlausibleDripHundredthsGram`), emits `PostStopSettledWeight` using `peakNetHundredthsGram` (`settledFromPeakBeforeCupRemoval = true`) so final yield is never lost or zeroed when the user picks up the cup early.
  - On `abnormalDripTooLarge` (`> 15.0 g`) or `epochChanged` (tare/reconnect): emits `settledWeight = nil` to reject corrupted spikes and mixed scale epochs.
  - `LiveRuntimeBridge` starts `postStopDripObserver` on `.endedObserved` whenever a scale is ready with a confirmed `displayTareBaseline` (with `allowLagLearning = true` exclusively when `stopReason == .targetWeight && trigger != nil`; and `allowLagLearning = false` using the latest valid net weight for non-target-weight stops so manual/water-limit stops on a scale also capture final drip).
- **Atomic Post-Stop Persistence & AI Review Coordination**:
  - `ShotHistoryStore.updateFinalWeight(id:weightHundredthsGram:)` updates an existing `.ended` entry atomically without altering `elapsedMs` or `endedAtMs`.
  - `BrewJournalStore.updateFinalWeight(id:weightHundredthsGram:)` updates `observation.weightHundredthsGram` atomically without altering `notes` or `notesUpdatedAtMs`.
  - `AppShellStore` appends one `brewing: false, pressure: 0, machineFlow: 0, scaleFlow: 0` post-stop settled `ShotPoint` to `samples-<id>.tsv` / `beverage-samples-<id>.tsv` (keeping `entry.elapsedMs` at pump stop) so history charts, `ShotPhysicsDiagnostics` retention, Visualizer export, Shot Share, Open MCP, and HOYI.AI all stay 100% consistent.
  - While `postStopDripObserver` is active (`<= 3.5s`, bounded by a 5s safety timer), `AppShellStore` defers only automatic AI shot review and post-shot sync notification (never standby, UI interaction, bean deduction, or new shots). Starting a new shot or switching modes immediately flushes any pending deferred review/sync for the previous shot.
