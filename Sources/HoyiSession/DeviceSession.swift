import Foundation
import HoyiProtocol

/// Connection-scoped settings validity window (180 seconds).
/// Owners clear settings and timestamps on disconnect/replacement; every write still needs post-write 0x83 readback.
public enum SettingsFreshness {
    public static let maxAgeMs: Int64 = 180_000

    public static func isFresh(receivedAtMs: Int64?, nowMs: Int64) -> Bool {
        guard let receivedAtMs, receivedAtMs >= 0, nowMs >= receivedAtMs else {
            return false
        }
        return (nowMs - receivedAtMs) <= maxAgeMs
    }
}

/// Brewing configuration observed during the current authenticated connection (not live telemetry).
/// Cleared on disconnect/replacement; never substitutes for fresh awake idle, alarms, or dispatch guards.
public enum BrewSettingsEvidence {
    public static func isAvailable(
        ready: Bool,
        hasSettings: Bool,
        receivedAtMs: Int64?,
        nowMs: Int64
    ) -> Bool {
        guard ready, hasSettings, let receivedAtMs, receivedAtMs >= 0, nowMs >= receivedAtMs else {
            return false
        }
        return true
    }
}

/// Monotonic sample-age qualification (default 1.5 seconds), separate from transaction timers.
public enum TelemetryFreshness {
    public static let defaultMaxAgeMs: Int64 = 1_500

    public static func isFresh(
        atMs: Int64?,
        nowMs: Int64,
        maxAgeMs: Int64 = defaultMaxAgeMs
    ) -> Bool {
        guard let atMs, atMs >= 0, nowMs >= atMs, maxAgeMs >= 0 else {
            return false
        }
        return (nowMs - atMs) <= maxAgeMs
    }
}

/// Double-readback freshness for weekly sleep schedules (`0x83 0x40` followed by `0x83 0x80`).
/// Enforces 180s age limit via `SettingsFreshness` and 10s maximum pair gap.
public enum SleepScheduleFreshness {
    public static let maxPairGapMs: Int64 = 10_000
    public static let secondPartWaitMs: Int64 = 3_000

    public static func hasFreshPair(
        first: SleepPart?,
        firstAtMs: Int64?,
        second: SleepPart?,
        secondAtMs: Int64?,
        nowMs: Int64
    ) -> Bool {
        guard let first, let second,
              first.firstDaySundayIndex == 0,
              first.enabledBits != nil,
              first.days.count == 4,
              second.firstDaySundayIndex == 4,
              second.days.count == 3,
              SettingsFreshness.isFresh(receivedAtMs: firstAtMs, nowMs: nowMs),
              SettingsFreshness.isFresh(receivedAtMs: secondAtMs, nowMs: nowMs),
              let firstAtMs, let secondAtMs,
              secondAtMs >= firstAtMs,
              (secondAtMs - firstAtMs) <= maxPairGapMs else {
            return false
        }
        return true
    }

    /// Factory-erased flash returns `0xFF` (`0x7F` after bit-7 mask) for unset weekly sleep slots.
    public static func isUnconfigured(first: SleepPart?, second: SleepPart?) -> Bool {
        guard let first, let second,
              first.firstDaySundayIndex == 0,
              first.enabledBits != nil,
              first.days.count == 4,
              second.firstDaySundayIndex == 4,
              second.days.count == 3,
              WeeklySleepSchedule.fromReadback(first: first, second: second) == nil else {
            return false
        }
        return (first.days + second.days).allSatisfy { day in
            (day.sleepHour == 0x7F || day.sleepHour == 0xFF)
                && day.sleepMinute == 0xFF
                && day.wakeHour == 0xFF
                && day.wakeMinute == 0xFF
        }
    }

    public static func isAwaitingSecondPart(
        first: SleepPart?,
        firstAtMs: Int64?,
        secondAtMs: Int64?,
        nowMs: Int64
    ) -> Bool {
        guard let first, first.firstDaySundayIndex == 0, secondAtMs == nil,
              let firstAtMs, firstAtMs >= 0, nowMs >= firstAtMs else {
            return false
        }
        return (nowMs - firstAtMs) <= secondPartWaitMs
    }

    public static func isFresh(
        first: SleepPart?,
        firstAtMs: Int64?,
        second: SleepPart?,
        secondAtMs: Int64?,
        nowMs: Int64
    ) -> Bool {
        hasFreshPair(first: first, firstAtMs: firstAtMs, second: second, secondAtMs: secondAtMs, nowMs: nowMs)
            && WeeklySleepSchedule.fromReadback(first: first, second: second) != nil
    }

    /// True when a fresh, ordered `0x83 0x40` + `0x83 0x80` pair represents valid live machine state,
    /// including a factory-blank `0xFF` unconfigured EEPROM (used for same-machine recovery auto-clear).
    public static func hasLiveReadbackPair(
        first: SleepPart?,
        firstAtMs: Int64?,
        second: SleepPart?,
        secondAtMs: Int64?,
        nowMs: Int64
    ) -> Bool {
        hasFreshPair(first: first, firstAtMs: firstAtMs, second: second, secondAtMs: secondAtMs, nowMs: nowMs)
            && (WeeklySleepSchedule.fromReadback(first: first, second: second) != nil
                || isUnconfigured(first: first, second: second))
    }
}

public enum BrewTemperaturePolicy {
    public static func correctedTemperature(rawHundredthsC: Int, compensationTenthsC: Int) -> Int {
        rawHundredthsC - compensationTenthsC * 10
    }

    public static func correctedTemperatureOrRaw(rawHundredthsC: Int, compensationTenthsC: Int?) -> Int {
        guard let compensationTenthsC else { return rawHundredthsC }
        return correctedTemperature(rawHundredthsC: rawHundredthsC, compensationTenthsC: compensationTenthsC)
    }

    public static func isAtTarget(correctedHundredthsC: Int, targetC: Int) -> Bool {
        let delta = Int64(correctedHundredthsC) - Int64(targetC) * 100
        return delta >= -100 && delta <= 100
    }
}

public enum CoffeeDownlinkRecoveryConstants {
    public static let startUnresponsiveThresholdMs: Int64 = 7_000
    public static let earlyManualStopProbeThresholdMs: Int64 = 3_000
    public static let probeTimeoutMs: Int64 = 3_000
    public static let tarePreflightIdleMaxAgeMs: Int64 = 3_000
    public static let recoverySyncTimeoutMs: Int64 = 5_000
}

public struct CoffeeStartContext: Equatable, Sendable {
    public let generation: UInt64
    public let address: String?
    public let parameters: StartParameters
    public let settingsFlags: Int
    public let firmwareInteger: Int
    public let brewTemperatureC: Int
    public let compensationTenthsC: Int
    public let capturedAtMs: Int64
    public let allowThermalLeadStart: Bool
    public let allowTareIdleJitter: Bool

    public init(
        generation: UInt64,
        address: String?,
        parameters: StartParameters,
        settingsFlags: Int,
        firmwareInteger: Int,
        brewTemperatureC: Int,
        compensationTenthsC: Int,
        capturedAtMs: Int64,
        allowThermalLeadStart: Bool = false,
        allowTareIdleJitter: Bool = false
    ) {
        self.generation = generation
        self.address = address
        self.parameters = parameters
        self.settingsFlags = settingsFlags
        self.firmwareInteger = firmwareInteger
        self.brewTemperatureC = brewTemperatureC
        self.compensationTenthsC = compensationTenthsC
        self.capturedAtMs = capturedAtMs
        self.allowThermalLeadStart = allowThermalLeadStart
        self.allowTareIdleJitter = allowTareIdleJitter
    }
}

private final class ScaleAdapterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var adapter: any ScaleProtocolAdapter

    init(_ adapter: any ScaleProtocolAdapter) {
        self.adapter = adapter
    }

    func get() -> any ScaleProtocolAdapter {
        lock.withLock { adapter }
    }

    func set(_ newAdapter: any ScaleProtocolAdapter) {
        lock.withLock { adapter = newAdapter }
    }
}

/// Global-actor-isolated BLE device session coordinating lifecycle, timeouts, authentication handoff,
/// freshness gates, firmware whitelist, sleep-schedule pairing, and scale stream decoding.
/// Sharing `@HoyiSessionActor` with `CoffeeSessionControl`, `ScaleSessionControl`, and
/// `ExtractionController` keeps admission checks, `beforeDispatch` dequeue guards, and handoff atomic.
@HoyiSessionActor
public final class DeviceSession {
    public static let protocolTimeoutReason = "protocol initialization timeout"
    public static let connectTimeoutMs: Int64 = 22_000
    public static let discoverTimeoutMs: Int64 = 10_000
    public static let coffeeSubscribeTimeoutMs: Int64 = 5_000
    public static let authTimeoutMs: Int64 = 10_000
    public static let authWriteTimeoutMs: Int64 = 5_000
    public static let syncTimeoutMs: Int64 = 10_000
    public static let extractionSyncUplinkGraceMs: Int64 = 1_500
    public static let extractionSyncMinFrames: Int = 2
    public static let requestMtuTimeoutMs: Int64 = 2_500

    private static let capturedStartFrames: Set<String> = [
        "02175B006C005A410000015E1600AA00000000DA",
        "02DF5C0046001426140000A0050190008C000059",
        "02DF5C00880014231200009605019000820000AC",
    ]

    private final class InitialAuthentication {
        let generation: UInt64
        let stageDeadline: Int64
        var dispatchDeadline: Int64?
        var settings: (CoffeeSettings, Int64)?

        init(generation: UInt64, stageDeadline: Int64) {
            self.generation = generation
            self.stageDeadline = stageDeadline
        }
    }

    private final class InitialSynchronization {
        let generation: UInt64
        let address: String
        let authentication: CoffeeAuthentication
        let startedAt: Int64
        let preserveUplinkOnTimeout: Bool
        var idleAt: Int64?
        var cancelled: Bool = false
        var used: Bool = false
        var inFlight: Bool = false
        var dispatchAt: Int64?
        var dispatchDeadline: Int64?
        var settings: (CoffeeSettings, Int64)?
        var observedUplinkTelemetry: Bool = false
        var lastTelemetry: (HoyiMessage, Int64)?
        var extractionObservedAt: Int64? = nil
        var extractionFrames: Int = 0

        init(
            generation: UInt64,
            address: String,
            authentication: CoffeeAuthentication,
            startedAt: Int64,
            preserveUplinkOnTimeout: Bool
        ) {
            self.generation = generation
            self.address = address
            self.authentication = authentication
            self.startedAt = startedAt
            self.preserveUplinkOnTimeout = preserveUplinkOnTimeout
        }
    }

    private final class ScaleTare {
        let callback: @HoyiSessionActor (GattOperationResult) -> Void
        var dispatched: Bool = false
        var written: GattOperationResult?
        var acknowledgement: Bool?
        var deadline: Int64 = Int64.max

        init(callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
            self.callback = callback
        }
    }

    private final class DownlinkProbe {
        let generation: UInt64
        let address: String
        let authentication: CoffeeAuthentication
        let timeoutMs: Int64
        var deadline: Int64
        let permitted: @HoyiSessionActor () -> Bool
        let done: @HoyiSessionActor (GattOperationResult) -> Void
        var dispatched: Bool = false
        var written: Bool = false
        var received: Bool = false
        var handoffAt: Int64?

        init(
            generation: UInt64,
            address: String,
            authentication: CoffeeAuthentication,
            timeoutMs: Int64,
            deadline: Int64,
            permitted: @escaping @HoyiSessionActor () -> Bool,
            done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
        ) {
            self.generation = generation
            self.address = address
            self.authentication = authentication
            self.timeoutMs = timeoutMs
            self.deadline = deadline
            self.permitted = permitted
            self.done = done
        }
    }

    private final class StaleSettingsRefresh {
        let generation: UInt64
        let address: String
        let authentication: CoffeeAuthentication
        let deadline: Int64
        let requireSleepSchedule: Bool
        let permitted: @HoyiSessionActor () -> Bool
        let done: @HoyiSessionActor (GattOperationResult) -> Void
        var dispatched: Bool = false
        var written: Bool = false
        var received: Bool = false
        var receivedFirstSleep: Bool = false
        var receivedSecondSleep: Bool = false
        var handoffAt: Int64?

        init(
            generation: UInt64,
            address: String,
            authentication: CoffeeAuthentication,
            deadline: Int64,
            requireSleepSchedule: Bool,
            permitted: @escaping @HoyiSessionActor () -> Bool,
            done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
        ) {
            self.generation = generation
            self.address = address
            self.authentication = authentication
            self.deadline = deadline
            self.requireSleepSchedule = requireSleepSchedule
            self.permitted = permitted
            self.done = done
        }
    }

    private final class BoilerReadback {
        let generation: UInt64
        let address: String
        let authentication: CoffeeAuthentication
        let startedAt: Int64
        let allowReconnect: Bool
        let intent: MachineSettingChange
        var automaticStarted: Bool = false
        var syncAttempts: Int = 0
        var deliveredAutomaticSyncs: Int = 0
        var syncDispatched: Bool = false
        var syncCutSequence: UInt64?
        var syncDispatchedAtMs: Int64?
        var syncEvidenceDeadline: Int64?
        var automaticCancelled: Bool = false
        var reconnectUsed: Bool = false
        var deadline: Int64 { startedAt + 6_000 }

        init(
            generation: UInt64,
            address: String,
            authentication: CoffeeAuthentication,
            startedAt: Int64,
            allowReconnect: Bool,
            intent: MachineSettingChange
        ) {
            self.generation = generation
            self.address = address
            self.authentication = authentication
            self.startedAt = startedAt
            self.allowReconnect = allowReconnect
            self.intent = intent
        }
    }

    private final class BoilerRefreshTask {
        let manual: Bool
        let deadline: Int64
        let due: [Int64]
        let beforeDispatch: @HoyiSessionActor () -> Bool
        let outcome: @HoyiSessionActor (Int, GattOperationResult) -> Void
        var next: Int = 0
        var inFlight: Bool = false
        var waitAfterIdle: UInt64?
        var lastDispatchAt: Int64?

        init(
            manual: Bool,
            deadline: Int64,
            due: [Int64],
            beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
            outcome: @escaping @HoyiSessionActor (Int, GattOperationResult) -> Void
        ) {
            self.manual = manual
            self.deadline = deadline
            self.due = due
            self.beforeDispatch = beforeDispatch
            self.outcome = outcome
        }
    }

