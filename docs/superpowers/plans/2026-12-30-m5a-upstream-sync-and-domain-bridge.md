# OpenHOYI iOS / iPadOS M5a（上游增量同步 + 可切换 1€ 平滑 + 共享 DomainBridge）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Milestone **M5a** of the standalone private Universal Swift 6 / SwiftUI app (`openhoyi-iOS`) — synchronizing all 10 merged upstream PRs (`#370, #367, #371, #375, #372, #379, #373, #377, #374, #376`, `2a59412` → `c7e69e8`) plus a settings-toggleable pure-display `1€ Filter` adaptive curve smoother (`#378`, default ON), wiring `PassiveShotDetector` & physical-lever safety gates into `LiveRuntimeBridge`, and establishing the shared `Sources/HoyiData/DomainBridge/` foundation for upcoming M5b (`HoyiAI`) and M5c (`HoyiNetwork`).

**Architecture:** All safety/recovery policies, `ManualLeverOpening`, Mock 30s left-lever physics, hardened `CurveShareCodec`/`XBloomLinkParser`, `ShotHistoryStore` `v5`, 23-group `PreferenceGroup`/`AppBackupSpec`, `DefaultBean` resolver & binder, tightened `RealExtractionClassifier`, `BrewJournalStore` `v6`, `BeanCupEstimate`, shared `HoyiData/DomainBridge/`, and pure-display `OneEuroChartDisplaySmoother` + 6-curve `SharedFlowAxis` live in zero-UI SwiftPM modules (`HoyiProtocol`, `HoyiSession`, `HoyiData`, `HoyiPresentation`) verified directly via `swift test` (**M5a-A: Tasks 1–6**). `LiveRuntimeBridge` passive-lever & `#375` concurrency wiring (`HoyiBluetooth`) plus Universal SwiftUI upgrades, bilingual XML sync, and left-column Settings toggle (`HoyiApp`) layer on top (**M5a-B: Tasks 7–10**), verified via `xcodebuild`, simulator XCUITest on iPad 11" & iPhone 18 Pro Max, Release `arm64` type-depth audit, and public-safety audit.

**Tech Stack:** Swift 6 (`actor`, `async/await`, `Swift Testing`), SwiftPM, `Foundation`/`CryptoKit`/`CoreBluetooth`, SwiftUI + `@Observable` (iOS / iPadOS 17.0+), XcodeGen (`project.yml`), Python 3 (`sync_upstream_assets.py`, `audit_public_safety.py`), XCUITest (`HoyiAppUITests`).

**Spec:** Master design `docs/superpowers/specs/2026-12-30-m5-ecosystem-and-sync-design.md` & OpenSpec [m5a-upstream-sync-and-domain-bridge](../../../openspec/changes/m5a-upstream-sync-and-domain-bridge/specs/m5a-upstream-sync-and-domain-bridge/spec.md).

---

## Global Constraints

