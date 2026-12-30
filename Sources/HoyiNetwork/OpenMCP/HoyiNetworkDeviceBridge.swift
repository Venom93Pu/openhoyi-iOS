import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession

/// Device kinds accepted by Open MCP `disconnect_device`.
public enum McpDeviceKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case coffee = "coffee"
    case scale = "scale"
    case labelPrinter = "label_printer"
    case receiptPrinter = "receipt_printer"

    public var wire: String { rawValue }

    public static let allWires: [String] = allCases.map(\.wire)

    public static func fromWire(_ raw: String?) -> McpDeviceKind? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        return allCases.first(where: { $0.wire == trimmed })
    }
}

/// Structured error returned by `HoyiNetworkDeviceBridge` control operations.
public struct McpControlError: Error, Equatable, Sendable {
    public let reason: String
    public let message: String

    public init(reason: String, message: String) {
        self.reason = reason
        self.message = message
    }
}

/// Raw unfiltered 12-gate device safety snapshot decoupled from `HoyiBluetooth`.
/// Maps 1:1 from `LiveRuntimeBridge.remoteSleepGateSnapshot()` in Live mode and from
/// `MockDeviceRuntime` in Mock mode — strictly NEVER reusing `#371` UI-silenced `unknownWriteKind`.
public struct McpRawDeviceSafetySnapshot: Equatable, Sendable {
    public let nowMonotonicMs: Int64
    public let serviceAvailable: Bool
    public let coffeeState: DeviceState
    public let downlinkUnresponsive: Bool
    public let observedFirmware: CoffeeFirmware?
    public let firmwareSupported: Bool
    public let sleepSupported: Bool
    public let hasIdleTelemetry: Bool
    public let lastIdleAtMs: Int64?
    public let idleTelemetryFresh: Bool
    public let lastCoffeeFrame: HoyiMessage?
    public let lastCoffeeAtMs: Int64?
    public let sleepStateRaw: Int?
    public let alarmBits: UInt16?
    public let blockingAlarm: Bool
    public let shotState: ExtractionState
    public let sequenceActive: Bool
    public let manualShotActive: Bool
    public let pendingIdleFreshStartActive: Bool
    public let extractionActive: Bool
    public let brewPreparationState: BrewPreparation.State
    public let sleepWriteInProgress: Bool
    public let anyControlWriteInFlight: Bool
    public let machineWriteRecoveryPending: Bool
    public let restoredMachineWriteOrphan: Bool
    public let shotRecoveryPending: Bool
    public let restoredShotRecoveryOrphan: Bool
    public let manualSafetyActive: Bool
    public let anyWriteTrackerUnknown: Bool
    public let hasRawUnconfirmedMachineWrite: Bool
    public let canAcceptRemoteSleep: Bool
    public let scaleState: DeviceState
    public let scaleTareState: StandaloneTare.State
    public let scaleTareInFlight: Bool
    public let scalePreflightActive: Bool
    public let sequenceScaleModeActive: Bool
    public let targetWeightActive: Bool
    public let autoReconnectPausedCoffee: Bool
    public let autoReconnectPausedScale: Bool
    public let sleepNowStateName: String

    public var hasAnyRawRecoveryRequired: Bool {
        hasRawUnconfirmedMachineWrite
            || machineWriteRecoveryPending
            || restoredMachineWriteOrphan
            || shotRecoveryPending
            || restoredShotRecoveryOrphan
            || manualSafetyActive
            || anyWriteTrackerUnknown
    }

