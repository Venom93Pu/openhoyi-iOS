import Foundation
import HoyiProtocol

/// Narrow eligibility for authenticated `0x83` refresh, never permission to replay a control.
public enum SettingsReadbackPolicy {
    public static func isBoiler(_ change: MachineSettingChange?) -> Bool {
        guard let change else { return false }
        switch change {
        case .brewHeating, .steamHeating:
            return true
        default:
            return false
        }
    }

    public static func isTemperature(_ change: MachineSettingChange?) -> Bool {
        guard let change else { return false }
        switch change {
        case .brewTemperature, .brewCompensation, .steamTemperature, .standbyTemperature, .standbyDelay:
            return true
        default:
            return false
        }
    }

    public static func supports(_ change: MachineSettingChange?) -> Bool {
        change != nil
    }
}

/// BLE write completion is transport evidence; a newer matching `0x83` frame confirms application.
public final class SettingsWriteTracker {
    public enum State: String, Equatable, Hashable, Sendable {
        case idle = "IDLE"
        case writing = "WRITING"
        case waitingReadback = "WAITING_READBACK"
        case confirmed = "CONFIRMED"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
        case reconciled = "RECONCILED"
    }

    public private(set) var state: State = .idle
    public private(set) var change: MachineSettingChange?

    private var serial: UInt64 = 0
    private var afterSample: UInt64 = 0

    public init() {}

    public func begin(_ value: MachineSettingChange) -> UInt64? {
        if state == .writing || state == .waitingReadback || state == .unknown {
            return nil
        }
        change = value
        afterSample = 0
        state = .writing
        serial &+= 1
        return serial
    }

    /// An explicit new temperature intent replaces observation of an older one, never its write.
    /// Used only by the isolated non-blocking temperature controller.
    public func beginTemperature(_ value: MachineSettingChange) -> UInt64? {
        guard SettingsReadbackPolicy.isTemperature(value), state != .writing else {
            return nil
        }
        if state == .waitingReadback || state == .unknown {
            guard SettingsReadbackPolicy.isTemperature(change) else {
                return nil
            }
            state = .idle
        }
        return begin(value)
    }

    /// Only the original operation in `.writing` owns dispatch permission.
    public func permitsWrite(token: UInt64) -> Bool {
        token == serial && state == .writing
    }

    /// Only an eligible original successful write may request authenticated settings refresh.
    public func permitsBoilerRefresh(token: UInt64) -> Bool {
        token == serial && state == .waitingReadback && SettingsReadbackPolicy.supports(change)
    }

    public func boilerRecoveryToken() -> UInt64? {
        state == .unknown && SettingsReadbackPolicy.supports(change) ? serial : nil
    }

    public func permitsBoilerRecovery(token: UInt64) -> Bool {
        boilerRecoveryToken() == token
    }

    @discardableResult
    public func written(token: UInt64, result: GattOperationResult, sampleSerial: UInt64) -> Bool {
        guard token == serial, state == .writing else { return false }
        switch result {
        case .succeeded:
            afterSample = sampleSerial
            state = .waitingReadback
        case .failed, .cancelled, .rejectedBeforeDispatch:
            state = .failed
        case .unknown:
            afterSample = sampleSerial
            state = .unknown
        }
        return true
    }

    public func observe(
        sampleSerial: UInt64,
        settings: CoffeeSettings,
        reconcileBoilerMismatch: Bool = false
    ) -> Bool {
        guard (state == .waitingReadback || state == .unknown), sampleSerial > afterSample else {
            return false
        }
        afterSample = sampleSerial
        if change?.matches(settings) != true {
            if state == .unknown || (reconcileBoilerMismatch && SettingsReadbackPolicy.isBoiler(change)) {
                state = .reconciled
            }
            return false
        }
        state = .confirmed
        return true
    }

    public func ownsBoilerObservation(token: UInt64, target: MachineSettingChange?) -> Bool {
        serial == token
            && change == target
            && SettingsReadbackPolicy.isBoiler(target)
            && (state == .waitingReadback || state == .unknown || state == .reconciled)
    }

    public func observeReboundBoiler(
        token: UInt64,
        target: MachineSettingChange?,
        sampleSerial: UInt64
    ) -> Bool {
        guard ownsBoilerObservation(token: token, target: target),
              state != .reconciled,
              sampleSerial > afterSample else {
            return false
        }
        afterSample = sampleSerial
        state = .reconciled
        return true
    }

    @discardableResult
    public func timeout(token: UInt64, sampleSerial: UInt64) -> Bool {
        guard token == serial, state == .waitingReadback else { return false }
        afterSample = max(afterSample, sampleSerial)
        state = .unknown
        return true
    }

    public func unknownAcknowledgementToken() -> UInt64? {
        state == .unknown ? serial : nil
    }

    @discardableResult
    public func acknowledgeUnknown(token: UInt64) -> Bool {
        guard serial == token, state == .unknown else { return false }
        serial &+= 1
        change = nil
        afterSample = 0
        state = .idle
        return true
    }

    public func disconnected(sampleSerial: UInt64) {
        if state == .writing || state == .waitingReadback {
            afterSample = max(afterSample, sampleSerial)
            state = .unknown
        }
    }
}

/// A reset needs matching post-write settings and idle counts; transport alone proves nothing.
/// Each channel enforces strictly increasing host sample sequence numbers (dual watermarks).
public final class CupResetTracker {
    public enum State: String, Equatable, Hashable, Sendable {
        case idle = "IDLE"
        case writing = "WRITING"
        case waitingZero = "WAITING_ZERO"
        case confirmed = "CONFIRMED"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
        case reconciled = "RECONCILED"
    }

    public private(set) var state: State = .idle
    public private(set) var expectedCount: Int?

    private var serial: UInt64 = 0
    private var afterSettings: UInt64 = 0
    private var afterIdle: UInt64 = 0
    private var freshSettingsCount: Int?
    private var freshIdleCount: Int?

    public init() {}

    public func begin(count: Int) throws -> UInt64? {
        guard (1...65_535).contains(count) else {
            throw SessionError.invalidArgument("Expected cup count must be within 1...65535")
        }
        if state == .writing || state == .waitingZero || state == .unknown {
            return nil
        }
        expectedCount = count
        markAfter(settingsSerial: 0, idleSerial: 0)
        state = .writing
        serial &+= 1
        return serial
    }

    /// Only the original operation in `.writing` owns dispatch permission.
    public func permitsWrite(token: UInt64) -> Bool {
        token == serial && state == .writing
    }

    /// Only the original operation in `.waitingZero` owns post-write settings sync permission.
    public func permitsSettingsRefresh(token: UInt64) -> Bool {
        token == serial && state == .waitingZero
    }

    @discardableResult
    public func written(
        token: UInt64,
        result: GattOperationResult,
        settingsSerial: UInt64,
        idleSerial: UInt64
    ) -> Bool {
        guard token == serial, state == .writing else { return false }
        switch result {
        case .succeeded:
            markAfter(settingsSerial: settingsSerial, idleSerial: idleSerial)
            state = .waitingZero
        case .failed, .cancelled, .rejectedBeforeDispatch:
            state = .failed
        case .unknown:
            markAfter(settingsSerial: settingsSerial, idleSerial: idleSerial)
            state = .unknown
        }
        return true
    }

    public func observeSettings(sampleSerial: UInt64, count: Int) -> Bool {
        guard (state == .waitingZero || state == .unknown), sampleSerial > afterSettings else {
            return false
        }
        afterSettings = sampleSerial
        freshSettingsCount = count
        return resolve()
    }

    public func observeIdle(sampleSerial: UInt64, count: Int) -> Bool {
        guard (state == .waitingZero || state == .unknown), sampleSerial > afterIdle else {
            return false
        }
        afterIdle = sampleSerial
        freshIdleCount = count
        return resolve()
    }

    /// Resolve both currently valid native counts atomically, never mixing a stale cached half.
    public func observePair(
        settingsSerial: UInt64,
        settingsCount: Int,
        idleSerial: UInt64,
        idleCount: Int
    ) -> Bool {
        guard state == .waitingZero || state == .unknown,
              settingsSerial >= afterSettings,
              idleSerial >= afterIdle,
              !(settingsSerial == afterSettings && freshSettingsCount == nil),
              !(idleSerial == afterIdle && freshIdleCount == nil),
              !(settingsSerial == afterSettings && idleSerial == afterIdle) else {
            return false
        }
        afterSettings = settingsSerial
        afterIdle = idleSerial
        freshSettingsCount = settingsCount
        freshIdleCount = idleCount
        return resolve()
    }

