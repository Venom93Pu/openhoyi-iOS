import Foundation
import HoyiProtocol

public enum ExtractionState: String, Equatable, Hashable, Codable, Sendable {
    case idle = "IDLE"
    case starting = "STARTING"
    case running = "RUNNING"
    case stopRequested = "STOP_REQUESTED"
    case endedObserved = "ENDED_OBSERVED"
    case outcomeUnknown = "OUTCOME_UNKNOWN"
}

/// Recovery may reconnect only the machine that owns an unsettled app shot.
public enum DeviceConnectionGate {
    public static func unsettled(_ state: ExtractionState) -> Bool {
        switch state {
        case .starting, .running, .stopRequested, .outcomeUnknown:
            return true
        case .idle, .endedObserved:
            return false
        }
    }

    public static func mayConnectCoffee(
        state: ExtractionState,
        originalAddress: String?,
        requestedAddress: String
    ) -> Bool {
        if state == .outcomeUnknown {
            guard let originalAddress,
                  let original = DeviceIdentity(parsing: originalAddress),
                  let requested = DeviceIdentity(parsing: requestedAddress) else {
                return false
            }
            return original == requested
        }
        return !unsettled(state)
    }

    public static func mayChangeScale(state: ExtractionState) -> Bool {
        !unsettled(state)
    }

    public static func mayDisconnect(state: ExtractionState) -> Bool {
        !unsettled(state)
    }
}

/// Distinct domain tag separating ownership tokens across recovery state types.
public enum RecoveryOwnerDomain: String, Equatable, Hashable, Sendable {
    case shot
    case machineWrite
    case splitJournal
}

private final class MonotonicInstanceIDGenerator: @unchecked Sendable {
    private let lock = NSLock()
    private var next: UInt64 = 0

    func allocate() -> UInt64 {
        lock.withLock {
            next &+= 1
            return next
        }
    }
}

private let recoveryInstanceIDGenerator = MonotonicInstanceIDGenerator()

/// In-memory ownership token preventing stale callers, prior revisions, cross-domain tokens,
/// or post-deallocation heap address reuse (ABA) from clearing a newer recovery record.
public struct RecoveryOwnership: Equatable, Hashable, Sendable {
    public let domain: RecoveryOwnerDomain
    public let instanceID: UInt64
    public let revision: UInt64

    public init(domain: RecoveryOwnerDomain, instanceID: UInt64, revision: UInt64) {
        self.domain = domain
        self.instanceID = instanceID
        self.revision = revision
    }
}

/// Durable reminder that a started extraction may still require physical inspection after restart.
public final class ShotRecoveryState: @unchecked Sendable {
    public struct Record: Equatable, Hashable, Codable, Sendable {
        public let pending: Bool
        public let address: String?

        public init(pending: Bool, address: String?) {
            self.pending = pending
            self.address = address
        }
    }

    public struct Storage: Sendable {
        public let read: @Sendable () -> Record
        public let write: @Sendable (Record) -> Bool

        public init(
            read: @escaping @Sendable () -> Record,
            write: @escaping @Sendable (Record) -> Bool
        ) {
            self.read = read
            self.write = write
        }
    }

    private let lock = NSLock()
    private let instanceID: UInt64 = recoveryInstanceIDGenerator.allocate()
    private let storage: Storage
    private var record: Record
    private var revision: UInt64 = 0

    public init(storage: Storage) {
        self.storage = storage
        let loaded = storage.read()
        // A durable clear removes both fields; any residual or malformed identity remains locked as pending.
        if !loaded.pending && loaded.address == nil {
            self.record = Record(pending: false, address: nil)
        } else {
            let normalized = loaded.address.flatMap { DeviceIdentity(parsing: $0)?.canonical }
            self.record = Record(pending: true, address: normalized)
        }
    }

    public var pending: Bool {
        lock.withLock { record.pending }
    }

    public var address: String? {
        lock.withLock { record.address }
    }

