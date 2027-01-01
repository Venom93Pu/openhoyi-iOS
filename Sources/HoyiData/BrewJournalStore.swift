import Foundation
import HoyiSession

// MARK: - Timing Identity & Domain Models

public struct BrewJournalTimingIdentity: Hashable, Sendable {
    public let id: String
    public let curveId: String
    public let startedAtMs: Int64

    public init(id: String, curveId: String, startedAtMs: Int64) {
        self.id = id
        self.curveId = curveId
        self.startedAtMs = startedAtMs
    }
}

public struct BrewJournalObservation: Equatable, Sendable {
    public let id: String
    public let curveId: String
    public let startedAtMs: Int64
    public var endedAtMs: Int64?
    public var elapsedMs: Int64?
    public var status: ShotStatus
    public var reason: String?
    public var weightHundredthsGram: Int?
    public var observedMachineElapsedSeconds: Int?
    public var timingEvidenceVersion: Int
    public var observedSampleCoverageMs: Int64?
    public var machineTimingInterrupted: Bool?
    public var slot: Int?

    public init(
        id: String,
        curveId: String,
        startedAtMs: Int64,
        endedAtMs: Int64? = nil,
        elapsedMs: Int64? = nil,
        status: ShotStatus,
        reason: String? = nil,
        weightHundredthsGram: Int? = nil,
        observedMachineElapsedSeconds: Int? = nil,
        timingEvidenceVersion: Int = 0,
        observedSampleCoverageMs: Int64? = nil,
        machineTimingInterrupted: Bool? = nil,
        slot: Int? = nil
    ) {
        self.id = id
        self.curveId = curveId
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.elapsedMs = elapsedMs
        self.status = status
        self.reason = reason
        self.weightHundredthsGram = weightHundredthsGram
        self.observedMachineElapsedSeconds = observedMachineElapsedSeconds
        self.timingEvidenceVersion = timingEvidenceVersion
        self.observedSampleCoverageMs = observedSampleCoverageMs
        self.machineTimingInterrupted = machineTimingInterrupted
        self.slot = slot
    }

    public var timingIdentity: BrewJournalTimingIdentity {
        BrewJournalTimingIdentity(id: id, curveId: curveId, startedAtMs: startedAtMs)
    }

    /// Builds a validated `BrewJournalObservation` from a persisted `ShotHistoryEntry`, safely
    /// clamping legacy out-of-range fields so reconciliation never drops historical records.
    public init(shotHistoryEntry entry: ShotHistoryEntry) {
        let safeStartedAt = max(0, entry.startedAtMs)
        let safeEndedAt = entry.endedAtMs.map { max(safeStartedAt, $0) }
        let safeElapsed = entry.elapsedMs.map { max(0, $0) }
        let safeSeconds = entry.observedMachineElapsedSeconds.flatMap { (0...65_535).contains($0) ? $0 : nil }
        let safeCoverage = entry.observedSampleCoverageMs.flatMap { $0 > 0 ? $0 : nil }
        let safeSlot = entry.slot.flatMap { (1...9).contains($0) ? $0 : nil }
        let safeWeight = entry.weightHundredthsGram.flatMap {
            ($0 >= Int(Int32.min) && $0 <= Int(Int32.max)) ? $0 : nil
        }
        let safeReason = entry.reason.map { raw -> String in
            raw.utf16.count <= 16_000 ? raw : String(raw.prefix(4_000))
        }
        let safeTimingVersion = (0...1).contains(entry.timingEvidenceVersion) ? entry.timingEvidenceVersion : 0
        self.init(
            id: entry.id,
            curveId: entry.curveId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "unknown" : entry.curveId,
            startedAtMs: safeStartedAt,
            endedAtMs: safeEndedAt,
            elapsedMs: safeElapsed,
            status: entry.status,
            reason: safeReason,
            weightHundredthsGram: safeWeight,
            observedMachineElapsedSeconds: safeSeconds,
            timingEvidenceVersion: safeTimingVersion,
            observedSampleCoverageMs: safeCoverage,
            machineTimingInterrupted: entry.machineTimingInterrupted,
            slot: safeSlot
        )
    }
}

public struct BrewJournalNotes: Equatable, Sendable {
    public var beanId: String?
    public var beanName: String?
    public var doseMg: Int64?
    public var grind: String
    public var curveExpectation: String
    public var taste: String
    public var nextAdjustment: String
    public var rating: Int?
    public var notesUpdatedAtMs: Int64?

    public init(
        beanId: String? = nil,
        beanName: String? = nil,
        doseMg: Int64? = nil,
        grind: String = "",
        curveExpectation: String = "",
        taste: String = "",
        nextAdjustment: String = "",
        rating: Int? = nil,
        notesUpdatedAtMs: Int64? = nil
    ) {
        self.beanId = beanId
        self.beanName = beanName
        self.doseMg = doseMg
        self.grind = grind
        self.curveExpectation = curveExpectation
        self.taste = taste
        self.nextAdjustment = nextAdjustment
        self.rating = rating
        self.notesUpdatedAtMs = notesUpdatedAtMs
    }

    public func userNotesDiffer(from other: BrewJournalNotes) -> Bool {
        grind != other.grind
            || curveExpectation != other.curveExpectation
            || taste != other.taste
            || nextAdjustment != other.nextAdjustment
            || rating != other.rating
    }
}

public struct BrewJournalEntry: Equatable, Sendable {
    public let observation: BrewJournalObservation
    public let notes: BrewJournalNotes