    @discardableResult
    public func timeout(token: UInt64, settingsSerial: UInt64, idleSerial: UInt64) -> Bool {
        guard token == serial, state == .waitingZero else { return false }
        markAfter(settingsSerial: max(afterSettings, settingsSerial), idleSerial: max(afterIdle, idleSerial))
        state = .unknown
        return true
    }

    public func unknownAcknowledgementToken() -> UInt64? {
        state == .unknown ? serial : nil
    }

    @discardableResult
    public func acknowledgeUnknown(token: UInt64) -> Bool {
        guard serial == token, state == .unknown else { return false }
        serial &+= 1
        expectedCount = nil
        markAfter(settingsSerial: 0, idleSerial: 0)
        state = .idle
        return true
    }

    public func disconnected(settingsSerial: UInt64, idleSerial: UInt64) {
        if state == .writing || state == .waitingZero {
            markAfter(settingsSerial: max(afterSettings, settingsSerial), idleSerial: max(afterIdle, idleSerial))
            state = .unknown
        }
    }

    private func resolve() -> Bool {
        guard let settings = freshSettingsCount, let idle = freshIdleCount else {
            return false
        }
        if settings == 0 && idle == 0 {
            state = .confirmed
            return true
        }
        if state == .unknown && settings == idle {
            state = .reconciled
        }
        return false
    }

    private func markAfter(settingsSerial: UInt64, idleSerial: UInt64) {
        afterSettings = settingsSerial
        afterIdle = idleSerial
        freshSettingsCount = nil
        freshIdleCount = nil
    }
}

/// A write confirms transport only; a later idle frame with `sleepStateRaw == 1` confirms sleep.
public final class SleepNowTracker {
    public enum State: String, Equatable, Hashable, Sendable {
        case idle = "IDLE"
        case writing = "WRITING"
        case waitingAsleep = "WAITING_ASLEEP"
        case confirmed = "CONFIRMED"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
        case reconciled = "RECONCILED"
    }

    public private(set) var state: State = .idle

    private var serial: UInt64 = 0
    private var afterSample: UInt64 = 0

    public init() {}

    public func begin() -> UInt64? {
        if state == .writing || state == .waitingAsleep || state == .unknown {
            return nil
        }
        afterSample = 0
        state = .writing
        serial &+= 1
        return serial
    }

    public func permitsWrite(token: UInt64) -> Bool {
        token == serial && state == .writing
    }

    @discardableResult
    public func written(token: UInt64, result: GattOperationResult, sampleSerial: UInt64) -> Bool {
        guard token == serial, state == .writing else { return false }
        switch result {
        case .succeeded:
            afterSample = sampleSerial
            state = .waitingAsleep
        case .failed, .cancelled, .rejectedBeforeDispatch:
            state = .failed
        case .unknown:
            afterSample = sampleSerial
            state = .unknown
        }
        return true
    }

    public func observe(sampleSerial: UInt64, sleepStateRaw: Int) -> Bool {
        guard (state == .waitingAsleep || state == .unknown), sampleSerial > afterSample else {
            return false
        }
        afterSample = sampleSerial
        if sleepStateRaw == 1 {
            state = .confirmed
            return true
        }
        if state == .unknown && sleepStateRaw == 0 {
            state = .reconciled
        }
        return false
    }

    @discardableResult
    public func timeout(token: UInt64, sampleSerial: UInt64) -> Bool {
        guard token == serial, state == .waitingAsleep else { return false }
        afterSample = max(afterSample, sampleSerial)
        state = .unknown
        return true
    }

    public func unknownAcknowledgementToken() -> UInt64? {
        state == .unknown ? serial : nil
    }

    @discardableResult
    public func acknowledgeUnknown(token: UInt64) -> Bool {
        guard serial == token, state == .unknown else { return false }
        serial &+= 1
        afterSample = 0
        state = .idle
        return true
    }

    public func disconnected(sampleSerial: UInt64) {
        if state == .writing || state == .waitingAsleep {
            afterSample = max(afterSample, sampleSerial)
            state = .unknown
        }
    }
}

/// Both `0x83` sleep fragments must arrive after transport success and match the full requested week.
public final class SleepScheduleWriteTracker {
    public enum State: String, Equatable, Hashable, Sendable {
        case idle = "IDLE"
        case writing = "WRITING"
        case waitingReadback = "WAITING_READBACK"
        case confirmed = "CONFIRMED"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
        case reconciled = "RECONCILED"
    }

    public private(set) var state: State = .idle
    public private(set) var target: WeeklySleepSchedule?

    private var serial: UInt64 = 0
    private var afterFirst: UInt64 = 0
    private var afterSecond: UInt64 = 0

    private var latestFirst: UInt64 = 0
    private var latestSecond: UInt64 = 0
    private var observedFirst: SleepPart?
    private var observedSecond: SleepPart?
    private var disconnectedInUnknown: Bool = false

    public init() {}

    public func begin(
        schedule: WeeklySleepSchedule,
        firstSerial: UInt64,
        secondSerial: UInt64
    ) -> UInt64? {
        if state == .writing || state == .waitingReadback || state == .unknown {
            return nil
        }
        target = schedule
        baseline(firstSerial: firstSerial, secondSerial: secondSerial)
        disconnectedInUnknown = false
        state = .writing
        serial &+= 1
        return serial
    }

    public func permitsWrite(token: UInt64) -> Bool {
        token == serial && state == .writing
    }

    public func permitsReadbackRefresh(token: UInt64) -> Bool {
        token == serial && state == .waitingReadback
    }

    public func readbackRecoveryToken() -> UInt64? {
        state == .unknown ? serial : nil
    }

    public func permitsReadbackRecovery(token: UInt64) -> Bool {
        readbackRecoveryToken() == token
    }

    @discardableResult
    public func written(
        token: UInt64,
        result: GattOperationResult,
        firstSerial: UInt64,
        secondSerial: UInt64,
        first: SleepPart?,
        second: SleepPart?
    ) -> Bool {
        guard token == serial, state == .writing else { return false }
        _ = (first, second)
        switch result {
        case .succeeded:
            baseline(firstSerial: firstSerial, secondSerial: secondSerial)
            state = .waitingReadback
        case .failed, .cancelled, .rejectedBeforeDispatch:
            state = .failed
        case .unknown:
            baseline(firstSerial: firstSerial, secondSerial: secondSerial)
            state = .unknown
        }
        return true
    }

    public func canConfirm(
        firstSerial: UInt64,
        secondSerial: UInt64,
        first: SleepPart?,
        second: SleepPart?,
        allowSameConnectionMatch: Bool = false
    ) -> Bool {
        guard state == .waitingReadback || state == .unknown else { return false }
        guard firstSerial >= latestFirst, secondSerial >= latestSecond else { return false }
        if firstSerial == latestFirst && latestFirst > afterFirst && first != observedFirst {
            return false
        }
        if secondSerial == latestSecond && latestSecond > afterSecond && second != observedSecond {
            return false
        }
        if state == .unknown && (!allowSameConnectionMatch || disconnectedInUnknown) {
            return false
        }
        return matches(firstSerial: firstSerial, secondSerial: secondSerial, first: first, second: second)
    }

    public func observe(
        firstSerial: UInt64,
        secondSerial: UInt64,
        first: SleepPart?,
        second: SleepPart?,
        allowSameConnectionMatch: Bool = false
    ) -> Bool {
        guard state == .waitingReadback || state == .unknown else { return false }
        guard firstSerial >= latestFirst, secondSerial >= latestSecond else { return false }
        if firstSerial == latestFirst && latestFirst > afterFirst && first != observedFirst {
            return false
        }
        if secondSerial == latestSecond && latestSecond > afterSecond && second != observedSecond {
            return false
        }
        if firstSerial > latestFirst {
            latestFirst = firstSerial
            observedFirst = first
        }
        if secondSerial > latestSecond {
            latestSecond = secondSerial
            observedSecond = second
        }
        if state == .unknown && firstSerial > afterFirst && secondSerial > afterSecond,
           WeeklySleepSchedule.fromReadback(first: first, second: second) != nil {
            if allowSameConnectionMatch
                && !disconnectedInUnknown
                && matches(firstSerial: firstSerial, secondSerial: secondSerial, first: first, second: second) {
                state = .confirmed
            } else {
                state = .reconciled
            }
            return true
        }
        guard state == .waitingReadback,
              matches(firstSerial: firstSerial, secondSerial: secondSerial, first: first, second: second) else {
            return false
        }
        state = .confirmed
        return true
    }

