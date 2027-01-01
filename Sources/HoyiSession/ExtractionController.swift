import Foundation
import HoyiProtocol

public extension ScaleReadingPolicy {
    static func supportedWeight(_ hundredthsGram: Int) -> Bool {
        isValidWeight(hundredthsGram)
    }

    static func isFresh(
        hundredthsGram: Int,
        atMs: Int64?,
        nowMs: Int64,
        maxAgeMs: Int64 = TelemetryFreshness.defaultMaxAgeMs
    ) -> Bool {
        isValidWeight(hundredthsGram) && TelemetryFreshness.isFresh(atMs: atMs, nowMs: nowMs, maxAgeMs: maxAgeMs)
    }
}

public struct WeightReading: Equatable, Hashable, Sendable {
    public let hundredthsGram: Int
    public let receivedAtMs: Int64

    public init(hundredthsGram: Int, receivedAtMs: Int64) {
        self.hundredthsGram = hundredthsGram
        self.receivedAtMs = receivedAtMs
    }
}

public enum StopReason: String, Equatable, Hashable, Sendable {
    case targetWeight = "TARGET_WEIGHT"
    case stageComplete = "STAGE_COMPLETE"
    case scaleUnavailable = "SCALE_UNAVAILABLE"
    case tareUnconfirmed = "TARE_UNCONFIRMED"
    case startConditionsChanged = "START_CONDITIONS_CHANGED"
    case manual = "MANUAL"
}

/// Target-weight and scale-health stop policy.
/// Caller transmits the returned stop and separately observes device state.
public final class ExtractionPolicy {
    private let maxSampleAgeMs: Int64
    private let minimumBrewMs: Int64

    private var shot: UInt64?
    private var started: Int64 = 0
    private var target: Int = 0
    private var compensation: Int = 0
    private var predictiveStop: PredictiveStopConfiguration = .disabled
    private var rateCalculator = VolumetricRateCalculator()
    private var baseline: Int?
    private var tareAt: Int64 = 0
    private var lastWeightAt: Int64?
    private var machineElapsedSeconds: Int?
    private var machineElapsedAtMs: Int64?
    private var stopIssued: Bool = false

    /// Read-only trigger snapshot captured when `.targetWeight` fires (for post-stop drip learning).
    public private(set) var lastStopTriggerSnapshot: PredictiveStopTriggerSnapshot?

    /// Current sliding-window flow rate in hundredths of a gram per second (`>= 0`).
    public var currentFlowRateHundredthsGramPerSecond: Double {
        rateCalculator.rateHundredthsGramPerSecond()
    }

    public init(maxSampleAgeMs: Int64 = 1_500, minimumBrewMs: Int64 = 7_000) {
        self.maxSampleAgeMs = maxSampleAgeMs
        self.minimumBrewMs = minimumBrewMs
    }

    public func begin(
        id: UInt64,
        targetHundredthsGram: Int,
        compensationHundredthsGram: Int,
        nowMs: Int64,
        predictiveStop: PredictiveStopConfiguration = .disabled
    ) throws {
        guard (0...600_000).contains(targetHundredthsGram) else {
            throw SessionError.invalidArgument("targetHundredthsGram out of range 0...600000")
        }
        guard (-10_000...10_000).contains(compensationHundredthsGram) else {
            throw SessionError.invalidArgument("compensationHundredthsGram out of range -10000...10000")
        }
        guard targetHundredthsGram == 0 || compensationHundredthsGram < targetHundredthsGram else {
            throw SessionError.invalidArgument("compensation must be strictly less than target")
        }
        guard shot == nil else {
            throw SessionError.invalidArgument("previous extraction not ended")
        }
        shot = id
        started = nowMs
        target = targetHundredthsGram
        compensation = compensationHundredthsGram
        self.predictiveStop = predictiveStop
        rateCalculator = VolumetricRateCalculator(windowMs: predictiveStop.windowMs)
        baseline = nil
        tareAt = 0
        lastWeightAt = nil
        machineElapsedSeconds = nil
        machineElapsedAtMs = nil
        stopIssued = false
        lastStopTriggerSnapshot = nil
    }

    public func observeMachineElapsed(id: UInt64, seconds: Int, receivedAtMs: Int64) {
        guard shot == id, !stopIssued, seconds >= 0, receivedAtMs >= started else { return }
        if machineElapsedAtMs == nil || receivedAtMs > machineElapsedAtMs! {
            machineElapsedSeconds = seconds
            machineElapsedAtMs = receivedAtMs
        }
    }

    public func confirmTare(id: UInt64, baselineHundredthsGram: Int, atMs: Int64) throws {
        guard shot == id, !stopIssued, baseline == nil, atMs >= started else { return }
        guard ScaleReadingPolicy.supportedWeight(baselineHundredthsGram) else {
            throw SessionError.invalidArgument("baseline weight outside supported range")
        }
        baseline = baselineHundredthsGram
        tareAt = atMs
        lastWeightAt = atMs
        // Force-clear sliding regression window on tare confirmation to purge any pre-tare residue.
        rateCalculator.reset()
    }

    public func sample(id: UInt64, reading: WeightReading, nowMs: Int64) -> StopReason? {
        guard shot == id, !stopIssued, target != 0, let baseline else { return nil }
        guard ScaleReadingPolicy.isFresh(
            hundredthsGram: reading.hundredthsGram,
            atMs: reading.receivedAtMs,
            nowMs: nowMs,
            maxAgeMs: maxSampleAgeMs
        ) else {
            return nil
        }
        guard reading.receivedAtMs > tareAt else { return nil }
        if let lastWeightAt, reading.receivedAtMs <= lastWeightAt { return nil }
        lastWeightAt = reading.receivedAtMs

        let rawNet = Int64(reading.hundredthsGram) - Int64(baseline)
        rateCalculator.record(
            timestampMs: reading.receivedAtMs,
            netHundredthsGram: Int(clamping: rawNet)
        )
        let currentRate = rateCalculator.rateHundredthsGramPerSecond()
        let predictedAdded = predictiveStop.predictedAddedHundredthsGram(
            rateHundredthsGramPerSecond: currentRate
        )
        let lead: Int64 = predictiveStop.enabled ? Int64(predictedAdded) : Int64(compensation)
        let net = rawNet + lead
        // Prefer fresh machine time; fall back to monotonic wall time if telemetry is stale.
        let freshMachineSeconds: Int?
        if let secs = machineElapsedSeconds,
           let elapsedAt = machineElapsedAtMs,
           elapsedAt <= nowMs,
           (nowMs - elapsedAt) <= maxSampleAgeMs {
            freshMachineSeconds = secs
        } else {
            freshMachineSeconds = nil
        }
        let elapsedEnough: Bool
        if let secs = freshMachineSeconds {
            elapsedEnough = Int64(secs) * 1_000 >= minimumBrewMs
        } else {
            elapsedEnough = (nowMs - started) >= minimumBrewMs
        }
        if elapsedEnough && net >= Int64(target) {
            lastStopTriggerSnapshot = PredictiveStopTriggerSnapshot(
                triggeredAtMs: reading.receivedAtMs,
                targetHundredthsGram: target,
                netAtTriggerHundredthsGram: Int(clamping: rawNet),
                rateHundredthsGramPerSecond: currentRate,
                predictedAddedHundredthsGram: predictiveStop.enabled ? predictedAdded : 0,
                effectiveLagMs: predictiveStop.effectiveLagMs,
                usedPredictiveMode: predictiveStop.enabled
            )
            return issue(.targetWeight)
        }
        return nil
    }