    public init(
        nowMonotonicMs: Int64 = 0,
        serviceAvailable: Bool = false,
        coffeeState: DeviceState = .disconnected,
        downlinkUnresponsive: Bool = false,
        observedFirmware: CoffeeFirmware? = nil,
        firmwareSupported: Bool = false,
        sleepSupported: Bool = true,
        hasIdleTelemetry: Bool = false,
        lastIdleAtMs: Int64? = nil,
        idleTelemetryFresh: Bool = false,
        lastCoffeeFrame: HoyiMessage? = nil,
        lastCoffeeAtMs: Int64? = nil,
        sleepStateRaw: Int? = nil,
        alarmBits: UInt16? = nil,
        blockingAlarm: Bool = false,
        shotState: ExtractionState = .idle,
        sequenceActive: Bool = false,
        manualShotActive: Bool = false,
        pendingIdleFreshStartActive: Bool = false,
        extractionActive: Bool = false,
        brewPreparationState: BrewPreparation.State = .idle,
        sleepWriteInProgress: Bool = false,
        anyControlWriteInFlight: Bool = false,
        machineWriteRecoveryPending: Bool = false,
        restoredMachineWriteOrphan: Bool = false,
        shotRecoveryPending: Bool = false,
        restoredShotRecoveryOrphan: Bool = false,
        manualSafetyActive: Bool = false,
        anyWriteTrackerUnknown: Bool = false,
        hasRawUnconfirmedMachineWrite: Bool = false,
        canAcceptRemoteSleep: Bool? = nil,
        scaleState: DeviceState = .disconnected,
        scaleTareState: StandaloneTare.State = .idle,
        scaleTareInFlight: Bool = false,
        scalePreflightActive: Bool = false,
        sequenceScaleModeActive: Bool = false,
        targetWeightActive: Bool = false,
        autoReconnectPausedCoffee: Bool = false,
        autoReconnectPausedScale: Bool = false,
        sleepNowStateName: String = "IDLE"
    ) {
        self.nowMonotonicMs = nowMonotonicMs
        self.serviceAvailable = serviceAvailable
        self.coffeeState = coffeeState
        self.downlinkUnresponsive = downlinkUnresponsive
        self.observedFirmware = observedFirmware
        self.firmwareSupported = firmwareSupported
        self.sleepSupported = sleepSupported
        self.hasIdleTelemetry = hasIdleTelemetry
        self.lastIdleAtMs = lastIdleAtMs
        self.idleTelemetryFresh = idleTelemetryFresh
        self.lastCoffeeFrame = lastCoffeeFrame
        self.lastCoffeeAtMs = lastCoffeeAtMs
        self.sleepStateRaw = sleepStateRaw
        self.alarmBits = alarmBits
        self.blockingAlarm = blockingAlarm
        self.shotState = shotState
        self.sequenceActive = sequenceActive
        self.manualShotActive = manualShotActive
        self.pendingIdleFreshStartActive = pendingIdleFreshStartActive
        self.extractionActive = extractionActive
        self.brewPreparationState = brewPreparationState
        self.sleepWriteInProgress = sleepWriteInProgress
        self.anyControlWriteInFlight = anyControlWriteInFlight
        self.machineWriteRecoveryPending = machineWriteRecoveryPending
        self.restoredMachineWriteOrphan = restoredMachineWriteOrphan
        self.shotRecoveryPending = shotRecoveryPending
        self.restoredShotRecoveryOrphan = restoredShotRecoveryOrphan
        self.manualSafetyActive = manualSafetyActive
        self.anyWriteTrackerUnknown = anyWriteTrackerUnknown
        self.hasRawUnconfirmedMachineWrite = hasRawUnconfirmedMachineWrite
        self.scaleState = scaleState
        self.scaleTareState = scaleTareState
        self.scaleTareInFlight = scaleTareInFlight
        self.scalePreflightActive = scalePreflightActive
        self.sequenceScaleModeActive = sequenceScaleModeActive
        self.targetWeightActive = targetWeightActive
        self.autoReconnectPausedCoffee = autoReconnectPausedCoffee
        self.autoReconnectPausedScale = autoReconnectPausedScale
        self.sleepNowStateName = sleepNowStateName

        let computedRawUnconfirmed = hasRawUnconfirmedMachineWrite
            || machineWriteRecoveryPending
            || restoredMachineWriteOrphan
            || shotRecoveryPending
            || restoredShotRecoveryOrphan
            || manualSafetyActive
            || anyWriteTrackerUnknown
        let derivedCanAccept = serviceAvailable
            && coffeeState == .ready
            && !downlinkUnresponsive
            && firmwareSupported
            && sleepSupported
            && hasIdleTelemetry
            && idleTelemetryFresh
            && sleepStateRaw == 0
            && !blockingAlarm
            && !extractionActive
            && !DeviceConnectionGate.unsettled(shotState)
            && !sequenceActive
            && !pendingIdleFreshStartActive
            && !manualShotActive
            && !scalePreflightActive
            && brewPreparationState == .idle
            && !sleepWriteInProgress
            && !anyControlWriteInFlight
            && !computedRawUnconfirmed
        self.canAcceptRemoteSleep = canAcceptRemoteSleep ?? derivedCanAccept
    }