    public func captureOwnership() -> RecoveryOwnership? {
        lock.withLock {
            guard record.pending else { return nil }
            return RecoveryOwnership(domain: .shot, instanceID: instanceID, revision: revision)
        }
    }

    public func owns(_ owner: RecoveryOwnership?) -> Bool {
        lock.withLock {
            guard let owner else { return false }
            return owner.domain == .shot
                && owner.instanceID == instanceID
                && owner.revision == revision
                && record.pending
        }
    }

    public func matchesDevice(_ candidate: String?) -> Bool {
        lock.withLock {
            matchesDeviceLocked(candidate)
        }
    }

    /// A legacy marker without identity cannot be cleared by a later, unrelated manual shot.
    public func mayClearAfterPassiveShot(preExisting: Bool, candidate: String?) -> Bool {
        lock.withLock {
            record.pending && matchesDeviceLocked(candidate) && (!preExisting || record.address != nil)
        }
    }

    public func arm(_ address: String?) -> Bool {
        lock.withLock {
            let normalized: String?
            if let address {
                guard let parsed = DeviceIdentity(parsing: address) else { return false }
                normalized = parsed.canonical
            } else {
                normalized = nil
            }
            if record.pending {
                return record.address == normalized
            }
            let next = Record(pending: true, address: normalized)
            guard storage.write(next) else { return false }
            record = next
            revision &+= 1
            return true
        }
    }

    public func clear() -> Bool {
        lock.withLock {
            clearLocked()
        }
    }

    public func clear(owner: RecoveryOwnership?) -> Bool {
        lock.withLock {
            guard let owner,
                  owner.domain == .shot,
                  owner.instanceID == instanceID,
                  owner.revision == revision,
                  record.pending else {
                return false
            }
            return clearLocked()
        }
    }

    public func clear(owner: RecoveryOwnership?, matching candidate: String?) -> Bool {
        lock.withLock {
            guard let owner,
                  owner.domain == .shot,
                  owner.instanceID == instanceID,
                  owner.revision == revision,
                  record.pending,
                  matchesDeviceLocked(candidate) else {
                return false
            }
            return clearLocked()
        }
    }

    private func matchesDeviceLocked(_ candidate: String?) -> Bool {
        guard record.pending else { return true }
        guard let stored = record.address else { return true }
        guard let candidate,
              let storedId = DeviceIdentity(parsing: stored),
              let candidateId = DeviceIdentity(parsing: candidate) else {
            return false
        }
        return storedId == candidateId
    }

    private func clearLocked() -> Bool {
        guard record.pending else { return true }
        let next = Record(pending: false, address: nil)
        guard storage.write(next) else { return false }
        record = next
        revision &+= 1
        return true
    }
}

/// Eligibility for explicit human acknowledgement of an unsettled extraction recovery reminder.
public enum ShotRecoveryGate {
    public enum Block: String, Equatable, Sendable {
        case extractionUnsettled = "EXTRACTION_UNSETTLED"
        case deviceMismatch = "DEVICE_MISMATCH"
        case idleNotFresh = "IDLE_NOT_FRESH"
    }

    public static func clearBlock(
        recovery: ShotRecoveryState,
        address: String?,
        coffeeState: DeviceState,
        frame: HoyiMessage?,
        receivedAtMs: Int64?,
        nowMs: Int64,
        shot: ExtractionState,
        manualShotActive: Bool
    ) -> Block? {
        if manualShotActive || DeviceConnectionGate.unsettled(shot) {
            return .extractionUnsettled
        }
        if !recovery.matchesDevice(address) {
            return .deviceMismatch
        }
        if coffeeState != .ready {
            return .idleNotFresh
        }
        guard case .idle? = frame, TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: nowMs) else {
            return .idleNotFresh
        }
        return nil
    }
}