    @discardableResult
    public func timeout(token: UInt64, firstSerial: UInt64, secondSerial: UInt64) -> Bool {
        guard token == serial, state == .waitingReadback else { return false }
        baseline(firstSerial: max(latestFirst, firstSerial), secondSerial: max(latestSecond, secondSerial))
        state = .unknown
        return true
    }

    public func unknownAcknowledgementToken() -> UInt64? {
        state == .unknown ? serial : nil
    }

    @discardableResult
    public func acknowledgeUnknown(token: UInt64) -> Bool {
        guard serial == token, state == .unknown else { return false }
        serial &+= 1
        target = nil
        baseline(firstSerial: 0, secondSerial: 0)
        disconnectedInUnknown = false
        state = .idle
        return true
    }

    public func disconnected(firstSerial: UInt64, secondSerial: UInt64) {
        if state == .writing || state == .waitingReadback || state == .unknown {
            baseline(firstSerial: max(latestFirst, firstSerial), secondSerial: max(latestSecond, secondSerial))
            disconnectedInUnknown = true
            state = .unknown
        }
    }

    private func baseline(firstSerial: UInt64, secondSerial: UInt64) {
        afterFirst = firstSerial
        afterSecond = secondSerial
        latestFirst = firstSerial
        latestSecond = secondSerial
        observedFirst = nil
        observedSecond = nil
    }

    private func matches(
        firstSerial: UInt64,
        secondSerial: UInt64,
        first: SleepPart?,
        second: SleepPart?
    ) -> Bool {
        firstSerial > afterFirst
            && secondSerial > afterSecond
            && WeeklySleepSchedule.fromReadback(first: first, second: second)?.days == target?.days
    }
}

/// Host owns serials/freshness; typed feedback is emitted in protocol-observation order.
public enum OrdinaryWriteReadback {
    public enum Event: String, Equatable, Hashable, Sendable {
        case confirmed = "CONFIRMED"
        case reconciled = "RECONCILED"
        case clearFailed = "CLEAR_FAILED"
    }

    @discardableResult
    public static func settings(
        tracker: SettingsWriteTracker,
        recovery: MachineWriteRecoveryState,
        serial: UInt64,
        frame: CoffeeSettings,
        clearRecord: (() throws -> Bool)? = nil,
        allowBoilerReconciliation: Bool = false,
        publish: (Event) -> Void
    ) -> Bool {
        let clearFn = clearRecord ?? { recovery.clear() }
        let previous = tracker.state
        if tracker.observe(sampleSerial: serial, settings: frame, reconcileBoilerMismatch: allowBoilerReconciliation) {
            publish(.confirmed)
        } else if previous != .reconciled && tracker.state == .reconciled {
            publish(.reconciled)
        }
        let reconciledBoiler = allowBoilerReconciliation
            && tracker.state == .reconciled
            && SettingsReadbackPolicy.isBoiler(tracker.change)
        return clearIfConfirmed(
            confirmed: tracker.state == .confirmed || reconciledBoiler,
            kind: .setting,
            recovery: recovery,
            clearRecord: clearFn,
            publish: publish
        )
    }

    @discardableResult
    public static func reboundBoiler(
        tracker: SettingsWriteTracker,
        recovery: MachineWriteRecoveryState,
        token: UInt64,
        intent: MachineSettingChange?,
        serial: UInt64,
        clearRecord: () throws -> Bool,
        publish: (Event) -> Void
    ) -> Bool {
        guard tracker.ownsBoilerObservation(token: token, target: intent) else { return false }
        if tracker.observeReboundBoiler(token: token, target: intent, sampleSerial: serial) {
            publish(.reconciled)
        }
        return clearIfConfirmed(
            confirmed: tracker.state == .reconciled,
            kind: .setting,
            recovery: recovery,
            clearRecord: clearRecord,
            publish: publish
        )
    }

    @discardableResult
    public static func sleep(
        tracker: SleepNowTracker,
        recovery: MachineWriteRecoveryState,
        serial: UInt64,
        sleepState: Int,
        clearRecord: (() throws -> Bool)? = nil,
        publish: (Event) -> Void
    ) -> Bool {
        let clearFn = clearRecord ?? { recovery.clear() }
        let previous = tracker.state
        if tracker.observe(sampleSerial: serial, sleepStateRaw: sleepState) {
            publish(.confirmed)
        } else if previous == .unknown && tracker.state == .reconciled {
            publish(.reconciled)
        }
        return clearIfConfirmed(
            confirmed: tracker.state == .confirmed,
            kind: .sleepNow,
            recovery: recovery,
            clearRecord: clearFn,
            publish: publish
        )
    }

    @discardableResult
    public static func schedule(
        tracker: SleepScheduleWriteTracker,
        recovery: MachineWriteRecoveryState,
        fresh: Bool,
        firstSerial: UInt64,
        secondSerial: UInt64,
        first: SleepPart?,
        second: SleepPart?,
        clearRecord: (() throws -> Bool)? = nil,
        allowSameConnectionMatch: Bool = false,
        publish: (Event) -> Void
    ) -> Bool {
        let clearFn = clearRecord ?? { recovery.clear() }
        if fresh && tracker.observe(
            firstSerial: firstSerial,
            secondSerial: secondSerial,
            first: first,
            second: second,
            allowSameConnectionMatch: allowSameConnectionMatch
        ) {
            if tracker.state == .confirmed {
                publish(.confirmed)
            } else {
                publish(.reconciled)
            }
        }
        return clearIfConfirmed(
            confirmed: tracker.state == .confirmed,
            kind: .sleepSchedule,
            recovery: recovery,
            clearRecord: clearFn,
            publish: publish
        )
    }

    private static func clearIfConfirmed(
        confirmed: Bool,
        kind: MachineWriteRecoveryState.Kind,
        recovery: MachineWriteRecoveryState,
        clearRecord: () throws -> Bool,
        publish: (Event) -> Void
    ) -> Bool {
        guard confirmed, recovery.kind == kind else { return false }
        let cleared = (try? clearRecord()) ?? false
        if !cleared {
            publish(.clearFailed)
        }
        return true
    }
}

/// Readback correlation and durable clear for cup resets.
public enum CupResetReadback {
    public enum Event: String, Equatable, Hashable, Sendable {
        case confirmed = "CONFIRMED"
        case reconciled = "RECONCILED"
        case clearFailed = "CLEAR_FAILED"
    }

    public enum Sample: Equatable, Hashable, Sendable {
        case settings(serial: UInt64, count: Int)
        case idle(serial: UInt64, count: Int)
    }

    public static func observe(
        tracker: CupResetTracker,
        recovery: MachineWriteRecoveryState,
        sample: Sample,
        clearRecord: (() throws -> Bool)? = nil
    ) -> [Event] {
        let clearFn = clearRecord ?? { recovery.clear() }
        return reduce(tracker: tracker, recovery: recovery, clearRecord: clearFn) {
            switch sample {
            case let .settings(serial, count):
                return tracker.observeSettings(sampleSerial: serial, count: count)
            case let .idle(serial, count):
                return tracker.observeIdle(sampleSerial: serial, count: count)
            }
        }
    }

    public static func observePair(
        tracker: CupResetTracker,
        recovery: MachineWriteRecoveryState,
        settingsSerial: UInt64,
        settingsCount: Int,
        idleSerial: UInt64,
        idleCount: Int,
        clearRecord: (() throws -> Bool)? = nil
    ) -> [Event] {
        let clearFn = clearRecord ?? { recovery.clear() }
        return reduce(tracker: tracker, recovery: recovery, clearRecord: clearFn) {
            tracker.observePair(
                settingsSerial: settingsSerial,
                settingsCount: settingsCount,
                idleSerial: idleSerial,
                idleCount: idleCount
            )
        }
    }