    /// Convenience builder for ready-idle snapshots (used by Mock bridge & unit tests).
    public static func awakeIdleReady(
        idle: IdleTelemetry?,
        nowMonotonicMs: Int64 = 10_000,
        lastIdleAtMs: Int64? = 9_800,
        serviceAvailable: Bool = true,
        coffeeState: DeviceState = .ready,
        downlinkUnresponsive: Bool = false,
        observedFirmware: CoffeeFirmware? = CoffeeFirmware(major: 1, minor: 1, patch: 6),
        firmwareSupported: Bool = true,
        sleepSupported: Bool = true,
        hasIdleTelemetry: Bool? = nil,
        idleTelemetryFresh: Bool? = nil,
        lastCoffeeFrame: HoyiMessage? = nil,
        lastCoffeeAtMs: Int64? = nil,
        shotState: ExtractionState = .idle,
        sequenceActive: Bool = false,
        manualShotActive: Bool = false,
        pendingIdleFreshStartActive: Bool = false,
        extractionActive: Bool = false,
        brewPreparationState: BrewPreparation.State = .idle,
        sleepWriteInProgress: Bool = false,
        anyControlWriteInFlight: Bool = false,
        machineWriteRecoveryPending: Bool = false,
        restoredMachineWriteOrphan: Bool = false,
        shotRecoveryPending: Bool = false,
        restoredShotRecoveryOrphan: Bool = false,
        manualSafetyActive: Bool = false,
        anyWriteTrackerUnknown: Bool = false,
        hasRawUnconfirmedMachineWrite: Bool = false,
        scaleState: DeviceState = .ready,
        scaleTareState: StandaloneTare.State = .idle,
        scaleTareInFlight: Bool = false,
        scalePreflightActive: Bool = false,
        sequenceScaleModeActive: Bool = false,
        targetWeightActive: Bool = false,
        autoReconnectPausedCoffee: Bool = false,
        autoReconnectPausedScale: Bool = false,
        sleepNowStateName: String = "IDLE"
    ) -> McpRawDeviceSafetySnapshot {
        let resolvedHasIdle = hasIdleTelemetry ?? (idle != nil)
        let resolvedIdleAt = resolvedHasIdle ? lastIdleAtMs : nil
        let resolvedFresh = idleTelemetryFresh
            ?? (resolvedHasIdle && TelemetryFreshness.isFresh(atMs: resolvedIdleAt, nowMs: nowMonotonicMs))
        let resolvedFrame = lastCoffeeFrame ?? idle.map(HoyiMessage.idle)
        let resolvedFrameAt = lastCoffeeAtMs ?? resolvedIdleAt
        let resolvedAlarmBits = idle?.alarmBits
        let resolvedBlocking = resolvedAlarmBits.map { !CoffeeAlarmPolicy.permitsNewControl($0) } ?? false

        return McpRawDeviceSafetySnapshot(
            nowMonotonicMs: nowMonotonicMs,
            serviceAvailable: serviceAvailable,
            coffeeState: coffeeState,
            downlinkUnresponsive: downlinkUnresponsive,
            observedFirmware: observedFirmware,
            firmwareSupported: firmwareSupported,
            sleepSupported: sleepSupported,
            hasIdleTelemetry: resolvedHasIdle,
            lastIdleAtMs: resolvedIdleAt,
            idleTelemetryFresh: resolvedFresh,
            lastCoffeeFrame: resolvedFrame,
            lastCoffeeAtMs: resolvedFrameAt,
            sleepStateRaw: idle?.sleepStateRaw,
            alarmBits: resolvedAlarmBits,
            blockingAlarm: resolvedBlocking,
            shotState: shotState,
            sequenceActive: sequenceActive,
            manualShotActive: manualShotActive,
            pendingIdleFreshStartActive: pendingIdleFreshStartActive,
            extractionActive: extractionActive,
            brewPreparationState: brewPreparationState,
            sleepWriteInProgress: sleepWriteInProgress,
            anyControlWriteInFlight: anyControlWriteInFlight,
            machineWriteRecoveryPending: machineWriteRecoveryPending,
            restoredMachineWriteOrphan: restoredMachineWriteOrphan,
            shotRecoveryPending: shotRecoveryPending,
            restoredShotRecoveryOrphan: restoredShotRecoveryOrphan,
            manualSafetyActive: manualSafetyActive,
            anyWriteTrackerUnknown: anyWriteTrackerUnknown,
            hasRawUnconfirmedMachineWrite: hasRawUnconfirmedMachineWrite,
            scaleState: scaleState,
            scaleTareState: scaleTareState,
            scaleTareInFlight: scaleTareInFlight,
            scalePreflightActive: scalePreflightActive,
            sequenceScaleModeActive: sequenceScaleModeActive,
            targetWeightActive: targetWeightActive,
            autoReconnectPausedCoffee: autoReconnectPausedCoffee,
            autoReconnectPausedScale: autoReconnectPausedScale,
            sleepNowStateName: sleepNowStateName
        )
    }
}

