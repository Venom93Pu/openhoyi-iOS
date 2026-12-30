import Foundation
import HoyiProtocol
import HoyiSession

/// Denoised user-facing connection status exposed on the Open MCP output boundary.
/// Strictly suppresses low-level BLE handshake/retry states (`connecting`, `discovering`,
/// `subscribing`, `initializing`, `synchronizing`, `failed`).
public enum OpenMcpConnectionStatus: String, Codable, Equatable, Hashable, Sendable {
    case ready = "ready"
    case asleep = "asleep"
    case offline = "offline"
    case disconnected = "disconnected"
    case unsupported = "unsupported"

    public var wire: String { rawValue }

    public var legacyState: String {
        switch self {
        case .ready: return "READY"
        case .asleep: return "ASLEEP"
        case .offline: return "OFFLINE"
        case .disconnected: return "DISCONNECTED"
        case .unsupported: return "UNSUPPORTED"
        }
    }

    public var isOnline: Bool {
        self == .ready || self == .asleep
    }
}

/// Pure Swift, deterministic MCP output-side normalizer for coffee machine & scale connection states,
/// 10s offline debounce, instant manual disconnect convergence, 15s `ASLEEP`/`OFFLINE` silence disambiguation,
/// structured `CoffeeAlarmCatalog` alarm decoding, and fresh-`0x40`-only `alarm.raised`/`alarm.cleared` events.
///
/// Strictly NEVER mutates underlying BLE / `DeviceSession` state machines and NEVER emits spurious
/// `alarm.cleared` events during `0x80` extraction frames.
public struct OpenMcpDeviceStateNormalizer: Sendable {
    public static let defaultOfflineDebounceMs: Int64 = 10_000
    public static let defaultStaleTelemetryMs: Int64 = 15_000

    public struct RawInput: Equatable, Sendable {
        public let coffeeState: DeviceState
        public let coffeeFrame: HoyiMessage?
        public let coffeeAtMs: Int64?
        public let alarmBits: UInt16?
        public let alarmAtMs: Int64?
        public let scaleState: DeviceState
        public let scaleObservation: ScaleObservation?
        public let coffeeManualDisconnect: Bool
        public let scaleManualDisconnect: Bool

        public init(
            coffeeState: DeviceState = .disconnected,
            coffeeFrame: HoyiMessage? = nil,
            coffeeAtMs: Int64? = nil,
            alarmBits: UInt16? = nil,
            alarmAtMs: Int64? = nil,
            scaleState: DeviceState = .disconnected,
            scaleObservation: ScaleObservation? = nil,
            coffeeManualDisconnect: Bool = false,
            scaleManualDisconnect: Bool = false
        ) {
            self.coffeeState = coffeeState
            self.coffeeFrame = coffeeFrame
            self.coffeeAtMs = coffeeAtMs
            self.alarmBits = alarmBits
            self.alarmAtMs = alarmAtMs
            self.scaleState = scaleState
            self.scaleObservation = scaleObservation
            self.coffeeManualDisconnect = coffeeManualDisconnect
            self.scaleManualDisconnect = scaleManualDisconnect
        }
    }

    public struct AlarmSnapshot: Equatable, Sendable {
        public let alarmBits: UInt16?
        public let alarmHex: String?
        public let alarmFresh: Bool
        public let alarmAgeMs: Int64?
        public let alarmBlocking: Bool
        public let alarms: [CoffeeAlarm]
        public let activeBlockingAlarms: [String]

        public init(
            alarmBits: UInt16?,
            alarmHex: String?,
            alarmFresh: Bool,
            alarmAgeMs: Int64?,
            alarmBlocking: Bool,
            alarms: [CoffeeAlarm],
            activeBlockingAlarms: [String]
        ) {
            self.alarmBits = alarmBits
            self.alarmHex = alarmHex
            self.alarmFresh = alarmFresh
            self.alarmAgeMs = alarmAgeMs
            self.alarmBlocking = alarmBlocking
            self.alarms = alarms
            self.activeBlockingAlarms = activeBlockingAlarms
        }

        public func jsonFields() -> [String: OpenMcpJSONValue] {
            [
                "alarmBits": alarmBits.map { .int(Int64($0)) } ?? .null,
                "alarmHex": alarmHex.map(OpenMcpJSONValue.string) ?? .null,
                "alarmFresh": .bool(alarmFresh),
                "alarmAgeMs": alarmAgeMs.map(OpenMcpJSONValue.int) ?? .null,
                "alarmBlocking": .bool(alarmBlocking),
                "alarms": .array(alarms.map(OpenMcpDeviceStateNormalizer.alarmToJSON)),
                "activeBlockingAlarms": .array(activeBlockingAlarms.map(OpenMcpJSONValue.string)),
            ]
        }
    }

    public struct NormalizedCoffee: Equatable, Sendable {
        public let status: OpenMcpConnectionStatus
        public let connectionState: String
        public let telemetryFresh: Bool
        public let telemetryAgeMs: Int64?
        public let sleepState: String
        public let asleep: Bool?
        public let alarms: AlarmSnapshot