    private final class BoilerRefreshDispatchState {
        var dispatched: Bool = false
        var attempt: Int = 0
    }

    private final class SleepScheduleReadback {
        let generation: UInt64
        let address: String
        let authentication: CoffeeAuthentication
        let startedAt: Int64
        var automaticStarted: Bool = false
        var automaticCancelled: Bool = false
        var deadline: Int64 { startedAt + 10_000 }

        init(
            generation: UInt64,
            address: String,
            authentication: CoffeeAuthentication,
            startedAt: Int64
        ) {
            self.generation = generation
            self.address = address
            self.authentication = authentication
            self.startedAt = startedAt
        }
    }

    private final class SleepScheduleRefreshTask {
        let manual: Bool
        let deadline: Int64
        let due: [Int64]
        let beforeDispatch: @HoyiSessionActor () -> Bool
        let outcome: @HoyiSessionActor (Int, GattOperationResult) -> Void
        var next: Int = 0
        var inFlight: Bool = false
        var waitAfterIdle: UInt64?
        var lastDispatchAt: Int64?

        init(
            manual: Bool,
            deadline: Int64,
            due: [Int64],
            beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
            outcome: @escaping @HoyiSessionActor (Int, GattOperationResult) -> Void
        ) {
            self.manual = manual
            self.deadline = deadline
            self.due = due
            self.beforeDispatch = beforeDispatch
            self.outcome = outcome
        }
    }

    private final class SleepScheduleRefreshDispatchState {
        var dispatched: Bool = false
        var attempt: Int = 0
    }

    private final class CupResetRefresh {
        let generation: UInt64
        let address: String
        let authentication: CoffeeAuthentication
        let deadline: Int64

        init(
            generation: UInt64,
            address: String,
            authentication: CoffeeAuthentication,
            deadline: Int64
        ) {
            self.generation = generation
            self.address = address
            self.authentication = authentication
            self.deadline = deadline
        }
    }

    private final class SleepWrite {
        let frames: [EncodedCommand]
        let generation: UInt64
        let expected: WeeklySleepSchedule
        let target: WeeklySleepSchedule
        let baselineAt: Int64
        let beforeDispatch: @HoyiSessionActor () -> Bool
        let callback: @HoyiSessionActor (GattOperationResult) -> Void
        var secondDue: Int64?

        init(
            frames: [EncodedCommand],
            generation: UInt64,
            expected: WeeklySleepSchedule,
            target: WeeklySleepSchedule,
            baselineAt: Int64,
            beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
            callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
        ) {
            self.frames = frames
            self.generation = generation
            self.expected = expected
            self.target = target
            self.baselineAt = baselineAt
            self.beforeDispatch = beforeDispatch
            self.callback = callback
        }
    }

    private enum PendingOp {
        case connect(expected: UInt64, address: String)
        case discover(expected: UInt64)
        case requestMtu(expected: UInt64)
        case subscribe(expected: UInt64, subscriptionOnly: Bool)
        case authenticate(attempt: InitialAuthentication)
        case initialSync(sync: InitialSynchronization)
        case scaleInit(expected: UInt64, commandCount: Int)
        case scaleStatusQuery(expected: UInt64)
        case scaleKeepalive(expected: UInt64, commands: [EncodedCommand], index: Int, intervalMs: Int64)
        case downlinkProbe(task: DownlinkProbe)
        case staleRefresh(task: StaleSettingsRefresh)
        case boilerRefresh(task: BoilerRefreshTask, readback: BoilerReadback, state: BoilerRefreshDispatchState)
        case sleepScheduleRefresh(task: SleepScheduleRefreshTask, readback: SleepScheduleReadback, state: SleepScheduleRefreshDispatchState)
        case cupResetRefresh(refresh: CupResetRefresh, userGuard: @HoyiSessionActor () -> Bool, callback: @HoyiSessionActor (GattOperationResult) -> Void)
        case scaleTare(pending: ScaleTare, expected: UInt64, userGuard: @HoyiSessionActor () -> Bool)
        case sleepFirst(write: SleepWrite)
        case sleepSecond(write: SleepWrite)
        case start(
            context: CoffeeStartContext,
            userGuard: @HoyiSessionActor () -> Bool,
            onEnqueued: @HoyiSessionActor (UInt64) -> Void,
            onHandoff: @HoyiSessionActor (UInt64) -> Void,
            callback: @HoyiSessionActor (GattOperationResult) -> Void
        )
        case hotSwitch(
            expectedGeneration: UInt64,
            expectedAddress: String,
            parameters: StartParameters,
            userGuard: @HoyiSessionActor () -> Bool,
            callback: @HoyiSessionActor (GattOperationResult) -> Void
        )
        case stop(expectedGeneration: UInt64, expectedAddress: String, userGuard: @HoyiSessionActor () -> Bool, callback: @HoyiSessionActor (GattOperationResult) -> Void)
        case setting(expected: UInt64, change: MachineSettingChange, expectedFirmware: CoffeeFirmware?, enablingPlan: [WeeklySleepDay]?, userGuard: @HoyiSessionActor () -> Bool, callback: @HoyiSessionActor (GattOperationResult) -> Void)
        case sleepNow(userGuard: @HoyiSessionActor () -> Bool, callback: @HoyiSessionActor (GattOperationResult) -> Void)
        case cupReset(expectedGeneration: UInt64, expectedAddress: String, expectedCount: Int, userGuard: @HoyiSessionActor () -> Bool, callback: @HoyiSessionActor (GattOperationResult) -> Void)
        case brewWait(targetC: Int, userGuard: @HoyiSessionActor () -> Bool, callback: @HoyiSessionActor (GattOperationResult) -> Void)
    }

    public nonisolated let role: DeviceRole
    public nonisolated let scaleAdapter: any ScaleProtocolAdapter

    private let clock: @Sendable () -> Int64
    private let wallClock: @Sendable () -> WallClockDateTime
    private let stateChanged: @HoyiSessionActor (DeviceState) -> Void
    private let coffeeFrame: @HoyiSessionActor (HoyiMessage, Int64) -> Void
    private let scaleObservationCallback: @HoyiSessionActor (ScaleObservation) -> Void
    private let diagnostic: @HoyiSessionActor (String) -> Void
    private let customPressureStartPermit: @Sendable (StartParameters) -> Bool
    private let customCurveStartPermit: @Sendable (StartParameters) -> Bool
    private let synchronizationRefreshPermit: @Sendable () -> Bool
    private let onMalformedCoffeeFrame: @HoyiSessionActor (Int64) -> Void
    private let trackCoffeeDelivery: Bool
    private let additionalStartFrames: Set<String>

    private let scaleAdapterBox: ScaleAdapterBox
    private let guardedDriver: GuardedGattDriver
    private var _queue: GattQueueCore?
    private var queue: GattQueueCore {
        if let _queue { return _queue }
        let created = GattQueueCore(driver: guardedDriver, clock: clock)
        if trackCoffeeDelivery && role == .coffee {
            created.enableCoffeeDelivery()
        }
        _queue = created
        return created
    }
    private var pendingOps: [UInt64: PendingOp] = [:]

    private var connectionRequest: UInt64 = 0
    private var stageDeadline: Int64 = 0
    private var withResponse: Bool = true
    private var notifyEndpoint: GattEndpoint
    private var writeEndpoint: GattEndpoint?

    public private(set) var state: DeviceState = .disconnected
    public private(set) var address: String?
    public private(set) var lastFailure: CoffeeSessionFailure?
    public private(set) var downlinkUnresponsive: Bool = false
    public private(set) var scaleNonGramUnit: String?
    public private(set) var coffeeAuthenticationHandoffAt: Int64?

    public private(set) var lastIdle: IdleTelemetry?
    public private(set) var lastIdleAtMs: Int64?
    public private(set) var idleSerial: UInt64 = 0
    public private(set) var lastSettings: CoffeeSettings?
    public private(set) var settingsObservedAtMs: Int64?
    public private(set) var settingsSerial: UInt64 = 0
    public private(set) var sleepFirst: SleepPart?
    public private(set) var sleepFirstAtMs: Int64?
    public private(set) var sleepFirstSerial: UInt64 = 0
    public private(set) var sleepSecond: SleepPart?
    public private(set) var sleepSecondAtMs: Int64?
    public private(set) var sleepSecondSerial: UInt64 = 0

    private var coffeeAuthentication: CoffeeAuthentication?
    private var initialAuthentication: InitialAuthentication?
    private var initialSynchronization: InitialSynchronization?
    private var pendingPreserveUplinkOnSyncTimeout: Bool = false
    private var lastTelemetryCapturedAt: Int64?
    private var lastScalePacketCapturedAt: Int64?
    private var lastReadbackAtMs: Int64?
    private var readbackSequence: UInt64 = 0
    private var stopAdmissionGeneration: UInt64?

    private var initNext: Int = 0
    private var initDue: Int64 = 0
    private var initBusy: Bool = false
    private var heartbeatDue: Int64?
    private var heartbeatBusy: Bool = false
    private var statusQueryDue: Int64?
    private var statusQuerySent: Bool = false
    private var lastScaleObservationAt: Int64?
    private var _scaleDecoder: (any ScaleStreamDecoder)?
    private var scaleDecoder: any ScaleStreamDecoder {
        get {
            if let _scaleDecoder { return _scaleDecoder }
            let created = scaleAdapter.makeStreamDecoder()
            _scaleDecoder = created
            return created
        }
        set {
            _scaleDecoder = newValue
        }
    }
    private var scaleTare: ScaleTare?
    private var downlinkProbe: DownlinkProbe?
    private var staleSettingsRefresh: StaleSettingsRefresh?
    private var boilerReadback: BoilerReadback?
    private var boilerRefreshTask: BoilerRefreshTask?
    private var sleepScheduleReadback: SleepScheduleReadback?
    private var sleepScheduleRefreshTask: SleepScheduleRefreshTask?
    private var cupResetRefresh: CupResetRefresh?
    private var sleepWrite: SleepWrite?

    public var generation: UInt64 { queue.generation }
    public var hasTransportCloseFailure: Bool { queue.transportCloseFailure != nil }
    public var coffeeDeliveries: [CoffeeDelivery] { queue.coffeeDeliveries() }
    public var scaleCapabilities: ScaleCapabilities { scaleAdapterBox.get().capabilities }
    public var observedFirmware: CoffeeFirmware? { lastSettings?.firmware }
    public var downlinkProbeBusy: Bool { downlinkProbe != nil }
    public var staleSettingsRefreshBusy: Bool { staleSettingsRefresh != nil }
    public var sleepWriteBusy: Bool { sleepWrite != nil }
    public var boilerSettingsRecoveryBusy: Bool {
        boilerRefreshTask.map { $0.manual && clock() < $0.deadline } ?? false
    }
    public var canRefreshUnknownBoilerSettings: Bool {
        boilerReadback.map {
            ownsBoilerReadback($0)
                && !boilerSettingsRecoveryBusy
                && canControlFromIdle()
                && sleepWrite == nil
        } ?? false
    }
    public var boilerReconciliationReady: Bool {
        boilerReadback.map { $0.allowReconnect && ownsBoilerReadback($0) && $0.syncDispatched } ?? false
    }
    /// Same-connection mismatch is a configured value ONLY after an actual post-write `0x01` sync
    /// produced a genuinely newer `0x83` frame (`readbackSequence > syncCutSequence` and captured after sync dispatch).
    public func qualifiesBoilerSyncedSettings(intent: MachineSettingChange?) -> Bool {
        guard let readback = boilerReadback,
              readback.allowReconnect,
              readback.intent == intent,
              ownsBoilerReadback(readback),
              readback.syncDispatched,
              let cutSeq = readback.syncCutSequence,
              readbackSequence > cutSeq,
              let dispatchedAt = readback.syncDispatchedAtMs,
              let observedAt = settingsObservedAtMs,
              observedAt >= dispatchedAt,
              let evidenceDeadline = readback.syncEvidenceDeadline,
              clock() < evidenceDeadline else {
            return false
        }
        return true
    }
    public var sleepScheduleRecoveryBusy: Bool {
        sleepScheduleRefreshTask.map { $0.manual && clock() < $0.deadline } ?? false
    }
    public var canRefreshUnknownSleepSchedule: Bool {
        sleepScheduleReadback.map {
            ownsSleepScheduleReadback($0)
                && !sleepScheduleRecoveryBusy
                && canControlFromIdle()
                && sleepWrite == nil
        } ?? false
    }
    public var canRefreshCupResetSettings: Bool {
        stopAdmissionGeneration != generation
            && !staleSettingsRefreshBusy
            && !downlinkProbeBusy
            && !queue.inFlight
            && cupResetRefresh.map(ownsCupResetRefresh) == true
    }
    public var canRefreshStaleSettings: Bool {
        role == .coffee
            && stopAdmissionGeneration != generation
            && staleSettingsRefresh == nil
            && downlinkProbe == nil
            && !queue.inFlight
            && coffeeAuthentication != nil
            && address != nil
            && writeEndpoint != nil
            && canControlFromIdle()
            && sleepWrite == nil
            && boilerRefreshTask == nil
            && sleepScheduleRefreshTask == nil
    }
    public var canProbeDownlink: Bool {
        role == .coffee
            && !downlinkUnresponsive
            && stopAdmissionGeneration != generation
            && downlinkProbe == nil
            && staleSettingsRefresh == nil
            && !queue.inFlight
            && coffeeAuthentication != nil
            && address != nil
            && writeEndpoint != nil
            && canControlFromIdle()
            && sleepWrite == nil
            && boilerRefreshTask == nil
            && sleepScheduleRefreshTask == nil
    }

    public func isStartPermitted(_ parameters: StartParameters) -> Bool {
        permittedStart(parameters) != nil
    }

