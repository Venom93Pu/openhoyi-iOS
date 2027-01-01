import Foundation
import HoyiProtocol

// MARK: - Deterministic Pure-Function Merge Results

public struct MergedLWWResult<Record: Equatable & Sendable>: Equatable, Sendable {
    public let records: [String: Record]
    public let tombstones: [String: SyncTombstone]

    public init(records: [String: Record], tombstones: [String: SyncTombstone]) {
        self.records = records
        self.tombstones = tombstones
    }
}

public struct MergedShotsResult: Equatable, Sendable {
    public let shards: [String: SyncedShotShardDocument]
    public let tombstones: [String: SyncTombstone]
    public let deletedShotIds: Set<String>

    public init(
        shards: [String: SyncedShotShardDocument],
        tombstones: [String: SyncTombstone],
        deletedShotIds: Set<String>
    ) {
        self.shards = shards
        self.tombstones = tombstones
        self.deletedShotIds = deletedShotIds
    }
}

public struct MergedBeanInventoryResult: Equatable, Sendable {
    /// Complete deduplicated raw events across all devices (preserving exact original `eventId`s).
    public let deduplicatedRawEvents: [SyncedBeanEventRecord]
    /// Ordered events ready to replay into `BeanInventoryStore` with strict `>= 0g` balance floor.
    public let replayableEvents: [SyncedBeanEventRecord]
    /// Final non-negative balance per batch (`>= 0 mg`).
    public let finalBalancesMg: [String: Int64]
    /// Event IDs whose deduction exceeded remaining stock and were clamped or absorbed at `0g`.
    public let clampedEventIds: Set<String>

    public init(
        deduplicatedRawEvents: [SyncedBeanEventRecord],
        replayableEvents: [SyncedBeanEventRecord],
        finalBalancesMg: [String: Int64],
        clampedEventIds: Set<String>
    ) {
        self.deduplicatedRawEvents = deduplicatedRawEvents
        self.replayableEvents = replayableEvents
        self.finalBalancesMg = finalBalancesMg
        self.clampedEventIds = clampedEventIds
    }
}

public struct MergedPreferencesResult: Equatable, Sendable {
    public let groups: [String: SyncedPreferenceGroupRecord]
    public let winningWallpaperRef: SyncedWallpaperRef?

    public init(
        groups: [String: SyncedPreferenceGroupRecord],
        winningWallpaperRef: SyncedWallpaperRef?
    ) {
        self.groups = groups
        self.winningWallpaperRef = winningWallpaperRef
    }
}

// MARK: - Pure Deterministic Merge Engine

/// Pure, order-independent, deterministic multi-device merge functions for iCloud Drive folder sync.
///
/// Guarantees:
/// - Commutative & associative tie-breaking (`updatedAtMs`, then `deviceId`, then content SHA-256).
/// - Strict deletion propagation via `SyncTombstone`.
/// - Bean inventory ledger deduplication by `eventId` with `>= 0g` floor so concurrent multi-device
///   extractions never drop deductions or fail with negative balances.
/// - Hard firewall excluding secret/device-local preference groups and honoring `syncAppearanceAndWallpaper`.
public enum CloudDriveSyncMerge {
    // MARK: - Tombstones

    public static func mergeTombstones(_ lists: [[SyncTombstone]]) -> [String: SyncTombstone] {
        var winners: [String: SyncTombstone] = [:]
        for list in lists {
            for candidate in list where !candidate.id.isEmpty {
                if let current = winners[candidate.id] {
                    if shouldPreferTombstone(candidate, over: current) {
                        winners[candidate.id] = candidate
                    }
                } else {
                    winners[candidate.id] = candidate
                }
            }
        }
        return winners
    }

    private static func shouldPreferTombstone(_ lhs: SyncTombstone, over rhs: SyncTombstone) -> Bool {
        if lhs.deletedAtMs != rhs.deletedAtMs {
            return lhs.deletedAtMs > rhs.deletedAtMs
        }
        return lhs.deletedByDeviceId.utf16.lexicographicallyPrecedes(rhs.deletedByDeviceId.utf16) == false
            && lhs.deletedByDeviceId != rhs.deletedByDeviceId
    }

    // MARK: - Generic LWW + Tombstone Merge