- **Upstream boundary:** `../openhoyi` (`$OPENHOYI_UPSTREAM`) is strictly read-only; NEVER modify, commit, branch, or push to `boolean93/openhoyi`.
- **Public safety & privacy:** Personal GitHub identity only; zero employer/company assets, internal domains, corporate emails, local host home-directory absolute paths, or signing secrets in code, tests, docs, or commits; run `python3 scripts/audit_public_safety.py` (0 findings) before every push.
- **Explicit exclusions:** Strictly EXCLUDE `#376` Tencent Cloud RUM/TDEM analytics (`OpenHoyiAnalytics`, `BrewAnalyticsSessionTracker`, `CurveImportFailureTracker`, `rum_pull_for_ai.py`, `docs/analytics-rum.md`) and Direction 4 (Supvan label printer / AirPrint receipt — Bean Detail header shows ONLY the Edit button, zero print placeholder). Do NOT add `HoyiAI` or `HoyiNetwork` targets in M5a.
- **OpenSpec SDD gate:** Maintain alignment with `openspec/changes/m5a-upstream-sync-and-domain-bridge/` and pass `openspec validate --all --strict --no-interactive` with 0 errors and 0 warnings before commit.
- **Single-target Universal & 1 MB stack safety:** Keep 1 Application Target (`HoyiApp`, `TARGETED_DEVICE_FAMILY: "1,2"` for iPad 11" landscape + iPhone 18 Pro Max portrait/landscape); run `xcodegen generate` after adding/moving any Swift file under `Sources/HoyiApp/`; keep all new/refactored SwiftUI views flat with `.hoyiTypeBoundary()` and verify Release `arm64` binary symbol depth (`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`).
- **Hardware safety invariants (0 regression):** Firmware `1.1.3`–`1.1.6` whitelist; `0xBFFF` alarm mask (only `C16` non-blocking); GATT write callback ≠ execution; never auto-retry `UNKNOWN` writes/extractions; `F_FULLFSYNC` marker-first barriers; `live/` vs `mock-sandbox/` physical isolation; real-hardware BLE passive lever / preheat handoff / rinse guard / `0x80` lever opening accuracy MUST be labeled `待真机验收` until tested on physical HOYI hardware.

## Review Focus

1. **In-flight `#375` exclusion, pure left-lever `observeOnly` stop gate & conservative remote MCP sleep gate:** After silencing 4 idle non-safety writes (`#371`), ordinary setting writes (`settingsTracker ∈ {.writing, .waitingReadback}`) and sleep writes (`sleepNowTracker ∈ {.writing, .waitingAsleep}`) must NEVER bypass mutual exclusion or be cleared by `clearQuietNonSafetyRecoveryIfIdle`; `canSupersedeWaitingTemperature` stays strictly temperature-only; pure left-lever manual (`slot 6/7`, `!rightLeverAutoActive`) must HIDE the red BLE emergency stop button; and `LiveRuntimeBridge` must expose an unfiltered raw readiness predicate for future remote MCP `sleep_coffee_machine` → pinned in **Task 1 & Task 7**.
2. **Toggleable `#378` pure-display red line & 0ms/prefix-invariance guarantees:** Toggling `settings_chart_smoothing_toggle` (`prefs/chart_display.json` key `"adaptive_smoothing"`, default `true`) must NEVER alter raw `ShotHistoryStore` TSVs, CSV exports, 12-column `ExtractionSamplesProjection`, raw pressure/temp/weight/water readouts, `ExtractionController` stop-by-weight, or `RealExtractionClassifier`; live smoothing must be 100% prefix-invariant, `bridgeShortDisplayGaps` must bridge `1500ms` but break at `1501ms` and any `brewing == false` pause, and static zero-phase Gaussian must maintain `0.0 ms` peak shift → pinned in **Task 6 & Task 9**.
3. **`ShotHistoryStore` `v5`, `BrewJournalStore` `v6`, 23-group backup & `"devices"` isolation:** Auto shots stay `v3`/`v4` and legacy `v1`–`v4` files + SHA-256 sidecars load untouched; `BrewJournal` only emits `schema = 6` when `slot != nil` with zero changes to `bean_inventory_v1.bin`; `PreferenceGroup` expands 22→23 with `default_bean` (omitted when empty for 22-group compatibility, never written to `bean_sync_links_v1.json`) while local `"devices"` remains strictly excluded from `AppBackupSpec.allPreferences` → pinned in **Task 3 & Task 4**.
4. **Tightened physical-lever rinse guard & `CurveShareCodec`/`XBloomLinkParser` edge cases:** `16s` open-group low-pressure/high-flow rinses (`<2.5 bar` peak or `>=45 mL` at `<1.5 bar` median) and transient estimated-weight bumps (via 3-sample tail median) must reject silently without deducting default bean or consuming `skipNextShot`, while low-pressure recipes (`>=20s`, `15g`/`40mL`) and manual slow pour-overs (`>=25s`, `CONFIRMED >=15g`, `<=4.5 mL/s`) qualify; whitespace-free Chinese share messages, `?d=`/`?c=`, Markdown code fences, bare payloads, and xBloom `#/?ID=` with literal `+` must parse cleanly while blocking `http://` OpenHOYI and non-official xBloom hosts → pinned in **Task 2 & Task 4**.
5. **Shared `DomainBridge` 12-column stability, anti-ABA revision checks & Settings two-pane UITest safety:** `ExtractionSamplesProjection` must stay strictly 12 columns even on `v5` shots within 32,000-char row-aligned budget; `DomainCurveProposalValidator` / `DomainActionProposalValidator` must reject stale revisions and `DomainEditorDraftTokens.invalidateAll()` must clear tokens before backup restore; `ShotReviewAttemptsStore` must fail closed on corruption; `chartDisplayCard` (`settings_chart_display_section` / `settings_chart_smoothing_toggle`) must sit at the bottom of `AppSettingsM1View` left column so existing two-pane UITests keep 0 regressions → pinned in **Task 5 & Task 10**.

---

## File Structure

```text
Sources/
├── HoyiProtocol/
│   ├── CurveShareCodec.swift                    # Modify: #376 invisible-char strip, Chinese/chat links (?d=/?c=), Markdown fences, bare codes
│   └── XBloomLinkParser.swift                   # Modify: #376 128 KiB limit, #/?id=, case-insensitive ID=, literal '+' fix, /recipes?/<id>
├── HoyiSession/
│   ├── WriteTrackers.swift                      # Modify: #370 classifyExtractionFrame + shouldRequestRecoveryReadback (3.5s/15s)
│   ├── DeviceSession.swift                      # Modify: #370 SleepScheduleFreshness.hasLiveReadbackPair (0xFF blank EEPROM)
│   ├── AutomaticConnectionGate.swift            # Modify: #371 exempt idle quiet non-safety kinds while keeping in-flight gating
│   ├── MachineRecoveryWarningPolicy.swift       # Create: #371 isQuietNonSafety + warningKind
│   ├── PassiveRecoveryResolution.swift          # Create: #370 nextManualSafetyKey
│   ├── ManualLeverOpening.swift                 # Create: #379 strict slot 6/7 + valveOpen && !brewWait + 0..100 extractor
│   └── MockRuntime.swift                        # Modify: #379 30s manual lever simulation (slot 7, statusBits 0x40, realistic opening profile)
├── HoyiData/
│   ├── PreferencesStore.swift                   # Modify: #373 23rd PreferenceGroup.defaultBean + #378 chartDisplay adaptive_smoothing helpers
│   ├── AppBackupSpec.swift                      # Modify: #373 add "default_bean" to appPreferences (22 -> 23, keep "devices" excluded)
│   ├── ShotHistoryStore.swift                   # Modify: #379 ShotPoint.leverOpeningPercent + conditional v5 (10-col) + sidecar passthrough
│   ├── BeanPreparationStore.swift               # Modify: #377 tightened RealExtractionClassifier (15s/2.5bar/flowmeter/tailMedian/whitelists)
│   ├── BrewJournalStore.swift                   # Modify: #377 optional slot: Int? + conditional schema 6
│   ├── DefaultBeanPreferenceStore.swift         # Create: #373 persistent default_bean + in-memory skipNextShot + revision
│   ├── DefaultBeanResolver.swift                # Create: #373 DefaultBeanResolver (3-tier precedence + batch rollover) & DefaultBeanShotBinder
│   ├── BeanLedgerReasonFormatter.swift          # Create: #377 zero-binary-change CONSUME source attribution (<曲线名> · 拨杆)
│   ├── BeanCupEstimate.swift                    # Create: #374 pure-derived 4-tier dose lookup, total/remaining/<1 cups, inventory summary
│   └── DomainBridge/
│       ├── DomainReadOnlyQuery.swift            # Create: shared read-only JSON snapshots for M5b HoyiAI & M5c HoyiNetwork
│       ├── ExtractionSamplesProjection.swift    # Create: fixed 12-column row-aligned (<=32,000 chars) projection compatible with v5
│       ├── DomainProposalModels.swift           # Create: typed 4-category draft proposals & DomainActionCard
│       ├── DomainCurveProposalValidator.swift   # Create: curve validation + CustomCurveStore revision anti-ABA + StartPolicy dual-scale check
│       ├── DomainActionProposalValidator.swift  # Create: bean v3 / sequence / review validation + 25-field baseline & revision anti-ABA
│       ├── DomainEditorDraftTokens.swift        # Create: one-shot prefill draft tokens + invalidateAll() before backup restore
│       └── ShotReviewAttemptsStore.swift        # Create: atomic fail-closed actor for files/ai_automatic_shot_review_attempts_v1.json
├── HoyiPresentation/
│   ├── HoyiThemeTokens.swift                    # Modify: Layer-1 locked waterFlow cyan, leverOpening monochrome, warmGold (#C97A10/#F5B23E)
│   ├── ExtractionIslandPolicy.swift             # Modify: #371 suppress .setting/.sleep P2 capsules
│   ├── RecoveryPresentationPolicy.swift         # Create: #367/#371/#379 HomeRecoveryNoticePolicy, HomeTopBannerLayout, MachineRecoveryGuide, StudioManualHeaderPresentation, ExtractionActionDockPolicy
│   ├── ComparisonProjection.swift               # Modify: #372/#379 add .waterFlow & on-demand .leverOpening + chartWaterFlowMlPerSecond / chartLeverOpeningPercent
│   └── Chart/
│       ├── LiveChartProjection.swift            # Create: #372/#379 6+1 LiveChartMetric, ChartThemeTokens, SharedFlowAxis, DualFlowColumnLayout, ChartSeriesSelection
│       └── OneEuroChartDisplaySmoother.swift    # Create: #378 ChartDisplaySmoothingPolicy + OneEuroChartDisplaySmoother + RawChartDisplaySmoother
├── HoyiBluetooth/
│   └── LiveRuntimeBridge.swift                  # Modify: #370/#367/#371/#375/#379 PassiveShotDetector wiring, preheat handoff, 0x01 recovery refresh, quiet clear + #375 in-flight exclusion, offline dismiss, conservative MCP sleep predicate
└── HoyiApp/
    ├── Resources/Localizable.xcstrings          # Sync: via scripts/sync_upstream_assets.py from $OPENHOYI_UPSTREAM (c7e69e8)
    ├── Shell/AppShellStore.swift (+M2.swift)    # Modify: passive lever, default bean lifecycle, chart_series & adaptive_smoothing, recovery dismiss, DomainEditorDraftTokens.invalidateAll()
    ├── Theme/StudioDotMatrixView.swift          # Modify: #374 4×7 '<' glyph + warm-gold ink preservation
    ├── Curves/
    │   ├── CurveStageSparklineView.swift        # Modify: #372 align flow stage & right mL/s axis to cyan waterFlow + C¹ pressure-blue->cyan bridge
    │   └── CurveImportWorkbenchView.swift       # Modify: #376 skip blank UIPasteboard items
    ├── Extraction/
    │   ├── ExtractionView.swift                 # Modify: #372/#379/#373/#377 default bean Studio capsule, pure left-lever observeOnly hiding red BLE stop, Studio manual header, iPhone portrait dock collapse, Mock 30s lever button
    │   ├── ExtractionHeaderBeanPill.swift       # Create: flat Studio v2.1 monochrome 5-state bean capsule (.hoyiTypeBoundary())
    │   └── LiveExtractionCanvasChart.swift      # Modify: 6+1 curves, shared flow axis, monochrome lever + 180ms pill, toggleable #378 smoother
    ├── Beans/
    │   ├── BeanDetailBentoViews.swift           # Create: flat 3-layer Bento cards (dual dot-matrix, freshness+dates, default bean, tail-preserving ledger, Edit-only header, .hoyiTypeBoundary())
    │   ├── BeansWorkbenchView.swift             # Modify: integrate 3-layer Bento, default badge, inventory cup summary, default bean controls
    │   └── BeanEditorSheets.swift               # Modify: live cup count preview on add/edit & default bean precheck on prepare
    ├── History/
    │   ├── HistoryListAndDetailView.swift       # Modify: #372/#379/#378 curve N/6 (N/7) selector + toggleable static zero-phase smoothing
    │   ├── DualShotComparisonView.swift         # Modify: #372/#379/#378 waterFlow + on-demand leverOpening cards + static smoothing
    │   └── ShotShareWorkbenchView.swift         # Modify: #379 conditional CSV leverOpeningPercent + #378 static poster smoothing (raw CSV unchanged)
    ├── Home/HomeView.swift                      # Modify: #367/#371 plain-language recovery banner, 76pt wide-landscape right margin, offline dismiss
    └── Devices/
        ├── DeviceConnectionView.swift           # Modify: #367/#371 simplified MachineRecoveryCard (no steps when dismissible) & downlink danger banner
        ├── MachineSettingsView.swift            # Modify: #367/#371 quiet non-safety recovery card suppression
        └── AppSettingsM1View.swift              # Modify: #378 left-column bottom chartDisplayCard (settings_chart_display_section / settings_chart_smoothing_toggle)
Tests/
├── HoyiProtocolTests/M5aRecipeImportHardeningTests.swift
├── HoyiSessionTests/M5aSafetyAndLeverPolicyTests.swift
├── HoyiDataTests/
│   ├── M5aDefaultBeanAndBentoTests.swift
│   └── M5aDomainBridgeTests.swift
├── HoyiPresentationTests/
│   ├── M5aSixCurveAndRecoveryPolicyTests.swift
│   └── M5aOneEuroChartSmootherTests.swift
├── HoyiBluetoothTests/M5aLiveBridgeSafetyAndPassiveTests.swift
└── UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift  # Modify: add M5a Mock E2E smoke assertions (6+1 curves, Mock lever observeOnly, #378 toggle, 3-layer Bento, default bean)
```

---

## Part M5a-A: Pure SwiftPM Core Modules (Runnable via `swift test`)

### Task 1: Safety Recovery Policies, `ManualLeverOpening` & Mock 30s Left-Lever Simulation (`HoyiSession`)

**Files:**
- Modify: `Sources/HoyiSession/WriteTrackers.swift`
- Modify: `Sources/HoyiSession/DeviceSession.swift`
- Modify: `Sources/HoyiSession/AutomaticConnectionGate.swift`
- Modify: `Sources/HoyiSession/MockRuntime.swift`
- Create: `Sources/HoyiSession/MachineRecoveryWarningPolicy.swift`
- Create: `Sources/HoyiSession/PassiveRecoveryResolution.swift`
- Create: `Sources/HoyiSession/ManualLeverOpening.swift`
- Test: `Tests/HoyiSessionTests/M5aSafetyAndLeverPolicyTests.swift`

**Interfaces:**
- Consumes: `ExtractionTelemetry`, `SleepPart`, `WeeklySleepSchedule` (`HoyiProtocol`); `MachineWriteRecoveryState`, `BrewPreparation`, `SettingsWriteTracker`, `CupResetTracker`, `SleepScheduleWriteTracker`, `SleepNowTracker` (`HoyiSession`).
- Produces:
  - `MachineWriteAutoClearPolicy.classifyExtractionFrame(valveOpen: Bool, brewWait: Bool) -> LiveStatusFrame?`
  - `MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(_ facts: RecoveryReadbackRefreshFacts) -> Bool` (`recoveryReadbackGraceMs = 3_500`, `recoveryReadbackCooldownMs = 15_000`)
  - `SleepScheduleFreshness.hasLiveReadbackPair(first:firstAt:second:secondAt:now:) -> Bool`
  - `public enum MachineRecoveryWarningPolicy { public static func isQuietNonSafety(_ kind: MachineWriteRecoveryState.Kind?) -> Bool; public static func warningKind(kind:preparation:consumedByActiveShot:) -> MachineWriteRecoveryState.Kind? }`
  - `public enum PassiveRecoveryResolution { public static func nextManualSafetyKey(currentKey:cleared:shotRecoveryStillPending:clearFailedKey:) -> String? }`
  - `public enum ManualLeverOpening { public static func extractPercent(_ frame: ExtractionTelemetry) -> Int? }`
  - `MockDeviceRuntime.startManualLever(nowMs:)`, `stopManualLever()`, `manualLeverActive`, `manualLeverOpeningAt(elapsedMs:)`

- [ ] **Step 1: Write failing tests in `Tests/HoyiSessionTests/M5aSafetyAndLeverPolicyTests.swift`**
  - Verify `classifyExtractionFrame`: `(true, false)` → `.extractionActive`, `(true, true)` (`0x60` active bloom) → `.extractionActive`, `(false, true)` (`0x20` Studio preheat) → `.extractionBrewWait`, `(false, false)` (`0x00` tail) → `nil`.
  - Verify `shouldRequestRecoveryReadback`: `3_500ms` grace, `15_000ms` cooldown, blocks when `downlinkControlUnresponsive` / `otherWriteBusy` / `extractionActive` / `shotRecoveryPending` / wrong device / `brewWait` / `unknown`.
  - Verify `SleepScheduleFreshness.hasLiveReadbackPair` accepts fresh `0xFF` blank factory EEPROM pairs.
  - Verify `MachineRecoveryWarningPolicy` silences `setting`/`cupReset`/`sleepSchedule`/`sleepNow` while preserving `brewWait` (unconsumed) and `unknown`, and `AutomaticConnectionGate` exempts idle quiet non-safety kinds while blocking on `ordinaryWorkBusy` and safety kinds.
  - Verify `ManualLeverOpening.extractPercent` accepts `slot 6/7` + `valveOpen && !brewWait` + `0...100`, strictly returns `nil` for auto slots `1...5, 8`, right-lever auto `slot 9`, `brewWait == true`, or `>100`.
  - Verify `MockDeviceRuntime` 30s manual lever curve starts at `3%`, peaks `85%`, tapers to `12%`, emits `slotOrPhase = 7` and `statusBits = 0x40`, and stops cleanly into `IdleTelemetry`.
- [ ] **Step 2: Run `swift test --filter M5aSafetyAndLeverPolicyTests` and confirm failure**
- [ ] **Step 3: Implement all `HoyiSession` changes**
- [ ] **Step 4: Run `swift test --filter HoyiSessionTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(session): sync #370/#371/#379 recovery policies, manual lever extractor, and Mock 30s lever`**

---

### Task 2: Hardened Local Recipe Import (`#376`, Zero RUM/TDEM) (`HoyiProtocol`)

**Files:**
- Modify: `Sources/HoyiProtocol/CurveShareCodec.swift`
- Modify: `Sources/HoyiProtocol/XBloomLinkParser.swift`
- Test: `Tests/HoyiProtocolTests/M5aRecipeImportHardeningTests.swift`

**Interfaces:**
- Consumes: `CustomCurveDocument`, `CurveSequenceDocument`, `CurveImportRouter`.
- Produces:
  - `CurveShareCodec.stripInvisibleFormatChars(_ raw: String) -> String`
  - Hardened `CurveShareCodec.extractPayloadFromLink(_:)` & `decodeAnyImportInput(_:)` (whitespace-free Chinese/chat links, GitHub Pages `?d=`/`?c=`, Markdown fenced JSON, `"openhoyi."`-tagged JSON, bare share payloads with `#`/`c=`/`d=`).
  - Hardened `XBloomLinkParser.parse(_:)` (`128 KiB` cap, `#/?id=`, case-insensitive `ID=`, literal `+` preservation before percent-decoding, `/recipes?/<id>` with locale prefix, `www.collective.xbloom.com` & `collective.xbloomcoffee.cn`).

- [ ] **Step 1: Write failing tests in `Tests/HoyiProtocolTests/M5aRecipeImportHardeningTests.swift`**
  - Pin **Review Focus #4**: zero-width/BOM/BiDi format chars inside links; `"配方链接：https://boolean93.github.io/openhoyi/curve/?d=<payload>！"` (no spaces + Chinese punctuation); Markdown `[名称](openhoyi://curve?c=<payload>)`; multi-link messages picking first decodable payload; ```` ```json { ... } ``` ```` & chat-wrapped `"openhoyi."` JSON; bare `#<payload>` code; `http://` OpenHOYI still rejected; `unsupportedVersion` preserved.
  - Pin **Review Focus #4**: xBloom `#/?ID=abc+def==` preserves `+` (never turns into space); `/zh/recipe/12345`, `/en-us/recipes/12345`, `collective.xbloomcoffee.cn`; non-official hosts rejected.
- [ ] **Step 2: Run `swift test --filter M5aRecipeImportHardeningTests` and confirm failure**
- [ ] **Step 3: Implement hardening in `CurveShareCodec.swift` and `XBloomLinkParser.swift` (zero analytics code)**
- [ ] **Step 4: Run `swift test --filter HoyiProtocolTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(protocol): harden CurveShareCodec and XBloomLinkParser paste import (#376, zero RUM)`**

---

### Task 3: `ShotHistoryStore` `v5`, 23-Group Backup Compatibility & `chart_display` Smoothing Key (`HoyiData`)

**Files:**
- Modify: `Sources/HoyiData/ShotHistoryStore.swift`
- Modify: `Sources/HoyiData/PreferencesStore.swift`
- Modify: `Sources/HoyiData/AppBackupSpec.swift`
- Test: `Tests/HoyiDataTests/M5aDefaultBeanAndBentoTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox`, `PreferencesCodec`, `AppBackupEngine`.
- Produces:
  - `ShotPoint.leverOpeningPercent: Int? = nil`
  - `ShotHistoryStore` `# openhoyi-shot-points-v5` (10 columns) conditional writer + `v1`–`v5` reader + beverage/compensation sidecar passthrough preserving `leverOpeningPercent`.
  - `PreferenceGroup.defaultBean = "default_bean"` (total 23 groups, `AppBackupSpec.appPreferences` 18→19, `localDevicesGroup = "devices"` strictly excluded).
  - `PreferencesStore.readChartAdaptiveSmoothing() throws -> Bool` (reads `PreferenceGroup.chartDisplay` key `"adaptive_smoothing"`, missing defaults `true`) & `writeChartAdaptiveSmoothing(_ enabled: Bool) throws` (preserves sibling keys `fixed_axes` / `initial_time_seconds`).

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/M5aDefaultBeanAndBentoTests.swift`**
  - Pin **Review Focus #3**: `ShotHistoryStore` writes `v5` only when `leverOpeningPercent != nil`, stays `v3`/`v4` for auto shots, rejects `<0`/`>100`, loads legacy `v1`–`v4` fixtures cleanly, and preserves `leverOpeningPercent` when applying beverage & temperature-compensation sidecars.
  - Pin **Review Focus #3**: `PreferenceGroup.allCases.count == 23`; `AppBackupEngine` exports `prefs/default_bean.json` when configured, omits it when empty (backward-compatible 22-group export), restores Android 23-group & 22-group ZIPs cleanly, roundtrips `prefs/chart_display.json` with `"adaptive_smoothing": false` + `"fixed_axes": true`, and NEVER includes `"devices"` in any ZIP.
- [ ] **Step 2: Run `swift test --filter M5aDefaultBeanAndBentoTests` and confirm failure**
- [ ] **Step 3: Implement `ShotHistoryStore.swift`, `PreferencesStore.swift`, and `AppBackupSpec.swift` updates**
- [ ] **Step 4: Run `swift test --filter 'M5aDefaultBeanAndBentoTests|AppBackupEngineTests'` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(data): add ShotHistoryStore v5, 23-group default_bean backup, and chart_display smoothing key`**

---

### Task 4: Default Extraction Bean, Tightened Lever Rinse Guard, `BrewJournal` `v6`, Ledger Attribution & `BeanCupEstimate` (`HoyiData`)

**Files:**
- Create: `Sources/HoyiData/DefaultBeanPreferenceStore.swift`
- Create: `Sources/HoyiData/DefaultBeanResolver.swift`
- Create: `Sources/HoyiData/BeanLedgerReasonFormatter.swift`
- Create: `Sources/HoyiData/BeanCupEstimate.swift`
- Modify: `Sources/HoyiData/BeanPreparationStore.swift`
- Modify: `Sources/HoyiData/BrewJournalStore.swift`
- Test: `Tests/HoyiDataTests/M5aDefaultBeanAndBentoTests.swift` (extend)

**Interfaces:**
- Consumes: `BeanInventoryStore`, `BeanMetadataStore`, `BeanPreparationStore`, `BrewJournalStore`, `ShotHistoryStore`, `PreferencesStore`.
- Produces:
  - `DefaultBeanPreferenceStore` (`default_bean` persistence, in-memory `skipNextShot`, `revision`).
  - `DefaultBeanResolver` (`EffectiveBeanState`: `.explicitOverride`, `.skippedForNextShot`, `.defaultReady`, `.defaultInsufficient`, `.defaultDepleted`, `.defaultArchived`, `.defaultMissing`, `.none`; active batch rollover ordered `openedOn → roastedOn → purchasedOn`) & `DefaultBeanShotBinder` (`claimForAppShot`, `claimForPassiveShot`, `cleanupReleasedDefaultDose`, `revertSettledShot`, `onShotFinished` with tail-clearance guard).
  - Updated `RealExtractionClassifier` (`passiveMinBrewingSeconds = 15`, `2.5 bar` peak, `>=2.0 bar` sustained `3s`/`2s` fast right-lever, flowmeter `4.5 mL/s` & `45 mL`/`1.5 bar` median cross-check, `tailMedian` of last 3 estimated samples, low-pressure `20s` + `15g`/`40mL`, manual slow pour-over `25s` + `CONFIRMED >=15g` + `<=4.5 mL/s`).
  - `BrewJournalObservation.slot: Int?` + conditional `schema = 6` (zero changes to `bean_inventory_v1.bin`).
  - `BeanLedgerReasonFormatter` (`Formatted(primary:, suffix:)` resolving `<曲线名>`, `<曲线名> · 拨杆`, `物理拨杆`, `萃取消耗`).
  - `BeanCupEstimate` (4-tier reference dose lookup, `effectiveTotalMg = max(initial, balance)`, floor division, `isLessThanOneCup`, `summarizeInventoryCups`, add/edit previews).

- [ ] **Step 1: Extend failing tests in `Tests/HoyiDataTests/M5aDefaultBeanAndBentoTests.swift`**
  - Verify 3-tier `DefaultBeanResolver` precedence, batch rollover, `skipNextShot` process-memory reset after real extraction (and NOT reset after rinse), tail-clearance dose preservation, and `revertSettledShot` not restoring stale pending dose.
  - Pin **Review Focus #4**: full `RealExtractionClassifier` matrix (14s passive → `TOO_SHORT`; 16s low-pressure rinse even with scale → `LOW_PRESSURE_RINSE`; water-hammer 1-frame spike → `LOW_PRESSURE_RINSE`; open-group `>=45 mL` & median `<1.5 bar` → `LOW_PRESSURE_RINSE`; estimated-weight bump rejected by tail median; right-lever low-pressure 20s + 15g/40mL → `QUALIFIED`; left-lever 25s slow pour-over `<=4.5 mL/s` + `CONFIRMED 15g` → `QUALIFIED`).
  - Verify `BrewJournalStore` reads `schema 1...6`, writes `schema 6` only when `slot != nil`, preserves canonical UTF-16 SHA-256, and `BeanLedgerReasonFormatter` attributes all 4 source kinds.
  - Verify `BeanCupEstimate` 4-tier dose priority, positive-inventory-adjustment anti-inversion, `<1` cup flag, and inventory header summary (`<=0` omitted, all `<1` → `isLessThanOneCup = true`).
- [ ] **Step 2: Run `swift test --filter M5aDefaultBeanAndBentoTests` and confirm failure**
- [ ] **Step 3: Implement all 4 new files and update `BeanPreparationStore.swift` & `BrewJournalStore.swift`**
- [ ] **Step 4: Run `swift test --filter HoyiDataTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(data): add default extraction bean, lever rinse guard, journal v6 attribution, and cup estimates`**

---

### Task 5: Shared M5b/M5c Foundation `Sources/HoyiData/DomainBridge/` (`HoyiData`)

**Files:**
- Create: `Sources/HoyiData/DomainBridge/DomainReadOnlyQuery.swift`
- Create: `Sources/HoyiData/DomainBridge/ExtractionSamplesProjection.swift`
- Create: `Sources/HoyiData/DomainBridge/DomainProposalModels.swift`
- Create: `Sources/HoyiData/DomainBridge/DomainCurveProposalValidator.swift`
- Create: `Sources/HoyiData/DomainBridge/DomainActionProposalValidator.swift`
- Create: `Sources/HoyiData/DomainBridge/DomainEditorDraftTokens.swift`
- Create: `Sources/HoyiData/DomainBridge/ShotReviewAttemptsStore.swift`
- Test: `Tests/HoyiDataTests/M5aDomainBridgeTests.swift`

**Interfaces:**
- Consumes: `CustomCurveStore`, `CurveSequenceStore`, `CurveLibrary`, `BeanInventoryStore`, `BeanMetadataStore`, `ShotHistoryStore`, `BrewJournalStore`, `PassthroughDocumentValidator`, `CustomCurveStartPolicy`, `CustomPressureStartPolicy`.
- Produces (shared single source of truth for future `HoyiAI` & `HoyiNetwork`):
  - `DomainReadOnlyQuery`: read-only JSON snapshots (curves, beans + v3 metadata, sequences, history, machine context) tagged `"dataOnly": true`.
  - `ExtractionSamplesProjection`: fixed 12 columns (`elapsedMs`, `pressureBar`, `machineFlowMlPerSecond`, `waterMl`, `temperatureC`, `scaleWeightGrams`, `estimatedScaleFlowGramsPerSecond`, `brewing`, `statusBits`, `beverageWeightGrams`, `beverageWeightSource`, `beverageSegmentId`), `[offset, limit]` paging, dynamic row-aligned truncation `<= 32,000` chars, `selectedHistoryId`/`authorizedShotId` authorization check, zero breakage on `v5` shots.
  - `DomainProposalModels` + `DomainCurveProposalValidator` + `DomainActionProposalValidator` + `DomainEditorDraftTokens`: 4 typed draft proposals (custom curve with `CustomCurveStartPolicy`/`CustomPressureStartPolicy` dual-scale validation & `CustomCurveStore.revision` anti-ABA; bean entry/edit with v3 fields & 25-field baseline anti-ABA; curve sequence with `>2.0 bar` channeling warning & `CurveSequenceStore.revision` anti-ABA; brew review bound to exact `shotId`), one-shot draft tokens, and `invalidateAll()` for backup restore safety.
  - `ShotReviewAttemptsStore` actor: atomic `F_FULLFSYNC` persistence for `files/ai_automatic_shot_review_attempts_v1.json` (`<= 2 MiB`, `<= 500` entries, strict 3-slot `<= 360`-char validation matching `PassthroughDocumentValidator`, fail-closed on corruption, `reloadFromDisk()`).

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/M5aDomainBridgeTests.swift`**
  - Pin **Review Focus #5**: `ExtractionSamplesProjection` outputs exact 12 columns on `v5` lever shots, never exceeds 32,000 chars, never truncates mid-row, and blocks unauthorized `shotId`.
  - Pin **Review Focus #5**: `DomainCurveProposalValidator` & `DomainActionProposalValidator` reject stale `revision` / modified 25-field baseline (anti-ABA), reject invalid `defaultCurveId`, flag `>2.0 bar` sequence stages, and `DomainEditorDraftTokens.invalidateAll()` invalidates pending tokens.
  - Pin **Review Focus #5**: `ShotReviewAttemptsStore` roundtrips `PENDING`/`READY`/`FAILED`/`UNKNOWN`, passes `PassthroughDocumentValidator.validateShotReviewAttempts`, enforces 500-entry retention, and refuses to overwrite corrupted disk files.
- [ ] **Step 2: Run `swift test --filter M5aDomainBridgeTests` and confirm failure**
- [ ] **Step 3: Implement all 7 files under `Sources/HoyiData/DomainBridge/`**
- [ ] **Step 4: Run `swift test --filter HoyiDataTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(data): build shared DomainBridge read-only queries, anti-ABA proposals, and ShotReviewAttemptsStore`**

---

### Task 6: Six-Curve Shared Flow Axis, Recovery Presentation & Toggleable `1€ Filter` Smoother (`HoyiPresentation`)

**Files:**
- Modify: `Sources/HoyiPresentation/HoyiThemeTokens.swift`
- Modify: `Sources/HoyiPresentation/ExtractionIslandPolicy.swift`
- Modify: `Sources/HoyiPresentation/ComparisonProjection.swift`
- Create: `Sources/HoyiPresentation/RecoveryPresentationPolicy.swift`
- Create: `Sources/HoyiPresentation/Chart/LiveChartProjection.swift`
- Create: `Sources/HoyiPresentation/Chart/OneEuroChartDisplaySmoother.swift`
- Test: `Tests/HoyiPresentationTests/M5aSixCurveAndRecoveryPolicyTests.swift`
- Test: `Tests/HoyiPresentationTests/M5aOneEuroChartSmootherTests.swift`

**Interfaces:**
- Consumes: `ShotPoint`, `MachineWriteRecoveryState.Kind`, `BrewPreparation.State` (`HoyiData`/`HoyiSession`).
- Produces:
  - `HoyiThemeTokens`: Layer-1 locked `waterFlow` (`#00758F`/`#4AC3D4` Studio, `#007796`/`#33C9E8` Classic), `leverOpening` (`#1C1C21`/`#EEEEF4`), `warmGold` (`#C97A10`/`#F5B23E`).
  - `LiveChartMetric` (6 standard + dynamic `.leverOpening`), `ChartThemeTokens` (Layer-2 4-quadrant palette), `SharedFlowAxis` (4 modes, shared right axis, dual-focus cycle), `DualFlowColumnLayout`, `ChartSeriesSelection` (`visible` + `lever_opening_visible`).
  - `ComparisonMetric` extended with `.waterFlow` and on-demand `.leverOpening`.
  - `ChartDisplaySmoothingPolicy` + `OneEuroChartDisplaySmoother` (`OneEuroFilter`, `liveCupFlow`, `liveWaterFlow`, `livePressureSegment`, `prepareLiveRenderSegment`, `bridgeShortDisplayGaps`, `smoothStaticSegment`) + `RawChartDisplaySmoother`.
  - `ExtractionIslandPolicy` filtering `.setting`/`.sleep`; `HomeRecoveryNoticePolicy`, `HomeTopBannerLayout` (`76pt` wide-landscape end-margin), `MachineRecoveryGuide` (`steps = []` when `canDismiss`), `StudioManualHeaderPresentation`, `ExtractionActionDockPolicy`.

- [ ] **Step 1: Write failing tests in `M5aSixCurveAndRecoveryPolicyTests.swift` and `M5aOneEuroChartSmootherTests.swift`**
  - Verify `SharedFlowAxis` 4 modes, fixed `0–5` step `1`, dual-focus cycle, `.leverOpening` excluded from physical Y axes, `ComparisonMetric` on-demand `.leverOpening`, `ExtractionIslandPolicy` dropping `.setting`/`.sleep`, `HomeTopBannerLayout`, `MachineRecoveryGuide`, `StudioManualHeaderPresentation`, `ExtractionActionDockPolicy`.
  - Pin **Review Focus #2**: port the complete PR `#378` `CurveDisplaySmootherTest` matrix — 1€ steady micro-jitter reduction (`<35%` raw std) + rapid step tracking (`>4.55` in 3 frames); `liveCupFlow` exact linear ramp, bump spike suppression, no 1s echo crater, 100% prefix invariance, channeling step & pause reset; `liveWaterFlow` pump ripple ironing, upward bubble & downward Hall dropout interception, confirmed 2-frame zero snap, 100% prefix invariance; `livePressureSegment` ripple smoothing & 1Hz passthrough; `prepareLiveRenderSegment` dense knot thinning preserving live tip & corners; `bridgeShortDisplayGaps` (`1500ms` bridges, `1501ms` breaks, `brewing == false` NEVER bridges); `smoothStaticSegment` exact `0.0 ms` peak shift, Hampel spike removal, extrema-preserving RDP & 1Hz vertex preservation; raw `ShotPoint` & CSV untouched when smoothing ON vs OFF.
- [ ] **Step 2: Run `swift test --filter 'M5aSixCurveAndRecoveryPolicyTests|M5aOneEuroChartSmootherTests'` and confirm failure**
- [ ] **Step 3: Implement all `HoyiPresentation` updates and new files**
- [ ] **Step 4: Run `swift test --filter HoyiPresentationTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(presentation): add 6-curve shared flow axis, recovery policies, and toggleable 1€ Filter smoother`**

---

## Part M5a-B: Live BLE Wiring, Bilingual Sync & Universal SwiftUI (`HoyiBluetooth` & `HoyiApp`)

### Task 7: `LiveRuntimeBridge` Passive Lever, Preheat Handoff, `0x01` Readback Refresh & `#375` In-Flight Exclusion (`HoyiBluetooth`)

**Files:**
- Modify: `Sources/HoyiBluetooth/LiveRuntimeBridge.swift`
- Test: `Tests/HoyiBluetoothTests/M5aLiveBridgeSafetyAndPassiveTests.swift`

**Interfaces:**
- Consumes: Task 1 (`MachineWriteAutoClearPolicy`, `SleepScheduleFreshness`, `MachineRecoveryWarningPolicy`, `PassiveRecoveryResolution`, `ManualLeverOpening`, `PassiveShotDetector`, `PassiveScaleTareController`).
- Produces:
  - `LiveRuntimeSnapshot` additions: `manualShotActive`, `rightLeverAutoActive`, `canDismissUnconfirmedWriteReminder`, `latestLeverOpeningPercent`, `hasRawUnconfirmedMachineWriteForRemoteControl`.
  - `LiveRuntimeBridge.dismissUnconfirmedWriteReminder() -> Bool` (works online/offline, emits 0 BLE writes).
  - `LiveRuntimeBridge.canAcceptRemoteSleepCommand() -> Bool` (raw conservative gate for M5c Open MCP).

- [ ] **Step 1: Write failing tests in `Tests/HoyiBluetoothTests/M5aLiveBridgeSafetyAndPassiveTests.swift`**
  - Pin **Review Focus #1**: active `.writing`/`.waitingReadback` non-temperature setting rejects concurrent `writeSetting` without clearing active tracker; `canSupersedeWaitingTemperature` permits ONLY temperature-over-temperature; active `.writing`/`.waitingAsleep` sleep rejects concurrent `enterSleep`/`dispatchSleepNow`; idle quiet non-safety residual is silently superseded on next local action; `canAcceptRemoteSleepCommand()` conservatively rejects idle residual `machineWriteRecovery.pending`!
  - Verify `PassiveShotDetector` wired in `handleCoffeeFrame`: left-lever `slot 6/7` sets `manualShotActive == true && rightLeverAutoActive == false`, captures `ManualLeverOpening.extractPercent`, consumes active Studio preheat without false alert, clears `shotRecovery` + `manualSafety` on normal end; right-lever `slot 9` sets `rightLeverAutoActive == true` with `leverOpeningPercent == nil`.
  - Verify bounded read-only `0x01` refresh (`3.5s` grace / `15s` cooldown) auto-clears `SETTING`/`CUP_RESET`/`SLEEP_SCHEDULE` (including `0xFF` blank schedule) without replaying any control write, and `0x60` active bloom auto-clears cleanly.
- [ ] **Step 2: Run `swift test --filter M5aLiveBridgeSafetyAndPassiveTests` and confirm failure**
- [ ] **Step 3: Implement `LiveRuntimeBridge.swift` updates**
- [ ] **Step 4: Run `swift test --filter HoyiBluetoothTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(bluetooth): wire passive lever, preheat handoff, 0x01 auto-clear, and #375 exclusion in LiveRuntimeBridge`**

---

### Task 8: Bilingual Asset Sync & `AppShellStore` Orchestration (`Resources` & `HoyiApp/Shell`)

**Files:**
- Sync: `Sources/HoyiApp/Resources/Localizable.xcstrings` & `upstream-assets-manifest.json` (via `scripts/sync_upstream_assets.py` from `$OPENHOYI_UPSTREAM` at `c7e69e8`)
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore+M2.swift`

**Interfaces:**
- Wires `DefaultBeanPreferenceStore`, `DefaultBeanResolver`, `DefaultBeanShotBinder`, `BeanLedgerReasonFormatter`, `BeanCupEstimate`, `ShotReviewAttemptsStore`, `DomainEditorDraftTokens.invalidateAll()` before backup restore, `chart_series` (`visible` + `lever_opening_visible`), `chart_display` (`adaptive_smoothing`, default `true`), offline recovery dismiss, passive lever sample recording (`leverOpeningPercent`), and Mock 30s left-lever trigger (`startMockManualLever` / `stopMockManualLever`).

- [ ] **Step 1: Verify `$OPENHOYI_UPSTREAM` is at `c7e69e8` (read-only) and run `python3 scripts/sync_upstream_assets.py --upstream "$OPENHOYI_UPSTREAM" --out .`**
- [ ] **Step 2: Run `python3 -m unittest scripts/test_sync_upstream_assets.py` and confirm PASS**
- [ ] **Step 3: Wire all M5a stores, passive-lever recording/settlement, default bean auto-claim, smoothing toggle, and backup pre-restore token invalidation in `AppShellStore.swift` & `AppShellStore+M2.swift`**
- [ ] **Step 4: Verify `swift test` remains 100% green**
- [ ] **Step 5: Commit `feat(app): sync upstream bilingual strings and wire M5a runtime state in AppShellStore`**

---

### Task 9: Extraction Cockpit (6+1 Curves, Default Bean Capsule, `observeOnly` Gate), History/Comparison & Sparkline Alignment (`HoyiApp`)

**Files:**
- Create: `Sources/HoyiApp/Extraction/ExtractionHeaderBeanPill.swift`
- Modify: `Sources/HoyiApp/Extraction/ExtractionView.swift`
- Modify: `Sources/HoyiApp/Extraction/LiveExtractionCanvasChart.swift`
- Modify: `Sources/HoyiApp/History/HistoryListAndDetailView.swift`
- Modify: `Sources/HoyiApp/History/DualShotComparisonView.swift`
- Modify: `Sources/HoyiApp/History/ShotShareWorkbenchView.swift`
- Modify: `Sources/HoyiApp/Curves/CurveStageSparklineView.swift`
- Modify: `Sources/HoyiApp/Curves/CurveImportWorkbenchView.swift`

**Interfaces:**
- Flat SwiftUI subviews with `.hoyiTypeBoundary()`:
  - `ExtractionHeaderBeanPill`: Studio v2.1 monochrome 5-state bean capsule (`DEFAULT_READY`, `OVERRIDE_OR_PLAIN`, `SKIPPED`, `WARNING`, `EMPTY_SELECT`, `34pt` visual / `48pt` hit target, zero green).
  - `LiveExtractionCanvasChart`: 6 curves + dynamic monochrome `.leverOpening` (`#1C1C21`/`#EEEEF4` 88%, no extra Y axis, 180ms smoothed `拨杆 XX%` pill), `SharedFlowAxis` right axis, `曲线 N/6` (`N/7`) selector, `DualFlowColumnLayout` focus cycle, and toggleable `#378` `ChartDisplaySmoothingPolicy`.
  - `ExtractionView`: **strictly hides red BLE emergency stop on pure left-lever manual (`observeOnly`)**, displays honest monochrome physical-lever bar on iPad, collapses dock in Studio iPhone portrait, applies `StudioManualHeaderPresentation`, and exposes Mock-only 30s left-lever toggle.
  - `HistoryListAndDetailView`, `DualShotComparisonView`, `ShotShareWorkbenchView`: `曲线 N/6` (`N/7`) selector, `WATER_FLOW` + on-demand `LEVER_OPENING` comparison cards, toggleable static zero-phase smoothing on chart/poster rendering while CSV export stays 100% raw (+ conditional `leverOpeningPercent`).
  - `CurveStageSparklineView`: pressure blue + flow cyan (`waterFlow`) + C¹ transition bridge; `CurveImportWorkbenchView`: skip blank `UIPasteboard` items.

- [ ] **Step 1: Implement all Extraction, History, Comparison, Share, and Curve views with `.hoyiTypeBoundary()`**
- [ ] **Step 2: Run `xcodegen generate` to sync `OpenHOYI.xcodeproj`**
- [ ] **Step 3: Build `HoyiApp` Debug & `OpenHOYI-Mock` Debug via `xcodebuild` and confirm 0 errors**
- [ ] **Step 4: Commit `feat(app): upgrade extraction 6+1 curves, default bean pill, observeOnly stop gate, and toggleable #378 smoothing`**

---

### Task 10: Bean Detail 3-Layer Bento, Recovery UX Polish, Settings `#378` Toggle & Full Verification (`HoyiApp` + Gates)

**Files:**
- Modify: `Sources/HoyiApp/Theme/StudioDotMatrixView.swift`
- Create: `Sources/HoyiApp/Beans/BeanDetailBentoViews.swift`
- Modify: `Sources/HoyiApp/Beans/BeansWorkbenchView.swift`
- Modify: `Sources/HoyiApp/Beans/BeanEditorSheets.swift`
- Modify: `Sources/HoyiApp/Home/HomeView.swift`
- Modify: `Sources/HoyiApp/Devices/DeviceConnectionView.swift`
- Modify: `Sources/HoyiApp/Devices/MachineSettingsView.swift`
- Modify: `Sources/HoyiApp/Devices/AppSettingsM1View.swift`
- Modify: `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift`

**Interfaces:**
- `StudioDotMatrixView`: 4×7 `"<"` glyph (`[0b0001, 0b0010, 0b0100, 0b1000, 0b0100, 0b0010, 0b0001]`) + warm-gold (`#C97A10`/`#F5B23E`) ink preservation.
- `BeanDetailBentoViews` (flat subviews + `.hoyiTypeBoundary()`): Edit-only header (`32×32pt` visual / `>=48×48pt` hit target, right-aligned `0pt` flush, zero print button); Card 1 dual synchronized 5×7 dot-matrix (`剩余库存` / `预估可冲`, `<1` warm-gold highlight, 6pt progress bar); Card 2 merged freshness timeline + 3-col dates grid (zero duplicate phase text); Card 3 Studio monochrome default bean toggle/dose chip + tail-preserving `· 拨杆` ledger rows.
- `HomeView` / `DeviceConnectionView` / `MachineSettingsView`: plain-language recovery copy (`关闭提醒` / `Dismiss`), `76pt` wide-landscape end-margin avoidance, offline dismiss, `steps = []` when dismissible, quiet non-safety suppression, downlink danger banner.
- `AppSettingsM1View`: left-column bottom `chartDisplayCard` (`settings_chart_display_section` / `settings_chart_smoothing_toggle`, `图表显示` / `Chart Display`, `曲线自适应平滑` / `Adaptive curve smoothing`, `waveform.path.ecg`, `.tint(theme.switchOn)`, `softImpact` haptic, `.hoyiTypeBoundary()`).

- [x] **Step 1: Implement `StudioDotMatrixView`, `BeanDetailBentoViews`, `BeansWorkbenchView`, `BeanEditorSheets`, recovery UX updates, and `AppSettingsM1View` left-column `chartDisplayCard`**
- [x] **Step 2: Run `xcodegen generate` and extend `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift` with M5a Mock E2E checks (including `settings_chart_smoothing_toggle`, Mock 30s left lever hiding red stop, 3-layer Bento & default bean)**
- [x] **Step 3: Run full verification gates:**
  ```bash
  openspec validate --all --strict --no-interactive
  swift test
  xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
  ```
- [x] **Step 4: Run Release `arm64` all-symbol SwiftUI type-depth audit (`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`), iPad 11" + iPhone 18 Pro Max simulator XCUITest regression, and `python3 scripts/audit_public_safety.py` (0 findings)**
- [x] **Step 5: Update docs with verification boundary matrix (`单测 / Mock / 模拟器已验`, real physical-lever/BLE paths `待真机验收`) and commit**

---

## Verification Evidence & Hardware Acceptance Boundary (M5a)

| Verification Layer | Scope & Evidence | Status |
|---|---|---|
| **SwiftPM Unit & Integration (`swift test`)** | All 6 test targets (`HoyiProtocolTests`: 27, `HoyiSessionTests`: 42, `HoyiDiagnosticsTests`: 11, `HoyiDataTests`: 96 [33 XCTest + 63 Swift Testing], `HoyiPresentationTests`: 62, `HoyiBluetoothTests`: 68 — **306 tests total**, 0 failures, 0 warnings) | **单测已验** |
| **Xcode Build (`HoyiApp` Debug / `OpenHOYI-Mock` Debug / `HoyiApp` Release `arm64`)** | Universal single-target iOS/iPadOS builds succeed with 0 Swift warnings (`xcodegen generate` synced) | **构建已验** |
| **Release `arm64` All-Symbol Stack Audit** | `52,200` Swift symbols scanned via `nm -U` + `xcrun swift demangle`: **`DEMANGLE_BAILOUTS = 0`**, **`MAX_DEMANGLED = 7,324`** (hard gate: `0` bailouts, `< 12,000`) | **栈审已验** |
| **Simulator Mock XCUITest (iPad Pro 11" M5 + iPhone 18 Pro Max)** | 4/4 tests PASS on iPad Pro 11" landscape/portrait + 4/4 tests PASS on iPhone 18 Pro Max landscape/portrait (M1–M4 full regression + M5a `#378` left-column smoothing toggle, 3-layer Bento `<1` cup & zero print placeholder, default bean flow, 6+1 curves, Mock 30s left-lever `observeOnly` strictly hiding red BLE stop + portrait dock collapse, `v5` History `/7` curve replay) | **Mock / 模拟器已验** |
| **OpenSpec & Public Safety Gates** | `openspec validate --all --strict --no-interactive` (6/6 passed, 0 errors, 0 warnings); `python3 scripts/audit_public_safety.py` (`0 findings`) | **门禁已验** |
| **Real HOYI Hardware BLE Paths** | Physical left/right lever start-stop detection, Studio preheat passive-lever handoff, real-machine rinse-guard deduction boundary, physical `0x80` `byte[12]` lever-opening calibration, and live BLE disconnect/reconnect `0x01` readback recovery | **待真机验收** |
