# community-interop-and-care-guidance Specification

## Purpose
Define community ecosystem interoperability and daily care ergonomics, including Visualizer.coffee Shot JSON export and Keychain-isolated direct upload, lossy multi-format curve importing (Decent/GaggiMate/Meticulous) with mandatory warning confirmation, cooldown-gated maintenance guidance, 20-second boiler thermal stability tracking, low-battery scale alerts, and settled post-shot quick review.

## Requirements

### Requirement: Visualizer.coffee Shot JSON Export and Keychain-Isolated Direct Upload
`VisualizerUploadClient` SHALL serialize 10Hz `0x80` samples, net weight, curve metadata, bean/grind, and 1/3/5 rating (`espresso_enjoyment`) into Visualizer Shot JSON for `.json` export and Basic Auth upload to `https://visualizer.coffee/api/shots/upload`. Credentials MUST stay exclusively in `CredentialVault` and `AppBackupSpec.excludedArtifacts`, and `.mock` sandbox MUST simulate local success with zero real outbound requests.

#### Scenario: Mock sandbox simulates Visualizer upload with zero outbound traffic
- **WHEN** a user triggers Visualizer upload while running in `.mock` sandbox mode
- **THEN** `VisualizerUploadClient` MUST produce valid Shot JSON and a simulated share link locally without opening any external network connection, and credentials MUST never appear in backup ZIPs or sync files

### Requirement: Multi-Format Community Curve Lossy Importer With Mandatory Warning Confirmation
`ExternalCurveImporter` SHALL detect and parse Decent `.tcl`/JSON, GaggiMate JSON, and Meticulous JSON into valid HOYI `0x02` 20B `CustomCurveDocument` (`<= 4` stages, single temperature, water-driven stages, clamped targets). It MUST return `lossyWarnings: [String]` detailing stage compression, temperature averaging, and degraded features, and UI MUST require explicit user confirmation before saving.

#### Scenario: Complex external profile produces valid 4-stage curve and mandatory lossy warnings
- **WHEN** a user imports a 6-step variable-temperature Decent `.tcl` profile with pressure/flow limiters
- **THEN** `ExternalCurveImporter` SHALL output a validated `<= 4`-stage single-temperature `CustomCurveDocument` with non-empty `lossyWarnings` explaining every approximation, and the curve MUST NOT be persisted until the user confirms the warning preview

### Requirement: Maintenance Schedule Tracking and Semi-Automatic Safety Wizard
`MaintenanceScheduleStore` SHALL track water backflush, detergent clean, descaling, and filter cycles by timestamp, baseline `cupCount`, and water volume with customizable dual thresholds. `MaintenanceWizardSheet` MUST enforce a steam-cooling pre-check (`steamHeating` + live steam temperature) before descaling, MUST honestly label manual physical valve/blind-basket steps with timers, and MUST NEVER bypass `OutboundWritePolicy`.

#### Scenario: High steam boiler temperature blocks descaling wizard progression
- **WHEN** a user opens the descaling wizard while `steamHeating` is enabled or live steam boiler temperature exceeds the safe cooling threshold
- **THEN** `MaintenanceWizardSheet` MUST block progression into descaling steps, instruct the user to disable steam heating and cool down, and emit zero unauthorized BLE frames

### Requirement: Scale Low-Battery Alert and 20s Boiler Thermal Stability Indicator
The UI SHALL show a low-battery warning when decoded `latestScaleBatteryPercent <= 20` and MUST stay silently hidden when `nil`. `BoilerStabilityTracker` SHALL evaluate a pure `20s` sliding window over `0x40` brew boiler temperature (`±0.5°C` of target) and MUST label the indicator explicitly as "锅炉温稳" without misrepresenting grouphead thermal saturation.

#### Scenario: Boiler stability indicator and scale low-battery warning stay honest
- **WHEN** `0x40` brew boiler temperature remains within `±0.5°C` of target for 20 consecutive seconds and a connected scale reports `batteryPercent == 15` (or `nil`)
- **THEN** the thermal badge SHALL display "锅炉温稳", and the low-battery alert SHALL appear for `15%` and remain hidden when `batteryPercent` is `nil`

### Requirement: Non-Blocking 3-Second Post-Shot Quick Review Bar
`PostShotQuickReviewBar` SHALL appear in settled post-shot state on `ExtractionView` offering 1-tap `1/3/5` rating, `±0.5` grind nudge, quick flavor tags writing directly to `BrewJournalStore`, and 1-tap dismiss/collapse. It MUST enforce `>= 48x48pt` tap targets, `.hoyiTypeBoundary()`, zero `LazyVGrid` in `440pt` landscape, and MUST NOT obscure emergency stop or iPhone 18 Pro Max safe areas.

#### Scenario: Settled shot quick review respects safe areas across iPad and iPhone 18 Pro Max
- **WHEN** an extraction settles on iPhone 18 Pro Max (`440×956pt` or `956×440pt`) or iPad landscape
- **THEN** `PostShotQuickReviewBar` SHALL allow one-tap rating, grind adjustment, tag save, or collapse without obstructing the emergency stop button or Home Indicator safe area
