import CryptoKit
import Foundation
import HoyiProtocol
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum ShotStatus: String, Codable, Equatable, Sendable {
    case starting = "STARTING"
    case running = "RUNNING"
    case stopRequested = "STOP_REQUESTED"
    case ended = "ENDED"
    case unknown = "UNKNOWN"
    case notStarted = "NOT_STARTED"

    public var isTerminal: Bool {
        self == .ended || self == .notStarted
    }

    public var isUnsettled: Bool {
        self == .starting || self == .running || self == .stopRequested
    }
}

public enum BeverageWeightSource: String, Codable, Equatable, Sendable {
    case confirmed = "CONFIRMED"
    case estimated = "ESTIMATED"
}

/// Persisted stage-transition marker for an Advanced Mode (`0x02` hot-switch) extraction,
/// stored in the SHA-256 bound sidecar `stage-markers-<shotId>.tsv`.
public struct ShotStageMarker: Codable, Equatable, Hashable, Sendable {
    public let stageNumber: Int
    public let elapsedMs: Int64
    public let summary: String

    public init(stageNumber: Int, elapsedMs: Int64, summary: String) {
        self.stageNumber = stageNumber
        self.elapsedMs = elapsedMs
        self.summary = summary
    }
}

public struct ShotHistoryEntry: Codable, Equatable, Sendable {
    public let id: String
    public let curveId: String
    public let startedAtMs: Int64
    public var endedAtMs: Int64?
    public var elapsedMs: Int64?
    public var status: ShotStatus
    public var reason: String?
    public var weightHundredthsGram: Int?
    public var slot: Int?
    public var observedRunning: Bool
    public var observedMachineElapsedSeconds: Int?
    public var timingEvidenceVersion: Int
    public var observedSampleCoverageMs: Int64?
    public var machineTimingInterrupted: Bool?

    public init(
        id: String,
        curveId: String,
        startedAtMs: Int64,
        endedAtMs: Int64? = nil,
        elapsedMs: Int64? = nil,
        status: ShotStatus,
        reason: String? = nil,
        weightHundredthsGram: Int? = nil,
        slot: Int? = nil,
        observedRunning: Bool = false,
        observedMachineElapsedSeconds: Int? = nil,
        timingEvidenceVersion: Int = 0,
        observedSampleCoverageMs: Int64? = nil,
        machineTimingInterrupted: Bool? = nil
    ) {
        self.id = id
        self.curveId = curveId
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.elapsedMs = elapsedMs
        self.status = status
        self.reason = reason
        self.weightHundredthsGram = weightHundredthsGram
        self.slot = slot
        self.observedRunning = observedRunning
        self.observedMachineElapsedSeconds = observedMachineElapsedSeconds
        self.timingEvidenceVersion = timingEvidenceVersion
        self.observedSampleCoverageMs = observedSampleCoverageMs
        self.machineTimingInterrupted = machineTimingInterrupted
    }
}

public struct ShotTimingEvidence: Equatable, Sendable {
    public let shotId: String
    public let seconds: Int?
    public let sampleCoverageMs: Int64?
    public let interrupted: Bool

    public init(shotId: String, seconds: Int?, sampleCoverageMs: Int64?, interrupted: Bool) {
        precondition(!shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        precondition(seconds == nil || (0...65_535).contains(seconds!))
        precondition(sampleCoverageMs == nil || sampleCoverageMs! > 0)
        self.shotId = shotId
        self.seconds = seconds
        self.sampleCoverageMs = sampleCoverageMs
        self.interrupted = interrupted
    }
}

public struct ShotPoint: Equatable, Sendable {
    public let elapsedMs: Int64
    public let pressureTenthsBar: Int
    public let machineFlowTenthsMlPerSecond: Int
    public let waterTenthsMl: Int
    public let temperatureHundredthsC: Int
    public let weightHundredthsGram: Int?
    public let scaleFlowHundredths: Int?
    public let brewing: Bool?
    public let statusBits: Int?
    public let beverageHundredthsGram: Int?
    public let beverageSource: BeverageWeightSource?
    public let beverageSegmentId: Int?
    public let brewCompensationTenthsC: Int?
    public let leverOpeningPercent: Int?

    public init(
        elapsedMs: Int64,
        pressureTenthsBar: Int,
        machineFlowTenthsMlPerSecond: Int,
        waterTenthsMl: Int,
        temperatureHundredthsC: Int,
        weightHundredthsGram: Int?,
        scaleFlowHundredths: Int? = nil,
        brewing: Bool? = nil,
        statusBits: Int? = nil,
        beverageHundredthsGram: Int? = nil,
        beverageSource: BeverageWeightSource? = nil,
        beverageSegmentId: Int? = nil,
        brewCompensationTenthsC: Int? = nil,
        leverOpeningPercent: Int? = nil
    ) {
        self.elapsedMs = elapsedMs
        self.pressureTenthsBar = pressureTenthsBar
        self.machineFlowTenthsMlPerSecond = machineFlowTenthsMlPerSecond
        self.waterTenthsMl = waterTenthsMl
        self.temperatureHundredthsC = temperatureHundredthsC
        self.weightHundredthsGram = weightHundredthsGram
        self.scaleFlowHundredths = scaleFlowHundredths
        self.brewing = brewing
        self.statusBits = statusBits
        self.beverageHundredthsGram = beverageHundredthsGram
        self.beverageSource = beverageSource
        self.beverageSegmentId = beverageSegmentId
        self.brewCompensationTenthsC = brewCompensationTenthsC
        self.leverOpeningPercent = leverOpeningPercent
    }

