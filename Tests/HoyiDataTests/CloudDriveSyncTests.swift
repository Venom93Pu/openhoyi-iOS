import CryptoKit
import Foundation
import HoyiProtocol
import HoyiSession
import XCTest
@testable import HoyiData

final class CloudDriveSyncTests: XCTestCase {
    private var tempDirs: [URL] = []
    private let baseNowMs: Int64 = 1_760_000_000_000

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for dir in tempDirs {
            try? fm.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try super.tearDownWithError()
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-sync-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        tempDirs.append(dir)
        return dir
    }

    private func makeLiveSandbox(_ label: String) throws -> StorageSandbox {
        let base = try makeTempDir(label)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    private func makeSampleCurve(id: String, name: String, tempC: Int = 93, targetWeight: Int = 3600) -> CustomCurveDocument {
        CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: tempC,
            targetHundredthsGram: targetWeight,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 300),
            ],
            category: "中烘"
        )
    }

    private func makeSampleShotPoints() -> [ShotPoint] {
        [
            ShotPoint(
                elapsedMs: 1_000,
                pressureTenthsBar: 20,
                machineFlowTenthsMlPerSecond: 15,
                waterTenthsMl: 15,
                temperatureHundredthsC: 9_300,
                weightHundredthsGram: 100,
                scaleFlowHundredths: 10,
                brewing: true,
                statusBits: 1,
                beverageHundredthsGram: 100,
                beverageSource: .confirmed,
                beverageSegmentId: 1,
                brewCompensationTenthsC: -10,
                leverOpeningPercent: 50
            ),
            ShotPoint(
                elapsedMs: 28_000,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: 550,
                temperatureHundredthsC: 9_310,
                weightHundredthsGram: 3_620,
                scaleFlowHundredths: 130,
                brewing: true,
                statusBits: 1,
                beverageHundredthsGram: 3_620,
                beverageSource: .confirmed,
                beverageSegmentId: 1,
                brewCompensationTenthsC: -10,
                leverOpeningPercent: 100
            ),
        ]
    }

    // MARK: - 1. Dual-Device Concurrent Merge, Per-Device Isolation & Content-Addressed Wallpaper

    func testDualDeviceConcurrentMergeShotsCurvesSequencesJournalReviewsPrefsAndWallpaper() async throws {
        let cloudRoot = try makeTempDir("cloud-root")
        let sandboxA = try makeLiveSandbox("dev-a")
        let sandboxB = try makeLiveSandbox("dev-b")

        let curveIdShared = "draft-11111111-2222-4333-8444-555555555555"
        let curveIdOnlyB = "draft-aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let wallpaperId = "12345678-1234-4123-8123-123456789abc"
        let wallpaperBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array(repeating: UInt8(0x42), count: 256))
        let wallpaperSha = CloudDriveSyncSpec.sha256Hex(wallpaperBytes)

        // Populate Device A at t0 = baseNowMs + 1_000
        let tA = baseNowMs + 1_000
        let curveStoreA = try CustomCurveStore(sandbox: sandboxA)
        try await curveStoreA.save(makeSampleCurve(id: curveIdShared, name: "A版本曲线", tempC: 92))

        let seqStoreA = try CurveSequenceStore(sandbox: sandboxA)
        let presetKasuya = try XCTUnwrap(CurveSequenceCatalog.find(id: "seq-preset-kasuya-ten-pour"))
        let seqA = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "A手冲编排",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: presetKasuya.autoPour
        )
        try await seqStoreA.save(seqA)

        let historyA = try ShotHistoryStore(
            sandbox: sandboxA,
            nowMs: { tA },
            idGenerator: { "shot-from-a-1" }
        )
        let shotIdA = try await historyA.begin(curveId: curveIdShared, atMs: tA - 30_000, slot: 7)
        _ = try await historyA.observeRunning()
        try await historyA.saveSamples(id: shotIdA, points: makeSampleShotPoints())
        try await historyA.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_620,
            atMs: tA,
            timing: ShotTimingEvidence(shotId: shotIdA, seconds: 28, sampleCoverageMs: 28_000, interrupted: false)
        )

        let journalA = try BrewJournalStore(sandbox: sandboxA, clock: { tA })
        let entriesA = await historyA.entries()
        let persistedShotA = try XCTUnwrap(entriesA.first(where: { $0.id == shotIdA }))
        try await journalA.observe(BrewJournalObservation(shotHistoryEntry: persistedShotA))
        try await journalA.editUserNotes(
            id: shotIdA,
            notes: BrewJournalNotes(grind: "2.4", taste: "茉莉花香明显", rating: 5),
            nowMs: tA
        )

        let reviewsA = ShotReviewAttemptsStore(sandbox: sandboxA)
        await reviewsA.publishRetained([shotIdA])
        let reservedA = await reviewsA.reserve(shotId: shotIdA)
        XCTAssertTrue(reservedA)
        try await reviewsA.finish(
            shotId: shotIdA,
            result: ShotReviewResult(status: .ready, text: "压力平稳\n略快2秒\n下次细磨半格")
        )

        let prefsA = PreferencesStore(sandbox: sandboxA)
        try await prefsA.writeLanguage(.english)
        try await prefsA.writeAppearance(AppAppearance(dark: true, palette: .coffee, interfaceStyle: .classic))
        try await prefsA.writeEntries([AppBackupSpec.backgroundPointerKey: .string("photo:\(wallpaperId)|22")], group: .pageBackground)
        let wallpaperFileA = sandboxA.backgroundsDirectory.appendingPathComponent("image-\(wallpaperId).jpg")
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(data: wallpaperBytes, to: wallpaperFileA))

        // Populate Device B concurrently at tB = baseNowMs + 5_000 (newer edit on shared curve + own shot + own curve)
        let tB = baseNowMs + 5_000
        let curveStoreB = try CustomCurveStore(sandbox: sandboxB)
        try await curveStoreB.save(makeSampleCurve(id: curveIdShared, name: "B更新版曲线", tempC: 94))
        try await curveStoreB.save(makeSampleCurve(id: curveIdOnlyB, name: "B独有曲线", tempC: 91))

        let historyB = try ShotHistoryStore(
            sandbox: sandboxB,
            nowMs: { tB },
            idGenerator: { "shot-from-b-1" }
        )
        let shotIdB = try await historyB.begin(curveId: curveIdOnlyB, atMs: tB - 25_000, slot: 7)
        try await historyB.saveSamples(id: shotIdB, points: makeSampleShotPoints())
        try await historyB.transition(status: .ended, reason: "MANUAL", weightHundredthsGram: 3_500, atMs: tB)

        // Device A syncs at tA, then Device B syncs at tB, then Device A syncs again at tB + 1_000.
        let engineA1 = CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { tA })
        let summaryA1 = try await engineA1.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
        XCTAssertEqual(summaryA1.shotsUploaded, 1)
        XCTAssertTrue(summaryA1.wallpaperSynced)

        // Verify per-device isolation & plaintext JSON & content-addressed wallpaper asset.
        let devADir = cloudRoot.appendingPathComponent("devices/dev-a", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: devADir.appendingPathComponent("curves.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("shots/\(shotIdA).json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("shots/\(shotIdA).tsv").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudRoot.appendingPathComponent("assets/bg-\(wallpaperSha).jpg").path))
        let rawCurvesJSON = try String(contentsOf: devADir.appendingPathComponent("curves.json"), encoding: .utf8)
        XCTAssertTrue(rawCurvesJSON.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(rawCurvesJSON.contains("A版本曲线"))

        let engineB = CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { tB })
        let summaryB = try await engineB.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
        XCTAssertEqual(summaryB.shotsUploaded, 1)
        XCTAssertEqual(summaryB.shotsDownloaded, 1)
        XCTAssertEqual(summaryB.peerDeviceCount, 1)
        XCTAssertTrue(summaryB.localChangesApplied)

        // Device A syncs again to pull Device B's newer shared curve edit + B's shot + B's curve.
        let engineA2 = CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { tB + 1_000 })
        let summaryA2 = try await engineA2.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
        XCTAssertEqual(summaryA2.shotsDownloaded, 1)
        XCTAssertTrue(summaryA2.localChangesApplied)

        // Verify BOTH devices converged identically!
        let finalCurvesA = try await CustomCurveStore(sandbox: sandboxA).list()
        let finalCurvesB = try await CustomCurveStore(sandbox: sandboxB).list()
        XCTAssertEqual(Set(finalCurvesA.map(\.id)), Set([curveIdShared, curveIdOnlyB]))
        XCTAssertEqual(Set(finalCurvesB.map(\.id)), Set([curveIdShared, curveIdOnlyB]))
        XCTAssertEqual(finalCurvesA.first(where: { $0.id == curveIdShared })?.name, "B更新版曲线")
        XCTAssertEqual(finalCurvesB.first(where: { $0.id == curveIdShared })?.name, "B更新版曲线")

        let finalSeqsB = try await CurveSequenceStore(sandbox: sandboxB).list()
        XCTAssertEqual(finalSeqsB.map(\.id), [seqA.id])

        let finalHistoryA = try ShotHistoryStore(sandbox: sandboxA, nowMs: { tB + 1_000 })
        let finalHistoryB = try ShotHistoryStore(sandbox: sandboxB, nowMs: { tB + 1_000 })
        let aIds = Set(await finalHistoryA.entries().map(\.id))
        let bIds = Set(await finalHistoryB.entries().map(\.id))
        XCTAssertEqual(aIds, Set([shotIdA, shotIdB]))
        XCTAssertEqual(bIds, Set([shotIdA, shotIdB]))

        // Verify beverage & temperature compensation sidecars survived sync onto Device B!
        let loadedPointsOnB = try await finalHistoryB.loadSamples(id: shotIdA)
        XCTAssertEqual(loadedPointsOnB.count, 2)
        XCTAssertEqual(loadedPointsOnB.last?.beverageHundredthsGram, 3_620)
        XCTAssertEqual(loadedPointsOnB.last?.brewCompensationTenthsC, -10)

        let journalOnB = try await BrewJournalStore(sandbox: sandboxB).find(id: shotIdA)
        XCTAssertEqual(journalOnB?.notes.taste, "茉莉花香明显")
        XCTAssertEqual(journalOnB?.notes.rating, 5)

        let reviewOnB = await ShotReviewAttemptsStore(sandbox: sandboxB).read(shotId: shotIdA)
        XCTAssertEqual(reviewOnB?.status, .ready)
        XCTAssertEqual(reviewOnB?.text, "压力平稳\n略快2秒\n下次细磨半格")

        // Verify wallpaper downloaded onto Device B with exact bytes!
        let wallpaperFileB = sandboxB.backgroundsDirectory.appendingPathComponent("image-\(wallpaperId).jpg")
        XCTAssertEqual(try Data(contentsOf: wallpaperFileB), wallpaperBytes)
        let appearanceB = try await PreferencesStore(sandbox: sandboxB).readAppearance()
        XCTAssertEqual(appearanceB.palette, .coffee)
        XCTAssertTrue(appearanceB.dark)
    }

    // MARK: - 2. Tombstone Deletion Propagation

    func testTombstoneDeletionPropagatesAcrossDevicesForCurvesAndShots() async throws {
        let cloudRoot = try makeTempDir("cloud-tombstone")
        let sandboxA = try makeLiveSandbox("tomb-a")
        let sandboxB = try makeLiveSandbox("tomb-b")

        let curveId = "draft-22222222-3333-4444-8555-666666666666"
        let t1 = baseNowMs + 1_000
        try await CustomCurveStore(sandbox: sandboxA).save(makeSampleCurve(id: curveId, name: "待删曲线"))

        let historyA = try ShotHistoryStore(sandbox: sandboxA, nowMs: { t1 }, idGenerator: { "shot-to-delete-1" })
        let shotId = try await historyA.begin(curveId: curveId, atMs: t1 - 20_000, slot: 7)
        try await historyA.saveSamples(id: shotId, points: makeSampleShotPoints())
        try await historyA.transition(status: .ended, reason: "MANUAL", weightHundredthsGram: 3_500, atMs: t1)

        // Sync A -> Cloud -> B
        _ = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t1 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t1 + 1_000 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)

        let curveBeforeDeleteOnB = try await CustomCurveStore(sandbox: sandboxB).find(id: curveId)
        XCTAssertNotNil(curveBeforeDeleteOnB)
        let bCountBefore = try await ShotHistoryStore(sandbox: sandboxB, nowMs: { t1 + 1_000 }).entries().count
        XCTAssertEqual(bCountBefore, 1)

        // Device B deletes BOTH curve and shot at t2 = t1 + 5_000.
        let t2 = t1 + 5_000
        _ = try await CustomCurveStore(sandbox: sandboxB).delete(id: curveId, bindings: [:])
        let histB = try ShotHistoryStore(sandbox: sandboxB, nowMs: { t2 })
        let deletedShotOnB = try await histB.delete(id: shotId)
        XCTAssertTrue(deletedShotOnB)
        try await histB.deleteSamples(id: shotId)

        _ = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t2 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)

        // Device A syncs at t3 = t2 + 1_000 -> both curve and shot MUST be deleted on A!
        let t3 = t2 + 1_000
        let summaryA = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t3 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
        XCTAssertEqual(summaryA.shotsDeleted, 1)

        let curveAfterDeleteOnA = try await CustomCurveStore(sandbox: sandboxA).find(id: curveId)
        XCTAssertNil(curveAfterDeleteOnA)
        let aEntriesAfter = try await ShotHistoryStore(sandbox: sandboxA, nowMs: { t3 }).entries()
        XCTAssertTrue(aEntriesAfter.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: sandboxA.samplesDirectory.appendingPathComponent("samples-\(shotId).tsv").path
        ))
    }

    // MARK: - 3. Bean Inventory Deduplication, No Lost Deductions & >= 0g Floor + Per-Field Metadata Merge

    func testBeanLedgerDeduplicationNoLostDeductionsAndZeroGramFloor() async throws {
        let cloudRoot = try makeTempDir("cloud-beans")
        let sandboxA = try makeLiveSandbox("bean-a")
        let sandboxB = try makeLiveSandbox("bean-b")
        let t1 = baseNowMs + 1_000

        // Batch 1 (250g) & Batch 2 (30g, triggers >= 0g floor when both devices consume 18g concurrently)
        let batchNormal = BeanBatch(id: "batch-normal", bean: Bean(id: "bean-1", name: "埃塞水洗"), initialMg: 250_000)
        let batchTight = BeanBatch(id: "batch-tight", bean: Bean(id: "bean-2", name: "瑰夏小包"), initialMg: 30_000)

        let invA = try BeanInventoryStore(sandbox: sandboxA, clock: { t1 })
        _ = try await invA.addBatch(eventId: "add-normal", batch: batchNormal, occurredAtEpochMs: t1)
        _ = try await invA.addBatch(eventId: "add-tight", batch: batchTight, occurredAtEpochMs: t1 + 1)

        // Initial sync A -> Cloud -> B
        _ = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t1 + 10 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t1 + 20 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)

        // Concurrent extractions offline on Device A and Device B:
        let t2 = t1 + 1_000
        let invA2 = try BeanInventoryStore(sandbox: sandboxA, clock: { t2 })
        _ = try await invA2.consume(eventId: "shot-dose:a1", batchId: "batch-normal", amountMg: 18_000, occurredAtEpochMs: t2)
        _ = try await invA2.consume(eventId: "shot-dose:a-tight", batchId: "batch-tight", amountMg: 18_000, occurredAtEpochMs: t2 + 1)
        let metaA = try BeanMetadataStore(sandbox: sandboxA, clock: { t2 })
        try await metaA.setFlavor(beanId: "bean-1", rawFlavor: "白桃 · 柑橘", updatedAtMs: t2)

        let t3 = t1 + 2_000
        let invB2 = try BeanInventoryStore(sandbox: sandboxB, clock: { t3 })
        _ = try await invB2.consume(eventId: "shot-dose:b1", batchId: "batch-normal", amountMg: 18_500, occurredAtEpochMs: t3)
        _ = try await invB2.consume(eventId: "shot-dose:b-tight", batchId: "batch-tight", amountMg: 18_000, occurredAtEpochMs: t3 + 1)
        let metaB = try BeanMetadataStore(sandbox: sandboxB, clock: { t3 })
        try await metaB.editBeanProfile(beanId: "bean-1", updatedAtMs: t3) { cur in
            var next = cur
            next.roaster = "Sey Coffee"
            return next
        }

        // Sync A -> Sync B -> Sync A (plus repeated idempotent sync to prove zero double-deduction!)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t3 + 100 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t3 + 200 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t3 + 300 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t3 + 400 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)

        // Verify balances on BOTH devices:
        // - batch-normal: 250_000 - 18_000 - 18_500 = 213_500 mg (neither deduction lost, never double-deducted!)
        // - batch-tight: max(0, 30_000 - 18_000 - 18_000) = 0 mg (>= 0g floor!)
        for sb in [sandboxA, sandboxB] {
            let store = try BeanInventoryStore(sandbox: sb)
            let normalBal = await store.batch(id: "batch-normal")?.balanceMg
            let tightBal = await store.batch(id: "batch-tight")?.balanceMg
            XCTAssertEqual(normalBal, 213_500)
            XCTAssertEqual(tightBal, 0)

            // Verify per-field metadata merged BOTH flavorNotes (from A) and roaster (from B)!
            let mergedMeta = try await BeanMetadataStore(sandbox: sb).metadataOf("bean-1")
            XCTAssertEqual(mergedMeta.flavorNotes, "白桃 · 柑橘")
            XCTAssertEqual(mergedMeta.roaster, "Sey Coffee")
        }
    }

    // MARK: - 4. Appearance/Wallpaper Toggle & Zero-Secret Firewall

    func testAppearanceSyncToggleAndZeroSecretLeakageFirewall() async throws {
        let cloudRoot = try makeTempDir("cloud-secrets")
        let sandboxA = try makeLiveSandbox("sec-a")
        let sandboxB = try makeLiveSandbox("sec-b")
        let t1 = baseNowMs + 1_000

        // Seed Device A with BOTH allowed prefs AND forbidden device-local/secret artifacts.
        let prefsA = PreferencesStore(sandbox: sandboxA)
        try await prefsA.writeLanguage(.english)
        try await prefsA.writeAppearance(AppAppearance(dark: true, palette: .graphite, interfaceStyle: .classic))
        try await prefsA.writeRememberedDevices(RememberedDevicePreferences(
            coffeeAddress: "SECRET-BLE-UUID-CAFE-0001",
            coffeeName: "MySecretMachine",
            scaleAddress: "SECRET-SCALE-UUID-0002"
        ))
        // Simulate secret files that MUST NEVER be synced.
        let secretToken = "SECRET_HMAC_OR_BLE_PASSWORD_9999"
        let fakeEpoch = "epoch-secret-deadbeef-1234-5678"
        try await prefsA.writeEntries(["epoch": .string(fakeEpoch)], group: "ai_credentials_v1")
        try await prefsA.writeEntries(["password": .string(secretToken)], group: "coffee_credentials")
        try await prefsA.writeEntries(["password": .string(secretToken)], group: "visualizer_credentials_v1")
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("{\"hmac\":\"\(secretToken)\"}".utf8),
            to: sandboxA.filesDirectory.appendingPathComponent("beanshelf_sync_secrets_v1.json")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("{\"token\":\"\(secretToken)\"}".utf8),
            to: sandboxA.networkDirectory.appendingPathComponent("open_mcp_clients_v1.json")
        ))

        // Device B has Light Classic appearance and `syncAppearanceAndWallpaper = false`.
        let prefsB = PreferencesStore(sandbox: sandboxB)
        try await prefsB.writeAppearance(AppAppearance(dark: false, palette: .seaSalt, interfaceStyle: .studio))

        _ = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t1 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
        _ = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t1 + 1_000 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)

        // Language synced, but Appearance stayed untouched on Device B!
        let langB = try await PreferencesStore(sandbox: sandboxB).readLanguage()
        XCTAssertEqual(langB, .english)
        let appearanceB = try await PreferencesStore(sandbox: sandboxB).readAppearance()
        XCTAssertEqual(appearanceB, AppAppearance(dark: false, palette: .seaSalt, interfaceStyle: .studio))

        // Scan EVERY single file in cloudRoot to guarantee zero secret/device-local leakage!
        let enumerator = FileManager.default.enumerator(at: cloudRoot, includingPropertiesForKeys: [.isRegularFileKey])
        var scannedFiles = 0
        while let url = enumerator?.nextObject() as? URL {
            let isReg = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            guard isReg else { continue }
            scannedFiles += 1
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            XCTAssertFalse(text.contains("SECRET-BLE-UUID"), "BLE UUID leaked in \(url.lastPathComponent)")
            XCTAssertFalse(text.contains("SECRET-SCALE-UUID"), "Scale UUID leaked in \(url.lastPathComponent)")
            XCTAssertFalse(text.contains(secretToken), "Secret token leaked in \(url.lastPathComponent)")
            XCTAssertFalse(text.contains(fakeEpoch), "credentialEpoch leaked in \(url.lastPathComponent)")
            XCTAssertFalse(text.contains("coffee_credentials"), "coffee_credentials leaked in \(url.lastPathComponent)")
            XCTAssertFalse(text.contains("ai_credentials_v1"), "ai_credentials_v1 leaked in \(url.lastPathComponent)")
            XCTAssertFalse(text.contains("visualizer_credentials_v1"), "visualizer_credentials_v1 leaked in \(url.lastPathComponent)")
        }
        XCTAssertTrue(CloudDriveSyncSpec.forbiddenPreferenceGroups.contains("visualizer_credentials_v1"))
        XCTAssertFalse(CloudDriveSyncSpec.isAllowedPreferenceGroup("visualizer_credentials_v1", includeAppearanceAndWallpaper: true))
        XCTAssertGreaterThan(scannedFiles, 0)
        XCTAssertEqual(CloudDriveSyncSpec.syncedPreferenceGroups.count, 22)
    }

    // MARK: - 5. Mock Sandbox Isolation, Active Extraction Gate & Symlink Rejection

    func testMockSandboxIsolationActiveExtractionGateAndSymlinkRejection() async throws {
        let cloudRoot = try makeTempDir("cloud-guards")
        let mockBase = try makeTempDir("mock-sandbox-base")
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: mockBase)
        try mockSandbox.prepareDirectories()

        let now = baseNowMs
        let mockEngine = CloudDriveSyncEngine(sandbox: mockSandbox, deviceId: "dev-mock", nowMs: { now })
        do {
            _ = try await mockEngine.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
            XCTFail("Mock sandbox MUST be forbidden from iCloud Drive sync")
        } catch let error as CloudDriveSyncError {
            XCTAssertEqual(error, .mockSandboxForbidden)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: cloudRoot.path).isEmpty)

        // Live sandbox refused while extraction is active/unsettled
        let liveSandbox = try makeLiveSandbox("live-guard")
        let liveEngine = CloudDriveSyncEngine(sandbox: liveSandbox, deviceId: "dev-live", nowMs: { now })
        do {
            _ = try await liveEngine.synchronize(
                syncRootURL: cloudRoot,
                syncAppearanceAndWallpaper: true,
                isExtractionActive: { true }
            )
            XCTFail("Sync MUST pause while extraction is active")
        } catch let error as CloudDriveSyncError {
            XCTAssertEqual(error, .extractionActive)
        }

        // Symlink as sync root rejected
        let symlinkParent = try makeTempDir("symlink-parent")
        let symlinkRoot = symlinkParent.appendingPathComponent("evil-link")
        try FileManager.default.createSymbolicLink(at: symlinkRoot, withDestinationURL: cloudRoot)
        do {
            _ = try await liveEngine.synchronize(syncRootURL: symlinkRoot, syncAppearanceAndWallpaper: true)
            XCTFail("Symlink sync root MUST be rejected")
        } catch let error as CloudDriveSyncError {
            if case .symlinkDetected = error {
                // expected
            } else {
                XCTFail("Expected symlinkDetected, got \(error)")
            }
        }

        // Symlink inside devices/ rejected
        let devicesDir = cloudRoot.appendingPathComponent("devices", isDirectory: true)
        try FileManager.default.createDirectory(at: devicesDir, withIntermediateDirectories: true)
        let outsideDir = try makeTempDir("outside-target")
        try FileManager.default.createSymbolicLink(
            at: devicesDir.appendingPathComponent("dev-evil"),
            withDestinationURL: outsideDir
        )
        do {
            _ = try await liveEngine.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)
            XCTFail("Symlink inside devices/ MUST be rejected")
        } catch let error as CloudDriveSyncError {
            if case .symlinkDetected = error {
                // expected
            } else {
                XCTFail("Expected symlinkDetected, got \(error)")
            }
        }
    }

    // MARK: - 6. `.icloud` Placeholder Auto-Download & Timeout Graceful Degradation

    func testICloudPlaceholderAutoDownloadAndTimeoutGracefulDegradation() async throws {
        let cloudRoot = try makeTempDir("cloud-placeholder")
        let sandboxB = try makeLiveSandbox("placeholder-b")
        let t1 = baseNowMs + 2_000

        let peerDir = cloudRoot.appendingPathComponent("devices/dev-peer", isDirectory: true)
        try FileManager.default.createDirectory(at: peerDir, withIntermediateDirectories: true)

        let peerCurveId = "draft-99999999-8888-4777-8666-555555555555"
        let peerCurve = makeSampleCurve(id: peerCurveId, name: "云端按需下载曲线")
        let peerCurvesDoc = SyncedCurvesDeviceDocument(
            deviceId: "dev-peer",
            updatedAtMs: t1,
            records: [
                SyncedCurveRecord(
                    id: peerCurveId,
                    documentJSON: try peerCurve.encode(),
                    updatedAtMs: t1,
                    updatedByDeviceId: "dev-peer"
                ),
            ]
        )
        let materializedCurvesBytes = try JSONEncoder().encode(peerCurvesDoc)

        // Create `.curves.json.icloud` (will materialize on download) AND `.sequences.json.icloud` (will time out).
        let curvesLogicalURL = peerDir.appendingPathComponent("curves.json")
        let curvesPlaceholderURL = CloudDrivePlaceholderCodec.placeholderURL(for: curvesLogicalURL)
        let seqLogicalURL = peerDir.appendingPathComponent("sequences.json")
        let seqPlaceholderURL = CloudDrivePlaceholderCodec.placeholderURL(for: seqLogicalURL)
        try Data("icloud-placeholder".utf8).write(to: curvesPlaceholderURL)
        try Data("icloud-placeholder-stuck".utf8).write(to: seqPlaceholderURL)

        let driver = MockUbiquitousDriver(
            materializeOnStart: [curvesLogicalURL.standardizedFileURL: materializedCurvesBytes],
            stuckURLs: [seqLogicalURL.standardizedFileURL]
        )

        let engineB = CloudDriveSyncEngine(
            sandbox: sandboxB,
            deviceId: "dev-b",
            ubiquitousDriver: driver,
            downloadTimeoutSeconds: 0.12,
            nowMs: { t1 + 100 }
        )
        let summary = try await engineB.synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: true)

        // `.curves.json.icloud` materialized and merged cleanly; `.sequences.json.icloud` degraded gracefully!
        XCTAssertTrue(driver.requestedDownloads.contains(curvesLogicalURL.standardizedFileURL))
        XCTAssertTrue(driver.requestedDownloads.contains(seqLogicalURL.standardizedFileURL))
        XCTAssertEqual(summary.pendingCloudDownloads, 1)
        XCTAssertEqual(summary.curvesMerged, 1)
        let mergedCurve = try await CustomCurveStore(sandbox: sandboxB).find(id: peerCurveId)
        XCTAssertEqual(mergedCurve?.name, "云端按需下载曲线")
    }

    // MARK: - 7. Async FileProvider-Friendly Folder Probe (Writable Pass, Symlink/File/Read-Only Rejection, Bookmark)

    func testAsyncFolderProbeAcceptsWritableDirectoryRejectsSymlinkAndNonDirectoryAndCreatesBookmark() async throws {
        // 1. Writable real directory passes async probe and cleans up temporary probe file
        let writableDir = try makeTempDir("probe-writable")
        try await CloudDriveFolderAccess.probeFolderReadWriteAsync(at: writableDir)
        let remainingAfterProbe = try FileManager.default.contentsOfDirectory(atPath: writableDir.path)
        XCTAssertTrue(remainingAfterProbe.isEmpty, "Temporary probe file must be removed after probe")

        // Full async folder authorization returns valid bookmark & displayName
        let authorized = try await CloudDriveFolderAccess.authorizeFolderAsync(url: writableDir)
        XCTAssertFalse(authorized.bookmarkData.isEmpty)
        XCTAssertEqual(authorized.displayName, writableDir.lastPathComponent)
        let resolved = try CloudDriveFolderAccess.resolveBookmark(authorized.bookmarkData)
        XCTAssertEqual(resolved.url.resolvingSymlinksInPath().path, writableDir.resolvingSymlinksInPath().path)

        // 2. Symlink pointing to writable directory MUST be rejected
        let symlinkParent = try makeTempDir("probe-symlink-parent")
        let symlinkURL = symlinkParent.appendingPathComponent("alias-folder")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: writableDir)
        do {
            try await CloudDriveFolderAccess.probeFolderReadWriteAsync(at: symlinkURL)
            XCTFail("Expected symlink directory to be rejected by async probe")
        } catch let error as CloudDriveSyncError {
            if case .symlinkDetected = error {
                // expected
            } else {
                XCTFail("Expected symlinkDetected, got \(error)")
            }
            let msgZh = CloudDriveFolderAccess.userFacingFolderErrorMessage(for: error, localeIsZh: true)
            XCTAssertTrue(msgZh.contains("真实文件夹"))
            XCTAssertFalse(msgZh.contains(symlinkURL.path))
        }

        // 3. Regular file (not a directory) MUST be rejected
        let regularFile = writableDir.appendingPathComponent("not-a-dir.txt")
        try Data("hello".utf8).write(to: regularFile)
        do {
            try await CloudDriveFolderAccess.probeFolderReadWriteAsync(at: regularFile)
            XCTFail("Expected regular file to be rejected as notADirectory")
        } catch let error as CloudDriveSyncError {
            if case .notADirectory = error {
                // expected
            } else {
                XCTFail("Expected notADirectory, got \(error)")
            }
        }

        // 4. Read-only directory fails with permission error and non-sensitive error code summary
        let readOnlyDir = try makeTempDir("probe-readonly")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyDir.path)
        }
        do {
            try await CloudDriveFolderAccess.probeFolderReadWriteAsync(at: readOnlyDir)
            XCTFail("Expected read-only directory to fail write probe")
        } catch {
            XCTAssertTrue(CloudDriveFolderAccess.isPermissionError(error))
            let codeSummary = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
            XCTAssertFalse(codeSummary.isEmpty)
            let userMessage = CloudDriveFolderAccess.userFacingFolderErrorMessage(for: error, localeIsZh: true)
            XCTAssertTrue(userMessage.contains(codeSummary))
            XCTAssertFalse(userMessage.contains(readOnlyDir.path))
        }
    }

    // MARK: - 8. Security-Scope Ownership, Non-Atomic Dotfile Fallback & Coordinator Timeout

    func testAuthorizeFolderAsyncRespectsAlreadyAccessingSecurityScopeFlag() async throws {
        let writableDir = try makeTempDir("scope-ownership")
        let counter = ScopeCallCounter()

        // 1. alreadyAccessingSecurityScope == true: MUST NOT call startScope or stopScope early
        let authorizedHeld = try await CloudDriveFolderAccess.authorizeFolderAsyncImpl(
            url: writableDir,
            alreadyAccessingSecurityScope: true,
            startScope: { _ in
                counter.recordStart()
                return true
            },
            stopScope: { _ in
                counter.recordStop()
            }
        )
        XCTAssertFalse(authorizedHeld.bookmarkData.isEmpty)
        XCTAssertEqual(authorizedHeld.displayName, writableDir.lastPathComponent)
        XCTAssertEqual(counter.startCount, 0, "Caller already owns scope; authorizeFolderAsync must not re-acquire")
        XCTAssertEqual(counter.stopCount, 0, "Caller owns scope lifecycle; authorizeFolderAsync must not stop early")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: writableDir.path).isEmpty)

        // Exercise public API overload with alreadyAccessingSecurityScope: true
        let publicAuthorized = try await CloudDriveFolderAccess.authorizeFolderAsync(
            url: writableDir,
            alreadyAccessingSecurityScope: true
        )
        XCTAssertFalse(publicAuthorized.bookmarkData.isEmpty)
        XCTAssertEqual(publicAuthorized.displayName, writableDir.lastPathComponent)

        // 2. alreadyAccessingSecurityScope == false: acquires and releases symmetrically
        let authorizedInternal = try await CloudDriveFolderAccess.authorizeFolderAsyncImpl(
            url: writableDir,
            alreadyAccessingSecurityScope: false,
            startScope: { _ in
                counter.recordStart()
                return true
            },
            stopScope: { _ in
                counter.recordStop()
            }
        )
        XCTAssertFalse(authorizedInternal.bookmarkData.isEmpty)
        XCTAssertEqual(counter.startCount, 1)
        XCTAssertEqual(counter.stopCount, 1)

        // 3. Even when probe fails (symlink), alreadyAccessingSecurityScope == false still balances stopScope
        let symlinkParent = try makeTempDir("scope-symlink-parent")
        let symlinkURL = symlinkParent.appendingPathComponent("evil-folder")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: writableDir)
        do {
            _ = try await CloudDriveFolderAccess.authorizeFolderAsyncImpl(
                url: symlinkURL,
                alreadyAccessingSecurityScope: false,
                startScope: { _ in
                    counter.recordStart()
                    return true
                },
                stopScope: { _ in
                    counter.recordStop()
                }
            )
            XCTFail("Expected symlink to fail authorization")
        } catch let error as CloudDriveSyncError {
            if case .symlinkDetected = error {
                // expected
            } else {
                XCTFail("Expected symlinkDetected, got \(error)")
            }
        }
        XCTAssertEqual(counter.startCount, 2)
        XCTAssertEqual(counter.stopCount, 2)
    }

    func testNonAtomicProbeWriteFallsBackFromDotfileToVisibleTmpAndCleansUp() throws {
        let writableDir = try makeTempDir("probe-dotfile-fallback")
        var attemptedNames: [String] = []

        try CloudDriveFolderAccess.writeAndRemoveProbeFile(in: writableDir) { data, url in
            let name = url.lastPathComponent
            attemptedNames.append(name)
            if name.hasPrefix(".") {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError)
            }
            // Non-atomic direct write (`options: []`)
            try data.write(to: url, options: [])
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }

        XCTAssertEqual(attemptedNames.count, 2, "Should try hidden dotfile first then visible .tmp fallback")
        XCTAssertTrue(attemptedNames[0].hasPrefix(".openhoyi-sync-probe-"))
        XCTAssertTrue(attemptedNames[1].hasPrefix("openhoyi-sync-probe-"))
        XCTAssertTrue(attemptedNames[1].hasSuffix(".tmp"))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: writableDir.path)
        XCTAssertTrue(remaining.isEmpty, "Both hidden and fallback .tmp probe files must be cleaned up immediately")
    }

    func testCoordinatorTimeoutCancelsAndMapsDownloadTimeoutMessage() throws {
        let writableDir = try makeTempDir("probe-timeout")
        let hangingHandle = HangingMockCoordinatorHandle()
        let start = Date()

        do {
            try CloudDriveFolderAccess.coordinateFolderProbe(
                at: writableDir,
                timeoutSeconds: 0.08,
                coordinator: hangingHandle,
                probeOperation: { _, _ in
                    XCTFail("Probe operation should not execute while coordinator is blocked")
                }
            )
            XCTFail("Expected coordinateFolderProbe to time out with CloudDriveSyncError.downloadTimeout")
        } catch let error as CloudDriveSyncError {
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, 1.0, "Timeout must abort promptly instead of hanging")
            if case .downloadTimeout = error {
                // expected
            } else {
                XCTFail("Expected downloadTimeout, got \(error)")
            }
            XCTAssertEqual(hangingHandle.cancelCount, 1, "Timeout must invoke coordinator.cancel()")
            XCTAssertEqual(CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error), "CLOUD_TIMEOUT")

            let zhMessage = CloudDriveFolderAccess.userFacingFolderErrorMessage(for: error, localeIsZh: true)
            XCTAssertTrue(zhMessage.contains("超时"))
            XCTAssertTrue(zhMessage.contains("CLOUD_TIMEOUT"))
            XCTAssertFalse(zhMessage.contains(writableDir.path))

            let enMessage = CloudDriveFolderAccess.userFacingFolderErrorMessage(for: error, localeIsZh: false)
            XCTAssertTrue(enMessage.contains("Timed out"))
            XCTAssertTrue(enMessage.contains("CLOUD_TIMEOUT"))
            XCTAssertFalse(enMessage.contains(writableDir.path))
        }
    }

    func testIsInsideTemporaryDirectoryRejectsTempCopiesAndAcceptsRealFolders() throws {
        let fm = FileManager.default
        let fakeRoot = fm.temporaryDirectory.appendingPathComponent("hoyi-temp-check-\(UUID().uuidString)", isDirectory: true)
        let fakeTemp = fakeRoot.appendingPathComponent("tmp", isDirectory: true)
        let nestedTempCopy = fakeTemp.appendingPathComponent("dropped-copy/Hoyi", isDirectory: true)
        let realDocs = fakeRoot.appendingPathComponent("Documents/Hoyi", isDirectory: true)
        try fm.createDirectory(at: nestedTempCopy, withIntermediateDirectories: true)
        try fm.createDirectory(at: realDocs, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fakeRoot) }

        XCTAssertTrue(CloudDriveFolderAccess.isInsideTemporaryDirectory(fakeTemp, temporaryDirectory: fakeTemp))
        XCTAssertTrue(CloudDriveFolderAccess.isInsideTemporaryDirectory(nestedTempCopy, temporaryDirectory: fakeTemp))
        XCTAssertFalse(CloudDriveFolderAccess.isInsideTemporaryDirectory(realDocs, temporaryDirectory: fakeTemp))
    }

    func testAppDocumentsAutoBackupDirectoryIsolatesLiveAndMock() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-appdocs-isolation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: base)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: base)

        let liveDir = try CloudDriveFolderAccess.appDocumentsAutoBackupDirectory(mode: .live, sandbox: liveSandbox)
        let mockDir = try CloudDriveFolderAccess.appDocumentsAutoBackupDirectory(mode: .mock, sandbox: mockSandbox)

        XCTAssertEqual(liveDir.lastPathComponent, "OpenHOYI-AutoBackups")
        XCTAssertFalse(liveSandbox.contains(liveDir), "Live auto-backup dir must sit outside StorageSandbox to avoid recursive backups")

        XCTAssertEqual(mockDir.lastPathComponent, "auto-backups")
        XCTAssertTrue(mockSandbox.contains(mockDir), "Mock auto-backup dir must remain strictly inside mock-sandbox/")
        XCTAssertFalse(liveSandbox.contains(mockDir))
        XCTAssertNotEqual(liveDir.standardizedFileURL, mockDir.standardizedFileURL)
    }
}

