# 第一期「吧台活体中控 + 高级曲线措辞升级」Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver `v0.11.0` Phase 1 for `openhoyi-iOS`: self-learning boiler preheat ETA countdown with foreground chime & background local notification, 3-mode pure-memory PCM acoustic/haptic espresso radar, 5×7 LED dot-matrix OLED dim bar standby with two-tier cup-drop wake, and upstream-aligned clear copy & preset template picker for the Advanced/Traditional curve editors.

**Architecture:** All pure state machines and policies (`PreheatEtaEstimator`, `BrewAcousticRadarPolicy`, `CupWakeDetector`, `BarStandbyDimPolicy`) live in `HoyiPresentation` with zero UIKit/CoreAudio dependencies; device-local preferences & 3-zone EMA slopes live in `HoyiData` under sandbox-isolated local-only groups (`"barista_presence_v1"`, `"preheat_slope_v1"`) so the 23-group Android-compatible `PreferenceGroup` contract remains untouched; `HoyiApp` hosts off-main-thread PCM audio synthesis, lazy `UNUserNotificationCenter` delivery, multi-scene safe brightness capture/restore, and `.hoyiTypeBoundary()`-guarded SwiftUI views.

**Tech Stack:** Swift 6.0, SwiftUI, SwiftPM (8 targets), XcodeGen (`project.yml`), `AVFoundation` (pure-Swift in-memory WAV PCM on serial `DispatchQueue`), `UserNotifications` (local-only, zero extra Entitlements), Swift Testing / XCTest, dual-simulator XCUITest.

**Spec:** [docs/superpowers/specs/2027-01-01-barista-presence-and-advanced-curve-copy-design.md](../../docs/superpowers/specs/2027-01-01-barista-presence-and-advanced-curve-copy-design.md)

## Global Constraints

- **OpenSpec first**: Create and strictly validate `openspec/changes/v011-barista-presence-and-advanced-curve-copy/` (`openspec validate --all --strict --no-interactive` — 0 errors, 0 warnings) before editing any Swift code.
- **Zero hardware safety degradation**: Preserve firmware `1.1.3`–`1.1.6` control gate, `0xBFFF` blocking alarm mask, `Unknown` write no-retry, `F_FULLFSYNC` marker-first barrier, `0x08` lever blocking for advanced curves, and `BarStandbyPolicy.mustDismiss` highest priority.
- **Zero geometry & stack regressions**: Preserve `BoilerTemperatureDialView` `±0.5pt` `brew_dial_face` lock, `PreheatShellStatusCard` `0pt` geometry invariant (`90pt` / `82pt`, single status row), `>= 48×48pt` hit targets, `HoyiNumericStepperRow` keyboard direct input, UIKit `HorizontalChartScrubOverlay`, and Release `arm64` stack-depth gate (`DEMANGLE_BAILOUTS == 0`, `MAX_DEMANGLED < 12,000`, `.hoyiTypeBoundary()` on every static section, zero `LazyVGrid`).
- **23-group sync & sandbox isolation**: Never alter `PreferenceGroup.allCases` (23 groups) or `schemaVersion = 1` sync schemas; isolate all new local preferences cleanly between `live/` and `mock-sandbox/`.
- **Clean boundaries**: Zero third-party analytics/RUM, zero thermal/label printing, zero extra Entitlements or App Extensions, zero company info or hardcoded local paths (`python3 scripts/audit_public_safety.py` 0 findings), personal Git identity (`Venom93Pu` / `6291759+Venom93Pu@users.noreply.github.com`), never commit `OpenHOYI.xcodeproj`.
- **Natural bilingual copy**: Human-friendly zh/en copy everywhere; no dot-matrix target value readout inside `AdvancedCurveEditorView`; never misrepresent boiler stability as measured grouphead saturation; explicitly mark physical hardware observations as `待真机验收`.

## Review Focus

1. **Brightness restoration across all exit/background transitions**: Dimming `UIScreen.brightness` to `0.12` and then backgrounding, firing a blocking alarm, tapping screen, or dismissing standby must unconditionally restore `savedBrightness` (and must never brighten a screen that started `<= 0.12`) — pinned in Task 3 (`BarStandbyDimPolicy`) & Task 4 (`ScreenBrightnessController`).
2. **Non-zero `compensationTenthsG` on existing/imported Schema 4 curves**: Collapsing `末段液重补偿` inside final-stage「安全兜底 · 微调」must auto-expand whenever `compensation != 0` and surface compensation in the collapsed summary so validation failures (`compensation >= finalWeight`) are never trapped behind a hidden panel — pinned in Task 3 (`AdvancedCurveEditorCopyPolicy`) & Task 6 (`AdvancedCurveEditorView`).
3. **Preheat ready alert deduplication, cold-arm threshold & Mock suppression**: Small `±1°C` target nudges (temperature never `>= 5°C` below target), brief `< 10s` stability blips, Mock sandbox mode, or foreground-to-background transitions must never double-fire chime + local notification or spam notifications — pinned in Task 3 (`PreheatEtaEstimator`) & Task 4 (`PreheatReadyNotificationBridge`).
4. **Normal `HotSwitch` 9→6 bar taper false-triggering acoustic channeling alarm**: Programmed pressure step-down drops `R = P / Q_in` by `> 40%` within `1.5s`; the `2.5s` post-stage-switch suppression window must silence that transition while real steady-pressure channeling fires after suppression expires — pinned in Task 3 (`BrewAcousticRadarPolicy`).
5. **`CupWakeDetector` vibration bursts, tare/removal drops & slow drift**: Single-frame bumps (`+15g`), `< 10g` grinder vibrations, cup removal (`-180g`), and slow `< 0.3g/s` drift must not trigger wake, whereas removing and placing a cup after baseline re-lock must trigger `.cupPlaced` — pinned in Task 3 (`CupWakeDetector`).

---

## File Structure Map