/// Durable intent written before a machine control whose outcome may outlive the process.
public final class MachineWriteRecoveryState: @unchecked Sendable {
    public enum Kind: String, Equatable, Hashable, Codable, Sendable {
        case cupReset = "CUP_RESET"
        case setting = "SETTING"
        case sleepSchedule = "SLEEP_SCHEDULE"
        case sleepNow = "SLEEP_NOW"
        case brewWait = "BREW_WAIT"
        case unknown = "UNKNOWN"
    }

    public struct Record: Equatable, Hashable, Codable, Sendable {
        public let kind: Kind?
        public let address: String?

        public var pending: Bool { kind != nil }

        public init(kind: Kind?, address: String?) {
            self.kind = kind
            self.address = address
        }
    }

    public struct Storage: Sendable {
        public let read: @Sendable () -> Record
        public let write: @Sendable (Record) -> Bool

        public init(
            read: @escaping @Sendable () -> Record,
            write: @escaping @Sendable (Record) -> Bool
        ) {
            self.read = read
            self.write = write
        }
    }

    public struct CupResetEvidence: Equatable, Sendable {
        public let address: String?
        public let settingsCount: Int?
        public let settingsSerial: UInt64
        public let idleCount: Int?
        public let idleSerial: UInt64
        public let idleAtMs: Int64?
        public let nowMs: Int64
        public let writeActive: Bool

        public init(
            address: String?,
            settingsCount: Int?,
            settingsSerial: UInt64,
            idleCount: Int?,
            idleSerial: UInt64,
            idleAtMs: Int64?,
            nowMs: Int64,
            writeActive: Bool
        ) {
            self.address = address
            self.settingsCount = settingsCount
            self.settingsSerial = settingsSerial
            self.idleCount = idleCount
            self.idleSerial = idleSerial
            self.idleAtMs = idleAtMs
            self.nowMs = nowMs
            self.writeActive = writeActive
        }
    }

    public struct SettingEvidence: Equatable, Sendable {
        public let address: String?
        public let settingsPresent: Bool
        public let settingsSerial: UInt64
        public let idleAwake: Bool
        public let idleAtMs: Int64?
        public let nowMs: Int64
        public let writeActive: Bool

        public init(
            address: String?,
            settingsPresent: Bool,
            settingsSerial: UInt64,
            idleAwake: Bool,
            idleAtMs: Int64?,
            nowMs: Int64,
            writeActive: Bool
        ) {
            self.address = address
            self.settingsPresent = settingsPresent
            self.settingsSerial = settingsSerial
            self.idleAwake = idleAwake
            self.idleAtMs = idleAtMs
            self.nowMs = nowMs
            self.writeActive = writeActive
        }
    }

    public struct ScheduleEvidence: Equatable, Sendable {
        public let address: String?
        public let completePlan: Bool
        public let firstSerial: UInt64
        public let secondSerial: UInt64
        public let idleAwake: Bool
        public let idleAtMs: Int64?
        public let nowMs: Int64
        public let writeActive: Bool

        public init(
            address: String?,
            completePlan: Bool,
            firstSerial: UInt64,
            secondSerial: UInt64,
            idleAwake: Bool,
            idleAtMs: Int64?,
            nowMs: Int64,
            writeActive: Bool
        ) {
            self.address = address
            self.completePlan = completePlan
            self.firstSerial = firstSerial
            self.secondSerial = secondSerial
            self.idleAwake = idleAwake
            self.idleAtMs = idleAtMs
            self.nowMs = nowMs
            self.writeActive = writeActive
        }
    }

    public struct SleepEvidence: Equatable, Sendable {
        public let address: String?
        public let sleepStateRaw: Int?
        public let sleepSerial: UInt64
        public let idleAtMs: Int64?
        public let nowMs: Int64
        public let writeActive: Bool

        public init(
            address: String?,
            sleepStateRaw: Int?,
            sleepSerial: UInt64,
            idleAtMs: Int64?,
            nowMs: Int64,
            writeActive: Bool
        ) {
            self.address = address
            self.sleepStateRaw = sleepStateRaw
            self.sleepSerial = sleepSerial
            self.idleAtMs = idleAtMs
            self.nowMs = nowMs
            self.writeActive = writeActive
        }
    }

