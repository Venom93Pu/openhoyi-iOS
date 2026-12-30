# m4-real-device-ux-and-ble-resilience Specification

## Purpose
规范 OpenHOYI iOS / iPadOS 真机高频交互与 BLE 稳定性增强：包含非遥测帧隔离与萃取态蒸汽清晰状态、高频事件推送与 10Hz 无丢帧缓冲、快速调温合并队列、180s 后台主动刷新与读回空窗宽限、受门禁保护的咖啡机/蓝牙秤自动重连与 5 分钟手动断开暂停、曲线/序列编辑器数字直输，以及自定义与混合逻辑曲线统一平滑渲染与双单位过渡桥。

## Requirements

### Requirement: Non-Telemetry Frame Isolation and Extraction Steam Clarity
`LiveRuntimeBridge` SHALL update live telemetry frame state only on `0x40` idle and `0x80` extraction frames, never on `0x83` settings or sleep schedule frames. `MachineHomeReadings` MUST distinguish active `0x80` steam reporting pause from genuine `>1500ms` telemetry staleness without fabricating stale temperatures as fresh.

#### Scenario: Settings readback does not wipe live home readings
- **GIVEN** a connected coffee machine streaming fresh `0x40` idle telemetry
- **WHEN** a `0x83` settings frame or sleep schedule part arrives
- **THEN** `lastCoffeeFrame` and `lastCoffeeAtMs` remain the fresh telemetry frame, `MachineHomeReadings.isFresh` stays `true`, and home dials do not flash to `"—"`

#### Scenario: Active 0x80 extraction pauses steam dial without stale alarm
- **GIVEN** fresh `0x80` extraction telemetry is arriving within `1500ms`
- **WHEN** `MachineHomeReadings` projects boiler values
- **THEN** `isFresh` is `true`, `steamPausedDuringExtraction` is `true`, steam temperature remains non-fabricated (`"—"`), and the steam dial displays a calm brewing-pause cue instead of a disconnect warning

### Requirement: Responsive Readback, Boiler Step Coalescing, and Background Settings Refresh
The live runtime SHALL drive session ticks and UI snapshot notifications without `250ms` polling lag, capture every `0x80` sample during active extraction, coalesce unsent rapid `±1°C` boiler temperature taps without replaying dispatched writes, refresh aging idle settings proactively before `180s` expiry, and tolerate transient post-`0x01` `0x40` idle gaps via bounded deferred start.

#### Scenario: Rapid boiler step taps coalesce safely
- **GIVEN** a ready coffee machine at brew target `92°C`
- **WHEN** the user taps `+1°C` three times rapidly (`93°C`, `94°C`, `95°C`)
- **THEN** the UI target reflects `95°C` in place (`0pt` layout shift), only one GATT write runs at a time, and any `FAILED` or `UNKNOWN` outcome immediately halts unsent steps without retrying dispatched writes

#### Scenario: Post-readback idle gap does not spuriously block start
- **GIVEN** a `0x01` settings readback just ran while the machine was awake idle
- **WHEN** the user taps Start during a brief `<4s` `0x40` pause
- **THEN** start waits for the next fresh `0x40` frame before dispatching `0x02` and rejects with a clear timeout message if no fresh idle frame arrives before deadline

### Requirement: Guarded Automatic Device Reconnection
The app SHALL remember the last connected coffee machine and Bluetooth scale locally (outside cross-device backup ZIPs and without storing passwords outside Keychain) and automatically reconnect on cold launch, Bluetooth power-on, and foreground resume when enabled and allowed by `AutomaticConnectionGate`. Explicit manual disconnect MUST pause automatic reconnection for that role for `5 minutes`.

#### Scenario: Mock sandbox and active extraction strictly block auto-connect
- **GIVEN** the app is in `.mock` mode or an extraction/recovery barrier is active
- **WHEN** foreground resume or Bluetooth power-on triggers auto-connect evaluation
- **THEN** no live BLE scan or connection attempt is issued for the blocked role

#### Scenario: Manual disconnect pauses auto-connect for five minutes
- **GIVEN** auto-connect is enabled for a remembered coffee machine or scale
- **WHEN** the user explicitly taps Disconnect on that device
- **THEN** automatic reconnection for that role is paused for `300s`, UI shows the paused status, and manual reconnect or toggling auto-connect immediately clears the pause

### Requirement: Direct Numeric Keyboard Entry in Curve and Sequence Editors
All numeric parameter controls in `CustomCurveEditorView` and `CurveSequenceEditorView` MUST support direct keyboard numeric input alongside `>=48×48pt` `−`/`+` steppers on both iPad and iPhone (including iPhone 18 Pro Max). Submitted values SHALL clamp to protocol bounds and invalid inputs MUST revert safely.

#### Scenario: Direct numeric edit clamps out-of-range value
- **GIVEN** the user opens a custom curve or sequence editor on iPhone or iPad
- **WHEN** the user taps a numeric field, enters an out-of-range value or clears text, and dismisses the keyboard
- **THEN** out-of-range numbers clamp to the field's legal range, invalid text reverts to the previous valid value, and `−`/`+` steppers retain `>=48×48pt` hit targets

### Requirement: Unified Smooth Spline and Hybrid Mode Bridge Rendering
`FactoryCurveSparklineView` and `CustomCurveSparklineView` SHALL share `CurveStageSplinePlanner` so duplicated custom curves match factory monotone cubic smoothness and area fills. Transitions between pressure (`bar`) and flow (`ml/s`) stages MUST render a smooth C¹ gradient bridge with a midpoint handoff node and dual-unit axis cues when `showAxes` is enabled.

#### Scenario: Duplicated custom curve renders smoothly without dashed stair-steps
- **GIVEN** a factory curve duplicated into a custom curve document
- **WHEN** rendered on Home, Curve Library, Editor, or Extraction views
- **THEN** contiguous same-mode stages draw smooth Fritsch–Carlson monotone cubic curves with locked semantic colors and zero dashed vertical step connectors

#### Scenario: Hybrid pressure and flow curve renders smooth gradient bridge
- **GIVEN** a curve containing both pressure (`bar`) and flow (`ml/s`) stages
- **WHEN** rendered with `showAxes: true`
- **THEN** adjacent mode runs connect via a smooth pressure-blue to flow-teal gradient cubic bridge with a midpoint handoff dot and both `12 bar` and `10 ml/s` axis cues

### Requirement: Verification and Hardware Safety Boundaries
All state-machine, spline, persistence, and gate behaviors SHALL be verified by `swift test` and iPad/iPhone simulator UI regression without degrading release binary SwiftUI type-depth bounds; physical HOYI and Bluetooth scale BLE timing behaviors MUST remain labeled `待真机验收` until confirmed on real hardware.

#### Scenario: Release audit confirms zero stack-depth regressions
- **GIVEN** all M4 UI and runtime changes compile for `arm64` Release
- **WHEN** unit tests, `openspec validate --all --strict --no-interactive`, binary type-depth audit, and `audit_public_safety.py` run
- **THEN** all checks pass with zero warnings, zero demangle bailouts, zero symbols over 12K demangled chars, and zero public-safety findings