| Module | New Files | Modified Files |
|---|---|---|
| `openspec/` | `openspec/changes/v011-barista-presence-and-advanced-curve-copy/{proposal,design,tasks}.md`, `specs/{barista-presence-and-audio,advanced-curve-editor-copy}/spec.md` | — |
| `HoyiData` | `Sources/HoyiData/BaristaPresencePreferences.swift` | — |
| `HoyiDataTests` | `Tests/HoyiDataTests/BaristaPresencePreferencesTests.swift` | — |
| `HoyiPresentation` | `Sources/HoyiPresentation/PreheatEtaEstimator.swift`, `Sources/HoyiPresentation/BrewAcousticRadarPolicy.swift`, `Sources/HoyiPresentation/CupWakeDetector.swift`, `Sources/HoyiPresentation/BarStandbyDimPolicy.swift`, `Sources/HoyiPresentation/AdvancedCurveEditorCopyPolicy.swift` | `Sources/HoyiPresentation/HoyiLocalization.swift` |
| `HoyiPresentationTests` | `Tests/HoyiPresentationTests/V011BaristaPresenceAndCopyTests.swift` | — |
| `HoyiApp` (Services & Shell) | `Sources/HoyiApp/Media/BrewAcousticSynthPlayer.swift`, `Sources/HoyiApp/Shell/PreheatReadyNotificationBridge.swift`, `Sources/HoyiApp/Shell/ScreenBrightnessController.swift`, `Sources/HoyiApp/Shell/AppShellStore+V011BaristaPresence.swift` | `Sources/HoyiApp/Shell/AppShellStore.swift`, `Sources/HoyiApp/Shell/AppShellStore+M2.swift`, `Sources/HoyiApp/Shell/AdaptiveRootShell.swift`, `Sources/HoyiApp/Shell/PreheatShellStatusCard.swift` |
| `HoyiApp` (Home, Standby, Extraction, Settings) | `Sources/HoyiApp/Home/BarStandbyDimOverlayView.swift` | `Sources/HoyiApp/Devices/MaintenanceWizardSheet.swift`, `Sources/HoyiApp/Home/HomeView.swift`, `Sources/HoyiApp/Home/BarStandbyDashboardView.swift`, `Sources/HoyiApp/Extraction/ExtractionView.swift`, `Sources/HoyiApp/Settings/SettingsView.swift` |
| `HoyiApp` (Curves Copy & Polish) | — | `Sources/HoyiApp/Curves/AdvancedCurveEditorView.swift`, `Sources/HoyiApp/Curves/CustomCurveEditorView.swift`, `Sources/HoyiApp/Home/CurvesM1PickerView.swift` |

---

### Task 1: Create Branch, Commit Spec & Author Validated OpenSpec Change

**Files:**
- Create: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/.openspec.yaml`
- Create: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/proposal.md`
- Create: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/design.md`
- Create: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/specs/barista-presence-and-audio/spec.md`
- Create: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/specs/advanced-curve-editor-copy/spec.md`
- Create: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/tasks.md`
- Commit existing: `docs/superpowers/specs/2027-01-01-barista-presence-and-advanced-curve-copy-design.md`, `docs/superpowers/plans/2027-01-01-barista-presence-and-advanced-curve-copy.md`

**Interfaces:**
- Consumes: Approved spec `docs/superpowers/specs/2027-01-01-barista-presence-and-advanced-curve-copy-design.md`
- Produces: Strictly validated OpenSpec baseline on branch `feat/v011-barista-presence-and-curve-copy`

- [ ] **Step 1: Create feature branch with personal Git identity**

Run:
```bash
git checkout -b feat/v011-barista-presence-and-curve-copy && \
git config user.name "Venom93Pu" && \
git config user.email "6291759+Venom93Pu@users.noreply.github.com"
```
Expected: Switched to new branch `feat/v011-barista-presence-and-curve-copy` cleanly off `main`.

- [ ] **Step 2: Scaffold OpenSpec change**

Run: `openspec new change v011-barista-presence-and-advanced-curve-copy`
Expected: Directory `openspec/changes/v011-barista-presence-and-advanced-curve-copy/` created with `.openspec.yaml`.

- [ ] **Step 3: Author `proposal.md` (`## Why` <= 1000 chars), `design.md`, both `specs/*/spec.md` (each Requirement <= 500 chars with English `SHALL`/`MUST` and `#### Scenario:`), and `tasks.md`**

Cover all 4 modules from the approved design doc, explicitly stating zero RUM, zero printing, zero extra Entitlements, unchanged 23-group `PreferenceGroup`, `0pt` rail / `±0.5pt` dial invariants, and `待真机验收` hardware items.

- [ ] **Step 4: Validate OpenSpec strictly**

Run: `openspec validate --all --strict --no-interactive`
Expected: 0 failed, 0 errors, 0 warnings.

- [ ] **Step 5: Commit design doc, plan, and OpenSpec baseline**

```bash
git add docs/superpowers/specs/2027-01-01-barista-presence-and-advanced-curve-copy-design.md \
        docs/superpowers/plans/2027-01-01-barista-presence-and-advanced-curve-copy.md \
        openspec/changes/v011-barista-presence-and-advanced-curve-copy
git commit -m "chore(openspec): add v0.11.0 barista presence and advanced curve copy spec"
```

---

### Task 2: Device-Local Preferences & 3-Zone Preheat Slope Store (`HoyiData`)

**Files:**
- Create: `Sources/HoyiData/BaristaPresencePreferences.swift`
- Test: `Tests/HoyiDataTests/BaristaPresencePreferencesTests.swift`