    public static func mergeLWW<Record: Equatable & Sendable>(
        records: [Record],
        tombstones: [SyncTombstone],
        id: (Record) -> String,
        updatedAtMs: (Record) -> Int64,
        updatedByDeviceId: (Record) -> String,
        contentFingerprint: (Record) -> String
    ) -> MergedLWWResult<Record> {
        let mergedTombstones = mergeTombstones([tombstones])
        var winningRecords: [String: (record: Record, fingerprint: String)] = [:]

        for candidate in records {
            let key = id(candidate)
            guard !key.isEmpty else { continue }
            let fp = contentFingerprint(candidate)
            if let existing = winningRecords[key] {
                if shouldPreferRecord(
                    lhsTs: updatedAtMs(candidate),
                    lhsDevice: updatedByDeviceId(candidate),
                    lhsFingerprint: fp,
                    rhsTs: updatedAtMs(existing.record),
                    rhsDevice: updatedByDeviceId(existing.record),
                    rhsFingerprint: existing.fingerprint
                ) {
                    winningRecords[key] = (candidate, fp)
                }
            } else {
                winningRecords[key] = (candidate, fp)
            }
        }

        var alive: [String: Record] = [:]
        var retainedTombstones: [String: SyncTombstone] = mergedTombstones
        for (key, entry) in winningRecords {
            if let tomb = mergedTombstones[key], tomb.deletedAtMs >= updatedAtMs(entry.record) {
                continue
            }
            alive[key] = entry.record
            // Retain tombstone only if it still beats or equals nothing; if resurrected at a strictly
            // newer timestamp we drop the obsolete tombstone from active winning output.
            if let tomb = retainedTombstones[key], updatedAtMs(entry.record) > tomb.deletedAtMs {
                retainedTombstones.removeValue(forKey: key)
            }
        }
        return MergedLWWResult(records: alive, tombstones: retainedTombstones)
    }

    private static func shouldPreferRecord(
        lhsTs: Int64,
        lhsDevice: String,
        lhsFingerprint: String,
        rhsTs: Int64,
        rhsDevice: String,
        rhsFingerprint: String
    ) -> Bool {
        if lhsTs != rhsTs {
            return lhsTs > rhsTs
        }
        if lhsDevice != rhsDevice {
            return rhsDevice.utf16.lexicographicallyPrecedes(lhsDevice.utf16)
        }
        return rhsFingerprint.utf16.lexicographicallyPrecedes(lhsFingerprint.utf16)
    }

    // MARK: - Curves & Sequences

    public static func mergeCurves(_ documents: [SyncedCurvesDeviceDocument]) -> MergedLWWResult<SyncedCurveRecord> {
        let validRecords = documents.flatMap(\.records).filter { record in
            guard let decoded = try? CustomCurveDocument.decode(record.documentJSON),
                  decoded.id == record.id,
                  !decoded.isBuiltInPreset,
                  decoded.id.hasPrefix("draft-"),
                  (try? decoded.validate()) != nil else {
                return false
            }
            return true
        }
        let allTombstones = documents.flatMap(\.tombstones)
        return mergeLWW(
            records: validRecords,
            tombstones: allTombstones,
            id: \.id,
            updatedAtMs: \.updatedAtMs,
            updatedByDeviceId: \.updatedByDeviceId,
            contentFingerprint: { CloudDriveSyncSpec.canonicalJSONSha256Hex($0.documentJSON) }
        )
    }

    public static func mergeSequences(_ documents: [SyncedSequencesDeviceDocument]) -> MergedLWWResult<SyncedSequenceRecord> {
        let validRecords = documents.flatMap(\.records).filter { record in
            guard let decoded = try? CurveSequenceDocument.decode(record.documentJSON),
                  decoded.id == record.id,
                  decoded.isUserEditable,
                  (try? decoded.validate()) != nil else {
                return false
            }
            return true
        }
        let allTombstones = documents.flatMap(\.tombstones)
        return mergeLWW(
            records: validRecords,
            tombstones: allTombstones,
            id: \.id,
            updatedAtMs: \.updatedAtMs,
            updatedByDeviceId: \.updatedByDeviceId,
            contentFingerprint: { CloudDriveSyncSpec.canonicalJSONSha256Hex($0.documentJSON) }
        )
    }

    // MARK: - Shots Immutable Shard Union + Tombstones

    public static func mergeShots(
        shards: [SyncedShotShardDocument],
        shotTombstones: [SyncTombstone]
    ) -> MergedShotsResult {
        let mergedTombstones = mergeTombstones([shotTombstones])
        var byId: [String: SyncedShotShardDocument] = [:]

        for shard in shards {
            let shot = shard.shot
            guard ShotHistoryStore.isValidShotId(shot.id),
                  shot.status != .notStarted,
                  !shot.status.isUnsettled else {
                continue
            }
            if let existing = byId[shot.id] {
                if shouldPreferShotShard(shard, over: existing) {
                    byId[shot.id] = shard
                }
            } else {
                byId[shot.id] = shard
            }
        }

        var alive: [String: SyncedShotShardDocument] = [:]
        var deletedIds = Set<String>()
        for (shotId, shard) in byId {
            let birthMs = max(0, shard.shot.startedAtMs)
            if let tomb = mergedTombstones[shotId], tomb.deletedAtMs >= birthMs {
                deletedIds.insert(shotId)
                continue
            }
            alive[shotId] = shard
        }
        for (shotId, _) in mergedTombstones where alive[shotId] == nil {
            deletedIds.insert(shotId)
        }
        return MergedShotsResult(
            shards: alive,
            tombstones: mergedTombstones,
            deletedShotIds: deletedIds
        )
    }

