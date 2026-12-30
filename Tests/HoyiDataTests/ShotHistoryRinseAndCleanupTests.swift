import Foundation
import Testing
@testable import HoyiData
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("M5d ShotHistory Rinse Alignment, NOT_STARTED, Lever Badge & Safe Cleanup")
struct ShotHistoryRinseAndCleanupTests {
    private final class LockedIdSequence: @unchecked Sendable {
        private let lock = NSLock()
        private let ids: [String]
        private var index = 0

        init(_ ids: [String]) {
            self.ids = ids
        }

        func next() -> String {
            lock.lock()
            defer { lock.unlock() }
            let value = ids[index]
            index += 1
            return value
        }
    }

    private func makeTempDir(prefix: String = "hoyi-m5d-history") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSandbox(base: URL, mode: AppRuntimeMode = .mock) throws -> StorageSandbox {
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    private func samplePoint(elapsedMs: Int64 = 100, leverOpeningPercent: Int? = nil) -> ShotPoint {
        ShotPoint(
            elapsedMs: elapsedMs,
            pressureTenthsBar: 85,
            machineFlowTenthsMlPerSecond: 20,
            waterTenthsMl: 10,
            temperatureHundredthsC: 9300,
            weightHundredthsGram: 120,
            scaleFlowHundredths: 150,
            brewing: true,
            statusBits: 0x40,
            leverOpeningPercent: leverOpeningPercent
        )
    }

    // MARK: - 1. Short Manual Rinse Filtering & Best-Effort Compaction

    @Test("shortManualRinseHiddenAndCompactedWhenCoverageProven")
    func shortManualRinseHiddenAndCompactedWhenCoverageProven() async throws {
        let base = try makeTempDir(prefix: "m5d-rinse-compact")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let idGen = LockedIdSequence(["rinse-5s", "rinse-11s", "manual-12s", "manual-0s", "manual-interrupted", "app-5s", "right-lever-5s"])
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { t0 + 100_000 },
            idGenerator: { idGen.next() }
        )

        // 1) Proven 5s manual rinse (coverage 5_000ms < 12_000ms): hidden AND compacted + sample cleaned.
        let rinse5 = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0, slot: 6)
        try await store.saveSamples(id: rinse5, points: [samplePoint(elapsedMs: 100, leverOpeningPercent: 50)])
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 5_000,
            timing: ShotTimingEvidence(shotId: rinse5, seconds: 5, sampleCoverageMs: 5_000, interrupted: false)
        )
        let rinse5URL = sandbox.samplesDirectory.appendingPathComponent("samples-\(rinse5).tsv")
        #expect(!FileManager.default.fileExists(atPath: rinse5URL.path))

        // 2) Boundary 11s manual rinse (coverage 11_999ms < 12_000ms): hidden AND compacted.
        let rinse11 = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0 + 10_000, slot: 6)
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 21_000,
            timing: ShotTimingEvidence(shotId: rinse11, seconds: 11, sampleCoverageMs: 11_999, interrupted: false)
        )

        // 3) Boundary 12s manual shot: real extraction, MUST stay visible and persisted.
        let manual12 = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0 + 30_000, slot: 6)
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 42_000,
            timing: ShotTimingEvidence(shotId: manual12, seconds: 12, sampleCoverageMs: 12_000, interrupted: false)
        )

        // 4) 0s frozen-timer manual shot: NOT classified as short rinse.
        let manual0 = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0 + 50_000, slot: 6)
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 55_000,
            timing: ShotTimingEvidence(shotId: manual0, seconds: 0, sampleCoverageMs: 5_000, interrupted: false)
        )

        // 5) Interrupted 5s manual shot: NOT classified as short rinse.
        let manualInterrupted = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0 + 60_000, slot: 6)
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 65_000,
            timing: ShotTimingEvidence(shotId: manualInterrupted, seconds: 5, sampleCoverageMs: 5_000, interrupted: true)
        )

        // 6) Short 5s App curve shot: NOT a manual rinse.
        let app5 = try await store.begin(curveId: "factory-v3-001", atMs: t0 + 70_000, slot: 7)
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 75_000,
            timing: ShotTimingEvidence(shotId: app5, seconds: 5, sampleCoverageMs: 5_000, interrupted: false)
        )

        // 7) Short 5s right-lever auto shot: NOT a left-lever manual rinse.
        let rightLever5 = try await store.begin(curveId: ShotHistoryStore.leverAutoCurveId, atMs: t0 + 80_000, slot: ShotHistoryStore.rightLeverSlot)
        try await store.transition(
            status: .ended,
            reason: "右拨杆自动萃取",
            atMs: t0 + 85_000,
            timing: ShotTimingEvidence(shotId: rightLever5, seconds: 5, sampleCoverageMs: 5_000, interrupted: false)
        )

        let visibleIds = Set(await store.entries().map(\.id))
        let allIds = Set(await store.allEntriesIncludingHiddenRinses().map(\.id))
        let retainedIds = await store.retainedSampleIds()

        #expect(visibleIds == [manual12, manual0, manualInterrupted, app5, rightLever5])
        #expect(allIds == visibleIds)
        #expect(retainedIds == visibleIds)
        #expect(!allIds.contains(rinse5))
        #expect(!allIds.contains(rinse11))

        // Reopen from disk and confirm compacted rinses remain gone while timing sidecar is intact.
        let reopened = try ShotHistoryStore(sandbox: sandbox, nowMs: { t0 + 120_000 })
        #expect(Set(await reopened.entries().map(\.id)) == visibleIds)
        #expect(Set(await reopened.allEntriesIncludingHiddenRinses().map(\.id)) == visibleIds)
    }

    @Test("ambiguousShortManualRinseHiddenButRetainsSamplesAndAllEntries")
    func ambiguousShortManualRinseHiddenButRetainsSamplesAndAllEntries() async throws {
        let base = try makeTempDir(prefix: "m5d-rinse-ambiguous")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let idGen = LockedIdSequence(["ambiguous-nil-cov", "ambiguous-long-cov", "real-shot"])
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { t0 + 100_000 },
            idGenerator: { idGen.next() }
        )

        // Short manual 4s without sampleCoverageMs -> hidden in entries(), NOT compacted, samples retained.
        let nilCov = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0, slot: 6)
        try await store.saveSamples(id: nilCov, points: [samplePoint(elapsedMs: 200)])
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 4_000,
            timing: ShotTimingEvidence(shotId: nilCov, seconds: 4, sampleCoverageMs: nil, interrupted: false)
        )

        // Short manual 4s with >=12_000ms sampleCoverageMs (late timer reset) -> hidden, NOT compacted.
        let longCov = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0 + 10_000, slot: 6)
        try await store.saveSamples(id: longCov, points: [samplePoint(elapsedMs: 300)])
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 25_000,
            timing: ShotTimingEvidence(shotId: longCov, seconds: 4, sampleCoverageMs: 15_000, interrupted: false)
        )

        // Normal real shot.
        let realShot = try await store.begin(curveId: "factory-v3-001", atMs: t0 + 30_000, slot: 7)
        try await store.saveSamples(id: realShot, points: [samplePoint(elapsedMs: 400)])
        try await store.transition(status: .ended, reason: "完成", atMs: t0 + 58_000)

        #expect(await store.entries().map(\.id) == [realShot])
        #expect(Set(await store.allEntriesIncludingHiddenRinses().map(\.id)) == [nilCov, longCov, realShot])
        #expect(await store.retainedSampleIds() == [nilCov, longCov, realShot])

        // Even with old mtimes, pruneSamples must NOT delete samples owned by hidden retained records.
        for id in [nilCov, longCov] {
            let url = sandbox.samplesDirectory.appendingPathComponent("samples-\(id).tsv")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        }
        await store.pruneSamples()
        #expect(try await store.loadSamples(id: nilCov).count == 1)
        #expect(try await store.loadSamples(id: longCov).count == 1)

        // Reopen preserves hidden filtering & retained records.
        let reopened = try ShotHistoryStore(sandbox: sandbox, nowMs: { t0 + 200_000 })
        #expect(await reopened.entries().map(\.id) == [realShot])
        #expect(Set(await reopened.allEntriesIncludingHiddenRinses().map(\.id)) == [nilCov, longCov, realShot])
    }

    @Test("unrecognizedRowsAndUnreadableTimingGuardCompactionAndBatchDelete")
    func unrecognizedRowsAndUnreadableTimingGuardCompactionAndBatchDelete() async throws {
        let base = try makeTempDir(prefix: "m5d-unrecognized-guard")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let historyFile = sandbox.historyDirectory.appendingPathComponent("entries_v1.tsv")
        let futureRow = "not_a_valid_row\tonly_two_cols\n"
        try Data(futureRow.utf8).write(to: historyFile)

        let idGen = LockedIdSequence(["shot-1", "shot-2"])
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { t0 + 50_000 },
            idGenerator: { idGen.next() }
        )

        // 1) Proven short manual rinse is hidden in entries(), but NOT compacted while unrecognizedRows == true.
        let rinseId = try await store.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0, slot: 6)
        try await store.saveSamples(id: rinseId, points: [samplePoint()])
        try await store.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 4_000,
            timing: ShotTimingEvidence(shotId: rinseId, seconds: 4, sampleCoverageMs: 4_000, interrupted: false)
        )
        #expect(await store.entries().isEmpty)
        #expect(await store.allEntriesIncludingHiddenRinses().map(\.id) == [rinseId])
        #expect(try await store.loadSamples(id: rinseId).count == 1)

        // 2) deleteBatch MUST reject unrecognizedRows without mutating records or samples.
        let keepId = try await store.begin(curveId: "factory-v3-001", atMs: t0 + 10_000, slot: 7)
        try await store.markNotStarted(id: keepId, reason: "gate rejected", atMs: t0 + 10_050)
        await #expect(throws: ShotHistoryError.unrecognizedHistoryRows) {
            _ = try await store.deleteBatch(ids: [keepId])
        }
        #expect(await store.entries().map(\.id) == [keepId])

        // 3) Corrupted timing sidecar: hideRinse is disabled and deleteBatch throws unreadableTimingEvidence.
        let corruptBase = try makeTempDir(prefix: "m5d-corrupt-timing")
        defer { try? FileManager.default.removeItem(at: corruptBase) }
        let corruptSandbox = try makeSandbox(base: corruptBase)
        let seedStore = try ShotHistoryStore(sandbox: corruptSandbox, nowMs: { t0 }, idGenerator: { "manual-short-legacy" })
        let legacyId = try await seedStore.begin(curveId: ShotHistoryStore.manualCurveId, atMs: t0, slot: 6)
        try await seedStore.transition(
            status: .ended,
            reason: "手动停止",
            atMs: t0 + 4_000,
            timing: ShotTimingEvidence(shotId: legacyId, seconds: 4, sampleCoverageMs: nil, interrupted: false)
        )
        let sidecarURL = corruptSandbox.historyDirectory.appendingPathComponent("machine_timing_evidence_v1.tsv")
        try Data("corrupted-sidecar\n".utf8).write(to: sidecarURL)

        let unreadableStore = try ShotHistoryStore(sandbox: corruptSandbox, nowMs: { t0 + 10_000 })
        #expect(await unreadableStore.entries().map(\.id) == [legacyId])
        await #expect(throws: ShotHistoryError.unreadableTimingEvidence) {
            _ = try await unreadableStore.deleteBatch(ids: [legacyId])
        }
    }

    // MARK: - 2. Zero-Packet Gate Rejection -> NOT_STARTED

    @Test("markNotStartedTransitionsActiveShotReleasesSlotAndStaysHiddenByDefault")
    func markNotStartedTransitionsActiveShotReleasesSlotAndStaysHiddenByDefault() async throws {
        let base = try makeTempDir(prefix: "m5d-not-started")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let idGen = LockedIdSequence(["gate-rejected-1", "dispatched-unknown-2"])
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { t0 + 10_000 },
            idGenerator: { idGen.next() }
        )

        let rejectedId = try await store.begin(curveId: "factory-v3-001", atMs: t0, slot: 7)

        // Wrong ID must be a safe no-op and keep activeId locked.
        try await store.markNotStarted(id: "other-id", reason: "ignored", atMs: t0 + 10)
        await #expect(throws: ShotHistoryError.activeShotExists) {
            _ = try await store.begin(curveId: "factory-v3-001", atMs: t0 + 20, slot: 7)
        }

        // Exact ID transitions to .notStarted and releases activeId.
        try await store.markNotStarted(id: rejectedId, reason: "Extraction start rejected by safety gate", atMs: t0 + 50)

        // Subsequent begin succeeds immediately; post-dispatch abandon still writes .unknown.
        let unknownId = try await store.begin(curveId: "factory-v3-001", atMs: t0 + 1_000, slot: 7)
        try await store.abandon(id: unknownId, reason: "BLE disconnected", atMs: t0 + 2_000)

        // Cold restart preserves .notStarted intact (never downgraded to .unknown).
        let reopened = try ShotHistoryStore(sandbox: sandbox, nowMs: { t0 + 20_000 })
        let allEntries = await reopened.entries()
        let rejectedEntry = try #require(allEntries.first(where: { $0.id == rejectedId }))
        let unknownEntry = try #require(allEntries.first(where: { $0.id == unknownId }))

        #expect(rejectedEntry.status == .notStarted)
        #expect(rejectedEntry.reason == "Extraction start rejected by safety gate")
        #expect(rejectedEntry.endedAtMs == t0 + 50)
        #expect(rejectedEntry.elapsedMs == 50)
        #expect(rejectedEntry.machineTimingInterrupted == nil)
        #expect(unknownEntry.status == .unknown)
        #expect(unknownEntry.machineTimingInterrupted == true)

        // Default visibility hides .notStarted while keeping post-dispatch .unknown visible.
        let emptyIds = await reopened.emptySampleShotIds()
        #expect(emptyIds == [rejectedId, unknownId])
        let defaultVisible = ShotHistoryCleanupPolicy.visibleEntries(
            allEntries,
            emptySampleIds: emptyIds,
            activeShotId: nil,
            hideEmptySamples: false
        )
        #expect(defaultVisible.map(\.id) == [unknownId])

        let hiddenEmptyVisible = ShotHistoryCleanupPolicy.visibleEntries(
            allEntries,
            emptySampleIds: emptyIds,
            activeShotId: nil,
            hideEmptySamples: true
        )
        #expect(hiddenEmptyVisible.isEmpty)
    }

    // MARK: - 3. Conservative Sample Availability & Empty-Sample Detection

    @Test("sampleAvailabilityAndEmptyIdsConservativelyPreserveCorruptOrUnreadableFiles")
    func sampleAvailabilityAndEmptyIdsConservativelyPreserveCorruptOrUnreadableFiles() async throws {
        let base = try makeTempDir(prefix: "m5d-sample-check")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let shotIds = [
            "missing-tsv",
            "header-only-tsv",
            "valid-points-tsv",
            "zero-byte-corrupt",
            "bad-header-corrupt",
            "non-utf8-corrupt",
            "oversized-corrupt",
            "dir-io-error",
        ]
        let idGen = LockedIdSequence(shotIds)
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { t0 + 100_000 },
            idGenerator: { idGen.next() }
        )

        for (offset, _) in shotIds.enumerated() {
            _ = try await store.begin(curveId: "factory-v3-001", atMs: t0 + Int64(offset * 1_000), slot: 7)
            try await store.transition(status: .ended, reason: "完成", atMs: t0 + Int64(offset * 1_000) + 500)
        }

        // 1) missing-tsv: no file on disk
        // 2) header-only-tsv: valid header with 0 points (also verifies loadSamples 0-point safety)
        try await store.saveSamples(id: "header-only-tsv", points: [])
        #expect(try await store.loadSamples(id: "header-only-tsv").isEmpty)
        // 3) valid-points-tsv: >= 1 valid point
        try await store.saveSamples(id: "valid-points-tsv", points: [samplePoint()])
        // 4) zero-byte-corrupt: empty 0-byte truncated file
        try Data().write(to: sandbox.samplesDirectory.appendingPathComponent("samples-zero-byte-corrupt.tsv"))
        // 5) bad-header-corrupt: unrecognized header
        try Data("# corrupt-header\n".utf8)
            .write(to: sandbox.samplesDirectory.appendingPathComponent("samples-bad-header-corrupt.tsv"))
        // 6) non-utf8-corrupt: invalid UTF-8 bytes
        try Data([0xFF, 0xFE, 0x80, 0x81])
            .write(to: sandbox.samplesDirectory.appendingPathComponent("samples-non-utf8-corrupt.tsv"))
        // 7) oversized-corrupt: exceeds maxSampleFileBytes
        let oversized = Data("# openhoyi-shot-points-v3\n".utf8)
            + Data(repeating: UInt8(ascii: "a"), count: ShotHistoryStore.maxSampleFileBytes + 16)
        try oversized.write(to: sandbox.samplesDirectory.appendingPathComponent("samples-oversized-corrupt.tsv"))
        // 8) dir-io-error: directory at TSV path triggers read EISDIR error
        try FileManager.default.createDirectory(
            at: sandbox.samplesDirectory.appendingPathComponent("samples-dir-io-error.tsv"),
            withIntermediateDirectories: true
        )

        let emptyIds = await store.emptySampleShotIds()
        #expect(emptyIds == ["missing-tsv", "header-only-tsv"])

        let availability = await store.sampleAvailability(for: shotIds + ["../invalid"])
        #expect(availability["missing-tsv"] == false)
        #expect(availability["header-only-tsv"] == false)
        #expect(availability["valid-points-tsv"] == true)
        #expect(availability["zero-byte-corrupt"] == true)
        #expect(availability["bad-header-corrupt"] == true)
        #expect(availability["non-utf8-corrupt"] == true)
        #expect(availability["oversized-corrupt"] == true)
        #expect(availability["dir-io-error"] == true)
        #expect(availability["../invalid"] == true)
    }

    // MARK: - 4. Atomic Batch Deletion (`deleteBatch`)

    @Test("deleteBatchAtomicallyRemovesEligibleIdsSkipsActiveAndCleansSamples")
    func deleteBatchAtomicallyRemovesEligibleIdsSkipsActiveAndCleansSamples() async throws {
        let base = try makeTempDir(prefix: "m5d-delete-batch")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let idGen = LockedIdSequence(["keep-real", "del-unknown-1", "del-unknown-2", "del-not-started", "active-starting"])
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { t0 + 100_000 },
            idGenerator: { idGen.next() }
        )

        let keepReal = try await store.begin(curveId: "factory-v3-001", atMs: t0, slot: 7)
        try await store.saveSamples(id: keepReal, points: [samplePoint()])
        try await store.transition(status: .ended, reason: "完成", atMs: t0 + 25_000)

        let delUnknown1 = try await store.begin(curveId: "factory-v3-001", atMs: t0 + 30_000, slot: 7)
        try await store.saveSamples(id: delUnknown1, points: []) // header-only TSV to verify cleanup
        try await store.abandon(id: delUnknown1, reason: "gate rejected", atMs: t0 + 30_100)

        let delUnknown2 = try await store.begin(curveId: "factory-v3-002", atMs: t0 + 40_000, slot: 7)
        try await store.abandon(id: delUnknown2, reason: "timeout", atMs: t0 + 40_100)

        let delNotStarted = try await store.begin(curveId: "factory-v3-003", atMs: t0 + 50_000, slot: 7)
        try await store.markNotStarted(id: delNotStarted, reason: "asleep", atMs: t0 + 50_100)

        // Leave one shot active!
        let activeId = try await store.begin(curveId: "factory-v3-004", atMs: t0 + 60_000, slot: 7)

        let deleted = try await store.deleteBatch(ids: [delUnknown1, delUnknown2, delNotStarted, activeId, "nonexistent"])
        #expect(Set(deleted) == [delUnknown1, delUnknown2, delNotStarted])
        #expect(deleted.count == 3)

        // Active shot was skipped and remains active; real shot + its sample file remain intact.
        let remainingIds = Set(await store.entries().map(\.id))
        #expect(remainingIds == [keepReal, activeId])
        #expect(try await store.loadSamples(id: keepReal).count == 1)
        #expect(!FileManager.default.fileExists(atPath: sandbox.samplesDirectory.appendingPathComponent("samples-\(delUnknown1).tsv").path))

        // Finish the active shot to verify activeId was never corrupted by deleteBatch.
        try await store.transition(status: .ended, reason: "完成", atMs: t0 + 85_000)

        let reopened = try ShotHistoryStore(sandbox: sandbox, nowMs: { t0 + 120_000 })
        #expect(Set(await reopened.entries().map(\.id)) == [keepReal, activeId])
    }

    // MARK: - 5. Cleanup Safety Policy (Active / Notes / Unreverted vs Reverted Bean Deductions)

    @Test("cleanupPolicyStrictlyProtectsActiveUnsettledNotesAndUnrevertedBeanDeductions")
    func cleanupPolicyStrictlyProtectsActiveUnsettledNotesAndUnrevertedBeanDeductions() async throws {
        let base = try makeTempDir(prefix: "m5d-cleanup-policy")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)

        let t0: Int64 = 1_765_000_000_000
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { t0 })
        let batch = BeanBatch(id: "batch-1", bean: Bean(id: "bean-1", name: "SOE 浅烘"), initialMg: 250_000)
        _ = try await inventory.addBatch(eventId: "add-batch-1", batch: batch, occurredAtEpochMs: t0)

        // Active un-reverted bean deduction for "empty-deducted"
        _ = try await inventory.consume(
            eventId: BeanPreparationStore.consumeEventId(shotId: "empty-deducted"),
            batchId: "batch-1",
            amountMg: 18_000,
            occurredAtEpochMs: t0 + 1_000
        )

        // Deducted AND reverted bean deduction for "empty-reverted"
        _ = try await inventory.consume(
            eventId: BeanPreparationStore.consumeEventId(shotId: "empty-reverted"),
            batchId: "batch-1",
            amountMg: 18_000,
            occurredAtEpochMs: t0 + 2_000
        )
        _ = try await inventory.adjust(
            eventId: BeanPreparationStore.revertEventId(shotId: "empty-reverted"),
            batchId: "batch-1",
            deltaMg: 18_000,
            reason: "撤销误关联萃取",
            occurredAtEpochMs: t0 + 3_000
        )

        let inventoryEvents = await inventory.events()
        let claimedPrepDose = BeanPreparationDose(
            eventId: "prep-1",
            batchId: "batch-1",
            beanId: "bean-1",
            beanName: "SOE 浅烘",
            amountMg: 18_000,
            shotId: "empty-claimed",
            deductOnBrew: true
        )

        let entries: [ShotHistoryEntry] = [
            ShotHistoryEntry(id: "clean-unknown", curveId: "factory-v3-001", startedAtMs: t0 + 10, status: .unknown, slot: 7),
            ShotHistoryEntry(id: "clean-not-started", curveId: "factory-v3-001", startedAtMs: t0 + 20, status: .notStarted, slot: 7),
            ShotHistoryEntry(id: "clean-empty-journal", curveId: "factory-v3-001", startedAtMs: t0 + 30, status: .ended, slot: 7),
            ShotHistoryEntry(id: "empty-reverted", curveId: "factory-v3-001", startedAtMs: t0 + 40, status: .ended, slot: 7),
            ShotHistoryEntry(id: "active-shot", curveId: "factory-v3-001", startedAtMs: t0 + 50, status: .ended, slot: 7),
            ShotHistoryEntry(id: "unsettled-running", curveId: "factory-v3-001", startedAtMs: t0 + 60, status: .running, slot: 7),
            ShotHistoryEntry(id: "unsettled-starting", curveId: "factory-v3-001", startedAtMs: t0 + 70, status: .starting, slot: 7),
            ShotHistoryEntry(id: "unsettled-stopping", curveId: "factory-v3-001", startedAtMs: t0 + 80, status: .stopRequested, slot: 7),
            ShotHistoryEntry(id: "empty-with-taste", curveId: "factory-v3-001", startedAtMs: t0 + 90, status: .unknown, slot: 7),
            ShotHistoryEntry(id: "empty-with-rating", curveId: "factory-v3-001", startedAtMs: t0 + 100, status: .unknown, slot: 7),
            ShotHistoryEntry(id: "empty-deducted", curveId: "factory-v3-001", startedAtMs: t0 + 110, status: .ended, slot: 7),
            ShotHistoryEntry(id: "empty-claimed", curveId: "factory-v3-001", startedAtMs: t0 + 120, status: .ended, slot: 7),
            ShotHistoryEntry(id: "has-samples", curveId: "factory-v3-001", startedAtMs: t0 + 130, status: .ended, slot: 7),
        ]

        // Every shot except "has-samples" has 0 samples.
        let emptySampleIds = Set(entries.map(\.id).filter { $0 != "has-samples" })
        let notesByShotId: [String: BrewJournalNotes] = [
            "clean-empty-journal": BrewJournalNotes(),
            "empty-reverted": BrewJournalNotes(),
            "empty-with-taste": BrewJournalNotes(taste: "花香明显"),
            "empty-with-rating": BrewJournalNotes(rating: 5),
        ]

        let cleanable = ShotHistoryCleanupPolicy.cleanableEmptyShotIds(
            entries: entries,
            emptySampleIds: emptySampleIds,
            activeShotId: "active-shot",
            journalNotesByShotId: notesByShotId,
            inventoryEvents: inventoryEvents,
            preparationDose: claimedPrepDose
        )
        #expect(Set(cleanable) == ["clean-unknown", "clean-not-started", "clean-empty-journal", "empty-reverted"])

        // Verify visibleEntries with hideEmptySamples == true still keeps active, unsettled, and non-empty shots.
        let visibleWhenHidingEmpty = ShotHistoryCleanupPolicy.visibleEntries(
            entries,
            emptySampleIds: emptySampleIds,
            activeShotId: "active-shot",
            hideEmptySamples: true
        )
        #expect(Set(visibleWhenHidingEmpty.map(\.id)) == [
            "active-shot",
            "unsettled-running",
            "unsettled-starting",
            "unsettled-stopping",
            "has-samples",
        ])
    }

    // MARK: - 6. Lever Badge Classification (`slot == 7` Bug Fix)

    @Test("leverBadgeClassificationExcludesAppSlot7AndMatchesPhysicalLevers")
    func leverBadgeClassificationExcludesAppSlot7AndMatchesPhysicalLevers() {
        #expect(!ShotHistoryCleanupPolicy.isLeverShot(slot: 7, hasLeverOpening: false))
        #expect(!ShotHistoryCleanupPolicy.isLeverShot(slot: 1, hasLeverOpening: false))
        #expect(!ShotHistoryCleanupPolicy.isLeverShot(slot: 5, hasLeverOpening: false))
        #expect(!ShotHistoryCleanupPolicy.isLeverShot(slot: nil, hasLeverOpening: false))

        #expect(ShotHistoryCleanupPolicy.isLeverShot(slot: 6, hasLeverOpening: false))
        #expect(ShotHistoryCleanupPolicy.isLeverShot(slot: ShotHistoryStore.rightLeverSlot, hasLeverOpening: false))
        #expect(ShotHistoryCleanupPolicy.isLeverShot(slot: 7, hasLeverOpening: true))
        #expect(ShotHistoryCleanupPolicy.isLeverShot(slot: nil, hasLeverOpening: true))
    }
}