    public func checkHealth(id: UInt64, nowMs: Int64) -> StopReason? {
        guard shot == id, !stopIssued, target != 0 else { return nil }
        if let last = lastWeightAt {
            if nowMs - last > maxSampleAgeMs {
                return issue(.scaleUnavailable)
            }
        } else if nowMs - started > 4_000 {
            return issue(.scaleUnavailable)
        }
        return nil
    }

    public func manualStop(id: UInt64) -> StopReason? {
        guard shot == id, !stopIssued else { return nil }
        return issue(.manual)
    }

    public func end(id: UInt64) {
        if shot == id {
            shot = nil
            rateCalculator.reset()
        }
    }

    private func issue(_ reason: StopReason) -> StopReason {
        stopIssued = true
        return reason
    }
}

/// Product preflight decisions for starting an extraction (all 12 blocking reasons in precedence order).
/// This is not a dispatch permit: firmware, parameters, settings, tare, and durable recovery
/// must still be checked by their respective owners before actual GATT writes.
public enum ExtractionStartGate {
    public enum Block: String, Equatable, Hashable, CaseIterable, Sendable {
        case curveMissing = "CURVE_MISSING"
        case curveUnverified = "CURVE_UNVERIFIED"
        case extractionUnsettled = "EXTRACTION_UNSETTLED"
        case coffeeNotReady = "COFFEE_NOT_READY"
        case downlinkUnresponsive = "DOWNLINK_UNRESPONSIVE"
        case idleNotFresh = "IDLE_NOT_FRESH"
        case asleep = "ASLEEP"
        case sleepUnknown = "SLEEP_UNKNOWN"
        case scaleNotReady = "SCALE_NOT_READY"
        case weightNotFresh = "WEIGHT_NOT_FRESH"
        case scaleControlUnverified = "SCALE_CONTROL_UNVERIFIED"
        case alarm = "ALARM"
    }

    public static func block(
        targetHundredthsGram: Int?,
        validated: Bool,
        coffee: DeviceState,
        coffeeFrame: HoyiMessage?,
        coffeeAt: Int64?,
        scale: DeviceState,
        weightAt: Int64?,
        now: Int64,
        shot: ExtractionState,
        scaleControlValidated: Bool = true,
        downlinkUnresponsive: Bool = false
    ) -> Block? {
        guard let targetHundredthsGram else { return .curveMissing }
        if !validated { return .curveUnverified }
        if DeviceConnectionGate.unsettled(shot) { return .extractionUnsettled }
        if coffee != .ready { return .coffeeNotReady }
        if downlinkUnresponsive { return .downlinkUnresponsive }
        guard case .idle(let idle)? = coffeeFrame,
              TelemetryFreshness.isFresh(atMs: coffeeAt, nowMs: now) else {
            return .idleNotFresh
        }
        if idle.sleepStateRaw == 1 { return .asleep }
        if idle.sleepStateRaw != 0 { return .sleepUnknown }
        if targetHundredthsGram > 0 && scale != .ready { return .scaleNotReady }
        if targetHundredthsGram > 0 && !scaleControlValidated { return .scaleControlUnverified }
        if targetHundredthsGram > 0 && !TelemetryFreshness.isFresh(atMs: weightAt, nowMs: now) {
            return .weightNotFresh
        }
        if !CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits) { return .alarm }
        return nil
    }
}

/// Product ownership permit for starting an extraction; wire/freshness checks remain in `DeviceSession`.
public enum ShotDispatchPermit {
    public struct Context: Equatable, Sendable {
        public let originalAddress: String?
        public let currentAddress: String?
        public let sameHub: Bool
        public let ready: Bool
        public let sameValidatedProfile: Bool
        public let manualShotActive: Bool
        public let ordinaryWriteBusy: Bool
        public let shotPending: Bool
        public let shotAddress: String?
        public let originalMachineIntent: MachineWriteRecoveryState.Record
        public let currentMachineIntent: MachineWriteRecoveryState.Record

        public init(
            originalAddress: String?,
            currentAddress: String?,
            sameHub: Bool,
            ready: Bool,
            sameValidatedProfile: Bool,
            manualShotActive: Bool,
            ordinaryWriteBusy: Bool,
            shotPending: Bool,
            shotAddress: String?,
            originalMachineIntent: MachineWriteRecoveryState.Record,
            currentMachineIntent: MachineWriteRecoveryState.Record
        ) {
            self.originalAddress = originalAddress
            self.currentAddress = currentAddress
            self.sameHub = sameHub
            self.ready = ready
            self.sameValidatedProfile = sameValidatedProfile
            self.manualShotActive = manualShotActive
            self.ordinaryWriteBusy = ordinaryWriteBusy
            self.shotPending = shotPending
            self.shotAddress = shotAddress
            self.originalMachineIntent = originalMachineIntent
            self.currentMachineIntent = currentMachineIntent
        }
    }

    public static func allows(_ context: Context) -> Bool {
        guard let original = context.originalAddress,
              let originalId = DeviceIdentity(parsing: original) else {
            return false
        }
        let intent = context.originalMachineIntent
        let ownsIntent: Bool
        if intent.kind == nil {
            ownsIntent = (intent.address == nil)
        } else {
            ownsIntent = (intent.kind == .brewWait && intent.address == originalId.canonical)
        }
        return ownsIntent
            && context.currentMachineIntent == intent
            && context.sameHub
            && context.ready
            && context.sameValidatedProfile
            && !context.manualShotActive
            && !context.ordinaryWriteBusy
            && context.shotPending
            && context.shotAddress == originalId.canonical
            && originalId.matches(context.currentAddress)
    }
}