    public struct BrewWaitEvidence: Equatable, Sendable {
        public let address: String?
        public let idleAwake: Bool
        public let idleSerial: UInt64
        public let idleAtMs: Int64?
        public let nowMs: Int64
        public let writeActive: Bool

        public init(
            address: String?,
            idleAwake: Bool,
            idleSerial: UInt64,
            idleAtMs: Int64?,
            nowMs: Int64,
            writeActive: Bool
        ) {
            self.address = address
            self.idleAwake = idleAwake
            self.idleSerial = idleSerial
            self.idleAtMs = idleAtMs
            self.nowMs = nowMs
            self.writeActive = writeActive
        }
    }

    private let lock = NSLock()
    private let instanceID: UInt64 = recoveryInstanceIDGenerator.allocate()
    private let storage: Storage
    private var record: Record
    private var revision: UInt64 = 0

    public init(storage: Storage) {
        self.storage = storage
        let loaded = storage.read()
        if !loaded.pending && loaded.address == nil {
            self.record = Record(kind: nil, address: nil)
        } else if let normalized = loaded.address.flatMap({ DeviceIdentity(parsing: $0)?.canonical }) {
            self.record = Record(kind: loaded.kind ?? .unknown, address: normalized)
        } else {
            self.record = Record(kind: .unknown, address: nil)
        }
    }

    public var pending: Bool { lock.withLock { record.pending } }
    public var kind: Kind? { lock.withLock { record.kind } }
    public var address: String? { lock.withLock { record.address } }

    public func captureOwnership() -> RecoveryOwnership? {
        lock.withLock {
            guard record.pending else { return nil }
            return RecoveryOwnership(domain: .machineWrite, instanceID: instanceID, revision: revision)
        }
    }

    public func owns(_ owner: RecoveryOwnership?) -> Bool {
        lock.withLock {
            guard let owner else { return false }
            return owner.domain == .machineWrite
                && owner.instanceID == instanceID
                && owner.revision == revision
                && record.pending
        }
    }

    public func matchesDevice(_ candidate: String?) -> Bool {
        lock.withLock {
            matchesDeviceLocked(candidate)
        }
    }

    public func canClearCupReset(
        evidence: CupResetEvidence,
        afterSettingsSerial: UInt64,
        afterIdleSerial: UInt64
    ) -> Bool {
        lock.withLock {
            record.kind == .cupReset
                && matchesDeviceLocked(evidence.address)
                && !evidence.writeActive
                && evidence.settingsSerial > afterSettingsSerial
                && evidence.idleSerial > afterIdleSerial
                && evidence.settingsCount != nil
                && evidence.settingsCount == evidence.idleCount
                && TelemetryFreshness.isFresh(atMs: evidence.idleAtMs, nowMs: evidence.nowMs)
        }
    }

    public func canClearSetting(evidence: SettingEvidence, afterSettingsSerial: UInt64) -> Bool {
        lock.withLock {
            record.kind == .setting
                && matchesDeviceLocked(evidence.address)
                && !evidence.writeActive
                && evidence.settingsPresent
                && evidence.settingsSerial > afterSettingsSerial
                && evidence.idleAwake
                && TelemetryFreshness.isFresh(atMs: evidence.idleAtMs, nowMs: evidence.nowMs)
        }
    }

    public func canClearSchedule(
        evidence: ScheduleEvidence,
        afterFirstSerial: UInt64,
        afterSecondSerial: UInt64
    ) -> Bool {
        lock.withLock {
            record.kind == .sleepSchedule
                && matchesDeviceLocked(evidence.address)
                && !evidence.writeActive
                && evidence.completePlan
                && evidence.firstSerial > afterFirstSerial
                && evidence.secondSerial > afterSecondSerial
                && evidence.idleAwake
                && TelemetryFreshness.isFresh(atMs: evidence.idleAtMs, nowMs: evidence.nowMs)
        }
    }