    private static func shouldPreferShotShard(_ lhs: SyncedShotShardDocument, over rhs: SyncedShotShardDocument) -> Bool {
        if lhs.shot.status == .ended && rhs.shot.status != .ended { return true }
        if rhs.shot.status == .ended && lhs.shot.status != .ended { return false }
        if lhs.hasSamples != rhs.hasSamples { return lhs.hasSamples }
        if lhs.writtenAtMs != rhs.writtenAtMs { return lhs.writtenAtMs > rhs.writtenAtMs }
        return rhs.writtenByDeviceId.utf16.lexicographicallyPrecedes(lhs.writtenByDeviceId.utf16)
    }

    // MARK: - Brew Journal

    public static func mergeJournal(_ documents: [SyncedJournalDeviceDocument]) -> MergedLWWResult<SyncedJournalRecord> {
        let allTombstones = mergeTombstones(documents.map(\.tombstones) + documents.map(\.shotTombstones))
        var grouped: [String: [SyncedJournalRecord]] = [:]
        for doc in documents {
            for record in doc.records where ShotHistoryStore.isValidShotId(record.shotId) {
                grouped[record.shotId, default: []].append(record)
            }
        }

        var alive: [String: SyncedJournalRecord] = [:]
        var retainedTombstones = allTombstones

        for (shotId, candidates) in grouped {
            guard let merged = mergeJournalCandidates(candidates) else { continue }
            let effectiveUpdatedMs = max(merged.updatedAtMs, merged.notes.notesUpdatedAtMs ?? 0)
            if let tomb = allTombstones[shotId], tomb.deletedAtMs >= effectiveUpdatedMs {
                continue
            }
            alive[shotId] = merged
            if let tomb = retainedTombstones[shotId], effectiveUpdatedMs > tomb.deletedAtMs {
                retainedTombstones.removeValue(forKey: shotId)
            }
        }
        return MergedLWWResult(records: alive, tombstones: retainedTombstones)
    }

    private static func mergeJournalCandidates(_ candidates: [SyncedJournalRecord]) -> SyncedJournalRecord? {
        guard !candidates.isEmpty else { return nil }
        let sorted = candidates.sorted { lhs, rhs in
            let lTs = max(lhs.updatedAtMs, lhs.notes.notesUpdatedAtMs ?? 0)
            let rTs = max(rhs.updatedAtMs, rhs.notes.notesUpdatedAtMs ?? 0)
            if lTs != rTs { return lTs > rTs }
            if lhs.updatedByDeviceId != rhs.updatedByDeviceId {
                return rhs.updatedByDeviceId.utf16.lexicographicallyPrecedes(lhs.updatedByDeviceId.utf16)
            }
            return rhs.notes.taste.utf16.lexicographicallyPrecedes(lhs.notes.taste.utf16)
        }
        let newest = sorted[0]
        var mergedObs = newest.observation
        for other in sorted.dropFirst() {
            let otherObs = other.observation
            guard otherObs.curveId == mergedObs.curveId && otherObs.startedAtMs == mergedObs.startedAtMs else {
                continue
            }
            if !mergedObs.status.isTerminal && otherObs.status.isTerminal {
                let savedSlot = mergedObs.slot
                mergedObs = otherObs
                mergedObs.slot = mergedObs.slot ?? savedSlot
            }
            mergedObs.endedAtMs = mergedObs.endedAtMs ?? otherObs.endedAtMs
            mergedObs.elapsedMs = mergedObs.elapsedMs ?? otherObs.elapsedMs
            mergedObs.reason = mergedObs.reason ?? otherObs.reason
            mergedObs.weightHundredthsGram = mergedObs.weightHundredthsGram ?? otherObs.weightHundredthsGram
            mergedObs.observedMachineElapsedSeconds = mergedObs.observedMachineElapsedSeconds ?? otherObs.observedMachineElapsedSeconds
            mergedObs.timingEvidenceVersion = max(mergedObs.timingEvidenceVersion, otherObs.timingEvidenceVersion)
            mergedObs.observedSampleCoverageMs = mergedObs.observedSampleCoverageMs ?? otherObs.observedSampleCoverageMs
            mergedObs.slot = mergedObs.slot ?? otherObs.slot
            if mergedObs.machineTimingInterrupted == true || otherObs.machineTimingInterrupted == true {
                mergedObs.machineTimingInterrupted = true
            } else {
                mergedObs.machineTimingInterrupted = mergedObs.machineTimingInterrupted ?? otherObs.machineTimingInterrupted
            }
        }
        return SyncedJournalRecord(
            shotId: newest.shotId,
            observation: mergedObs,
            notes: newest.notes,
            updatedAtMs: max(newest.updatedAtMs, newest.notes.notesUpdatedAtMs ?? 0),
            updatedByDeviceId: newest.updatedByDeviceId
        )
    }

