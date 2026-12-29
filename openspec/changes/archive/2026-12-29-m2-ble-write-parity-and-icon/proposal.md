# Proposal: Real-Hardware BLE Write Readback Parity & Universal App Icon (`as-built`)

## Why
Initial physical testing on a real HOYI coffee machine and DiFluid Microbalance Ti scale revealed missing post-write `0x01` readback refreshes after settings, weekly sleep schedule, and cup-count writes, silent extraction start blocks in Studio mode, missing backpressure queuing on `.withoutResponse` scale writes, incomplete `UNKNOWN` recovery UX (boiler/schedule resync and standalone scale tare acknowledgement), and a missing Universal `1024×1024` iOS/iPadOS App Icon asset catalog.

## What Changes
- Port full upstream BLE readback & freshness parity across `DeviceSession`, `WriteTrackers`, `CoreBluetoothGattDriver`, and `LiveRuntimeBridge` (boiler/settings `0x01` refresh, weekly sleep schedule `0x09` readback + stale refresh, cup reset `0x0A` post-idle-zero `0x01` refresh, `sleepScheduleEnabled(true)` pre-write schedule refresh, Studio preheat lifecycle + 600s watchdog, rapid `±1°C` temperature supersede & sync-cut reconciliation, initial-sync retry permit, `.withoutResponse` backpressure deferral, and standalone tare `UNKNOWN` recovery).
- Surface clear inline start-block/preheat guidance, sheet-visible status & recovery banners, iPadOS `.alert` confirmations, and downlink-unresponsive guards across `AppShellStore`, `HomeView`, `ExtractionView`, `MachineSettingsView`, and `DeviceConnectionView`.
- Bundle a Universal `1024×1024` opaque RGB `AppIcon` inside `Sources/HoyiApp/Resources/Assets.xcassets` wired via `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` in `project.yml` while keeping single-target Universal packaging (`TARGETED_DEVICE_FAMILY: "1,2"`).

## Verification Boundary
- All protocol, session, bridge, and backpressure state machines are verified via deterministic SwiftPM unit tests and iOS Simulator builds (`HoyiApp` Debug + `OpenHOYI-Mock`).
- Physical HOYI coffee machine and DiFluid scale control/readback paths remain explicitly tagged **待真机验收** until verified on hardware with the hotfix `.ipa`.