/// Advisory safety classification only. No command dispatch or state mutation.
public enum ShotSafetyPolicy {
    public enum Reason: String, Equatable, Hashable, Sendable {
        case unknownAndDisconnected = "UNKNOWN_AND_DISCONNECTED"
        case outcomeUnknown = "OUTCOME_UNKNOWN"
        case activeAndDisconnected = "ACTIVE_AND_DISCONNECTED"
    }

    public static func reason(shot: ExtractionState, coffee: DeviceState) -> Reason? {
        if shot == .outcomeUnknown && coffee != .ready {
            return .unknownAndDisconnected
        }
        if shot == .outcomeUnknown {
            return .outcomeUnknown
        }
        if coffee != .ready && (shot == .starting || shot == .running || shot == .stopRequested) {
            return .activeAndDisconnected
        }
        return nil
    }
}

/// Synchronous `@HoyiSessionActor`-isolated coffee control interface consumed by `ExtractionController`.
@HoyiSessionActor
public protocol CoffeeControl: AnyObject {
    var ready: Bool { get }
    func prepareStart(
        _ parameters: StartParameters,
        allowThermalLeadStart: Bool,
        allowTareIdleJitter: Bool
    ) -> Bool
    func startConditionsValid(_ parameters: StartParameters) -> Bool
    func start(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    )
    func hotSwitch(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    )
    func stop(done: @escaping @HoyiSessionActor (GattOperationResult) -> Void)
}

@HoyiSessionActor
public extension CoffeeControl {
    func prepareStart(_ parameters: StartParameters) -> Bool {
        prepareStart(parameters, allowThermalLeadStart: false, allowTareIdleJitter: false)
    }

    func prepareStart(_ parameters: StartParameters, allowThermalLeadStart: Bool) -> Bool {
        prepareStart(parameters, allowThermalLeadStart: allowThermalLeadStart, allowTareIdleJitter: false)
    }

    func start(_ parameters: StartParameters, done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
        start(parameters, beforeDispatch: { true }, done: done)
    }

    func hotSwitch(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        done(.failed(reason: "hot-switch unsupported by coffee control"))
    }
}

/// Synchronous `@HoyiSessionActor`-isolated scale control interface consumed by `ExtractionController`.
@HoyiSessionActor
public protocol ScaleControl: AnyObject {
    var ready: Bool { get }
    var startAllowed: Bool { get }
    var capabilities: ScaleCapabilities { get }
    func canRetryUnknownTare(readingAtMs: Int64) -> Bool
    func tare(
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    )
    func tareBestEffort(
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    )
}

@HoyiSessionActor
public extension ScaleControl {
    var capabilities: ScaleCapabilities { ScaleCapabilities(weight: false) }
    func canRetryUnknownTare(readingAtMs: Int64) -> Bool { false }
    func tareBestEffort(
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        tare(beforeDispatch: beforeDispatch, done: done)
    }
}

/// `@HoyiSessionActor`-isolated coffee control adapter directly conforming to `CoffeeControl`.
/// Shares the exact isolation domain of `DeviceSession` so start-context validation, queue admission,
/// `beforeDispatch`, and `stopOwner` handoff execute synchronously without `await` reentrancy gaps.
@HoyiSessionActor
public final class CoffeeSessionControl: CoffeeControl {
    private struct StopOwner: Sendable {
        let address: String
        let slot: Int
        let generation: UInt64
    }

    private let session: DeviceSession
    private var stopOwner: StopOwner?
    private var queuedStartOwner: (attemptId: UInt64, owner: StopOwner)?
    private var nextStartAttempt: UInt64 = 0
    private var approvedStart: CoffeeStartContext?

    public private(set) var startAddress: String?

    public nonisolated init(session: DeviceSession) throws {
        guard session.role == .coffee else {
            throw SessionError.invalidArgument("CoffeeSessionControl requires a coffee DeviceSession")
        }
        self.session = session
    }

    public var ready: Bool {
        session.state == .ready
    }

    public func prepareStart(
        _ parameters: StartParameters,
        allowThermalLeadStart: Bool = false,
        allowTareIdleJitter: Bool = false
    ) -> Bool {
        let captured = session.captureStartContext(
            parameters: parameters,
            allowThermalLeadStart: allowThermalLeadStart,
            allowTareIdleJitter: allowTareIdleJitter
        )
        approvedStart = captured
        if let captured {
            startAddress = captured.address
        }
        return captured != nil
    }

    public func startConditionsValid(_ parameters: StartParameters) -> Bool {
        guard let approvedStart else { return false }
        return session.startConditionsValid(parameters: parameters, context: approvedStart)
    }

    public func start(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool = { true },
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        let context = approvedStart
        approvedStart = nil
        guard let context,
              let address = context.address,
              session.startConditionsValid(parameters: parameters, context: context) else {
            done(.failed(reason: "start context not prepared or no longer valid"))
            return
        }
        nextStartAttempt &+= 1
        let attemptId = nextStartAttempt
        let owner = StopOwner(address: address, slot: parameters.slot, generation: context.generation)
        session.startExtraction(
            parameters: parameters,
            context: context,
            beforeDispatch: { (try? beforeDispatch()) ?? false },
            onEnqueued: { [weak self] _ in
                self?.queuedStartOwner = (attemptId, owner)
            },
            onHandoff: { [weak self] _ in
                guard let self else { return }
                self.stopOwner = owner
                if self.queuedStartOwner?.attemptId == attemptId {
                    self.queuedStartOwner = nil
                }
            },
            callback: { [weak self] result in
                if let self, self.queuedStartOwner?.attemptId == attemptId {
                    self.queuedStartOwner = nil
                }
                done(result)
            }
        )
    }

    public func hotSwitch(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool = { true },
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard let owner = queuedStartOwner?.owner ?? stopOwner else {
            done(.failed(reason: "no submitted start owns this hot-switch"))
            return
        }
        session.hotSwitchExtraction(
            parameters: parameters,
            expectedAddress: owner.address,
            expectedGeneration: owner.generation,
            beforeDispatch: { (try? beforeDispatch()) ?? false },
            callback: done
        )
    }

    public func stop(done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
        stop(beforeDispatch: { true }, done: done)
    }

    public func stop(
        beforeDispatch: @escaping @HoyiSessionActor () -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard let owner = queuedStartOwner?.owner ?? stopOwner else {
            done(.failed(reason: "no submitted start owns this stop"))
            return
        }
        session.stopExtraction(
            slot: owner.slot,
            expectedAddress: owner.address,
            beforeDispatch: beforeDispatch,
            callback: done
        )
    }
}