        public init(
            status: OpenMcpConnectionStatus,
            connectionState: String,
            telemetryFresh: Bool,
            telemetryAgeMs: Int64?,
            sleepState: String,
            asleep: Bool?,
            alarms: AlarmSnapshot
        ) {
            self.status = status
            self.connectionState = connectionState
            self.telemetryFresh = telemetryFresh
            self.telemetryAgeMs = telemetryAgeMs
            self.sleepState = sleepState
            self.asleep = asleep
            self.alarms = alarms
        }
    }

    public struct NormalizedScale: Equatable, Sendable {
        public let status: OpenMcpConnectionStatus
        public let connectionState: String
        public let telemetryFresh: Bool
        public let telemetryAgeMs: Int64?

        public init(
            status: OpenMcpConnectionStatus,
            connectionState: String,
            telemetryFresh: Bool,
            telemetryAgeMs: Int64?
        ) {
            self.status = status
            self.connectionState = connectionState
            self.telemetryFresh = telemetryFresh
            self.telemetryAgeMs = telemetryAgeMs
        }
    }

    public struct NormalizedView: Equatable, Sendable {
        public let coffee: NormalizedCoffee
        public let scale: NormalizedScale

        public init(coffee: NormalizedCoffee, scale: NormalizedScale) {
            self.coffee = coffee
            self.scale = scale
        }
    }

    public struct EmittedEvent: Equatable, Sendable {
        public let type: String
        public let occurredAtMs: Int64
        public let summary: OpenMcpJSONValue

        public init(type: String, occurredAtMs: Int64, summary: OpenMcpJSONValue) {
            self.type = type
            self.occurredAtMs = occurredAtMs
            self.summary = summary
        }
    }

    public struct ObservationResult: Equatable, Sendable {
        public let view: NormalizedView
        public let events: [EmittedEvent]
        public let semanticChanged: Bool
        public let nextDeadlineMonotonicMs: Int64?

        public init(
            view: NormalizedView,
            events: [EmittedEvent],
            semanticChanged: Bool,
            nextDeadlineMonotonicMs: Int64?
        ) {
            self.view = view
            self.events = events
            self.semanticChanged = semanticChanged
            self.nextDeadlineMonotonicMs = nextDeadlineMonotonicMs
        }
    }

    public let offlineDebounceMs: Int64
    public let staleTelemetryMs: Int64
    private let monotonicClockMs: @Sendable () -> Int64
    private let wallClockMs: @Sendable () -> Int64

    private var lastInput: RawInput?
    private var coffeeStatus: OpenMcpConnectionStatus = .disconnected
    private var coffeeLegacyState: String = OpenMcpConnectionStatus.disconnected.legacyState
    private var coffeeOfflinePendingSinceMs: Int64?
    private var coffeeReadyWithoutTelemetrySinceMs: Int64?
    private var coffeeLastKnownAsleep: Bool = false
    private var activeAlarmBits: UInt16 = 0

    private var scaleStatus: OpenMcpConnectionStatus = .disconnected
    private var scaleLegacyState: String = OpenMcpConnectionStatus.disconnected.legacyState
    private var scaleOfflinePendingSinceMs: Int64?
    private var scaleReadyWithoutTelemetrySinceMs: Int64?

    private var lastSemanticSignature: String?

    public init(
        offlineDebounceMs: Int64 = defaultOfflineDebounceMs,
        staleTelemetryMs: Int64 = defaultStaleTelemetryMs,
        monotonicClockMs: @escaping @Sendable () -> Int64 = Self.defaultMonotonicMs,
        wallClockMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.offlineDebounceMs = max(0, offlineDebounceMs)
        self.staleTelemetryMs = max(TelemetryFreshness.defaultMaxAgeMs, staleTelemetryMs)
        self.monotonicClockMs = monotonicClockMs
        self.wallClockMs = wallClockMs
    }

    public mutating func observe(
        _ input: RawInput,
        nowMonotonicMs: Int64? = nil,
        nowEpochMs: Int64? = nil
    ) -> ObservationResult {
        lastInput = input
        return evaluate(
            input: input,
            nowMono: nowMonotonicMs ?? monotonicClockMs(),
            nowEpoch: nowEpochMs ?? wallClockMs()
        )
    }

    /// Re-evaluates the latest observed input against the current clock (for debounce / staleness deadlines).
    public mutating func tick(
        nowMonotonicMs: Int64? = nil,
        nowEpochMs: Int64? = nil
    ) -> ObservationResult? {
        guard let lastInput else { return nil }
        return evaluate(
            input: lastInput,
            nowMono: nowMonotonicMs ?? monotonicClockMs(),
            nowEpoch: nowEpochMs ?? wallClockMs()
        )
    }

    public func nextDeadlineMonotonicMs(nowMonotonicMs: Int64? = nil) -> Int64? {
        computeNextDeadline(input: lastInput, nowMono: nowMonotonicMs ?? monotonicClockMs())
    }