    public func canClearSleep(evidence: SleepEvidence, afterSleepSerial: UInt64) -> Bool {
        lock.withLock {
            record.kind == .sleepNow
                && matchesDeviceLocked(evidence.address)
                && !evidence.writeActive
                && evidence.sleepSerial > afterSleepSerial
                && (evidence.sleepStateRaw == 0 || evidence.sleepStateRaw == 1)
                && TelemetryFreshness.isFresh(atMs: evidence.idleAtMs, nowMs: evidence.nowMs)
        }
    }

    public func canClearBrewWait(evidence: BrewWaitEvidence, afterIdleSerial: UInt64) -> Bool {
        lock.withLock {
            record.kind == .brewWait
                && matchesDeviceLocked(evidence.address)
                && !evidence.writeActive
                && evidence.idleAwake
                && evidence.idleSerial > afterIdleSerial
                && TelemetryFreshness.isFresh(atMs: evidence.idleAtMs, nowMs: evidence.nowMs)
        }
    }

    public func arm(kind: Kind, address: String?) -> Bool {
        lock.withLock {
            armLocked(kind: kind, address: address)
        }
    }

    public func replaceSetting(owner: RecoveryOwnership?, address: String?) -> Bool {
        lock.withLock {
            if !record.pending {
                return armLocked(kind: .setting, address: address)
            }
            guard let owner,
                  owner.domain == .machineWrite,
                  owner.instanceID == instanceID,
                  owner.revision == revision,
                  record.kind == .setting,
                  let normalized = address.flatMap({ DeviceIdentity(parsing: $0)?.canonical }) else {
                return false
            }
            let next = Record(kind: .setting, address: normalized)
            guard storage.write(next) else { return false }
            record = next
            revision &+= 1
            return true
        }
    }

    public func clear() -> Bool {
        lock.withLock { clearLocked() }
    }

    public func clear(owner: RecoveryOwnership?) -> Bool {
        lock.withLock {
            guard let owner,
                  owner.domain == .machineWrite,
                  owner.instanceID == instanceID,
                  owner.revision == revision,
                  record.pending else {
                return false
            }
            return clearLocked()
        }
    }

    public func clear(owner: RecoveryOwnership?, matching candidate: String?) -> Bool {
        lock.withLock {
            guard let owner,
                  owner.domain == .machineWrite,
                  owner.instanceID == instanceID,
                  owner.revision == revision,
                  record.pending,
                  matchesDeviceLocked(candidate) else {
                return false
            }
            return clearLocked()
        }
    }

    private func armLocked(kind: Kind, address: String?) -> Bool {
        guard kind != .unknown, !record.pending,
              let normalized = address.flatMap({ DeviceIdentity(parsing: $0)?.canonical }) else {
            return false
        }
        let next = Record(kind: kind, address: normalized)
        guard storage.write(next) else { return false }
        record = next
        revision &+= 1
        return true
    }

    private func matchesDeviceLocked(_ candidate: String?) -> Bool {
        guard record.pending else { return true }
        guard let stored = record.address else { return true }
        guard let candidate,
              let storedId = DeviceIdentity(parsing: stored),
              let candidateId = DeviceIdentity(parsing: candidate) else {
            return false
        }
        return storedId == candidateId
    }

    private func clearLocked() -> Bool {
        guard record.pending else { return true }
        let next = Record(kind: nil, address: nil)
        guard storage.write(next) else { return false }
        record = next
        revision &+= 1
        return true
    }
}

/// Recovery-only split journal for concurrent schedule and boiler intents.
/// Recovered entries can be settled with new evidence, never adopted for outbound sending.
public final class SplitMachineWriteJournal: @unchecked Sendable {
    public enum Kind: String, Equatable, Hashable, Codable, Sendable {
        case schedule = "SCHEDULE"
        case boiler = "BOILER"
    }

    public enum BoilerId: String, Equatable, Hashable, Codable, Sendable {
        case brew = "BREW"
        case steam = "STEAM"
    }