**Interfaces:**
- Consumes: `PreferencesStore` (`load(groupName:)`, `save(groupName:entries:)`, `PreferenceValue`), `StorageSandbox`
- Produces:
  - `public enum PreheatReadyAlertMode: String, CaseIterable, Equatable, Hashable, Sendable { case off = "off", chime = "chime", chimeVoice = "chime_voice" }`
  - `public enum BrewAcousticRadarMode: String, CaseIterable, Equatable, Hashable, Sendable { case off = "off", keyEvents = "key_events", full = "full" }`
  - `public enum CupWakeDestination: String, CaseIterable, Equatable, Hashable, Sendable { case home = "home", extraction = "extraction" }`
  - `public struct BaristaPresenceSettings: Equatable, Hashable, Sendable` (properties: `preheatSoakMinutes: Int = 0` [allowed `0,5,8,10`], `preheatReadyAlertMode: PreheatReadyAlertMode = .chime`, `brewAcousticRadarMode: BrewAcousticRadarMode = .keyEvents`, `barStandbyDimAfterMinutes: Int = 5` [allowed `0,3,5,10,15`], `barStandbyCupWakeEnabled: Bool = true`, `barStandbyCupWakeDestination: CupWakeDestination = .home`)
  - `public struct PreheatSlopeProfile: Equatable, Hashable, Sendable` (properties: `lowZoneRateCPerMin: Double = 12.0`, `midZoneRateCPerMin: Double = 15.0`, `highZoneRateCPerMin: Double = 8.0`, `lowSamples: Int = 0`, `midSamples: Int = 0`, `highSamples: Int = 0`; `static let defaultPrior`, `static let rateBounds: ClosedRange<Double> = 2.0...40.0`)
  - `public final class BaristaPresencePreferencesStore: Sendable` with `static let settingsGroupName = "barista_presence_v1"`, `static let slopeGroupName = "preheat_slope_v1"`, `init(preferences: PreferencesStore)`, `func loadSettings() async -> BaristaPresenceSettings`, `func saveSettings(_:) async throws`, `func loadSlopeProfile() async -> PreheatSlopeProfile`, `func saveSlopeProfile(_:) async throws`

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/BaristaPresencePreferencesTests.swift`**

Write Swift Testing tests covering:
- `defaultSettingsMatchApprovedSpec`: `preheatSoakMinutes == 0`, `preheatReadyAlertMode == .chime`, `brewAcousticRadarMode == .keyEvents`, `barStandbyDimAfterMinutes == 5`, `barStandbyCupWakeEnabled == true`, `barStandbyCupWakeDestination == .home`.
- `roundTripSettingsAndInvalidValueFallback`: saves valid custom values and reloads identically; corrupt/out-of-allowlist raw values (`preheat_soak_minutes = 99`, unknown enum strings, `bar_standby_dim_after_minutes = 7`) gracefully fall back to defaults without throwing.
- `roundTripSlopeProfileClampsToValidBounds`: saves/reloads 3-zone EMA slopes + sample counts; out-of-range rates (`0.1`, `99.0`, `NaN`) clamp/fallback safely into `2.0...40.0`.
- `sandboxIsolationAndBackupGroupInvariant`: confirms `PreferenceGroup.allCases.count == 23` unchanged, `"barista_presence_v1"` and `"preheat_slope_v1"` are NOT in `AppBackupSpec.allPreferences`, and live vs mock sandboxes do not leak into each other.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter BaristaPresencePreferencesTests`
Expected: FAIL (cannot find `BaristaPresencePreferencesStore` in scope).

- [ ] **Step 3: Implement `Sources/HoyiData/BaristaPresencePreferences.swift`**