    public mutating func reset() {
        lastInput = nil
        coffeeStatus = .disconnected
        coffeeLegacyState = OpenMcpConnectionStatus.disconnected.legacyState
        coffeeOfflinePendingSinceMs = nil
        coffeeReadyWithoutTelemetrySinceMs = nil
        coffeeLastKnownAsleep = false
        activeAlarmBits = 0
        scaleStatus = .disconnected
        scaleLegacyState = OpenMcpConnectionStatus.disconnected.legacyState
        scaleOfflinePendingSinceMs = nil
        scaleReadyWithoutTelemetrySinceMs = nil
        lastSemanticSignature = nil
    }

    // MARK: - Core Evaluation

    private mutating func evaluate(
        input: RawInput,
        nowMono: Int64,
        nowEpoch: Int64
    ) -> ObservationResult {
        var events: [EmittedEvent] = []
        let coffee = evaluateCoffee(input: input, nowMono: nowMono, nowEpoch: nowEpoch, events: &events)
        let scale = evaluateScale(input: input, nowMono: nowMono, nowEpoch: nowEpoch, events: &events)

        // Alarm diffing strictly requires a fresh 0x40 IdleTelemetry frame while coffee is READY.
        // During 0x80 extraction frames, alarm diffing is skipped so spurious alarm.cleared is NEVER emitted.
        if case .idle(let idleFrame) = input.coffeeFrame,
           coffee.alarms.alarmFresh,
           let rawBits = coffee.alarms.alarmBits ?? Optional(idleFrame.alarmBits) {
            let currentMask = rawBits & CoffeeAlarmCatalog.wireMask
            let raisedMask = currentMask & ~activeAlarmBits
            let clearedMask = activeAlarmBits & ~currentMask
            if raisedMask != 0 {
                for alarm in CoffeeAlarmCatalog.decode(raisedMask, rawBitsForUnknownBit: currentMask) {
                    events.append(EmittedEvent(
                        type: OpenMcpProtocol.eventAlarmRaised,
                        occurredAtMs: nowEpoch,
                        summary: Self.alarmEventSummary(alarm, currentAlarmBits: currentMask)
                    ))
                }
            }
            if clearedMask != 0 {
                for alarm in CoffeeAlarmCatalog.decode(clearedMask, rawBitsForUnknownBit: activeAlarmBits) {
                    events.append(EmittedEvent(
                        type: OpenMcpProtocol.eventAlarmCleared,
                        occurredAtMs: nowEpoch,
                        summary: Self.alarmEventSummary(alarm, currentAlarmBits: currentMask)
                    ))
                }
            }
            activeAlarmBits = currentMask
        }

        let view = NormalizedView(coffee: coffee, scale: scale)
        let sig = "\(coffee.status.wire):\(coffee.connectionState):\(coffee.sleepState):\(coffee.alarms.alarmBits.map(String.init) ?? "nil"):\(coffee.alarms.alarmFresh)|\(scale.status.wire):\(scale.connectionState)"
        let semanticChanged = (lastSemanticSignature != nil && lastSemanticSignature != sig)
        lastSemanticSignature = sig

        return ObservationResult(
            view: view,
            events: events,
            semanticChanged: semanticChanged,
            nextDeadlineMonotonicMs: computeNextDeadline(input: input, nowMono: nowMono)
        )
    }

