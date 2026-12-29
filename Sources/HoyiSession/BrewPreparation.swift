import Foundation
import HoyiProtocol

/// Studio preheat state machine: transport result and post-write temperature evidence remain separate.
public final class BrewPreparation {
    public enum State: String, Equatable, Hashable, Sendable {
        case idle = "IDLE"
        case writing = "WRITING"
        case waitingTemp = "WAITING_TEMP"
        case ready = "READY"
        case cancelling = "CANCELLING"
        case cancelWritten = "CANCEL_WRITTEN"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
    }

    public private(set) var state: State = .idle
    public private(set) var profileId: String?
    public private(set) var targetC: Int?

    private var serial: UInt64 = 0
    private var afterSample: UInt64 = 0

    public var requestId: UInt64 { serial }
    public var active: Bool { state != .idle }

    public init() {}

    public func begin(profile: String, target: Int) -> UInt64? {
        guard state == .idle,
              !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (75...105).contains(target) else {
            return nil
        }
        profileId = profile
        targetC = target
        state = .writing
        serial &+= 1
        return serial
    }

    @discardableResult
    public func written(token: UInt64, result: GattOperationResult, sampleSerial: UInt64) -> Bool {
        guard token == serial, state == .writing else { return false }
        switch result {
        case .succeeded:
            afterSample = sampleSerial
            state = .waitingTemp
        case .failed, .cancelled, .rejectedBeforeDispatch:
            state = .failed
        case .unknown:
            state = .unknown
        }
        return true
    }

    public func observe(sampleSerial: UInt64, correctedHundredthsC: Int) -> Bool {
        guard state == .waitingTemp, sampleSerial > afterSample else { return false }
        afterSample = sampleSerial
        guard let targetC, Self.isAtTarget(correctedHundredthsC: correctedHundredthsC, targetC: targetC) else {
            return false
        }
        state = .ready
        return true
    }

    public func matches(profile: String, target: Int) -> Bool {
        state == .ready && profileId == profile && targetC == target
    }

    /// Retains active preheat when switching to another recipe sharing the exact target temperature.
    public func adoptProfile(_ newProfileId: String, target: Int) -> Bool {
        guard !newProfileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              targetC == target,
              state == .writing || state == .waitingTemp || state == .ready else {
            return false
        }
        profileId = newProfileId
        return true
    }

    public func permitsWrite(token: UInt64, requestedTargetC: Int) -> Bool {
        guard token == serial else { return false }
        switch state {
        case .writing:
            return requestedTargetC == targetC && (75...105).contains(requestedTargetC)
        case .cancelling:
            return requestedTargetC == 0
        default:
            return false
        }
    }

    /// Recheck manual machine extraction at dequeue, not only before cancellation is queued.
    public func permitsCancelWrite(token: UInt64, manualShotActive: Bool) -> Bool {
        !manualShotActive && permitsWrite(token: token, requestedTargetC: 0)
    }

    public func isActive(token: UInt64) -> Bool {
        token == serial && (state == .waitingTemp || state == .ready)
    }

    @discardableResult
    public func timedOut(token: UInt64) -> Bool {
        guard isActive(token: token) else { return false }
        state = .unknown
        serial &+= 1
        return true
    }

    /// The durable intent has no trustworthy profile or target after a process restart.
    @discardableResult
    public func restoreUnknown() -> Bool {
        guard state == .idle else { return false }
        state = .unknown
        profileId = nil
        targetC = nil
        serial &+= 1
        return true
    }

    public func beginCancel() -> UInt64? {
        guard state != .idle, state != .cancelling else { return nil }
        state = .cancelling
        serial &+= 1
        return serial
    }

    @discardableResult
    public func cancelled(token: UInt64, result: GattOperationResult) -> Bool {
        guard token == serial, state == .cancelling else { return false }
        state = result.isSuccess ? .cancelWritten : .unknown
        return true
    }

    public func consumed() {
        state = .idle
        profileId = nil
        targetC = nil
        serial &+= 1
    }

    public func disconnected() {
        if state != .idle {
            state = .unknown
            serial &+= 1
        }
    }

    public static func correctedTemperature(rawHundredthsC: Int, compensationTenthsC: Int) -> Int {
        BrewTemperaturePolicy.correctedTemperature(
            rawHundredthsC: rawHundredthsC,
            compensationTenthsC: compensationTenthsC
        )
    }

    public static func isAtTarget(correctedHundredthsC: Int, targetC: Int) -> Bool {
        BrewTemperaturePolicy.isAtTarget(
            correctedHundredthsC: correctedHundredthsC,
            targetC: targetC
        )
    }
}

/// Product preheat decisions, without UI strings or curve-catalog dependencies.
public enum PreheatGate {
    public enum StartBlock: String, Equatable, Hashable, Sendable {
        case settingsMissing = "SETTINGS_MISSING"
        case modeChanged = "MODE_CHANGED"
        case preparationMismatch = "PREPARATION_MISMATCH"
        case temperatureNotReady = "TEMPERATURE_NOT_READY"
    }

    public enum CancelBlock: String, Equatable, Hashable, Sendable {
        case extractionUnsettled = "EXTRACTION_UNSETTLED"
        case coffeeNotReady = "COFFEE_NOT_READY"
        case idleMissing = "IDLE_MISSING"
        case idleStale = "IDLE_STALE"
        case notAwake = "NOT_AWAKE"
    }