    public nonisolated init(
        role: DeviceRole,
        driver: any GattTransportDriver,
        clock: @escaping @Sendable () -> Int64,
        wallClock: @escaping @Sendable () -> WallClockDateTime = {
            let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
            return WallClockDateTime(
                year: comps.year ?? 2026,
                month: comps.month ?? 1,
                day: comps.day ?? 1,
                hour: comps.hour ?? 0,
                minute: comps.minute ?? 0,
                second: comps.second ?? 0
            )
        },
        stateChanged: @escaping @HoyiSessionActor (DeviceState) -> Void = { _ in },
        coffeeFrame: @escaping @HoyiSessionActor (HoyiMessage, Int64) -> Void = { _, _ in },
        scaleObservation: @escaping @HoyiSessionActor (ScaleObservation) -> Void = { _ in },
        diagnostic: @escaping @HoyiSessionActor (String) -> Void = { _ in },
        legacyVerifiedStartFrames: Set<String> = [],
        scaleAdapter: any ScaleProtocolAdapter = BookooScaleProtocolAdapter,
        customPressureStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false },
        customCurveStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false },
        synchronizationRefreshPermit: @escaping @Sendable () -> Bool = { false },
        trackCoffeeDelivery: Bool = true,
        onMalformedCoffeeFrame: @escaping @HoyiSessionActor (Int64) -> Void = { _ in }
    ) throws {
        if role == .scale {
            try Self.validateScaleAdapter(scaleAdapter)
        }
        try Self.validateLegacyStartFrames(legacyVerifiedStartFrames)

        self.role = role
        self.scaleAdapter = scaleAdapter
        let box = ScaleAdapterBox(scaleAdapter)
        self.scaleAdapterBox = box
        self.guardedDriver = GuardedGattDriver(
            role: role,
            delegate: driver,
            scaleAdapterProvider: { box.get() }
        )
        self.clock = clock
        self.wallClock = wallClock
        self.stateChanged = stateChanged
        self.coffeeFrame = coffeeFrame
        self.scaleObservationCallback = scaleObservation
        self.diagnostic = diagnostic
        self.additionalStartFrames = legacyVerifiedStartFrames
        self.customPressureStartPermit = customPressureStartPermit
        self.customCurveStartPermit = customCurveStartPermit
        self.synchronizationRefreshPermit = synchronizationRefreshPermit
        self.trackCoffeeDelivery = trackCoffeeDelivery
        self.onMalformedCoffeeFrame = onMalformedCoffeeFrame

        if role == .coffee {
            self.notifyEndpoint = KnownGatt.coffeeNotify
            self.writeEndpoint = KnownGatt.coffeeWrite
        } else {
            guard let binding = scaleAdapter.binding else {
                throw SessionError.invalidArgument("Offline scale candidates cannot connect")
            }
            self.notifyEndpoint = GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID)
            self.writeEndpoint = binding.writeUUID.map {
                GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: $0)
            }
        }
    }

    public func latestWeeklySleepSchedule(nowMs: Int64? = nil) -> WeeklySleepSchedule? {
        let now = nowMs ?? clock()
        guard SleepScheduleFreshness.isFresh(
            first: sleepFirst,
            firstAtMs: sleepFirstAtMs,
            second: sleepSecond,
            secondAtMs: sleepSecondAtMs,
            nowMs: now
        ) else {
            return nil
        }
        return WeeklySleepSchedule.fromReadback(first: sleepFirst, second: sleepSecond)
    }

    public func connect(
        address: String,
        authentication: CoffeeAuthentication? = nil,
        preserveUplinkOnSyncTimeout: Bool = false
    ) throws {
        guard let identity = DeviceIdentity(parsing: address) else {
            throw SessionError.invalidArgument("Invalid device identity: \(address)")
        }
        if role == .coffee && authentication == nil {
            throw SessionError.invalidArgument("Coffee authentication required")
        }
        if role == .scale,
           self.address == identity.canonical,
           state != .disconnected && state != .failed && state != .unsupported {
            return
        }

        // Validate credentials before disturbing an active connection.
        let encodedAuth = try authentication?.encode()
        connectionRequest &+= 1
        let request = connectionRequest
        endConnection(terminal: .disconnected, reason: "user disconnect", sleepReason: "coffee disconnected")
        guard connectionRequest == request else { return }

        lastIdle = nil
        lastIdleAtMs = nil
        idleSerial = 0
        lastSettings = nil
        settingsObservedAtMs = nil
        settingsSerial = 0
        clearSleepReadback()
        lastFailure = nil
        scaleNonGramUnit = nil
        self.address = identity.canonical
        pendingPreserveUplinkOnSyncTimeout = role == .coffee && preserveUplinkOnSyncTimeout

        let expected: UInt64
        do {
            expected = try queue.open { token, result in
                deliverQueued(token: token, result: result)
            }
        } catch {
            fail("transport close uncertain")
            return
        }
        coffeeAuthentication = authentication
        scaleDecoder = scaleAdapter.makeStreamDecoder()
        guard initializationState(expected: expected, value: .connecting, timeoutMs: Self.connectTimeoutMs) else {
            return
        }
        _ = enqueueOp(
            .connect(address: identity.canonical),
            timeoutMs: Self.connectTimeoutMs,
            op: .connect(expected: expected, address: identity.canonical)
        )
        _ = encodedAuth
    }

    public func disconnect() {
        connectionRequest &+= 1
        endConnection(terminal: .disconnected, reason: "user disconnect", sleepReason: "coffee disconnected")
    }

    public func onComplete(generation: UInt64, token: UInt64, result: GattOperationResult) {
        queue.complete(
            generation: generation,
            token: token,
            result: result,
            handlers: makeHandlers(),
            onInvalidated: { reason in fail(reason) }
        )
    }

    public func onDisconnected(generation: UInt64, reason: String) {
        guard self.generation == generation && queue.active else { return }
        fail(reason)
    }

    public func onNotification(
        generation: UInt64,
        endpoint: GattEndpoint,
        bytes: [UInt8],
        capturedAtMs: Int64? = nil
    ) {
        guard self.generation == generation && queue.active && endpoint == notifyEndpoint else {
            return
        }
        let now = clock()
        let packetAt = capturedAtMs ?? now

        if role == .scale {
            guard state == .initializing || state == .synchronizing || state == .ready else { return }
            if state != .ready && now >= stageDeadline {
                fail(Self.protocolTimeoutReason)
                return
            }
            guard TelemetryFreshness.isFresh(atMs: packetAt, nowMs: now) else { return }
            if let lastScalePacketCapturedAt, packetAt < lastScalePacketCapturedAt { return }
            lastScalePacketCapturedAt = packetAt

            let batch = scaleDecoder.feed(bytes, receivedAtMs: packetAt)
            for event in batch.events {
                handleScaleEvent(expected: generation, event: event)
            }
            switch batch.latest {
            case .valid(let observation):
                guard ownsInitialization(generation) else { return }
                let expectedEvidence = scaleAdapterBox.get().evidence
                guard observation.evidence == expectedEvidence else {
                    diagnostic("scale evidence rejected")
                    return
                }
                scaleNonGramUnit = nil
                lastScaleObservationAt = now
                if state == .synchronizing {
                    setState(.ready)
                }
                guard ownsInitialization(generation), lastScalePacketCapturedAt == packetAt else { return }
                if state == .ready {
                    scaleObservationCallback(observation)
                }
            case .unknown:
                diagnostic("scale decode: Unknown")
            case .invalid(let reason, _):
                diagnostic("scale decode: Invalid (\(reason))")
            }
            return
        }

        let outcome = trackCoffeeDelivery
            ? HoyiCodec.decodeLiveResynchronized(bytes)
            : LiveDecodeOutcome(result: HoyiCodec.decode(bytes))
        if outcome.resynchronized {
            diagnostic("coffee frame boundary resynchronized")
        }
        switch outcome.result {
        case .valid(let frame):
            guard let handoff = coffeeAuthenticationHandoffAt, packetAt >= handoff else {
                return
            }
            let isTelemetry: Bool
            switch frame {
            case .idle, .extraction: isTelemetry = true
            case .settings, .sleepPart: isTelemetry = false
            }
            if isTelemetry {
                guard TelemetryFreshness.isFresh(atMs: packetAt, nowMs: now) else { return }
                if let lastTelemetryCapturedAt, packetAt < lastTelemetryCapturedAt { return }
            } else if !SettingsFreshness.isFresh(receivedAtMs: packetAt, nowMs: now) {
                return
            }

            if state == .initializing, case .settings(let settings) = frame {
                if let attempt = initialAuthentication,
                   attempt.generation == generation,
                   let dispatchDeadline = attempt.dispatchDeadline {
                    if now >= attempt.stageDeadline || now >= dispatchDeadline {
                        fail(Self.protocolTimeoutReason)
                    } else if attempt.settings.map({ packetAt >= $0.1 }) ?? true {
                        attempt.settings = (settings, packetAt)
                    }
                }
                return
            }

            if state == .synchronizing && now >= stageDeadline {
                fail(Self.protocolTimeoutReason)
                return
            }
            if state == .synchronizing, case .settings(let settings) = frame,
               let sync = initialSynchronization, sync.inFlight {
                guard let dispatchedAt = sync.dispatchAt else { return }
                if packetAt >= dispatchedAt && (sync.settings.map({ packetAt >= $0.1 }) ?? true) {
                    sync.settings = (settings, packetAt)
                }
                return
            }

            guard state == .synchronizing || state == .ready else { return }
            if isTelemetry {
                lastTelemetryCapturedAt = packetAt
            } else if state == .ready {
                if case .settings = frame, let lastAt = settingsObservedAtMs, packetAt < lastAt {
                    return
                }
                if let lastReadbackAtMs, packetAt < lastReadbackAtMs {
                    return
                }
                lastReadbackAtMs = packetAt
                readbackSequence &+= 1
            }
            processCoffeeFrame(expected: generation, frame: frame, nowMs: packetAt)

        case .unknown:
            diagnostic("coffee decode: Unknown")
            if state == .ready { onMalformedCoffeeFrame(packetAt) }
        case .invalid(let reason, _):
            diagnostic("coffee decode: Invalid (\(reason))")
            if state == .ready { onMalformedCoffeeFrame(packetAt) }
        }
    }

    public func tick() {
        queue.tick(handlers: makeHandlers(), onInvalidated: { reason in fail(reason) })
        settleDownlinkProbe()
        settleStaleSettingsRefresh()
        guard queue.active else { return }

        if let tare = scaleTare, clock() >= tare.deadline {
            finishScaleTare(tare, result: .unknown(reason: "scale tare acknowledgement timeout"))
        }

        if let write = sleepWrite, let secondDue = write.secondDue,
           clock() >= secondDue, write.generation == generation {
            write.secondDue = nil
            enqueueCoffeeWrite(
                write.frames[1],
                urgent: false,
                kind: .scheduleSecond,
                op: .sleepSecond(write: write),
                immediateFail: { _ in
                    finishSleepWrite(write, result: .unknown(reason: "weekly sleep schedule may be partially applied"))
                }
            )
        }

        if role == .coffee, state == .synchronizing,
           let sync = initialSynchronization,
           let firstAt = sync.extractionObservedAt,
           sync.extractionFrames >= Self.extractionSyncMinFrames,
           clock() >= firstAt + Self.extractionSyncUplinkGraceMs {
            preserveUplinkReady(sync)
            return
        }

        if (state == .initializing || state == .synchronizing) && clock() >= stageDeadline {
            if role == .coffee, state == .synchronizing,
               let sync = initialSynchronization,
               sync.preserveUplinkOnTimeout,
               sync.observedUplinkTelemetry {
                preserveUplinkReady(sync)
                return
            }
            fail(Self.protocolTimeoutReason)
            return
        }

        if role == .scale && state == .initializing && !initBusy && clock() >= initDue {
            let commands = scaleAdapterBox.get().initializationCommands
            guard initNext < commands.count, let writeEndpoint else { return }
            let cmd = commands[initNext]
            initBusy = true
            let expected = generation
            _ = enqueueOp(
                .write(endpoint: writeEndpoint, frame: cmd.frame, withResponse: withResponse),
                timeoutMs: 5_000,
                op: .scaleInit(expected: expected, commandCount: commands.count)
            )
        }

        tickInitialSynchronization()
        tickBoilerSettingsRefresh()
        tickSleepScheduleRefresh()
        tickScaleStatusQuery()
        tickScaleHeartbeat()
    }

    public func captureStartContext(
        parameters: StartParameters,
        allowThermalLeadStart: Bool = false,
        allowTareIdleJitter: Bool = false
    ) -> CoffeeStartContext? {
        guard canStartExtraction(
            parameters: parameters,
            allowThermalLeadStart: allowThermalLeadStart,
            idleMaxAgeMs: TelemetryFreshness.defaultMaxAgeMs
        ),
              sleepWrite == nil,
              permittedStart(parameters) != nil,
              let settings = lastSettings else {
            return nil
        }
        return CoffeeStartContext(
            generation: generation,
            address: address,
            parameters: parameters,
            settingsFlags: settings.flags & 0x26,
            firmwareInteger: settings.firmwareInteger,
            brewTemperatureC: settings.brewTemperatureC,
            compensationTenthsC: settings.brewCompensationTenthsC,
            capturedAtMs: clock(),
            allowThermalLeadStart: allowThermalLeadStart,
            allowTareIdleJitter: allowTareIdleJitter
        )
    }

    public func startConditionsValid(parameters: StartParameters, context: CoffeeStartContext) -> Bool {
        guard let settings = lastSettings else { return false }
        let now = clock()
        let idleMaxAgeMs = context.allowTareIdleJitter
            ? CoffeeDownlinkRecoveryConstants.tarePreflightIdleMaxAgeMs
            : TelemetryFreshness.defaultMaxAgeMs
        return context.generation == generation
            && context.address == address
            && context.parameters == parameters
            && context.capturedAtMs <= now
            && (now - context.capturedAtMs) < 5_000
            && (settings.flags & 0x26) == context.settingsFlags
            && settings.firmwareInteger == context.firmwareInteger
            && settings.brewTemperatureC == context.brewTemperatureC
            && settings.brewCompensationTenthsC == context.compensationTenthsC
            && permittedStart(parameters) != nil
            && canStartExtraction(
                parameters: parameters,
                allowThermalLeadStart: context.allowThermalLeadStart,
                idleMaxAgeMs: idleMaxAgeMs
            )
    }

    public func startExtraction(
        parameters: StartParameters,
        context: CoffeeStartContext,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        onEnqueued: @escaping @HoyiSessionActor (UInt64) -> Void = { _ in },
        onHandoff: @escaping @HoyiSessionActor (UInt64) -> Void = { _ in },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        if sleepWrite != nil {
            callback(.failed(reason: "weekly sleep write active"))
            return
        }
        guard startConditionsValid(parameters: parameters, context: context) else {
            callback(.failed(reason: "original start context no longer valid"))
            return
        }
        guard let command = permittedStart(parameters) else {
            callback(.failed(reason: "curve outside validated profile set"))
            return
        }
        guard yieldSettingsReadbackForStart() else {
            callback(.failed(reason: "settings sync write still pending"))
            return
        }
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: .start,
            op: .start(
                context: context,
                userGuard: beforeDispatch,
                onEnqueued: onEnqueued,
                onHandoff: onHandoff,
                callback: callback
            ),
            immediateFail: callback
        )
    }

    private func sameActiveHotSwitchSession(
        expectedAddress: String?,
        expectedGeneration: UInt64
    ) -> Bool {
        guard role == .coffee,
              state == .ready,
              !downlinkUnresponsive,
              generation == expectedGeneration,
              let expectedAddress,
              !expectedAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sameAddress(address, expectedAddress),
              sleepWrite == nil,
              stopAdmissionGeneration != generation else {
            return false
        }
        if let alarmBits = lastIdle?.alarmBits, !CoffeeAlarmPolicy.permitsNewControl(alarmBits) {
            return false
        }
        return true
    }

    /// Dispatches a mid-extraction 20-byte `0x02` hot-switch frame without requiring a fresh `0x40`
    /// idle frame. Enforces active session generation/address ownership, `0xBFFF` blocking alarm gate,
    /// `HotSwitchFramePolicy`, `CustomCurveFirmwarePolicy`, and `permittedStart`. Never retries `.unknown`.
    public func hotSwitchExtraction(
        parameters: StartParameters,
        expectedAddress: String?,
        expectedGeneration: UInt64,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard sameActiveHotSwitchSession(
            expectedAddress: expectedAddress,
            expectedGeneration: expectedGeneration
        ) else {
            callback(.failed(reason: "hot-switch requires the active ready coffee session"))
            return
        }
        guard HotSwitchFramePolicy.permits(parameters) else {
            callback(.failed(reason: "hot-switch frame outside narrow policy"))
            return
        }
        guard CustomCurveFirmwarePolicy.permits(parameters, firmware: observedFirmware) else {
            callback(.failed(reason: "hot-switch parameters not permitted for firmware"))
            return
        }
        guard let command = permittedStart(parameters) else {
            callback(.failed(reason: "hot-switch parameters outside validated profile set"))
            return
        }
        guard let targetAddr = expectedAddress else {
            callback(.failed(reason: "hot-switch requires expected address"))
            return
        }
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: .hotSwitch,
            op: .hotSwitch(
                expectedGeneration: expectedGeneration,
                expectedAddress: targetAddr,
                parameters: parameters,
                userGuard: beforeDispatch,
                callback: callback
            ),
            immediateFail: callback
        )
    }

    public func stopExtraction(
        slot: Int,
        expectedAddress: String? = nil,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard let command = try? CoffeeCommands.stop(slot: slot) else {
            callback(.failed(reason: "unsupported stop slot"))
            return
        }
        let targetAddr = expectedAddress ?? address
        let stopGeneration = generation
        func sameTarget() -> Bool {
            guard role == .coffee, state == .ready, generation == stopGeneration,
                  let targetAddr, let current = address else {
                return false
            }
            if let t = DeviceIdentity(parsing: targetAddr), let c = DeviceIdentity(parsing: current) {
                return t == c
            }
            return current.caseInsensitiveCompare(targetAddr) == .orderedSame
        }
        guard sameTarget(), let targetAddr else {
            callback(.failed(reason: "stop requires the expected ready coffee device"))
            return
        }
        guard beforeDispatch() else {
            callback(.rejectedBeforeDispatch(reason: "stop guard rejected"))
            return
        }
        guard stopAdmissionGeneration != stopGeneration else {
            callback(.cancelled(reason: "stop admission already active"))
            return
        }

        let previousBarrier = stopAdmissionGeneration
        stopAdmissionGeneration = stopGeneration
        defer { stopAdmissionGeneration = previousBarrier }

        cancelSleepWrite(reason: "stop requested during weekly sleep write")
        guard sameTarget() else {
            callback(.failed(reason: "stop connection changed during sleep cancellation"))
            return
        }
        guard beforeDispatch() else {
            callback(.rejectedBeforeDispatch(reason: "stop guard rejected during sleep cancellation"))
            return
        }
        queue.cancelPending(where: { if case .write = $0 { return true }; return false }) { token, result in
            deliverQueued(token: token, result: result)
        }
        guard sameTarget() else {
            callback(.failed(reason: "stop connection changed during queue cancellation"))
            return
        }
        guard beforeDispatch() else {
            callback(.rejectedBeforeDispatch(reason: "stop guard rejected during queue cancellation"))
            return
        }
        enqueueCoffeeWrite(
            command,
            urgent: true,
            kind: .stop,
            op: .stop(expectedGeneration: stopGeneration, expectedAddress: targetAddr, userGuard: beforeDispatch, callback: callback),
            immediateFail: callback
        )
    }

    public func writeSetting(
        _ change: MachineSettingChange,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        boilerReadback = nil
        boilerRefreshTask = nil
        if sleepWrite != nil {
            callback(.failed(reason: "weekly sleep write active"))
            return
        }
        guard canWriteSetting(change), let command = try? CoffeeCommands.setting(change) else {
            callback(.failed(reason: "fresh settings with unchanged companion value required"))
            return
        }
        let enablingPlan: [WeeklySleepDay]?
        if case .sleepScheduleEnabled(true) = change {
            enablingPlan = WeeklySleepSchedule.fromReadback(first: sleepFirst, second: sleepSecond)?.days
        } else {
            enablingPlan = nil
        }
        let kind: CoffeeDeliveryKind
        switch change {
        case .brewHeating, .steamHeating: kind = .boiler
        default: kind = .setting
        }
        let expected = generation
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: kind,
            op: .setting(expected: expected, change: change, expectedFirmware: observedFirmware, enablingPlan: enablingPlan, userGuard: beforeDispatch, callback: callback),
            immediateFail: callback
        )
    }

    private func ownsBoilerReadback(_ readback: BoilerReadback) -> Bool {
        boilerReadback === readback
            && ownsInitialization(readback.generation)
            && address == readback.address
            && coffeeAuthentication === readback.authentication
            && state == .ready
    }

    /// Bounded authenticated `0x01` time-sync requests after a successful setting write —
    /// NEVER a control replay or pure read. GATT write success never proves machine application;
    /// the host still owns the original 6-second readback watchdog.
    public func refreshBoilerSettings(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        singleBoiler: Bool = false,
        outcome: @escaping @HoyiSessionActor (Int, GattOperationResult) -> Void = { _, _ in }
    ) {
        guard let readback = boilerReadback,
              ownsBoilerReadback(readback),
              !readback.automaticStarted,
              clock() < readback.deadline else {
            outcome(0, .failed(reason: "no eligible boiler settings refresh"))
            return
        }
        readback.automaticStarted = true
        let one = singleBoiler && readback.allowReconnect
        let due: [Int64] = one
            ? [readback.startedAt + 350]
            : [readback.startedAt + 250, readback.startedAt + 1_250]
        boilerRefreshTask = BoilerRefreshTask(
            manual: false,
            deadline: readback.deadline,
            due: due,
            beforeDispatch: beforeDispatch,
            outcome: outcome
        )
    }

    /// Explicit user recovery: one bounded `0x01` time-sync attempt without requiring fresh settings.
    /// Never replays a setting control write.
    public func refreshUnknownBoilerSettings(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        outcome: @escaping @HoyiSessionActor (Int, GattOperationResult) -> Void = { _, _ in }
    ) {
        guard canRefreshUnknownBoilerSettings, beforeDispatch() else {
            outcome(0, .failed(reason: "no eligible boiler settings recovery"))
            return
        }
        let now = clock()
        boilerRefreshTask = BoilerRefreshTask(
            manual: true,
            deadline: now + 6_000,
            due: [now + 250],
            beforeDispatch: beforeDispatch,
            outcome: outcome
        )
    }

    /// Clears settled post-write readback state once the host confirms or reconciles the setting.
    public func clearBoilerSettingsReadback() {
        boilerRefreshTask = nil
        boilerReadback = nil
    }

    private func tickBoilerSettingsRefresh() {
        guard let task = boilerRefreshTask else { return }
        guard let readback = boilerReadback else {
            boilerRefreshTask = nil
            return
        }
        if !ownsBoilerReadback(readback) || !task.beforeDispatch() || (!task.manual && readback.automaticCancelled) {
            if !task.manual {
                readback.automaticCancelled = true
            }
            boilerRefreshTask = nil
            return
        }
        let now = clock()
        if now >= task.deadline {
            boilerRefreshTask = nil
            task.outcome(0, .unknown(reason: "boiler settings refresh deadline"))
            return
        }
        if task.inFlight || task.next >= task.due.count {
            return
        }
        let minDue = max(task.due[task.next], task.lastDispatchAt.map { $0 + 250 } ?? 0)
        if now < minDue {
            return
        }
        if let waitAfter = task.waitAfterIdle, idleSerial <= waitAfter {
            return
        }
        // Missing/stale idle waits for a genuinely newer report without busy-looping or extra attempts.
        // An accepted setting write already passed freshness admission; do not abort its readback
        // if the pre-write 0x83 baseline crosses 180s during the short post-write grace window.
        if !canControlFromIdle() || sleepWrite != nil {
            task.waitAfterIdle = idleSerial
            return
        }
        guard let command = try? readback.authentication.encode(at: wallClock()) else {
            boilerRefreshTask = nil
            task.outcome(0, .failed(reason: "authentication encoding failed"))
            return
        }
        task.waitAfterIdle = nil
        task.inFlight = true
        let dispatchState = BoilerRefreshDispatchState()
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: .settingsRefresh,
            op: .boilerRefresh(task: task, readback: readback, state: dispatchState),
            immediateFail: { [weak self] result in
                task.inFlight = false
                task.outcome(dispatchState.attempt, result)
                if let self, self.boilerRefreshTask === task, !dispatchState.dispatched {
                    task.waitAfterIdle = self.idleSerial
                }
            }
        )
    }

    public func writeSleepSchedule(
        _ schedule: WeeklySleepSchedule,
        expected: WeeklySleepSchedule,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard sleepWrite == nil, canBeginSleepWrite(expected: expected),
              let firstAt = sleepFirstAtMs, let secondAt = sleepSecondAtMs else {
            callback(.failed(reason: "fresh unchanged full sleep readback and awake idle required"))
            return
        }
        sleepScheduleReadback = nil
        sleepScheduleRefreshTask = nil
        let write = SleepWrite(
            frames: CoffeeCommands.sleepSchedule(schedule),
            generation: generation,
            expected: expected,
            target: schedule,
            baselineAt: min(firstAt, secondAt),
            beforeDispatch: beforeDispatch,
            callback: callback
        )
        sleepWrite = write
        enqueueCoffeeWrite(
            write.frames[0],
            urgent: false,
            kind: .scheduleFirst,
            op: .sleepFirst(write: write),
            immediateFail: { result in finishSleepWrite(write, result: result) }
        )
    }

    private func ownsSleepScheduleReadback(_ readback: SleepScheduleReadback) -> Bool {
        sleepScheduleReadback === readback
            && ownsInitialization(readback.generation)
            && address == readback.address
            && coffeeAuthentication === readback.authentication
            && state == .ready
    }

    /// Bounded authenticated `0x01` sync after both `0x09` packets succeed so firmware emits `0x83 0x40/0x80`.
    /// Never replays `0x09`; starts at `+700ms` (after 350ms EEPROM write) and spaces attempt 2 at `+4200ms` (+3500ms).
    public func refreshSleepScheduleReadback(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        outcome: @escaping @HoyiSessionActor (Int, GattOperationResult) -> Void = { _, _ in }
    ) {
        guard let readback = sleepScheduleReadback,
              ownsSleepScheduleReadback(readback),
              !readback.automaticStarted,
              clock() < readback.deadline else {
            outcome(0, .failed(reason: "no eligible weekly sleep readback refresh"))
            return
        }
        readback.automaticStarted = true
        sleepScheduleRefreshTask = SleepScheduleRefreshTask(
            manual: false,
            deadline: readback.deadline,
            due: [readback.startedAt + 700, readback.startedAt + 4_200],
            beforeDispatch: beforeDispatch,
            outcome: outcome
        )
    }

    /// Explicit user recovery: one bounded `0x01` sync to check machine sleep schedule after UNKNOWN; never replays `0x09`.
    public func refreshUnknownSleepSchedule(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        outcome: @escaping @HoyiSessionActor (Int, GattOperationResult) -> Void = { _, _ in }
    ) {
        guard canRefreshUnknownSleepSchedule, beforeDispatch() else {
            outcome(0, .failed(reason: "no eligible weekly sleep readback recovery"))
            return
        }
        let now = clock()
        sleepScheduleRefreshTask = SleepScheduleRefreshTask(
            manual: true,
            deadline: now + 10_000,
            due: [now + 250],
            beforeDispatch: beforeDispatch,
            outcome: outcome
        )
    }

    public func clearSleepScheduleReadback() {
        sleepScheduleRefreshTask = nil
        sleepScheduleReadback = nil
    }

    private func tickSleepScheduleRefresh() {
        guard let task = sleepScheduleRefreshTask else { return }
        guard let readback = sleepScheduleReadback else {
            sleepScheduleRefreshTask = nil
            return
        }
        if !ownsSleepScheduleReadback(readback) || !task.beforeDispatch() || (!task.manual && readback.automaticCancelled) {
            if !task.manual {
                readback.automaticCancelled = true
            }
            sleepScheduleRefreshTask = nil
            return
        }
        let now = clock()
        if now >= task.deadline {
            sleepScheduleRefreshTask = nil
            task.outcome(0, .unknown(reason: "weekly sleep readback refresh deadline"))
            return
        }
        if task.inFlight || task.next >= task.due.count {
            return
        }
        let minDue = max(task.due[task.next], task.lastDispatchAt.map { $0 + 3_500 } ?? 0)
        if now < minDue {
            return
        }
        if let waitAfter = task.waitAfterIdle, idleSerial <= waitAfter {
            return
        }
        if !canControlFromIdle() || sleepWrite != nil {
            task.waitAfterIdle = idleSerial
            return
        }
        guard let command = try? readback.authentication.encode(at: wallClock()) else {
            sleepScheduleRefreshTask = nil
            task.outcome(0, .failed(reason: "authentication encoding failed"))
            return
        }
        task.waitAfterIdle = nil
        task.inFlight = true
        let dispatchState = SleepScheduleRefreshDispatchState()
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: .settingsRefresh,
            op: .sleepScheduleRefresh(task: task, readback: readback, state: dispatchState),
            immediateFail: { [weak self] result in
                task.inFlight = false
                task.outcome(dispatchState.attempt, result)
                if let self, self.sleepScheduleRefreshTask === task, !dispatchState.dispatched {
                    task.waitAfterIdle = self.idleSerial
                }
            }
        )
    }

    public func enterSleep(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        if sleepWrite != nil {
            callback(.failed(reason: "weekly sleep write active"))
            return
        }
        guard canControlFromIdle() else {
            callback(.failed(reason: "fresh awake idle telemetry without blocking alarms required"))
            return
        }
        enqueueCoffeeWrite(
            CoffeeCommands.sleepNow(),
            urgent: false,
            kind: .sleep,
            op: .sleepNow(userGuard: beforeDispatch, callback: callback),
            immediateFail: callback
        )
    }

    public func resetCupCount(
        expectedCount: Int,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        cupResetRefresh = nil
        if sleepWrite != nil {
            callback(.failed(reason: "weekly sleep write active"))
            return
        }
        guard canResetCupCount(expectedCount: expectedCount), let currentAddress = address else {
            callback(.failed(reason: "fresh matching settings and idle cup count required"))
            return
        }
        let expectedGen = generation
        enqueueCoffeeWrite(
            CoffeeCommands.cupReset(),
            urgent: false,
            kind: .cupReset,
            op: .cupReset(expectedGeneration: expectedGen, expectedAddress: currentAddress, expectedCount: expectedCount, userGuard: beforeDispatch, callback: callback),
            immediateFail: callback
        )
    }

    private func ownsCupResetRefresh(_ refresh: CupResetRefresh) -> Bool {
        generation == refresh.generation
            && address == refresh.address
            && coffeeAuthentication === refresh.authentication
            && state == .ready
            && clock() < refresh.deadline
            && canControlFromIdle()
            && sleepWrite == nil
            && boilerRefreshTask == nil
            && sleepScheduleRefreshTask == nil
    }

    /// One bounded authenticated `0x01` time sync after successful `0x0A` transport so firmware emits `0x83`
    /// with updated `cupCount == 0` alongside `0x40` idle telemetry. Never replays `0x0A`.
    public func refreshCupResetSettings(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard let refresh = cupResetRefresh,
              stopAdmissionGeneration != generation,
              !staleSettingsRefreshBusy,
              !downlinkProbeBusy,
              ownsCupResetRefresh(refresh) else {
            cupResetRefresh = nil
            done(.failed(reason: "no eligible cup reset settings refresh"))
            return
        }
        if queue.inFlight {
            done(.failed(reason: "cup reset settings refresh deferred while queue busy"))
            return
        }
        guard let command = try? refresh.authentication.encode(at: wallClock()) else {
            cupResetRefresh = nil
            done(.failed(reason: "authentication encoding failed"))
            return
        }
        cupResetRefresh = nil
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: .settingsRefresh,
            op: .cupResetRefresh(refresh: refresh, userGuard: beforeDispatch, callback: done),
            immediateFail: done
        )
    }

    public func clearCupResetRefresh() {
        cupResetRefresh = nil
    }

    public func setBrewWait(
        celsius: Int,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        if sleepWrite != nil {
            callback(.failed(reason: "weekly sleep write active"))
            return
        }
        guard let command = try? CoffeeCommands.brewWait(celsius: celsius) else {
            callback(.failed(reason: "invalid brewWait target temperature"))
            return
        }
        if celsius == 0 {
            guard canCancelBrewWait() else {
                callback(.failed(reason: "fresh awake idle telemetry required for preheat cancel"))
                return
            }
        } else if !canStartPreheat() {
            callback(.failed(reason: "fresh awake idle and studio settings required for preheat"))
            return
        }
        enqueueCoffeeWrite(
            command,
            urgent: false,
            kind: celsius == 0 ? .preheatCancel : .preheat,
            op: .brewWait(targetC: celsius, userGuard: beforeDispatch, callback: callback),
            immediateFail: callback
        )
    }

    public func yieldSettingsReadbackForStart() -> Bool {
        if queue.settingsRefreshInFlight
            || staleSettingsRefresh.map({ !trackCoffeeDelivery || !$0.written }) == true
            || downlinkProbe.map({ !$0.written }) == true {
            return false
        }
        if let probe = downlinkProbe {
            finishDownlinkProbe(probe, result: .cancelled(reason: "superseded by explicit extraction"))
        }
        if let refresh = staleSettingsRefresh {
            finishStaleSettingsRefresh(refresh, result: .cancelled(reason: "superseded by explicit extraction"))
        }
        return staleSettingsRefresh == nil && downlinkProbe == nil
    }

    public func probeDownlinkReadOnly(
        timeoutMs: Int64 = CoffeeDownlinkRecoveryConstants.probeTimeoutMs,
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard canProbeDownlink,
              let authentication = coffeeAuthentication,
              let target = address,
              let writeEndpoint,
              beforeDispatch(),
              let encoded = try? authentication.encode(at: wallClock()) else {
            done(.failed(reason: "downlink probe not eligible"))
            return
        }
        let task = DownlinkProbe(
            generation: generation,
            address: target,
            authentication: authentication,
            timeoutMs: timeoutMs,
            deadline: clock() + timeoutMs,
            permitted: beforeDispatch,
            done: done
        )
        downlinkProbe = task
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: encoded.frame, withResponse: withResponse),
            timeoutMs: timeoutMs,
            coffeeKind: .settingsRefresh,
            op: .downlinkProbe(task: task)
        )
    }

    public func cancelDownlinkProbe(reason: String = "probe cancelled") {
        if let probe = downlinkProbe {
            finishDownlinkProbe(probe, result: .cancelled(reason: reason))
        }
    }

    public func refreshStaleSettings(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        forceFreshReadback: Bool = false,
        requireSleepSchedule: Bool = false,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard canRefreshStaleSettings,
              let authentication = coffeeAuthentication,
              let target = address,
              let writeEndpoint else {
            done(.failed(reason: "settings refresh not eligible"))
            return
        }
        let expected = generation
        guard beforeDispatch() else {
            done(.failed(reason: "settings refresh not eligible"))
            return
        }
        guard stopAdmissionGeneration != generation,
              generation == expected,
              address == target,
              coffeeAuthentication === authentication,
              canControlFromIdle(),
              sleepWrite == nil,
              boilerRefreshTask == nil,
              sleepScheduleRefreshTask == nil else {
            done(.failed(reason: "settings refresh owner changed"))
            return
        }
        let now = clock()
        let settingsFresh = SettingsFreshness.isFresh(receivedAtMs: settingsObservedAtMs, nowMs: now)
        let scheduleFresh = SleepScheduleFreshness.isFresh(
            first: sleepFirst,
            firstAtMs: sleepFirstAtMs,
            second: sleepSecond,
            secondAtMs: sleepSecondAtMs,
            nowMs: now
        )
        if !forceFreshReadback && settingsFresh && (!requireSleepSchedule || scheduleFresh) {
            done(.succeeded())
            return
        }
        guard let encoded = try? authentication.encode(at: wallClock()) else {
            done(.failed(reason: "authentication encoding failed"))
            return
        }
        let timeoutMs: Int64 = requireSleepSchedule ? 5_000 : 5_000
        let task = StaleSettingsRefresh(
            generation: generation,
            address: target,
            authentication: authentication,
            deadline: now + timeoutMs,
            requireSleepSchedule: requireSleepSchedule,
            permitted: beforeDispatch,
            done: done
        )
        staleSettingsRefresh = task
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: encoded.frame, withResponse: withResponse),
            timeoutMs: timeoutMs,
            coffeeKind: .settingsRefresh,
            op: .staleRefresh(task: task)
        )
    }

    public func tare(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool = { true },
        callback: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        let adapter = scaleAdapterBox.get()
        guard role == .scale, state == .ready, let writeEndpoint,
              adapter.capabilities.tare, let command = adapter.tareCommand else {
            callback(.failed(reason: "scale tare not supported by active adapter"))
            return
        }
        guard !adapter.capabilities.requiresTareAck || scaleTare == nil else {
            callback(.failed(reason: "scale tare pending"))
            return
        }
        let pending = ScaleTare(callback: callback)
        if adapter.capabilities.requiresTareAck {
            scaleTare = pending
        }
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: command.frame, withResponse: withResponse),
            timeoutMs: 5_000,
            op: .scaleTare(pending: pending, expected: generation, userGuard: beforeDispatch)
        )
    }

    // MARK: - Internal state machine

    private func enqueueCoffeeWrite(
        _ command: EncodedCommand,
        urgent: Bool,
        kind: CoffeeDeliveryKind,
        op: PendingOp,
        immediateFail: (GattOperationResult) -> Void
    ) {
        let ownsPermit = urgent || (stopAdmissionGeneration != generation && staleSettingsRefresh == nil && downlinkProbe == nil)
        guard ownsPermit else {
            immediateFail(.failed(reason: "machine synchronization active"))
            return
        }
        guard role == .coffee, state == .ready, let writeEndpoint else {
            immediateFail(.failed(reason: "device not ready or wrong role"))
            return
        }
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: command.frame, withResponse: withResponse),
            timeoutMs: 5_000,
            priority: urgent ? .urgent : .normal,
            coffeeKind: kind,
            op: op
        )
    }

    @discardableResult
    private func enqueueOp(
        _ operation: GattOperation,
        timeoutMs: Int64,
        priority: GattOperationPriority = .normal,
        coffeeKind: CoffeeDeliveryKind? = nil,
        op: PendingOp
    ) -> UInt64? {
        let outcome = queue.enqueue(
            operation,
            timeoutMs: timeoutMs,
            priority: priority,
            coffeeKind: coffeeKind,
            onRegistered: { token in
                pendingOps[token] = op
                if case .start(_, _, let onEnqueued, _, _) = op {
                    onEnqueued(token)
                }
            },
            handlers: makeHandlers(),
            onInvalidated: { reason in fail(reason) }
        )
        switch outcome {
        case .accepted(let token):
            return token
        case .immediate(let result):
            deliverOp(op, result: result)
            return nil
        }
    }

    private func makeHandlers() -> GattQueueCore.Handlers {
        GattQueueCore.Handlers(
            beforeDispatch: { token in
                guard let op = self.pendingOps[token] else { return false }
                return self.evaluateBeforeDispatch(op)
            },
            onHandoff: { token in
                if let op = self.pendingOps[token] {
                    self.handleHandoff(token: token, op: op)
                }
            },
            onDeliver: { token, result in
                if let op = self.pendingOps.removeValue(forKey: token) {
                    self.deliverOp(op, result: result)
                }
            }
        )
    }

    private func evaluateBeforeDispatch(_ op: PendingOp) -> Bool {
        switch op {
        case .connect, .discover, .requestMtu, .subscribe, .scaleInit:
            return true
        case .authenticate(let attempt):
            guard initialAuthentication === attempt, ownsInitialization(attempt.generation), state == .initializing else {
                return false
            }
            let now = clock()
            if now >= attempt.stageDeadline {
                fail(Self.protocolTimeoutReason)
                return false
            }
            coffeeAuthenticationHandoffAt = now
            attempt.dispatchDeadline = now + Self.authWriteTimeoutMs
            return true
        case .initialSync(let sync):
            guard initialSynchronization === sync,
                  ownsInitialization(sync.generation),
                  address == sync.address,
                  coffeeAuthentication === sync.authentication,
                  state == .synchronizing,
                  !sync.cancelled,
                  clock() < stageDeadline,
                  TelemetryFreshness.isFresh(atMs: sync.idleAt, nowMs: clock()),
                  synchronizationRefreshPermit() else {
                return false
            }
            let now = clock()
            let hardDeadline = sync.startedAt + 15_000
            sync.dispatchAt = now
            sync.dispatchDeadline = min(now + 5_000, hardDeadline)
            stageDeadline = hardDeadline
            diagnostic("coffee.initial_sync.refresh=dispatched")
            return true
        case .scaleStatusQuery(let expected):
            return ownsInitialization(expected) && state == .synchronizing && scaleNonGramUnit == nil
        case .scaleKeepalive(let expected, _, _, _):
            return ownsInitialization(expected) && (state == .synchronizing || state == .ready)
        case .downlinkProbe(let task):
            return ownsEligibleDownlinkProbe(task) && canControlFromIdle() && clock() < task.deadline && task.permitted() && ownsEligibleDownlinkProbe(task)
        case .staleRefresh(let task):
            return staleRefreshEligible(task)
        case .boilerRefresh(let task, let readback, let dispatchState):
            let allowed = stopAdmissionGeneration != generation
                && staleSettingsRefresh == nil
                && downlinkProbe == nil
                && boilerRefreshTask === task
                && ownsBoilerReadback(readback)
                && clock() < task.deadline
                && task.beforeDispatch()
                && sleepWrite == nil
                && canControlFromIdle()
            if allowed {
                dispatchState.dispatched = true
                task.next += 1
                dispatchState.attempt = task.next
                readback.syncDispatched = true
                readback.syncCutSequence = readbackSequence
                readback.syncDispatchedAtMs = clock()
                readback.syncEvidenceDeadline = task.deadline
                task.lastDispatchAt = readback.syncDispatchedAtMs
                if !task.manual {
                    readback.syncAttempts += 1
                }
            }
            return allowed
        case .sleepScheduleRefresh(let task, let readback, let dispatchState):
            let allowed = stopAdmissionGeneration != generation
                && staleSettingsRefresh == nil
                && downlinkProbe == nil
                && sleepScheduleRefreshTask === task
                && ownsSleepScheduleReadback(readback)
                && clock() < task.deadline
                && task.beforeDispatch()
                && sleepWrite == nil
                && canControlFromIdle()
            if allowed {
                dispatchState.dispatched = true
                task.next += 1
                dispatchState.attempt = task.next
                task.lastDispatchAt = clock()
            }
            return allowed
        case .cupResetRefresh(let refresh, let userGuard, _):
            return stopAdmissionGeneration != generation
                && !staleSettingsRefreshBusy
                && !downlinkProbeBusy
                && ownsCupResetRefresh(refresh)
                && userGuard()
                && ownsCupResetRefresh(refresh)
        case .scaleTare(let pending, let expected, let userGuard):
            let allowed = ownsInitialization(expected)
                && state == .ready
                && (!scaleAdapterBox.get().capabilities.requiresTareAck || scaleTare === pending)
                && userGuard()
            if allowed {
                pending.dispatched = true
                pending.deadline = clock() + 5_000
            }
            return allowed
        case .sleepFirst(let write):
            return state == .ready && stopAdmissionGeneration != generation && staleSettingsRefresh == nil && downlinkProbe == nil
                && write.beforeDispatch() && canBeginSleepWrite(expected: write.expected)
        case .sleepSecond(let write):
            return state == .ready && stopAdmissionGeneration != generation && staleSettingsRefresh == nil && downlinkProbe == nil
                && write.beforeDispatch() && canContinueSleepWrite(write)
        case .start(let context, let userGuard, _, _, _):
            return state == .ready && stopAdmissionGeneration != generation && staleSettingsRefresh == nil && downlinkProbe == nil
                && userGuard() && startConditionsValid(parameters: context.parameters, context: context)
        case .hotSwitch(let expectedGeneration, let expectedAddress, let parameters, let userGuard, _):
            return state == .ready
                && stopAdmissionGeneration != generation
                && staleSettingsRefresh == nil
                && downlinkProbe == nil
                && sameActiveHotSwitchSession(
                    expectedAddress: expectedAddress,
                    expectedGeneration: expectedGeneration
                )
                && HotSwitchFramePolicy.permits(parameters)
                && CustomCurveFirmwarePolicy.permits(parameters, firmware: observedFirmware)
                && userGuard()
                && permittedStart(parameters) != nil
        case .stop(let expectedGeneration, let expectedAddress, let userGuard, _):
            return role == .coffee && state == .ready && generation == expectedGeneration
                && sameAddress(address, expectedAddress) && userGuard()
        case .setting(_, let change, let expectedFirmware, let enablingPlan, let userGuard, _):
            guard state == .ready, stopAdmissionGeneration != generation, staleSettingsRefresh == nil, downlinkProbe == nil,
                  userGuard(), canWriteSetting(change) else {
                return false
            }
            if case .leverMode = change, observedFirmware != expectedFirmware { return false }
            if let enablingPlan, WeeklySleepSchedule.fromReadback(first: sleepFirst, second: sleepSecond)?.days != enablingPlan {
                return false
            }
            return true
        case .sleepNow(let userGuard, _):
            return state == .ready && stopAdmissionGeneration != generation && staleSettingsRefresh == nil && downlinkProbe == nil
                && userGuard() && canControlFromIdle()
        case .cupReset(_, _, let expectedCount, let userGuard, _):
            return state == .ready && stopAdmissionGeneration != generation && staleSettingsRefresh == nil && downlinkProbe == nil
                && userGuard() && canResetCupCount(expectedCount: expectedCount)
        case .brewWait(let targetC, let userGuard, _):
            guard state == .ready, stopAdmissionGeneration != generation, staleSettingsRefresh == nil, downlinkProbe == nil,
                  userGuard() else {
                return false
            }
            return targetC == 0 ? canCancelBrewWait() : canStartPreheat()
        }
    }

    private func handleHandoff(token: UInt64, op: PendingOp) {
        switch op {
        case .downlinkProbe(let task):
            task.dispatched = true
            let now = clock()
            task.handoffAt = now
            task.deadline = now + task.timeoutMs
        case .staleRefresh(let task):
            task.dispatched = true
            task.handoffAt = clock()
        case .start(_, _, _, let onHandoff, _):
            onHandoff(token)
        default:
            break
        }
    }

    private func deliverQueued(token: UInt64, result: GattOperationResult) {
        guard let op = pendingOps.removeValue(forKey: token) else { return }
        deliverOp(op, result: result)
    }

    private func deliverOp(_ op: PendingOp, result: GattOperationResult) {
        switch op {
        case .connect(let expected, _):
            guard ownsInitialization(expected), state != .disconnected, state != .failed else { return }
            guard result.isSuccess else {
                fail("connect: \(result)")
                return
            }
            guard initializationState(expected: expected, value: .discovering, timeoutMs: Self.discoverTimeoutMs) else { return }
            _ = enqueueOp(.discover, timeoutMs: Self.discoverTimeoutMs, op: .discover(expected: expected))

        case .discover(let expected):
            guard ownsInitialization(expected), state != .disconnected, state != .failed else { return }
            guard case .succeeded(let characteristics) = result else {
                fail("discover: \(result)")
                return
            }
            handleDiscoveredCharacteristics(expected: expected, characteristics: characteristics)

        case .requestMtu(let expected):
            guard ownsInitialization(expected), state != .disconnected, state != .failed else { return }
            beginSubscribe(expected: expected)

        case .subscribe(let expected, let subscriptionOnly):
            guard ownsInitialization(expected), state != .disconnected, state != .failed else { return }
            guard result.isSuccess else {
                fail("subscribe: \(result)")
                return
            }
            if subscriptionOnly || (role == .scale && scaleAdapterBox.get().initializationCommands.isEmpty) {
                scaleInitialized(expected: expected)
                return
            }
            guard initializationState(expected: expected, value: .initializing, timeoutMs: Self.authTimeoutMs) else { return }
            if role == .coffee {
                authenticateCoffee(expected: expected)
            } else {
                initNext = 0
                initBusy = false
                initDue = clock() + (scaleAdapterBox.get().initializationCommands.first?.delayMs ?? 0)
            }

        case .authenticate(let attempt):
            guard initialAuthentication === attempt, ownsInitialization(attempt.generation), state == .initializing else {
                return
            }
            let cached = attempt.settings
            initialAuthentication = nil
            guard result.isSuccess else {
                fail("authentication: \(result)")
                return
            }
            let now = clock()
            guard now < attempt.stageDeadline, attempt.dispatchDeadline.map({ now < $0 }) == true else {
                fail(Self.protocolTimeoutReason)
                return
            }
            let preserveUplink = pendingPreserveUplinkOnSyncTimeout
            let syncTimeout = preserveUplink ? CoffeeDownlinkRecoveryConstants.recoverySyncTimeoutMs : Self.syncTimeoutMs
            if let address, let authentication = coffeeAuthentication {
                initialSynchronization = InitialSynchronization(
                    generation: attempt.generation,
                    address: address,
                    authentication: authentication,
                    startedAt: now,
                    preserveUplinkOnTimeout: preserveUplink
                )
            }
            guard initializationState(expected: attempt.generation, value: .synchronizing, timeoutMs: syncTimeout) else {
                return
            }
            guard clock() < stageDeadline else {
                fail(Self.protocolTimeoutReason)
                return
            }
            if let cached, SettingsFreshness.isFresh(receivedAtMs: cached.1, nowMs: clock()) {
                processCoffeeFrame(expected: attempt.generation, frame: .settings(cached.0), nowMs: cached.1)
            }

        case .initialSync(let sync):
            guard initialSynchronization === sync, ownsInitialization(sync.generation), state == .synchronizing else {
                return
            }
            if clock() >= stageDeadline || sync.dispatchDeadline.map({ clock() >= $0 }) != false {
                fail(Self.protocolTimeoutReason)
            } else if !result.isSuccess {
                fail("synchronization refresh: \(result)")
            } else {
                sync.inFlight = false
                if let cached = sync.settings, SettingsFreshness.isFresh(receivedAtMs: cached.1, nowMs: clock()) {
                    processCoffeeFrame(expected: sync.generation, frame: .settings(cached.0), nowMs: cached.1)
                }
            }

        case .scaleInit(let expected, let commandCount):
            guard ownsInitialization(expected), state == .initializing else { return }
            guard result.isSuccess else {
                fail("scale init: \(result)")
                return
            }
            initBusy = false
            let commands = scaleAdapterBox.get().initializationCommands
            let previousDelay = initNext < commands.count ? commands[initNext].delayMs : 0
            initNext += 1
            if initNext >= commandCount {
                scaleInitialized(expected: expected)
            } else {
                initDue = clock() + (commands[initNext].delayMs - previousDelay)
            }

        case .scaleStatusQuery(let expected):
            guard ownsInitialization(expected) else { return }
            if !result.isSuccess {
                diagnostic("scale status query: \(result)")
            }

        case .scaleKeepalive(let expected, let commands, let index, let intervalMs):
            guard ownsInitialization(expected) else { return }
            guard result.isSuccess else {
                heartbeatBusy = false
                fail("scale heartbeat failed: \(result)")
                return
            }
            if index + 1 < commands.count && (state == .synchronizing || state == .ready) {
                dispatchScaleKeepalive(expected: expected, commands: commands, index: index + 1, intervalMs: intervalMs)
            } else {
                heartbeatBusy = false
                heartbeatDue = clock() + intervalMs
            }

        case .downlinkProbe(let task):
            guard downlinkProbe === task else { return }
            if !result.isSuccess {
                finishDownlinkProbe(task, result: result)
            } else {
                task.written = true
                settleDownlinkProbe()
            }

        case .staleRefresh(let task):
            guard staleSettingsRefresh === task else { return }
            if !result.isSuccess {
                finishStaleSettingsRefresh(task, result: result)
            } else {
                task.written = true
                settleStaleSettingsRefresh()
            }

        case .scaleTare(let pending, _, _):
            if scaleAdapterBox.get().capabilities.requiresTareAck {
                guard scaleTare === pending else { return }
                pending.written = result
                completeScaleTare(pending)
            } else {
                pending.callback(result)
            }

        case .sleepFirst(let write):
            if result.isSuccess {
                if sleepWrite === write {
                    write.secondDue = clock() + 500
                }
            } else {
                finishSleepWrite(write, result: result)
            }

        case .sleepSecond(let write):
            if ownsInitialization(write.generation), state == .ready,
               let target = address, let authentication = coffeeAuthentication {
                sleepScheduleReadback = SleepScheduleReadback(
                    generation: write.generation,
                    address: target,
                    authentication: authentication,
                    startedAt: clock()
                )
            }
            if result.isSuccess {
                finishSleepWrite(write, result: result)
            } else {
                finishSleepWrite(write, result: .unknown(reason: "weekly sleep schedule may be partially applied"))
            }

        case .boilerRefresh(let task, let readback, let dispatchState):
            task.inFlight = false
            if dispatchState.dispatched && result.isSuccess && readback.allowReconnect && ownsBoilerReadback(readback) {
                if !task.manual {
                    readback.deliveredAutomaticSyncs += 1
                }
                readback.syncEvidenceDeadline = task.deadline
            }
            task.outcome(dispatchState.attempt, result)
            if boilerRefreshTask === task && !dispatchState.dispatched {
                task.waitAfterIdle = idleSerial
            }

        case .sleepScheduleRefresh(let task, _, let dispatchState):
            task.inFlight = false
            task.outcome(dispatchState.attempt, result)
            if sleepScheduleRefreshTask === task && !dispatchState.dispatched {
                task.waitAfterIdle = idleSerial
            }

        case .cupResetRefresh(_, _, let callback):
            callback(result)

        case .cupReset(let expectedGen, let expectedAddr, _, _, let callback):
            if result.isSuccess,
               ownsInitialization(expectedGen),
               state == .ready,
               address == expectedAddr,
               let authentication = coffeeAuthentication {
                cupResetRefresh = CupResetRefresh(
                    generation: expectedGen,
                    address: expectedAddr,
                    authentication: authentication,
                    deadline: clock() + 12_000
                )
            }
            callback(result)

        case .setting(let expected, let change, _, _, _, let callback):
            // Arm before the host callback: it must enter WAITING_READBACK before requesting refresh.
            if result.isSuccess,
               ownsInitialization(expected),
               state == .ready,
               SettingsReadbackPolicy.supports(change),
               let authentication = coffeeAuthentication,
               let target = address {
                boilerReadback = BoilerReadback(
                    generation: expected,
                    address: target,
                    authentication: authentication,
                    startedAt: clock(),
                    allowReconnect: SettingsReadbackPolicy.isBoiler(change),
                    intent: change
                )
            }
            callback(result)

        case .start(_, _, _, _, let callback),
             .hotSwitch(_, _, _, _, let callback),
             .stop(_, _, _, let callback),
             .sleepNow(_, let callback),
             .brewWait(_, _, let callback):
            callback(result)
        }
    }

    private func handleDiscoveredCharacteristics(expected: UInt64, characteristics: [GattCharacteristicInfo]) {
        if role == .scale {
            let scaleInfos = characteristics.map(\.asScaleCharacteristicInfo)
            if let difluid = scaleAdapter as? DiFluidScaleAdapter {
                guard let resolved = DiFluidGattBinding.resolve(adapter: difluid, discovered: scaleInfos),
                      let binding = resolved.binding else {
                    diagnostic("scale.gatt.bind_failed requested=\(scaleAdapter.id) chars=\(characteristics.count)")
                    fail("required GATT characteristics missing or ambiguous")
                    return
                }
                scaleAdapterBox.set(resolved)
                writeEndpoint = binding.writeUUID.map { GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: $0) }
                notifyEndpoint = GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID)
            } else if scaleAdapter is AcaiaScaleAdapter {
                guard let resolved = AcaiaGattBinding.resolve(scaleInfos),
                      let binding = resolved.binding else {
                    diagnostic("scale.gatt.bind_failed requested=\(scaleAdapter.id) chars=\(characteristics.count)")
                    fail("required GATT characteristics missing or ambiguous")
                    return
                }
                scaleAdapterBox.set(resolved)
                writeEndpoint = binding.writeUUID.map { GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: $0) }
                notifyEndpoint = GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID)
                scaleDecoder = resolved.makeStreamDecoder()
            }
        }

        let activeAdapter = scaleAdapterBox.get()
        let strictWriteNoResponse = role == .scale && activeAdapter.binding?.writeMode == .withoutResponse
        let matchingWrites = characteristics.filter { $0.endpoint == writeEndpoint }
        let writeChar = matchingWrites.count == 1 ? matchingWrites[0] : nil
        let validWrite = writeChar.flatMap { info -> GattCharacteristicInfo? in
            if strictWriteNoResponse {
                return info.writeWithoutResponse ? info : nil
            }
            return (info.write || info.writeWithoutResponse) ? info : nil
        }

        let matchingNotifies = characteristics.filter { $0.endpoint == notifyEndpoint }
        let notifyChar = matchingNotifies.count == 1 ? matchingNotifies[0] : nil
        let validNotify = notifyChar.flatMap { info -> GattCharacteristicInfo? in
            if strictWriteNoResponse {
                return info.notify ? info : nil
            }
            return (info.notify || info.indicate) ? info : nil
        }

        let subscriptionOnly = role == .scale && activeAdapter.capabilities.readOnlyTransport
        guard (subscriptionOnly || validWrite != nil), validNotify != nil else {
            fail("required GATT characteristics missing or ambiguous")
            return
        }

        if strictWriteNoResponse {
            withResponse = false
        } else if role == .scale && activeAdapter.binding?.writeMode == .preferWithoutResponse && validWrite?.writeWithoutResponse == true {
            withResponse = false
        } else {
            withResponse = validWrite?.write ?? true
        }

        self.notifyIndicationFlag = !(validNotify?.notify ?? true)
        if role == .scale, let mtu = activeAdapter.binding?.preferredMtu {
            _ = enqueueOp(.requestMtu(mtu), timeoutMs: Self.requestMtuTimeoutMs, op: .requestMtu(expected: expected))
        } else {
            beginSubscribe(expected: expected)
        }
    }

    private var notifyIndicationFlag: Bool = false

    private func beginSubscribe(expected: UInt64) {
        guard initializationState(expected: expected, value: .subscribing) else { return }
        let activeAdapter = scaleAdapterBox.get()
        let subscribeTimeout = role == .coffee
            ? Self.coffeeSubscribeTimeoutMs
            : (activeAdapter.binding?.subscribeTimeoutMs ?? Self.coffeeSubscribeTimeoutMs)
        let subscriptionOnly = role == .scale && activeAdapter.capabilities.readOnlyTransport
        stageDeadline = clock() + subscribeTimeout
        _ = enqueueOp(
            .subscribe(endpoint: notifyEndpoint, indication: notifyIndicationFlag),
            timeoutMs: subscribeTimeout,
            op: .subscribe(expected: expected, subscriptionOnly: subscriptionOnly)
        )
    }

    private func authenticateCoffee(expected: UInt64) {
        guard let authentication = coffeeAuthentication,
              let writeEndpoint,
              let command = try? authentication.encode(at: wallClock()) else {
            fail("authentication encoding failed")
            return
        }
        let attempt = InitialAuthentication(generation: expected, stageDeadline: stageDeadline)
        initialAuthentication = attempt
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: command.frame, withResponse: withResponse),
            timeoutMs: Self.authWriteTimeoutMs,
            coffeeKind: .authenticate,
            op: .authenticate(attempt: attempt)
        )
    }

    private func processCoffeeFrame(expected: UInt64, frame: HoyiMessage, nowMs: Int64) {
        guard ownsInitialization(expected) else { return }
        if state == .synchronizing, let sync = initialSynchronization {
            switch frame {
            case .idle(let idle):
                sync.observedUplinkTelemetry = true
                sync.lastTelemetry = (frame, nowMs)
                sync.idleAt = (idle.sleepStateRaw == 0 && CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits)) ? nowMs : nil
            case .extraction:
                sync.observedUplinkTelemetry = true
                sync.lastTelemetry = (frame, nowMs)
                sync.cancelled = true
                sync.idleAt = nil
                if sync.extractionObservedAt == nil {
                    sync.extractionObservedAt = nowMs
                }
                sync.extractionFrames += 1
            case .settings:
                initialSynchronization = nil
                diagnostic("coffee.initial_sync.settings=received")
            case .sleepPart:
                break
            }
        }

        let authenticated = state == .synchronizing || state == .ready
        var acceptedSettingsSequence: UInt64?
        if case .settings(let settings) = frame, authenticated {
            settingsObservedAtMs = nowMs
            lastSettings = settings
            settingsSerial &+= 1
            acceptedSettingsSequence = settingsSerial
            acceptSettings(settings)
        }

        guard ownsInitialization(expected) else { return }
        if let acceptedSettingsSequence, settingsSerial != acceptedSettingsSequence { return }
        guard state == .ready else { return }

        switch frame {
        case .idle(let idle):
            lastIdle = idle
            lastIdleAtMs = nowMs
            idleSerial &+= 1
        case .extraction:
            lastIdle = nil
            lastIdleAtMs = nil
            boilerReadback?.automaticCancelled = true
            sleepScheduleReadback?.automaticCancelled = true
        case .sleepPart(let part):
            if part.firstDaySundayIndex == 0 {
                sleepFirst = part
                sleepFirstAtMs = nowMs
                sleepFirstSerial &+= 1
                sleepSecond = nil
                sleepSecondAtMs = nil
            } else if part.firstDaySundayIndex == 4 {
                sleepSecond = part
                sleepSecondAtMs = nowMs
                sleepSecondSerial &+= 1
            }
        case .settings:
            break
        }

        coffeeFrame(frame, nowMs)

        if let probe = downlinkProbe {
            switch frame {
            case .extraction:
                finishDownlinkProbe(probe, result: .cancelled(reason: "machine active"))
            case .settings:
                if probe.dispatched, !trackCoffeeDelivery || probe.handoffAt.map({ nowMs >= $0 }) == true {
                    probe.received = true
                }
            case .idle, .sleepPart:
                break
            }
        }
        settleDownlinkProbe()

        if let refresh = staleSettingsRefresh, refresh.dispatched,
           !trackCoffeeDelivery || refresh.handoffAt.map({ nowMs > $0 }) == true {
            switch frame {
            case .settings:
                refresh.received = true
            case .sleepPart(let part):
                if part.firstDaySundayIndex == 0 {
                    refresh.receivedFirstSleep = true
                    refresh.receivedSecondSleep = false
                } else if part.firstDaySundayIndex == 4 && refresh.receivedFirstSleep {
                    refresh.receivedSecondSleep = true
                }
            case .idle, .extraction:
                break
            }
        }
        settleStaleSettingsRefresh()
    }

    private func acceptSettings(_ settings: CoffeeSettings) {
        let permitted = CoffeeFirmwareProfiles.permitsControl(settings.firmwareInteger)
        if !permitted {
            lastFailure = nil
        }
        downlinkUnresponsive = false
        setState(permitted ? .ready : .unsupported)
    }

    private func preserveUplinkReady(_ sync: InitialSynchronization) {
        initialSynchronization = nil
        pendingPreserveUplinkOnSyncTimeout = false
        downlinkUnresponsive = true
        diagnostic("coffee.downlink_unresponsive.uplink_preserved")
        setState(.ready)
        if ownsInitialization(sync.generation), state == .ready,
           let (telemetry, at) = sync.lastTelemetry,
           TelemetryFreshness.isFresh(atMs: at, nowMs: clock()) {
            switch telemetry {
            case .idle(let idle):
                lastIdle = idle
                lastIdleAtMs = at
                idleSerial &+= 1
            case .extraction:
                lastIdle = nil
                lastIdleAtMs = nil
            case .settings, .sleepPart:
                break
            }
            coffeeFrame(telemetry, at)
        }
    }

    private func tickInitialSynchronization() {
        guard let sync = initialSynchronization, !sync.preserveUplinkOnTimeout, !sync.used, !queue.inFlight else {
            return
        }
        guard ownsInitialization(sync.generation),
              address == sync.address,
              coffeeAuthentication === sync.authentication,
              state == .synchronizing,
              !sync.cancelled,
              clock() < stageDeadline,
              TelemetryFreshness.isFresh(atMs: sync.idleAt, nowMs: clock()),
              synchronizationRefreshPermit(),
              let writeEndpoint,
              let command = try? sync.authentication.encode(at: wallClock()) else {
            return
        }
        sync.used = true
        sync.inFlight = true
        let hardDeadline = sync.startedAt + 15_000
        let timeout = max(1, min(5_000, hardDeadline - clock()))
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: command.frame, withResponse: withResponse),
            timeoutMs: timeout,
            coffeeKind: .initialSettingsSync,
            op: .initialSync(sync: sync)
        )
    }

    private func scaleInitialized(expected: UInt64) {
        guard ownsInitialization(expected) else { return }
        let activeAdapter = scaleAdapterBox.get()
        heartbeatDue = activeAdapter.heartbeat.map { clock() + $0.intervalMs }
        statusQuerySent = false
        statusQueryDue = activeAdapter.statusQueryCommand != nil ? clock() + 2_000 : nil
        _ = initializationState(expected: expected, value: .synchronizing, timeoutMs: 5_000)
    }

    private func tickScaleStatusQuery() {
        let activeAdapter = scaleAdapterBox.get()
        guard let command = activeAdapter.statusQueryCommand,
              let due = statusQueryDue,
              let writeEndpoint,
              role == .scale,
              state == .synchronizing,
              !statusQuerySent,
              scaleNonGramUnit == nil,
              clock() >= due,
              !queue.inFlight else {
            return
        }
        statusQuerySent = true
        statusQueryDue = nil
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: command.frame, withResponse: withResponse),
            timeoutMs: 2_500,
            op: .scaleStatusQuery(expected: generation)
        )
    }

    private func tickScaleHeartbeat() {
        let activeAdapter = scaleAdapterBox.get()
        guard let heartbeat = activeAdapter.heartbeat,
              let due = heartbeatDue,
              role == .scale,
              !heartbeatBusy,
              clock() >= due,
              state == .synchronizing || state == .ready else {
            return
        }
        let expected = generation
        heartbeatBusy = true
        heartbeatDue = nil
        let stalled = state == .ready
            && lastScaleObservationAt.map({ clock() - $0 >= heartbeat.intervalMs * 2 }) == true
            && !activeAdapter.streamRevivalCommands.isEmpty
        let sequence = stalled
            ? (activeAdapter.streamRevivalCommands + [heartbeat.command])
            : [heartbeat.command]
        if stalled {
            diagnostic("scale stream stalled; reviving")
        }
        dispatchScaleKeepalive(expected: expected, commands: sequence, index: 0, intervalMs: heartbeat.intervalMs)
    }

    private func dispatchScaleKeepalive(expected: UInt64, commands: [EncodedCommand], index: Int, intervalMs: Int64) {
        guard let writeEndpoint else { return }
        _ = enqueueOp(
            .write(endpoint: writeEndpoint, frame: commands[index].frame, withResponse: withResponse),
            timeoutMs: 5_000,
            op: .scaleKeepalive(expected: expected, commands: commands, index: index, intervalMs: intervalMs)
        )
    }

    private func handleScaleEvent(expected: UInt64, event: ScaleProtocolEvent) {
        guard ownsInitialization(expected) else { return }
        switch event {
        case .frameBoundaryResynchronized:
            diagnostic("scale frame boundary resynchronized")
        case .unitConfirmed:
            scaleNonGramUnit = nil
        case .readingInvalidated:
            if state == .ready {
                _ = initializationState(expected: expected, value: .synchronizing, timeoutMs: 5_000)
            }
        case .nonGramUnit(let label):
            scaleNonGramUnit = label
            diagnostic("scale unit is non-gram (\(label))")
            if state == .ready {
                _ = initializationState(expected: expected, value: .synchronizing, timeoutMs: 5_000)
            }
        case .tareAcknowledgement(let success):
            if let tare = scaleTare, tare.dispatched {
                if tare.acknowledgement != false {
                    tare.acknowledgement = success
                }
                completeScaleTare(tare)
            }
        }
    }

    private func completeScaleTare(_ request: ScaleTare) {
        if request.dispatched && clock() >= request.deadline {
            finishScaleTare(request, result: .unknown(reason: "scale tare acknowledgement timeout"))
            return
        }
        guard let written = request.written else { return }
        if !written.isSuccess {
            finishScaleTare(request, result: written)
        } else if let success = request.acknowledgement {
            finishScaleTare(request, result: success ? written : .failed(reason: "scale rejected tare"))
        }
    }

    private func finishScaleTare(_ request: ScaleTare, result: GattOperationResult) {
        guard scaleTare === request else { return }
        scaleTare = nil
        request.callback(result)
    }

    private func ownsEligibleDownlinkProbe(_ task: DownlinkProbe) -> Bool {
        stopAdmissionGeneration != generation
            && downlinkProbe === task
            && generation == task.generation
            && address == task.address
            && coffeeAuthentication === task.authentication
            && state == .ready
            && !downlinkUnresponsive
            && sleepWrite == nil
            && boilerRefreshTask == nil
            && sleepScheduleRefreshTask == nil
    }

    private func settleDownlinkProbe() {
        guard let task = downlinkProbe else { return }
        if !ownsEligibleDownlinkProbe(task) {
            finishDownlinkProbe(task, result: .failed(reason: "downlink probe owner changed"))
        } else if task.written && task.received {
            finishDownlinkProbe(task, result: .succeeded())
        } else if clock() >= task.deadline {
            finishDownlinkProbe(
                task,
                result: task.dispatched
                    ? .unknown(reason: "downlink probe timeout")
                    : .failed(reason: "downlink probe deadline")
            )
        }
    }

    private func finishDownlinkProbe(_ task: DownlinkProbe, result: GattOperationResult) {
        guard downlinkProbe === task else { return }
        downlinkProbe = nil
        task.done(result)
    }

    private func staleRefreshEligible(_ task: StaleSettingsRefresh) -> Bool {
        stopAdmissionGeneration != generation
            && staleSettingsRefresh === task
            && generation == task.generation
            && address == task.address
            && coffeeAuthentication === task.authentication
            && clock() < task.deadline
            && canControlFromIdle()
            && sleepWrite == nil
            && boilerRefreshTask == nil
            && sleepScheduleRefreshTask == nil
            && task.permitted()
            && staleSettingsRefresh === task
            && canControlFromIdle()
            && boilerRefreshTask == nil
            && sleepScheduleRefreshTask == nil
    }

    private func settleStaleSettingsRefresh() {
        guard let task = staleSettingsRefresh else { return }
        if !staleRefreshEligible(task) {
            finishStaleSettingsRefresh(task, result: .failed(reason: "settings refresh eligibility expired"))
        } else if task.written && task.received {
            if !task.requireSleepSchedule
                || (task.receivedFirstSleep
                    && task.receivedSecondSleep
                    && SleepScheduleFreshness.isFresh(
                        first: sleepFirst,
                        firstAtMs: sleepFirstAtMs,
                        second: sleepSecond,
                        secondAtMs: sleepSecondAtMs,
                        nowMs: clock()
                    )) {
                finishStaleSettingsRefresh(task, result: .succeeded())
            }
        }
    }

    private func finishStaleSettingsRefresh(_ task: StaleSettingsRefresh, result: GattOperationResult) {
        guard staleSettingsRefresh === task else { return }
        staleSettingsRefresh = nil
        task.done(result)
    }

    private func finishSleepWrite(_ write: SleepWrite, result: GattOperationResult) {
        guard sleepWrite === write else { return }
        sleepWrite = nil
        write.callback(result)
    }

    private func cancelSleepWrite(reason: String) {
        if let write = sleepWrite {
            finishSleepWrite(write, result: .unknown(reason: reason))
        }
    }

    private func canControlFromIdle(idleMaxAgeMs: Int64 = TelemetryFreshness.defaultMaxAgeMs) -> Bool {
        guard let idle = lastIdle, let observedAt = lastIdleAtMs else { return false }
        return role == .coffee
            && state == .ready
            && !downlinkUnresponsive
            && TelemetryFreshness.isFresh(atMs: observedAt, nowMs: clock(), maxAgeMs: idleMaxAgeMs)
            && idle.sleepStateRaw == 0
            && CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits)
    }

    private func canControlWithFreshSettings() -> Bool {
        canControlFromIdle() && SettingsFreshness.isFresh(receivedAtMs: settingsObservedAtMs, nowMs: clock())
    }

    private func canControlWithBrewSettings(idleMaxAgeMs: Int64 = TelemetryFreshness.defaultMaxAgeMs) -> Bool {
        canControlFromIdle(idleMaxAgeMs: idleMaxAgeMs)
            && BrewSettingsEvidence.isAvailable(
                ready: state == .ready,
                hasSettings: lastSettings != nil,
                receivedAtMs: settingsObservedAtMs,
                nowMs: clock()
            )
    }

    private func canCancelBrewWait() -> Bool {
        guard let idle = lastIdle, let observedAt = lastIdleAtMs else { return false }
        return role == .coffee
            && state == .ready
            && !downlinkUnresponsive
            && TelemetryFreshness.isFresh(atMs: observedAt, nowMs: clock())
            && idle.sleepStateRaw == 0
    }

    private func canStartPreheat() -> Bool {
        canControlWithBrewSettings() && (lastSettings?.flags ?? 0) & 0x04 == 0x04
    }

    private func canResetCupCount(expectedCount: Int) -> Bool {
        (1...65535).contains(expectedCount)
            && canControlWithFreshSettings()
            && lastSettings?.cupCount == expectedCount
            && lastIdle?.cupCount == expectedCount
    }

    private func permittedStart(_ parameters: StartParameters) -> EncodedCommand? {
        if CustomCurveFirmwarePolicy.isPressureFollow(parameters)
            && (!CustomCurveStartPolicy.permits(parameters)
                || !CustomCurveFirmwarePolicy.permits(parameters, firmware: observedFirmware)) {
            return nil
        }
        guard let command = try? CoffeeCommands.start(parameters) else { return nil }
        if Self.capturedStartFrames.contains(command.frame.hex)
            || additionalStartFrames.contains(command.frame.hex)
            || (CustomPressureStartPolicy.permits(parameters) && customPressureStartPermit(parameters))
            || (CustomCurveStartPolicy.permits(parameters)
                && CustomCurveFirmwarePolicy.permits(parameters, firmware: observedFirmware)
                && customCurveStartPermit(parameters)) {
            return command
        }
        return nil
    }

    private func canStartExtraction(
        parameters: StartParameters,
        allowThermalLeadStart: Bool,
        idleMaxAgeMs: Int64
    ) -> Bool {
        guard canControlWithBrewSettings(idleMaxAgeMs: idleMaxAgeMs),
              let settings = lastSettings else {
            return false
        }
        if (settings.flags & 0x04) == 0 { return true }
        guard let idle = lastIdle else { return false }
        let corrected = BrewTemperaturePolicy.correctedTemperature(
            rawHundredthsC: idle.brewTemperatureHundredthsC,
            compensationTenthsC: settings.brewCompensationTenthsC
        )
        if BrewTemperaturePolicy.isAtTarget(correctedHundredthsC: corrected, targetC: parameters.temperatureC) {
            return true
        }
        guard allowThermalLeadStart else { return false }
        let targetHundredths = Int64(parameters.temperatureC) * 100
        return Int64(corrected) >= (targetHundredths - 250) && Int64(corrected) <= (targetHundredths + 150)
    }

    private func canWriteSetting(_ change: MachineSettingChange) -> Bool {
        guard canControlWithFreshSettings(), let settings = lastSettings else { return false }
        switch change {
        case .leverMode:
            return MachineModeFirmwarePolicy.permits(change, firmware: observedFirmware)
        case .standbyDelay(_, let temperatureC):
            return settings.standbyTemperatureC == temperatureC
        case .standbyTemperature(_, let minutes):
            return settings.standbyMinutes == minutes
        case .sleepScheduleEnabled(let enabled):
            return !enabled || SleepScheduleFreshness.isFresh(
                first: sleepFirst,
                firstAtMs: sleepFirstAtMs,
                second: sleepSecond,
                secondAtMs: sleepSecondAtMs,
                nowMs: clock()
            )
        default:
            return true
        }
    }

    private func canBeginSleepWrite(expected: WeeklySleepSchedule) -> Bool {
        canControlFromIdle()
            && SleepScheduleFreshness.isFresh(
                first: sleepFirst,
                firstAtMs: sleepFirstAtMs,
                second: sleepSecond,
                secondAtMs: sleepSecondAtMs,
                nowMs: clock()
            )
            && WeeklySleepSchedule.fromReadback(first: sleepFirst, second: sleepSecond)?.days == expected.days
    }

    private func firstSleepMatches(_ plan: WeeklySleepSchedule) -> Bool {
        guard let first = sleepFirst, let bits = first.enabledBits, first.firstDaySundayIndex == 0 else {
            return false
        }
        guard first.days == Array(plan.days.prefix(4).map(\.time)) else { return false }
        return plan.days.enumerated().allSatisfy { index, day in
            ((bits & (0x80 >> index)) != 0) == day.enabled
        }
    }

    private func afterFirstSleepPacket(_ write: SleepWrite) -> WeeklySleepSchedule? {
        try? WeeklySleepSchedule(days: [write.expected.days[0]] + write.target.days[1..<5] + write.expected.days[5..<7])
    }

    private func canContinueSleepWrite(_ write: SleepWrite) -> Bool {
        guard canControlFromIdle(),
              SettingsFreshness.isFresh(receivedAtMs: write.baselineAt, nowMs: clock()),
              let second = sleepSecond, second.firstDaySundayIndex == 4,
              let afterFirst = afterFirstSleepPacket(write) else {
            return false
        }
        let secondIsExpected = second.days == Array(write.expected.days.dropFirst(4).map(\.time))
        let secondIsAfterFirst = second.days == Array(afterFirst.days.dropFirst(4).map(\.time))
        return (firstSleepMatches(write.expected) && secondIsExpected)
            || (firstSleepMatches(afterFirst) && (secondIsExpected || secondIsAfterFirst))
            || (firstSleepMatches(write.target) && secondIsExpected)
    }

    private func ownsInitialization(_ expected: UInt64) -> Bool {
        generation == expected && queue.active
    }

    private func initializationState(expected: UInt64, value: DeviceState, timeoutMs: Int64? = nil) -> Bool {
        guard ownsInitialization(expected) else { return false }
        if let timeoutMs {
            stageDeadline = clock() + timeoutMs
        }
        setState(value)
        return ownsInitialization(expected) && state == value
    }

    private func setState(_ value: DeviceState) {
        state = value
        stateChanged(value)
    }

    private func clearSleepReadback() {
        sleepFirst = nil
        sleepFirstAtMs = nil
        sleepSecond = nil
        sleepSecondAtMs = nil
    }

    private func sameAddress(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        if let l = DeviceIdentity(parsing: lhs), let r = DeviceIdentity(parsing: rhs) {
            return l == r
        }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    private func endConnection(terminal: DeviceState, reason: String, sleepReason: String? = nil) {
        let expected = generation
        if terminal != .failed {
            lastFailure = nil
            scaleNonGramUnit = nil
        }
        scaleAdapterBox.set(scaleAdapter)
        if role == .coffee {
            notifyEndpoint = KnownGatt.coffeeNotify
            writeEndpoint = KnownGatt.coffeeWrite
        } else if let binding = scaleAdapter.binding {
            notifyEndpoint = GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID)
            writeEndpoint = binding.writeUUID.map { GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: $0) }
        }

        let detachedProbe = downlinkProbe; downlinkProbe = nil
        let detachedRefresh = staleSettingsRefresh; staleSettingsRefresh = nil
        let detachedSleep = sleepWrite; sleepWrite = nil
        let detachedTare = scaleTare; scaleTare = nil

        initBusy = false
        heartbeatDue = nil
        heartbeatBusy = false
        statusQueryDue = nil
        statusQuerySent = false
        lastScaleObservationAt = nil
        initialAuthentication = nil
        initialSynchronization = nil
        pendingPreserveUplinkOnSyncTimeout = false
        downlinkUnresponsive = false
        coffeeAuthenticationHandoffAt = nil
        lastTelemetryCapturedAt = nil
        lastScalePacketCapturedAt = nil
        lastReadbackAtMs = nil
        coffeeAuthentication = nil
        boilerReadback = nil
        boilerRefreshTask = nil
        sleepScheduleReadback = nil
        sleepScheduleRefreshTask = nil
        cupResetRefresh = nil
        readbackSequence = 0
        address = nil
        lastIdle = nil
        lastIdleAtMs = nil
        lastSettings = nil
        settingsObservedAtMs = nil
        clearSleepReadback()

        setState(terminal)
        detachedSleep?.callback(.unknown(reason: sleepReason ?? reason))
        detachedTare?.callback(.unknown(reason: "scale disconnected before tare acknowledgement"))
        detachedProbe?.done(.failed(reason: "downlink probe connection changed"))
        detachedRefresh?.done(.failed(reason: "settings refresh connection changed"))
        if generation == expected {
            queue.disconnect(reason: reason) { token, res in
                deliverQueued(token: token, result: res)
            }
        }
    }

    private func classifyFailure(_ reason: String) -> CoffeeSessionFailure {
        if reason == Self.protocolTimeoutReason { return .protocolTimeout }
        if role == .coffee && state == .connecting { return .connect }
        if role == .coffee && state == .initializing { return .auth }
        return .other
    }

    private func fail(_ reason: String) {
        connectionRequest &+= 1
        lastFailure = classifyFailure(reason)
        endConnection(terminal: .failed, reason: reason)
        diagnostic(reason)
    }

    private nonisolated static func validateScaleAdapter(_ adapter: any ScaleProtocolAdapter) throws {
        guard let binding = adapter.binding else {
            throw SessionError.invalidArgument("Offline scale candidates cannot connect")
        }
        guard (5_000...45_000).contains(binding.subscribeTimeoutMs) else {
            throw SessionError.invalidArgument("Invalid scale subscribe timeout")
        }
        if adapter.capabilities.readOnlyTransport {
            guard adapter.evidence == .liveReadOnly,
                  binding.writeUUID == nil,
                  adapter.initializationCommands.isEmpty,
                  adapter.tareCommand == nil,
                  adapter.heartbeat == nil,
                  !adapter.capabilities.tare,
                  !adapter.capabilities.automaticTare,
                  !adapter.capabilities.validatedWeightControl,
                  !adapter.capabilities.protocolSupportedWeightControl else {
                throw SessionError.invalidArgument("Read-only scale adapter cannot expose control or characteristic writes")
            }
        } else {
            guard !adapter.capabilities.softwareTare else {
                throw SessionError.invalidArgument("Writable scale adapter must use hardware tare, not software tare")
            }
            guard adapter.evidence == .verifiedTransport || adapter.evidence == .documentedTransport,
                  binding.writeUUID != nil else {
                throw SessionError.invalidArgument("Writable scale adapter requires verified/documented transport and write UUID")
            }
            guard !adapter.capabilities.automaticTare || (adapter.capabilities.tare && adapter.tareCommand != nil) else {
                throw SessionError.invalidArgument("Automatic tare requires writable tare transport")
            }
            guard !adapter.capabilities.protocolSupportedWeightControl
                    || (adapter.evidence == .documentedTransport && adapter.capabilities.tare && adapter.tareCommand != nil) else {
                throw SessionError.invalidArgument("Protocol-supported target control requires documented writable tare transport")
            }
            guard adapter.evidence != .documentedTransport || !adapter.capabilities.validatedWeightControl else {
                throw SessionError.invalidArgument("Documented scale transport is not hardware validated")
            }
            if let first = adapter.initializationCommands.first, first.delayMs < 0 {
                throw SessionError.invalidArgument("Invalid scale initialization timing")
            }
            for pair in zip(adapter.initializationCommands, adapter.initializationCommands.dropFirst()) {
                guard pair.1.delayMs > pair.0.delayMs else {
                    throw SessionError.invalidArgument("Invalid scale initialization timing")
                }
            }
            if let heartbeat = adapter.heartbeat, !(1_000...30_000).contains(heartbeat.intervalMs) {
                throw SessionError.invalidArgument("Invalid scale heartbeat interval")
            }
        }
    }

    private nonisolated static func validateLegacyStartFrames(_ frames: Set<String>) throws {
        guard frames.count <= 1_200 else {
            throw SessionError.invalidArgument("Too many legacy start-frame permits")
        }
        for hex in frames {
            guard hex.count == 40,
                  let frame = ByteFrame(hex: hex),
                  frame.bytes[0] == 0x02,
                  ByteFrame.xorChecksum(frame.bytes) == 0,
                  ((1...5).contains(Int(frame.bytes[1] & 0x07)) || (frame.bytes[1] & 0x07) == 7) else {
                throw SessionError.invalidArgument("Invalid legacy start-frame permit")
            }
        }
    }
}