    // MARK: - Automatic Shot Reviews

    public static func mergeShotReviews(
        _ documents: [SyncedShotReviewsDeviceDocument],
        shotTombstones: [SyncTombstone] = []
    ) -> MergedLWWResult<SyncedShotReviewRecord> {
        let allTombstones = mergeTombstones(documents.map(\.tombstones) + [shotTombstones])
        var winning: [String: SyncedShotReviewRecord] = [:]

        for doc in documents {
            for candidate in doc.records where ShotHistoryStore.isValidShotId(candidate.shotId) {
                if candidate.status == .ready {
                    guard let text = candidate.text,
                          (1...ShotReviewAttemptsStore.maxResponseChars).contains(text.utf16.count) else {
                        continue
                    }
                }
                if let existing = winning[candidate.shotId] {
                    if shouldPreferReview(candidate, over: existing) {
                        winning[candidate.shotId] = candidate
                    }
                } else {
                    winning[candidate.shotId] = candidate
                }
            }
        }

        var alive: [String: SyncedShotReviewRecord] = [:]
        var retainedTombstones = allTombstones
        for (shotId, record) in winning {
            if let tomb = allTombstones[shotId], tomb.deletedAtMs >= record.updatedAtMs {
                continue
            }
            alive[shotId] = record
            if let tomb = retainedTombstones[shotId], record.updatedAtMs > tomb.deletedAtMs {
                retainedTombstones.removeValue(forKey: shotId)
            }
        }
        return MergedLWWResult(records: alive, tombstones: retainedTombstones)
    }

    private static func shouldPreferReview(_ lhs: SyncedShotReviewRecord, over rhs: SyncedShotReviewRecord) -> Bool {
        let lRank = reviewStatusRank(lhs.status)
        let rRank = reviewStatusRank(rhs.status)
        if lRank != rRank {
            return lRank > rRank
        }
        if lhs.updatedAtMs != rhs.updatedAtMs {
            return lhs.updatedAtMs > rhs.updatedAtMs
        }
        return rhs.updatedByDeviceId.utf16.lexicographicallyPrecedes(lhs.updatedByDeviceId.utf16)
    }

    private static func reviewStatusRank(_ status: ShotReviewStatus) -> Int {
        switch status {
        case .ready: return 3
        case .failed: return 2
        case .unknown: return 1
        case .pending: return 0
        }
    }

    // MARK: - Persistent AI Analysis Reports (`devices/<deviceId>/ai_reports.json`)

    /// Deterministically merges standalone AI analysis reports across devices by `report.id` + `updatedAtMs`
    /// with soft-delete tombstone propagation and defense-in-depth scrubbing.
    public static func mergeAiReports(
        _ documents: [SyncedAiReportsDeviceDocument]
    ) -> MergedLWWResult<SyncedAiReportRecord> {
        let validRecords: [SyncedAiReportRecord] = documents.flatMap(\.records).compactMap { rec in
            guard let sanitized = try? AiAnalysisReportStore.sanitize(rec.report) else {
                return nil
            }
            return SyncedAiReportRecord(
                report: sanitized,
                updatedByDeviceId: rec.updatedByDeviceId
            )
        }
        let allTombstones = documents.flatMap(\.tombstones).filter {
            AiAnalysisReportStore.isValidReportId($0.id)
        }

        let merged = mergeLWW(
            records: validRecords,
            tombstones: allTombstones,
            id: \.id,
            updatedAtMs: \.updatedAtMs,
            updatedByDeviceId: \.updatedByDeviceId,
            contentFingerprint: { rec in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let payload = (try? encoder.encode(rec.report)) ?? Data(rec.id.utf8)
                return CloudDriveSyncSpec.sha256Hex(payload)
            }
        )

        guard merged.records.count > AiAnalysisReportStore.maxReports else {
            return merged
        }
        let keptIds = Set(
            AiAnalysisReportStore.enforceReportCap(merged.records.values.map(\.report)).map(\.id)
        )
        let boundedRecords = merged.records.filter { keptIds.contains($0.key) }
        return MergedLWWResult(records: boundedRecords, tombstones: merged.tombstones)
    }

    // MARK: - Bean Inventory Ledger Deduplication + `>= 0g` Floor

