import Foundation
import Testing
@testable import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("Bean Lifecycle, Soft-Delete v4 & CloudDriveSync Propagation")
struct BeanLifecycleAndSoftDeleteTests {
    private func makeSandbox(prefix: String = "bean-lifecycle") throws -> (URL, StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return (base, StorageSandbox(mode: .live, baseDirectory: base))
    }

    // MARK: - 1. BeanMetadataStore v4 Persistence & Automatic v3 Downgrade

    @Test("v4SoftDeletePersistsAndAutoDowngradesToV3WhenNoDeletedBatchesRemain")
    func v4SoftDeletePersistsAndAutoDowngradesToV3WhenNoDeletedBatchesRemain() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "meta-v4")
        defer { try? FileManager.default.removeItem(at: base) }

        let t0: Int64 = 1_770_000_000_000
        let t1: Int64 = t0 + 5_000
        let t2: Int64 = t0 + 10_000
        let store = try BeanMetadataStore(sandbox: sandbox, clock: { t0 })
        let metaURL = await store.fileURL

        try await store.setFlavor(beanId: "bean-1", rawFlavor: "白桃、茉莉花", updatedAtMs: t0)
        let rawV3 = try String(contentsOf: metaURL, encoding: .utf8)
        #expect(rawV3.contains(#""schema":3"#))

        // Soft-delete upgrades persisted schemaVersion to 4 and stores deleted/deletedAtMs.
        try await store.setDeleted(batchId: "batch-1", deleted: true, deletedAtMs: t1, updatedAtMs: t1)
        #expect(await store.isDeleted("batch-1") == true)
        #expect(await store.batchMetadataOf("batch-1").deletedAtMs == t1)
        let rawV4 = try String(contentsOf: metaURL, encoding: .utf8)
        #expect(rawV4.contains(#""schema":4"#))
        #expect(rawV4.contains(#""deleted":true"#))

        // Reloading from disk preserves v4 soft-delete fields.
        let reloaded = try BeanMetadataStore(sandbox: sandbox, clock: { t1 })
        #expect(await reloaded.isDeleted("batch-1") == true)
        #expect(await reloaded.batchMetadataOf("batch-1").deletedAtMs == t1)

        // Restoring the only deleted batch automatically downgrades back to schemaVersion 3!
        try await reloaded.restore(batchId: "batch-1", updatedAtMs: t2)
        #expect(await reloaded.isDeleted("batch-1") == false)
        #expect(await reloaded.batchMetadataOf("batch-1").deletedAtMs == nil)
        let rawDowngraded = try String(contentsOf: metaURL, encoding: .utf8)
        #expect(rawDowngraded.contains(#""schema":3"#))
        #expect(!rawDowngraded.contains(#""deleted":true"#))

        // Strict decode rejects unknown keys in v4 batch object.
        let corruptV4 = """
        {"schema":4,"beans":{},"batches":{"batch-1":{"deleted":true,"deletedAtMs":1000,"unexpectedKey":123}}}
        """
        try Data(corruptV4.utf8).write(to: metaURL)
        #expect(throws: Error.self) {
            _ = try BeanMetadataStore(sandbox: sandbox, clock: { t2 })
        }
    }

    // MARK: - 2. BeanLifecycleOps Stock Adjust, Mark Done, Soft Delete & Lossless Undo

    @Test("stockAdjustMarkDoneSoftDeleteDefaultBeanAndPreparationTransactionsWithLosslessUndo")
    func stockAdjustMarkDoneSoftDeleteDefaultBeanAndPreparationTransactionsWithLosslessUndo() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ops-tx")
        defer { try? FileManager.default.removeItem(at: base) }

        let clockMs: Int64 = 1_770_100_000_000
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { clockMs })
        let metadata = try BeanMetadataStore(sandbox: sandbox, clock: { clockMs })
        let preparation = try BeanPreparationStore(sandbox: sandbox, clock: { clockMs })
        let defaultBean = DefaultBeanPreferenceStore(sandbox: sandbox)

        let b1 = BeanBatch(id: "batch-a1", bean: Bean(id: "bean-a", name: "Ethiopia Sidamo"), initialMg: 250_000)
        let b2 = BeanBatch(id: "batch-a2", bean: Bean(id: "bean-a", name: "Ethiopia Sidamo"), initialMg: 150_000)
        _ = try await inventory.addBatch(eventId: "seed-1", batch: b1, occurredAtEpochMs: clockMs)
        _ = try await inventory.addBatch(eventId: "seed-2", batch: b2, occurredAtEpochMs: clockMs)

        // 1. Set default bean & verify undo.
        let defUndo = try await BeanLifecycleOps.setDefaultBean(
            beanId: "bean-a",
            preferredBatchId: "batch-a1",
            explicitDoseMg: 18_500,
            inventory: inventory,
            metadata: metadata,
            defaultBean: defaultBean,
            preparation: preparation,
            clock: { clockMs }
        )
        #expect(try await defaultBean.current()?.preferredBatchId == "batch-a1")
        #expect(await metadata.defaultDoseMgOf("bean-a") == 18_500)

        // 2. Prepare dose & verify undo.
        let prepUndo = try await BeanLifecycleOps.prepareDose(
            batchId: "batch-a1",
            doseMg: 18_500,
            inventory: inventory,
            metadata: metadata,
            preparation: preparation
        )
        #expect(await preparation.current()?.batchId == "batch-a1")
        #expect(await BeanLifecycleOps.undoPreparation(prepUndo, inventory: inventory, preparation: preparation) == true)
        #expect(await preparation.current() == nil)

        // 3. Stock adjust CAS mismatch rejected; matching balance succeeds & appends ADJUST; undo restores exact balance.
        await #expect(throws: BeanLifecycleError.self) {
            _ = try await BeanLifecycleOps.adjustStock(
                specs: [.init(batchId: "batch-a1", targetMg: 200_000, reason: "盘点", expectedBalanceMg: 249_000)],
                inventory: inventory,
                metadata: metadata,
                preparation: preparation,
                defaultBean: defaultBean,
                clock: { clockMs }
            )
        }
        let adjUndo = try await BeanLifecycleOps.adjustStock(
            specs: [.init(batchId: "batch-a1", targetMg: 200_000, reason: "实称盘点", expectedBalanceMg: 250_000)],
            inventory: inventory,
            metadata: metadata,
            preparation: preparation,
            defaultBean: defaultBean,
            clock: { clockMs }
        )
        #expect(await inventory.batch(id: "batch-a1")?.balanceMg == 200_000)
        #expect(await BeanLifecycleOps.undoStockAdjust(
            adjUndo,
            undoReason: "撤销盘点",
            inventory: inventory,
            metadata: metadata,
            preparation: preparation,
            defaultBean: defaultBean,
            clock: { clockMs + 1_000 }
        ) == true)
        #expect(await inventory.batch(id: "batch-a1")?.balanceMg == 250_000)

        // 4. markDoneBatches on batch-a1 zeroes balance, archives, and rolls default bean preferredBatchId to batch-a2!
        let doneUndo = try await BeanLifecycleOps.markDoneBatches(
            batchIds: ["batch-a1"],
            zeroRemaining: true,
            zeroReason: "喝完归零",
            inventory: inventory,
            metadata: metadata,
            preparation: preparation,
            defaultBean: defaultBean,
            clock: { clockMs + 2_000 }
        )
        #expect(await inventory.batch(id: "batch-a1")?.balanceMg == 0)
        #expect(await metadata.isArchived("batch-a1") == true)
        #expect(await metadata.batchMetadataOf("batch-a1").storageStatus == BeanMetadataStore.statusDone)
        #expect(try await defaultBean.current()?.preferredBatchId == "batch-a2")

        // Undo markDone restores balance, unarchives, and restores default bean preferredBatchId to batch-a1!
        #expect(await BeanLifecycleOps.undoLifecycle(
            doneUndo,
            undoReason: "撤销标记喝完",
            inventory: inventory,
            metadata: metadata,
            preparation: preparation,
            defaultBean: defaultBean,
            clock: { clockMs + 3_000 }
        ) == true)
        #expect(await inventory.batch(id: "batch-a1")?.balanceMg == 250_000)
        #expect(await metadata.isArchived("batch-a1") == false)
        #expect(try await defaultBean.current()?.preferredBatchId == "batch-a1")

        // 5. softDeleteBatches hides batch from DefaultBeanResolver & DomainReadOnlyQuery, and rolls/clears default bean!
        let delUndo = try await BeanLifecycleOps.softDeleteBatches(
            batchIds: ["batch-a1", "batch-a2"],
            inventory: inventory,
            metadata: metadata,
            preparation: preparation,
            defaultBean: defaultBean,
            clock: { clockMs + 4_000 }
        )
        #expect(await metadata.isDeleted("batch-a1") == true)
        #expect(await metadata.isDeleted("batch-a2") == true)
        #expect(try await defaultBean.current() == nil)

        let queryJSON = DomainReadOnlyQuery.beans(
            batches: await inventory.batches(),
            beanMetadata: await metadata.all(),
            batchMetadata: await metadata.allBatches(),
            preparation: await preparation.current(),
            todayEpochDay: 20_500,
            defaultBean: try await defaultBean.current()
        )
        let queryObj = try #require(try JSONSerialization.jsonObject(with: Data(queryJSON.utf8)) as? [String: Any])
        #expect((queryObj["total"] as? Int) == 0)

        // Undo softDelete restores both batches and default bean config cleanly!
        #expect(await BeanLifecycleOps.undoLifecycle(
            delUndo,
            undoReason: "撤销删除批次",
            inventory: inventory,
            metadata: metadata,
            preparation: preparation,
            defaultBean: defaultBean,
            clock: { clockMs + 5_000 }
        ) == true)
        #expect(await metadata.isDeleted("batch-a1") == false)
        #expect(try await defaultBean.current()?.preferredBatchId == "batch-a1")

        // Undo initial default bean restores nil cleanly.
        #expect(await BeanLifecycleOps.undoDefaultBean(defUndo, metadata: metadata, defaultBean: defaultBean, clock: { clockMs + 6_000 }) == true)
        #expect(try await defaultBean.current() == nil)
    }

    // MARK: - 3. Shot Cleanup With Bean Refund, Active-Shot Guard & Lossless Undo

    @Test("shotCleanupRefundsBeansBlocksActiveShotAndRestoresLosslesslyOnUndo")
    func shotCleanupRefundsBeansBlocksActiveShotAndRestoresLosslesslyOnUndo() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "shot-cleanup")
        defer { try? FileManager.default.removeItem(at: base) }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { nowMs })
        let preparation = try BeanPreparationStore(sandbox: sandbox, clock: { nowMs })
        let defaultBean = DefaultBeanPreferenceStore(sandbox: sandbox)
        let history = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })

        let batch = BeanBatch(id: "batch-sc", bean: Bean(id: "bean-sc", name: "Kenya AA"), initialMg: 200_000)
        _ = try await inventory.addBatch(eventId: "seed-sc", batch: batch, occurredAtEpochMs: nowMs)

        // Create an ended shot with samples and settled bean consumption.
        let shotId = try await history.begin(curveId: "factory-v3-001", atMs: nowMs - 30_000)
        let sample = ShotPoint(
            elapsedMs: 1_000,
            pressureTenthsBar: 85,
            machineFlowTenthsMlPerSecond: 18,
            waterTenthsMl: 20,
            temperatureHundredthsC: 9300,
            weightHundredthsGram: 120,
            scaleFlowHundredths: 150,
            brewing: true,
            statusBits: 1
        )
        try await history.saveSamples(id: shotId, points: [sample])
        try await history.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3600,
            atMs: nowMs - 2_000,
            timing: ShotTimingEvidence(shotId: shotId, seconds: 28, sampleCoverageMs: 28_000, interrupted: false)
        )
        try await journal.observe(BrewJournalObservation(
            id: shotId,
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 30_000,
            endedAtMs: nowMs - 2_000,
            elapsedMs: 28_000,
            status: .ended,
            weightHundredthsGram: 3600
        ))
        _ = try await inventory.consume(
            eventId: BeanPreparationStore.consumeEventId(shotId: shotId),
            batchId: "batch-sc",
            amountMg: 18_000,
            occurredAtEpochMs: nowMs - 2_000
        )
        try await journal.editUserNotes(
            id: shotId,
            notes: BrewJournalNotes(beanId: "bean-sc", beanName: "Kenya AA", doseMg: 18_000, taste: "干净莓果", rating: 5),
            nowMs: nowMs - 1_000
        )

        // Active shot MUST be refused!
        let activeShotId = try await history.begin(curveId: "factory-v3-001", atMs: nowMs)
        await #expect(throws: BeanLifecycleError.self) {
            _ = try await BeanLifecycleOps.cleanupShots(
                specs: [.init(shotId: activeShotId, revertBeans: false)],
                journal: journal,
                history: history,
                inventory: inventory,
                preparation: preparation,
                defaultBean: defaultBean,
                revertReason: "删除退豆"
            )
        }

        // Clean up the ended shot WITH bean refund.
        #expect(await inventory.batch(id: "batch-sc")?.balanceMg == 182_000)
        let cleanupUndo = try await BeanLifecycleOps.cleanupShots(
            specs: [.init(shotId: shotId, revertBeans: true)],
            journal: journal,
            history: history,
            inventory: inventory,
            preparation: preparation,
            defaultBean: defaultBean,
            revertReason: "删除萃取退回豆量"
        )
        #expect(await journal.find(id: shotId) == nil)
        #expect(await history.contains(id: shotId) == false)
        #expect(await inventory.batch(id: "batch-sc")?.balanceMg == 200_000)

        // Lossless Undo restores journal notes, history record, sample points, and reverses refund!
        #expect(await BeanLifecycleOps.undoShotCleanup(
            cleanupUndo,
            undoReason: "撤销清理萃取",
            journal: journal,
            history: history,
            inventory: inventory,
            clock: { nowMs + 1_000 }
        ) == true)
        #expect(await journal.find(id: shotId)?.notes.taste == "干净莓果")
        #expect(await history.contains(id: shotId) == true)
        #expect((try await history.loadSamples(id: shotId)).count == 1)
        #expect(await inventory.batch(id: "batch-sc")?.balanceMg == 182_000)
    }

    // MARK: - 4. CloudDriveSync v4 Soft-Delete Propagation & Legacy Decode

    @Test("cloudDriveSyncMergesSoftDeleteViaStorageStatusLWWAndDecodesLegacyV3Payload")
    func cloudDriveSyncMergesSoftDeleteViaStorageStatusLWWAndDecodesLegacyV3Payload() throws {
        // Legacy JSON without `deleted` / `deletedAtMs` decodes cleanly as false / nil.
        let legacyJSON = """
        {"archived":false,"storageStatus":"STOCK","updatedAt":{"storageStatus":1000}}
        """
        let legacy = try JSONDecoder().decode(SyncedBatchMetadataPayload.self, from: Data(legacyJSON.utf8))
        #expect(legacy.deleted == false)
        #expect(legacy.deletedAtMs == nil)

        // Newer remote soft-delete wins over older local active state; newer local restore wins back.
        let localActiveMeta = BatchMetadata(
            storageStatus: BeanMetadataStore.statusStock,
            updatedAt: ["storageStatus": 1_000],
            deleted: false,
            deletedAtMs: nil
        )
        let remoteDeletedMeta = BatchMetadata(
            archived: true,
            storageStatus: BeanMetadataStore.statusDone,
            updatedAt: ["storageStatus": 2_000],
            deleted: true,
            deletedAtMs: 2_000
        )
        let docLocalOld = SyncedBeansDeviceDocument(
            deviceId: "dev-local",
            updatedAtMs: 1_000,
            events: [],
            batchMetadata: [
                SyncedBatchMetadataRecord(
                    batchId: "b1",
                    metadata: SyncedBatchMetadataPayload(from: localActiveMeta),
                    updatedAtMs: 1_000,
                    updatedByDeviceId: "dev-local"
                )
            ]
        )
        let docRemoteDelete = SyncedBeansDeviceDocument(
            deviceId: "dev-remote",
            updatedAtMs: 2_000,
            events: [],
            batchMetadata: [
                SyncedBatchMetadataRecord(
                    batchId: "b1",
                    metadata: SyncedBatchMetadataPayload(from: remoteDeletedMeta),
                    updatedAtMs: 2_000,
                    updatedByDeviceId: "dev-remote"
                )
            ]
        )
        let mergedDelete = CloudDriveSyncMerge.mergeBatchMetadata([docLocalOld, docRemoteDelete])
        #expect(mergedDelete["b1"]?.deleted == true)
        #expect(mergedDelete["b1"]?.deletedAtMs == 2_000)

        let localRestoredMeta = BatchMetadata(
            archived: false,
            storageStatus: BeanMetadataStore.statusStock,
            updatedAt: ["storageStatus": 3_000],
            deleted: false,
            deletedAtMs: nil
        )
        let docLocalRestore = SyncedBeansDeviceDocument(
            deviceId: "dev-local",
            updatedAtMs: 3_000,
            events: [],
            batchMetadata: [
                SyncedBatchMetadataRecord(
                    batchId: "b1",
                    metadata: SyncedBatchMetadataPayload(from: localRestoredMeta),
                    updatedAtMs: 3_000,
                    updatedByDeviceId: "dev-local"
                )
            ]
        )
        let mergedRestore = CloudDriveSyncMerge.mergeBatchMetadata([docLocalRestore, docRemoteDelete])
        #expect(mergedRestore["b1"]?.deleted == false)
        #expect(mergedRestore["b1"]?.deletedAtMs == nil)
    }
}