Persist settings under local-only group `"barista_presence_v1"` and slopes under `"preheat_slope_v1"` using `PreferencesStore.load(groupName:)` / `save(groupName:entries:)`. Validate/clamp allowlisted values on both decode and encode.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --filter "BaristaPresencePreferencesTests|M5bSandboxAndBackupIsolationTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiData/BaristaPresencePreferences.swift Tests/HoyiDataTests/BaristaPresencePreferencesTests.swift
git commit -m "feat(data): add device-local BaristaPresencePreferencesStore and 3-zone slope persistence"
```

---

### Task 3: Pure-Swift State Machines & Bilingual Copy Policies (`HoyiPresentation`)

**Files:**
- Create: `Sources/HoyiPresentation/PreheatEtaEstimator.swift`
- Create: `Sources/HoyiPresentation/BrewAcousticRadarPolicy.swift`
- Create: `Sources/HoyiPresentation/CupWakeDetector.swift`
- Create: `Sources/HoyiPresentation/BarStandbyDimPolicy.swift`
- Create: `Sources/HoyiPresentation/AdvancedCurveEditorCopyPolicy.swift`
- Modify: `Sources/HoyiPresentation/HoyiLocalization.swift`
- Test: `Tests/HoyiPresentationTests/V011BaristaPresenceAndCopyTests.swift`

**Interfaces:**
- Consumes: `HoyiProtocol`, `HoyiSession` (`BoilerStabilityAssessment`, `BoilerStabilityStatus`, `DeviceState`), `HoyiData` (`BaristaPresenceSettings`, `PreheatSlopeProfile`, `PreheatReadyAlertMode`, `BrewAcousticRadarMode`, `CupWakeDestination`), `GhostShotTrack`, `ShotPhysicsDiagnostics`
- Produces:
  - **`PreheatEtaEstimator.swift`**:
    - `public enum PreheatPhase: Equatable, Sendable { case unavailable, cooling(currentC: Double, targetC: Int), estimating(currentC: Double, targetC: Int), heating(etaSeconds: Int, rateCPerMin: Double, currentC: Double, targetC: Int), stabilizing(remainingSeconds: Int, currentC: Double, targetC: Int), soaking(remainingSeconds: Int, totalSeconds: Int, currentC: Double, targetC: Int), ready(currentC: Double, targetC: Int, completedSoak: Bool) }`
    - `public struct PreheatEtaSnapshot: Equatable, Sendable` (`phase`, `railInlineStatusText(language:) -> String?`, `shouldFireReadyAlert: Bool`, `alertCycleId: UInt64`, `updatedSlopeProfile: PreheatSlopeProfile?`)
    - `public struct PreheatEtaEstimator: Equatable, Sendable`: `init(slopeProfile: PreheatSlopeProfile = .defaultPrior)`, `mutating func update(boilerTempHundredthsC: Int?, targetTempC: Int?, heatingEnabled: Bool, coffeeReady: Bool, isAsleep: Bool, isShotActive: Bool, stability: BoilerStabilityAssessment, soakMinutes: Int, nowMs: Int64) -> PreheatEtaSnapshot`, `mutating func skipSoak(nowMs: Int64)`, `mutating func reset()`
    - Constants pinned by spec: cold-arm threshold `>= 5.0°C` (`500` hundredths), min heating sample `15_000 ms` & `+80` hundredths (`+0.80°C`), EMA segment `>= 20_000 ms` with `alpha = 0.25`, blend `0.6 * liveRate + 0.4 * zoneRate`, damping max upward jump `<= 15s` per `5_000 ms`, soak pause grace `10_000 ms` when outside `±0.50°C`.
  - **`BrewAcousticRadarPolicy.swift`**:
    - `public enum BrewAcousticCue: String, Equatable, Hashable, Sendable { case firstDrop, stageSwitch, channelingWarning, finalCountdown3g, finalCountdown2g, finalCountdown1g, shotComplete }`
    - `public enum BrewRadarShotKind: Equatable, Sendable { case singleCurve, advancedHotSwitch, passiveLever, pourOverSequence }`
    - `public struct BrewAcousticRadarEngine: Equatable, Sendable`: `mutating func beginShot(kind: BrewRadarShotKind, targetWeightHundredthsGram: Int?, ghostTrack: GhostShotTrack?, startedAtMs: Int64)`, `mutating func noteStageSwitch(stageIndex: Int, nowMs: Int64) -> [BrewAcousticCue]` (sets `2_500 ms` resistance suppression & resets resistance window), `mutating func notePressureTargetReduced(nowMs: Int64)` (also sets `2_500 ms` suppression), `mutating func observeSample(mode: BrewAcousticRadarMode, elapsedMs: Int64, nowMs: Int64, pressureTenthsBar: Int, waterFlowTenthsMlPerSec: Int, scaleFlowHundredthsGPerSec: Int?, beverageWeightHundredthsGram: Int?, scaleConnected: Bool) -> [BrewAcousticCue]`, `mutating func finishShot(mode: BrewAcousticRadarMode, completedNaturally: Bool, voiceEncouragementEnabled: Bool) -> [BrewAcousticCue]`
    - Constants pinned by spec: first drop `>= 50` cg (or 2 consecutive `>= 30` cg with flow `> 10` cg/s); countdown `<= 300`, `<= 200`, `<= 100` cg once each; Ghost deviation `> 35%` sustained `>= 1_500 ms` past firstDrop + `3_000 ms` (`scaleFlow` if connected + Ghost `.flow`, else `waterFlow`); linear resistance `R = P / Q_in` (`P >= 1.5 bar && Q_in >= 0.3 mL/s`), `> 40%` drop in `1_500 ms` window, `2_500 ms` post-switch suppression, `5_000 ms` warning cooldown, max `2` warnings per shot; `.pourOverSequence` always returns `[]`.
  - **`CupWakeDetector.swift`**:
    - `public enum CupWakeEvent: Equatable, Sendable { case none, cupPlaced(deltaGrams: Double) }`
    - `public struct CupWakeDetector: Equatable, Sendable`: `mutating func arm(atMs: Int64)`, `mutating func disarm()`, `mutating func observeScaleSample(weightHundredthsGram: Int, atMs: Int64) -> CupWakeEvent`
    - Constants pinned by spec: baseline settle delay `2_000 ms` + 2 consecutive samples within `50` cg (`0.5g`); slow drift tracking `< 30` cg/s (`0.3g/s`); wake requires `>= 2` consecutive frames spanning `>= 300 ms` with `W - W0 >= 1_000` cg (`+10.0g`) and inter-frame delta `<= 500` cg (`5.0g`); negative drops / single-frame spikes / `< 10g` vibrations ignored; cup removal after re-settle re-locks lower baseline so subsequent placement wakes cleanly.
  - **`BarStandbyDimPolicy.swift`**:
    - `public enum BarStandbyDisplayMode: Equatable, Sendable { case bright, dimmed }`
    - `public enum BarStandbyWakeAction: Equatable, Sendable { case none, brightenToStandby, exitStandby(destination: CupWakeDestination), forceDismissSafety }`
    - `public struct BarStandbyBrightnessState: Equatable, Sendable`: `private(set) var savedBrightness: Double?`, `mutating func beginDim(currentBrightness: Double, targetBrightness: Double = BarStandbyDimPolicy.targetDimBrightness) -> Double?` (captures `savedBrightness` ONLY on first transition when `savedBrightness == nil`, returns target only if `currentBrightness > targetBrightness`), `mutating func restore() -> Double?` (returns and clears `savedBrightness` unconditionally, idempotent on repeated calls).
    - `public enum BarStandbyDimPolicy`: `static let targetDimBrightness: Double = 0.12`, `static let pixelShiftIntervalSeconds: Int = 60`, `static let pixelShiftOffsetsPt: [(Double, Double)]` (all within `-4...4`), `static func shouldEnterDim(isStandbyVisible: Bool, dimAfterMinutes: Int, idleDurationSeconds: TimeInterval, mustDismiss: Bool) -> Bool`, `static func wakeAction(currentMode: BarStandbyDisplayMode, trigger: BarStandbyWakeTrigger, cupWakeDestination: CupWakeDestination) -> BarStandbyWakeAction` where `BarStandbyWakeTrigger` is `.screenTap`, `.machineAwoke`, `.cupPlaced`, `.safetyMustDismiss`.
  - **`AdvancedCurveEditorCopyPolicy.swift`**:
    - Exact zh/en copy lookup aligned 1:1 with upstream `advanced_weight_curves.xml` (mode capsule, action meta descriptions, final vs non-final cut headers & stepper labels, context hints for final weight / `<= 2.0g` first-drop / monotonic floor, single-line safety fallback string, template replacement confirmation copy, `shouldAutoExpandSafetySection(stage:isFinalStage:compensationHundredthsGram:) -> Bool` returning `true` when `isFinalStage && compensationHundredthsGram != 0`).
  - **`HoyiLocalization.swift`**: Register shared v0.11.0 natural zh/en strings (zero debug/engineering jargon such as "预热爬坡").

- [ ] **Step 1: Write failing tests in `Tests/HoyiPresentationTests/V011BaristaPresenceAndCopyTests.swift`**

Include unit tests explicitly pinning every spec rule AND all 5 Review Focus items:
- `preheatEstimatorRespects15sThresholdAndLearnsThreeZoneSlopes`
- `preheatEstimatorHandlesCoolingAndSuppressesAlertOnSmall1CNudge` (Review Focus #3)
- `preheatEstimatorSoakTimerPausesOnOutOfBandAndSkipsCleanly`
- `preheatEstimatorAlertFiresOncePerColdCycleOnly` (Review Focus #3)
- `acousticRadarKeyEventsFiresFirstDropSwitchFinal3gAndYieldsToVoice`
- `acousticRadarSuppressesChannelingFor2500msAfter9To6BarHotSwitch` (Review Focus #4)
- `acousticRadarDetectsSteadyPressureLinearResistanceDropWithoutGhost` (Review Focus #4)
- `acousticRadarSkipsPourOverSequenceAndEnforces5sCooldownMax2Warnings`
- `cupWakeIgnoresVibrationSpikesSlowDriftAndCupRemoval` (Review Focus #5)
- `cupWakeTriggersOnSettled10gPlacementAndRelocksAfterRemoval` (Review Focus #5)
- `barStandbyDimPolicyEnforcesTwoTier2AWakeAndOriginalLowBrightness` (Review Focus #1: covers `BarStandbyBrightnessState` capture-once, idempotent restore on background/alarm/tap, and never brightening screens already `<= 0.12`)
- `advancedCurveCopyPolicyMatchesUpstreamPhrasingAndAutoExpandsNonZeroComp` (Review Focus #2)

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter V011BaristaPresenceAndCopyTests`
Expected: FAIL (new types undefined).