    /// Deduplicates bean ledger events across all devices by `eventId`, replays `.add` batches first,
    /// then deterministically orders `.adjust`/`.consume` operations and enforces a `>= 0g` floor so
    /// concurrent multi-device shots never lose a deduction or fail with negative inventory.
    public static func mergeBeanInventory(
        _ eventLists: [[SyncedBeanEventRecord]]
    ) -> MergedBeanInventoryResult {
        var uniqueById: [String: SyncedBeanEventRecord] = [:]
        for list in eventLists {
            for ev in list where !ev.eventId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let existing = uniqueById[ev.eventId] {
                    if shouldPreferDuplicateBeanEvent(ev, over: existing) {
                        uniqueById[ev.eventId] = ev
                    }
                } else {
                    uniqueById[ev.eventId] = ev
                }
            }
        }

        let allUnique = uniqueById.values.sorted(by: canonicalBeanEventOrder)

        var addEventsByBatchId: [String: SyncedBeanEventRecord] = [:]
        var canonicalBeanNameByBeanId: [String: String] = [:]
        var orderedAddBatchIds: [String] = []

        for ev in allUnique where ev.kind == .add {
            guard let rawBatch = ev.batch,
                  rawBatch.id == ev.batchId,
                  rawBatch.initialMg > 0,
                  ev.deltaMg == rawBatch.initialMg,
                  !rawBatch.beanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !rawBatch.beanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            guard addEventsByBatchId[ev.batchId] == nil else {
                continue
            }
            let normalizedBeanName: String
            if let knownName = canonicalBeanNameByBeanId[rawBatch.beanId] {
                normalizedBeanName = knownName
            } else {
                canonicalBeanNameByBeanId[rawBatch.beanId] = rawBatch.beanName
                normalizedBeanName = rawBatch.beanName
            }
            let normalizedBatch = SyncedBeanBatchPayload(
                id: rawBatch.id,
                beanId: rawBatch.beanId,
                beanName: normalizedBeanName,
                initialMg: rawBatch.initialMg,
                purchasedOnEpochDay: rawBatch.purchasedOnEpochDay,
                roastedOnEpochDay: rawBatch.roastedOnEpochDay,
                openedOnEpochDay: rawBatch.openedOnEpochDay
            )
            addEventsByBatchId[ev.batchId] = SyncedBeanEventRecord(
                eventId: ev.eventId,
                batchId: ev.batchId,
                kind: .add,
                deltaMg: normalizedBatch.initialMg,
                reason: nil,
                occurredAtEpochMs: ev.occurredAtEpochMs,
                batch: normalizedBatch,
                recordedByDeviceId: ev.recordedByDeviceId
            )
            orderedAddBatchIds.append(ev.batchId)
        }

        var balances: [String: Int64] = [:]
        var replayable: [SyncedBeanEventRecord] = []
        replayable.reserveCapacity(allUnique.count)

        for batchId in orderedAddBatchIds {
            guard let addEv = addEventsByBatchId[batchId] else { continue }
            balances[batchId] = addEv.deltaMg
            replayable.append(addEv)
        }

        // Non-ADD events sorted deterministically: timestamp ascending, positive adjustments before
        // deductions at identical timestamps, then eventId ascending.
        let mutations = allUnique.filter { $0.kind != .add }.sorted { lhs, rhs in
            let lTs = lhs.occurredAtEpochMs ?? 0
            let rTs = rhs.occurredAtEpochMs ?? 0
            if lTs != rTs { return lTs < rTs }
            let lPositive = lhs.deltaMg > 0 ? 0 : 1
            let rPositive = rhs.deltaMg > 0 ? 0 : 1
            if lPositive != rPositive { return lPositive < rPositive }
            return lhs.eventId.utf16.lexicographicallyPrecedes(rhs.eventId.utf16)
        }