/// `@HoyiSessionActor`-isolated scale control adapter directly conforming to `ScaleControl`.
/// Shares the exact isolation domain of `DeviceSession`, eliminating multi-`await` disconnect races
/// between readiness checks, durable tare persistence, and GATT queue submission.
@HoyiSessionActor
public final class ScaleSessionControl: ScaleControl {
    private let session: DeviceSession
    private let tareState: StandaloneTare
    private let sampleSerial: @HoyiSessionActor () -> UInt64

    public nonisolated init(
        session: DeviceSession,
        tareState: StandaloneTare,
        sampleSerial: @escaping @HoyiSessionActor () -> UInt64
    ) throws {
        guard session.role == .scale else {
            throw SessionError.invalidArgument("ScaleSessionControl requires a scale DeviceSession")
        }
        self.session = session
        self.tareState = tareState
        self.sampleSerial = sampleSerial
    }

    public nonisolated convenience init(
        session: DeviceSession,
        tareStorage: StandaloneTare.Storage = .volatile(),
        clock: @escaping @Sendable () -> Int64,
        sampleSerial: @escaping @HoyiSessionActor () -> UInt64
    ) throws {
        try self.init(
            session: session,
            tareState: StandaloneTare(storage: tareStorage, clock: clock),
            sampleSerial: sampleSerial
        )
    }

    public var capabilities: ScaleCapabilities {
        session.scaleCapabilities
    }

    public var startAllowed: Bool { !tareState.unresolved }
    public var tareStatus: StandaloneTare.State { tareState.state }

    public var ready: Bool {
        session.state == .ready && capabilities.weight
    }

    public func canRetryUnknownTare(readingAtMs: Int64) -> Bool {
        tareState.canRetryUnknownTare(readingAtMs: readingAtMs)
    }

    public func sample(sampleSerial: UInt64, hundredthsGram: Int, capturedAtMs: Int64? = nil) {
        tareState.sample(sampleSerial: sampleSerial, hundredthsGram: hundredthsGram, capturedAtMs: capturedAtMs)
    }

    public func tick() {
        tareState.tick()
    }

    public func disconnected() {
        tareState.disconnected()
    }

    public func tare(
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool = { true },
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        dispatchTare(bestEffort: false, beforeDispatch: beforeDispatch, done: done)
    }

    public func tareBestEffort(
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool = { true },
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        dispatchTare(bestEffort: true, beforeDispatch: beforeDispatch, done: done)
    }

    private func dispatchTare(
        bestEffort: Bool,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard ready, capabilities.tare else {
            done(.failed(reason: "scale not ready or tare unavailable"))
            return
        }
        guard let token = tareState.begin(bestEffort: bestEffort) else {
            done(.failed(reason: "tare already pending"))
            return
        }
        let tareState = self.tareState
        let sampleSerial = self.sampleSerial
        session.tare(
            beforeDispatch: { (try? beforeDispatch()) ?? false },
            callback: { result in
                _ = tareState.written(token: token, result: result, sampleSerial: sampleSerial())
                done(result)
            }
        )
    }
}

/// Read-only diagnostic observation when fresh active extraction telemetry persists after a stop write.
public struct StopResendEvent: Equatable, Hashable, Sendable {
    public let resendNumber: Int
    public let reason: StopReason
    public let elapsedSinceWriteMs: Int64

    public init(resendNumber: Int, reason: StopReason, elapsedSinceWriteMs: Int64) {
        self.resendNumber = resendNumber
        self.reason = reason
        self.elapsedSinceWriteMs = elapsedSinceWriteMs
    }
}

/// Deterministic extraction lifecycle coordinator (IDLE / STARTING / RUNNING / STOP_REQUESTED /
/// ENDED_OBSERVED / OUTCOME_UNKNOWN). Runs on `@HoyiSessionActor` alongside `DeviceSession`.
@HoyiSessionActor
public final class ExtractionController {
    public static let stopConfirmationTimeoutMs: Int64 = 5_000
    public static let stopResendActiveFlowDelayMs: Int64 = 200
    public static let stopResendWindowMs: Int64 = 2_000
    public static let maxAutomaticStopResends: Int = 3

    /// Display evidence only: never a dispatch permit, compensation, or physical cup-presence proof.
    public struct DisplayTareBaseline: Equatable, Hashable, Sendable {
        public let shotSerial: UInt64
        public let baselineHundredthsGram: Int
        public let confirmedAtMs: Int64
        public let softwareTare: Bool

        public init(
            shotSerial: UInt64,
            baselineHundredthsGram: Int,
            confirmedAtMs: Int64,
            softwareTare: Bool = false
        ) {
            self.shotSerial = shotSerial
            self.baselineHundredthsGram = baselineHundredthsGram
            self.confirmedAtMs = confirmedAtMs
            self.softwareTare = softwareTare
        }
    }

    private struct PendingStart {
        let parameters: StartParameters
        let target: Int
        let compensation: Int
        let predictiveStop: PredictiveStopConfiguration
        let requirePreflightTareBaseline: Bool
        let deadline: Int64
        let beforeDispatch: @HoyiSessionActor () throws -> Bool
    }

    private let coffee: any CoffeeControl
    private let scale: any ScaleControl
    private let clock: @HoyiSessionActor () -> Int64
    private let observationSerial: @HoyiSessionActor () -> UInt64?
    private let onStopResend: @HoyiSessionActor (StopResendEvent) throws -> Void

    public private(set) var state: ExtractionState = .idle {
        didSet {
            if state == .outcomeUnknown {
                displayOutcomeWasUnknown = true
            }
        }
    }

    /// Per-shot display evidence: a later idle settles the machine, never undoes uncertainty.
    public private(set) var displayOutcomeWasUnknown: Bool = false
    public private(set) var stopReason: StopReason?
    /// True only when the most recent start attempt was definitely rejected before transport submission.
    public private(set) var lastStartRejectedBeforeTransport: Bool = false
    /// Monotonic timestamp when `0x02` start write succeeded (strictly excluding scale tare preflight).
    public private(set) var machineStartSentAtMs: Int64?
    /// True once any post-start `0x80` extraction frame has been received for the current shot.
    public private(set) var observedMachineExtractionSignal: Bool = false