    public enum Target: Equatable, Hashable, Sendable {
        case boiler(BoilerId, enabled: Bool)
        case weekly([WeeklySleepDay])

        public static func validatedWeekly(_ days: [WeeklySleepDay]) throws -> Target {
            .weekly(try WeeklySleepSchedule(days: days).days)
        }
    }

    public struct Entry: Equatable, Hashable, Sendable {
        public let kind: Kind
        public let address: String
        public let target: Target?

        public init(kind: Kind, address: String, target: Target? = nil) {
            self.kind = kind
            self.address = address
            self.target = target
        }
    }

    public enum Snapshot: Equatable, Sendable {
        case empty
        case blocked
        case pending([Entry])
    }

    public struct Store: Sendable {
        public let read: @Sendable () -> Snapshot
        public let replace: @Sendable ([Entry]) -> Bool
        public let clear: @Sendable () -> Bool
        public let settleRecovered: @Sendable ([Entry], Entry) -> Bool
        private let replaceExpectedImpl: (@Sendable ([Entry], [Entry]) -> Bool)?
        private let clearExpectedImpl: (@Sendable ([Entry]) -> Bool)?

        public init(
            read: @escaping @Sendable () -> Snapshot,
            replace: @escaping @Sendable ([Entry]) -> Bool,
            clear: @escaping @Sendable () -> Bool,
            settleRecovered: @escaping @Sendable ([Entry], Entry) -> Bool = { _, _ in false },
            replaceExpected: (@Sendable ([Entry], [Entry]) -> Bool)? = nil,
            clearExpected: (@Sendable ([Entry]) -> Bool)? = nil
        ) {
            self.read = read
            self.replace = replace
            self.clear = clear
            self.settleRecovered = settleRecovered
            self.replaceExpectedImpl = replaceExpected
            self.clearExpectedImpl = clearExpected
        }

        func replaceExpected(_ expected: [Entry], with replacement: [Entry]) -> Bool {
            if let replaceExpectedImpl {
                return replaceExpectedImpl(expected, replacement)
            }
            return currentMatches(expected) && replace(replacement)
        }

        func clearExpected(_ expected: [Entry]) -> Bool {
            if let clearExpectedImpl {
                return clearExpectedImpl(expected)
            }
            return currentMatches(expected) && clear()
        }

        private func currentMatches(_ expected: [Entry]) -> Bool {
            switch read() {
            case .empty: return expected.isEmpty
            case .pending(let entries): return entries == expected
            case .blocked: return false
            }
        }
    }

    public struct Ownership: Equatable, Hashable, Sendable {
        public let instanceID: UInt64
        let kind: Kind
        let tokenID: UInt64
    }

    public struct JournalRecoveryOwnership: Equatable, Hashable, Sendable {
        public let instanceID: UInt64
        public let entry: Entry
    }

    private let lock = NSLock()
    private let instanceID: UInt64 = recoveryInstanceIDGenerator.allocate()
    private let store: Store
    private var snapshot: Snapshot
    private var liveOwners: [Kind: Ownership] = [:]
    private let recoveredEpoch: Bool
    private var recoveryOwners: [Kind: JournalRecoveryOwnership] = [:]
    private var nextTokenID: UInt64 = 0

    public init(store: Store) {
        self.store = store
        let loaded = store.read()
        if case .pending(let entries) = loaded {
            self.snapshot = Self.isValid(entries) ? .pending(entries) : .blocked
        } else {
            self.snapshot = loaded
        }
        if case .pending = self.snapshot {
            self.recoveredEpoch = true
        } else {
            self.recoveredEpoch = false
        }
    }

    public var pending: Snapshot {
        lock.withLock { snapshot }
    }

