import Foundation
import HoyiProtocol
import HoyiSession

/// Outcome returned by `OpenMcpDeviceControl.disconnectDevice(_:bridge:)`.
public enum OpenMcpDisconnectOutcome: Equatable, Sendable {
    case disconnected(
        device: McpDeviceKind,
        previousState: String,
        currentState: String,
        autoReconnectPaused: Bool,
        autoReconnectPauseMs: Int64?,
        message: String
    )
    case alreadyDisconnected(
        device: McpDeviceKind,
        autoReconnectPaused: Bool,
        message: String
    )
    case noPersistentConnection(
        device: McpDeviceKind,
        message: String
    )
    case rejected(
        device: McpDeviceKind,
        reason: String,
        message: String,
        extractionState: String? = nil,
        deviceState: String? = nil
    )
}

/// Outcome returned by `OpenMcpDeviceControl.sleepCoffeeMachine(bridge:)`.
public enum OpenMcpSleepOutcome: Equatable, Sendable {
    case sleepRequested(
        sleepNowState: String,
        coffeeState: String,
        bleRemainsConnected: Bool,
        message: String
    )
    case alreadyAsleep(
        coffeeState: String,
        bleRemainsConnected: Bool,
        message: String
    )
    case rejected(
        reason: String,
        message: String,
        coffeeState: String? = nil,
        extractionState: String? = nil,
        alarmBits: UInt16? = nil,
        firstBlockingAlarmBit: Int? = nil,
        sleepNowState: String? = nil
    )
}

/// Conservative hardware safety gate and orchestration layer for Open MCP device control:
/// - `disconnect_device` (`control:device`): transport-only BLE disconnect with 5m auto-reconnect pause
///   on `coffee`/`scale`, and printer-free safe idempotent no-ops on `label_printer`/`receipt_printer`.
/// - `sleep_coffee_machine` (`control:power`): enforces all 12 conservative raw safety gates in exact
///   priority order without ever exposing heating, extraction, emergency stop, setting writes, or silent recovery clear.
public enum OpenMcpDeviceControl {
    public static func disconnectDevice(
        _ device: McpDeviceKind,
        bridge: any HoyiNetworkDeviceBridge
    ) async -> OpenMcpDisconnectOutcome {
        switch device {
        case .receiptPrinter:
            return .noPersistentConnection(
                device: .receiptPrinter,
                message: "Thermal receipt printers are not connected persistently on iOS/iPadOS; no persistent connection is held."
            )
        case .labelPrinter:
            return .alreadyDisconnected(
                device: .labelPrinter,
                autoReconnectPaused: false,
                message: "Label printer is not managed on iOS/iPadOS and is already disconnected."
            )
        case .coffee:
            return await disconnectCoffee(bridge: bridge)
        case .scale:
            return await disconnectScale(bridge: bridge)
        }
    }