    public init(observation: BrewJournalObservation, notes: BrewJournalNotes) {
        self.observation = observation
        self.notes = notes
    }
}

public enum BrewJournalError: Error, Equatable, Sendable {
    case corruptedStore(String)
    case invalidArgument(String)
    case shotNotFound(String)
    case inlineEvidencePendingMigration
    case persistenceFailed(String)
}

// MARK: - BrewJournalStore Actor

/// Permanent brew journal store (`files/brew_journal_v1.json`) matching Android `BrewJournal`.
///
/// - Schema versions `1...6` with UTF-16 canonical JSON SHA-256 checksum over the `entries` array.
/// - Cold-start recovery downgrades unresolved (`STARTING`, `RUNNING`, `STOP_REQUESTED`) statuses
///   to `UNKNOWN` without discarding inline timing evidence before external migration.
/// - `notesUpdatedAtMs` updates only when user-authored tasting/grind/rating fields change.
/// - Short (<12s) unannotated manual rinses are hidden when timing evidence is readable.
/// - Atomic durable writes strictly precede in-memory state mutation; corruption preserves disk files.
public actor BrewJournalStore {
    public static let fileName = "brew_journal_v1.json"

    public typealias TimingEvidenceProvider = @Sendable () throws -> [BrewJournalTimingIdentity: ShotTimingEvidence]
    public typealias UserNotesUpdatedCallback = @Sendable (String, BrewJournalNotes) -> Void
    typealias Writer = @Sendable (Data, URL) -> Bool

    private static let rootKeys: Set<String> = ["schema", "entries", "checksum"]
    private static let itemKeys: Set<String> = ["shot", "notes"]
    private static let baseShotKeys: Set<String> = [
        "id", "curveId", "startedAtMs", "endedAtMs", "elapsedMs", "status", "reason", "weightHundredthsGram",
    ]
    private static let timingShotKeys: Set<String> = ["observedMachineElapsedSeconds", "timingEvidenceVersion"]
    private static let baseNoteKeys: Set<String> = [
        "beanId", "beanName", "doseMg", "grind", "curveExpectation", "taste", "nextAdjustment",
    ]

    public let fileURL: URL
    public private(set) var revision: Int64 = 0

    private let timingEvidence: TimingEvidenceProvider
    private let clock: @Sendable () -> Int64
    private let onUserNotesUpdated: UserNotesUpdatedCallback
    private let writer: Writer
    private let canClassifyRinses: Bool

    private var recordOrder: [String]
    private var records: [String: BrewJournalEntry]
    private var inlineEvidence: [BrewJournalObservation]

    public init(
        sandbox: StorageSandbox,
        timingEvidence: @escaping TimingEvidenceProvider = { [:] },
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        onUserNotesUpdated: @escaping UserNotesUpdatedCallback = { _, _ in }
    ) throws {
        try self.init(
            fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName),
            timingEvidence: timingEvidence,
            clock: clock,
            onUserNotesUpdated: onUserNotesUpdated
        )
    }

    public init(
        fileURL: URL,
        timingEvidence: @escaping TimingEvidenceProvider = { [:] },
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        onUserNotesUpdated: @escaping UserNotesUpdatedCallback = { _, _ in }
    ) throws {
        try self.init(
            fileURL: fileURL,
            timingEvidence: timingEvidence,
            clock: clock,
            onUserNotesUpdated: onUserNotesUpdated,
            writer: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) }
        )
    }

    init(
        fileURL: URL,
        timingEvidence: @escaping TimingEvidenceProvider = { [:] },
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        onUserNotesUpdated: @escaping UserNotesUpdatedCallback = { _, _ in },
        writer: @escaping Writer
    ) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.timingEvidence = timingEvidence
        self.clock = clock
        self.onUserNotesUpdated = onUserNotesUpdated
        self.writer = writer

        let evidenceResult: Result<[BrewJournalTimingIdentity: ShotTimingEvidence], Error>
        do {
            evidenceResult = .success(try timingEvidence())
        } catch {
            evidenceResult = .failure(error)
        }
        let classifyRinses: Bool
        let known: [BrewJournalTimingIdentity: ShotTimingEvidence]
        switch evidenceResult {
        case .success(let map):
            classifyRinses = true
            known = map
        case .failure:
            classifyRinses = false
            known = [:]
        }
        self.canClassifyRinses = classifyRinses

        var order: [String] = []
        var loaded: [String: BrewJournalEntry] = [:]
        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            let decoded = try Self.decode(rawData)
            order = decoded.order
            loaded = decoded.records
        }

        let inline = order.compactMap { id -> BrewJournalObservation? in
            guard let obs = loaded[id]?.observation, obs.machineTimingInterrupted != nil else { return nil }
            return obs
        }

        for id in order {
            if let entry = loaded[id] {
                loaded[id] = BrewJournalEntry(
                    observation: Self.overlayTiming(entry.observation, evidence: known),
                    notes: entry.notes
                )
            }
        }

        var recovered = loaded
        var recoveredStatuses = false
        for id in order {
            guard var entry = recovered[id] else { continue }
            if entry.observation.status.isUnsettled {
                var obs = entry.observation
                obs.status = .unknown
                entry = BrewJournalEntry(observation: obs, notes: entry.notes)
                recovered[id] = entry
                recoveredStatuses = true
            }
        }

        var cleanedOrder = order
        var cleaned = recovered
        var removedRinses = false
        if classifyRinses {
            cleanedOrder = order.filter { id in
                guard let entry = cleaned[id] else { return false }
                if Self.canRemoveRinse(entry, canClassifyRinses: true) {
                    cleaned.removeValue(forKey: id)
                    removedRinses = true
                    return false
                }
                return true
            }
        }

        self.recordOrder = order
        self.records = recovered
        self.inlineEvidence = inline

        if recoveredStatuses || removedRinses {
            let canMigrate = Self.inlineEvidenceCanMigrate(inline, timingEvidence: timingEvidence)
            if !canMigrate {
                // Retain original on-disk bytes until external timing evidence is durable.
                self.recordOrder = order
                self.records = recovered
            } else if recoveredStatuses {
                let encoded = try Self.encode(order: cleanedOrder, records: cleaned, includeInterruption: false)
                guard writer(encoded, self.fileURL) else {
                    throw BrewJournalError.persistenceFailed("failed to persist recovered journal")
                }
                self.recordOrder = cleanedOrder
                self.records = cleaned
                self.inlineEvidence = []
                self.revision += 1
            } else {
                // Rinse-only cleanup is best-effort and must not break a safe read.
                if let encoded = try? Self.encode(order: cleanedOrder, records: cleaned, includeInterruption: false),
                   writer(encoded, self.fileURL) {
                    self.recordOrder = cleanedOrder
                    self.records = cleaned
                    self.inlineEvidence = []
                    self.revision += 1
                }
            }
        }
    }

    // MARK: - Queries

    public func find(id: String) -> BrewJournalEntry? {
        guard let entry = records[id], !Self.hideRinse(entry, canClassifyRinses: canClassifyRinses) else {
            return nil
        }
        return entry
    }

    public func isHiddenRinse(id: String) -> Bool {
        guard let entry = records[id] else { return false }
        return Self.hideRinse(entry, canClassifyRinses: canClassifyRinses)
    }

    public func entries() -> [BrewJournalEntry] {
        recordOrder
            .compactMap { records[$0] }
            .filter { !Self.hideRinse($0, canClassifyRinses: canClassifyRinses) }
            .sorted { lhs, rhs in
                if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                    return lhs.observation.startedAtMs > rhs.observation.startedAtMs
                }
                return lhs.observation.id.utf16.lexicographicallyPrecedes(rhs.observation.id.utf16)
            }
    }

    public func exportJSON() throws -> String {
        var visibleOrder: [String] = []
        var visibleRecords: [String: BrewJournalEntry] = [:]
        for id in recordOrder {
            if let entry = records[id], !Self.hideRinse(entry, canClassifyRinses: canClassifyRinses) {
                visibleOrder.append(id)
                visibleRecords[id] = entry
            }
        }
        let data = try Self.encode(order: visibleOrder, records: visibleRecords, includeInterruption: true)
        guard let text = String(data: data, encoding: .utf8) else {
            throw BrewJournalError.persistenceFailed("failed to encode journal export as UTF-8")
        }
        return text
    }

    // MARK: - Mutations

    public func observe(_ value: BrewJournalObservation) throws {
        try Self.validate(value)
        let previous = records[value.id]
        if let previous {
            try Self.sameIdentity(previous.observation, value)
        }
        let mergedObs = previous.map { Self.mergeInterruption(base: value, prior: $0.observation, incoming: value) } ?? value
        let entry = BrewJournalEntry(observation: mergedObs, notes: previous?.notes ?? BrewJournalNotes())
        if entry == previous || (previous == nil && Self.hideRinse(entry, canClassifyRinses: canClassifyRinses)) {
            return
        }
        var nextOrder = recordOrder
        var nextRecords = records
        Self.retainObservation(
            entry,
            order: &nextOrder,
            records: &nextRecords,
            canClassifyRinses: canClassifyRinses
        )
        if nextRecords != records || nextOrder != recordOrder {
            try commit(order: nextOrder, records: nextRecords)
        }
    }

    /// Atomically updates the recorded final weight of an already-ended shot observation
    /// (e.g., after post-stop drip settles) while leaving user tasting notes and `notesUpdatedAtMs` untouched.
    @discardableResult
    public func updateFinalWeight(id: String, weightHundredthsGram: Int) throws -> Bool {
        guard weightHundredthsGram >= 0,
              let previous = records[id],
              previous.observation.status == .ended,
              previous.observation.weightHundredthsGram != weightHundredthsGram else {
            return false
        }
        let obs = previous.observation
        let updatedObs = BrewJournalObservation(
            id: obs.id,
            curveId: obs.curveId,
            startedAtMs: obs.startedAtMs,
            endedAtMs: obs.endedAtMs,
            elapsedMs: obs.elapsedMs,
            status: obs.status,
            reason: obs.reason,
            weightHundredthsGram: weightHundredthsGram,
            observedMachineElapsedSeconds: obs.observedMachineElapsedSeconds,
            timingEvidenceVersion: obs.timingEvidenceVersion,
            machineTimingInterrupted: obs.machineTimingInterrupted,
            slot: obs.slot
        )
        try Self.validate(updatedObs)
        var nextOrder = recordOrder
        var nextRecords = records
        let updated = BrewJournalEntry(observation: updatedObs, notes: previous.notes)
        Self.retainObservation(
            updated,
            order: &nextOrder,
            records: &nextRecords,
            canClassifyRinses: canClassifyRinses
        )
        try commit(order: nextOrder, records: nextRecords)
        return true
    }

    public func edit(id: String, notes: BrewJournalNotes) throws {
        try Self.validate(notes)
        guard let previous = records[id] else {
            throw BrewJournalError.shotNotFound(id)
        }
        if previous.notes == notes {
            return
        }
        var nextOrder = recordOrder
        var nextRecords = records
        let updated = BrewJournalEntry(observation: previous.observation, notes: notes)
        Self.retainObservation(
            updated,
            order: &nextOrder,
            records: &nextRecords,
            canClassifyRinses: canClassifyRinses
        )
        try commit(order: nextOrder, records: nextRecords)
    }

    /// Updates notes on behalf of a user edit: refreshes `notesUpdatedAtMs` ONLY when user-authored
    /// tasting, grind, curve expectation, next adjustment, or rating fields actually change.
    public func editUserNotes(id: String, notes: BrewJournalNotes, nowMs: Int64? = nil) throws {
        guard let previous = records[id] else {
            throw BrewJournalError.shotNotFound(id)
        }
        let resolvedNow = nowMs ?? clock()
        var resolved = notes
        if notes.userNotesDiffer(from: previous.notes) {
            if let explicit = notes.notesUpdatedAtMs, explicit != previous.notes.notesUpdatedAtMs {
                resolved.notesUpdatedAtMs = explicit
            } else {
                resolved.notesUpdatedAtMs = resolvedNow
            }
        } else {
            resolved.notesUpdatedAtMs = previous.notes.notesUpdatedAtMs
        }
        try edit(id: id, notes: resolved)
        if resolved != previous.notes {
            onUserNotesUpdated(id, resolved)
        }
    }

    @discardableResult
    public func delete(id: String) throws -> Bool {
        guard records[id] != nil else { return false }
        var nextOrder = recordOrder
        var nextRecords = records
        nextRecords.removeValue(forKey: id)
        nextOrder.removeAll { $0 == id }
        try commit(order: nextOrder, records: nextRecords)
        return true
    }

    /// Restores a previously deleted entry snapshot if its shot ID does not already exist.
    @discardableResult
    public func restore(_ entry: BrewJournalEntry) throws -> Bool {
        try Self.validate(entry.observation)
        try Self.validate(entry.notes)
        guard records[entry.observation.id] == nil else { return false }
        var nextOrder = recordOrder
        var nextRecords = records
        nextOrder.append(entry.observation.id)
        nextRecords[entry.observation.id] = entry
        try commit(order: nextOrder, records: nextRecords)
        return true
    }

    @discardableResult
    public func importRecent(_ values: [BrewJournalObservation]) throws -> Int {
        var nextOrder = recordOrder
        var nextRecords = records
        var added = 0
        for value in values {
            try Self.validate(value)
            if let previous = nextRecords[value.id] {
                try Self.sameIdentity(previous.observation, value)
            } else {
                let entry = BrewJournalEntry(observation: value, notes: BrewJournalNotes())
                if !Self.hideRinse(entry, canClassifyRinses: canClassifyRinses) {
                    nextOrder.append(value.id)
                    nextRecords[value.id] = entry
                    added += 1
                }
            }
        }
        if added > 0 {
            try commit(order: nextOrder, records: nextRecords)
        }
        return added
    }

    /// Pure read-only merge combining `BrewJournalStore` entries with non-`.notStarted`
    /// `ShotHistoryStore` entries so read-only AI and Open MCP queries never miss unreconciled
    /// or legacy shots while preserving existing user tasting notes.
    public static func mergedWithShotHistory(
        journalEntries: [BrewJournalEntry],
        historyEntries: [ShotHistoryEntry]
    ) -> [BrewJournalEntry] {
        var byId: [String: BrewJournalEntry] = [:]
        var orderedIds: [String] = []
        byId.reserveCapacity(journalEntries.count + historyEntries.count)
        orderedIds.reserveCapacity(journalEntries.count + historyEntries.count)

        for entry in journalEntries where entry.observation.status != .notStarted {
            byId[entry.observation.id] = entry
            orderedIds.append(entry.observation.id)
        }

        for raw in historyEntries where raw.status != .notStarted {
            let trimmedId = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedId.isEmpty, raw.id.utf16.count <= 256 else { continue }
            let incoming = BrewJournalObservation(shotHistoryEntry: raw)
            if let existing = byId[raw.id] {
                let prior = existing.observation
                guard prior.curveId == incoming.curveId && prior.startedAtMs == incoming.startedAtMs else {
                    continue
                }
                var merged = (!prior.status.isTerminal && incoming.status.isTerminal) ? incoming : prior
                merged.endedAtMs = merged.endedAtMs ?? incoming.endedAtMs ?? prior.endedAtMs
                merged.elapsedMs = merged.elapsedMs ?? incoming.elapsedMs ?? prior.elapsedMs
                merged.reason = merged.reason ?? incoming.reason ?? prior.reason
                merged.weightHundredthsGram = merged.weightHundredthsGram ?? incoming.weightHundredthsGram ?? prior.weightHundredthsGram
                merged.observedMachineElapsedSeconds = merged.observedMachineElapsedSeconds ?? incoming.observedMachineElapsedSeconds ?? prior.observedMachineElapsedSeconds
                merged.timingEvidenceVersion = max(prior.timingEvidenceVersion, incoming.timingEvidenceVersion)
                merged.observedSampleCoverageMs = merged.observedSampleCoverageMs ?? incoming.observedSampleCoverageMs ?? prior.observedSampleCoverageMs
                merged.slot = prior.slot ?? incoming.slot
                merged = Self.mergeInterruption(base: merged, prior: prior, incoming: incoming)
                byId[raw.id] = BrewJournalEntry(observation: merged, notes: existing.notes)
            } else {
                byId[raw.id] = BrewJournalEntry(observation: incoming, notes: BrewJournalNotes())
                orderedIds.append(raw.id)
            }
        }

        return orderedIds.compactMap { byId[$0] }.sorted { lhs, rhs in
            if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                return lhs.observation.startedAtMs > rhs.observation.startedAtMs
            }
            return lhs.observation.id > rhs.observation.id
        }
    }

    @discardableResult
    public func reconcileRecent(_ values: [BrewJournalObservation]) throws -> Bool {
        var nextOrder = recordOrder
        var nextRecords = records
        for value in values {
            try Self.validate(value)
            let previous = nextRecords[value.id]
            let entry: BrewJournalEntry
            if let previous {
                let prior = previous.observation
                try Self.sameIdentity(prior, value)
                var base: BrewJournalObservation
                if !prior.status.isTerminal && value.status.isTerminal {
                    base = value
                    base.slot = value.slot ?? prior.slot
                } else if prior.status == value.status {
                    base = prior
                    base.observedMachineElapsedSeconds = prior.observedMachineElapsedSeconds ?? value.observedMachineElapsedSeconds
                    base.timingEvidenceVersion = max(prior.timingEvidenceVersion, value.timingEvidenceVersion)
                    base.observedSampleCoverageMs = prior.observedSampleCoverageMs ?? value.observedSampleCoverageMs
                    base.slot = prior.slot ?? value.slot
                } else {
                    base = prior
                    base.slot = prior.slot ?? value.slot
                }
                entry = BrewJournalEntry(
                    observation: Self.mergeInterruption(base: base, prior: prior, incoming: value),
                    notes: previous.notes
                )
            } else {
                entry = BrewJournalEntry(observation: value, notes: BrewJournalNotes())
            }
            if previous != nil || !Self.hideRinse(entry, canClassifyRinses: canClassifyRinses) {
                Self.retainObservation(
                    entry,
                    order: &nextOrder,
                    records: &nextRecords,
                    canClassifyRinses: canClassifyRinses
                )
            }
        }

        nextOrder = nextOrder.filter { id in
            guard let entry = nextRecords[id] else { return false }
            if Self.canRemoveRinse(entry, canClassifyRinses: canClassifyRinses) {
                nextRecords.removeValue(forKey: id)
                return false
            }
            return true
        }

        if nextRecords == records && nextOrder == recordOrder {
            return true
        }

        let cleanupOnly = nextRecords.allSatisfy { id, entry in records[id] == entry }
            && records.allSatisfy { id, entry in nextRecords[id] != nil || Self.canRemoveRinse(entry, canClassifyRinses: canClassifyRinses) }
        if cleanupOnly {
            do {
                try commit(order: nextOrder, records: nextRecords)
                return true
            } catch {
                return false
            }
        }
        try commit(order: nextOrder, records: nextRecords)
        return true
    }

    // MARK: - Stateless Validation & Read-Only Inspection

    public static func validateDocumentData(_ data: Data) throws {
        _ = try decode(data)
    }

    public static func readOnlyObservations(
        from text: String,
        evidence: [BrewJournalTimingIdentity: ShotTimingEvidence]? = [:]
    ) throws -> [BrewJournalObservation] {
        try readOnlyEntries(from: text, evidence: evidence).map(\.observation)
    }

    public static func readOnlyEntries(
        from text: String,
        evidence: [BrewJournalTimingIdentity: ShotTimingEvidence]? = [:]
    ) throws -> [BrewJournalEntry] {
        let decoded = try decode(Data(text.utf8))
        return decoded.order
            .compactMap { id -> BrewJournalEntry? in
                guard let entry = decoded.records[id] else { return nil }
                guard let evidence else { return entry }
                let overlaid = BrewJournalEntry(
                    observation: overlayTiming(entry.observation, evidence: evidence),
                    notes: entry.notes
                )
                return isUnannotatedRinse(overlaid) ? nil : overlaid
            }
            .sorted { lhs, rhs in
                if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                    return lhs.observation.startedAtMs > rhs.observation.startedAtMs
                }
                return lhs.observation.id.utf16.lexicographicallyPrecedes(rhs.observation.id.utf16)
            }
    }

    // MARK: - Internal Helpers

    private func commit(order: [String], records: [String: BrewJournalEntry]) throws {
        guard Self.inlineEvidenceCanMigrate(inlineEvidence, timingEvidence: timingEvidence) else {
            throw BrewJournalError.inlineEvidencePendingMigration
        }
        let encoded = try Self.encode(order: order, records: records, includeInterruption: false)
        guard writer(encoded, fileURL) else {
            throw BrewJournalError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
        self.recordOrder = order
        self.records = records
        self.inlineEvidence = []
        self.revision += 1
    }

    private static func inlineEvidenceCanMigrate(
        _ inline: [BrewJournalObservation],
        timingEvidence: TimingEvidenceProvider
    ) -> Bool {
        if inline.isEmpty { return true }
        guard let external = try? timingEvidence() else { return false }
        return inline.allSatisfy { observation in
            guard let stored = external[observation.timingIdentity] else { return false }
            if stored.interrupted {
                return observation.machineTimingInterrupted != true
                    || stored.seconds == observation.observedMachineElapsedSeconds
            }
            return observation.machineTimingInterrupted == false
        }
    }

    private static func isUnannotatedRinse(_ entry: BrewJournalEntry) -> Bool {
        entry.notes == BrewJournalNotes()
            && RealExtractionClassifier.isShortManualRinse(
                curveId: entry.observation.curveId,
                ended: entry.observation.status == .ended,
                seconds: entry.observation.observedMachineElapsedSeconds,
                interrupted: entry.observation.machineTimingInterrupted
            )
    }

    private static func hideRinse(_ entry: BrewJournalEntry, canClassifyRinses: Bool) -> Bool {
        canClassifyRinses && isUnannotatedRinse(entry)
    }

    private static func canRemoveRinse(_ entry: BrewJournalEntry, canClassifyRinses: Bool) -> Bool {
        hideRinse(entry, canClassifyRinses: canClassifyRinses)
            && RealExtractionClassifier.hasShortRinseCoverage(coverageMs: entry.observation.observedSampleCoverageMs)
    }

    private static func retainObservation(
        _ entry: BrewJournalEntry,
        order: inout [String],
        records: inout [String: BrewJournalEntry],
        canClassifyRinses: Bool
    ) {
        let id = entry.observation.id
        if canRemoveRinse(entry, canClassifyRinses: canClassifyRinses) {
            records.removeValue(forKey: id)
            order.removeAll { $0 == id }
        } else {
            if records[id] == nil {
                order.append(id)
            }
            records[id] = entry
        }
    }

    private static func overlayTiming(
        _ value: BrewJournalObservation,
        evidence: [BrewJournalTimingIdentity: ShotTimingEvidence]
    ) -> BrewJournalObservation {
        guard let known = evidence[value.timingIdentity] else { return value }
        var updated = value
        if known.interrupted {
            updated.machineTimingInterrupted = true
            updated.observedMachineElapsedSeconds = known.seconds
            return updated
        }
        if value.machineTimingInterrupted == true {
            return value
        }
        updated.machineTimingInterrupted = false
        return updated
    }

    private static func mergeInterruption(
        base: BrewJournalObservation,
        prior: BrewJournalObservation,
        incoming: BrewJournalObservation
    ) -> BrewJournalObservation {
        var result = base
        let interrupted: BrewJournalObservation?
        if prior.machineTimingInterrupted == true {
            interrupted = prior
        } else if incoming.machineTimingInterrupted == true {
            interrupted = incoming
        } else {
            interrupted = nil
        }
        if let interrupted {
            result.machineTimingInterrupted = true
            result.observedMachineElapsedSeconds = interrupted.observedMachineElapsedSeconds
        } else {
            result.machineTimingInterrupted = prior.machineTimingInterrupted ?? incoming.machineTimingInterrupted
        }
        return result
    }

    private static func sameIdentity(_ a: BrewJournalObservation, _ b: BrewJournalObservation) throws {
        guard a.curveId == b.curveId && a.startedAtMs == b.startedAtMs else {
            throw BrewJournalError.invalidArgument("Shot ID has different identity: \(a.id)")
        }
    }

    private static func validate(_ value: BrewJournalObservation) throws {
        guard !value.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.id.utf16.count <= 256 else {
            throw BrewJournalError.invalidArgument("Invalid journal shot ID")
        }
        guard !value.curveId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.curveId.utf16.count <= 256 else {
            throw BrewJournalError.invalidArgument("Invalid journal curve ID")
        }
        guard value.startedAtMs >= 0 else {
            throw BrewJournalError.invalidArgument("startedAtMs must be non-negative")
        }
        if let endedAt = value.endedAtMs, endedAt < value.startedAtMs {
            throw BrewJournalError.invalidArgument("endedAtMs must be >= startedAtMs")
        }
        if let seconds = value.observedMachineElapsedSeconds, !(0...65_535).contains(seconds) {
            throw BrewJournalError.invalidArgument("observedMachineElapsedSeconds out of range")
        }
        guard (0...1).contains(value.timingEvidenceVersion) else {
            throw BrewJournalError.invalidArgument("timingEvidenceVersion out of range")
        }
        if let coverage = value.observedSampleCoverageMs, coverage <= 0 {
            throw BrewJournalError.invalidArgument("observedSampleCoverageMs must be positive")
        }
        if let elapsed = value.elapsedMs, elapsed < 0 {
            throw BrewJournalError.invalidArgument("elapsedMs must be non-negative")
        }
        if let weight = value.weightHundredthsGram,
           weight < Int(Int32.min) || weight > Int(Int32.max) {
            throw BrewJournalError.invalidArgument("weightHundredthsGram out of Int32 bounds")
        }
        if let reason = value.reason, reason.utf16.count > 16_000 {
            throw BrewJournalError.invalidArgument("reason exceeds 16000 UTF-16 units")
        }
        if let slot = value.slot, !(1...9).contains(slot) {
            throw BrewJournalError.invalidArgument("slot must be in 1...9")
        }
    }

    private static func validate(_ notes: BrewJournalNotes) throws {
        guard (notes.beanId == nil) == (notes.beanName == nil) else {
            throw BrewJournalError.invalidArgument("beanId and beanName must be both present or both nil")
        }
        if let beanId = notes.beanId {
            guard !beanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, beanId.utf16.count <= 256 else {
                throw BrewJournalError.invalidArgument("Invalid journal beanId")
            }
        }
        if let beanName = notes.beanName {
            guard !beanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, beanName.utf16.count <= 4_096 else {
                throw BrewJournalError.invalidArgument("Invalid journal beanName")
            }
        }
        if let doseMg = notes.doseMg, doseMg <= 0 {
            throw BrewJournalError.invalidArgument("doseMg must be positive")
        }
        for text in [notes.grind, notes.curveExpectation, notes.taste, notes.nextAdjustment] {
            guard text.utf16.count <= 16_000 else {
                throw BrewJournalError.invalidArgument("Journal note text exceeds 16000 UTF-16 units")
            }
        }
        if let rating = notes.rating, !(1...5).contains(rating) {
            throw BrewJournalError.invalidArgument("Journal rating must be in 1...5")
        }
        if let updatedAt = notes.notesUpdatedAtMs, updatedAt < 0 {
            throw BrewJournalError.invalidArgument("notesUpdatedAtMs must be non-negative")
        }
    }

    private static func encode(
        order: [String],
        records: [String: BrewJournalEntry],
        includeInterruption: Bool
    ) throws -> Data {
        let orderedEntries = order.compactMap { records[$0] }
        let withInterruption = includeInterruption && orderedEntries.contains { $0.observation.machineTimingInterrupted != nil }
        let withV5Notes = orderedEntries.contains { $0.notes.rating != nil || $0.notes.notesUpdatedAtMs != nil }
        let withV6Slot = orderedEntries.contains { $0.observation.slot != nil }
        let schema: Int
        if withV6Slot {
            schema = 6
        } else if withV5Notes {
            schema = 5
        } else if withInterruption {
            schema = 4
        } else {
            schema = 3
        }

        var entriesArray: [[String: Any]] = []
        entriesArray.reserveCapacity(orderedEntries.count)
        for entry in orderedEntries {
            let shot = entry.observation
            let notes = entry.notes
            let visibleSeconds: Any
            if withInterruption || shot.machineTimingInterrupted != true {
                visibleSeconds = shot.observedMachineElapsedSeconds ?? NSNull()
            } else {
                visibleSeconds = NSNull()
            }
            var shotObj: [String: Any] = [
                "id": shot.id,
                "curveId": shot.curveId,
                "startedAtMs": shot.startedAtMs,
                "endedAtMs": shot.endedAtMs ?? NSNull(),
                "elapsedMs": shot.elapsedMs ?? NSNull(),
                "status": shot.status.rawValue,
                "reason": shot.reason ?? NSNull(),
                "weightHundredthsGram": shot.weightHundredthsGram ?? NSNull(),
                "observedMachineElapsedSeconds": visibleSeconds,
                "timingEvidenceVersion": shot.timingEvidenceVersion,
                "observedSampleCoverageMs": shot.observedSampleCoverageMs ?? NSNull(),
            ]
            if schema >= 4 {
                shotObj["machineTimingInterrupted"] = withInterruption
                    ? (shot.machineTimingInterrupted ?? NSNull())
                    : NSNull()
            }
            if schema >= 6 {
                shotObj["slot"] = shot.slot ?? NSNull()
            }
            var notesObj: [String: Any] = [
                "beanId": notes.beanId ?? NSNull(),
                "beanName": notes.beanName ?? NSNull(),
                "doseMg": notes.doseMg ?? NSNull(),
                "grind": notes.grind,
                "curveExpectation": notes.curveExpectation,
                "taste": notes.taste,
                "nextAdjustment": notes.nextAdjustment,
            ]
            if schema >= 5 {
                notesObj["rating"] = notes.rating ?? NSNull()
                notesObj["notesUpdatedAtMs"] = notes.notesUpdatedAtMs ?? NSNull()
            }
            entriesArray.append(["shot": shotObj, "notes": notesObj])
        }

        let checksum = try CanonicalJSONChecksum.sha256Hex(entriesArray)
        let root: [String: Any] = [
            "schema": schema,
            "entries": entriesArray,
            "checksum": checksum,
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes])
    }

    private static func decode(_ data: Data) throws -> (order: [String], records: [String: BrewJournalEntry]) {
        do {
            guard let text = String(data: data, encoding: .utf8),
                  let rawRoot = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: []),
                  let root = rawRoot as? [String: Any] else {
                throw BrewJournalError.corruptedStore("Invalid journal JSON or UTF-8")
            }
            guard Set(root.keys) == rootKeys else {
                throw BrewJournalError.corruptedStore("Unexpected journal root keys")
            }
            let schema = try StrictJSON.requireExactInt64(root["schema"], label: "schema")
            guard (1...6).contains(schema) else {
                throw BrewJournalError.corruptedStore("Unsupported journal schema \(schema)")
            }
            guard let entries = root["entries"] as? [Any],
                  let storedChecksum = root["checksum"] as? String else {
                throw BrewJournalError.corruptedStore("Invalid journal entries or checksum")
            }
            let expectedChecksum = try CanonicalJSONChecksum.sha256Hex(entries)
            guard BeanInventoryStore.constantTimeEqual(Data(storedChecksum.utf8), Data(expectedChecksum.utf8)) else {
                throw BrewJournalError.corruptedStore("Journal checksum mismatch")
            }

            var expectedShotKeys = baseShotKeys
            if schema >= 2 { expectedShotKeys.formUnion(timingShotKeys) }
            if schema >= 3 { expectedShotKeys.insert("observedSampleCoverageMs") }
            if schema >= 4 { expectedShotKeys.insert("machineTimingInterrupted") }
            if schema >= 6 { expectedShotKeys.insert("slot") }

            var expectedNoteKeys = baseNoteKeys
            if schema >= 5 { expectedNoteKeys.formUnion(["rating", "notesUpdatedAtMs"]) }

            var order: [String] = []
            var result: [String: BrewJournalEntry] = [:]
            order.reserveCapacity(entries.count)

            for rawItem in entries {
                guard let item = rawItem as? [String: Any],
                      Set(item.keys) == itemKeys,
                      let shot = item["shot"] as? [String: Any],
                      Set(shot.keys) == expectedShotKeys,
                      let note = item["notes"] as? [String: Any],
                      Set(note.keys) == expectedNoteKeys else {
                    throw BrewJournalError.corruptedStore("Invalid journal entry shape")
                }

                let weightInt64 = try StrictJSON.nullableExactInt64(shot["weightHundredthsGram"], label: "weightHundredthsGram")
                if let weightInt64, weightInt64 < Int64(Int32.min) || weightInt64 > Int64(Int32.max) {
                    throw BrewJournalError.corruptedStore("weightHundredthsGram out of Int32 bounds")
                }

                let statusRaw = try StrictJSON.requireString(shot["status"], label: "status")
                guard let status = ShotStatus(rawValue: statusRaw) else {
                    throw BrewJournalError.corruptedStore("Unknown shot status \(statusRaw)")
                }

                let observedSeconds: Int?
                let timingVersion: Int
                if schema >= 2 {
                    let rawSec = try StrictJSON.nullableExactInt64(shot["observedMachineElapsedSeconds"], label: "observedMachineElapsedSeconds")
                    if let rawSec {
                        guard (0...65_535).contains(rawSec) else {
                            throw BrewJournalError.corruptedStore("observedMachineElapsedSeconds out of range")
                        }
                        observedSeconds = Int(rawSec)
                    } else {
                        observedSeconds = nil
                    }
                    let rawVer = try StrictJSON.requireExactInt64(shot["timingEvidenceVersion"], label: "timingEvidenceVersion")
                    guard (0...1).contains(rawVer) else {
                        throw BrewJournalError.corruptedStore("timingEvidenceVersion out of range")
                    }
                    timingVersion = Int(rawVer)
                } else {
                    observedSeconds = nil
                    timingVersion = 0
                }

                let coverageMs = schema >= 3
                    ? try StrictJSON.nullableExactInt64(shot["observedSampleCoverageMs"], label: "observedSampleCoverageMs")
                    : nil
                let interrupted = schema >= 4
                    ? try StrictJSON.nullableExactBool(shot["machineTimingInterrupted"], label: "machineTimingInterrupted")
                    : nil
                let slotInt64 = schema >= 6
                    ? try StrictJSON.nullableExactInt64(shot["slot"], label: "slot")
                    : nil
                if let slotInt64, !(1...9).contains(slotInt64) {
                    throw BrewJournalError.corruptedStore("Invalid journal slot")
                }

                let observed = BrewJournalObservation(
                    id: try StrictJSON.requireString(shot["id"], label: "id"),
                    curveId: try StrictJSON.requireString(shot["curveId"], label: "curveId"),
                    startedAtMs: try StrictJSON.requireExactInt64(shot["startedAtMs"], label: "startedAtMs"),
                    endedAtMs: try StrictJSON.nullableExactInt64(shot["endedAtMs"], label: "endedAtMs"),
                    elapsedMs: try StrictJSON.nullableExactInt64(shot["elapsedMs"], label: "elapsedMs"),
                    status: status,
                    reason: try StrictJSON.nullableString(shot["reason"], label: "reason"),
                    weightHundredthsGram: weightInt64.map(Int.init),
                    observedMachineElapsedSeconds: observedSeconds,
                    timingEvidenceVersion: timingVersion,
                    observedSampleCoverageMs: coverageMs,
                    machineTimingInterrupted: interrupted,
                    slot: slotInt64.map(Int.init)
                )

                let ratingInt64 = schema >= 5
                    ? try StrictJSON.nullableExactInt64(note["rating"], label: "rating")
                    : nil
                if let ratingInt64, !(1...5).contains(ratingInt64) {
                    throw BrewJournalError.corruptedStore("Invalid journal rating")
                }
                let notesUpdatedAtMs = schema >= 5
                    ? try StrictJSON.nullableExactInt64(note["notesUpdatedAtMs"], label: "notesUpdatedAtMs")
                    : nil
                if let notesUpdatedAtMs, notesUpdatedAtMs < 0 {
                    throw BrewJournalError.corruptedStore("Negative notesUpdatedAtMs")
                }

                let notes = BrewJournalNotes(
                    beanId: try StrictJSON.nullableString(note["beanId"], label: "beanId"),
                    beanName: try StrictJSON.nullableString(note["beanName"], label: "beanName"),
                    doseMg: try StrictJSON.nullableExactInt64(note["doseMg"], label: "doseMg"),
                    grind: try StrictJSON.requireString(note["grind"], label: "grind"),
                    curveExpectation: try StrictJSON.requireString(note["curveExpectation"], label: "curveExpectation"),
                    taste: try StrictJSON.requireString(note["taste"], label: "taste"),
                    nextAdjustment: try StrictJSON.requireString(note["nextAdjustment"], label: "nextAdjustment"),
                    rating: ratingInt64.map(Int.init),
                    notesUpdatedAtMs: notesUpdatedAtMs
                )

                try validate(observed)
                try validate(notes)
                guard result[observed.id] == nil else {
                    throw BrewJournalError.corruptedStore("Duplicate journal shot \(observed.id)")
                }
                order.append(observed.id)
                result[observed.id] = BrewJournalEntry(observation: observed, notes: notes)
            }
            return (order, result)
        } catch let error as BrewJournalError {
            throw error
        } catch {
            throw BrewJournalError.corruptedStore("Journal is damaged or unsupported: \(error)")
        }
    }
}