- [ ] **Step 3: Implement the 5 new `HoyiPresentation` files + shared strings in `HoyiLocalization.swift`**

Follow exact signatures, constants, and bilingual copy above. Keep every type `Equatable` & `Sendable` under Swift 6 strict concurrency.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --filter HoyiPresentationTests`
Expected: PASS (0 failures across all existing + new presentation suites).

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiPresentation/PreheatEtaEstimator.swift \
        Sources/HoyiPresentation/BrewAcousticRadarPolicy.swift \
        Sources/HoyiPresentation/CupWakeDetector.swift \
        Sources/HoyiPresentation/BarStandbyDimPolicy.swift \
        Sources/HoyiPresentation/AdvancedCurveEditorCopyPolicy.swift \
        Sources/HoyiPresentation/HoyiLocalization.swift \
        Tests/HoyiPresentationTests/V011BaristaPresenceAndCopyTests.swift
git commit -m "feat(presentation): add v0.11.0 preheat ETA, acoustic radar, cup wake, dim standby, and curve copy policies"
```

---

### Task 4: Native Audio Synth, Background Notification Bridge, Brightness Controller & `AppShellStore` Integration (`HoyiApp`)

**Files:**
- Create: `Sources/HoyiApp/Media/BrewAcousticSynthPlayer.swift`
- Create: `Sources/HoyiApp/Shell/PreheatReadyNotificationBridge.swift`
- Create: `Sources/HoyiApp/Shell/ScreenBrightnessController.swift`
- Create: `Sources/HoyiApp/Shell/AppShellStore+V011BaristaPresence.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore+M2.swift`

**Interfaces:**
- Consumes: Task 2 (`BaristaPresencePreferencesStore`, `BaristaPresenceSettings`, `PreheatSlopeProfile`), Task 3 (`PreheatEtaEstimator`, `BrewAcousticRadarEngine`, `CupWakeDetector`, `BarStandbyDimPolicy`)
- Produces on `AppShellStore` (for Tasks 5 & 6):
  - `var baristaPresenceSettings: BaristaPresenceSettings`
  - `var preheatEtaSnapshot: PreheatEtaSnapshot`
  - `var preheatNotificationDenied: Bool`
  - `var lastAcousticCue: BrewAcousticCue?` & `var acousticPulseNonce: Int`
  - `func updatePreheatSoakMinutes(_ minutes: Int) async`
  - `func updatePreheatReadyAlertMode(_ mode: PreheatReadyAlertMode) async` (lazily requests `UNUserNotificationCenter` authorization ONLY when switching to `.chime`/`.chimeVoice` and status is `.notDetermined`, never on cold launch)
  - `func skipPreheatSoak()`
  - `func previewPreheatReadyChime()`
  - `func cycleBrewAcousticRadarMode() async` & `func setBrewAcousticRadarMode(_ mode: BrewAcousticRadarMode) async`
  - `func updateBarStandbyDimAfterMinutes(_ minutes: Int) async`
  - `func updateBarStandbyCupWakeEnabled(_ enabled: Bool) async`
  - `func updateBarStandbyCupWakeDestination(_ dest: CupWakeDestination) async`
  - `func evaluateBarStandbyCupWake(weightHundredthsGram: Int, atMs: Int64) -> CupWakeEvent`
  - `func armCupWake(atMs: Int64)` & `func disarmCupWake()`
  - `func selectAndSaveCustomCurve(_ doc: CustomCurveDocument, expected: CustomCurveDocument?, activateAfterSave: Bool) async throws -> CustomCurveDocument`

- [ ] **Step 1: Implement `BrewAcousticSynthPlayer.swift`**

Synthesize crisp, click-free 44.1kHz 16-bit mono WAV `Data` buffers in memory (`< 150 KB` total) for `.preheatReadyChime`, `.firstDrop`, `.stageSwitch`, `.channelingWarning`, `.finalCountdown3g/.2g/.1g`, `.shotComplete`, `.cupWake`. Run all `AVAudioSession` (`.ambient`, `.mixWithOthers`) and `AVAudioPlayer` calls strictly on a dedicated serial background `DispatchQueue` (matching `BrewFeedbackAudioPlayer` pattern so `@MainActor` and emergency stop can never stall). Support optional lightweight `AVSpeechSynthesizer` spoken ready cue when `preheatReadyAlertMode == .chimeVoice`.