    public static func startBlock(
        settings: CoffeeSettings?,
        correctedHundredthsC: Int?,
        profileId: String,
        targetC: Int,
        preparation: BrewPreparation
    ) -> StartBlock? {
        guard let settings else { return .settingsMissing }
        let studio = (settings.flags & 0x04) != 0
        if preparation.active {
            if !studio { return .modeChanged }
            if !preparation.matches(profile: profileId, target: targetC) {
                return .preparationMismatch
            }
        }
        if studio {
            guard let correctedHundredthsC,
                  BrewPreparation.isAtTarget(correctedHundredthsC: correctedHundredthsC, targetC: targetC) else {
                return .temperatureNotReady
            }
        }
        return nil
    }

    public static func cancelBlock(
        coffeeState: DeviceState,
        frame: HoyiMessage?,
        receivedAtMs: Int64?,
        nowMs: Int64,
        shotState: ExtractionState,
        unresolvedShot: Bool
    ) -> CancelBlock? {
        if unresolvedShot || DeviceConnectionGate.unsettled(shotState) {
            return .extractionUnsettled
        }
        if coffeeState != .ready {
            return .coffeeNotReady
        }
        guard case .idle(let idle)? = frame else {
            return .idleMissing
        }
        if !TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: nowMs) {
            return .idleStale
        }
        if idle.sleepStateRaw != 0 {
            return .notAwake
        }
        return nil
    }
}

/// Expiry decisions only; host owns timer, gated cancellation, and localized feedback.
public enum BrewPreparationWatchdog {
    public static let timeoutMs: Int64 = 600_000

    public enum Outcome: String, Equatable, Hashable, Sendable {
        case cancelRequested = "CANCEL_REQUESTED"
        case cancelBlocked = "CANCEL_BLOCKED"
    }

    public struct Result<T: Equatable & Sendable>: Equatable, Sendable {
        public let outcome: Outcome
        public let blocked: T?

        public init(outcome: Outcome, blocked: T?) {
            self.outcome = outcome
            self.blocked = blocked
        }
    }

    public static func expire<T: Equatable & Sendable>(
        tracker: BrewPreparation,
        token: UInt64,
        beforeCancel: () throws -> Bool,
        authorizationFailure: T,
        requestCancel: () -> T?
    ) -> Result<T>? {
        guard tracker.isActive(token: token) else { return nil }
        let authorized = (try? beforeCancel()) ?? false
        // Caller authorization can reenter the host; never cancel or expire a newer request.
        guard tracker.isActive(token: token) else { return nil }
        if !authorized {
            return tracker.timedOut(token: token)
                ? Result(outcome: .cancelBlocked, blocked: authorizationFailure)
                : nil
        }
        return expire(tracker: tracker, token: token, requestCancel: requestCancel)
    }

    public static func expire<T: Equatable & Sendable>(
        tracker: BrewPreparation,
        token: UInt64,
        requestCancel: () -> T?
    ) -> Result<T>? {
        guard tracker.isActive(token: token) else { return nil }
        let blocked = requestCancel()
        if blocked == nil && tracker.state != .unknown {
            return Result(outcome: .cancelRequested, blocked: nil)
        }
        if tracker.timedOut(token: token) {
            return Result(outcome: .cancelBlocked, blocked: blocked)
        }
        return nil
    }
}

/// Caller ownership for preheat (`0x06`) writes; `DeviceSession` retains protocol/freshness checks.
public enum BrewWriteDispatchPermit {
    public struct Context {
        public let recovery: MachineWriteRecoveryState
        public let owner: RecoveryOwnership?
        public let originalAddress: String?
        public let currentAddress: String?
        public let sameHub: Bool
        public let ready: Bool
        public let manualShot: Bool
        public let shotPending: Bool
        public let shotActive: Bool
        public let sameValidatedProfile: Bool

        public init(
            recovery: MachineWriteRecoveryState,
            owner: RecoveryOwnership?,
            originalAddress: String?,
            currentAddress: String?,
            sameHub: Bool,
            ready: Bool,
            manualShot: Bool,
            shotPending: Bool,
            shotActive: Bool,
            sameValidatedProfile: Bool
        ) {
            self.recovery = recovery
            self.owner = owner
            self.originalAddress = originalAddress
            self.currentAddress = currentAddress
            self.sameHub = sameHub
            self.ready = ready
            self.manualShot = manualShot
            self.shotPending = shotPending
            self.shotActive = shotActive
            self.sameValidatedProfile = sameValidatedProfile
        }
    }

    public static func allows(
        token: UInt64,
        preparation: BrewPreparation,
        targetC: Int,
        context: Context
    ) -> Bool {
        guard let original = context.originalAddress,
              let originalId = DeviceIdentity(parsing: original) else {
            return false
        }
        return preparation.permitsWrite(token: token, requestedTargetC: targetC)
            && context.recovery.owns(context.owner)
            && context.recovery.kind == .brewWait
            && context.recovery.address == originalId.canonical
            && originalId.matches(context.currentAddress)
            && context.sameHub
            && context.ready
            && !context.manualShot
            && !context.shotPending
            && !context.shotActive
            && (targetC == 0 || context.sameValidatedProfile)
    }
}
