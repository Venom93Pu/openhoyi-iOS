## ADDED Requirements

### Requirement: Coffee Auto-Connect Failure Classification
The system SHALL distinguish genuine authentication failures from unreachable connect timeouts when updating `coffeeAuthFailureAddress`, and MUST NOT permanently block automatic coffee-machine reconnection on `CoffeeSessionFailure.connect`, `.other`, or `.protocolTimeout` with an already-saved Keychain password.

#### Scenario: Machine powered off at launch times out then powers on later
- **WHEN** the app starts in `.live` mode with a remembered coffee machine and saved Keychain password while the coffee machine is powered off
- **AND** the first BLE connect attempt times out after 22 seconds (`CoffeeSessionFailure.connect`)
- **THEN** `coffeeAuthFailureAddress` MUST remain `nil`
- **AND** automatic reconnection SHALL schedule the next attempt after the 3-second foreground unreachable cooldown and connect once the machine powers on

#### Scenario: Genuine authentication failure still blocks automatic retry
- **WHEN** a coffee connection fails with `CoffeeSessionFailure.auth`, or fails with `CoffeeSessionFailure.protocolTimeout` while verifying a newly entered unpersisted password
- **THEN** `coffeeAuthFailureAddress` MUST be set to that address to stop automatic retries and prompt the user to re-enter the 6-digit password

### Requirement: Foreground Unreachable Retry Cadence and Wakeup Without Weakening Safety Gates
`AutoConnectRolePolicy` SHALL support a 3-second foreground unreachable retry cooldown (`recordConnectTimeout`) and a `requestSoon` wakeup trigger while MUST preserving the 5-minute manual disconnect pause, `[5s, 15s, 30s]` general failure backoff, Mock sandbox isolation, and all `AutomaticConnectionGate` hardware safety blocks.

#### Scenario: Returning to foreground or sibling device ready wakes waiting reconnect
- **WHEN** automatic reconnect is waiting in failure backoff (and NOT in a 5-minute manual disconnect pause) and the app returns to foreground or the sibling device reaches `.ready`
- **THEN** `requestSoon` SHALL allow an immediate eligibility check without bypassing manual disconnect pause or extraction/recovery safety gates

### Requirement: CoreBluetooth Fallback Scan Cleanup and Pending Cancel Hygiene
`CentralManagerCoordinator` and `LiveRuntimeBridge` SHALL synchronize and release leaked `connectFallbackScanActive` state when coffee or scale sessions enter `.disconnected` or `.failed`, and `CoreBluetoothCentralBackend` MUST NOT leak `PeripheralDisconnectTracker` pending cancel counts when cancelling a never-connected `.connecting` peripheral.

#### Scenario: Fallback scan stops on timeout and restarts cleanly on retry
- **WHEN** a coffee or scale connection uses `live_scan` fallback and times out to `.failed`
- **THEN** `CentralManagerCoordinator` SHALL stop the idle fallback scan (`isConnectFallbackScanActive == false`)
- **AND** a subsequent automatic retry SHALL start a fresh fallback scan and connect once the device advertises

### Requirement: Honest Unreachable vs Auth Failure UI Copy and Verification Boundary
`DeviceConnectionView` SHALL display the red password-authentication alarm card ONLY when `coffeeAuthFailureAddress != nil`, and MUST show a calm auto-connect waiting hint on unreachable connect timeout. Real-device BLE timing after cold machine power-on SHALL remain clearly labeled as pending physical hardware acceptance until verified on real HOYI hardware.

#### Scenario: Machine powered off shows calm waiting copy instead of password error
- **WHEN** `coffeeState == .failed` with `coffeeAuthFailureAddress == nil` on iPad or iPhone (including iPhone 18 Pro Max)
- **THEN** `DeviceConnectionView` MUST NOT display the red password authentication failure card and SHALL preserve `>= 48x48pt` tap targets and `.hoyiTypeBoundary()` stack safety