    private let policy = ExtractionPolicy()
    private var serial: UInt64 = 0
    private var confirmedDisplayBaseline: DisplayTareBaseline?
    private var displayStartSucceeded: Bool = false
    private var started: Int64 = 0
    private var latest: WeightReading?
    private var lastActiveFrame: Int64?
    private var startNotSubmitted: Bool = false
    private var stopWrittenAt: Int64?
    private var firstStopWrittenAt: Int64?
    private var stopAttempt: UInt64 = 0
    private var automaticStopResends: Int = 0
    private var stopIdleSince: Int64?
    private var lastStopIdleAt: Int64?
    private var target: Int = 0
    private var requirePreflightTareBaseline: Bool = false
    private var postStartTareSent: Bool = false
    private var pendingStart: PendingStart?
    private var preflightTareWrittenAt: Int64?
    private var preflightTareWrittenSerial: UInt64?
    private var lastObservationSerial: UInt64?
    private var hotSwitchInFlight: Bool = false
    private var hotSwitchCount: Int = 0
    private var stitchedElapsedOffsetSeconds: Int = 0
    private var lastRawElapsedSeconds: Int = -1
    private var lastStitchedElapsedSeconds: Int = 0
    private var awaitingHotSwitchElapsedReset: Bool = false

    public var displayShotSerial: UInt64 { serial }
    public var preparingScale: Bool { pendingStart != nil }
    public var lastStopTriggerSnapshot: PredictiveStopTriggerSnapshot? { policy.lastStopTriggerSnapshot }
    public var isHotSwitchInFlight: Bool { hotSwitchInFlight }
    public var completedHotSwitchCount: Int { hotSwitchCount }
    public var stitchedMachineElapsedSeconds: Int { lastStitchedElapsedSeconds }

    public var displayTareBaseline: DisplayTareBaseline? {
        guard displayStartSucceeded,
              state == .running || state == .stopRequested || state == .endedObserved else {
            return nil
        }
        return confirmedDisplayBaseline
    }