/// Raw live telemetry source snapshot used to render `openhoyi://telemetry/live` and enrich alarm fields.
public struct McpLiveTelemetrySourceSnapshot: Equatable, Sendable {
    public let coffeeState: DeviceState
    public let coffeeFrame: HoyiMessage?
    public let coffeeAtMs: Int64?
    public let alarmBits: UInt16?
    public let alarmAtMs: Int64?
    public let settings: CoffeeSettings?
    public let settingsAtMs: Int64?
    public let scaleState: DeviceState
    public let scaleObservation: ScaleObservation?
    public let autoReconnectPausedCoffee: Bool
    public let autoReconnectPausedScale: Bool
    public let nowMonotonicMs: Int64

    public init(
        coffeeState: DeviceState = .disconnected,
        coffeeFrame: HoyiMessage? = nil,
        coffeeAtMs: Int64? = nil,
        alarmBits: UInt16? = nil,
        alarmAtMs: Int64? = nil,
        settings: CoffeeSettings? = nil,
        settingsAtMs: Int64? = nil,
        scaleState: DeviceState = .disconnected,
        scaleObservation: ScaleObservation? = nil,
        autoReconnectPausedCoffee: Bool = false,
        autoReconnectPausedScale: Bool = false,
        nowMonotonicMs: Int64 = OpenMcpDeviceStateNormalizer.defaultMonotonicMs()
    ) {
        self.coffeeState = coffeeState
        self.coffeeFrame = coffeeFrame
        self.coffeeAtMs = coffeeAtMs
        self.alarmBits = alarmBits
        self.alarmAtMs = alarmAtMs
        self.settings = settings
        self.settingsAtMs = settingsAtMs
        self.scaleState = scaleState
        self.scaleObservation = scaleObservation
        self.autoReconnectPausedCoffee = autoReconnectPausedCoffee
        self.autoReconnectPausedScale = autoReconnectPausedScale
        self.nowMonotonicMs = nowMonotonicMs
    }

    public func asNormalizerInput() -> OpenMcpDeviceStateNormalizer.RawInput {
        OpenMcpDeviceStateNormalizer.RawInput(
            coffeeState: coffeeState,
            coffeeFrame: coffeeFrame,
            coffeeAtMs: coffeeAtMs,
            alarmBits: alarmBits,
            alarmAtMs: alarmAtMs,
            scaleState: scaleState,
            scaleObservation: scaleObservation,
            coffeeManualDisconnect: autoReconnectPausedCoffee,
            scaleManualDisconnect: autoReconnectPausedScale
        )
    }
}

/// Decoupled `Sendable` bridge connecting `HoyiNetwork` Open MCP to Live (`LiveRuntimeBridge`)
/// or Mock (`MockDeviceRuntime`) without any compile-time `HoyiBluetooth` dependency.
public protocol HoyiNetworkDeviceBridge: Sendable {
    func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot
    func readStatusAndContextSnapshot() async -> (
        status: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
        context: DomainReadOnlyQuery.MachineContextSnapshot
    )
    func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot?
    func disconnectCoffeeForMcp() async -> Result<Void, McpControlError>
    func disconnectScaleForMcp() async -> Result<Void, McpControlError>
    /// Invokes gated remote sleep (`LiveRuntimeBridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`
    /// or `MockDeviceRuntime.sleepNow()`). Returns the resulting `sleepNowState` string on success.
    func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError>
}

public extension HoyiNetworkDeviceBridge {
    func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot? { nil }
}

/// Safe fail-closed default bridge when no device service is attached.
public struct UnavailableHoyiNetworkDeviceBridge: HoyiNetworkDeviceBridge, Sendable {
    public init() {}

    public func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot {
        McpRawDeviceSafetySnapshot(serviceAvailable: false)
    }

    public func readStatusAndContextSnapshot() async -> (
        status: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
        context: DomainReadOnlyQuery.MachineContextSnapshot
    ) {
        (
            DomainReadOnlyQuery.MachineStatusSnapshot(
                connectionStatus: "disconnected",
                connectionState: "DISCONNECTED"
            ),
            DomainReadOnlyQuery.ScaleStatusSnapshot(
                connectionStatus: "disconnected",
                connectionState: "DISCONNECTED"
            ),
            DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: false,
                connectionStatus: "disconnected",
                connectionState: "DISCONNECTED"
            )
        )
    }

    public func disconnectCoffeeForMcp() async -> Result<Void, McpControlError> {
        .failure(McpControlError(reason: "service_unavailable", message: "Device service is not available."))
    }

    public func disconnectScaleForMcp() async -> Result<Void, McpControlError> {
        .failure(McpControlError(reason: "service_unavailable", message: "Device service is not available."))
    }

    public func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError> {
        .failure(McpControlError(reason: "service_unavailable", message: "Device service is not available."))
    }
}