    private static func reduce(
        tracker: CupResetTracker,
        recovery: MachineWriteRecoveryState,
        clearRecord: () throws -> Bool,
        observe: () -> Bool
    ) -> [Event] {
        let previous = tracker.state
        let confirmed = observe()
        let clearFailed = tracker.state == .confirmed
            && recovery.kind == .cupReset
            && !((try? clearRecord()) ?? false)
        var events: [Event] = []
        if confirmed {
            events.append(.confirmed)
        } else if previous == .unknown && tracker.state == .reconciled {
            events.append(.reconciled)
        }
        if clearFailed {
            events.append(.clearFailed)
        }
        return events
    }
}

/// Shared tare outcome; a GATT write is not evidence that the scale has zeroed.
public final class StandaloneTare: @unchecked Sendable {
    public struct Storage: Sendable {
        public let read: @Sendable () throws -> Bool
        public let write: @Sendable (Bool) throws -> Bool

        public init(
            read: @escaping @Sendable () throws -> Bool,
            write: @escaping @Sendable (Bool) throws -> Bool
        ) {
            self.read = read
            self.write = write
        }

        public static func volatile() -> Storage {
            final class Box: @unchecked Sendable {
                private let lock = NSLock()
                private var pending = false
                func read() -> Bool { lock.withLock { pending } }
                func write(_ value: Bool) -> Bool { lock.withLock { pending = value; return true } }
            }
            let box = Box()
            return Storage(read: { box.read() }, write: { box.write($0) })
        }

        public static func barrier(_ barrier: TarePersistenceBarrier) -> Storage {
            Storage(read: { barrier.read() }, write: { barrier.write(pending: $0) })
        }
    }

    public enum State: String, Equatable, Hashable, Sendable {
        case idle = "IDLE"
        case writing = "WRITING"
        case waitingZero = "WAITING_ZERO"
        case confirmed = "CONFIRMED"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
    }

    private let lock = NSLock()
    private let storage: Storage
    private let clock: @Sendable () -> Int64
    private var unknownSinceMs: Int64?
    private var _state: State

    public var state: State {
        lock.withLock { _state }
    }

    public var unresolved: Bool {
        lock.withLock { _state == .writing || _state == .waitingZero || _state == .unknown }
    }

    private var priorUnknown: Bool = false
    private var bestEffort: Bool = false
    private var serial: UInt64 = 0
    private var writtenAt: Int64 = 0
    private var writtenAfterSample: UInt64 = 0
    private var deadline: Int64?

    public var generation: UInt64 {
        lock.withLock { serial }
    }

    public init(
        storage: Storage = .volatile(),
        clock: @escaping @Sendable () -> Int64
    ) {
        self.storage = storage
        self.clock = clock
        // Direct initialization preserves `unknownSinceMs == nil` when restored from durable storage,
        // so there is no old live observation to exclude on retry after restart.
        let initialPending = (try? storage.read()) ?? true
        self._state = initialPending ? .unknown : .idle
    }

    public func canRetryUnknownTare(readingAtMs: Int64) -> Bool {
        lock.withLock {
            guard _state == .unknown else { return false }
            guard let unknownAt = unknownSinceMs else { return true }
            return readingAtMs > unknownAt
        }
    }

    public func begin(bestEffort: Bool = false) -> UInt64? {
        lock.withLock {
            if _state == .writing || _state == .waitingZero {
                return nil
            }
            deadline = nil
            priorUnknown = (_state == .unknown)
            self.bestEffort = bestEffort
            if !bestEffort && !persist(pending: true) {
                transitionLocked(to: .unknown)
                return nil
            }
            transitionLocked(to: .writing)
            serial &+= 1
            return serial
        }
    }

    @discardableResult
    public func written(token: UInt64, result: GattOperationResult, sampleSerial: UInt64) -> Bool {
        lock.withLock {
            guard token == serial, _state == .writing else { return false }
            switch result {
            case .succeeded:
                writtenAfterSample = sampleSerial
                writtenAt = clock()
                deadline = writtenAt + 5_000
                transitionLocked(to: .waitingZero)
            case .failed, .cancelled, .rejectedBeforeDispatch:
                if priorUnknown {
                    transitionLocked(to: .unknown)
                } else if bestEffort {
                    transitionLocked(to: .idle)
                } else if !persist(pending: false) {
                    transitionLocked(to: .unknown)
                } else {
                    transitionLocked(to: .failed)
                }
            case .unknown:
                transitionLocked(to: settleUnconfirmedLocked())
            }
            return true
        }
    }

    public func sample(sampleSerial: UInt64, hundredthsGram: Int, capturedAtMs: Int64? = nil) {
        lock.withLock {
            tickLocked()
            guard _state == .waitingZero, sampleSerial > writtenAfterSample else { return }
            writtenAfterSample = sampleSerial
            if let capturedAtMs,
               capturedAtMs <= writtenAt || !TelemetryFreshness.isFresh(atMs: capturedAtMs, nowMs: clock()) {
                return
            }
            if ScaleReadingPolicy.isNearZero(hundredthsGram) {
                let clearRequired = !bestEffort || priorUnknown
                transitionLocked(to: (!clearRequired || persist(pending: false)) ? .confirmed : .unknown)
            }
        }
    }

    public func tick() {
        lock.withLock {
            tickLocked()
        }
    }

    public func timeout(token: UInt64) {
        lock.withLock {
            if token == serial && _state == .waitingZero {
                transitionLocked(to: settleUnconfirmedLocked())
            }
        }
    }

    public func disconnected() {
        lock.withLock {
            if _state == .writing || _state == .waitingZero {
                transitionLocked(to: settleUnconfirmedLocked())
            }
        }
    }

    /// Explicit human-confirmed reset after inspecting the physical scale. Never invoked automatically.
    @discardableResult
    public func acknowledgeUnknown() -> Bool {
        lock.withLock {
            guard _state == .unknown else { return false }
            guard persist(pending: false) else { return false }
            priorUnknown = false
            bestEffort = false
            deadline = nil
            serial &+= 1
            transitionLocked(to: .idle)
            return true
        }
    }

    private func tickLocked() {
        if _state == .waitingZero, let deadline, clock() >= deadline {
            transitionLocked(to: settleUnconfirmedLocked())
        }
    }

    private func transitionLocked(to next: State) {
        unknownSinceMs = (next == .unknown) ? clock() : nil
        _state = next
    }

    private func settleUnconfirmedLocked() -> State {
        (bestEffort && !priorUnknown) ? .idle : .unknown
    }

    private func persist(pending: Bool) -> Bool {
        (try? storage.write(pending)) ?? false
    }
}

/// Product authorization for a manual tare still waiting in the scale queue.
public enum StandaloneTareDispatchPermit {
    public static func allows(
        originalAddress: String?,
        currentAddress: String?,
        sameHub: Bool,
        ready: Bool,
        manualShot: Bool,
        shotState: ExtractionState
    ) -> Bool {
        guard let originalAddress,
              let originalId = DeviceIdentity(parsing: originalAddress),
              originalId.matches(currentAddress) else {
            return false
        }
        return sameHub && ready && !manualShot && DeviceConnectionGate.mayChangeScale(state: shotState)
    }
}

/// Pure caller policy for machine writes; transport freshness remains in `DeviceSession`.
public enum MachineWriteDispatchPermit {
    public enum Request {
        case setting(SettingsWriteTracker)
        case boilerSettingsRefresh(SettingsWriteTracker)
        case boilerSettingsRecovery(SettingsWriteTracker)
        case cupReset(CupResetTracker)
        case cupResetSettingsRefresh(CupResetTracker)
        case sleep(SleepNowTracker)
        case schedule(SleepScheduleWriteTracker)
        case scheduleReadbackRefresh(SleepScheduleWriteTracker)
        case scheduleReadbackRecovery(SleepScheduleWriteTracker)
    }

    public struct Context {
        public let recovery: MachineWriteRecoveryState
        public let originalAddress: String?
        public let currentAddress: String?
        public let manualShotActive: Bool
        public let shotRecoveryPending: Bool
        public let shotActive: Bool
        public let preparationActive: Bool

        public init(
            recovery: MachineWriteRecoveryState,
            originalAddress: String?,
            currentAddress: String?,
            manualShotActive: Bool,
            shotRecoveryPending: Bool,
            shotActive: Bool,
            preparationActive: Bool
        ) {
            self.recovery = recovery
            self.originalAddress = originalAddress
            self.currentAddress = currentAddress
            self.manualShotActive = manualShotActive
            self.shotRecoveryPending = shotRecoveryPending
            self.shotActive = shotActive
            self.preparationActive = preparationActive
        }
    }