private final class ScopeCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _starts: Int = 0
    private var _stops: Int = 0

    var startCount: Int { lock.withLock { _starts } }
    var stopCount: Int { lock.withLock { _stops } }

    func recordStart() { lock.withLock { _starts += 1 } }
    func recordStop() { lock.withLock { _stops += 1 } }
}

private final class HangingMockCoordinatorHandle: ProbeCoordinatorHandle, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var _cancelCount: Int = 0

    var cancelCount: Int { lock.withLock { _cancelCount } }

    func coordinateWriting(
        at url: URL,
        options: NSFileCoordinator.WritingOptions,
        error outError: NSErrorPointer,
        byAccessor writer: (URL) -> Void
    ) {
        _ = (url, options, writer)
        _ = gate.wait(timeout: .now() + 2.0)
        outError?.pointee = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
    }

    func cancel() {
        lock.withLock { _cancelCount += 1 }
        gate.signal()
    }
}

private final class MockUbiquitousDriver: CloudDriveUbiquitousDriver, @unchecked Sendable {
    private let lock = NSLock()
    private let materializeOnStart: [URL: Data]
    private let stuckURLs: Set<URL>
    private var _requestedDownloads: [URL] = []

    var requestedDownloads: [URL] {
        lock.withLock { _requestedDownloads }
    }

    init(materializeOnStart: [URL: Data], stuckURLs: Set<URL>) {
        self.materializeOnStart = materializeOnStart
        self.stuckURLs = stuckURLs
    }

    func isDownloaded(at logicalURL: URL) -> Bool {
        let std = logicalURL.standardizedFileURL
        if stuckURLs.contains(std) { return false }
        return FileManager.default.fileExists(atPath: std.path)
    }

    func startDownloading(at logicalURL: URL) throws {
        let std = logicalURL.standardizedFileURL
        lock.withLock {
            _requestedDownloads.append(std)
        }
        if let bytes = materializeOnStart[std] {
            try bytes.write(to: std, options: .atomic)
            let placeholder = CloudDrivePlaceholderCodec.placeholderURL(for: std)
            try? FileManager.default.removeItem(at: placeholder)
        }
    }
}