- [ ] **Step 2: Implement `PreheatReadyNotificationBridge.swift`**

Wrap `UNUserNotificationCenter.current()`:
- `refreshAuthorizationStatus() async -> UNAuthorizationStatus`
- `requestAuthorizationIfNotDetermined() async -> Bool` (called ONLY from explicit user toggle, NEVER at app startup)
- `postPreheatReadyNotification(temperatureText: String, completedSoak: Bool, language: AppLanguage) async` using stable identifier `"openhoyi.preheat.ready"`, guarded so it only posts when `scenePhase != .active` and `runtimeMode == .live` (NEVER in Mock sandbox).
- `clearDeliveredPreheatNotification()` when user returns to foreground or starts brewing.

- [ ] **Step 3: Implement `ScreenBrightnessController.swift`**

`@MainActor` brightness manager using active foreground `UIWindowScene.screen` (falling back safely to `UIScreen.main` when single-screen):
- `enterDim(target: Double = BarStandbyDimPolicy.targetDimBrightness)`: captures `savedBrightness` ONLY if `savedBrightness == nil`; applies `target` ONLY if `current > target`.
- `restoreIfNeeded()`: unconditionally restores `savedBrightness` and clears it to `nil`; safe to call repeatedly from tap, cup wake, alarm dismiss, `scenePhase != .active`, and `onDisappear`.

- [ ] **Step 4: Implement `AppShellStore+V011BaristaPresence.swift` and minimal hooks in `AppShellStore.swift` / `AppShellStore+M2.swift`**

Wire:
- Load `BaristaPresenceSettings` & `PreheatSlopeProfile` during sandbox load (`live` vs `mock` cleanly isolated).
- Feed every `0x40` corrected brew boiler sample into `preheatEtaEstimator.update(...)`; persist updated `PreheatSlopeProfile` when EMA updates; trigger single-shot foreground chime or background local notification with strict `lastNotifiedAlertCycleId` dedup.
- Feed live extraction samples (single curve, advanced hot-switch, passive left/right lever — skipping `CurveSequence`) and `HotSwitchExecutionController` stage transitions into `brewAcousticRadarEngine`; dispatch emitted cues to `BrewAcousticSynthPlayer` + light haptics.
- Feed live 10Hz scale samples into `cupWakeDetector` when `BarStandbyDashboardView` is active.
- Expose `selectAndSaveCustomCurve(..., activateAfterSave:)` so both Advanced & Traditional editors support `保存并使用 →`.

- [ ] **Step 5: Regenerate Xcode project and compile `OpenHOYI-Mock`**

Run:
```bash
xcodegen generate && \
xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
Expected: `** BUILD SUCCEEDED **` with 0 errors and 0 warnings in new files. Verify `OpenHOYI.xcodeproj` is NOT staged.

- [ ] **Step 6: Commit**

```bash
git add Sources/HoyiApp/Media/BrewAcousticSynthPlayer.swift \
        Sources/HoyiApp/Shell/PreheatReadyNotificationBridge.swift \
        Sources/HoyiApp/Shell/ScreenBrightnessController.swift \
        Sources/HoyiApp/Shell/AppShellStore+V011BaristaPresence.swift \
        Sources/HoyiApp/Shell/AppShellStore.swift \
        Sources/HoyiApp/Shell/AppShellStore+M2.swift
git commit -m "feat(app): wire PCM acoustic radar player, preheat notifications, brightness controller, and AppShellStore presence state"
```

---

### Task 5: Home Preheat Capsule, 0pt Rail Sync, OLED 5×7 Dim Standby & Settings UI (`HoyiApp`)

**Files:**
- Create: `Sources/HoyiApp/Home/BarStandbyDimOverlayView.swift`
- Modify: `Sources/HoyiApp/Devices/MaintenanceWizardSheet.swift` (`BoilerStabilityBadgeView` upgrade + interactive Popover)
- Modify: `Sources/HoyiApp/Home/HomeView.swift` (wire `preheatEtaSnapshot` into `BoilerStabilityBadgeView`)
- Modify: `Sources/HoyiApp/Shell/PreheatShellStatusCard.swift` (in-place single-line ETA while strictly preserving `90pt`/`82pt` & `0pt` invariant)
- Modify: `Sources/HoyiApp/Home/BarStandbyDashboardView.swift` (add Dim quick-entry button, idle dim timer, 5×7 dim overlay host, and live preheat ETA in top header)
- Modify: `Sources/HoyiApp/Shell/AdaptiveRootShell.swift` (wire 2A two-tier wake routing, brightness restore on `scenePhase` / `mustDismiss`, and `cupWakeDestination` jump to Home vs Extraction)
- Modify: `Sources/HoyiApp/Settings/SettingsView.swift` (add「吧台体验与提醒 / Bar Presence & Audio」section with soak duration, ready alert mode + denied-permission calm note, acoustic radar mode, dim timeout, cup-wake toggle & wake destination, wrapped in `.hoyiTypeBoundary()`)

**Interfaces:**
- Consumes: Task 4 `AppShellStore` presence properties & actions, `ScreenBrightnessController`, `StudioDotMatrixView`
- Produces: Complete native UI for Modules A & C across Studio Light, Studio OLED Dark, Classic, iPad landscape, and iPhone portrait/landscape.

- [ ] **Step 1: Upgrade `BoilerStabilityBadgeView` in `MaintenanceWizardSheet.swift` & wire in `HomeView.swift`**

Display all 4 natural phases (`预热中 · 约 MM:SS 到温` / `锅炉稳温中 · 剩 Xs` / `锅炉已稳 · 冲煮头热透 MM:SS` + inline `跳过` / `已就绪 · XX.X°C`), keep `boiler_stability_stable_badge` identifier on `.ready`, and attach a clean Popover (`.hoyiTypeBoundary()`) for quick soak duration (`关闭 / 5 / 8 / 10 分钟`) and ready alert mode (`轻音风铃 / 风铃+语音 / 关闭`) plus chime preview button. Do NOT modify `BoilerTemperatureDialView` height (`±0.5pt` lock intact).

- [ ] **Step 2: Update `PreheatShellStatusCard.swift` with strict `0pt` single-line ETA**

Accept optional `etaInlineText: String?` (derived from `store.preheatEtaSnapshot.railInlineStatusText(language:)`). Replace only the single status row text in place (never adding a 2nd row); keep `PreheatShellMode` / button label / `cancelPreheat` / `sleep` semantics 100% unchanged and height strictly locked at `90pt` / `82pt`.

- [ ] **Step 3: Create `BarStandbyDimOverlayView.swift` and wire into `BarStandbyDashboardView.swift` & `AdaptiveRootShell.swift`**

- Pure `#000000` background, `StudioDotMatrixView(..., showOffDots: false)` dual boiler readouts (`#D6D3CD` brew / `#78756F` steam), top subtle preheat + scale green dot line, bottom time + default bean cups line, 60s `±4pt` pixel shift via `TimelineView(.periodic(from: .now, by: 60))`.
- Wrap all static sections in `.hoyiTypeBoundary()`.
- Enforce Option 2A two-tier wake:
  - Screen tap or `sleepRaw: 1 -> 0` in dimmed mode → `brightnessController.restoreIfNeeded()` + return to bright `BarStandbyDashboardView` & reset idle timer.
  - `.cupPlaced` in either dimmed OR bright `BarStandbyDashboardView` → `brightnessController.restoreIfNeeded()` + dismiss `showingBarStandby` + route to Home (`selectedDestination = .home`) or open `showingExtraction = true` if `cupWakeDestination == .extraction`.
  - `mustDismissBarStandby` or `scenePhase != .active` or `onDisappear` → unconditional `brightnessController.restoreIfNeeded()`.

