## 1. AI Locale Parity & Settled Yield Payload (`HoyiAI`, `HoyiApp`)

- [x] 1.1 Update `Sources/HoyiAI/ShotReview/ShotReviewWire.swift` with `systemPrompt(localeIsZh:)`, `localeIsZh`, and optional `finalSettledWeightHundredthsGram` in `buildPayload(...)`.
- [x] 1.2 Update `Sources/HoyiAI/ShotReview/AutomaticShotReviewController.swift`, `Sources/HoyiAI/Mock/AiMockDemoEngine.swift`, and `Sources/HoyiAI/Agent/AiPromptTemplates.swift` to honor `localeIsZh` and pass `finalSettledWeightHundredthsGram`.
- [x] 1.3 Wire `localeIsZhProvider()` and settled final weight through `Sources/HoyiApp/AI/AppAiCoordinator.swift`.

## 2. Post-Stop Settled Weight Capture & Atomic Persistence (`HoyiSession`, `HoyiBluetooth`, `HoyiData`, `HoyiApp`)

- [x] 2.1 Extend `Sources/HoyiSession/PredictiveStopPolicy.swift` (`PostStopSettledWeight`, `PostStopDripResolution`, `PostStopDripObserver` slow-flow / non-target-weight / early-cup-lift peak handling while preserving strict lag-learning gates).
- [x] 2.2 Surface `isPostStopDripObserving` and `completedPostStopDripResolution` on `LiveRuntimeSnapshot` in `Sources/HoyiBluetooth/LiveRuntimeBridge.swift` and start non-blocking post-stop observation whenever a scale with a confirmed baseline completes a shot.
- [x] 2.3 Add atomic `ShotHistoryStore.updateFinalWeight(id:weightHundredthsGram:)` and `BrewJournalStore.updateFinalWeight(id:weightHundredthsGram:)` in `HoyiData`.
- [x] 2.4 Update `Sources/HoyiApp/Shell/AppShellStore.swift` and `Sources/HoyiApp/Shell/AppShellStore+BrewOverrides.swift` to defer automatic AI shot review & cloud/LAN shot-settled sync across the bounded post-stop drip window, persist settled final weight + settled tail `ShotPoint`, refresh history UI live, and flush cleanly on new shot/mode switch/timeout.

## 3. Verification, OpenSpec Archive & Release

- [x] 3.1 Add unit tests covering `ShotReviewWire` zh/en prompts + `finalSettledWeightGrams`, `AiMockDemoEngine` zh/en reviews, `PostStopDripObserver` normal/early-cup-lift/slow-flow/spike/epoch cases, and `ShotHistoryStore` / `BrewJournalStore` `updateFinalWeight`; pass `swift test` 100%.
- [x] 3.2 Run `xcodegen generate`, Simulator `HoyiApp` build, targeted dual-simulator XCUITests, OpenSpec archive & strict validation, Release `arm64` build + stack-depth audit, `v0.9.1` IPA packaging, `audit_public_safety.py`, push & GitHub Release `v0.9.1`.