    public static func allows(token: UInt64, request: Request, context: Context) -> Bool {
        let kind: MachineWriteRecoveryState.Kind
        let ownsWrite: Bool
        switch request {
        case .setting(let tracker):
            kind = .setting
            ownsWrite = tracker.permitsWrite(token: token)
        case .boilerSettingsRefresh(let tracker):
            kind = .setting
            ownsWrite = tracker.permitsBoilerRefresh(token: token)
        case .boilerSettingsRecovery(let tracker):
            kind = .setting
            ownsWrite = tracker.permitsBoilerRecovery(token: token)
        case .cupReset(let tracker):
            kind = .cupReset
            ownsWrite = tracker.permitsWrite(token: token)
        case .cupResetSettingsRefresh(let tracker):
            kind = .cupReset
            ownsWrite = tracker.permitsSettingsRefresh(token: token)
        case .sleep(let tracker):
            kind = .sleepNow
            ownsWrite = tracker.permitsWrite(token: token)
        case .schedule(let tracker):
            kind = .sleepSchedule
            ownsWrite = tracker.permitsWrite(token: token)
        case .scheduleReadbackRefresh(let tracker):
            kind = .sleepSchedule
            ownsWrite = tracker.permitsReadbackRefresh(token: token)
        case .scheduleReadbackRecovery(let tracker):
            kind = .sleepSchedule
            ownsWrite = tracker.permitsReadbackRecovery(token: token)
        }
        guard let original = context.originalAddress,
              let originalId = DeviceIdentity(parsing: original) else {
            return false
        }
        return ownsWrite
            && context.recovery.kind == kind
            && context.recovery.address == originalId.canonical
            && originalId.matches(context.currentAddress)
            && !context.manualShotActive
            && !context.shotRecoveryPending
            && !context.shotActive
            && !context.preparationActive
    }
}

/// Owner-thread readback deadline coordination; host provides scheduling and live serials.
public final class MachineWriteWatchdog {
    public struct Serials: Equatable, Hashable, Sendable {
        public let settings: UInt64
        public let cupSettings: UInt64
        public let cupIdle: UInt64
        public let sleepFirst: UInt64
        public let sleepSecond: UInt64
        public let sleep: UInt64

        public init(
            settings: UInt64,
            cupSettings: UInt64,
            cupIdle: UInt64,
            sleepFirst: UInt64,
            sleepSecond: UInt64,
            sleep: UInt64
        ) {
            self.settings = settings
            self.cupSettings = cupSettings
            self.cupIdle = cupIdle
            self.sleepFirst = sleepFirst
            self.sleepSecond = sleepSecond
            self.sleep = sleep
        }
    }

    public enum Request {
        case setting(SettingsWriteTracker)
        case cupReset(CupResetTracker)
        case schedule(SleepScheduleWriteTracker)
        case sleep(SleepNowTracker)
    }

    private let schedule: (Int64, @escaping () -> Void) -> Void
    private let currentSerials: () -> Serials

    public init(
        schedule: @escaping (Int64, @escaping () -> Void) -> Void,
        currentSerials: @escaping () -> Serials
    ) {
        self.schedule = schedule
        self.currentSerials = currentSerials
    }

    public func awaitReadback(
        token: UInt64,
        request: Request,
        onExpired: @escaping (Serials) -> Void
    ) {
        let delayMs: Int64
        switch request {
        case .setting: delayMs = 6_000
        case .cupReset: delayMs = 12_000
        case .schedule: delayMs = 10_000
        case .sleep: delayMs = 12_000
        }
        schedule(delayMs) { [currentSerials] in
            let serials = currentSerials()
            let expired: Bool
            switch request {
            case .setting(let tracker):
                expired = tracker.timeout(token: token, sampleSerial: serials.settings)
            case .cupReset(let tracker):
                expired = tracker.timeout(token: token, settingsSerial: serials.cupSettings, idleSerial: serials.cupIdle)
            case .schedule(let tracker):
                expired = tracker.timeout(token: token, firstSerial: serials.sleepFirst, secondSerial: serials.sleepSecond)
            case .sleep(let tracker):
                expired = tracker.timeout(token: token, sampleSerial: serials.sleep)
            }
            if expired {
                onExpired(serials)
            }
        }
    }
}

/// Transaction activity only; device identity and readback qualification stay separate.
public enum MachineRecoveryActivity {
    public static func isBusy(_ state: CupResetTracker.State) -> Bool {
        state == .writing || state == .waitingZero
    }

    public static func isBusy(_ state: SettingsWriteTracker.State) -> Bool {
        state == .writing || state == .waitingReadback
    }

    public static func isBusy(_ state: SleepScheduleWriteTracker.State) -> Bool {
        state == .writing || state == .waitingReadback
    }

    public static func isBusy(_ state: SleepNowTracker.State) -> Bool {
        state == .writing || state == .waitingAsleep
    }

    public static func isBusy(_ state: BrewPreparation.State) -> Bool {
        state != .idle && state != .failed && state != .unknown && state != .cancelWritten
    }

    public static func available(
        kind: MachineWriteRecoveryState.Kind?,
        cup: CupResetTracker.State,
        setting: SettingsWriteTracker.State,
        schedule: SleepScheduleWriteTracker.State,
        sleep: SleepNowTracker.State,
        brew: BrewPreparation.State,
        shotPending: Bool,
        shotActive: Bool
    ) -> Bool {
        switch kind {
        case .cupReset: return !isBusy(cup)
        case .setting: return !isBusy(setting)
        case .sleepSchedule: return !isBusy(schedule)
        case .sleepNow: return !isBusy(sleep)
        case .brewWait: return !shotPending && !shotActive && !isBusy(brew)
        case .unknown, nil: return false
        }
    }
}

/// Registers a durable write intent before BLE submission.
public enum MachineWriteRegistration {
    public enum Result: Equatable, Hashable, Sendable {
        case registered(token: UInt64)
        case busy
        case recordFailed
    }

    public enum Request {
        case setting(tracker: SettingsWriteTracker, change: MachineSettingChange, sampleSerial: UInt64)
        case cupReset(tracker: CupResetTracker, expectedCount: Int, settingsSerial: UInt64, idleSerial: UInt64)
        case schedule(tracker: SleepScheduleWriteTracker, target: WeeklySleepSchedule, firstSerial: UInt64, secondSerial: UInt64, first: SleepPart?, second: SleepPart?)
        case sleep(tracker: SleepNowTracker, sampleSerial: UInt64)
        case brewWait(tracker: BrewPreparation, profileId: String, temperatureC: Int)
    }

    public static func begin(
        recovery: MachineWriteRecoveryState,
        address: String?,
        request: Request
    ) -> Result {
        let kind: MachineWriteRecoveryState.Kind
        let token: UInt64?
        switch request {
        case let .setting(tracker, change, _):
            kind = .setting
            token = tracker.begin(change)
        case let .cupReset(tracker, expectedCount, _, _):
            kind = .cupReset
            token = (try? tracker.begin(count: expectedCount)) ?? nil
        case let .schedule(tracker, target, firstSerial, secondSerial, _, _):
            kind = .sleepSchedule
            token = tracker.begin(schedule: target, firstSerial: firstSerial, secondSerial: secondSerial)
        case let .sleep(tracker, _):
            kind = .sleepNow
            token = tracker.begin()
        case let .brewWait(tracker, profileId, temperatureC):
            kind = .brewWait
            token = tracker.begin(profile: profileId, target: temperatureC)
        }
        guard let token else { return .busy }
        if recovery.arm(kind: kind, address: address) {
            return .registered(token: token)
        }
        let failure = GattOperationResult.failed(reason: "safety record unavailable")
        switch request {
        case let .setting(tracker, _, sampleSerial):
            tracker.written(token: token, result: failure, sampleSerial: sampleSerial)
        case let .cupReset(tracker, _, settingsSerial, idleSerial):
            tracker.written(token: token, result: failure, settingsSerial: settingsSerial, idleSerial: idleSerial)
        case let .schedule(tracker, _, firstSerial, secondSerial, first, second):
            tracker.written(token: token, result: failure, firstSerial: firstSerial, secondSerial: secondSerial, first: first, second: second)
        case let .sleep(tracker, sampleSerial):
            tracker.written(token: token, result: failure, sampleSerial: sampleSerial)
        case let .brewWait(tracker, _, _):
            tracker.consumed()
        }
        return .recordFailed
    }
}