    private static func disconnectCoffee(bridge: any HoyiNetworkDeviceBridge) async -> OpenMcpDisconnectOutcome {
        let snap = await bridge.readDeviceSafetySnapshot()
        if !snap.serviceAvailable {
            return .alreadyDisconnected(
                device: .coffee,
                autoReconnectPaused: snap.autoReconnectPausedCoffee,
                message: "Coffee machine is already disconnected (device service is not active)."
            )
        }
        let coffeeStateName = snap.coffeeState.rawValue.uppercased()
        if DeviceConnectionGate.unsettled(snap.shotState)
            || snap.extractionActive
            || snap.scalePreflightActive
            || snap.sequenceActive
            || snap.pendingIdleFreshStartActive {
            return .rejected(
                device: .coffee,
                reason: "extraction_active",
                message: "Refused to disconnect coffee machine while an extraction is active or unsettled (\(snap.shotState.rawValue)). Stop or settle the extraction first.",
                extractionState: snap.shotState.rawValue,
                deviceState: coffeeStateName
            )
        }
        if snap.manualShotActive {
            return .rejected(
                device: .coffee,
                reason: "manual_extraction_active",
                message: "Refused to disconnect coffee machine while a manual/lever extraction is active.",
                extractionState: snap.shotState.rawValue,
                deviceState: coffeeStateName
            )
        }
        let preheatActive = snap.brewPreparationState == .writing
            || snap.brewPreparationState == .waitingTemp
            || snap.brewPreparationState == .ready
            || snap.brewPreparationState == .cancelling
            || snap.brewPreparationState == .cancelWritten
        if preheatActive {
            return .rejected(
                device: .coffee,
                reason: "preheat_active",
                message: "Refused to disconnect coffee machine while preheating is active; cancel preheating in the app first.",
                deviceState: coffeeStateName
            )
        }
        if snap.anyControlWriteInFlight || snap.sleepWriteInProgress {
            return .rejected(
                device: .coffee,
                reason: "machine_write_busy",
                message: "Refused to disconnect coffee machine while a machine write transaction is still awaiting confirmation.",
                deviceState: coffeeStateName
            )
        }
        if snap.coffeeState == .disconnected {
            return .alreadyDisconnected(
                device: .coffee,
                autoReconnectPaused: snap.autoReconnectPausedCoffee,
                message: "Coffee machine is already disconnected."
            )
        }

        switch await bridge.disconnectCoffeeForMcp() {
        case .success:
            return .disconnected(
                device: .coffee,
                previousState: coffeeStateName,
                currentState: "DISCONNECTED",
                autoReconnectPaused: true,
                autoReconnectPauseMs: AutoConnectRolePolicy.manualDisconnectPauseMs,
                message: "Disconnected coffee machine BLE link and paused automatic reconnection for 5 minutes. No hardware power/stop command was sent."
            )
        case .failure(let error):
            return .rejected(
                device: .coffee,
                reason: error.reason,
                message: error.message,
                deviceState: coffeeStateName
            )
        }
    }

    private static func disconnectScale(bridge: any HoyiNetworkDeviceBridge) async -> OpenMcpDisconnectOutcome {
        let snap = await bridge.readDeviceSafetySnapshot()
        if !snap.serviceAvailable {
            return .alreadyDisconnected(
                device: .scale,
                autoReconnectPaused: snap.autoReconnectPausedScale,
                message: "Bluetooth scale is already disconnected (device service is not active)."
            )
        }
        let scaleStateName = snap.scaleState.rawValue.uppercased()
        let anyExtraction = !DeviceConnectionGate.mayDisconnect(state: snap.shotState)
            || snap.extractionActive
            || snap.scalePreflightActive
            || snap.sequenceActive
            || snap.pendingIdleFreshStartActive
            || snap.manualShotActive
        if anyExtraction && (snap.targetWeightActive || snap.sequenceScaleModeActive) {
            return .rejected(
                device: .scale,
                reason: "target_weight_extraction_active",
                message: "Refused to disconnect Bluetooth scale while a target-weight extraction depends on scale readings.",
                extractionState: snap.shotState.rawValue,
                deviceState: scaleStateName
            )
        }
        if !DeviceConnectionGate.mayDisconnect(state: snap.shotState)
            || snap.extractionActive
            || snap.scalePreflightActive
            || snap.sequenceActive
            || snap.pendingIdleFreshStartActive {
            return .rejected(
                device: .scale,
                reason: "extraction_active",
                message: "Refused to disconnect Bluetooth scale while an extraction is active or unsettled (\(snap.shotState.rawValue)).",
                extractionState: snap.shotState.rawValue,
                deviceState: scaleStateName
            )
        }
        if snap.manualShotActive {
            return .rejected(
                device: .scale,
                reason: "manual_extraction_active",
                message: "Refused to disconnect Bluetooth scale while a manual/lever extraction is active.",
                extractionState: snap.shotState.rawValue,
                deviceState: scaleStateName
            )
        }
        if snap.scaleTareInFlight
            || snap.scaleTareState == .writing
            || snap.scaleTareState == .waitingZero {
            return .rejected(
                device: .scale,
                reason: "tare_in_progress",
                message: "Refused to disconnect Bluetooth scale while a tare operation is in flight.",
                deviceState: scaleStateName
            )
        }
        if snap.scaleState == .disconnected {
            return .alreadyDisconnected(
                device: .scale,
                autoReconnectPaused: snap.autoReconnectPausedScale,
                message: "Bluetooth scale is already disconnected."
            )
        }

        switch await bridge.disconnectScaleForMcp() {
        case .success:
            return .disconnected(
                device: .scale,
                previousState: scaleStateName,
                currentState: "DISCONNECTED",
                autoReconnectPaused: true,
                autoReconnectPauseMs: AutoConnectRolePolicy.manualDisconnectPauseMs,
                message: "Disconnected Bluetooth scale BLE link and paused automatic reconnection for 5 minutes."
            )
        case .failure(let error):
            return .rejected(
                device: .scale,
                reason: error.reason,
                message: error.message,
                deviceState: scaleStateName
            )
        }
    }