        var clampedEventIds = Set<String>()
        for ev in mutations {
            guard let current = balances[ev.batchId] else { continue }
            switch ev.kind {
            case .add:
                continue
            case .consume:
                guard ev.deltaMg < 0, ev.deltaMg != Int64.min else { continue }
                let (candidate, overflow) = current.addingReportingOverflow(ev.deltaMg)
                if !overflow && candidate >= 0 {
                    balances[ev.batchId] = candidate
                    replayable.append(ev)
                } else if current > 0 {
                    // Enforce `>= 0g` floor while retaining this eventId in the ledger.
                    balances[ev.batchId] = 0
                    clampedEventIds.insert(ev.eventId)
                    replayable.append(SyncedBeanEventRecord(
                        eventId: ev.eventId,
                        batchId: ev.batchId,
                        kind: .consume,
                        deltaMg: -current,
                        reason: nil,
                        occurredAtEpochMs: ev.occurredAtEpochMs,
                        batch: nil,
                        recordedByDeviceId: ev.recordedByDeviceId
                    ))
                } else {
                    // Balance is already 0g; BeanInventoryStore rejects 0-mg consume, so record as clamped.
                    clampedEventIds.insert(ev.eventId)
                }
            case .adjust:
                guard ev.deltaMg != 0,
                      let reason = ev.reason,
                      !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                let (candidate, overflow) = current.addingReportingOverflow(ev.deltaMg)
                if overflow {
                    continue
                }
                if candidate >= 0 {
                    balances[ev.batchId] = candidate
                    replayable.append(ev)
                } else if current > 0 {
                    balances[ev.batchId] = 0
                    clampedEventIds.insert(ev.eventId)
                    replayable.append(SyncedBeanEventRecord(
                        eventId: ev.eventId,
                        batchId: ev.batchId,
                        kind: .adjust,
                        deltaMg: -current,
                        reason: reason,
                        occurredAtEpochMs: ev.occurredAtEpochMs,
                        batch: nil,
                        recordedByDeviceId: ev.recordedByDeviceId
                    ))
                } else {
                    clampedEventIds.insert(ev.eventId)
                }
            }
        }

