# fix-ai-review-locale-and-settled-drip-weight Specification

## Purpose
规范自动 AI 单杯点评与对话提示词与 App 当前显示语言保持一致（简体中文 / English），并规范连秤萃取（含预测提前停泵）停泵后非阻塞采集余滴稳定终重、原子回写历史与日志及延迟触发自动 AI 点评的行为边界。

## Requirements

### Requirement: Locale-Matched Automatic AI Shot Review and Chat Prompts
`ShotReviewWire`, `AutomaticShotReviewController`, `AiMockDemoEngine`, and `AiPromptTemplates` MUST follow the app's active display language (`zh-Hans` vs `en`). When `localeIsZh` is true, automatic 3-line shot review prompts SHALL explicitly instruct the model to write all three JSON slot values (`good`, `deviation`, `nextCup`) in Simplified Chinese while keeping exact ASCII JSON keys and strict UTF-16 length limits (`1...115` per slot, `<= 360` total). When `localeIsZh` is false, prompts SHALL instruct concise natural English.

#### Scenario: Simplified Chinese app locale generates Chinese automatic shot review prompt
- **WHEN** `ShotReviewWire.buildPayload(points:localeIsZh: true, finalSettledWeightHundredthsGram: 3600)` is invoked
- **THEN** `systemPrompt` and `userPrompt` explicitly require Simplified Chinese output for `good`, `deviation`, and `nextCup` while preserving strict JSON key and length rules, and the data-only JSON includes `"finalSettledWeightGrams":36`.

#### Scenario: English app locale generates English automatic shot review prompt and Mock review
- **WHEN** `ShotReviewWire.buildPayload(points:localeIsZh: false)` or `AiMockDemoEngine.generateSyntheticShotReview(shotId:points:localeIsZh: false)` is invoked
- **THEN** the prompt and generated synthetic review are written in concise English and still pass `ShotReviewWire.parseThreeSlotJSON`.

### Requirement: Non-Blocking Settled Post-Stop Drip Weight Persistence and AI Review Coordination
When a scale-connected extraction finishes (including Predictive Stop-by-Weight and standard target-weight stops), `PostStopDripObserver` and `AppShellStore` SHALL record the settled final cup weight after post-stop dripping completes without blocking standby, UI navigation, or subsequent machine controls. `PostStopDripObserver` MUST keep `AdaptiveStopLagStore` lag-learning rejection gates intact while still emitting a validated `PostStopSettledWeight` on normal settle, slow-flow settle, or early cup removal (using the pre-lift peak, never a zero/negative drop or abnormal `> 15.0 g` spike). `ShotHistoryStore` and `BrewJournalStore` SHALL atomically update the finalized shot's weight without changing `elapsedMs`, user tasting notes, or `notesUpdatedAtMs`, and automatic AI shot review SHALL wait up to the bounded drip window so it analyzes the final settled yield.

#### Scenario: Predictive stop records settled cup yield after post-stop drip without altering duration
- **WHEN** predictive stop triggers at `34.5 g` (`3450` cg) and the scale settles at `36.0 g` (`3600` cg) during the 3.5-second post-stop drip window
- **THEN** `PostStopDripObserver` emits both a `PostStopDripObservation` for lag learning and a `PostStopSettledWeight` of `3600` cg, `ShotHistoryStore.updateFinalWeight` and `BrewJournalStore.updateFinalWeight` update the persisted shot weight to `3600` cg without modifying `elapsedMs` or `notesUpdatedAtMs`, and the deferred automatic AI shot review receives `36.0 g` as the final yield.

#### Scenario: Early cup lift preserves peak dripped yield while rejecting lag learning
- **WHEN** a shot stops at `34.5 g`, rises to `35.9 g` at `1.8 s`, and the user lifts the cup at `2.1 s` causing a drop exceeding `3.0 g`
- **THEN** `PostStopDripObserver` rejects lag learning with `.cupRemovedOrNegativeJump` (so `AdaptiveStopLagStore` is not mutated) while emitting `PostStopSettledWeight` with `settledNetHundredthsGram = 3590` and `settledFromPeakBeforeCupRemoval = true`.

#### Scenario: Abnormal weight spike or tare epoch change never overwrites shot weight
- **WHEN** a weight jump exceeds `15.0 g` or `scaleEpoch` changes during the post-stop drip window
- **THEN** `PostStopDripObserver` rejects both lag learning and settled weight (`settledWeight == nil`), preserving the originally recorded shot weight intact.
