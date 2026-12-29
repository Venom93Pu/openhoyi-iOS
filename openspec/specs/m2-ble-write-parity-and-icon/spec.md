# m2-ble-write-parity-and-icon Specification

## Purpose
定义 OpenHOYI iOS / iPadOS 真机 BLE 写后读回刷新（设置 `0x01`、每周睡眠计划 `0x09`、杯数清零 `0x0A`、过期设置与计划自动刷新）、Studio 预热生命周期与 600s Watchdog、快调温度与切点对账、CoreBluetooth 无应答写背压排队、独立去皮 `UNKNOWN` 人工确认恢复、UI 防静默门禁，以及单 Target Universal `1024×1024` `AppIcon` 打包契约（实机 BLE 硬件路径保持「待真机验收」标注）。

## Requirements

### Requirement: Bounded Post-Write 0x01 Readback and Pre-Write Stale Refresh Parity
The coffee BLE session and runtime bridge SHALL trigger bounded authenticated `0x01` time-sync readback refreshes after successful settings (`+250ms`/`+1250ms`), weekly sleep schedule (`+700ms`/`+4200ms`), and post-idle-zero cup reset (`1x`) writes without replaying control writes, and MUST auto-refresh stale (`>180s`) `0x83` and `0x83 0x40/0x80` readbacks before dispatching dependent writes.

#### Scenario: Stale settings and weekly sleep schedule writes refresh and confirm without control replay
- **WHEN** a boiler temperature, `sleepScheduleEnabled(true)`, `0x09` weekly sleep schedule, or `0x0A` cup reset write is requested after `>180s` idle time
- **THEN** the bridge dispatches a bounded `0x01` pre-write refresh waiting for required `0x83` / `0x83 0x40/0x80` frames, sends the control write once, schedules bounded post-write `0x01` readback refreshes without replaying control commands, and clears durable recovery on matching readback (real machine verification remains pending hardware acceptance)

#### Scenario: Boiler mismatch reconciliation requires strictly post-sync 0x83 evidence
- **WHEN** an `0x83` settings notification arrives after a boiler heating toggle write
- **THEN** `qualifiesBoilerSyncedSettings` rejects frames captured before `0x01` dispatch (`readbackSequence <= syncCutSequence` or `observedAt < syncDispatchedAtMs`) and accepts post-sync frames within `syncEvidenceDeadline` for both automatic and manual resync recovery

### Requirement: Studio Preheat Lifecycle, Rapid Temperature Adjust, and Backpressure Safety
The runtime bridge SHALL require `brewHeating == true` before Studio preheat, consume active preheat upon extraction start, enforce the 600s `BrewPreparationWatchdog` cancel (`0x11(0)`), allow rapid `±1°C` temperature updates during `.waitingReadback` without surfacing false `UNKNOWN` errors, and defer `.withoutResponse` scale writes under CoreBluetooth backpressure until `peripheralIsReady(toSendWriteWithoutResponse:)`.

#### Scenario: Preheat retargeting, extraction consume, and scale backpressure deferral preserve serial guarantees
- **WHEN** Studio preheat holds `.ready` and the user retargets temperature or starts extraction, or a `.withoutResponse` scale write hits `canSendWriteWithoutResponse == false`
- **THEN** preheat cleanly retargets or transitions to `.idle` on extraction start (and auto-cancels via `0x11(0)` at 600s if left active), and CoreBluetooth holds the single serial pending slot until `peripheralIsReady(toSendWriteWithoutResponse:)` dispatches and completes the deferred write without dropping frames

### Requirement: Explicit Start Diagnostics, Standalone Tare Recovery, and Universal App Icon
The app shell SHALL surface explicit inline start-block, Studio preheat, downlink-unresponsive, `TARE_UNCONFIRMED`, manual resync, and standalone scale tare `UNKNOWN` acknowledgement controls (preserving `PreheatShellStatusCard` `0pt` geometry, `>=48×48pt` hit targets, and `.alert` confirmations), and SHALL compile a single Universal `1024×1024` opaque RGB `AppIcon` asset catalog in `HoyiApp`.

#### Scenario: Unknown scale tare recovery and Universal AppIcon packaging satisfy safety and build gates
- **WHEN** standalone scale tare enters `.unknown`, or `HoyiApp` is built for iOS Simulator and Release `iphoneos` arm64
- **THEN** `StandaloneTare.acknowledgeUnknown()` clears durable storage (`F_FULLFSYNC`) only after explicit user confirmation and unlocks subsequent brews, inline sheet/view banners expose recovery actions, and the built bundle contains `UIDeviceFamily = [1, 2]`, `CFBundleIconName = AppIcon`, `Assets.car`, and compiled `AppIcon*.png` resources