    private mutating func evaluateCoffee(
        input: RawInput,
        nowMono: Int64,
        nowEpoch: Int64,
        events: inout [EmittedEvent]
    ) -> NormalizedCoffee {
        let freshFrame: HoyiMessage? = (input.coffeeState == .ready
            && TelemetryFreshness.isFresh(atMs: input.coffeeAtMs, nowMs: nowMono))
            ? input.coffeeFrame
            : nil
        let ageMs = Self.monotonicAge(atMs: input.coffeeAtMs, nowMono: nowMono)
        let effectiveAlarmBits: UInt16?
        if case .idle(let idle) = input.coffeeFrame {
            effectiveAlarmBits = input.alarmBits ?? idle.alarmBits
        } else {
            effectiveAlarmBits = input.alarmBits
        }
        let effectiveAlarmAtMs: Int64?
        if case .idle = input.coffeeFrame {
            effectiveAlarmAtMs = input.alarmAtMs ?? input.coffeeAtMs
        } else {
            effectiveAlarmAtMs = input.alarmAtMs
        }
        let alarms = Self.buildAlarmSnapshot(
            coffeeState: input.coffeeState,
            rawAlarmBits: effectiveAlarmBits,
            alarmAtMs: effectiveAlarmAtMs,
            nowMono: nowMono
        )
        let prevStatus = coffeeStatus

        switch input.coffeeState {
        case .ready:
            coffeeOfflinePendingSinceMs = nil
            switch input.coffeeFrame {
            case .idle(let idle):
                coffeeLastKnownAsleep = (idle.sleepStateRaw == 1)
            case .extraction:
                coffeeLastKnownAsleep = false
            default:
                break
            }
            if input.coffeeAtMs != nil {
                coffeeReadyWithoutTelemetrySinceMs = nil
            } else if coffeeReadyWithoutTelemetrySinceMs == nil {
                coffeeReadyWithoutTelemetrySinceMs = nowMono
            }
            let staleBeyondCutoff = (ageMs != nil && ageMs! > staleTelemetryMs)
                || (ageMs == nil && coffeeReadyWithoutTelemetrySinceMs != nil
                    && (nowMono - coffeeReadyWithoutTelemetrySinceMs!) > staleTelemetryMs)

            if coffeeLastKnownAsleep {
                coffeeStatus = .asleep
                coffeeLegacyState = staleBeyondCutoff
                    ? OpenMcpConnectionStatus.asleep.legacyState
                    : OpenMcpConnectionStatus.ready.legacyState
                if !prevStatus.isOnline {
                    events.append(Self.deviceOnlineEvent(
                        device: "coffee",
                        status: coffeeStatus,
                        previousStatus: prevStatus,
                        sleepState: "asleep",
                        asleep: true,
                        occurredAtMs: nowEpoch
                    ))
                }
                return NormalizedCoffee(
                    status: coffeeStatus,
                    connectionState: coffeeLegacyState,
                    telemetryFresh: freshFrame != nil,
                    telemetryAgeMs: ageMs,
                    sleepState: "asleep",
                    asleep: true,
                    alarms: alarms
                )
            }

            if staleBeyondCutoff {
                coffeeStatus = .offline
                coffeeLegacyState = OpenMcpConnectionStatus.offline.legacyState
                if prevStatus.isOnline {
                    activeAlarmBits = 0
                    events.append(Self.deviceOfflineEvent(
                        device: "coffee",
                        status: coffeeStatus,
                        previousStatus: prevStatus,
                        reason: "telemetry_stale",
                        telemetryAgeMs: ageMs,
                        occurredAtMs: nowEpoch
                    ))
                }
                return NormalizedCoffee(
                    status: coffeeStatus,
                    connectionState: coffeeLegacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: ageMs,
                    sleepState: "unknown",
                    asleep: nil,
                    alarms: alarms
                )
            }

            let (sleepState, asleep) = Self.freshSleepFields(freshFrame)
            coffeeStatus = .ready
            coffeeLegacyState = OpenMcpConnectionStatus.ready.legacyState
            if !prevStatus.isOnline {
                events.append(Self.deviceOnlineEvent(
                    device: "coffee",
                    status: coffeeStatus,
                    previousStatus: prevStatus,
                    sleepState: sleepState,
                    asleep: asleep,
                    occurredAtMs: nowEpoch
                ))
            }
            return NormalizedCoffee(
                status: coffeeStatus,
                connectionState: coffeeLegacyState,
                telemetryFresh: freshFrame != nil,
                telemetryAgeMs: ageMs,
                sleepState: sleepState,
                asleep: asleep,
                alarms: alarms
            )

        case .unsupported:
            coffeeOfflinePendingSinceMs = nil
            coffeeReadyWithoutTelemetrySinceMs = nil
            coffeeLastKnownAsleep = false
            coffeeStatus = .unsupported
            coffeeLegacyState = OpenMcpConnectionStatus.unsupported.legacyState
            if prevStatus.isOnline {
                activeAlarmBits = 0
                events.append(Self.deviceOfflineEvent(
                    device: "coffee",
                    status: coffeeStatus,
                    previousStatus: prevStatus,
                    reason: "unsupported",
                    telemetryAgeMs: ageMs,
                    occurredAtMs: nowEpoch
                ))
            }
            return NormalizedCoffee(
                status: coffeeStatus,
                connectionState: coffeeLegacyState,
                telemetryFresh: false,
                telemetryAgeMs: ageMs,
                sleepState: "unknown",
                asleep: nil,
                alarms: alarms
            )

        default:
            coffeeReadyWithoutTelemetrySinceMs = nil
            if input.coffeeManualDisconnect && input.coffeeState == .disconnected {
                coffeeOfflinePendingSinceMs = nil
                coffeeLastKnownAsleep = false
                coffeeStatus = .disconnected
                coffeeLegacyState = OpenMcpConnectionStatus.disconnected.legacyState
                if prevStatus.isOnline {
                    activeAlarmBits = 0
                    events.append(Self.deviceOfflineEvent(
                        device: "coffee",
                        status: coffeeStatus,
                        previousStatus: prevStatus,
                        reason: "disconnected",
                        telemetryAgeMs: ageMs,
                        occurredAtMs: nowEpoch
                    ))
                }
                return NormalizedCoffee(
                    status: coffeeStatus,
                    connectionState: coffeeLegacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: ageMs,
                    sleepState: "unknown",
                    asleep: nil,
                    alarms: alarms
                )
            }

            if prevStatus.isOnline {
                let pendingSince: Int64
                if let existing = coffeeOfflinePendingSinceMs {
                    pendingSince = existing
                } else {
                    coffeeOfflinePendingSinceMs = nowMono
                    pendingSince = nowMono
                }
                if nowMono - pendingSince < offlineDebounceMs {
                    let holdSleepState = (coffeeStatus == .asleep) ? "asleep" : "unknown"
                    let holdAsleep: Bool? = (coffeeStatus == .asleep) ? true : nil
                    return NormalizedCoffee(
                        status: coffeeStatus,
                        connectionState: coffeeLegacyState,
                        telemetryFresh: false,
                        telemetryAgeMs: ageMs,
                        sleepState: holdSleepState,
                        asleep: holdAsleep,
                        alarms: alarms
                    )
                }
                coffeeOfflinePendingSinceMs = nil
                coffeeLastKnownAsleep = false
                coffeeStatus = .offline
                coffeeLegacyState = OpenMcpConnectionStatus.offline.legacyState
                activeAlarmBits = 0
                events.append(Self.deviceOfflineEvent(
                    device: "coffee",
                    status: coffeeStatus,
                    previousStatus: prevStatus,
                    reason: "connection_lost",
                    telemetryAgeMs: ageMs,
                    occurredAtMs: nowEpoch
                ))
                return NormalizedCoffee(
                    status: coffeeStatus,
                    connectionState: coffeeLegacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: ageMs,
                    sleepState: "unknown",
                    asleep: nil,
                    alarms: alarms
                )
            }

            coffeeOfflinePendingSinceMs = nil
            coffeeLastKnownAsleep = false
            if coffeeStatus == .unsupported {
                coffeeStatus = .disconnected
                coffeeLegacyState = OpenMcpConnectionStatus.disconnected.legacyState
            }
            return NormalizedCoffee(
                status: coffeeStatus,
                connectionState: coffeeLegacyState,
                telemetryFresh: false,
                telemetryAgeMs: ageMs,
                sleepState: "unknown",
                asleep: nil,
                alarms: alarms
            )
        }
    }

