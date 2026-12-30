import Foundation
import HoyiProtocol

/// Single transport/readback owner for rapid boiler target adjustments.
/// Only unsent target intents are coalesced; dispatched GATT writes are never replayed.
public final class BoilerTargetSteps {
    public enum Boiler: String, CaseIterable, Equatable, Hashable, Sendable {
        case brew
        case steam

        public var limits: ClosedRange<Int> {
            switch self {
            case .brew: return 75...105
            case .steam: return 110...145
            }
        }

        public func steppedTarget(target: Int?, delta: Int) -> Int? {
            guard (delta == -1 || delta == 1),
                  let target,
                  limits.contains(target) else {
                return nil
            }
            let next = target + delta
            return limits.contains(next) ? next : nil
        }

        public func change(value: Int) -> MachineSettingChange {
            switch self {
            case .brew: return .brewTemperature(celsius: value)
            case .steam: return .steamTemperature(celsius: value)
            }
        }
    }

    public struct Request: Equatable, Hashable, Sendable {
        public let boiler: Boiler
        public let value: Int

        public init(boiler: Boiler, value: Int) {
            self.boiler = boiler
            self.value = value
        }
    }

    public enum Feedback: String, Equatable, Hashable, Sendable {
        case queued = "QUEUED"
        case confirming = "CONFIRMING"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
        case unknownWithUnsent = "UNKNOWN_WITH_UNSENT"
        case failedWithUnsent = "FAILED_WITH_UNSENT"
        case notSent = "NOT_SENT"
    }

    private var sessionKey: UInt64?
    public private(set) var inFlight: Request?
    private var queued: [(Boiler, Int)] = []
    private var notices: [Boiler: Feedback] = [:]
    public private(set) var uncertain: Bool = false
    public private(set) var refreshedAfterUnknown: Bool = false

    public var active: Bool {
        inFlight != nil || !queued.isEmpty
    }

    public init() {}

    /// Do not supersede a compensating or standby request's legitimate observer.
    public func acceptsAlongsideTemperature(state: SettingsWriteTracker.State) -> Bool {
        !needsReadback(state: state) && (active || state != .waitingReadback)
    }

    public func needsReadback(state: SettingsWriteTracker.State) -> Bool {
        uncertain || (!active && state == .unknown && !refreshedAfterUnknown)
    }

    public func invalidateProof() {
        refreshedAfterUnknown = false
    }

    public func sessionChanged(_ key: UInt64?) {
        if key == sessionKey { return }
        if active {
            stop(.unknown)
        } else if key != nil && !uncertain {
            notices.removeAll()
        }
        invalidateProof()
        sessionKey = key
    }

    public func target(for boiler: Boiler, observed: Int?) -> Int? {
        if let queuedValue = queuedValue(for: boiler) {
            return queuedValue
        }
        if let inFlight, inFlight.boiler == boiler {
            return inFlight.value
        }
        return observed
    }

    public func feedback(for boiler: Boiler) -> Feedback? {
        if queuedValue(for: boiler) != nil {
            return .queued
        }
        if inFlight?.boiler == boiler {
            return .confirming
        }
        return notices[boiler]
    }

    public func setTarget(boiler: Boiler, value: Int) -> Bool {
        guard sessionKey != nil, !uncertain, boiler.limits.contains(value) else {
            return false
        }
        notices.removeValue(forKey: boiler)
        upsertQueued(boiler: boiler, value: value)
        return true
    }

    public func step(boiler: Boiler, delta: Int, observed: Int?) -> Bool {
        guard sessionKey != nil, !uncertain else {
            return false
        }
        guard let value = boiler.steppedTarget(target: target(for: boiler, observed: observed), delta: delta) else {
            return false
        }
        return setTarget(boiler: boiler, value: value)
    }

    public func next() -> Request? {
        guard inFlight == nil, !queued.isEmpty else {
            return nil
        }
        let (boiler, value) = queued.removeFirst()
        let request = Request(boiler: boiler, value: value)
        inFlight = request
        return request
    }

    public func observe(change: MachineSettingChange?, state: SettingsWriteTracker.State) {
        guard let request = inFlight else { return }
        if request.boiler.change(value: request.value) != change {
            stop(.unknown)
            return
        }
        switch state {
        case .confirmed:
            inFlight = nil
        case .failed:
            stop(.failed)
        case .unknown, .reconciled, .idle:
            // IDLE after the same initiated operation is not transport evidence.
            stop(.unknown)
        case .writing, .waitingReadback:
            break
        }
    }

    public func stop(_ reason: Feedback) {
        let queuedBoilers = Set(queued.map(\.0))
        for boiler in queuedBoilers {
            notices[boiler] = .notSent
        }
        if reason == .unknown || reason == .unknownWithUnsent {
            uncertain = true
            invalidateProof()
        }
        if let request = inFlight {
            if queuedBoilers.contains(request.boiler) && reason == .unknown {
                notices[request.boiler] = .unknownWithUnsent
            } else if queuedBoilers.contains(request.boiler) && reason == .failed {
                notices[request.boiler] = .failedWithUnsent
            } else {
                notices[request.boiler] = reason
            }
        }
        inFlight = nil
        queued.removeAll()
    }

    @discardableResult
    public func proveNewBaseline(sessionKey key: UInt64, serialBefore: UInt64, serialAfter: UInt64) -> Bool {
        guard !active, key == sessionKey, serialAfter > serialBefore else {
            return false
        }
        uncertain = false
        refreshedAfterUnknown = true
        // The current value is established, even if how an old write ended was never attributable.
        // Keep any unsent work explicitly reported.
        for boiler in Array(notices.keys) {
            switch notices[boiler] {
            case .unknown:
                notices.removeValue(forKey: boiler)
            case .unknownWithUnsent:
                notices[boiler] = .notSent
            default:
                break
            }
        }
        return true
    }

    public func acknowledgeCleared() {
        uncertain = false
        refreshedAfterUnknown = true
        notices.removeAll()
    }

    private func queuedValue(for boiler: Boiler) -> Int? {
        queued.first(where: { $0.0 == boiler })?.1
    }

    private func upsertQueued(boiler: Boiler, value: Int) {
        if let index = queued.firstIndex(where: { $0.0 == boiler }) {
            queued[index] = (boiler, value)
        } else {
            queued.append((boiler, value))
        }
    }
}