- [ ] **Step 4: Add「吧台体验与提醒」settings section to `SettingsView.swift`**

Use `HoyiGroupedSection` + `.hoyiTypeBoundary()`, all controls `>= 48×48pt`, showing calm inline note if `preheatNotificationDenied` when alert mode != `.off`.

- [ ] **Step 5: Regenerate Xcode project and compile `OpenHOYI-Mock`**

Run:
```bash
xcodegen generate && \
xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
Expected: `** BUILD SUCCEEDED **` with 0 errors.

- [ ] **Step 6: Commit**

```bash
git add Sources/HoyiApp/Home/BarStandbyDimOverlayView.swift \
        Sources/HoyiApp/Devices/MaintenanceWizardSheet.swift \
        Sources/HoyiApp/Home/HomeView.swift \
        Sources/HoyiApp/Shell/PreheatShellStatusCard.swift \
        Sources/HoyiApp/Home/BarStandbyDashboardView.swift \
        Sources/HoyiApp/Shell/AdaptiveRootShell.swift \
        Sources/HoyiApp/Settings/SettingsView.swift
git commit -m "feat(app): add in-place preheat ETA capsule, 0pt rail sync, 5x7 OLED dim standby, and cup-drop wake UI"
```

---

### Task 6: Extraction Acoustic Radar Capsule & Advanced/Traditional Curve Editor Copy Upgrade (`HoyiApp`)

**Files:**
- Modify: `Sources/HoyiApp/Extraction/ExtractionView.swift`
- Modify: `Sources/HoyiApp/Curves/AdvancedCurveEditorView.swift`
- Modify: `Sources/HoyiApp/Curves/CustomCurveEditorView.swift`
- Modify: `Sources/HoyiApp/Home/CurvesM1PickerView.swift`

**Interfaces:**
- Consumes: Task 3 (`AdvancedCurveEditorCopyPolicy`, `HoyiV010Strings`), Task 4 (`AppShellStore` radar mode toggle, `selectAndSaveCustomCurve`)
- Produces: Complete native UI for Modules B & D with preserved UITest identifiers & shallow SwiftUI view tree.

- [ ] **Step 1: Add 48×48pt 3-state acoustic radar capsule to `ExtractionView.swift` top bar**

Place a compact pill (`accessibilityIdentifier("extraction_acoustic_radar_toggle")`) in `ExtractionHeaderBarView` showing mode (`雷达 · 关键点` / `雷达 · 完整` / `雷达 · 静音`) + 3 animated micro-bars triggered by `store.acousticPulseNonce` (~0.8s subtle pulse), without shifting the 4 real-time metric readouts, 6+1 chart, or bottom red emergency stop button.

- [ ] **Step 2: Upgrade `AdvancedCurveEditorView.swift` copy, 2×2 summary Bento, template menu & dual action bar**

Implement every item in Design §4.4 using `AdvancedCurveEditorCopyPolicy`:
- Header segmented capsule `传统 | 高级` (keep `advanced_curve_switch_to_traditional_button` identifier on `传统`).
- Secondary pill row: `[ 未分类 ▾ ]`, `[ 套用模板 ▾ ]` (4 built-in `AdvancedCurveCatalog` templates with replace confirmation alert), `[ 仅 App ⓘ ]` (tap popover explanation).
- Compact 2×2 summary Bento (`设定温度 93 °C ▾` with single-temp hardware note / `阶段数 X / 20` / `切段方式 液重优先` / `本杯目标 36 g`), inline editable curve name.
- Focused stage card: header `第 X / N 段` + `复制本段` / `删除本段` + prev/next/reorder buttons (`>= 48×48pt`); `本段动作` + live meta explanation (`压力闭环恒定` / `平滑线性过渡` / `泵流速闭环恒定` / `停泵静置排气`) + single-row 4-option capsule `[ 恒压 | 跟随 | 恒流 | 闷蒸 ]`; **NO giant dot-matrix target value readout** — keep compact `HoyiNumericStepperRow` labeled `目标压力` / `目标流速` + range pill (`1.0–12.0 bar` / `1.0–10.0 mL/s` / `停泵静置`).
- Cut / end condition section: `满足以下条件切入下一段` vs `满足以下条件结束萃取`; 3-option capsule `出液重 g | 时长 s | 注水量 mL`; steppers labeled `停机目标` / `累计出液重` / `持续时长` / `闷蒸静置时长` / `本段注水`; single-line context hint (`末段出液重即本杯自动停机目标，避免双重冲突` / `≤ 2.0g 作为首滴/见液触发...` / `累计出液重自动大于前段（最低 Xg）`).
- Single-line collapsible `安全兜底：超时 Xs / 上限 YmL（自动兜底 / 已微调） · 微调 ▾`; inside final-stage `.weight` expansion include `末段液重补偿` (`HoyiNumericStepperRow`, auto-expanded when `compensationTenthsG != 0` and surfaced in summary line).
- Bottom action bar: `创建曲线`/`保存` + `保存并使用 →` for normal editing (`customSaveAction == nil`); single confirm button when `customSaveAction != nil` (AI/MCP draft review). Keep `.hoyiTypeBoundary()` on every static section and zero `LazyVGrid`.

- [ ] **Step 3: Align `CustomCurveEditorView.swift` & `CurvesM1PickerView.swift` wording and header switch**

- In `CustomCurveEditorView.swift`: upgrade top-right control to matching `传统 | 高级` segmented capsule (replacing standalone `upgradeToAdvancedCard`, preserving `custom_curve_upgrade_to_advanced_button` on `高级` and preserving `语义向导 | 专业分段` below it for `M2CurvesAndSequencesUITests`); add `保存并使用 →` alongside `创建曲线`/`保存` when `customSaveAction == nil && !isEmbeddedStepEditor`.
- In `CurvesM1PickerView.swift`: sync advanced badge / `仅 App` / lever-blocked copy to match `AdvancedCurveEditorCopyPolicy` 1:1.

- [ ] **Step 4: Compile `OpenHOYI-Mock`**

Run:
```bash
xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
Expected: `** BUILD SUCCEEDED **` with 0 errors.

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiApp/Extraction/ExtractionView.swift \
        Sources/HoyiApp/Curves/AdvancedCurveEditorView.swift \
        Sources/HoyiApp/Curves/CustomCurveEditorView.swift \
        Sources/HoyiApp/Home/CurvesM1PickerView.swift