    private mutating func evaluateScale(
        input: RawInput,
        nowMono: Int64,
        nowEpoch: Int64,
        events: inout [EmittedEvent]
    ) -> NormalizedScale {
        let scaleAt = input.scaleObservation?.receivedAtMs
        let freshScale = (input.scaleState == .ready
            && input.scaleObservation != nil
            && TelemetryFreshness.isFresh(atMs: scaleAt, nowMs: nowMono))
        let ageMs = Self.monotonicAge(atMs: scaleAt, nowMono: nowMono)
        let prevStatus = scaleStatus

        switch input.scaleState {
        case .ready:
            scaleOfflinePendingSinceMs = nil
            if scaleAt != nil {
                scaleReadyWithoutTelemetrySinceMs = nil
            } else if scaleReadyWithoutTelemetrySinceMs == nil {
                scaleReadyWithoutTelemetrySinceMs = nowMono
            }
            let staleBeyondCutoff = (ageMs != nil && ageMs! > staleTelemetryMs)
                || (ageMs == nil && scaleReadyWithoutTelemetrySinceMs != nil
                    && (nowMono - scaleReadyWithoutTelemetrySinceMs!) > staleTelemetryMs)

            if staleBeyondCutoff {
                scaleStatus = .offline
                scaleLegacyState = OpenMcpConnectionStatus.offline.legacyState
                if prevStatus.isOnline {
                    events.append(Self.deviceOfflineEvent(
                        device: "scale",
                        status: scaleStatus,
                        previousStatus: prevStatus,
                        reason: "telemetry_stale",
                        telemetryAgeMs: ageMs,
                        occurredAtMs: nowEpoch
                    ))
                }
                return NormalizedScale(
                    status: scaleStatus,
                    connectionState: scaleLegacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: ageMs
                )
            }

            scaleStatus = .ready
            scaleLegacyState = OpenMcpConnectionStatus.ready.legacyState
            if !prevStatus.isOnline {
                events.append(Self.deviceOnlineEvent(
                    device: "scale",
                    status: scaleStatus,
                    previousStatus: prevStatus,
                    sleepState: nil,
                    asleep: nil,
                    occurredAtMs: nowEpoch
                ))
            }
            return NormalizedScale(
                status: scaleStatus,
                connectionState: scaleLegacyState,
                telemetryFresh: freshScale,
                telemetryAgeMs: ageMs
            )

        case .unsupported:
            scaleOfflinePendingSinceMs = nil
            scaleReadyWithoutTelemetrySinceMs = nil
            scaleStatus = .unsupported
            scaleLegacyState = OpenMcpConnectionStatus.unsupported.legacyState
            if prevStatus.isOnline {
                events.append(Self.deviceOfflineEvent(
                    device: "scale",
                    status: scaleStatus,
                    previousStatus: prevStatus,
                    reason: "unsupported",
                    telemetryAgeMs: ageMs,
                    occurredAtMs: nowEpoch
                ))
            }
            return NormalizedScale(
                status: scaleStatus,
                connectionState: scaleLegacyState,
                telemetryFresh: false,
                telemetryAgeMs: ageMs
            )

        default:
            scaleReadyWithoutTelemetrySinceMs = nil
            if input.scaleManualDisconnect && input.scaleState == .disconnected {
                scaleOfflinePendingSinceMs = nil
                scaleStatus = .disconnected
                scaleLegacyState = OpenMcpConnectionStatus.disconnected.legacyState
                if prevStatus.isOnline {
                    events.append(Self.deviceOfflineEvent(
                        device: "scale",
                        status: scaleStatus,
                        previousStatus: prevStatus,
                        reason: "disconnected",
                        telemetryAgeMs: ageMs,
                        occurredAtMs: nowEpoch
                    ))
                }
                return NormalizedScale(
                    status: scaleStatus,
                    connectionState: scaleLegacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: ageMs
                )
            }

            if prevStatus.isOnline {
                let pendingSince: Int64
                if let existing = scaleOfflinePendingSinceMs {
                    pendingSince = existing
                } else {
                    scaleOfflinePendingSinceMs = nowMono
                    pendingSince = nowMono
                }
                if nowMono - pendingSince < offlineDebounceMs {
                    return NormalizedScale(
                        status: scaleStatus,
                        connectionState: scaleLegacyState,
                        telemetryFresh: false,
                        telemetryAgeMs: ageMs
                    )
                }
                scaleOfflinePendingSinceMs = nil
                scaleStatus = .offline
                scaleLegacyState = OpenMcpConnectionStatus.offline.legacyState
                events.append(Self.deviceOfflineEvent(
                    device: "scale",
                    status: scaleStatus,
                    previousStatus: prevStatus,
                    reason: "connection_lost",
                    telemetryAgeMs: ageMs,
                    occurredAtMs: nowEpoch
                ))
                return NormalizedScale(
                    status: scaleStatus,
                    connectionState: scaleLegacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: ageMs
                )
            }

            scaleOfflinePendingSinceMs = nil
            if scaleStatus == .unsupported {
                scaleStatus = .disconnected
                scaleLegacyState = OpenMcpConnectionStatus.disconnected.legacyState
            }
            return NormalizedScale(
                status: scaleStatus,
                connectionState: scaleLegacyState,
                telemetryFresh: false,
                telemetryAgeMs: ageMs
            )
        }
    }