/// Applies transport callbacks only. No transport, storage, timer, or automatic retry.
public enum MachineWriteResult {
    public enum Outcome: String, Equatable, Hashable, Sendable {
        case ignored = "IGNORED"
        case waiting = "WAITING"
        case confirmed = "CONFIRMED"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
    }

    public enum Request {
        case setting(tracker: SettingsWriteTracker, sampleSerial: UInt64)
        case cupReset(tracker: CupResetTracker, settingsSerial: UInt64, idleSerial: UInt64)
        case schedule(tracker: SleepScheduleWriteTracker, firstSerial: UInt64, secondSerial: UInt64, first: SleepPart?, second: SleepPart?)
        case sleep(tracker: SleepNowTracker, sampleSerial: UInt64)
        case brewWait(tracker: BrewPreparation, sampleSerial: UInt64)
    }

    public static func apply(
        token: UInt64,
        result: GattOperationResult,
        request: Request
    ) -> Outcome {
        switch request {
        case let .setting(tracker, sampleSerial):
            guard tracker.written(token: token, result: result, sampleSerial: sampleSerial) else { return .ignored }
            switch tracker.state {
            case .waitingReadback: return .waiting
            case .failed: return .failed
            case .unknown: return .unknown
            default: return .ignored
            }
        case let .cupReset(tracker, settingsSerial, idleSerial):
            guard tracker.written(token: token, result: result, settingsSerial: settingsSerial, idleSerial: idleSerial) else { return .ignored }
            switch tracker.state {
            case .waitingZero: return .waiting
            case .failed: return .failed
            case .unknown: return .unknown
            default: return .ignored
            }
        case let .schedule(tracker, firstSerial, secondSerial, first, second):
            guard tracker.written(token: token, result: result, firstSerial: firstSerial, secondSerial: secondSerial, first: first, second: second) else { return .ignored }
            switch tracker.state {
            case .waitingReadback: return .waiting
            case .confirmed: return .confirmed
            case .failed: return .failed
            case .unknown: return .unknown
            default: return .ignored
            }
        case let .sleep(tracker, sampleSerial):
            guard tracker.written(token: token, result: result, sampleSerial: sampleSerial) else { return .ignored }
            switch tracker.state {
            case .waitingAsleep: return .waiting
            case .failed: return .failed
            case .unknown: return .unknown
            default: return .ignored
            }
        case let .brewWait(tracker, sampleSerial):
            guard tracker.written(token: token, result: result, sampleSerial: sampleSerial) else { return .ignored }
            switch tracker.state {
            case .waitingTemp: return .waiting
            case .failed: return .failed
            case .unknown: return .unknown
            default: return .ignored
            }
        }
    }
}

/// Explicit human acknowledgement of a pending machine-write recovery record.
public enum MachineWriteAcknowledgement {
    public enum Result: String, Equatable, Hashable, Sendable {
        case waiting = "WAITING"
        case clearFailed = "CLEAR_FAILED"
        case acknowledged = "ACKNOWLEDGED"
    }

    public enum Request: Equatable, Sendable {
        case cupReset(evidence: MachineWriteRecoveryState.CupResetEvidence, afterSettingsSerial: UInt64, afterIdleSerial: UInt64)
        case setting(evidence: MachineWriteRecoveryState.SettingEvidence, afterSettingsSerial: UInt64)
        case schedule(evidence: MachineWriteRecoveryState.ScheduleEvidence, afterFirstSerial: UInt64, afterSecondSerial: UInt64)
        case sleep(evidence: MachineWriteRecoveryState.SleepEvidence, afterSleepSerial: UInt64)
        case brewWait(evidence: MachineWriteRecoveryState.BrewWaitEvidence, afterIdleSerial: UInt64)
    }

    public static func acknowledge(
        recovery: MachineWriteRecoveryState,
        ready: Bool,
        request: Request,
        expectedOwner: RecoveryOwnership? = nil
    ) -> Result {
        guard ready else { return .waiting }
        let eligible: Bool
        switch request {
        case let .cupReset(evidence, afterSettingsSerial, afterIdleSerial):
            eligible = recovery.canClearCupReset(
                evidence: evidence,
                afterSettingsSerial: afterSettingsSerial,
                afterIdleSerial: afterIdleSerial
            )
        case let .setting(evidence, afterSettingsSerial):
            eligible = recovery.canClearSetting(evidence: evidence, afterSettingsSerial: afterSettingsSerial)
        case let .schedule(evidence, afterFirstSerial, afterSecondSerial):
            eligible = recovery.canClearSchedule(
                evidence: evidence,
                afterFirstSerial: afterFirstSerial,
                afterSecondSerial: afterSecondSerial
            )
        case let .sleep(evidence, afterSleepSerial):
            eligible = recovery.canClearSleep(evidence: evidence, afterSleepSerial: afterSleepSerial)
        case let .brewWait(evidence, afterIdleSerial):
            eligible = recovery.canClearBrewWait(evidence: evidence, afterIdleSerial: afterIdleSerial)
        }
        guard eligible, expectedOwner == nil || recovery.owns(expectedOwner) else {
            return .waiting
        }
        let cleared = expectedOwner != nil ? recovery.clear(owner: expectedOwner) : recovery.clear()
        return cleared ? .acknowledged : .clearFailed
    }
}

/// Owner-thread invalidation of machine-write evidence on disconnect.
public final class MachineWriteDisconnection {
    public struct Samples: Equatable, Hashable, Sendable {
        public let settings: UInt64
        public let cupSettings: UInt64
        public let cupIdle: UInt64
        public let sleepFirst: UInt64
        public let sleepSecond: UInt64
        public let sleep: UInt64

        public init(
            settings: UInt64,
            cupSettings: UInt64,
            cupIdle: UInt64,
            sleepFirst: UInt64,
            sleepSecond: UInt64,
            sleep: UInt64
        ) {
            self.settings = settings
            self.cupSettings = cupSettings
            self.cupIdle = cupIdle
            self.sleepFirst = sleepFirst
            self.sleepSecond = sleepSecond
            self.sleep = sleep
        }
    }

    private let settings: SettingsWriteTracker
    private let cups: CupResetTracker
    private let schedule: SleepScheduleWriteTracker
    private let sleep: SleepNowTracker
    private let brew: BrewPreparation

    public init(
        settings: SettingsWriteTracker,
        cups: CupResetTracker,
        schedule: SleepScheduleWriteTracker,
        sleep: SleepNowTracker,
        brew: BrewPreparation
    ) {
        self.settings = settings
        self.cups = cups
        self.schedule = schedule
        self.sleep = sleep
        self.brew = brew
    }

    public func apply(_ samples: Samples) {
        settings.disconnected(sampleSerial: samples.settings)
        cups.disconnected(settingsSerial: samples.cupSettings, idleSerial: samples.cupIdle)
        schedule.disconnected(firstSerial: samples.sleepFirst, secondSerial: samples.sleepSecond)
        sleep.disconnected(sampleSerial: samples.sleep)
        brew.disconnected()
    }
}

/// Pure policy for auto-clearing stale unconfirmed machine write reminders on same-device live status
/// and evaluating explicit user dismissal without emitting BLE writes.
public enum MachineWriteAutoClearPolicy {
    public enum LiveStatusFrame: String, Equatable, Hashable, Sendable {
        case idleAwakeClear = "IDLE_AWAKE_CLEAR"
        case idleAsleep = "IDLE_ASLEEP"
        case idleOther = "IDLE_OTHER"
        case extractionActive = "EXTRACTION_ACTIVE"
        case extractionBrewWait = "EXTRACTION_BREW_WAIT"
        case settings = "SETTINGS"
        case sleepPart = "SLEEP_PART"
    }

    public static let recoveryReadbackGraceMs: Int64 = 3_500
    public static let recoveryReadbackCooldownMs: Int64 = 15_000