    public func reserve(_ entry: Entry) -> Ownership? {
        lock.withLock {
            guard !recoveredEpoch else { return nil }
            let old: [Entry]
            switch snapshot {
            case .blocked:
                return nil
            case .empty:
                old = []
            case .pending(let entries):
                old = entries
            }
            guard old.count == liveOwners.count,
                  liveOwners[entry.kind] == nil,
                  old.allSatisfy({ $0.address == entry.address }),
                  Self.isCanonicalAddress(entry.address) else {
                return nil
            }
            let combined = old + [entry]
            guard Self.isValid(combined), persistLocked(combined) else {
                return nil
            }
            nextTokenID &+= 1
            let owner = Ownership(instanceID: instanceID, kind: entry.kind, tokenID: nextTokenID)
            liveOwners[entry.kind] = owner
            return owner
        }
    }

    public func owns(_ owner: Ownership?) -> Bool {
        lock.withLock {
            guard case .pending = snapshot, let owner else { return false }
            return owner.instanceID == instanceID && liveOwners[owner.kind] == owner
        }
    }

    public func settle(_ owner: Ownership) -> Bool {
        lock.withLock {
            guard case .pending(let entries) = snapshot,
                  owner.instanceID == instanceID,
                  liveOwners[owner.kind] == owner else {
                return false
            }
            let remaining = entries.filter { $0.kind != owner.kind }
            guard persistLocked(remaining) else { return false }
            liveOwners.removeValue(forKey: owner.kind)
            return true
        }
    }

    public func recoveryOwner(for entry: Entry) -> JournalRecoveryOwnership? {
        lock.withLock {
            guard recoveredEpoch,
                  case .pending(let entries) = snapshot,
                  entries.contains(entry) else {
                return nil
            }
            if let existing = recoveryOwners[entry.kind] {
                return existing
            }
            let created = JournalRecoveryOwnership(instanceID: instanceID, entry: entry)
            recoveryOwners[entry.kind] = created
            return created
        }
    }

    public func settleRecovered(_ owner: JournalRecoveryOwnership) -> Bool {
        lock.withLock {
            guard recoveredEpoch,
                  owner.instanceID == instanceID,
                  case .pending(let entries) = snapshot,
                  recoveryOwners[owner.entry.kind] == owner,
                  entries.contains(owner.entry) else {
                return false
            }
            guard store.settleRecovered(entries, owner.entry) else {
                snapshot = .blocked
                recoveryOwners.removeAll()
                return false
            }
            let remaining = entries.filter { $0 != owner.entry }
            snapshot = remaining.isEmpty ? .empty : .pending(remaining)
            recoveryOwners.removeValue(forKey: owner.entry.kind)
            return true
        }
    }

    private func persistLocked(_ entries: [Entry]) -> Bool {
        let expected: [Entry]
        if case .pending(let current) = snapshot {
            expected = current
        } else {
            expected = []
        }
        let ok = entries.isEmpty
            ? store.clearExpected(expected)
            : store.replaceExpected(expected, with: entries)
        if !ok {
            snapshot = .blocked
            liveOwners.removeAll()
            return false
        }
        snapshot = entries.isEmpty ? .empty : .pending(entries)
        return true
    }

    public static func isCanonicalAddress(_ value: String) -> Bool {
        DeviceIdentity(parsing: value)?.canonical == value
    }

    public static func isValid(_ entries: [Entry]) -> Bool {
        guard !entries.isEmpty else { return false }
        let distinctKinds = Set(entries.map(\.kind))
        guard distinctKinds.count == entries.count else { return false }
        let distinctAddresses = Set(entries.map(\.address))
        guard distinctAddresses.count == 1 else { return false }
        let allNil = entries.allSatisfy { $0.target == nil }
        let allNonNil = entries.allSatisfy { $0.target != nil }
        guard allNil || allNonNil else { return false }
        return entries.allSatisfy { entry in
            guard isCanonicalAddress(entry.address) else { return false }
            switch entry.target {
            case nil:
                return true
            case .boiler:
                return entry.kind == .boiler
            case .weekly(let days):
                return entry.kind == .schedule && (try? WeeklySleepSchedule(days: days)) != nil
            }
        }
    }
}