    private func computeNextDeadline(input: RawInput?, nowMono: Int64) -> Int64? {
        guard let input else { return nil }
        var earliest: Int64?
        func consider(_ candidate: Int64?) {
            guard let candidate else { return }
            if let existing = earliest {
                if candidate < existing { earliest = candidate }
            } else {
                earliest = candidate
            }
        }

        if let coffeePending = coffeeOfflinePendingSinceMs {
            consider(coffeePending + offlineDebounceMs)
        } else if input.coffeeState == .ready,
                  (coffeeStatus == .ready || (coffeeStatus == .asleep && coffeeLegacyState == OpenMcpConnectionStatus.ready.legacyState)) {
            if let base = input.coffeeAtMs ?? coffeeReadyWithoutTelemetrySinceMs {
                let cutoff = base + staleTelemetryMs + 1
                if cutoff > nowMono { consider(cutoff) }
            }
        }

        if let scalePending = scaleOfflinePendingSinceMs {
            consider(scalePending + offlineDebounceMs)
        } else if input.scaleState == .ready && scaleStatus == .ready {
            if let base = input.scaleObservation?.receivedAtMs ?? scaleReadyWithoutTelemetrySinceMs {
                let cutoff = base + staleTelemetryMs + 1
                if cutoff > nowMono { consider(cutoff) }
            }
        }

        return earliest
    }

    // MARK: - Stateless Normalization & Shared Alarm Helpers