        return MergedBeanInventoryResult(
            deduplicatedRawEvents: allUnique,
            replayableEvents: replayable,
            finalBalancesMg: balances,
            clampedEventIds: clampedEventIds
        )
    }

    private static func shouldPreferDuplicateBeanEvent(_ lhs: SyncedBeanEventRecord, over rhs: SyncedBeanEventRecord) -> Bool {
        let lTs = lhs.occurredAtEpochMs ?? 0
        let rTs = rhs.occurredAtEpochMs ?? 0
        if lTs != rTs { return lTs < rTs }
        return lhs.recordedByDeviceId.utf16.lexicographicallyPrecedes(rhs.recordedByDeviceId.utf16)
    }

    private static func canonicalBeanEventOrder(_ lhs: SyncedBeanEventRecord, _ rhs: SyncedBeanEventRecord) -> Bool {
        let lTs = lhs.occurredAtEpochMs ?? 0
        let rTs = rhs.occurredAtEpochMs ?? 0
        if lTs != rTs { return lTs < rTs }
        return lhs.eventId.utf16.lexicographicallyPrecedes(rhs.eventId.utf16)
    }

    // MARK: - Bean & Batch Metadata Per-Field LWW Merge

    public static func mergeBeanMetadata(
        _ documents: [SyncedBeansDeviceDocument]
    ) -> [String: BeanMetadata] {
        var byBeanId: [String: [SyncedBeanMetadataRecord]] = [:]
        for doc in documents {
            for rec in doc.beanMetadata where !rec.beanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                byBeanId[rec.beanId, default: []].append(rec)
            }
        }

        var merged: [String: BeanMetadata] = [:]
        for (beanId, candidates) in byBeanId {
            let sorted = candidates.sorted {
                if $0.updatedAtMs != $1.updatedAtMs { return $0.updatedAtMs > $1.updatedAtMs }
                return $1.updatedByDeviceId.utf16.lexicographicallyPrecedes($0.updatedByDeviceId.utf16)
            }
            guard let newest = sorted.first else { continue }
            var out = newest.metadata.toDomain()

            func pickField<T>(_ key: String, value: (SyncedBeanMetadataPayload) -> T) -> (T, Int64?) {
                let anyExplicit = sorted.contains { $0.metadata.updatedAt[key] != nil }
                var bestRecord = newest
                var bestTs: Int64 = anyExplicit
                    ? (newest.metadata.updatedAt[key] ?? -1)
                    : newest.updatedAtMs
                for cand in sorted.dropFirst() {
                    let ts: Int64 = anyExplicit
                        ? (cand.metadata.updatedAt[key] ?? -1)
                        : cand.updatedAtMs
                    if ts > bestTs || (ts == bestTs && bestRecord.updatedByDeviceId.utf16.lexicographicallyPrecedes(cand.updatedByDeviceId.utf16)) {
                        bestTs = ts
                        bestRecord = cand
                    }
                }
                return (value(bestRecord.metadata), bestRecord.metadata.updatedAt[key])
            }

            var updatedAt = out.updatedAt
            func apply<T>(_ key: String, extract: (SyncedBeanMetadataPayload) -> T, assign: (inout BeanMetadata, T) -> Void) {
                let (val, ts) = pickField(key, value: extract)
                assign(&out, val)
                if let ts { updatedAt[key] = ts }
            }

            apply("flavorNotes", extract: \.flavorNotes) { $0.flavorNotes = $1 }
            apply("name", extract: \.displayName) { $0.displayName = $1 }
            apply("defaultCurveId", extract: \.defaultCurveId) { $0.defaultCurveId = $1 }
            apply("defaultDoseMg", extract: \.defaultDoseMg) { $0.defaultDoseMg = $1 }
            apply("lastGrind", extract: \.lastGrind) { $0.lastGrind = $1 }
            apply("roaster", extract: \.roaster) { $0.roaster = $1 }
            apply("country", extract: \.country) { $0.country = $1 }
            apply("region", extract: \.region) { $0.region = $1 }
            apply("farm", extract: \.farm) { $0.farm = $1 }
            apply("process", extract: \.process) { $0.process = $1 }
            apply("variety", extract: \.variety) { $0.variety = $1 }
            apply("altitude", extract: \.altitude) { $0.altitude = $1 }
            apply("roastLevel", extract: \.roastLevel) { $0.roastLevel = $1 }
            apply("agtron", extract: \.agtron) { $0.agtron = $1 }
            apply("restDays", extract: \.restDays) { $0.restDays = $1 }
            apply("peakDays", extract: \.peakDays) { $0.peakDays = $1 }
            apply("brewStyle", extract: \.brewStyle) { $0.brewStyle = $1 }
            apply("rating", extract: \.rating) { $0.rating = $1 }
            apply("brewNotes", extract: \.brewNotes) { $0.brewNotes = $1 }
            apply("pinned", extract: \.pinned) { $0.pinned = $1 }
            out.updatedAt = updatedAt

            if !out.isEmpty, let sanitized = try? BeanMetadataStore.sanitizeBeanMetadata(out) {
                merged[beanId] = sanitized
            }
        }
        return merged
    }

    public static func mergeBatchMetadata(
        _ documents: [SyncedBeansDeviceDocument]
    ) -> [String: BatchMetadata] {
        var byBatchId: [String: [SyncedBatchMetadataRecord]] = [:]
        for doc in documents {
            for rec in doc.batchMetadata where !rec.batchId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                byBatchId[rec.batchId, default: []].append(rec)
            }
        }

        var merged: [String: BatchMetadata] = [:]
        for (batchId, candidates) in byBatchId {
            let sorted = candidates.sorted {
                if $0.updatedAtMs != $1.updatedAtMs { return $0.updatedAtMs > $1.updatedAtMs }
                return $1.updatedByDeviceId.utf16.lexicographicallyPrecedes($0.updatedByDeviceId.utf16)
            }
            guard let newest = sorted.first else { continue }
            var out = newest.metadata.toDomain()

            func pickRecord(_ key: String) -> SyncedBatchMetadataRecord {
                let anyExplicit = sorted.contains { $0.metadata.updatedAt[key] != nil }
                var best = newest
                var bestTs: Int64 = anyExplicit
                    ? (newest.metadata.updatedAt[key] ?? -1)
                    : newest.updatedAtMs
                for cand in sorted.dropFirst() {
                    let ts: Int64 = anyExplicit
                        ? (cand.metadata.updatedAt[key] ?? -1)
                        : cand.updatedAtMs
                    if ts > bestTs || (ts == bestTs && best.updatedByDeviceId.utf16.lexicographicallyPrecedes(cand.updatedByDeviceId.utf16)) {
                        bestTs = ts
                        best = cand
                    }
                }
                return best
            }

            var updatedAt = out.updatedAt

            let openedWinner = pickRecord("openedOn")
            out.openedOn = openedWinner.metadata.openedOn
            out.openedOnCleared = openedWinner.metadata.openedOnCleared

            let roastWinner = pickRecord("roastDateIso")
            out.roastedOnOverride = roastWinner.metadata.roastedOnOverride
            out.roastedOnCleared = roastWinner.metadata.roastedOnCleared
            if let ts = roastWinner.metadata.updatedAt["roastDateIso"] { updatedAt["roastDateIso"] = ts }

            // Merge storageStatus + archived + deleted + freezeState tuple atomically
            // using the combined freezeState / storageStatus clock so freeze fields can never tear.
            let anyFreezeOrStatusClock = sorted.contains {
                $0.metadata.updatedAt[BeanMetadataStore.freezeStateClockKey] != nil
                    || $0.metadata.updatedAt["storageStatus"] != nil
            }
            func freezeOrStatusClock(_ rec: SyncedBatchMetadataRecord) -> Int64 {
                guard anyFreezeOrStatusClock else { return rec.updatedAtMs }
                let fTs = rec.metadata.updatedAt[BeanMetadataStore.freezeStateClockKey] ?? -1
                let sTs = rec.metadata.updatedAt["storageStatus"] ?? -1
                return max(fTs, sTs)
            }
            var statusWinner = newest
            var bestStatusTs = freezeOrStatusClock(newest)
            for cand in sorted.dropFirst() {
                let ts = freezeOrStatusClock(cand)
                if ts > bestStatusTs || (ts == bestStatusTs && statusWinner.updatedByDeviceId.utf16.lexicographicallyPrecedes(cand.updatedByDeviceId.utf16)) {
                    bestStatusTs = ts
                    statusWinner = cand
                }
            }
            out.storageStatus = statusWinner.metadata.storageStatus
            out.archived = statusWinner.metadata.archived
            out.deleted = statusWinner.metadata.deleted
            out.deletedAtMs = statusWinner.metadata.deleted ? statusWinner.metadata.deletedAtMs : nil
            out.frozenSinceISO = (statusWinner.metadata.storageStatus == BeanMetadataStore.statusFrozen)
                ? statusWinner.metadata.frozenSinceISO
                : nil
            out.accumulatedFrozenDays = max(0, statusWinner.metadata.accumulatedFrozenDays)
            if let ts = statusWinner.metadata.updatedAt["storageStatus"] {
                updatedAt["storageStatus"] = ts
            } else {
                updatedAt.removeValue(forKey: "storageStatus")
            }
            if let ts = statusWinner.metadata.updatedAt[BeanMetadataStore.freezeStateClockKey] {
                updatedAt[BeanMetadataStore.freezeStateClockKey] = ts
            } else {
                updatedAt.removeValue(forKey: BeanMetadataStore.freezeStateClockKey)
            }

            let priceWinner = pickRecord("priceCents")
            out.priceCents = priceWinner.metadata.priceCents
            out.currency = priceWinner.metadata.currency
            if let ts = priceWinner.metadata.updatedAt["priceCents"] { updatedAt["priceCents"] = ts }
            if let ts = priceWinner.metadata.updatedAt["currency"] { updatedAt["currency"] = ts }

            let lotWinner = pickRecord("lotCode")
            out.lotCode = lotWinner.metadata.lotCode
            if let ts = lotWinner.metadata.updatedAt["lotCode"] { updatedAt["lotCode"] = ts }

            let remarkWinner = pickRecord("remark")
            out.remark = remarkWinner.metadata.remark
            if let ts = remarkWinner.metadata.updatedAt["remark"] { updatedAt["remark"] = ts }

            let coverWinner = pickRecord("coverHash")
            out.coverHash = coverWinner.metadata.coverHash

            out.updatedAt = updatedAt

            if !out.isEmpty, let sanitized = try? BeanMetadataStore.sanitizeBatchMetadata(out) {
                merged[batchId] = sanitized
            }
        }
        return merged
    }

    // MARK: - Preferences (22 Groups + `syncAppearanceAndWallpaper` Filter)

    public static func mergePreferences(
        _ documents: [SyncedPrefsDeviceDocument],
        syncAppearanceAndWallpaper: Bool
    ) -> MergedPreferencesResult {
        let allowedRecords = documents.flatMap(\.groups).filter { record in
            CloudDriveSyncSpec.isAllowedPreferenceGroup(
                record.group,
                includeAppearanceAndWallpaper: syncAppearanceAndWallpaper
            )
        }

        let merged = mergeLWW(
            records: allowedRecords,
            tombstones: [],
            id: \.group,
            updatedAtMs: \.updatedAtMs,
            updatedByDeviceId: \.updatedByDeviceId,
            contentFingerprint: { record in
                let domain = record.toDomainEntries()
                let encoded = (try? PreferencesCodec.encode(domain)) ?? Data()
                return CloudDriveSyncSpec.sha256Hex(encoded)
            }
        )

        var winningWallpaperRef: SyncedWallpaperRef?
        if syncAppearanceAndWallpaper,
           let pageBgRecord = merged.records[PreferenceGroup.pageBackground.rawValue] {
            let domainEntries = pageBgRecord.toDomainEntries()
            if case .string(let pointer)? = domainEntries[AppBackupSpec.backgroundPointerKey],
               let activePhotoId = AppBackupSpec.extractActivePhotoId(fromPageBackgroundPointer: pointer) {
                let matchingRefs = documents.compactMap(\.wallpaperRef).filter { ref in
                    ref.photoId == activePhotoId
                        && AppBackupSpec.isValidWallpaperId(ref.photoId)
                        && CloudDriveSyncSpec.isValidSha256Hex(ref.sha256)
                }
                winningWallpaperRef = matchingRefs.sorted { lhs, rhs in
                    if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
                    return rhs.updatedByDeviceId.utf16.lexicographicallyPrecedes(lhs.updatedByDeviceId.utf16)
                }.first
            }
        }

        return MergedPreferencesResult(
            groups: merged.records,
            winningWallpaperRef: winningWallpaperRef
        )
    }
}