    /// Classifies a live `0x80` `ExtractionTelemetry` frame using both `valveOpen` (`statusBits & 0x40`)
    /// and `brewWait` (`statusBits & 0x20`):
    /// - `valveOpen == true` (`0x40` pumping or `0x60` active bloom `闷蒸`) -> `.extractionActive`
    /// - `!valveOpen && brewWait` (`0x20` Studio `0x11` preheat wait) -> `.extractionBrewWait`
    /// - `!valveOpen && !brewWait` (`0x00` valve-closing tail) -> `nil` (wait for `0x40` idle)
    public static func classifyExtractionFrame(valveOpen: Bool, brewWait: Bool) -> LiveStatusFrame? {
        if valveOpen {
            return .extractionActive
        }
        if brewWait {
            return .extractionBrewWait
        }
        return nil
    }

    public struct RecoveryReadbackRefreshFacts: Equatable, Sendable {
        public let recoveryKind: MachineWriteRecoveryState.Kind?
        public let recoveryMatchesConnectedDevice: Bool
        public let connectedReady: Bool
        public let downlinkControlUnresponsive: Bool
        public let opaqueV2RecoveryFence: Bool
        public let splitOwned: Bool
        public let awakeClearIdleFresh: Bool
        public let extractionActive: Bool
        public let shotRecoveryPending: Bool
        public let leverActive: Bool
        public let otherWriteBusy: Bool
        public let refreshBusy: Bool
        public let canRefreshStaleSettings: Bool
        public let specificRecoveryRefreshEligible: Bool
        public let alreadyHasFreshEvidence: Bool
        public let settingsState: SettingsWriteTracker.State
        public let cupResetState: CupResetTracker.State
        public let scheduleState: SleepScheduleWriteTracker.State
        public let elapsedSinceObservedMs: Int64
        public let elapsedSinceLastRefreshMs: Int64?

        public init(
            recoveryKind: MachineWriteRecoveryState.Kind?,
            recoveryMatchesConnectedDevice: Bool,
            connectedReady: Bool,
            downlinkControlUnresponsive: Bool,
            opaqueV2RecoveryFence: Bool,
            splitOwned: Bool,
            awakeClearIdleFresh: Bool,
            extractionActive: Bool,
            shotRecoveryPending: Bool,
            leverActive: Bool,
            otherWriteBusy: Bool,
            refreshBusy: Bool,
            canRefreshStaleSettings: Bool,
            specificRecoveryRefreshEligible: Bool,
            alreadyHasFreshEvidence: Bool,
            settingsState: SettingsWriteTracker.State,
            cupResetState: CupResetTracker.State,
            scheduleState: SleepScheduleWriteTracker.State,
            elapsedSinceObservedMs: Int64,
            elapsedSinceLastRefreshMs: Int64?
        ) {
            self.recoveryKind = recoveryKind
            self.recoveryMatchesConnectedDevice = recoveryMatchesConnectedDevice
            self.connectedReady = connectedReady
            self.downlinkControlUnresponsive = downlinkControlUnresponsive
            self.opaqueV2RecoveryFence = opaqueV2RecoveryFence
            self.splitOwned = splitOwned
            self.awakeClearIdleFresh = awakeClearIdleFresh
            self.extractionActive = extractionActive
            self.shotRecoveryPending = shotRecoveryPending
            self.leverActive = leverActive
            self.otherWriteBusy = otherWriteBusy
            self.refreshBusy = refreshBusy
            self.canRefreshStaleSettings = canRefreshStaleSettings
            self.specificRecoveryRefreshEligible = specificRecoveryRefreshEligible
            self.alreadyHasFreshEvidence = alreadyHasFreshEvidence
            self.settingsState = settingsState
            self.cupResetState = cupResetState
            self.scheduleState = scheduleState
            self.elapsedSinceObservedMs = elapsedSinceObservedMs
            self.elapsedSinceLastRefreshMs = elapsedSinceLastRefreshMs
        }
    }

    /// Pure gate deciding whether a residual `setting` / `cupReset` / `sleepSchedule` recovery record
    /// (including same-connection `cupReset` `.unknown` and post-restart `.idle` trackers) should trigger
    /// a bounded read-only `0x01` readback refresh so fresh `0x83` frames arrive and auto-clear safely.
    public static func shouldRequestRecoveryReadback(_ facts: RecoveryReadbackRefreshFacts) -> Bool {
        guard let kind = facts.recoveryKind else { return false }
        switch kind {
        case .setting, .cupReset, .sleepSchedule:
            break
        case .sleepNow, .brewWait, .unknown:
            return false
        }
        guard facts.recoveryMatchesConnectedDevice,
              facts.connectedReady,
              !facts.downlinkControlUnresponsive,
              !facts.opaqueV2RecoveryFence,
              !facts.splitOwned,
              facts.awakeClearIdleFresh,
              !facts.extractionActive,
              !facts.shotRecoveryPending,
              !facts.leverActive,
              !facts.otherWriteBusy,
              !facts.refreshBusy,
              facts.canRefreshStaleSettings,
              !facts.specificRecoveryRefreshEligible,
              !facts.alreadyHasFreshEvidence else {
            return false
        }
        let trackerEligible: Bool
        switch kind {
        case .setting:
            trackerEligible = facts.settingsState == .idle || facts.settingsState == .unknown
        case .cupReset:
            trackerEligible = facts.cupResetState == .idle || facts.cupResetState == .unknown
        case .sleepSchedule:
            trackerEligible = facts.scheduleState == .idle || facts.scheduleState == .unknown
        default:
            trackerEligible = false
        }
        guard trackerEligible,
              facts.elapsedSinceObservedMs >= recoveryReadbackGraceMs else {
            return false
        }
        if let sinceLast = facts.elapsedSinceLastRefreshMs {
            return sinceLast >= recoveryReadbackCooldownMs
        }
        return true
    }

    public struct AutoClearFacts: Equatable, Sendable {
        public let recoveryKind: MachineWriteRecoveryState.Kind?
        public let recoveryMatchesConnectedDevice: Bool
        public let connectedReady: Bool
        public let connectedAddressPresent: Bool
        public let downlinkControlUnresponsive: Bool
        public let opaqueV2RecoveryFence: Bool
        public let splitOwned: Bool
        public let frame: LiveStatusFrame
        public let frameFresh: Bool
        public let brewState: BrewPreparation.State
        public let brewWaitConsumedByActiveShot: Bool
        public let settingsState: SettingsWriteTracker.State
        public let cupResetState: CupResetTracker.State
        public let scheduleState: SleepScheduleWriteTracker.State
        public let sleepNowState: SleepNowTracker.State
        public let idleSerialAfterBoundary: Bool
        public let sleepSerialAfterBoundary: Bool
        public let settingsFreshAfterBoundary: Bool
        public let cupPairMatchedAfterBoundary: Bool
        public let schedulePairFreshAfterBoundary: Bool
        public let hasFreshAwakeOrAsleepIdle: Bool

        public init(
            recoveryKind: MachineWriteRecoveryState.Kind?,
            recoveryMatchesConnectedDevice: Bool,
            connectedReady: Bool,
            connectedAddressPresent: Bool,
            downlinkControlUnresponsive: Bool,
            opaqueV2RecoveryFence: Bool,
            splitOwned: Bool,
            frame: LiveStatusFrame,
            frameFresh: Bool,
            brewState: BrewPreparation.State,
            brewWaitConsumedByActiveShot: Bool,
            settingsState: SettingsWriteTracker.State,
            cupResetState: CupResetTracker.State,
            scheduleState: SleepScheduleWriteTracker.State,
            sleepNowState: SleepNowTracker.State,
            idleSerialAfterBoundary: Bool,
            sleepSerialAfterBoundary: Bool,
            settingsFreshAfterBoundary: Bool,
            cupPairMatchedAfterBoundary: Bool,
            schedulePairFreshAfterBoundary: Bool,
            hasFreshAwakeOrAsleepIdle: Bool
        ) {
            self.recoveryKind = recoveryKind
            self.recoveryMatchesConnectedDevice = recoveryMatchesConnectedDevice
            self.connectedReady = connectedReady
            self.connectedAddressPresent = connectedAddressPresent
            self.downlinkControlUnresponsive = downlinkControlUnresponsive
            self.opaqueV2RecoveryFence = opaqueV2RecoveryFence
            self.splitOwned = splitOwned
            self.frame = frame
            self.frameFresh = frameFresh
            self.brewState = brewState
            self.brewWaitConsumedByActiveShot = brewWaitConsumedByActiveShot
            self.settingsState = settingsState
            self.cupResetState = cupResetState
            self.scheduleState = scheduleState
            self.sleepNowState = sleepNowState
            self.idleSerialAfterBoundary = idleSerialAfterBoundary
            self.sleepSerialAfterBoundary = sleepSerialAfterBoundary
            self.settingsFreshAfterBoundary = settingsFreshAfterBoundary
            self.cupPairMatchedAfterBoundary = cupPairMatchedAfterBoundary
            self.schedulePairFreshAfterBoundary = schedulePairFreshAfterBoundary
            self.hasFreshAwakeOrAsleepIdle = hasFreshAwakeOrAsleepIdle
        }
    }