    public static func normalizeStateless(
        _ input: RawInput,
        nowMonotonicMs: Int64,
        staleTelemetryMs: Int64 = defaultStaleTelemetryMs
    ) -> NormalizedView {
        let freshCoffee: HoyiMessage? = (input.coffeeState == .ready
            && TelemetryFreshness.isFresh(atMs: input.coffeeAtMs, nowMs: nowMonotonicMs))
            ? input.coffeeFrame
            : nil
        let coffeeAgeMs = monotonicAge(atMs: input.coffeeAtMs, nowMono: nowMonotonicMs)
        let effectiveAlarmBits: UInt16? = {
            if case .idle(let idle) = input.coffeeFrame { return input.alarmBits ?? idle.alarmBits }
            return input.alarmBits
        }()
        let effectiveAlarmAtMs: Int64? = {
            if case .idle = input.coffeeFrame { return input.alarmAtMs ?? input.coffeeAtMs }
            return input.alarmAtMs
        }()
        let alarms = buildAlarmSnapshot(
            coffeeState: input.coffeeState,
            rawAlarmBits: effectiveAlarmBits,
            alarmAtMs: effectiveAlarmAtMs,
            nowMono: nowMonotonicMs
        )

        let coffee: NormalizedCoffee
        switch input.coffeeState {
        case .ready:
            let lastAsleep: Bool
            if case .idle(let idle) = input.coffeeFrame {
                lastAsleep = (idle.sleepStateRaw == 1)
            } else {
                lastAsleep = false
            }
            let staleBeyondCutoff = (coffeeAgeMs == nil || coffeeAgeMs! > staleTelemetryMs)
            if lastAsleep {
                coffee = NormalizedCoffee(
                    status: .asleep,
                    connectionState: staleBeyondCutoff
                        ? OpenMcpConnectionStatus.asleep.legacyState
                        : OpenMcpConnectionStatus.ready.legacyState,
                    telemetryFresh: freshCoffee != nil,
                    telemetryAgeMs: coffeeAgeMs,
                    sleepState: "asleep",
                    asleep: true,
                    alarms: alarms
                )
            } else if staleBeyondCutoff {
                coffee = NormalizedCoffee(
                    status: .offline,
                    connectionState: OpenMcpConnectionStatus.offline.legacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: coffeeAgeMs,
                    sleepState: "unknown",
                    asleep: nil,
                    alarms: alarms
                )
            } else {
                let (sleepState, asleep) = freshSleepFields(freshCoffee)
                coffee = NormalizedCoffee(
                    status: .ready,
                    connectionState: OpenMcpConnectionStatus.ready.legacyState,
                    telemetryFresh: freshCoffee != nil,
                    telemetryAgeMs: coffeeAgeMs,
                    sleepState: sleepState,
                    asleep: asleep,
                    alarms: alarms
                )
            }
        case .disconnected:
            coffee = NormalizedCoffee(
                status: .disconnected,
                connectionState: OpenMcpConnectionStatus.disconnected.legacyState,
                telemetryFresh: false,
                telemetryAgeMs: coffeeAgeMs,
                sleepState: "unknown",
                asleep: nil,
                alarms: alarms
            )
        case .unsupported:
            coffee = NormalizedCoffee(
                status: .unsupported,
                connectionState: OpenMcpConnectionStatus.unsupported.legacyState,
                telemetryFresh: false,
                telemetryAgeMs: coffeeAgeMs,
                sleepState: "unknown",
                asleep: nil,
                alarms: alarms
            )
        default:
            coffee = NormalizedCoffee(
                status: .offline,
                connectionState: OpenMcpConnectionStatus.offline.legacyState,
                telemetryFresh: false,
                telemetryAgeMs: coffeeAgeMs,
                sleepState: "unknown",
                asleep: nil,
                alarms: alarms
            )
        }

        let scaleAt = input.scaleObservation?.receivedAtMs
        let freshScale = (input.scaleState == .ready
            && input.scaleObservation != nil
            && TelemetryFreshness.isFresh(atMs: scaleAt, nowMs: nowMonotonicMs))
        let scaleAgeMs = monotonicAge(atMs: scaleAt, nowMono: nowMonotonicMs)

        let scale: NormalizedScale
        switch input.scaleState {
        case .ready:
            let staleBeyondCutoff = (scaleAgeMs == nil || scaleAgeMs! > staleTelemetryMs)
            if staleBeyondCutoff {
                scale = NormalizedScale(
                    status: .offline,
                    connectionState: OpenMcpConnectionStatus.offline.legacyState,
                    telemetryFresh: false,
                    telemetryAgeMs: scaleAgeMs
                )
            } else {
                scale = NormalizedScale(
                    status: .ready,
                    connectionState: OpenMcpConnectionStatus.ready.legacyState,
                    telemetryFresh: freshScale,
                    telemetryAgeMs: scaleAgeMs
                )
            }
        case .disconnected:
            scale = NormalizedScale(
                status: .disconnected,
                connectionState: OpenMcpConnectionStatus.disconnected.legacyState,
                telemetryFresh: false,
                telemetryAgeMs: scaleAgeMs
            )
        case .unsupported:
            scale = NormalizedScale(
                status: .unsupported,
                connectionState: OpenMcpConnectionStatus.unsupported.legacyState,
                telemetryFresh: false,
                telemetryAgeMs: scaleAgeMs
            )
        default:
            scale = NormalizedScale(
                status: .offline,
                connectionState: OpenMcpConnectionStatus.offline.legacyState,
                telemetryFresh: false,
                telemetryAgeMs: scaleAgeMs
            )
        }

        return NormalizedView(coffee: coffee, scale: scale)
    }

    public static func buildAlarmSnapshot(
        coffeeState: DeviceState,
        rawAlarmBits: UInt16?,
        alarmAtMs: Int64?,
        nowMono: Int64
    ) -> AlarmSnapshot {
        let bits = rawAlarmBits.map { $0 & CoffeeAlarmCatalog.wireMask }
        let hex = bits.map(CoffeeAlarmCatalog.formatHex)
        let ageMs = monotonicAge(atMs: alarmAtMs, nowMono: nowMono)
        let fresh = (coffeeState == .ready)
            && bits != nil
            && TelemetryFreshness.isFresh(atMs: alarmAtMs, nowMs: nowMono)
        let decoded = bits.map { CoffeeAlarmCatalog.decode($0) } ?? []
        let blocking = fresh && (bits.map { !CoffeeAlarmPolicy.permitsNewControl($0) } ?? false)
        let activeBlockingCodes = fresh ? decoded.filter(\.blocking).map(\.code) : []
        return AlarmSnapshot(
            alarmBits: bits,
            alarmHex: hex,
            alarmFresh: fresh,
            alarmAgeMs: ageMs,
            alarmBlocking: blocking,
            alarms: decoded,
            activeBlockingAlarms: activeBlockingCodes
        )
    }