    /// Evaluates all 12 conservative raw safety gates in exact priority order before invoking
    /// `bridge.sleepCoffeeMachineForMcp()`.
    public static func sleepCoffeeMachine(
        bridge: any HoyiNetworkDeviceBridge
    ) async -> OpenMcpSleepOutcome {
        let snap = await bridge.readDeviceSafetySnapshot()
        let coffeeStateName = snap.coffeeState.rawValue.uppercased()

        // Gate 1: service_unavailable
        if !snap.serviceAvailable {
            return .rejected(
                reason: "service_unavailable",
                message: "Device service is not running; coffee machine is not connected."
            )
        }

        // Gate 2: firmware_unsupported (only 1.1.3-1.1.6 open for control)
        if snap.coffeeState == .unsupported || (snap.coffeeState == .ready && !snap.firmwareSupported) {
            return .rejected(
                reason: "firmware_unsupported",
                message: "Coffee machine firmware/protocol is unsupported for remote control commands.",
                coffeeState: coffeeStateName
            )
        }

        // Gate 3: not_connected (including unresponsive downlink) & sleep_not_supported
        if snap.coffeeState != .ready || snap.downlinkUnresponsive {
            let detail = snap.downlinkUnresponsive
                ? "Coffee machine downlink is currently unresponsive."
                : "Coffee machine is not connected and READY (current state: \(coffeeStateName))."
            return .rejected(
                reason: "not_connected",
                message: detail,
                coffeeState: coffeeStateName
            )
        }
        if !snap.sleepSupported {
            return .rejected(
                reason: "sleep_not_supported",
                message: "Immediate sleep control is not supported by the current coffee machine session.",
                coffeeState: coffeeStateName
            )
        }

        // Gate 4: extraction_active
        if DeviceConnectionGate.unsettled(snap.shotState)
            || snap.extractionActive
            || snap.scalePreflightActive
            || snap.sequenceActive
            || snap.pendingIdleFreshStartActive {
            return .rejected(
                reason: "extraction_active",
                message: "Refused to put coffee machine to sleep while an extraction is active or unsettled (\(snap.shotState.rawValue)).",
                coffeeState: coffeeStateName,
                extractionState: snap.shotState.rawValue
            )
        }

        // Gate 5: manual_extraction_active
        if snap.manualShotActive {
            return .rejected(
                reason: "manual_extraction_active",
                message: "Refused to put coffee machine to sleep while a manual/lever extraction is active.",
                coffeeState: coffeeStateName,
                extractionState: snap.shotState.rawValue
            )
        }

        // Gate 6: preheat_active (NEVER implicitly cancels preheat; `.unknown` routes to Gate 9 recovery_required)
        if snap.brewPreparationState != .idle && snap.brewPreparationState != .unknown {
            return .rejected(
                reason: "preheat_active",
                message: "Refused to put coffee machine to sleep while preheating is active; cancel preheating first.",
                coffeeState: coffeeStateName
            )
        }

        // Gate 7: sleep_in_progress
        if snap.sleepWriteInProgress {
            return .rejected(
                reason: "sleep_in_progress",
                message: "A sleep command is already in flight (\(snap.sleepNowStateName)).",
                coffeeState: coffeeStateName,
                sleepNowState: snap.sleepNowStateName
            )
        }

        // Gate 8: machine_write_busy (includes boilerTargetSteps.active || autoRefreshInFlight)
        if snap.anyControlWriteInFlight {
            return .rejected(
                reason: "machine_write_busy",
                message: "Another coffee machine write transaction is in progress; retry after it settles.",
                coffeeState: coffeeStateName
            )
        }

        // Gate 9: recovery_required (raw unfiltered state — NEVER reuses #371 UI-silenced unknownWriteKind)
        if snap.hasAnyRawRecoveryRequired {
            return .rejected(
                reason: "recovery_required",
                message: "Unresolved machine write or safety recovery state requires in-app confirmation before sending sleep.",
                coffeeState: coffeeStateName,
                sleepNowState: snap.sleepNowStateName
            )
        }

        // Gate 10: extraction_active (0x80 frame) / not_idle / telemetry_stale
        if case .extraction = snap.lastCoffeeFrame {
            return .rejected(
                reason: "extraction_active",
                message: "Coffee machine is reporting active extraction telemetry; sleep is only allowed from idle.",
                coffeeState: coffeeStateName,
                extractionState: snap.shotState.rawValue
            )
        }
        let idleFromFrame: IdleTelemetry?
        if case .idle(let idle) = snap.lastCoffeeFrame {
            idleFromFrame = idle
        } else {
            idleFromFrame = nil
        }
        guard snap.hasIdleTelemetry || idleFromFrame != nil else {
            return .rejected(
                reason: "not_idle",
                message: "No idle telemetry has been observed from the coffee machine yet.",
                coffeeState: coffeeStateName
            )
        }
        let idleObservedAt = snap.lastIdleAtMs ?? snap.lastCoffeeAtMs
        guard snap.idleTelemetryFresh,
              TelemetryFreshness.isFresh(atMs: idleObservedAt, nowMs: snap.nowMonotonicMs) else {
            return .rejected(
                reason: "telemetry_stale",
                message: "Coffee machine idle telemetry is stale; wait for a fresh idle frame before sleeping.",
                coffeeState: coffeeStateName
            )
        }

        // Gate 11: already_asleep (idempotent isError: false) / sleep_state_unknown
        let sleepRaw = snap.sleepStateRaw ?? idleFromFrame?.sleepStateRaw
        if sleepRaw == 1 {
            return .alreadyAsleep(
                coffeeState: coffeeStateName,
                bleRemainsConnected: true,
                message: "Coffee machine is already asleep. Note: sleep does not disconnect the BLE link; call disconnect_device(device='coffee') if you also want to disconnect Bluetooth."
            )
        }
        guard sleepRaw == 0 else {
            return .rejected(
                reason: "sleep_state_unknown",
                message: "Coffee machine reported an unrecognized sleep state (\(sleepRaw.map(String.init) ?? "nil")).",
                coffeeState: coffeeStateName
            )
        }

        // Gate 12: blocking_alarm (0xBFFF mask; only C16 / 0x4000 is non-blocking and allowed)
        let alarmBits = snap.alarmBits ?? idleFromFrame?.alarmBits ?? 0
        if snap.blockingAlarm || !CoffeeAlarmPolicy.permitsNewControl(alarmBits) {
            let firstBit = CoffeeAlarmPolicy.firstBlockingBit(for: alarmBits)
            return .rejected(
                reason: "blocking_alarm",
                message: "Refused to put coffee machine to sleep while a blocking machine alarm is active (alarmBits=\(alarmBits), firstBlockingBit=\(firstBit.map(String.init) ?? "none")).",
                coffeeState: coffeeStateName,
                alarmBits: alarmBits,
                firstBlockingAlarmBit: firstBit
            )
        }

        // Defense-in-depth 1:1 guard with LiveRuntimeBridge.canAcceptRemoteSleepCommand()
        guard snap.canAcceptRemoteSleep else {
            return .rejected(
                reason: "sleep_rejected",
                message: "Coffee machine safety predicate refused remote sleep.",
                coffeeState: coffeeStateName
            )
        }

        switch await bridge.sleepCoffeeMachineForMcp() {
        case .success(let postState):
            return .sleepRequested(
                sleepNowState: postState,
                coffeeState: coffeeStateName,
                bleRemainsConnected: true,
                message: "Sent immediate sleep command to the coffee machine via OpenHOYI's gated idle sleep path. Note: this only requests machine sleep and does NOT disconnect the BLE link; call disconnect_device(device='coffee') if you also want to disconnect Bluetooth."
            )
        case .failure(let error):
            return .rejected(
                reason: error.reason,
                message: error.message,
                coffeeState: coffeeStateName
            )
        }
    }
}
