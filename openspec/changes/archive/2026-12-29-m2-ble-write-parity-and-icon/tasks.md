# Tasks: m2-ble-write-parity-and-icon (`as-built`)

- [x] Port `BoilerReadback`, `SleepScheduleReadback`, `CupResetRefresh`, `StaleSettingsRefresh(requireSleepSchedule:)`, `qualifiesBoilerSyncedSettings`, `synchronizationRefreshPermit`, and `stopExtraction` post-cancel `beforeDispatch` recheck in `DeviceSession.swift` and `LiveRuntimeBridge.swift`.
- [x] Wire Studio preheat `brewHeating` guard, `.ready` retarget/consume, 600s `BrewPreparationWatchdog`, rapid `±1°C` temperature supersede, `resyncUnknownMachineWrite()`, `StandaloneTareDispatchPermit`, and `StandaloneTare.acknowledgeUnknown()`.
- [x] Implement `DeferredWriteWithoutResponse` backpressure queueing in `CoreBluetoothGattDriver.swift` driven by `peripheralIsReady(toSendWriteWithoutResponse:)`.
- [x] Update `AppShellStore`, `HomeView`, `ExtractionView`, `MachineSettingsView`, and `DeviceConnectionView` with inline start-block/preheat/recovery banners, `!store.controlUnresponsive` write locks, `.alert` confirmations, high-contrast amber button labels, and sheet status banners.
- [x] Add Universal `1024×1024` opaque RGB `AppIcon` (`Assets.xcassets`) and configure `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` in `project.yml`.
- [x] Verify `swift test`, `HoyiApp` Debug & `OpenHOYI-Mock` simulator builds (0 Swift warnings), `openspec validate --all --strict --no-interactive`, `openspec validate --archived --strict --no-interactive`, `plutil -lint Config/Info.plist`, and `python3 scripts/audit_public_safety.py` (`0 findings`). Physical HOYI machine & DiFluid scale testing remains **待真机验收**.
