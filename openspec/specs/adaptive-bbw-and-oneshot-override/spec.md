# adaptive-bbw-and-oneshot-override Specification

## Purpose
Define non-destructive Home one-shot brew overrides (temperature, target weight, default-bean brew ratio, and manual-stop bypass), adaptive predictive stop-by-weight with least-squares flow rate and hard lead clamp, and decoupled post-stop drip lag self-learning while preserving all firmware and left-lever safety gates.

## Requirements

### Requirement: Non-Destructive Home One-Shot Override and Ratio-Driven Yield
`OneShotBrewOverride` SHALL adjust `temperatureC` (`75...105°C`) and `yieldMode` (`.weightGrams`, `.ratio(doseGrams, ratio)` from default bean dose, or `.disabledManualStop`) without mutating factory or custom curves. `apply(to:)` MUST safely expand `maximumWaterMl` and final-stage water within `CustomCurveStartPolicy` when higher yield risks early water cutoff, MUST keep firmware `1.1.4` `0x11` `96°C` cap, and SHALL clear after shot settlement.

#### Scenario: Factory curve one-shot ratio override expands water limit without mutating catalog
- **WHEN** a user selects a factory curve, applies a one-shot ratio override (`18.0g × 1:2.5 = 45.0g`) and temperature `+2°C` via "仅本次生效"
- **THEN** `apply(to:)` SHALL produce valid `StartParameters` with the overridden temperature and safely expanded `maximumWaterMl` within policy limits, MUST leave the bundled factory curve untouched, MUST hide "同步写回模板" for factory curves, and SHALL clear the override once the shot settles

#### Scenario: Custom curve allows explicit template write-back while preserving firmware preheat ceiling
- **WHEN** a user edits a custom curve in `OneShotOverrideSheet` and chooses "同步写回模板" with target temperature above `96°C` on firmware `1.1.4`
- **THEN** the custom curve document SHALL be updated only upon explicit confirmation, and Studio `0x11` preheat SHALL continue enforcing the firmware `1.1.4` `96°C` cap

### Requirement: Adaptive Predictive Brew-by-Weight Stop With Hardware Safety Gates
`VolumetricRateCalculator` SHALL fit a `1.5–2.0s` sliding least-squares flow slope, clamp negative slopes to `0`, and MUST clear on tare confirmation. Predictive `ExtractionPolicy` MUST clamp lookahead to `<= 6.0g` (`600`), MUST preserve `minimumBrewMs = 7_000ms` and `1_500ms` scale-disconnect stop, and SHALL trigger only for App shots and right-lever auto (`slot 9`); left-lever (`slot 6/7`) MUST stay `observeOnly`.

#### Scenario: Predictive stop clamps lookahead and clears window on tare
- **WHEN** a tare confirmation arrives followed by noisy weight samples with transient vibration spike
- **THEN** `VolumetricRateCalculator` MUST discard all pre-tare samples, MUST clamp `predictedAddedHundredthsGram` to `0...600`, and `ExtractionPolicy` MUST NOT issue `.targetWeight` before `7_000ms` elapsed

#### Scenario: Left-lever manual shot never receives an automated stop frame
- **WHEN** a user pulls a left-lever manual shot (`slot 6` or `slot 7`) with a connected scale and predictive BBW enabled
- **THEN** the session MUST remain `observeOnly` and MUST NOT emit any `0x02` stop command even after weight exceeds target

### Requirement: Non-Blocking Post-Stop Drip Observation and Per-Curve Lag Learning
After pump stop completes, the runtime SHALL run a read-only, non-blocking `3.5s` post-stop drip observation window strictly decoupled from `isShotActiveOrUnsettled` and `machineWritePendingBusy`. `AdaptiveStopLagStore` SHALL persist per-`curveId` learned lag in the active sandbox via moving average clamped to `150...2500ms`, and MUST reject anomalies such as negative weight jumps from cup removal or extreme overshoot outliers.

#### Scenario: Post-stop drip observation never blocks standby controls and rejects cup removal
- **WHEN** a shot stops and the cup is lifted (`-120g` jump) during the `3.5s` post-stop drip window
- **THEN** `isShotActiveOrUnsettled` and `machineWritePendingBusy` MUST remain `false` so standby UI and controls stay responsive, and `AdaptiveStopLagStore` MUST reject the sample without corrupting the stored `lagMs`

### Requirement: Responsive Home Override Controls and Safe-Area Compliance
Home Hero card SHALL expose a `>= 48x48pt` override trigger and active-override pill with one-tap clear. `OneShotOverrideSheet` SHALL use `HoyiNumericStepperRow`, ratio pills, left-lever exclusion notice, `Text(verbatim:)`, and `.hoyiTypeBoundary()`, MUST avoid `LazyVGrid` in `440pt` landscape, and MUST keep emergency stop and iPhone 18 Pro Max safe areas clear; real-hardware lag convergence stays pending real-device acceptance.

#### Scenario: Override sheet stays accessible on iPhone 18 Pro Max portrait and landscape
- **WHEN** `OneShotOverrideSheet` is presented on `440×956pt` portrait or `956×440pt` landscape
- **THEN** all steppers and ratio buttons SHALL maintain `>= 48x48pt` hit targets without `LazyVGrid` clipping or overlapping system safe areas