    /// Display/recording only: returns confirmed net beverage weight (`>= 0`, hundredths of a gram)
    /// above the active shot's confirmed tare baseline when a fresh, eligible, post-confirmation
    /// scale observation is supplied. Never sends tare, stops a pump, or grants an extraction permit.
    public func confirmedBeverageHundredthsGram(
        for observation: ScaleObservation?,
        nowMs: Int64
    ) -> Int? {
        guard let baseline = displayTareBaseline,
              let observation,
              scale.ready,
              ScaleObservation.isEligibleForTargetWeight(
                  evidence: observation.evidence,
                  capabilities: scale.capabilities
              ),
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: observation.hundredthsGram,
                  atMs: observation.receivedAtMs,
                  nowMs: nowMs
              ),
              observation.receivedAtMs >= baseline.confirmedAtMs else {
            return nil
        }
        return max(0, observation.hundredthsGram - baseline.baselineHundredthsGram)
    }

    public init(
        coffee: any CoffeeControl,
        scale: any ScaleControl,
        clock: @escaping @HoyiSessionActor () -> Int64,
        observationSerial: @escaping @HoyiSessionActor () -> UInt64? = { nil },
        onStopResend: @escaping @HoyiSessionActor (StopResendEvent) throws -> Void = { _ in }
    ) {
        self.coffee = coffee
        self.scale = scale
        self.clock = clock
        self.observationSerial = observationSerial
        self.onStopResend = onStopResend
    }

    /// Admission to a new explicit weight preflight only. Machine write still requires confirmed tare.
    public func canRetryTareForWeightStart() -> Bool {
        guard let sample = latest else { return false }
        return scale.canRetryUnknownTare(readingAtMs: sample.receivedAtMs)
            && scale.ready
            && scale.capabilities.eligibleForTargetWeight
            && scale.capabilities.tare
            && ScaleReadingPolicy.isFresh(
                hundredthsGram: sample.hundredthsGram,
                atMs: sample.receivedAtMs,
                nowMs: clock()
            )
    }

    public func start(
        parameters: StartParameters,
        targetHundredthsGram: Int,
        compensationHundredthsGram: Int,
        predictiveStop: PredictiveStopConfiguration = .disabled,
        suppressAutomaticTare: Bool = false,
        allowThermalLeadStart: Bool = false,
        requirePreflightTareBaseline: Bool = false,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool = { true }
    ) -> Bool {
        guard permitted(beforeDispatch) else { return false }
        guard state == .idle || state == .endedObserved else { return false }
        guard (try? CoffeeCommands.start(parameters)) != nil else { return false }
        guard (0...600_000).contains(targetHundredthsGram),
              (-10_000...10_000).contains(compensationHundredthsGram),
              (targetHundredthsGram == 0 || compensationHundredthsGram < targetHundredthsGram) else {
            return false
        }
        let needsPreflightScale = targetHundredthsGram > 0 || requirePreflightTareBaseline
        let now = clock()
        let sample = latest
        guard coffee.ready,
              (scale.startAllowed || (needsPreflightScale && canRetryTareForWeightStart())) else {
            return false
        }
        if needsPreflightScale {
            guard scale.capabilities.eligibleForTargetWeight,
                  scale.capabilities.supportsAnyTare,
                  scale.ready,
                  let sample,
                  ScaleReadingPolicy.isFresh(
                      hundredthsGram: sample.hundredthsGram,
                      atMs: sample.receivedAtMs,
                      nowMs: now
                  ) else {
                return false
            }
        }
        guard coffee.prepareStart(
            parameters,
            allowThermalLeadStart: allowThermalLeadStart,
            allowTareIdleJitter: needsPreflightScale
        ) else {
            return false
        }

        serial &+= 1
        let id = serial
        displayOutcomeWasUnknown = false
        clearDisplayBaseline()
        clearStopIdleEvidence()
        started = now
        machineStartSentAtMs = nil
        observedMachineExtractionSignal = false
        lastActiveFrame = nil
        startNotSubmitted = false
        lastStartRejectedBeforeTransport = false
        stopWrittenAt = nil
        firstStopWrittenAt = nil
        automaticStopResends = 0
        target = targetHundredthsGram
        self.requirePreflightTareBaseline = requirePreflightTareBaseline
        postStartTareSent = suppressAutomaticTare || needsPreflightScale
        hotSwitchInFlight = false
        hotSwitchCount = 0
        stitchedElapsedOffsetSeconds = 0
        lastRawElapsedSeconds = -1
        lastStitchedElapsedSeconds = 0
        awaitingHotSwitchElapsedReset = false
        stopReason = nil
        state = .starting

        if needsPreflightScale {
            let useSoftwareTare = !scale.capabilities.tare && scale.capabilities.softwareTare
            if useSoftwareTare, let sample {
                beginMachineStart(
                    id: id,
                    parameters: parameters,
                    target: targetHundredthsGram,
                    compensation: compensationHundredthsGram,
                    predictiveStop: predictiveStop,
                    requirePreflightTareBaseline: requirePreflightTareBaseline,
                    atMs: sample.receivedAtMs,
                    baseline: sample,
                    beforeDispatch: beforeDispatch,
                    softwareTareBaseline: true
                )
            } else {
                pendingStart = PendingStart(
                    parameters: parameters,
                    target: targetHundredthsGram,
                    compensation: compensationHundredthsGram,
                    predictiveStop: predictiveStop,
                    requirePreflightTareBaseline: requirePreflightTareBaseline,
                    deadline: now + 5_000,
                    beforeDispatch: beforeDispatch
                )
                preflightTareWrittenAt = nil
                preflightTareWrittenSerial = nil
                scale.tare(
                    beforeDispatch: { [weak self] in
                        guard let self else { return false }
                        return self.permitted(beforeDispatch)
                            && id == self.serial
                            && self.state == .starting
                            && self.lastActiveFrame == nil
                            && self.pendingStart.map({ self.clock() < $0.deadline }) == true
                            && self.coffee.ready
                            && self.coffee.startConditionsValid(parameters)
                    },
                    done: { [weak self] result in
                        guard let self, id == self.serial, self.state == .starting, self.pendingStart != nil else {
                            return
                        }
                        if result.isSuccess {
                            self.preflightTareWrittenAt = self.clock()
                            self.preflightTareWrittenSerial = self.observationSerial()
                        } else {
                            self.abortPreflight(.tareUnconfirmed)
                        }
                    }
                )
            }
        } else {
            beginMachineStart(
                id: id,
                parameters: parameters,
                target: targetHundredthsGram,
                compensation: compensationHundredthsGram,
                predictiveStop: predictiveStop,
                requirePreflightTareBaseline: false,
                atMs: now,
                baseline: nil,
                beforeDispatch: beforeDispatch
            )
        }
        return true
    }

    /// Generic live input; offline decode evidence is never an extraction observation.
    /// Unit-gated scales enforce gram confirmation inside their own `ScaleStreamDecoder`;
    /// read-only scales without a wire unit field (e.g. `timemore-legacy-read-only`) remain eligible.
    public func weight(_ observation: ScaleObservation) {
        guard ScaleObservation.isEligibleForTargetWeight(
            evidence: observation.evidence,
            capabilities: scale.capabilities
        ) else {
            return
        }
        weight(WeightReading(hundredthsGram: observation.hundredthsGram, receivedAtMs: observation.receivedAtMs))
    }

    public func weight(_ reading: WeightReading) {
        let now = clock()
        guard scale.ready,
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: reading.hundredthsGram,
                  atMs: reading.receivedAtMs,
                  nowMs: now
              ) else {
            return
        }
        let sampleSerial = observationSerial()
        let previousSerial = lastObservationSerial
        if let sampleSerial {
            if let previousSerial, sampleSerial <= previousSerial { return }
            lastObservationSerial = sampleSerial
        }

        let preparing = pendingStart
        let written = preflightTareWrittenAt
        let writtenSerial = preflightTareWrittenSerial
        let orderedPreflightZero: Bool
        if state == .starting,
           preparing != nil,
           let written,
           let writtenSerial,
           let sampleSerial,
           sampleSerial > writtenSerial,
           (reading.receivedAtMs > written || (reading.receivedAtMs == written && scale.startAllowed)),
           (latest == nil || reading.receivedAtMs >= latest!.receivedAtMs),
           ScaleReadingPolicy.isNearZero(reading.hundredthsGram) {
            orderedPreflightZero = true
        } else {
            orderedPreflightZero = false
        }

        if !orderedPreflightZero, let latest, reading.receivedAtMs <= latest.receivedAtMs {
            return
        }
        latest = reading

        if state == .starting, let preparing, now >= preparing.deadline {
            abortPreflight(.tareUnconfirmed)
            return
        }
        if state == .starting,
           let preparing,
           let written,
           (reading.receivedAtMs > written || orderedPreflightZero),
           ScaleReadingPolicy.isNearZero(reading.hundredthsGram) {
            beginMachineStart(
                id: serial,
                parameters: preparing.parameters,
                target: preparing.target,
                compensation: preparing.compensation,
                predictiveStop: preparing.predictiveStop,
                requirePreflightTareBaseline: preparing.requirePreflightTareBaseline,
                atMs: reading.receivedAtMs,
                baseline: reading,
                beforeDispatch: preparing.beforeDispatch
            )
            return
        }
        guard state == .running else { return }
        if let reason = policy.sample(id: serial, reading: reading, nowMs: now) {
            requestStop(reason)
        }
    }

    public func tick() {
        if !coffee.ready {
            clearStopIdleEvidence()
        }
        guard state == .starting || state == .running || state == .stopRequested else { return }
        if let preparing = pendingStart {
            if !permitted(preparing.beforeDispatch) {
                abortPreflight(.startConditionsChanged)
            } else if !coffee.ready || !scale.ready {
                abortPreflight(.scaleUnavailable)
            } else if clock() >= preparing.deadline {
                abortPreflight(.tareUnconfirmed)
            }
            return
        }
        if !coffee.ready {
            clearDisplayBaseline()
            lastStartRejectedBeforeTransport = false
            state = .outcomeUnknown
            return
        }
        if state == .stopRequested {
            if let writtenAt = stopWrittenAt, (clock() - writtenAt) >= Self.stopConfirmationTimeoutMs {
                clearDisplayBaseline()
                state = .outcomeUnknown
            }
            return
        }
        guard state == .running else { return }
        let now = clock()
        // Flow-only profiles retain the observed legacy 1.5s post-start tare timing.
        if target == 0,
           !postStartTareSent,
           scale.capabilities.tare,
           scale.capabilities.automaticTare,
           scale.ready,
           (now - started) >= 1_500 {
            postStartTareSent = true
            let tareShot = serial
            scale.tare(
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    return tareShot == self.serial && self.state == .running && self.coffee.ready
                },
                done: { _ in }
            )
        }
        if (target > 0 || requirePreflightTareBaseline) && !scale.ready {
            requestStop(.scaleUnavailable)
            return
        }
        if let reason = policy.checkHealth(id: serial, nowMs: now) {
            requestStop(reason)
        }
    }

    public func manualStop() {
        stopWithReason(.manual)
    }

    public func stopWithReason(_ reason: StopReason) {
        hotSwitchInFlight = false
        if pendingStart != nil {
            abortPreflight(reason)
            return
        }
        if state == .outcomeUnknown && reason == .manual && coffee.ready {
            requestStop(.manual, explicitRetry: true)
        } else if state == .running || state == .starting {
            if reason == .manual {
                if let issued = policy.manualStop(id: serial) {
                    requestStop(issued)
                }
            } else {
                requestStop(reason)
            }
        }
    }

    /// Dispatches a mid-extraction `0x02` hot-switch frame while `.running`.
    /// Never retries `.unknown`: receiving `.unknown` clears the display tare baseline and
    /// transitions directly to `.outcomeUnknown`.
    @discardableResult
    public func hotSwitch(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool = { true },
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void = { _ in }
    ) -> Bool {
        guard state == .running,
              coffee.ready,
              !hotSwitchInFlight,
              HotSwitchFramePolicy.permits(parameters),
              permitted(beforeDispatch) else {
            return false
        }
        let id = serial
        hotSwitchInFlight = true
        coffee.hotSwitch(
            parameters,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return id == self.serial
                    && self.state == .running
                    && self.coffee.ready
                    && self.hotSwitchInFlight
                    && HotSwitchFramePolicy.permits(parameters)
                    && self.permitted(beforeDispatch)
            },
            done: { [weak self] result in
                guard let self else {
                    done(result)
                    return
                }
                guard id == self.serial else {
                    done(result)
                    return
                }
                self.hotSwitchInFlight = false
                switch result {
                case .succeeded:
                    if self.state == .running {
                        self.hotSwitchCount += 1
                        self.stitchedElapsedOffsetSeconds = max(
                            self.stitchedElapsedOffsetSeconds,
                            self.lastStitchedElapsedSeconds
                        )
                        self.awaitingHotSwitchElapsedReset = true
                    }
                case .unknown:
                    if self.state == .running {
                        self.clearDisplayBaseline()
                        self.state = .outcomeUnknown
                    }
                case .failed, .cancelled, .rejectedBeforeDispatch:
                    break
                }
                done(result)
            }
        )
        return true
    }

    /// Timestamp qualification shared with display evidence; cannot authorize control.
    public func acceptsDisplayFrameTime(receivedAtMs: Int64) -> Bool {
        let now = clock()
        return receivedAtMs >= started && receivedAtMs <= now && (now - receivedAtMs) <= 1_500
    }

    public func machineFrame(_ frame: HoyiMessage, receivedAtMs: Int64) {
        guard coffee.ready else {
            clearStopIdleEvidence()
            return
        }
        guard acceptsDisplayFrameTime(receivedAtMs: receivedAtMs) else { return }

        if case .extraction(let extraction) = frame {
            observedMachineExtractionSignal = true
            clearStopIdleEvidence()
            let rawSec = max(0, extraction.elapsedSeconds)
            let stitchedSec: Int
            if hotSwitchCount > 0 {
                if awaitingHotSwitchElapsedReset {
                    if rawSec == 0 || (lastRawElapsedSeconds >= 0 && rawSec < lastRawElapsedSeconds) {
                        awaitingHotSwitchElapsedReset = false
                    }
                } else if lastRawElapsedSeconds >= 0 && rawSec + 1 < lastRawElapsedSeconds {
                    stitchedElapsedOffsetSeconds = max(
                        stitchedElapsedOffsetSeconds,
                        lastStitchedElapsedSeconds
                    )
                }
                let candidate = (awaitingHotSwitchElapsedReset ? 0 : stitchedElapsedOffsetSeconds) + rawSec
                stitchedSec = max(lastStitchedElapsedSeconds, candidate)
                if awaitingHotSwitchElapsedReset {
                    stitchedElapsedOffsetSeconds = max(stitchedElapsedOffsetSeconds, stitchedSec)
                }
            } else {
                stitchedSec = rawSec
            }
            lastRawElapsedSeconds = rawSec
            lastStitchedElapsedSeconds = stitchedSec
            policy.observeMachineElapsed(id: serial, seconds: stitchedSec, receivedAtMs: receivedAtMs)
            let previousActive = lastActiveFrame
            if extraction.valveOpen {
                lastActiveFrame = max(previousActive ?? receivedAtMs, receivedAtMs)
            }
            maybeResendStopOnActiveFlow(frame: extraction, receivedAtMs: receivedAtMs, previousActive: previousActive)
        }

        let active = lastActiveFrame
        let stoppedUnsentStart = active == nil && startNotSubmitted && stopWrittenAt.map({ receivedAtMs > $0 }) == true
        let isIdle: Bool
        if case .idle = frame { isIdle = true } else { isIdle = false }
        let recoveredManualStop = isIdle && active == nil && !startNotSubmitted && observeManualStopIdle(receivedAtMs: receivedAtMs)
        if isIdle && ((active != nil && (receivedAtMs - active!) > 2_800) || stoppedUnsentStart || recoveredManualStop) {
            machineIdle()
        }
    }

    /// Only for a host with independent, fresh machine-idle evidence; never silence/timeout.
    public func machineIdle() {
        guard state == .running || state == .stopRequested || state == .outcomeUnknown else { return }
        clearStopIdleEvidence()
        firstStopWrittenAt = nil
        automaticStopResends = 0
        lastStartRejectedBeforeTransport = false
        machineStartSentAtMs = nil
        observedMachineExtractionSignal = false
        hotSwitchInFlight = false
        hotSwitchCount = 0
        stitchedElapsedOffsetSeconds = 0
        lastRawElapsedSeconds = -1
        lastStitchedElapsedSeconds = 0
        awaitingHotSwitchElapsedReset = false
        requirePreflightTareBaseline = false
        policy.end(id: serial)
        state = .endedObserved
    }

    public func scaleDisconnected() {
        clearDisplayBaseline()
        latest = nil
        if pendingStart != nil {
            abortPreflight(.scaleUnavailable)
        } else if (target > 0 || requirePreflightTareBaseline) && state == .running {
            requestStop(.scaleUnavailable)
        }
    }

    // MARK: - Private helpers

    private func beginMachineStart(
        id: UInt64,
        parameters: StartParameters,
        target: Int,
        compensation: Int,
        predictiveStop: PredictiveStopConfiguration,
        requirePreflightTareBaseline: Bool,
        atMs: Int64,
        baseline: WeightReading?,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        softwareTareBaseline: Bool = false
    ) {
        guard id == serial, state == .starting else { return }
        if !coffee.ready {
            abortPreflight(.scaleUnavailable)
            return
        }
        if !permitted(beforeDispatch) || !coffee.startConditionsValid(parameters) {
            abortPreflight(.startConditionsChanged)
            return
        }
        pendingStart = nil
        preflightTareWrittenAt = nil
        preflightTareWrittenSerial = nil
        do {
            try policy.begin(
                id: id,
                targetHundredthsGram: target,
                compensationHundredthsGram: compensation,
                nowMs: atMs,
                predictiveStop: predictiveStop
            )
            if let baseline {
                try policy.confirmTare(
                    id: id,
                    baselineHundredthsGram: baseline.hundredthsGram,
                    atMs: baseline.receivedAtMs
                )
                confirmedDisplayBaseline = DisplayTareBaseline(
                    shotSerial: id,
                    baselineHundredthsGram: baseline.hundredthsGram,
                    confirmedAtMs: baseline.receivedAtMs,
                    softwareTare: softwareTareBaseline
                )
            }
        } catch {
            abortPreflight(.startConditionsChanged)
            return
        }
        started = atMs

        let needsScale = target > 0 || requirePreflightTareBaseline
        coffee.start(
            parameters,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                let sample = self.latest
                return self.permitted(beforeDispatch)
                    && id == self.serial
                    && self.state == .starting
                    && self.lastActiveFrame == nil
                    && self.coffee.ready
                    && self.scale.startAllowed
                    && (!needsScale || (
                        self.scale.capabilities.eligibleForTargetWeight
                            && self.scale.capabilities.supportsAnyTare
                            && self.scale.ready
                            && sample != nil
                            && ScaleReadingPolicy.isFresh(
                                hundredthsGram: sample!.hundredthsGram,
                                atMs: sample!.receivedAtMs,
                                nowMs: self.clock()
                            )
                    ))
            },
            done: { [weak self] result in
                guard let self, id == self.serial else { return }
                if result.isSuccess {
                    self.displayStartSucceeded = true
                } else {
                    self.clearDisplayBaseline()
                }
                if self.state == .stopRequested {
                    switch result {
                    case .cancelled, .rejectedBeforeDispatch:
                        self.startNotSubmitted = true
                    default:
                        break
                    }
                    return
                }
                guard self.state == .starting else { return }
                switch result {
                case .succeeded:
                    self.lastStartRejectedBeforeTransport = false
                    self.machineStartSentAtMs = self.clock()
                    self.state = .running
                case .failed, .cancelled, .rejectedBeforeDispatch:
                    self.policy.end(id: id)
                    self.lastStartRejectedBeforeTransport = true
                    self.state = .idle
                case .unknown:
                    self.lastStartRejectedBeforeTransport = false
                    self.state = .outcomeUnknown
                }
            }
        )
    }

    private func permitted(_ predicate: @HoyiSessionActor () throws -> Bool) -> Bool {
        (try? predicate()) ?? false
    }

    private func abortPreflight(_ reason: StopReason) {
        guard state == .starting else { return }
        clearDisplayBaseline()
        pendingStart = nil
        preflightTareWrittenAt = nil
        preflightTareWrittenSerial = nil
        hotSwitchInFlight = false
        requirePreflightTareBaseline = false
        stopReason = reason
        lastStartRejectedBeforeTransport = (reason == .startConditionsChanged)
        state = .idle
    }

    private func clearDisplayBaseline() {
        confirmedDisplayBaseline = nil
        displayStartSucceeded = false
    }

    private func clearStopIdleEvidence() {
        stopIdleSince = nil
        lastStopIdleAt = nil
    }

    private func requestStop(_ reason: StopReason, explicitRetry: Bool = false) {
        if state == .stopRequested || (state == .outcomeUnknown && !explicitRetry) {
            return
        }
        dispatchStop(reason, automaticResend: false)
    }

    private func dispatchStop(_ reason: StopReason, automaticResend: Bool) {
        clearStopIdleEvidence()
        stopReason = reason
        stopWrittenAt = nil
        if !automaticResend {
            firstStopWrittenAt = nil
            automaticStopResends = 0
        }
        state = .stopRequested
        let id = serial
        stopAttempt &+= 1
        let attempt = stopAttempt
        coffee.stop { [weak self] result in
            guard let self, id == self.serial, attempt == self.stopAttempt, self.state == .stopRequested else {
                return
            }
            if result.isSuccess {
                self.clearStopIdleEvidence()
                let completedAt = self.clock()
                if self.firstStopWrittenAt == nil {
                    self.firstStopWrittenAt = completedAt
                }
                self.stopWrittenAt = completedAt
            } else {
                self.clearDisplayBaseline()
                self.state = .outcomeUnknown
            }
        }
    }

    private func maybeResendStopOnActiveFlow(
        frame: ExtractionTelemetry,
        receivedAtMs: Int64,
        previousActive: Int64?
    ) {
        guard state == .stopRequested, coffee.ready, frame.valveOpen else { return }
        if let previousActive, receivedAtMs <= previousActive { return }
        guard let writtenAt = stopWrittenAt, let firstWrittenAt = firstStopWrittenAt else { return }
        guard automaticStopResends < Self.maxAutomaticStopResends else { return }
        let now = clock()
        guard now >= writtenAt,
              now >= firstWrittenAt,
              (now - writtenAt) < Self.stopConfirmationTimeoutMs,
              (now - firstWrittenAt) < Self.stopResendWindowMs else {
            return
        }
        let elapsedSinceWriteMs = receivedAtMs - writtenAt
        guard elapsedSinceWriteMs >= Self.stopResendActiveFlowDelayMs else { return }
        guard let reason = stopReason else { return }

        let resendNumber = automaticStopResends + 1
        let id = serial
        let attempt = stopAttempt
        try? onStopResend(StopResendEvent(
            resendNumber: resendNumber,
            reason: reason,
            elapsedSinceWriteMs: elapsedSinceWriteMs
        ))
        // Guard against reentrant state changes inside observer callback.
        guard id == serial,
              attempt == stopAttempt,
              state == .stopRequested,
              coffee.ready,
              stopWrittenAt == writtenAt,
              firstStopWrittenAt == firstWrittenAt,
              automaticStopResends == resendNumber - 1,
              stopReason == reason else {
            return
        }
        automaticStopResends = resendNumber
        dispatchStop(reason, automaticResend: true)
    }

    private func observeManualStopIdle(receivedAtMs: Int64) -> Bool {
        guard let written = stopWrittenAt else { return false }
        guard (state == .stopRequested || state == .outcomeUnknown),
              stopReason == .manual,
              receivedAtMs > written else {
            return false
        }
        if let previous = lastStopIdleAt {
            if receivedAtMs <= previous { return false }
            if (receivedAtMs - previous) > 1_500 {
                stopIdleSince = receivedAtMs
            }
        } else {
            stopIdleSince = receivedAtMs
        }
        lastStopIdleAt = receivedAtMs
        return (receivedAtMs - (stopIdleSince ?? receivedAtMs)) > 2_800
    }
}
