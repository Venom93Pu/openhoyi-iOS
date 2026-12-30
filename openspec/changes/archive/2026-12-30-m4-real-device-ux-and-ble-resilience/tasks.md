# Tasks: m4-real-device-ux-and-ble-resilience

## 1. BLE Telemetry Stability, Fast Event Push, Coalescing & Background Refresh
- [x] 1.1 (`HoyiSession`) Add `BoilerTargetSteps.swift` (single-channel unsent-intent coalescing queue for rapid `±1°C` brew/steam adjustments) and `AutomaticSettingsRefresh.swift` (`350ms` passive grace, `30s` cooldown) with unit tests in `Tests/HoyiSessionTests/`.
- [x] 1.2 (`HoyiPresentation`) Extend `MachineHomeReadings` in `ExtractionIslandPolicy.swift` with `steamPausedDuringExtraction` + readback-gap freshness helpers and add unit tests in `Tests/HoyiPresentationTests/`.
- [x] 1.3 (`HoyiBluetooth`) Fix `LiveRuntimeBridge.handleCoffeeFrame` so `.settings` / `.sleepPart` never overwrite `lastCoffeeFrame` / `lastCoffeeAtMs`; add internal `100ms` driver ticker + event notification stream + 10Hz shot-point buffer + `BoilerTargetSteps` + `AutomaticSettingsRefresh` + `settingsReadbackGap` / `PendingIdleFreshStart`; add regression tests in `Tests/HoyiBluetoothTests/`.
- [x] 1.4 (`HoyiApp`) Wire event-driven live snapshots, 10Hz shot points, coalesced in-place boiler targets, calm steam-paused cue in `BoilerTemperatureDialView.swift`, and readback-gap grace in `HomeView.swift` / `AppShellStore.swift`.

## 2. Coffee Machine & Bluetooth Scale Auto-Connect
- [x] 2.1 (`HoyiSession`) Add `AutomaticConnectionGate.swift` (per-role safety gate + `5-minute` manual-disconnect pause policy + retry backoff) and unit tests in `Tests/HoyiSessionTests/`.
- [x] 2.2 (`HoyiData`) Add local `"devices"` remembered-device persistence helpers on `PreferencesStore` (preserving `PreferenceGroup.allCases.count == 22` and backup isolation) and unit tests in `Tests/HoyiDataTests/`.
- [x] 2.3 (`HoyiBluetooth`) Expose CoreBluetooth central-state observer on `CentralManagerCoordinator` so `.poweredOn` triggers auto-connect safely.
- [x] 2.4 (`HoyiApp`) Wire auto-connect orchestration in `AppShellStore` (cold launch, `.poweredOn`, foreground resume, 5-min manual disconnect pause, Mock exclusion) and add auto-connect toggles, remembered device info, and pause/forget controls to `DeviceConnectionView.swift`.

## 3. Direct Numeric Input Across Curve & Sequence Editors
- [x] 3.1 (`HoyiApp`) Create `Sources/HoyiApp/Theme/HoyiNumericStepperRow.swift` supporting direct integer, tenths decimal, and signed tenths keyboard input with Done toolbar, range clamping, invalid revert, and `>=48×48pt` `−`/`+` steppers.
- [x] 3.2 (`HoyiApp`) Upgrade all 8 stepper rows in `CustomCurveEditorView.swift` and all 14 stepper rows in `CurveSequenceEditorView.swift` to `HoyiNumericStepperRow`.

## 4. Unified Smooth Curves & Hybrid Pressure-Flow Transition Bridge
- [x] 4.1 (`HoyiPresentation`) Add `Sources/HoyiPresentation/Chart/CurveStageSplinePlanner.swift` computing Fritsch–Carlson same-mode monotone cubic runs + smooth C¹ S-curve hybrid transition bridges + midpoint handoff metadata + dual-axis flags, with unit tests in `Tests/HoyiPresentationTests/`.
- [x] 4.2 (`HoyiApp`) Create shared `Sources/HoyiApp/Curves/CurveStageSparklineView.swift` and migrate `FactoryCurveSparklineView` (`CurvesM1PickerView.swift`), `CustomCurveSparklineView` (`CustomCurveEditorView.swift`), and `HomeView.swift` (`showAreaFill: true`).

## 5. Verification, OpenSpec Archive & Release IPA
- [x] 5.1 Run `openspec validate --all --strict --no-interactive`, `swift test`, and `xcodebuild` (`HoyiApp` Debug + Release `arm64`, `OpenHOYI-Mock` Debug).
- [x] 5.2 Run Release `arm64` all-symbol SwiftUI binary type-depth audit (`OVER_12K = 0`, `DEMANGLE_BAILOUTS = 0`) and simulator XCUITest regression on iPad Pro 11" & iPhone 18 Pro Max.
- [x] 5.3 Run `python3 scripts/audit_public_safety.py`, update docs, archive OpenSpec (`openspec archive m4-real-device-ux-and-ble-resilience --yes`), and package verified unsigned Universal `arm64` IPA.