    /// Measured brew temperature adjusted by recorded 0x83 compensation; legacy/unknown keeps raw.
    public var displayTemperatureHundredthsC: Int {
        BrewTemperaturePolicy.correctedTemperatureOrRaw(
            rawHundredthsC: temperatureHundredthsC,
            compensationTenthsC: brewCompensationTenthsC
        )
    }
}

public enum ShotHistoryError: Error, Equatable, Sendable {
    case activeShotExists
    case invalidCurveId(String)
    case invalidSlot(Int)
    case invalidShotId(String)
    case unreadableTimingEvidence
    case unrecognizedHistoryRows
    case invalidSampleData(String)
    case persistenceFailed(String)
}

/// Product shot history and sample store with 500-entry / 30-day bounds, cold-restart downgrade
/// of unsettled shots to `UNKNOWN`, atomic `F_FULLFSYNC` writes, 6–9 column sample TSV roundtrip,
/// and SHA-256 bound beverage & temperature-compensation sidecars.
public actor ShotHistoryStore {
    public static let maxEntries = 500
    public static let retentionWindowMs: Int64 = 30 * 24 * 60 * 60 * 1_000
    public static let maxPoints = 2_000
    public static let maxSampleFileBytes = 512 * 1_024
    public static let manualCurveId = "manual"
    public static let leverAutoCurveId = "lever-auto"
    public static let rightLeverSlot = 9

    public static let entriesBackupKey = "entries_v1"
    public static let timingEvidenceBackupKey = "machine_timing_evidence_v1"

    public struct BackupTSVSnapshot: Equatable, Sendable {
        public let entriesTSV: String
        public let timingEvidenceTSV: String?

        public init(entriesTSV: String, timingEvidenceTSV: String?) {
            self.entriesTSV = entriesTSV
            self.timingEvidenceTSV = timingEvidenceTSV
        }
    }

    private static let historyFileName = "entries_v1.tsv"
    private static let timingSidecarFileName = "machine_timing_evidence_v1.tsv"

    private static let headerV1 = "# openhoyi-shot-points-v1"
    private static let headerV2 = "# openhoyi-shot-points-v2"
    private static let headerV3 = "# openhoyi-shot-points-v3"
    private static let headerV4 = "# openhoyi-shot-points-v4"
    private static let headerV5 = "# openhoyi-shot-points-v5"
    private static let beverageHeader = "# openhoyi-shot-beverage-v1"
    private static let beverageSource = "# source=app-shot-baseline-v1"
    private static let compensationHeader = "# openhoyi-shot-temp-compensation-v1"
    private static let compensationSource = "# source=app-shot-settings-v1"
    private static let compensationPrefix = "brewCompensationTenthsC="
    private static let minCompensationTenthsC = -500
    private static let maxCompensationTenthsC = 500

    public static let stageMarkersHeader = "# openhoyi-shot-stage-markers-v1"
    public static let stageMarkersSource = "# source=app-shot-hotswitch-v1"
    public static let maxStageMarkerSummaryChars = 48
    public static let minStageMarkerLines = 4
    public static let maxStageMarkerLines = 43
    public static let maxStageMarkers = maxStageMarkerLines - 3

    internal struct SamplePersistenceHooks: Sendable {
        let writeAtomicDurable: @Sendable (Data, URL) -> Bool
        let removeDurable: @Sendable (URL) -> Bool

        static let live = SamplePersistenceHooks(
            writeAtomicDurable: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) },
            removeDurable: { url in DurableFileStore.removeDurable(at: url) }
        )
    }

    private static let shotIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{1,80}\z"#)
    private static let factoryIdRegex = try! NSRegularExpression(pattern: #"\Afactory-v3-(00[1-9]|0[1-9][0-9]|100)\z"#)
    private static let rawSampleFileRegex = try! NSRegularExpression(pattern: #"\Asamples-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let beverageFileRegex = try! NSRegularExpression(pattern: #"\Abeverage-samples-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let compensationFileRegex = try! NSRegularExpression(pattern: #"\Acompensation-samples-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let stageMarkersFileRegex = try! NSRegularExpression(pattern: #"\Astage-markers-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let sha256LowerHexRegex = try! NSRegularExpression(pattern: #"\A[0-9a-f]{64}\z"#)

    private struct TimingIdentity: Hashable, Sendable {
        let id: String
        let curveId: String
        let startedAtMs: Int64
    }

    private struct TimingRow: Equatable, Sendable {
        let interrupted: Bool
        let seconds: Int?
    }

    public let historyDirectory: URL
    public let samplesDirectory: URL

    private let nowMs: @Sendable () -> Int64
    private let idGenerator: @Sendable () -> String
    private let sampleHooks: SamplePersistenceHooks
    private var records: [ShotHistoryEntry]
    private var timingRows: [TimingIdentity: TimingRow]
    private var timingReadable: Bool
    private var unrecognizedRows: Bool
    private var activeId: String?

    private var historyURL: URL { historyDirectory.appendingPathComponent(Self.historyFileName) }
    private var timingURL: URL { historyDirectory.appendingPathComponent(Self.timingSidecarFileName) }

    public init(
        sandbox: StorageSandbox,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        idGenerator: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) throws {
        try self.init(
            historyDirectory: sandbox.historyDirectory,
            samplesDirectory: sandbox.samplesDirectory,
            nowMs: nowMs,
            idGenerator: idGenerator
        )
    }

    public init(
        historyDirectory: URL,
        samplesDirectory: URL,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        idGenerator: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) throws {
        try self.init(
            historyDirectory: historyDirectory,
            samplesDirectory: samplesDirectory,
            nowMs: nowMs,
            idGenerator: idGenerator,
            sampleHooks: .live
        )
    }

    internal init(
        historyDirectory: URL,
        samplesDirectory: URL,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        idGenerator: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
        sampleHooks: SamplePersistenceHooks
    ) throws {
        self.historyDirectory = historyDirectory.standardizedFileURL
        self.samplesDirectory = samplesDirectory.standardizedFileURL
        self.nowMs = nowMs
        self.idGenerator = idGenerator
        self.sampleHooks = sampleHooks

        let histURL = self.historyDirectory.appendingPathComponent(Self.historyFileName)
        let sidecarURL = self.historyDirectory.appendingPathComponent(Self.timingSidecarFileName)

        let rawHistory = try DurableFileStore.readData(at: histURL).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let decodedHistory = Self.decodeEntries(rawHistory)
        var loadedRecords = decodedHistory.entries
        self.unrecognizedRows = decodedHistory.hadUnrecognizedRows

        let rawSidecar = try DurableFileStore.readData(at: sidecarURL).map { String(decoding: $0, as: UTF8.self) }
        var readable = true
        var loadedTiming: [TimingIdentity: TimingRow] = [:]
        if let rawSidecar {
            do {
                loadedTiming = try Self.decodeTimingSidecar(rawSidecar)
            } catch {
                readable = false
            }
        }
        self.timingReadable = readable

        let needsInlineMigration = loadedRecords.contains { $0.machineTimingInterrupted != nil }
        for index in loadedRecords.indices {
            let entry = loadedRecords[index]
            let key = TimingIdentity(id: entry.id, curveId: entry.curveId, startedAtMs: entry.startedAtMs)
            guard let evidence = loadedTiming[key] else { continue }
            if evidence.interrupted {
                loadedRecords[index].machineTimingInterrupted = true
                loadedRecords[index].observedMachineElapsedSeconds = evidence.seconds
            } else if entry.machineTimingInterrupted != true {
                loadedRecords[index].machineTimingInterrupted = false
            }
        }

        // Cold restart recovery: downgrade any unsettled shot to UNKNOWN.
        var changed = false
        if readable {
            for index in loadedRecords.indices where loadedRecords[index].status.isUnsettled {
                loadedRecords[index].status = .unknown
                loadedRecords[index].reason = "进程中断"
                loadedRecords[index].machineTimingInterrupted = true
                changed = true
            }
            let evidenceSnapshot = loadedRecords
            let trimmed = Self.trimEntries(&loadedRecords, nowMs: nowMs())
            if trimmed || changed || needsInlineMigration {
                let nextTiming = Self.mergeTiming(existing: loadedTiming, from: evidenceSnapshot)
                try Self.persist(
                    entries: loadedRecords,
                    timing: nextTiming,
                    previousTiming: loadedTiming,
                    historyURL: histURL,
                    timingURL: sidecarURL
                )
                loadedTiming = nextTiming
            }
        }

        self.records = loadedRecords
        self.timingRows = loadedTiming
        self.activeId = nil
    }

    public func entries() -> [ShotHistoryEntry] {
        records
            .filter { !hideRinse($0) }
            .sorted { $0.startedAtMs > $1.startedAtMs }
    }

    public func allEntriesIncludingHiddenRinses() -> [ShotHistoryEntry] {
        records.sorted { $0.startedAtMs > $1.startedAtMs }
    }

    public func retainedSampleIds() -> Set<String> {
        Set(records.map(\.id))
    }

    public func contains(id: String) -> Bool {
        records.contains { $0.id == id }
    }

    public func find(id: String) -> ShotHistoryEntry? {
        records.first { $0.id == id }
    }

    public func isActive(id: String) -> Bool {
        activeId == id
    }

    public static func isValidShotId(_ id: String) -> Bool {
        matches(shotIdRegex, value: id)
    }

    // MARK: - Backup TSV Bridge (`prefs/shot_history.json`)

    public func exportBackupTSV() throws -> BackupTSVSnapshot {
        let entriesRaw = try DurableFileStore.readData(at: historyURL)
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let timingRaw = try DurableFileStore.readData(at: timingURL)
            .map { String(decoding: $0, as: UTF8.self) }
        return BackupTSVSnapshot(entriesTSV: entriesRaw, timingEvidenceTSV: timingRaw)
    }

    public func importBackupTSV(_ snapshot: BackupTSVSnapshot) throws {
        try importBackupTSV(
            snapshot,
            writeFile: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) },
            removeFile: { url in DurableFileStore.removeDurable(at: url) }
        )
    }

    internal func importBackupTSV(
        _ snapshot: BackupTSVSnapshot,
        writeFile: (Data, URL) -> Bool,
        removeFile: (URL) -> Bool
    ) throws {
        let decodedHistory = Self.decodeEntries(snapshot.entriesTSV)
        guard !decodedHistory.hadUnrecognizedRows else {
            throw ShotHistoryError.unrecognizedHistoryRows
        }
        var seenIds = Set<String>()
        var loadedRecords = decodedHistory.entries
        seenIds.reserveCapacity(loadedRecords.count)
        for entry in loadedRecords {
            guard Self.isValidShotId(entry.id) else {
                throw ShotHistoryError.invalidShotId(entry.id)
            }
            guard seenIds.insert(entry.id).inserted else {
                throw ShotHistoryError.invalidSampleData("duplicate shot id: \(entry.id)")
            }
        }
        var loadedTiming: [TimingIdentity: TimingRow] = [:]
        if let rawTiming = snapshot.timingEvidenceTSV {
            loadedTiming = try Self.decodeTimingSidecar(rawTiming)
        }
        for index in loadedRecords.indices {
            let entry = loadedRecords[index]
            let key = TimingIdentity(id: entry.id, curveId: entry.curveId, startedAtMs: entry.startedAtMs)
            guard let evidence = loadedTiming[key] else { continue }
            if evidence.interrupted {
                loadedRecords[index].machineTimingInterrupted = true
                loadedRecords[index].observedMachineElapsedSeconds = evidence.seconds
            } else if entry.machineTimingInterrupted != true {
                loadedRecords[index].machineTimingInterrupted = false
            }
        }

        // Mirror cold-restart recovery semantics: backups may never leave an unsettled active shot.
        var downgradedUnsettled = false
        for index in loadedRecords.indices where loadedRecords[index].status.isUnsettled {
            loadedRecords[index].status = .unknown
            loadedRecords[index].reason = "进程中断"
            loadedRecords[index].machineTimingInterrupted = true
            downgradedUnsettled = true
        }

        let targetTimingData: Data?
        let targetHistoryData: Data
        if downgradedUnsettled {
            loadedTiming = Self.mergeTiming(existing: loadedTiming, from: loadedRecords)
            targetTimingData = Data(Self.encodeTimingSidecar(loadedTiming).utf8)
            let body = loadedRecords.map(Self.encodeEntry).joined(separator: "\n")
            targetHistoryData = Data((loadedRecords.isEmpty ? "" : body + "\n").utf8)
        } else {
            targetTimingData = snapshot.timingEvidenceTSV.map { Data($0.utf8) }
            targetHistoryData = Data(snapshot.entriesTSV.utf8)
        }

        let previousTimingData = try DurableFileStore.readData(at: timingURL)
        var timingMutated = false
        if let targetTimingData {
            guard writeFile(targetTimingData, timingURL) else {
                throw ShotHistoryError.persistenceFailed("failed to write timing sidecar")
            }
            timingMutated = true
        } else if previousTimingData != nil {
            guard removeFile(timingURL) else {
                throw ShotHistoryError.persistenceFailed("failed to remove timing sidecar")
            }
            timingMutated = true
        }

        guard writeFile(targetHistoryData, historyURL) else {
            if timingMutated {
                if let previousTimingData {
                    _ = writeFile(previousTimingData, timingURL)
                } else {
                    _ = removeFile(timingURL)
                }
            }
            throw ShotHistoryError.persistenceFailed("failed to write shot history")
        }

        records = loadedRecords
        timingRows = loadedTiming
        timingReadable = true
        unrecognizedRows = false
        activeId = nil
    }

    public func begin(curveId: String, atMs: Int64? = nil, slot: Int = 7) throws -> String {
        guard activeId == nil else {
            throw ShotHistoryError.activeShotExists
        }
        guard timingReadable else {
            throw ShotHistoryError.unreadableTimingEvidence
        }
        let isPassive = curveId == Self.manualCurveId || curveId == Self.leverAutoCurveId
        let isFactory = Self.matches(Self.factoryIdRegex, value: curveId)
        let isCustomDraft = Self.isCanonicalDraftId(curveId)
        let isSequence = CurveSequenceDocument.isSequenceId(curveId)
        let isAdvancedPreset = AdvancedCurveProfile.isPresetId(curveId)
        guard isPassive || isFactory || isCustomDraft || isSequence || isAdvancedPreset else {
            throw ShotHistoryError.invalidCurveId(curveId)
        }
        let validSlot: Bool
        if curveId == Self.manualCurveId {
            validSlot = slot == 6
        } else if curveId == Self.leverAutoCurveId {
            validSlot = slot == Self.rightLeverSlot
        } else if isSequence || isAdvancedPreset {
            validSlot = slot == 7
        } else if isCustomDraft {
            validSlot = slot == 7 || slot == Self.rightLeverSlot
        } else {
            validSlot = (1...5).contains(slot) || slot == 7 || slot == Self.rightLeverSlot
        }
        guard validSlot else {
            throw ShotHistoryError.invalidSlot(slot)
        }

        let id = idGenerator()
        guard Self.matches(Self.shotIdRegex, value: id), !records.contains(where: { $0.id == id }) else {
            throw ShotHistoryError.invalidShotId(id)
        }
        let timestamp = atMs ?? nowMs()
        var next = records
        next.append(ShotHistoryEntry(
            id: id,
            curveId: curveId,
            startedAtMs: timestamp,
            status: .starting,
            slot: slot,
            timingEvidenceVersion: 1
        ))
        Self.trimEntries(&next, nowMs: nowMs())
        let nextTiming = Self.mergeTiming(existing: timingRows, from: next)
        try Self.persist(
            entries: next,
            timing: nextTiming,
            previousTiming: timingRows,
            historyURL: historyURL,
            timingURL: timingURL
        )
        records = next
        timingRows = nextTiming
        activeId = id
        return id
    }

    public func transition(
        status: ShotStatus,
        reason: String? = nil,
        weightHundredthsGram: Int? = nil,
        atMs: Int64? = nil,
        timing: ShotTimingEvidence? = nil
    ) throws {
        guard let id = activeId else { return }
        if let timing, timing.shotId != id { return }
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            activeId = nil
            return
        }
        guard timingReadable else {
            throw ShotHistoryError.unreadableTimingEvidence
        }

        var updated = records[index]
        let timestamp = atMs ?? nowMs()
        let terminal = status.isTerminal
        let partial = status == .unknown || timing?.interrupted == true
        updated.endedAtMs = terminal ? timestamp : nil
        updated.elapsedMs = terminal ? max(0, timestamp - updated.startedAtMs) : nil
        updated.status = status
        updated.reason = reason ?? updated.reason
        updated.weightHundredthsGram = status == .ended ? weightHundredthsGram : nil
        if updated.machineTimingInterrupted != true, let timing {
            updated.observedMachineElapsedSeconds = timing.seconds
        }
        if let coverage = timing?.sampleCoverageMs {
            updated.observedSampleCoverageMs = coverage
        }
        if updated.machineTimingInterrupted == true || partial {
            updated.machineTimingInterrupted = true
        } else if terminal && timing != nil {
            updated.machineTimingInterrupted = false
        }

        if updated != records[index] {
            var next = records
            next[index] = updated
            Self.trimEntries(&next, nowMs: nowMs())
            let nextTiming = Self.mergeTiming(existing: timingRows, from: next + [updated])
            try Self.persist(
                entries: next,
                timing: nextTiming,
                previousTiming: timingRows,
                historyURL: historyURL,
                timingURL: timingURL
            )
            records = next
            timingRows = nextTiming
        }
        if terminal {
            activeId = nil
        }
        if hideRinse(updated) {
            compactRinses([updated])
        }
    }

    /// Atomically updates the persisted final weight of an already-finalized `.ended` shot
    /// (e.g., once the 3.5-second post-stop drip observation settles) without altering `elapsedMs`,
    /// `endedAtMs`, `startedAtMs`, `status`, `reason`, or machine timing evidence.
    @discardableResult
    public func updateFinalWeight(id: String, weightHundredthsGram: Int) throws -> Bool {
        guard weightHundredthsGram >= 0,
              activeId != id,
              let index = records.firstIndex(where: { $0.id == id }),
              records[index].status == .ended else {
            return false
        }
        guard timingReadable else {
            throw ShotHistoryError.unreadableTimingEvidence
        }
        guard records[index].weightHundredthsGram != weightHundredthsGram else {
            return false
        }
        var next = records
        next[index].weightHundredthsGram = weightHundredthsGram
        Self.trimEntries(&next, nowMs: nowMs())
        let nextTiming = Self.mergeTiming(existing: timingRows, from: next)
        try Self.persist(
            entries: next,
            timing: nextTiming,
            previousTiming: timingRows,
            historyURL: historyURL,
            timingURL: timingURL
        )
        records = next
        timingRows = nextTiming
        return true
    }

    public func observeRunning() throws -> String? {
        guard let index = records.firstIndex(where: { $0.id == activeId }) else { return nil }
        let entry = records[index]
        if entry.curveId == Self.manualCurveId || entry.curveId == Self.leverAutoCurveId || entry.slot == Self.rightLeverSlot {
            return nil
        }
        if !entry.observedRunning {
            guard timingReadable else { throw ShotHistoryError.unreadableTimingEvidence }
            var next = records
            next[index].observedRunning = true
            Self.trimEntries(&next, nowMs: nowMs())
            let nextTiming = Self.mergeTiming(existing: timingRows, from: next)
            try Self.persist(
                entries: next,
                timing: nextTiming,
                previousTiming: timingRows,
                historyURL: historyURL,
                timingURL: timingURL
            )
            records = next
            timingRows = nextTiming
        }
        return records[index].id
    }

    public func abandon(id: String, reason: String, atMs: Int64? = nil, timing: ShotTimingEvidence? = nil) throws {
        guard activeId == id else { return }
        if let timing, timing.shotId != id { return }
        try transition(status: .unknown, reason: reason, weightHundredthsGram: nil, atMs: atMs, timing: timing)
        activeId = nil
    }

    /// Terminates an active shot as `NOT_STARTED` when rejected or aborted before any hardware start command is sent.
    public func markNotStarted(id: String, reason: String, atMs: Int64? = nil) throws {
        guard activeId == id else { return }
        try transition(status: .notStarted, reason: reason, weightHundredthsGram: nil, atMs: atMs, timing: nil)
        activeId = nil
    }

    public func delete(id: String) throws -> Bool {
        if activeId == id { return false }
        guard timingReadable else { throw ShotHistoryError.unreadableTimingEvidence }
        guard !unrecognizedRows else { throw ShotHistoryError.unrecognizedHistoryRows }
        guard let index = records.firstIndex(where: { $0.id == id }) else { return false }
        var next = records
        next.remove(at: index)
        let nextTiming = Self.mergeTiming(existing: timingRows, from: next)
        try Self.persist(
            entries: next,
            timing: nextTiming,
            previousTiming: timingRows,
            historyURL: historyURL,
            timingURL: timingURL
        )
        records = next
        timingRows = nextTiming
        try? deleteSamples(id: id)
        return true
    }

    /// Restores a previously deleted historical shot snapshot when its ID is not already present.
    @discardableResult
    public func restore(_ entry: ShotHistoryEntry) throws -> Bool {
        guard timingReadable else { throw ShotHistoryError.unreadableTimingEvidence }
        guard !unrecognizedRows else { throw ShotHistoryError.unrecognizedHistoryRows }
        guard !records.contains(where: { $0.id == entry.id }) else { return false }
        var next = records + [entry]
        next.sort { $0.startedAtMs < $1.startedAtMs }
        let nextTiming = Self.mergeTiming(existing: timingRows, from: next)
        try Self.persist(
            entries: next,
            timing: nextTiming,
            previousTiming: timingRows,
            historyURL: historyURL,
            timingURL: timingURL
        )
        records = next
        timingRows = nextTiming
        return true
    }

    /// Maps each requested shot ID to `true` when at least one sample row exists (or when the file is
    /// unreadable/corrupted and must be preserved conservatively), and `false` ONLY when confirmed empty
    /// (missing sample TSV or valid `v1..v5` header with 0 rows).
    public func sampleAvailability(for ids: [String]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if result[id] != nil { continue }
            result[id] = !hasConfirmedZeroSamples(id: id)
        }
        return result
    }

    /// Returns stored shot IDs whose sample TSV is confirmed missing or valid header-only (0 sample points).
    /// Corrupted, unreadable, oversized, or 0-byte truncated sample files are conservatively excluded.
    public func emptySampleShotIds() -> Set<String> {
        var emptyIds = Set<String>()
        for entry in records where hasConfirmedZeroSamples(id: entry.id) {
            emptyIds.insert(entry.id)
        }
        return emptyIds
    }

    /// Atomically removes a batch of historical shots in a single durable `F_FULLFSYNC` rewrite
    /// and cleans up their sample files. Rejects unreadable timing evidence or unrecognized rows,
    /// and automatically skips the currently active shot ID.
    @discardableResult
    public func deleteBatch(ids: Set<String>) throws -> [String] {
        guard timingReadable else { throw ShotHistoryError.unreadableTimingEvidence }
        guard !unrecognizedRows else { throw ShotHistoryError.unrecognizedHistoryRows }
        let eligibleIds: Set<String>
        if let activeId {
            eligibleIds = ids.subtracting([activeId])
        } else {
            eligibleIds = ids
        }
        guard !eligibleIds.isEmpty else { return [] }
        let deletedIds = records.compactMap { eligibleIds.contains($0.id) ? $0.id : nil }
        guard !deletedIds.isEmpty else { return [] }
        let deletedSet = Set(deletedIds)
        let next = records.filter { !deletedSet.contains($0.id) }
        let nextTiming = Self.mergeTiming(existing: timingRows, from: next)
        try Self.persist(
            entries: next,
            timing: nextTiming,
            previousTiming: timingRows,
            historyURL: historyURL,
            timingURL: timingURL
        )
        records = next
        timingRows = nextTiming
        for id in deletedIds {
            try? deleteSamples(id: id)
        }
        return deletedIds
    }

    private func hideRinse(_ entry: ShotHistoryEntry) -> Bool {
        timingReadable && RealExtractionClassifier.isShortManualRinse(
            curveId: entry.curveId,
            ended: entry.status == .ended,
            seconds: entry.observedMachineElapsedSeconds,
            interrupted: entry.machineTimingInterrupted
        )
    }

    private func compactRinses(_ candidates: [ShotHistoryEntry]) {
        // Optional compaction must never discard rows which this version cannot read.
        guard timingReadable, !unrecognizedRows else { return }
        let rinseIds = Set(
            candidates.compactMap { entry -> String? in
                guard hideRinse(entry),
                      RealExtractionClassifier.hasShortRinseCoverage(coverageMs: entry.observedSampleCoverageMs) else {
                    return nil
                }
                return entry.id
            }
        )
        guard !rinseIds.isEmpty else { return }
        let retained = records.filter { !rinseIds.contains($0.id) }
        guard retained.count != records.count else { return }
        do {
            try Self.persist(
                entries: retained,
                timing: timingRows,
                previousTiming: timingRows,
                historyURL: historyURL,
                timingURL: timingURL
            )
            records = retained
            for id in rinseIds {
                try? deleteSamples(id: id)
            }
        } catch {
            // Best-effort compaction: retain persisted records on disk without breaking history reads.
        }
    }

    private func hasConfirmedZeroSamples(id: String) -> Bool {
        guard let url = try? sampleURL(for: id) else { return false }
        do {
            guard let rawData = try DurableFileStore.readData(at: url) else {
                return true
            }
            guard rawData.count <= Self.maxSampleFileBytes,
                  let text = String(data: rawData, encoding: .utf8) else {
                return false
            }
            let lines = Self.splitLines(text)
            guard let header = lines.first else {
                return false
            }
            let validHeader = header == Self.headerV1
                || header == Self.headerV2
                || header == Self.headerV3
                || header == Self.headerV4
                || header == Self.headerV5
            guard validHeader else {
                return false
            }
            return lines.count == 1
        } catch {
            return false
        }
    }

    // MARK: - Shot Samples TSV + SHA-256 Bound Sidecars

    public func saveSamples(
        id: String,
        points: [ShotPoint],
        stageMarkers: [ShotStageMarker]? = nil
    ) throws {
        let targetURL = try sampleURL(for: id)
        guard points.count <= Self.maxPoints else {
            throw ShotHistoryError.invalidSampleData("point count exceeds \(Self.maxPoints)")
        }
        if let stageMarkers, !stageMarkers.isEmpty {
            try Self.validateStageMarkers(stageMarkers)
        }
        for point in points {
            guard point.elapsedMs >= 0 else {
                throw ShotHistoryError.invalidSampleData("negative elapsedMs")
            }
            if let statusBits = point.statusBits, !(0...255).contains(statusBits) {
                throw ShotHistoryError.invalidSampleData("statusBits out of range")
            }
            if let leverOpeningPercent = point.leverOpeningPercent, !(0...100).contains(leverOpeningPercent) {
                throw ShotHistoryError.invalidSampleData("leverOpeningPercent out of range")
            }
            let hasBev = point.beverageHundredthsGram != nil
            guard hasBev == (point.beverageSource != nil),
                  hasBev == (point.beverageSegmentId != nil) else {
                throw ShotHistoryError.invalidSampleData("incomplete beverage metadata")
            }
            if let bev = point.beverageHundredthsGram,
               let seg = point.beverageSegmentId {
                guard bev >= 0, seg >= 0, point.weightHundredthsGram != nil else {
                    throw ShotHistoryError.invalidSampleData("invalid beverage point")
                }
            }
        }
        if points.count >= 2 {
            for idx in 1..<points.count where points[idx - 1].elapsedMs >= points[idx].elapsedMs {
                throw ShotHistoryError.invalidSampleData("elapsedMs must be strictly increasing")
            }
        }
        let compensations = Set(points.map(\.brewCompensationTenthsC))
        guard compensations.count <= 1 else {
            throw ShotHistoryError.invalidSampleData("brewCompensationTenthsC must be uniform")
        }
        let compensation = compensations.first ?? nil
        if let compensation, !(Self.minCompensationTenthsC...Self.maxCompensationTenthsC).contains(compensation) {
            throw ShotHistoryError.invalidSampleData("brewCompensationTenthsC out of range")
        }

        let withLever = points.contains { $0.leverOpeningPercent != nil }
        let withStatus = withLever || points.contains { $0.statusBits != nil }
        let header: String
        if withLever {
            header = Self.headerV5
        } else if withStatus {
            header = Self.headerV4
        } else {
            header = Self.headerV3
        }
        var lines: [String] = [header]
        lines.reserveCapacity(points.count + 1)
        for p in points {
            var cols: [String] = [
                String(p.elapsedMs),
                String(p.pressureTenthsBar),
                String(p.machineFlowTenthsMlPerSecond),
                String(p.waterTenthsMl),
                String(p.temperatureHundredthsC),
                p.weightHundredthsGram.map(String.init) ?? "",
                p.scaleFlowHundredths.map(String.init) ?? "",
                p.brewing.map { $0 ? "true" : "false" } ?? "",
            ]
            if withStatus {
                cols.append(p.statusBits.map(String.init) ?? "")
            }
            if withLever {
                cols.append(p.leverOpeningPercent.map(String.init) ?? "")
            }
            lines.append(cols.joined(separator: "\t"))
        }
        let rawData = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard rawData.count <= Self.maxSampleFileBytes else {
            throw ShotHistoryError.invalidSampleData("sample TSV exceeds \(Self.maxSampleFileBytes) bytes")
        }
        let digest = Self.sha256Hex(rawData)

        // Invalidate existing owned sidecars before replacing raw TSV so a crash cannot resurrect stale bindings.
        let bevURL = try beverageURL(for: id)
        let canWriteBev = !FileManager.default.fileExists(atPath: bevURL.path) || isOwnedBeverageFile(bevURL)
        if FileManager.default.fileExists(atPath: bevURL.path) && canWriteBev {
            guard sampleHooks.removeDurable(bevURL) else {
                throw ShotHistoryError.persistenceFailed("failed to remove \(bevURL.lastPathComponent)")
            }
        }
        let compURL = try compensationURL(for: id)
        let canWriteComp = !FileManager.default.fileExists(atPath: compURL.path) || isOwnedCompensationFile(compURL)
        if FileManager.default.fileExists(atPath: compURL.path) && canWriteComp {
            guard sampleHooks.removeDurable(compURL) else {
                throw ShotHistoryError.persistenceFailed("failed to remove \(compURL.lastPathComponent)")
            }
        }
        let markersURL = try stageMarkersURL(for: id)
        let canWriteMarkers = !FileManager.default.fileExists(atPath: markersURL.path) || isOwnedStageMarkersFile(markersURL)
        if FileManager.default.fileExists(atPath: markersURL.path) && canWriteMarkers {
            guard sampleHooks.removeDurable(markersURL) else {
                throw ShotHistoryError.persistenceFailed("failed to remove \(markersURL.lastPathComponent)")
            }
        }

        guard sampleHooks.writeAtomicDurable(rawData, targetURL) else {
            throw ShotHistoryError.persistenceFailed("failed to persist \(targetURL.lastPathComponent)")
        }

        if canWriteBev && points.contains(where: { $0.beverageHundredthsGram != nil }) {
            var bevLines = [Self.beverageHeader, Self.beverageSource, "# raw-sha256=\(digest)"]
            for p in points {
                bevLines.append([
                    String(p.elapsedMs),
                    p.beverageHundredthsGram.map(String.init) ?? "",
                    p.beverageSource?.rawValue ?? "",
                    p.beverageSegmentId.map(String.init) ?? "",
                ].joined(separator: "\t"))
            }
            let bevData = Data((bevLines.joined(separator: "\n") + "\n").utf8)
            guard sampleHooks.writeAtomicDurable(bevData, bevURL) else {
                throw ShotHistoryError.persistenceFailed("failed to persist \(bevURL.lastPathComponent)")
            }
        }

        if canWriteComp, let compensation {
            let compText = [
                Self.compensationHeader,
                Self.compensationSource,
                "# raw-sha256=\(digest)",
                "\(Self.compensationPrefix)\(compensation)",
            ].joined(separator: "\n") + "\n"
            guard sampleHooks.writeAtomicDurable(Data(compText.utf8), compURL) else {
                throw ShotHistoryError.persistenceFailed("failed to persist \(compURL.lastPathComponent)")
            }
        }

        if canWriteMarkers, let stageMarkers, !stageMarkers.isEmpty {
            let markersData = try Self.encodeStageMarkersSidecar(stageMarkers, rawSha256: digest)
            guard sampleHooks.writeAtomicDurable(markersData, markersURL) else {
                throw ShotHistoryError.persistenceFailed("failed to persist \(markersURL.lastPathComponent)")
            }
        }
    }

    /// Writes `stage-markers-<id>.tsv` bound to the SHA-256 of the already-persisted `samples-<id>.tsv`.
    /// Passing an empty array removes any existing owned stage-markers sidecar.
    public func saveStageMarkers(id: String, markers: [ShotStageMarker]) throws {
        let rawURL = try sampleURL(for: id)
        let markersURL = try stageMarkersURL(for: id)
        let canWriteMarkers = !FileManager.default.fileExists(atPath: markersURL.path) || isOwnedStageMarkersFile(markersURL)

        if markers.isEmpty {
            if FileManager.default.fileExists(atPath: markersURL.path) && canWriteMarkers {
                guard sampleHooks.removeDurable(markersURL) else {
                    throw ShotHistoryError.persistenceFailed("failed to remove \(markersURL.lastPathComponent)")
                }
            }
            return
        }

        try Self.validateStageMarkers(markers)
        guard let rawData = try DurableFileStore.readData(at: rawURL),
              rawData.count <= Self.maxSampleFileBytes else {
            throw ShotHistoryError.invalidSampleData("main sample TSV required before saving stage markers")
        }
        guard canWriteMarkers else {
            return
        }
        let digest = Self.sha256Hex(rawData)
        let encoded = try Self.encodeStageMarkersSidecar(markers, rawSha256: digest)
        guard sampleHooks.writeAtomicDurable(encoded, markersURL) else {
            throw ShotHistoryError.persistenceFailed("failed to persist \(markersURL.lastPathComponent)")
        }
    }

    /// Loads `stage-markers-<id>.tsv` only when its header, format, size (`<= 512 KiB`), line count
    /// (`4...43`), and `raw-sha256` match the persisted `samples-<id>.tsv`. Returns `[]` otherwise.
    public func loadStageMarkers(id: String) -> [ShotStageMarker] {
        guard let rawURL = try? sampleURL(for: id),
              let markersURL = try? stageMarkersURL(for: id),
              let rawData = try? DurableFileStore.readData(at: rawURL),
              rawData.count <= Self.maxSampleFileBytes,
              let markersData = try? DurableFileStore.readData(at: markersURL),
              markersData.count <= Self.maxSampleFileBytes else {
            return []
        }
        let digest = Self.sha256Hex(rawData)
        return Self.parseStageMarkersSidecar(markersData, expectedRawSha256: digest) ?? []
    }

    /// Validates a serialized `stage-markers-<id>.tsv` payload against header, source, size,
    /// line-count (`4...43`), field bounds, and optional `raw-sha256` binding.
    public static func isValidStageMarkersSidecar(
        _ data: Data,
        expectedRawSha256: String? = nil
    ) -> Bool {
        parseStageMarkersSidecar(data, expectedRawSha256: expectedRawSha256) != nil
    }

    public static func cleanStageMarkerSummary(_ raw: String) -> String {
        let flat = raw
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.utf16.count > maxStageMarkerSummaryChars else { return flat }
        var out = ""
        var used = 0
        for scalar in flat.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxStageMarkerSummaryChars { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }

    public func loadSamples(id: String) throws -> [ShotPoint] {
        let sourceURL = try sampleURL(for: id)
        guard let rawData = try DurableFileStore.readData(at: sourceURL) else {
            return []
        }
        guard rawData.count <= Self.maxSampleFileBytes else {
            throw ShotHistoryError.invalidSampleData("sample TSV exceeds max size")
        }
        let lines = Self.splitLines(String(decoding: rawData, as: UTF8.self))
        let fieldCount: Int
        switch lines.first {
        case Self.headerV1: fieldCount = 6
        case Self.headerV2: fieldCount = 7
        case Self.headerV3: fieldCount = 8
        case Self.headerV4: fieldCount = 9
        case Self.headerV5: fieldCount = 10
        default: throw ShotHistoryError.invalidSampleData("invalid sample header")
        }
        guard lines.count <= Self.maxPoints + 1 else {
            throw ShotHistoryError.invalidSampleData("too many sample rows")
        }

        var points: [ShotPoint] = []
        points.reserveCapacity(max(0, lines.count - 1))
        for line in lines.dropFirst() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == fieldCount else {
                throw ShotHistoryError.invalidSampleData("invalid sample column count")
            }
            guard let elapsed = Int64(fields[0]),
                  let pressure = Int(fields[1]),
                  let flow = Int(fields[2]),
                  let water = Int(fields[3]),
                  let temp = Int(fields[4]) else {
                throw ShotHistoryError.invalidSampleData("invalid numeric sample field")
            }
            let weight = try Self.parseOptionalInt(fields[5], name: "weight")
            let scaleFlow = fieldCount >= 7 ? try Self.parseOptionalInt(fields[6], name: "scaleFlow") : nil
            let brewing: Bool?
            if fieldCount >= 8 {
                switch fields[7] {
                case "": brewing = nil
                case "true": brewing = true
                case "false": brewing = false
                default: throw ShotHistoryError.invalidSampleData("invalid brewing field")
                }
            } else {
                brewing = nil
            }
            let statusBits: Int?
            if fieldCount >= 9 && !fields[8].isEmpty {
                guard let parsed = Int(fields[8]), (0...255).contains(parsed) else {
                    throw ShotHistoryError.invalidSampleData("invalid statusBits")
                }
                statusBits = parsed
            } else {
                statusBits = nil
            }
            let leverOpeningPercent: Int?
            if fieldCount >= 10 && !fields[9].isEmpty {
                guard let parsed = Int(fields[9]), (0...100).contains(parsed) else {
                    throw ShotHistoryError.invalidSampleData("invalid leverOpeningPercent")
                }
                leverOpeningPercent = parsed
            } else {
                leverOpeningPercent = nil
            }
            points.append(ShotPoint(
                elapsedMs: elapsed,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: flow,
                waterTenthsMl: water,
                temperatureHundredthsC: temp,
                weightHundredthsGram: weight,
                scaleFlowHundredths: scaleFlow,
                brewing: brewing,
                statusBits: statusBits,
                leverOpeningPercent: leverOpeningPercent
            ))
        }
        for point in points where point.elapsedMs < 0 {
            throw ShotHistoryError.invalidSampleData("negative elapsedMs")
        }
        if points.count >= 2 {
            for idx in 1..<points.count where points[idx - 1].elapsedMs >= points[idx].elapsedMs {
                throw ShotHistoryError.invalidSampleData("non-monotonic elapsedMs")
            }
        }

        let digest = Self.sha256Hex(rawData)
        let withBev = applyBeverageSidecar(id: id, expectedDigest: digest, to: points)
        return applyCompensationSidecar(id: id, expectedDigest: digest, to: withBev)
    }

    public func deleteSamples(id: String) throws {
        guard let raw = try? sampleURL(for: id) else { return }
        _ = DurableFileStore.removeDurable(at: raw)
        if let bev = try? beverageURL(for: id), isOwnedBeverageFile(bev) {
            _ = DurableFileStore.removeDurable(at: bev)
        }
        if let comp = try? compensationURL(for: id), isOwnedCompensationFile(comp) {
            _ = DurableFileStore.removeDurable(at: comp)
        }
        if let markers = try? stageMarkersURL(for: id), isOwnedStageMarkersFile(markers) {
            _ = DurableFileStore.removeDurable(at: markers)
        }
    }

    public func pruneSamples() {
        let retained = retainedSampleIds()
        let cutoffMs = nowMs() - Self.retentionWindowMs
        guard let urls = try? FileManager.default.contentsOfDirectory(at: samplesDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        for url in urls {
            let name = url.lastPathComponent
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                .map { Int64($0.timeIntervalSince1970 * 1_000) } ?? 0
            if Self.matches(Self.rawSampleFileRegex, value: name) {
                let id = String(name.dropFirst("samples-".count).dropLast(".tsv".count))
                if !retained.contains(id) && mtime > 0 && mtime <= cutoffMs {
                    try? deleteSamples(id: id)
                }
            } else if Self.matches(Self.beverageFileRegex, value: name) {
                let id = String(name.dropFirst("beverage-samples-".count).dropLast(".tsv".count))
                let rawExists = (try? FileManager.default.fileExists(atPath: sampleURL(for: id).path)) ?? true
                if !retained.contains(id) && !rawExists && mtime > 0 && mtime <= cutoffMs && isOwnedBeverageFile(url) {
                    _ = DurableFileStore.removeDurable(at: url)
                }
            } else if Self.matches(Self.compensationFileRegex, value: name) {
                let id = String(name.dropFirst("compensation-samples-".count).dropLast(".tsv".count))
                let rawExists = (try? FileManager.default.fileExists(atPath: sampleURL(for: id).path)) ?? true
                if !retained.contains(id) && !rawExists && mtime > 0 && mtime <= cutoffMs && isOwnedCompensationFile(url) {
                    _ = DurableFileStore.removeDurable(at: url)
                }
            } else if Self.matches(Self.stageMarkersFileRegex, value: name) {
                let id = String(name.dropFirst("stage-markers-".count).dropLast(".tsv".count))
                let rawExists = (try? FileManager.default.fileExists(atPath: sampleURL(for: id).path)) ?? true
                if !retained.contains(id) && !rawExists && mtime > 0 && mtime <= cutoffMs && isOwnedStageMarkersFile(url) {
                    _ = DurableFileStore.removeDurable(at: url)
                }
            }
        }
    }

    // MARK: - Sidecar Helpers

    private func applyBeverageSidecar(id: String, expectedDigest: String, to points: [ShotPoint]) -> [ShotPoint] {
        guard let url = try? beverageURL(for: id),
              let data = try? DurableFileStore.readData(at: url),
              data.count <= Self.maxSampleFileBytes else {
            return points
        }
        let lines = Self.splitLines(String(decoding: data, as: UTF8.self))
        guard lines.count == points.count + 3,
              lines.count <= Self.maxPoints + 3,
              lines[0] == Self.beverageHeader,
              lines[1] == Self.beverageSource,
              lines[2] == "# raw-sha256=\(expectedDigest)" else {
            return points
        }
        var updated: [ShotPoint] = []
        updated.reserveCapacity(points.count)
        for (index, line) in lines.dropFirst(3).enumerated() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4, Int64(fields[0]) == points[index].elapsedMs else {
                return points
            }
            let value = fields[1].isEmpty ? nil : Int(fields[1])
            if !fields[1].isEmpty && value == nil { return points }
            let source = fields[2].isEmpty ? nil : BeverageWeightSource(rawValue: fields[2])
            if !fields[2].isEmpty && source == nil { return points }
            let segment = fields[3].isEmpty ? nil : Int(fields[3])
            if !fields[3].isEmpty && segment == nil { return points }
            guard (value == nil) == (source == nil),
                  (value == nil) == (segment == nil) else {
                return points
            }
            if let value, let segment {
                guard value >= 0, segment >= 0, points[index].weightHundredthsGram != nil else {
                    return points
                }
            }
            let p = points[index]
            updated.append(ShotPoint(
                elapsedMs: p.elapsedMs,
                pressureTenthsBar: p.pressureTenthsBar,
                machineFlowTenthsMlPerSecond: p.machineFlowTenthsMlPerSecond,
                waterTenthsMl: p.waterTenthsMl,
                temperatureHundredthsC: p.temperatureHundredthsC,
                weightHundredthsGram: p.weightHundredthsGram,
                scaleFlowHundredths: p.scaleFlowHundredths,
                brewing: p.brewing,
                statusBits: p.statusBits,
                beverageHundredthsGram: value,
                beverageSource: source,
                beverageSegmentId: segment,
                brewCompensationTenthsC: p.brewCompensationTenthsC,
                leverOpeningPercent: p.leverOpeningPercent
            ))
        }
        return updated
    }

    private func applyCompensationSidecar(id: String, expectedDigest: String, to points: [ShotPoint]) -> [ShotPoint] {
        guard !points.isEmpty,
              let url = try? compensationURL(for: id),
              let data = try? DurableFileStore.readData(at: url),
              data.count <= Self.maxSampleFileBytes else {
            return points
        }
        let lines = Self.splitLines(String(decoding: data, as: UTF8.self))
        guard lines.count == 4,
              lines[0] == Self.compensationHeader,
              lines[1] == Self.compensationSource,
              lines[2] == "# raw-sha256=\(expectedDigest)",
              lines[3].hasPrefix(Self.compensationPrefix),
              let value = Int(lines[3].dropFirst(Self.compensationPrefix.count)),
              (Self.minCompensationTenthsC...Self.maxCompensationTenthsC).contains(value) else {
            return points
        }
        return points.map { p in
            ShotPoint(
                elapsedMs: p.elapsedMs,
                pressureTenthsBar: p.pressureTenthsBar,
                machineFlowTenthsMlPerSecond: p.machineFlowTenthsMlPerSecond,
                waterTenthsMl: p.waterTenthsMl,
                temperatureHundredthsC: p.temperatureHundredthsC,
                weightHundredthsGram: p.weightHundredthsGram,
                scaleFlowHundredths: p.scaleFlowHundredths,
                brewing: p.brewing,
                statusBits: p.statusBits,
                beverageHundredthsGram: p.beverageHundredthsGram,
                beverageSource: p.beverageSource,
                beverageSegmentId: p.beverageSegmentId,
                brewCompensationTenthsC: value,
                leverOpeningPercent: p.leverOpeningPercent
            )
        }
    }

    private func isOwnedBeverageFile(_ url: URL) -> Bool {
        guard let data = try? DurableFileStore.readData(at: url), data.count <= Self.maxSampleFileBytes else {
            return false
        }
        let lines = Self.splitLines(String(decoding: data, as: UTF8.self))
        return lines.count >= 2 && lines[0] == Self.beverageHeader && lines[1] == Self.beverageSource
    }

    private func isOwnedCompensationFile(_ url: URL) -> Bool {
        guard let data = try? DurableFileStore.readData(at: url), data.count <= Self.maxSampleFileBytes else {
            return false
        }
        let lines = Self.splitLines(String(decoding: data, as: UTF8.self))
        return lines.count >= 2 && lines[0] == Self.compensationHeader && lines[1] == Self.compensationSource
    }

    private func isOwnedStageMarkersFile(_ url: URL) -> Bool {
        guard let data = try? DurableFileStore.readData(at: url), data.count <= Self.maxSampleFileBytes else {
            return false
        }
        let lines = Self.splitLines(String(decoding: data, as: UTF8.self))
        return lines.count >= 2 && lines[0] == Self.stageMarkersHeader && lines[1] == Self.stageMarkersSource
    }

    private static func validateStageMarkers(_ markers: [ShotStageMarker]) throws {
        guard (1...maxStageMarkers).contains(markers.count) else {
            throw ShotHistoryError.invalidSampleData("stage marker count must be in 1...\(maxStageMarkers)")
        }
        for marker in markers {
            guard (1...AdvancedCurveProfile.maxStages).contains(marker.stageNumber) else {
                throw ShotHistoryError.invalidSampleData("stageNumber \(marker.stageNumber) outside 1...\(AdvancedCurveProfile.maxStages)")
            }
            guard marker.elapsedMs >= 0 else {
                throw ShotHistoryError.invalidSampleData("negative stage marker elapsedMs")
            }
        }
    }

    private static func encodeStageMarkersSidecar(_ markers: [ShotStageMarker], rawSha256: String) throws -> Data {
        try validateStageMarkers(markers)
        var lines: [String] = [
            stageMarkersHeader,
            stageMarkersSource,
            "# raw-sha256=\(rawSha256.lowercased())",
        ]
        lines.reserveCapacity(markers.count + 3)
        for marker in markers {
            let clean = cleanStageMarkerSummary(marker.summary)
            lines.append("\(marker.stageNumber)\t\(marker.elapsedMs)\t\(clean)")
        }
        guard (minStageMarkerLines...maxStageMarkerLines).contains(lines.count) else {
            throw ShotHistoryError.invalidSampleData("stage markers line count out of range")
        }
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard data.count <= maxSampleFileBytes else {
            throw ShotHistoryError.invalidSampleData("stage markers TSV exceeds \(maxSampleFileBytes) bytes")
        }
        return data
    }

    private static func parseStageMarkersSidecar(
        _ data: Data,
        expectedRawSha256: String?
    ) -> [ShotStageMarker]? {
        guard data.count <= maxSampleFileBytes,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let lines = splitLines(text)
        guard (minStageMarkerLines...maxStageMarkerLines).contains(lines.count),
              lines[0] == stageMarkersHeader,
              lines[1] == stageMarkersSource,
              lines[2].hasPrefix("# raw-sha256=") else {
            return nil
        }
        let recordedHash = String(lines[2].dropFirst("# raw-sha256=".count))
        guard matches(sha256LowerHexRegex, value: recordedHash) else {
            return nil
        }
        if let expectedRawSha256, recordedHash != expectedRawSha256.lowercased() {
            return nil
        }
        var markers: [ShotStageMarker] = []
        markers.reserveCapacity(lines.count - 3)
        for line in lines.dropFirst(3) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3,
                  let stageNumber = Int(fields[0]),
                  (1...AdvancedCurveProfile.maxStages).contains(stageNumber),
                  let elapsedMs = Int64(fields[1]),
                  elapsedMs >= 0,
                  fields[2].utf16.count <= maxStageMarkerSummaryChars else {
                return nil
            }
            markers.append(ShotStageMarker(
                stageNumber: stageNumber,
                elapsedMs: elapsedMs,
                summary: fields[2]
            ))
        }
        return markers
    }

    private func sampleURL(for id: String) throws -> URL {
        guard Self.matches(Self.shotIdRegex, value: id) else { throw ShotHistoryError.invalidShotId(id) }
        return samplesDirectory.appendingPathComponent("samples-\(id).tsv")
    }

    private func beverageURL(for id: String) throws -> URL {
        guard Self.matches(Self.shotIdRegex, value: id) else { throw ShotHistoryError.invalidShotId(id) }
        return samplesDirectory.appendingPathComponent("beverage-samples-\(id).tsv")
    }

    private func compensationURL(for id: String) throws -> URL {
        guard Self.matches(Self.shotIdRegex, value: id) else { throw ShotHistoryError.invalidShotId(id) }
        return samplesDirectory.appendingPathComponent("compensation-samples-\(id).tsv")
    }

    private func stageMarkersURL(for id: String) throws -> URL {
        guard Self.matches(Self.shotIdRegex, value: id) else { throw ShotHistoryError.invalidShotId(id) }
        return samplesDirectory.appendingPathComponent("stage-markers-\(id).tsv")
    }

    // MARK: - Persistence & Codec

    @discardableResult
    private static func trimEntries(_ entries: inout [ShotHistoryEntry], nowMs: Int64) -> Bool {
        let before = entries.count
        let cutoff = nowMs - retentionWindowMs
        entries.removeAll { $0.startedAtMs < cutoff }
        if entries.count > maxEntries {
            let oldestIds = Set(entries.sorted { $0.startedAtMs < $1.startedAtMs }.prefix(entries.count - maxEntries).map(\.id))
            entries.removeAll { oldestIds.contains($0.id) }
        }
        return entries.count != before
    }

    private static func mergeTiming(
        existing: [TimingIdentity: TimingRow],
        from entries: [ShotHistoryEntry]
    ) -> [TimingIdentity: TimingRow] {
        var next = existing
        for entry in entries {
            guard let interrupted = entry.machineTimingInterrupted else { continue }
            let key = TimingIdentity(id: entry.id, curveId: entry.curveId, startedAtMs: entry.startedAtMs)
            if next[key]?.interrupted == true { continue }
            next[key] = TimingRow(
                interrupted: interrupted,
                seconds: interrupted ? entry.observedMachineElapsedSeconds : nil
            )
        }
        return next
    }

    private static func persist(
        entries: [ShotHistoryEntry],
        timing: [TimingIdentity: TimingRow],
        previousTiming: [TimingIdentity: TimingRow],
        historyURL: URL,
        timingURL: URL
    ) throws {
        if timing != previousTiming {
            let timingEncoded = Data(encodeTimingSidecar(timing).utf8)
            guard DurableFileStore.writeAtomicDurable(data: timingEncoded, to: timingURL) else {
                throw ShotHistoryError.persistenceFailed("failed to write timing sidecar")
            }
        }
        let body = entries.map(encodeEntry).joined(separator: "\n")
        let encoded = Data((entries.isEmpty ? "" : body + "\n").utf8)
        guard DurableFileStore.writeAtomicDurable(data: encoded, to: historyURL) else {
            throw ShotHistoryError.persistenceFailed("failed to write shot history")
        }
    }

    private static func encodeEntry(_ value: ShotHistoryEntry) -> String {
        let endedText = value.endedAtMs.map(String.init) ?? ""
        let elapsedText = value.elapsedMs.map(String.init) ?? ""
        let weightText = value.weightHundredthsGram.map(String.init) ?? ""
        let slotText = value.slot.map(String.init) ?? ""
        let machineElapsed = value.machineTimingInterrupted == true ? nil : value.observedMachineElapsedSeconds
        let machineElapsedText = machineElapsed.map(String.init) ?? ""
        let coverageText = value.observedSampleCoverageMs.map(String.init) ?? ""
        let fields: [String] = [
            base64UrlEncode(value.id),
            base64UrlEncode(value.curveId),
            String(value.startedAtMs),
            endedText,
            elapsedText,
            value.status.rawValue,
            base64UrlEncode(value.reason ?? ""),
            weightText,
            slotText,
            value.observedRunning ? "true" : "false",
            machineElapsedText,
            String(value.timingEvidenceVersion),
            coverageText,
        ]
        return fields.joined(separator: "\t")
    }

    private static func decodeEntries(_ text: String) -> (entries: [ShotHistoryEntry], hadUnrecognizedRows: Bool) {
        var entries: [ShotHistoryEntry] = []
        var unrecognized = false
        for line in splitLines(text) {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let entry = decodeRow(line) else {
                unrecognized = true
                continue
            }
            entries.append(entry)
        }
        return (entries, unrecognized)
    }

    private static func decodeRow(_ line: String) -> ShotHistoryEntry? {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard (8...14).contains(fields.count),
              let id = base64UrlDecode(fields[0]), !id.isEmpty,
              let curveId = base64UrlDecode(fields[1]), !curveId.isEmpty,
              let startedAtMs = Int64(fields[2]), startedAtMs >= 0,
              let status = ShotStatus(rawValue: fields[5]),
              let reasonRaw = base64UrlDecode(fields[6]) else {
            return nil
        }
        let endedAtMs = fields[3].isEmpty ? nil : Int64(fields[3])
        if !fields[3].isEmpty && endedAtMs == nil { return nil }
        let elapsedMs = fields[4].isEmpty ? nil : Int64(fields[4])
        if !fields[4].isEmpty && elapsedMs == nil { return nil }
        let weight = fields[7].isEmpty ? nil : Int(fields[7])
        if !fields[7].isEmpty && weight == nil { return nil }
        let slot = (fields.count > 8 && !fields[8].isEmpty) ? Int(fields[8]) : nil
        if fields.count > 8 && !fields[8].isEmpty && slot == nil { return nil }
        let observedRunning: Bool
        if fields.count > 9 {
            switch fields[9] {
            case "true": observedRunning = true
            case "false": observedRunning = false
            default: return nil
            }
        } else {
            observedRunning = false
        }
        let machineSeconds = (fields.count > 10 && !fields[10].isEmpty) ? Int(fields[10]) : nil
        if let machineSeconds, !(0...65_535).contains(machineSeconds) { return nil }
        let evidenceVersion = (fields.count > 11 && !fields[11].isEmpty) ? Int(fields[11]) : 0
        guard let evidenceVersion, (0...1).contains(evidenceVersion) else { return nil }
        let sampleCoverage = (fields.count > 12 && !fields[12].isEmpty) ? Int64(fields[12]) : nil
        if let sampleCoverage, sampleCoverage <= 0 { return nil }
        let interrupted: Bool?
        if fields.count > 13 && !fields[13].isEmpty {
            switch fields[13] {
            case "true": interrupted = true
            case "false": interrupted = false
            default: return nil
            }
        } else {
            interrupted = nil
        }
        if let slot {
            let validSlot: Bool
            if curveId == manualCurveId { validSlot = slot == 6 }
            else if curveId == leverAutoCurveId { validSlot = slot == rightLeverSlot }
            else if AdvancedCurveProfile.isPresetId(curveId) { validSlot = slot == 7 }
            else { validSlot = (1...5).contains(slot) || slot == 7 || slot == rightLeverSlot }
            guard validSlot else { return nil }
        }
        return ShotHistoryEntry(
            id: id,
            curveId: curveId,
            startedAtMs: startedAtMs,
            endedAtMs: endedAtMs,
            elapsedMs: elapsedMs,
            status: status,
            reason: reasonRaw.isEmpty ? nil : reasonRaw,
            weightHundredthsGram: weight,
            slot: slot,
            observedRunning: observedRunning,
            observedMachineElapsedSeconds: machineSeconds,
            timingEvidenceVersion: evidenceVersion,
            observedSampleCoverageMs: sampleCoverage,
            machineTimingInterrupted: interrupted
        )
    }

    private static func encodeTimingSidecar(_ rows: [TimingIdentity: TimingRow]) -> String {
        let sorted = rows.sorted {
            if $0.key.startedAtMs != $1.key.startedAtMs { return $0.key.startedAtMs < $1.key.startedAtMs }
            if $0.key.id != $1.key.id { return $0.key.id < $1.key.id }
            return $0.key.curveId < $1.key.curveId
        }
        let body = sorted.map { identity, evidence in
            [
                base64UrlEncode(identity.id),
                base64UrlEncode(identity.curveId),
                String(identity.startedAtMs),
                evidence.interrupted ? "true" : "false",
                evidence.seconds.map(String.init) ?? "",
            ].joined(separator: "\t")
        }.joined(separator: "\n")
        return "1\t\(base64UrlSha256(body))\n\(body)"
    }

    private static func decodeTimingSidecar(_ raw: String) throws -> [TimingIdentity: TimingRow] {
        guard let newline = raw.firstIndex(of: "\n") else {
            throw ShotHistoryError.unreadableTimingEvidence
        }
        let header = String(raw[..<newline])
        let body = String(raw[raw.index(after: newline)...])
        guard header == "1\t\(base64UrlSha256(body))" else {
            throw ShotHistoryError.unreadableTimingEvidence
        }
        var result: [TimingIdentity: TimingRow] = [:]
        if !body.isEmpty {
            for line in splitLines(body) {
                let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard cols.count == 5,
                      let id = base64UrlDecode(cols[0]), !id.isEmpty,
                      let curveId = base64UrlDecode(cols[1]), !curveId.isEmpty,
                      let startedAtMs = Int64(cols[2]), startedAtMs >= 0 else {
                    throw ShotHistoryError.unreadableTimingEvidence
                }
                let interrupted: Bool
                switch cols[3] {
                case "true": interrupted = true
                case "false": interrupted = false
                default: throw ShotHistoryError.unreadableTimingEvidence
                }
                let seconds = cols[4].isEmpty ? nil : Int(cols[4])
                if !cols[4].isEmpty && seconds == nil { throw ShotHistoryError.unreadableTimingEvidence }
                if let seconds, !(interrupted && (0...65_535).contains(seconds)) {
                    throw ShotHistoryError.unreadableTimingEvidence
                }
                let key = TimingIdentity(id: id, curveId: curveId, startedAtMs: startedAtMs)
                guard result[key] == nil else { throw ShotHistoryError.unreadableTimingEvidence }
                result[key] = TimingRow(interrupted: interrupted, seconds: seconds)
            }
        }
        return result
    }

    private static func parseOptionalInt(_ text: String, name: String) throws -> Int? {
        if text.isEmpty { return nil }
        guard let value = Int(text) else {
            throw ShotHistoryError.invalidSampleData("invalid \(name)")
        }
        return value
    }

    private static func isCanonicalDraftId(_ value: String) -> Bool {
        guard value.hasPrefix("draft-") else { return false }
        let suffix = String(value.dropFirst("draft-".count))
        guard suffix.count == 36, let parsed = UUID(uuidString: suffix) else { return false }
        return parsed.uuidString.lowercased() == suffix
    }

    private static func matches(_ regex: NSRegularExpression, value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }

    private static func splitLines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func base64UrlSha256(_ body: String) -> String {
        let digest = Data(SHA256.hash(data: Data(body.utf8)))
        return digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64UrlEncode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64UrlDecode(_ text: String) -> String? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Pure visibility, lever-badge, and safe empty-history cleanup rules shared across `HoyiData` and `HoyiApp`.
public enum ShotHistoryCleanupPolicy {
    /// Physical lever shots correspond to left-lever manual (`slot == 6` or recorded lever-opening samples)
    /// and right-lever auto (`slot == 9`). App curves/sequences on `slot == 7` without lever data are excluded.
    public static func isLeverShot(slot: Int?, hasLeverOpening: Bool) -> Bool {
        hasLeverOpening || slot == 6 || slot == ShotHistoryStore.rightLeverSlot
    }

    /// Filters local history entries for list presentation:
    /// - Always hides `.notStarted` entries (matching upstream `HistoryBrowserFilter.visibleLocalRows`).
    /// - When `hideEmptySamples` is true, also hides inactive, settled entries present in `emptySampleIds`.
    public static func visibleEntries(
        _ entries: [ShotHistoryEntry],
        emptySampleIds: Set<String>,
        activeShotId: String?,
        hideEmptySamples: Bool
    ) -> [ShotHistoryEntry] {
        entries.filter { entry in
            if entry.status == .notStarted {
                return false
            }
            if hideEmptySamples,
               entry.id != activeShotId,
               !entry.status.isUnsettled,
               emptySampleIds.contains(entry.id) {
                return false
            }
            return true
        }
    }

    /// Returns shot IDs with an active (un-reverted) bean deduction in `BeanInventoryStore`
    /// plus any non-reverted shot ID still attached to `BeanPreparationDose`.
    public static func activeBeanDeductedShotIds(
        from events: [InventoryEvent],
        preparationDose: BeanPreparationDose? = nil
    ) -> Set<String> {
        let consumePrefix = BeanLedgerReasonFormatter.shotDosePrefix
        let revertPrefix = "shot-revert:"
        var consumed = Set<String>()
        var reverted = Set<String>()
        for event in events {
            if event.kind == .consume, event.deltaMg < 0, event.eventId.hasPrefix(consumePrefix) {
                let shotId = String(event.eventId.dropFirst(consumePrefix.count))
                if !shotId.isEmpty {
                    consumed.insert(shotId)
                }
            } else if event.eventId.hasPrefix(revertPrefix) {
                let shotId = String(event.eventId.dropFirst(revertPrefix.count))
                if !shotId.isEmpty {
                    reverted.insert(shotId)
                }
            }
        }
        var active = consumed.subtracting(reverted)
        if let dose = preparationDose,
           let shotId = dose.shotId,
           !shotId.isEmpty,
           !reverted.contains(shotId) {
            active.insert(shotId)
        }
        return active
    }

    /// Returns `true` when `notes` contains any tasting notes, rating, grind, or bean/dose association.
    public static func hasProtectedJournalNotes(_ notes: BrewJournalNotes?) -> Bool {
        guard let notes else { return false }
        return notes != BrewJournalNotes()
    }

    /// Returns shot IDs strictly eligible for one-tap empty-record cleanup:
    /// skips `activeShotId`, unsettled shots, shots with non-empty `BrewJournalNotes`,
    /// and shots with an active un-reverted bean deduction.
    public static func cleanableEmptyShotIds(
        entries: [ShotHistoryEntry],
        emptySampleIds: Set<String>,
        activeShotId: String?,
        journalNotesByShotId: [String: BrewJournalNotes],
        inventoryEvents: [InventoryEvent],
        preparationDose: BeanPreparationDose? = nil
    ) -> [String] {
        let activeDeducted = activeBeanDeductedShotIds(
            from: inventoryEvents,
            preparationDose: preparationDose
        )
        return entries.compactMap { entry in
            guard entry.id != activeShotId,
                  !entry.status.isUnsettled,
                  !hasProtectedJournalNotes(journalNotesByShotId[entry.id]),
                  !activeDeducted.contains(entry.id) else {
                return nil
            }
            if entry.status == .notStarted || emptySampleIds.contains(entry.id) {
                return entry.id
            }
            return nil
        }
    }
}