git commit -m "feat(app): add extraction acoustic radar capsule and align advanced curve editor copy"
```

---

### Task 7: Full Verification, Release Stack-Depth Audit, OpenSpec Archive & Docs Sync

**Files:**
- Modify: `openspec/changes/v011-barista-presence-and-advanced-curve-copy/tasks.md` (check off items, then archive)
- Modify: `README.md`, `README_EN.md`, `website/index.html`, `website/app.js` (sync v0.11.0 highlights & verified metrics; keep `待真机验收` explicitly separated; do NOT fabricate IPA SHA-256 before release packaging)

**Interfaces:**
- Consumes: Tasks 1–6 landed cleanly on `feat/v011-barista-presence-and-curve-copy`
- Produces: Fully verified, archived, safety-audited branch ready for user review / merge / release.

- [ ] **Step 1: Run full SwiftPM unit test suite & OpenSpec validation**

Run:
```bash
xcodegen generate && \
openspec validate --all --strict --no-interactive && \
swift test
```
Expected: OpenSpec 0 errors / 0 warnings; all 8 SwiftPM test targets 100% PASS.

- [ ] **Step 2: Run targeted dual-simulator XCUITests (iPad Pro 11" M5 + iPhone 18 Pro Max, `--workers 2`)**

Run:
```bash
bash scripts/run_dual_sim_uitests.sh --suite CoreBrewFlowUITests,M2CurvesAndSequencesUITests,M5bAiWorkbenchUITests,M5cDeviceHubLanUITests,M6bExperienceUITests
```
Expected: 5/5 suites PASS on both iPad and iPhone (verifying `0pt` preheat rail card, `±0.5pt` boiler dial face, `语义向导 | 专业分段`, advanced curve editor switch/copy, AI handoff, and Bar Standby Dashboard).

- [ ] **Step 3: Run Release `arm64` build & full-symbol SwiftUI stack-depth audit**

Run:
```bash
xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedDataShared \
  CODE_SIGNING_ALLOWED=NO build && \
python3 scripts/audit_release_stack_depth.py build/DerivedDataShared/Build/Products/Release-iphoneos/OpenHOYI.app/OpenHOYI
```
Expected: `** BUILD SUCCEEDED **` and `RELEASE_STACK_DEPTH_AUDIT_OK` with `DEMANGLE_BAILOUTS == 0` and `MAX_DEMANGLED < 12000`.

- [ ] **Step 4: Archive OpenSpec change & update README / website**

1. Check off all items in `openspec/changes/v011-barista-presence-and-advanced-curve-copy/tasks.md`.
2. Run `openspec archive v011-barista-presence-and-advanced-curve-copy --yes`.
3. Replace any `TBD` placeholder in `## Purpose` inside newly created `openspec/specs/*/spec.md`.
4. Sync `README.md`, `README_EN.md`, `website/index.html`, `website/app.js` with natural bilingual copy and verified metrics (honestly separating `单测 / Mock / 模拟器已验` from `待真机验收`).
5. Run:
   ```bash
   openspec validate --all --strict --no-interactive && \
   openspec validate --archived --strict --no-interactive && \
   plutil -lint Config/Info.plist && \
   node --check website/app.js && \
   node --check website/curve/curve.js && \
   node scripts/test_web_curve_v3.mjs && \
   python3 scripts/audit_public_safety.py
   ```
Expected: All commands exit 0 with 0 findings.

- [ ] **Step 5: Commit archive & docs (do NOT `git push` without explicit user authorization)**

```bash
git add openspec/ README.md README_EN.md website/
git commit -m "docs(release): archive v0.11.0 OpenSpec and sync README & website"
```