    public enum Target: String, Equatable, Hashable, Sendable {
        case none = "NONE"
        case brewWaitRecord = "BREW_WAIT_RECORD"
        case brewPreparationMemoryOnly = "BREW_PREPARATION_MEMORY_ONLY"
        case sleepNowRecord = "SLEEP_NOW_RECORD"
        case sleepNowMemoryOnly = "SLEEP_NOW_MEMORY_ONLY"
        case settingRecord = "SETTING_RECORD"
        case settingMemoryOnly = "SETTING_MEMORY_ONLY"
        case cupResetRecord = "CUP_RESET_RECORD"
        case sleepScheduleRecord = "SLEEP_SCHEDULE_RECORD"
    }

    public struct UserDismissFacts: Equatable, Sendable {
        public let recoveryKind: MachineWriteRecoveryState.Kind?
        public let manualSafetyPending: Bool
        public let opaqueV2RecoveryFence: Bool
        public let splitOwned: Bool
        public let shotActive: Bool
        public let brewWaitConsumedByActiveShot: Bool
        public let brewState: BrewPreparation.State
        public let settingsState: SettingsWriteTracker.State
        public let cupResetState: CupResetTracker.State
        public let scheduleState: SleepScheduleWriteTracker.State
        public let sleepNowState: SleepNowTracker.State

        public init(
            recoveryKind: MachineWriteRecoveryState.Kind?,
            manualSafetyPending: Bool,
            opaqueV2RecoveryFence: Bool,
            splitOwned: Bool,
            shotActive: Bool,
            brewWaitConsumedByActiveShot: Bool,
            brewState: BrewPreparation.State,
            settingsState: SettingsWriteTracker.State,
            cupResetState: CupResetTracker.State,
            scheduleState: SleepScheduleWriteTracker.State,
            sleepNowState: SleepNowTracker.State
        ) {
            self.recoveryKind = recoveryKind
            self.manualSafetyPending = manualSafetyPending
            self.opaqueV2RecoveryFence = opaqueV2RecoveryFence
            self.splitOwned = splitOwned
            self.shotActive = shotActive
            self.brewWaitConsumedByActiveShot = brewWaitConsumedByActiveShot
            self.brewState = brewState
            self.settingsState = settingsState
            self.cupResetState = cupResetState
            self.scheduleState = scheduleState
            self.sleepNowState = sleepNowState
        }
    }

    public static func evaluateAutoClear(_ facts: AutoClearFacts) -> Target {
        guard facts.connectedReady,
              facts.connectedAddressPresent,
              !facts.downlinkControlUnresponsive,
              !facts.opaqueV2RecoveryFence,
              !facts.splitOwned,
              facts.frameFresh else {
            return .none
        }

        if let kind = facts.recoveryKind {
            guard kind != .unknown, facts.recoveryMatchesConnectedDevice else {
                return .none
            }
            switch kind {
            case .brewWait:
                guard !facts.brewWaitConsumedByActiveShot, !MachineRecoveryActivity.isBusy(facts.brewState) else {
                    return .none
                }
                return qualifiesForBrewWait(facts) ? .brewWaitRecord : .none
            case .sleepNow:
                guard !MachineRecoveryActivity.isBusy(facts.sleepNowState), facts.sleepNowState != .confirmed else {
                    return .none
                }
                return qualifiesForSleepNow(facts) ? .sleepNowRecord : .none
            case .setting:
                guard !MachineRecoveryActivity.isBusy(facts.settingsState), facts.settingsState != .confirmed else {
                    return .none
                }
                return qualifiesForSetting(facts) ? .settingRecord : .none
            case .cupReset:
                guard !MachineRecoveryActivity.isBusy(facts.cupResetState), facts.cupResetState != .confirmed else {
                    return .none
                }
                return qualifiesForCupReset(facts) ? .cupResetRecord : .none
            case .sleepSchedule:
                guard !MachineRecoveryActivity.isBusy(facts.scheduleState), facts.scheduleState != .confirmed else {
                    return .none
                }
                return qualifiesForSleepSchedule(facts) ? .sleepScheduleRecord : .none
            case .unknown:
                return .none
            }
        }

        if facts.brewState == .unknown && qualifiesForBrewWait(facts) {
            return .brewPreparationMemoryOnly
        }
        if facts.sleepNowState == .unknown && qualifiesForSleepNow(facts) {
            return .sleepNowMemoryOnly
        }
        if facts.settingsState == .unknown && qualifiesForSetting(facts) {
            return .settingMemoryOnly
        }
        return .none
    }

    public static func evaluateUserDismiss(_ facts: UserDismissFacts) -> Target {
        guard !facts.manualSafetyPending, !facts.opaqueV2RecoveryFence, !facts.splitOwned else {
            return .none
        }
        if let kind = facts.recoveryKind {
            switch kind {
            case .brewWait:
                return (!facts.shotActive && !facts.brewWaitConsumedByActiveShot && !MachineRecoveryActivity.isBusy(facts.brewState))
                    ? .brewWaitRecord
                    : .none
            case .sleepNow:
                return !MachineRecoveryActivity.isBusy(facts.sleepNowState) ? .sleepNowRecord : .none
            case .setting:
                return !MachineRecoveryActivity.isBusy(facts.settingsState) ? .settingRecord : .none
            case .cupReset:
                return !MachineRecoveryActivity.isBusy(facts.cupResetState) ? .cupResetRecord : .none
            case .sleepSchedule:
                return !MachineRecoveryActivity.isBusy(facts.scheduleState) ? .sleepScheduleRecord : .none
            case .unknown:
                return .none
            }
        }
        if facts.brewState == .unknown && !facts.shotActive {
            return .brewPreparationMemoryOnly
        }
        if facts.sleepNowState == .unknown {
            return .sleepNowMemoryOnly
        }
        if facts.settingsState == .unknown {
            return .settingMemoryOnly
        }
        return .none
    }

    private static func qualifiesForBrewWait(_ facts: AutoClearFacts) -> Bool {
        switch facts.frame {
        case .idleAwakeClear, .idleAsleep:
            return facts.idleSerialAfterBoundary
        case .extractionActive:
            return true
        case .extractionBrewWait, .idleOther, .settings, .sleepPart:
            return false
        }
    }

    private static func qualifiesForSleepNow(_ facts: AutoClearFacts) -> Bool {
        switch facts.frame {
        case .idleAwakeClear, .idleAsleep:
            return facts.sleepSerialAfterBoundary
        case .extractionActive:
            return true
        default:
            return false
        }
    }

    private static func qualifiesForSetting(_ facts: AutoClearFacts) -> Bool {
        guard facts.settingsFreshAfterBoundary else { return false }
        switch facts.frame {
        case .idleAwakeClear, .idleAsleep, .extractionActive:
            return true
        case .settings:
            return facts.hasFreshAwakeOrAsleepIdle
        default:
            return false
        }
    }

    private static func qualifiesForCupReset(_ facts: AutoClearFacts) -> Bool {
        guard facts.cupPairMatchedAfterBoundary else { return false }
        switch facts.frame {
        case .idleAwakeClear, .idleAsleep, .settings:
            return facts.hasFreshAwakeOrAsleepIdle
        default:
            return false
        }
    }

    private static func qualifiesForSleepSchedule(_ facts: AutoClearFacts) -> Bool {
        guard facts.schedulePairFreshAfterBoundary else { return false }
        switch facts.frame {
        case .idleAwakeClear, .idleAsleep, .sleepPart:
            return facts.hasFreshAwakeOrAsleepIdle
        default:
            return false
        }
    }
}