    public static func alarmToJSON(_ alarm: CoffeeAlarm) -> OpenMcpJSONValue {
        .object([
            "bit": .int(Int64(alarm.bit)),
            "mask": .int(Int64(alarm.mask)),
            "code": .string(alarm.code),
            "key": .string(alarm.key),
            "blocking": .bool(alarm.blocking),
            "severity": .string(alarm.severity.rawValue),
            "message": .string(alarm.message),
            "localizedMessage": .string(alarm.localizedMessage),
        ])
    }

    public static func monotonicAge(atMs: Int64?, nowMono: Int64) -> Int64? {
        guard let atMs, atMs >= 0, nowMono >= atMs else { return nil }
        return nowMono - atMs
    }

    public static func freshSleepFields(_ freshFrame: HoyiMessage?) -> (sleepState: String, asleep: Bool?) {
        switch freshFrame {
        case .idle(let idle):
            switch idle.sleepStateRaw {
            case 0: return ("awake", false)
            case 1: return ("asleep", true)
            default: return ("unknown", nil)
            }
        case .extraction:
            return ("awake", false)
        default:
            return ("unknown", nil)
        }
    }

    private static func deviceOnlineEvent(
        device: String,
        status: OpenMcpConnectionStatus,
        previousStatus: OpenMcpConnectionStatus,
        sleepState: String?,
        asleep: Bool?,
        occurredAtMs: Int64
    ) -> EmittedEvent {
        let msgEn: String
        let msgZh: String
        if device == "coffee" && status == .asleep {
            msgEn = "Coffee machine is online (asleep)"
            msgZh = "咖啡机已上线（休眠中）"
        } else if device == "coffee" {
            msgEn = "Coffee machine is online (ready)"
            msgZh = "咖啡机已上线（就绪）"
        } else {
            msgEn = "Bluetooth scale is online"
            msgZh = "蓝牙电子秤已上线"
        }
        var fields: [String: OpenMcpJSONValue] = [
            "device": .string(device),
            "status": .string(status.wire),
            "previousStatus": .string(previousStatus.wire),
            "message": .string(msgEn),
            "localizedMessage": .string(msgZh),
        ]
        if device == "coffee" {
            fields["sleepState"] = .string(sleepState ?? "unknown")
            fields["asleep"] = asleep.map(OpenMcpJSONValue.bool) ?? .null
        }
        return EmittedEvent(
            type: OpenMcpProtocol.eventDeviceOnline,
            occurredAtMs: occurredAtMs,
            summary: .object(fields)
        )
    }

    private static func deviceOfflineEvent(
        device: String,
        status: OpenMcpConnectionStatus,
        previousStatus: OpenMcpConnectionStatus,
        reason: String,
        telemetryAgeMs: Int64?,
        occurredAtMs: Int64
    ) -> EmittedEvent {
        let subjectEn = device == "coffee" ? "Coffee machine" : "Bluetooth scale"
        let subjectZh = device == "coffee" ? "咖啡机" : "蓝牙电子秤"
        let msgEn: String
        let msgZh: String
        switch reason {
        case "disconnected":
            msgEn = "\(subjectEn) disconnected"
            msgZh = "\(subjectZh)已断开连接"
        case "telemetry_stale":
            msgEn = "\(subjectEn) is offline (telemetry stale)"
            msgZh = "\(subjectZh)已离线（长时间未收到遥测帧）"
        case "unsupported":
            msgEn = "\(subjectEn) firmware/protocol unsupported"
            msgZh = "\(subjectZh)固件或协议不受支持"
        default:
            msgEn = "\(subjectEn) is offline (connection lost)"
            msgZh = "\(subjectZh)已离线（连接中断）"
        }
        return EmittedEvent(
            type: OpenMcpProtocol.eventDeviceOffline,
            occurredAtMs: occurredAtMs,
            summary: .object([
                "device": .string(device),
                "status": .string(status.wire),
                "previousStatus": .string(previousStatus.wire),
                "reason": .string(reason),
                "telemetryAgeMs": telemetryAgeMs.map(OpenMcpJSONValue.int) ?? .null,
                "message": .string(msgEn),
                "localizedMessage": .string(msgZh),
            ])
        )
    }

    private static func alarmEventSummary(_ alarm: CoffeeAlarm, currentAlarmBits: UInt16) -> OpenMcpJSONValue {
        var fields = alarmToJSON(alarm).objectValue ?? [:]
        fields["device"] = .string("coffee")
        fields["alarmBits"] = .int(Int64(currentAlarmBits))
        fields["alarmHex"] = .string(CoffeeAlarmCatalog.formatHex(currentAlarmBits))
        return .object(fields)
    }

    public static func defaultMonotonicMs() -> Int64 {
        #if canImport(Darwin)
        let ns = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return Int64(ns / 1_000_000)
        #else
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Int64(ts.tv_sec) * 1_000 + Int64(ts.tv_nsec / 1_000_000)
        #endif
    }
}
