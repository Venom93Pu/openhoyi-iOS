import CryptoKit
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiData
import HoyiSession

@Suite("ShotMediaStore")
struct ShotMediaStoreTests {
    private func makeTempDir(prefix: String = "shot-media-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private func writeClipData(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test("Sandbox prepares shot_media with 0o700, backup exclusion, symlink rejection, and backup/sync isolation")
    func testSandboxBackupExclusionAndIsolation() async throws {
        let base = try makeTempDir(prefix: "shot-media-sandbox")
        defer { try? FileManager.default.removeItem(at: base) }

        let live = StorageSandbox(mode: .live, baseDirectory: base)
        let mock = StorageSandbox(mode: .mock, baseDirectory: base)

        #expect(live.shotMediaDirectory == live.rootDirectory.appendingPathComponent("shot_media", isDirectory: true))
        #expect(mock.shotMediaDirectory == mock.rootDirectory.appendingPathComponent("shot_media", isDirectory: true))
        #expect(live.shotMediaDirectory.path != mock.shotMediaDirectory.path)
        #expect(live.allSubdirectories.contains(live.shotMediaDirectory))
        #expect(mock.allSubdirectories.contains(mock.shotMediaDirectory))
        #expect(live.contains(live.shotMediaDirectory))
        #expect(!live.contains(mock.shotMediaDirectory))
        #expect(!mock.contains(live.shotMediaDirectory))

        try live.prepareDirectories()
        try mock.prepareDirectories()

        for sandbox in [live, mock] {
            var st = stat()
            #expect(lstat(sandbox.shotMediaDirectory.path, &st) == 0)
            #expect((st.st_mode & S_IFMT) == S_IFDIR)
            #expect((st.st_mode & 0o777) == 0o700)

            let values = try sandbox.shotMediaDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true)
        }

        // Relaxed permissions must be tightened back to 0o700 on prepareDirectories.
        #expect(chmod(mock.shotMediaDirectory.path, 0o755) == 0)
        try mock.prepareDirectories()
        var tightenedStat = stat()
        #expect(lstat(mock.shotMediaDirectory.path, &tightenedStat) == 0)
        #expect((tightenedStat.st_mode & 0o777) == 0o700)
        #expect(try mock.shotMediaDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // Symlink at shot_media/ must be rejected cleanly by StorageSandbox.
        let symlinkBase = try makeTempDir(prefix: "shot-media-symlink")
        defer { try? FileManager.default.removeItem(at: symlinkBase) }
        let symlinkSandbox = StorageSandbox(mode: .mock, baseDirectory: symlinkBase)
        try FileManager.default.createDirectory(at: symlinkSandbox.rootDirectory, withIntermediateDirectories: true)
        let outsideTarget = try makeTempDir(prefix: "shot-media-outside")
        defer { try? FileManager.default.removeItem(at: outsideTarget) }
        try FileManager.default.createSymbolicLink(at: symlinkSandbox.shotMediaDirectory, withDestinationURL: outsideTarget)

        #expect(throws: StorageSandboxError.symlinkPath(symlinkSandbox.shotMediaDirectory.path)) {
            try symlinkSandbox.prepareDirectories()
        }

        // Backup ZIP allowlist and LAN full-sync allowlist must strictly exclude shot_media/.
        #expect(AppBackupSpec.isAllowedArchivePath("shot_media/shot_1.mp4") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("files/shot_media/shot_1.mp4") == false)
        #expect(LanFullSyncPathValidator.isAllowed("shot_media/shot_1.mp4") == false)
        #expect(LanFullSyncPathValidator.isAllowed("shot_media/shot_1.media.json") == false)

        // End-to-end AppBackupEngine export & restore must neither export nor overwrite shot_media/.
        let srcStore = ShotMediaStore(sandbox: live)
        let srcClipTmp = base.appendingPathComponent("src.mp4")
        try writeClipData(Data(repeating: 0xAA, count: 512), to: srcClipTmp)
        _ = try await srcStore.saveClip(
            record: .fixture(shotId: "shot_backup_src", createdAtMs: 1_000, sizeBytes: 512),
            sourceVideoURL: srcClipTmp
        )

        let archiveURL = live.exportsDirectory.appendingPathComponent("shot-media-isolation.zip")
        let exportEngine = AppBackupEngine(sandbox: live)
        let manifest = try await exportEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "live"),
            to: archiveURL
        )
        #expect(manifest.entries.allSatisfy { !$0.path.contains("shot_media") && !$0.path.hasSuffix(".mp4") })

        let dstBase = try makeTempDir(prefix: "shot-media-dst")
        defer { try? FileManager.default.removeItem(at: dstBase) }
        let dstSandbox = StorageSandbox(mode: .live, baseDirectory: dstBase)
        try dstSandbox.prepareDirectories()
        let dstStore = ShotMediaStore(sandbox: dstSandbox)
        let dstClipTmp = dstBase.appendingPathComponent("dst.mp4")
        try writeClipData(Data(repeating: 0xBB, count: 256), to: dstClipTmp)
        _ = try await dstStore.saveClip(
            record: .fixture(shotId: "shot_backup_dst", createdAtMs: 2_000, sizeBytes: 256),
            sourceVideoURL: dstClipTmp
        )

        let restoreEngine = AppBackupEngine(sandbox: dstSandbox)
        _ = try await restoreEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)

        try await dstStore.reload()
        #expect(await dstStore.record(forShotId: "shot_backup_dst") != nil)
        #expect(await dstStore.record(forShotId: "shot_backup_src") == nil)
    }

    @Test("Rolling cache evicts oldest unpinned clips beyond count and byte quota while sparing pinned clips")
    func testRollingEvictionCountAndBytes() async throws {
        let base = try makeTempDir(prefix: "shot-media-rolling")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()

        // 1. Count + byte cap eviction
        let store = ShotMediaStore(sandbox: sandbox, quota: ShotMediaQuota(maxClipCount: 2, maxTotalBytes: 2_000))
        for i in 1...3 {
            let tmp = base.appendingPathComponent("clip\(i).mp4")
            try writeClipData(Data(repeating: UInt8(i), count: 800), to: tmp)
            _ = try await store.saveClip(
                record: ShotMediaRecord.fixture(shotId: "shot_\(i)", createdAtMs: Int64(i * 1_000), sizeBytes: 800),
                sourceVideoURL: tmp
            )
            if i == 1, let sheetURL = store.keyframeSheetURL(forShotId: "shot_1") {
                #expect(DurableFileStore.writeAtomicDurable(data: Data([0xFF, 0xD8, 0xFF]), to: sheetURL))
            }
        }
        let ids = await store.allRecords().map(\.shotId)
        #expect(ids == ["shot_3", "shot_2"])
        #expect(await store.record(forShotId: "shot_1") == nil)
        #expect(!FileManager.default.fileExists(atPath: sandbox.shotMediaDirectory.appendingPathComponent("shot_1.mp4").path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.shotMediaDirectory.appendingPathComponent("shot_1.media.json").path))
        if let sheetURL = store.keyframeSheetURL(forShotId: "shot_1") {
            #expect(!FileManager.default.fileExists(atPath: sheetURL.path))
        }

        // 2. Byte-only eviction (count allows 10, bytes allows 1_800) with oldest clip pinned
        let byteBase = try makeTempDir(prefix: "shot-media-bytes")
        defer { try? FileManager.default.removeItem(at: byteBase) }
        let byteSandbox = StorageSandbox(mode: .live, baseDirectory: byteBase)
        try byteSandbox.prepareDirectories()
        let byteStore = ShotMediaStore(sandbox: byteSandbox, quota: ShotMediaQuota(maxClipCount: 10, maxTotalBytes: 1_800))

        for i in 1...3 {
            let tmp = byteBase.appendingPathComponent("b\(i).mp4")
            try writeClipData(Data(repeating: UInt8(i + 10), count: 700), to: tmp)
            _ = try await byteStore.saveClip(
                record: .fixture(shotId: "byte_\(i)", createdAtMs: Int64(i * 1_000), sizeBytes: 700),
                sourceVideoURL: tmp
            )
            if i == 1 {
                _ = try await byteStore.setPinned(true, forShotId: "byte_1")
            }
        }
        // byte_1 (pinned, 700) + byte_3 (newest, 700) = 1400 <= 1800; byte_2 (oldest unpinned) must be evicted!
        let remaining = await byteStore.allRecords().map(\.shotId)
        #expect(remaining == ["byte_3", "byte_1"])
        #expect(await byteStore.record(forShotId: "byte_2") == nil)
        let usage = await byteStore.storageUsage()
        #expect(usage.totalBytes == 1_400)
        #expect(usage.pinnedBytes == 700)
        #expect(usage.unpinnedBytes == 700)
        #expect(usage.pinnedClipCount == 1)
    }

    @Test("Review Focus #5: Pin budget guard rejects overflow and orphan reconciliation reclaims expired pinned clips")
    func testPinBudgetGuardAndOrphanPinnedReconciliation() async throws {
        let base = try makeTempDir(prefix: "shot-media-review5")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox, quota: ShotMediaQuota(maxClipCount: 10, maxTotalBytes: 1_500))

        let tmp1 = base.appendingPathComponent("a.mp4")
        let tmp2 = base.appendingPathComponent("b.mp4")
        try writeClipData(Data(repeating: 1, count: 900), to: tmp1)
        try writeClipData(Data(repeating: 2, count: 900), to: tmp2)

        _ = try await store.saveClip(record: .fixture(shotId: "shot_a", createdAtMs: 1_000, sizeBytes: 900), sourceVideoURL: tmp1)
        _ = try await store.setPinned(true, forShotId: "shot_a")
        // Seed a cached keyframe for shot_a to confirm reconcile sweeps keyframes too.
        if let sheetA = store.keyframeSheetURL(forShotId: "shot_a") {
            #expect(DurableFileStore.writeAtomicDurable(data: Data([1, 2, 3]), to: sheetA))
        }

        _ = try await store.saveClip(record: .fixture(shotId: "shot_b", createdAtMs: 2_000, sizeBytes: 900), sourceVideoURL: tmp2)

        await #expect(throws: ShotMediaStoreError.pinBudgetExceeded) {
            try await store.setPinned(true, forShotId: "shot_b")
        }

        // Plant an untracked orphan .mp4 + orphan keyframe directly on disk (e.g. crash leftover).
        let orphanMp4 = sandbox.shotMediaDirectory.appendingPathComponent("orphan_99.mp4")
        try writeClipData(Data(repeating: 9, count: 300), to: orphanMp4)
        if let orphanSheet = store.keyframeSheetURL(forShotId: "orphan_99") {
            #expect(DurableFileStore.writeAtomicDurable(data: Data([4, 5, 6]), to: orphanSheet))
        }

        // Reconcile after 30-day ShotHistoryStore trim drops shot_a (pinned!) and orphan_99.
        let removed = try await store.reconcile(survivingShotIds: ["shot_b"])
        #expect(removed == 2)
        #expect(await store.record(forShotId: "shot_a") == nil)
        #expect(FileManager.default.fileExists(atPath: sandbox.shotMediaDirectory.appendingPathComponent("shot_a.mp4").path) == false)
        #expect(FileManager.default.fileExists(atPath: sandbox.shotMediaDirectory.appendingPathComponent("shot_a.media.json").path) == false)
        if let sheetA = store.keyframeSheetURL(forShotId: "shot_a") {
            #expect(FileManager.default.fileExists(atPath: sheetA.path) == false)
        }
        #expect(FileManager.default.fileExists(atPath: orphanMp4.path) == false)
        if let orphanSheet = store.keyframeSheetURL(forShotId: "orphan_99") {
            #expect(FileManager.default.fileExists(atPath: orphanSheet.path) == false)
        }

        // With shot_a reclaimed, pinning shot_b now fits within 1_500 bytes and succeeds.
        let pinnedB = try await store.setPinned(true, forShotId: "shot_b")
        #expect(pinnedB.pinned == true)

        // Also enforce clip count pin budget cap.
        let countBase = try makeTempDir(prefix: "shot-media-pin-count")
        defer { try? FileManager.default.removeItem(at: countBase) }
        let countSandbox = StorageSandbox(mode: .live, baseDirectory: countBase)
        try countSandbox.prepareDirectories()
        let countStore = ShotMediaStore(sandbox: countSandbox, quota: ShotMediaQuota(maxClipCount: 1, maxTotalBytes: 100_000))
        _ = try await countStore.saveClip(record: .fixture(shotId: "c1", createdAtMs: 1_000, sizeBytes: 100), sourceVideoURL: tmp1)
        _ = try await countStore.setPinned(true, forShotId: "c1")
        _ = try await countStore.saveClip(record: .fixture(shotId: "c2", createdAtMs: 2_000, sizeBytes: 100), sourceVideoURL: tmp2)
        await #expect(throws: ShotMediaStoreError.pinBudgetExceeded) {
            try await countStore.setPinned(true, forShotId: "c2")
        }
    }

    @Test("Manual offset persists adjustment, invalidates keyframe cache for that shot only, and marks calibrated")
    func testManualOffsetInvalidatesKeyframeCacheAndMarksCalibrated() async throws {
        let base = try makeTempDir(prefix: "shot-media-offset")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox)

        let tmp1 = base.appendingPathComponent("u1.mp4")
        let tmp2 = base.appendingPathComponent("u2.mp4")
        try writeClipData(Data(repeating: 0x11, count: 400), to: tmp1)
        try writeClipData(Data(repeating: 0x22, count: 400), to: tmp2)

        _ = try await store.saveClip(
            record: .fixture(shotId: "shot_u1", createdAtMs: 1_000, sizeBytes: 400, calibrationState: .uncalibrated),
            sourceVideoURL: tmp1
        )
        _ = try await store.saveClip(
            record: .fixture(shotId: "shot_u10", createdAtMs: 2_000, sizeBytes: 400, calibrationState: .calibrated),
            sourceVideoURL: tmp2
        )

        let u1Sheet = try #require(store.keyframeSheetURL(forShotId: "shot_u1"))
        let u1Detail0 = try #require(store.keyframeDetailURL(forShotId: "shot_u1", index: 0))
        let u1Detail1 = try #require(store.keyframeDetailURL(forShotId: "shot_u1", index: 1))
        let u10Sheet = try #require(store.keyframeSheetURL(forShotId: "shot_u10"))

        #expect(DurableFileStore.writeAtomicDurable(data: Data([1]), to: u1Sheet))
        #expect(DurableFileStore.writeAtomicDurable(data: Data([2]), to: u1Detail0))
        #expect(DurableFileStore.writeAtomicDurable(data: Data([3]), to: u1Detail1))
        #expect(DurableFileStore.writeAtomicDurable(data: Data([4]), to: u10Sheet))

        // First nudge without marking calibrated: offset updates, cache invalidates, stays uncalibrated.
        let nudged = try await store.updateManualOffset(adjustMs: -500, markCalibrated: false, forShotId: "shot_u1")
        #expect(nudged.manualOffsetAdjustMs == -500)
        #expect(nudged.effectiveVideoStartOffsetMs == nudged.videoStartOffsetMs - 500)
        #expect(nudged.calibrationState == .uncalibrated)
        #expect(!FileManager.default.fileExists(atPath: u1Sheet.path))
        #expect(!FileManager.default.fileExists(atPath: u1Detail0.path))
        #expect(!FileManager.default.fileExists(atPath: u1Detail1.path))
        #expect(FileManager.default.fileExists(atPath: u10Sheet.path))

        // Re-create cache and confirm calibration.
        #expect(DurableFileStore.writeAtomicDurable(data: Data([9]), to: u1Sheet))
        let confirmed = try await store.updateManualOffset(adjustMs: 500, markCalibrated: true, forShotId: "shot_u1")
        #expect(confirmed.manualOffsetAdjustMs == 500)
        #expect(confirmed.calibrationState == .calibrated)
        #expect(!FileManager.default.fileExists(atPath: u1Sheet.path))

        // Verify persistence across fresh store instance.
        let reloadedStore = ShotMediaStore(sandbox: sandbox)
        let persisted = try #require(await reloadedStore.record(forShotId: "shot_u1"))
        #expect(persisted.manualOffsetAdjustMs == 500)
        #expect(persisted.calibrationState == .calibrated)
    }

    @Test("Pending download upgrade, SHA-256 verification, deleteMedia, pruneUnpinnedNow, and updateQuota")
    func testPendingUpgradeDeletePruneAndQuotaUpdate() async throws {
        let base = try makeTempDir(prefix: "shot-media-lifecycle")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox, quota: ShotMediaQuota(maxClipCount: 5, maxTotalBytes: 10_000))

        let pending = ShotMediaRecord(
            shotId: "shot_remote_1",
            clipId: "clip-r1",
            sourceKind: .iphoneCompanion,
            sourceDisplayName: "iPhone Cam",
            createdAtMs: 1_000,
            durationMs: 32_000,
            videoStartOffsetMs: 120,
            calibrationState: .calibrated,
            calibrationRttMs: 28,
            width: 1280,
            height: 720,
            fps: 30,
            sizeBytes: 0,
            sha256: "",
            pinned: false,
            transferState: .pendingDownload,
            remotePeerId: "peer-1",
            remoteClipId: "clip-r1"
        )
        let savedPending = try await store.savePendingRecord(pending)
        #expect(savedPending.transferState == .pendingDownload)
        let usageBefore = await store.storageUsage()
        #expect(usageBefore.pendingClipCount == 1)
        #expect(usageBefore.readyClipCount == 0)
        #expect(usageBefore.totalBytes == 0)

        // Upgrade pending record to ready clip via saveClip.
        let payload = Data((0..<1_024).map { UInt8($0 & 0xFF) })
        let clipTmp = base.appendingPathComponent("remote1.mp4")
        try writeClipData(payload, to: clipTmp)
        let upgraded = try await store.saveClip(record: savedPending, sourceVideoURL: clipTmp)
        #expect(upgraded.transferState == .ready)
        #expect(upgraded.sizeBytes == 1_024)
        #expect(upgraded.sha256 == sha256Hex(payload))

        // Add two more ready clips, pin the first one, then shrink quota and prune.
        let tmp2 = base.appendingPathComponent("clip2.mp4")
        let tmp3 = base.appendingPathComponent("clip3.mp4")
        try writeClipData(Data(repeating: 0x33, count: 1_000), to: tmp2)
        try writeClipData(Data(repeating: 0x44, count: 1_000), to: tmp3)
        _ = try await store.setPinned(true, forShotId: "shot_remote_1")
        _ = try await store.saveClip(record: .fixture(shotId: "shot_2", createdAtMs: 2_000, sizeBytes: 1_000), sourceVideoURL: tmp2)
        _ = try await store.saveClip(record: .fixture(shotId: "shot_3", createdAtMs: 3_000, sizeBytes: 1_000), sourceVideoURL: tmp3)

        // Shrink quota to maxClipCount: 2 -> oldest unpinned (shot_2) evicted immediately.
        try await store.updateQuota(ShotMediaQuota(maxClipCount: 2, maxTotalBytes: 10_000))
        #expect(await store.record(forShotId: "shot_2") == nil)
        #expect(await store.record(forShotId: "shot_remote_1") != nil)
        #expect(await store.record(forShotId: "shot_3") != nil)

        // Prune unpinned now -> deletes shot_3, keeps pinned shot_remote_1.
        let pruned = try await store.pruneUnpinnedNow()
        #expect(pruned == 1)
        #expect(await store.record(forShotId: "shot_3") == nil)
        #expect(await store.record(forShotId: "shot_remote_1") != nil)

        // Delete remaining shot explicitly.
        try await store.deleteMedia(forShotId: "shot_remote_1")
        #expect(await store.record(forShotId: "shot_remote_1") == nil)
        // Idempotent delete on missing valid shotId.
        try await store.deleteMedia(forShotId: "shot_remote_1")
    }

    @Test("Invalid shotId and symlink attacks are rejected across all operations")
    func testInvalidShotIdAndSymlinkRejection() async throws {
        let base = try makeTempDir(prefix: "shot-media-security")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox)

        let badIds = ["", "../escape", "a/b", "shot with spaces", String(repeating: "a", count: 81)]
        let validTmp = base.appendingPathComponent("valid.mp4")
        try writeClipData(Data([1, 2, 3, 4]), to: validTmp)

        for badId in badIds {
            #expect(store.videoFileURL(forShotId: badId) == nil)
            #expect(store.keyframeSheetURL(forShotId: badId) == nil)
            #expect(store.keyframeDetailURL(forShotId: badId, index: 0) == nil)
            await #expect(throws: ShotMediaStoreError.invalidShotId(badId)) {
                try await store.saveClip(record: .fixture(shotId: badId, createdAtMs: 1_000, sizeBytes: 4), sourceVideoURL: validTmp)
            }
            await #expect(throws: ShotMediaStoreError.invalidShotId(badId)) {
                try await store.savePendingRecord(.fixture(shotId: badId, createdAtMs: 1_000, sizeBytes: 0, transferState: .pendingDownload))
            }
            await #expect(throws: ShotMediaStoreError.invalidShotId(badId)) {
                try await store.setPinned(true, forShotId: badId)
            }
            await #expect(throws: ShotMediaStoreError.invalidShotId(badId)) {
                try await store.updateManualOffset(adjustMs: 100, markCalibrated: true, forShotId: badId)
            }
            await #expect(throws: ShotMediaStoreError.invalidShotId(badId)) {
                try await store.deleteMedia(forShotId: badId)
            }
        }
        #expect(store.keyframeDetailURL(forShotId: "shot_ok", index: -1) == nil)

        // Symlink source video MUST be rejected.
        let symlinkSource = base.appendingPathComponent("link-source.mp4")
        try FileManager.default.createSymbolicLink(at: symlinkSource, withDestinationURL: validTmp)
        await #expect(throws: ShotMediaStoreError.symlinkDetected("link-source.mp4")) {
            try await store.saveClip(record: .fixture(shotId: "shot_sym_src", createdAtMs: 1_000, sizeBytes: 4), sourceVideoURL: symlinkSource)
        }

        // Symlink planted at destination <shotId>.mp4 MUST be rejected.
        let plantedDest = sandbox.shotMediaDirectory.appendingPathComponent("shot_sym_dst.mp4")
        try FileManager.default.createSymbolicLink(at: plantedDest, withDestinationURL: validTmp)
        #expect(store.videoFileURL(forShotId: "shot_sym_dst") == nil)
        await #expect(throws: ShotMediaStoreError.symlinkDetected("shot_sym_dst.mp4")) {
            try await store.saveClip(record: .fixture(shotId: "shot_sym_dst", createdAtMs: 1_000, sizeBytes: 4), sourceVideoURL: validTmp)
        }

        // Symlink planted at keyframes/ MUST be rejected across path queries, saves, and reconcile.
        let kfBase = try makeTempDir(prefix: "shot-media-kf-symlink")
        defer { try? FileManager.default.removeItem(at: kfBase) }
        let kfSandbox = StorageSandbox(mode: .live, baseDirectory: kfBase)
        try kfSandbox.prepareDirectories()
        let outsideDir = try makeTempDir(prefix: "shot-media-outside-kf")
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        let kfStore = ShotMediaStore(sandbox: kfSandbox)
        try FileManager.default.createSymbolicLink(at: kfStore.keyframesDirectory, withDestinationURL: outsideDir)
        #expect(kfStore.keyframeSheetURL(forShotId: "shot_kf") == nil)
        #expect(kfStore.keyframeDetailURL(forShotId: "shot_kf", index: 0) == nil)
        await #expect(throws: ShotMediaStoreError.symlinkDetected("keyframes")) {
            try await kfStore.saveClip(record: .fixture(shotId: "shot_kf", createdAtMs: 1_000, sizeBytes: 4), sourceVideoURL: validTmp)
        }
        await #expect(throws: ShotMediaStoreError.symlinkDetected("keyframes")) {
            _ = try await kfStore.reconcile(survivingShotIds: [])
        }
    }

    @Test("ShotMediaRecord legacy decoding defaults rotation to 0, updateDisplayRotation persists & clears keyframes")
    func testDisplayRotationPersistenceAndLegacyDecode() async throws {
        // Legacy JSON omitting `displayRotationDegrees` must decode cleanly to 0.
        let legacyJSON = #"""
        {
          "schemaVersion": 1,
          "shotId": "shot_legacy_rot",
          "clipId": "clip_legacy_rot",
          "sourceKind": "iphone_companion",
          "sourceDisplayName": "OpenHOYI iPhone",
          "createdAtMs": 1000,
          "durationMs": 29800,
          "videoStartOffsetMs": 0,
          "manualOffsetAdjustMs": 0,
          "calibrationState": "calibrated",
          "width": 1080,
          "height": 1920,
          "fps": 30,
          "sizeBytes": 1024,
          "sha256": "abc",
          "pinned": false,
          "transferState": "ready"
        }
        """#
        let decoded = try JSONDecoder().decode(ShotMediaRecord.self, from: Data(legacyJSON.utf8))
        #expect(decoded.displayRotationDegrees == 0)
        #expect(decoded.effectiveDisplayDimensions.width == 1080)
        #expect(decoded.effectiveDisplayDimensions.height == 1920)

        let base = try makeTempDir(prefix: "shot-media-rot")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox)

        let tmpVideo = base.appendingPathComponent("sideways.mp4")
        try writeClipData(Data(repeating: 0x5A, count: 256), to: tmpVideo)
        _ = try await store.saveClip(
            record: ShotMediaRecord(
                shotId: "shot_rot_1",
                clipId: "clip_rot_1",
                sourceKind: .iphoneCompanion,
                sourceDisplayName: "OpenHOYI iPhone",
                createdAtMs: 2_000,
                durationMs: 29_800,
                videoStartOffsetMs: 0,
                width: 1080,
                height: 1920,
                fps: 30,
                sizeBytes: 256,
                sha256: ""
            ),
            sourceVideoURL: tmpVideo
        )

        // Plant cached keyframe sheet to verify rotation invalidates derived cache.
        try FileManager.default.createDirectory(at: store.keyframesDirectory, withIntermediateDirectories: true)
        let sheetURL = try #require(store.keyframeSheetURL(forShotId: "shot_rot_1"))
        try Data([0xFF, 0xD8, 0xFF]).write(to: sheetURL)
        #expect(FileManager.default.fileExists(atPath: sheetURL.path))

        let rotated90 = try await store.updateDisplayRotation(degrees: 90, forShotId: "shot_rot_1")
        #expect(rotated90.displayRotationDegrees == 90)
        #expect(rotated90.effectiveDisplayDimensions.width == 1920)
        #expect(rotated90.effectiveDisplayDimensions.height == 1080)
        #expect(!FileManager.default.fileExists(atPath: sheetURL.path))

        // Negative / full-circle values normalize cleanly and survive disk reload.
        let rotated270 = try await store.updateDisplayRotation(degrees: -90, forShotId: "shot_rot_1")
        #expect(rotated270.displayRotationDegrees == 270)
        try await store.reload()
        let reloaded = try #require(await store.record(forShotId: "shot_rot_1"))
        #expect(reloaded.displayRotationDegrees == 270)
        #expect(reloaded.effectiveDisplayDimensions.width == 1920)
        #expect(reloaded.effectiveDisplayDimensions.height == 1080)
    }

    @Test("ShotCameraRotationLockPolicy locks orientation during active recording and applies deferred angle on stop")
    func testCameraRotationLockPolicy() {
        var policy = ShotCameraRotationLockPolicy(initialCaptureAngle: 90)
        #expect(policy.appliedCaptureAngle == 90)
        #expect(policy.isRecording == false)

        // Idle rotation updates immediately (e.g. rotating iPhone into landscape before recording).
        #expect(policy.updateObservedHorizonAngle(0) == 0)
        #expect(policy.appliedCaptureAngle == 0)

        // Starting recording freezes capture rotation at latest horizon angle.
        let locked = policy.beginRecording(currentObservedAngle: 180)
        #expect(locked == 180)
        #expect(policy.isRecording == true)
        #expect(policy.appliedCaptureAngle == 180)

        // Rotating phone mid-shot MUST NOT mutate active capture angle (protects AVAssetWriter dimensions).
        #expect(policy.updateObservedHorizonAngle(90) == nil)
        #expect(policy.appliedCaptureAngle == 180)
        #expect(policy.pendingCaptureAngle == 90)

        // Ending recording unlocks and returns deferred angle to apply next.
        #expect(policy.endRecording() == 90)
        #expect(policy.isRecording == false)
        #expect(policy.appliedCaptureAngle == 90)
        #expect(policy.pendingCaptureAngle == nil)

        // External UVC cameras always default to 0° landscape fallback.
        #expect(ShotCameraRotationLockPolicy.fallbackCaptureAngle(interfaceOrientationRaw: 1, isExternalUVC: true) == 0)
        #expect(ShotCameraRotationLockPolicy.fallbackCaptureAngle(interfaceOrientationRaw: 4, isExternalUVC: false) == 0)
        #expect(ShotCameraRotationLockPolicy.fallbackCaptureAngle(interfaceOrientationRaw: 3, isExternalUVC: false) == 180)
        #expect(ShotCameraRotationLockPolicy.fallbackCaptureAngle(interfaceOrientationRaw: 1, isExternalUVC: false) == 90)
    }

    @Test("ShotVideoAutoAligner recovers sub-second offset on scale & no-scale shots and honestly rejects shake or static frames")
    func testVisualAutoAlignerRecoversSubSecondOffsetAndRejectsShakeAndStatic() {
        // 1. Build realistic 28s espresso telemetry with scale (first drip ~6.0s, pump stop ~25.0s).
        var scaledPoints: [ShotPoint] = []
        var unscaledPoints: [ShotPoint] = []
        var weightG = 0.0
        for step in 0...280 {
            let tMs = Int64(step * 100)
            let tSec = Double(tMs) / 1_000.0
            let brewing = tSec <= 25.0
            let pressureBar: Double
            let machineFlow: Double
            let scaleFlow: Double
            if tSec < 4.0 {
                pressureBar = 2.0
                machineFlow = 2.5
                scaleFlow = 0.0
            } else if tSec < 6.0 {
                pressureBar = 2.0 + (tSec - 4.0) * 3.5
                machineFlow = 1.6
                scaleFlow = 0.0
            } else if tSec <= 25.0 {
                pressureBar = 9.0 - max(0, (tSec - 18.0) * 0.35)
                machineFlow = 1.9
                // Modulated flow profile (ramp -> steady -> slight acceleration) for sharp unique NCC peak
                let ramp = min(1.0, (tSec - 6.0) / 2.2)
                scaleFlow = ramp * (1.55 + 0.35 * sin((tSec - 6.0) * 0.45))
            } else if tSec <= 26.2 {
                pressureBar = max(0.0, 6.0 - (tSec - 25.0) * 5.0)
                machineFlow = 0.0
                scaleFlow = max(0.0, 1.4 * (1.0 - (tSec - 25.0) / 1.2))
            } else {
                pressureBar = 0.0
                machineFlow = 0.0
                scaleFlow = 0.0
            }
            weightG += scaleFlow * 0.1
            scaledPoints.append(
                ShotPoint(
                    elapsedMs: tMs,
                    pressureTenthsBar: Int((pressureBar * 10.0).rounded()),
                    machineFlowTenthsMlPerSecond: Int((machineFlow * 10.0).rounded()),
                    waterTenthsMl: Int((tSec * 20.0).rounded()),
                    temperatureHundredthsC: 9_300,
                    weightHundredthsGram: Int((weightG * 100.0).rounded()),
                    scaleFlowHundredths: Int((scaleFlow * 100.0).rounded()),
                    brewing: brewing,
                    beverageHundredthsGram: Int((weightG * 100.0).rounded())
                )
            )
            unscaledPoints.append(
                ShotPoint(
                    elapsedMs: tMs,
                    pressureTenthsBar: Int((pressureBar * 10.0).rounded()),
                    machineFlowTenthsMlPerSecond: Int((machineFlow * 10.0).rounded()),
                    waterTenthsMl: Int((tSec * 20.0).rounded()),
                    temperatureHundredthsC: 9_300,
                    weightHundredthsGram: nil,
                    scaleFlowHundredths: nil,
                    brewing: brewing,
                    beverageHundredthsGram: nil
                )
            )
        }

        // Helper: generate visual activity series shifted so true videoStartOffsetMs = baseline + trueDeltaMs.
        func makeVisual(baselineOffsetMs: Int64, trueDeltaMs: Int64, borderShakeMultiplier: Double = 0.04) -> [ShotVideoActivitySample] {
            let effectiveTrueOffset = baselineOffsetMs + trueDeltaMs
            var out: [ShotVideoActivitySample] = []
            for k in 0...290 {
                let vMs = Int64(k * 100)
                // Basket stream leaves 200ms before scale registers flow, matching ShotVideoAutoAligner.physicalDropFlightLeadMs.
                let shotMs = vMs + effectiveTrueOffset + ShotVideoAutoAligner.physicalDropFlightLeadMs
                let shotSec = Double(shotMs) / 1_000.0
                let energy: Double
                let warm: Double
                if shotSec >= 6.0 && shotSec <= 25.0 {
                    let ramp = min(1.0, (shotSec - 6.0) / 2.2)
                    energy = 0.01 + 0.14 * ramp * (1.55 + 0.35 * sin((shotSec - 6.0) * 0.45)) / 1.9
                    warm = 0.05 + 0.20 * ramp
                } else if shotSec > 25.0 && shotSec <= 26.2 {
                    let decay = max(0.0, 1.0 - (shotSec - 25.0) / 1.2)
                    energy = 0.01 + 0.10 * decay
                    warm = 0.05 + 0.12 * decay
                } else {
                    energy = 0.008
                    warm = 0.01
                }
                out.append(
                    ShotVideoActivitySample(
                        timeMs: vMs,
                        centerMotionEnergy: energy,
                        borderMotionEnergy: energy * borderShakeMultiplier,
                        warmDarkDelta: warm
                    )
                )
            }
            return out
        }

        // 2. Scale shot with +650ms true shift -> MUST recover within ±100ms with high confidence.
        let visualScaled = makeVisual(baselineOffsetMs: 300, trueDeltaMs: 650)
        let estScaled = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: visualScaled,
            telemetryPoints: scaledPoints,
            baselineOffsetMs: 300,
            clipDurationMs: 29_000,
            shotDurationMs: 28_000
        )
        #expect(estScaled.signalSource == .beverageFlow)
        #expect(estScaled.confidence == .high)
        #expect(abs(estScaled.suggestedDeltaMs - 650) <= 100)
        #expect(estScaled.isEligibleForAutomaticApply == true)

        // 3. No-scale fallback (pressure × flow envelope) recovers -450ms offset cleanly.
        var visualNoScale: [ShotVideoActivitySample] = []
        for k in 0...290 {
            let vMs = Int64(k * 100)
            let shotSec = Double(vMs + 400 - 450) / 1_000.0
            let active: Double
            if shotSec >= 0.0 && shotSec < 4.0 {
                active = 0.055
            } else if shotSec >= 4.0 && shotSec < 6.0 {
                active = 0.055 + (shotSec - 4.0) / 2.0 * 0.125
            } else if shotSec >= 6.0 && shotSec <= 25.0 {
                active = 0.18
            } else if shotSec > 25.0 && shotSec <= 25.6 {
                active = 0.008 + 0.172 * max(0.0, 1.0 - (shotSec - 25.0) / 0.6)
            } else {
                active = 0.008
            }
            visualNoScale.append(
                ShotVideoActivitySample(timeMs: vMs, centerMotionEnergy: active, borderMotionEnergy: 0.003, warmDarkDelta: active)
            )
        }
        let estNoScale = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: visualNoScale,
            telemetryPoints: unscaledPoints,
            baselineOffsetMs: 400,
            clipDurationMs: 29_000,
            shotDurationMs: 28_000
        )
        #expect(estNoScale.signalSource == .pressureFlow)
        #expect(estNoScale.isApplicableByUserAction == true)
        #expect(abs(estNoScale.suggestedDeltaMs - (-450)) <= 100)

        // 4. Whole-frame camera shake (borderMotion >= centerMotion) -> honest .low confidence & 0 delta.
        let visualShaky = makeVisual(baselineOffsetMs: 300, trueDeltaMs: 650, borderShakeMultiplier: 1.05)
        let estShaky = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: visualShaky,
            telemetryPoints: scaledPoints,
            baselineOffsetMs: 300,
            clipDurationMs: 29_000,
            shotDurationMs: 28_000
        )
        #expect(estShaky.confidence == .low)
        #expect(estShaky.suggestedDeltaMs == 0)
        #expect(estShaky.isEligibleForAutomaticApply == false)

        // 5. Flat static / covered lens -> honest .insufficientSignal & 0 delta.
        let visualStatic = (0...200).map {
            ShotVideoActivitySample(timeMs: Int64($0 * 100), centerMotionEnergy: 0.002, borderMotionEnergy: 0.001, warmDarkDelta: 0.001)
        }
        let estStatic = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: visualStatic,
            telemetryPoints: scaledPoints,
            baselineOffsetMs: 300,
            clipDurationMs: 20_000,
            shotDurationMs: 28_000
        )
        #expect(estStatic.confidence == .insufficientSignal)
        #expect(estStatic.suggestedDeltaMs == 0)
    }

    @Test("ShotVideoActivityGridReducer + ShotVideoAutoAligner lock off-center rotated stream on 20s flat plateau under pump vibration, AE flicker & 5Hz telemetry")
    func testGridReducerAndAlignerLockOffCenterRotatedStreamUnderPumpVibrationAndAEFlicker() {
        // 1. Realistic 27.6s shot sampled at 5 Hz (200 ms BLE cadence), stopping RIGHT at pump stop
        //    with a completely flat 20-second steady flow plateau (no mid-shot modulation).
        var sparsePoints: [ShotPoint] = []
        var weightOnlyPoints: [ShotPoint] = []
        var weightG = 0.0
        for step in 0...138 { // 0.0s ... 27.6s @ 200 ms
            let tMs = Int64(step * 200)
            let tSec = Double(tMs) / 1_000.0
            let scaleFlow: Double
            if tSec < 5.8 {
                scaleFlow = 0.0
            } else if tSec < 7.0 {
                scaleFlow = 1.50 * ((tSec - 5.8) / 1.2)
            } else {
                scaleFlow = 1.50 // Completely flat 20.6s plateau ending right at pump stop
            }
            weightG += scaleFlow * 0.2
            sparsePoints.append(
                ShotPoint(
                    elapsedMs: tMs,
                    pressureTenthsBar: tSec < 4.0 ? 20 : 90,
                    machineFlowTenthsMlPerSecond: 18,
                    waterTenthsMl: Int((tSec * 18.0).rounded()),
                    temperatureHundredthsC: 9_300,
                    weightHundredthsGram: Int((weightG * 100.0).rounded()),
                    scaleFlowHundredths: Int((scaleFlow * 100.0).rounded()),
                    brewing: true,
                    beverageHundredthsGram: Int((weightG * 100.0).rounded())
                )
            )
            // Weight-only scale where `scaleFlowHundredths == 0` everywhere while weight rises cleanly.
            weightOnlyPoints.append(
                ShotPoint(
                    elapsedMs: tMs,
                    pressureTenthsBar: tSec < 4.0 ? 20 : 90,
                    machineFlowTenthsMlPerSecond: 18,
                    waterTenthsMl: Int((tSec * 18.0).rounded()),
                    temperatureHundredthsC: 9_300,
                    weightHundredthsGram: Int((weightG * 100.0).rounded()),
                    scaleFlowHundredths: 0,
                    brewing: true,
                    beverageHundredthsGram: Int((weightG * 100.0).rounded())
                )
            )
        }

        // 2. Build 300 full 32×32 frames (29.9s @ 10 Hz) simulating a rotated off-center bottomless
        //    stream occupying ONLY 42 cells (~4.1% of frame, top-right corner outside old center box),
        //    heavy uniform vibration-pump jitter across 500+ textured chrome/blind cells, strong
        //    AE / 50Hz LED flicker + AWB drift across the entire frame, and a brief 1.2s hand shadow.
        func makeSyntheticGridFrames(baselineOffsetMs: Int64, trueDeltaMs: Int64) -> [ShotVideoActivityGridFrame] {
            let gridSize = 32
            let cellCount = gridSize * gridSize
            let effectiveTrueOffset = baselineOffsetMs + trueDeltaMs
            var frames: [ShotVideoActivityGridFrame] = []
            frames.reserveCapacity(300)

            for k in 0..<300 {
                let vMs = Int64(k * 100)
                let vSec = Double(vMs) / 1_000.0
                let shotMs = vMs + effectiveTrueOffset + ShotVideoAutoAligner.physicalDropFlightLeadMs
                let shotSec = Double(shotMs) / 1_000.0

                // Stream activity profile (laminar steady flow + pump-stop decay).
                let streamStrength: Double
                if shotSec >= 5.8 && shotSec < 7.0 {
                    streamStrength = (shotSec - 5.8) / 1.2
                } else if shotSec >= 7.0 && shotSec <= 27.6 {
                    streamStrength = 1.0
                } else if shotSec > 27.6 && shotSec <= 28.4 {
                    streamStrength = max(0.0, 1.0 - (shotSec - 27.6) / 0.8)
                } else {
                    streamStrength = 0.0
                }

                // Whole-frame AE / 50Hz LED flicker + slow AWB color drift.
                let aeFlicker = 0.055 * sin(Double(k) * 1.9) + 0.03 * min(1.0, vSec / 15.0)
                let awbDrift = 0.025 * cos(Double(k) * 0.25)

                // Uniform vibration pump runs throughout the entire shot (0..27.6s), including pre-infusion!
                let pumpRunning = shotSec >= 0.0 && shotSec <= 27.6
                let pumpJitterSign = (k % 2 == 0) ? 1.0 : -1.0

                var luma = [Float](repeating: 0, count: cellCount)
                var warm = [Float](repeating: 0, count: cellCount)

                for gy in 0..<gridSize {
                    for gx in 0..<gridSize {
                        let idx = gy * gridSize + gx
                        let isOffCenterStream = (gx >= 22 && gx < 28 && gy >= 4 && gy < 11) // 42 cells = 4.1%
                        let isBriefHandShadow = (vSec >= 12.0 && vSec <= 13.2 && gx >= 3 && gx < 11 && gy >= 18 && gy < 28)
                        let isTexturedBackground = ((gx + gy) % 2 == 0)

                        var y = isTexturedBackground ? 0.72 : 0.22
                        var w = 0.04

                        // Apply whole-frame AE flicker & AWB drift.
                        y += aeFlicker
                        w += awbDrift

                        // Apply uniform pump micro-vibration across all textured chrome/blind cells.
                        if pumpRunning && isTexturedBackground {
                            y += 0.008 * pumpJitterSign
                        }

                        // Brief 1.2s hand shadow in bottom-left must be ignored by p80 saliency.
                        if isBriefHandShadow {
                            y -= 0.35
                        }

                        // Narrow off-center rotated espresso stream: darkens + amber warm shift + shimmer.
                        if isOffCenterStream && streamStrength > 0 {
                            let shimmer = 0.032 * streamStrength * sin(Double(k) * 2.4 + Double(gx + gy))
                            y -= 0.26 * streamStrength - shimmer
                            w += 0.14 * streamStrength
                        }

                        luma[idx] = Float(min(1.0, max(0.0, y)))
                        warm[idx] = Float(min(1.0, max(-1.0, w)))
                    }
                }
                frames.append(ShotVideoActivityGridFrame(timeMs: vMs, luma: luma, warm: warm))
            }
            return frames
        }

        // Case A: +650 ms shift on 5 Hz flat-plateau scale telemetry -> recovers within ±100 ms & .high!
        let gridFramesPos = makeSyntheticGridFrames(baselineOffsetMs: 300, trueDeltaMs: 650)
        let extractedPos = ShotVideoActivityGridReducer.reduce(frames: gridFramesPos)
        #expect(extractedPos.count == 300)

        let estPos = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: extractedPos,
            telemetryPoints: sparsePoints,
            baselineOffsetMs: 300,
            clipDurationMs: 29_900,
            shotDurationMs: 27_600
        )
        #expect(estPos.signalSource == .beverageFlow)
        #expect(estPos.confidence == .high)
        #expect(estPos.edgeCorrelation > 0.30)
        #expect(abs(estPos.suggestedDeltaMs - 650) <= 100)
        #expect(estPos.isEligibleForAutomaticApply == true)

        // Case B: Weight-only scale (scaleFlowHundredths == 0) with -550 ms shift -> falls back to weight derivative cleanly!
        let gridFramesNeg = makeSyntheticGridFrames(baselineOffsetMs: 400, trueDeltaMs: -550)
        let extractedNeg = ShotVideoActivityGridReducer.reduce(frames: gridFramesNeg)
        let estWeightOnly = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: extractedNeg,
            telemetryPoints: weightOnlyPoints,
            baselineOffsetMs: 400,
            clipDurationMs: 29_900,
            shotDurationMs: 27_600
        )
        #expect(estWeightOnly.signalSource == .beverageFlow)
        #expect(estWeightOnly.confidence == .high)
        #expect(abs(estWeightOnly.suggestedDeltaMs - (-550)) <= 100)

        // Case C: Violent whole-frame random handheld shake across the full 32×32 grid -> honest .low & 0 delta!
        var shakeFrames: [ShotVideoActivityGridFrame] = []
        shakeFrames.reserveCapacity(260)
        for k in 0..<260 {
            let vMs = Int64(k * 100)
            var luma = [Float](repeating: 0, count: 1_024)
            let warm = [Float](repeating: 0, count: 1_024)
            for idx in 0..<1_024 {
                // Every cell jumps violently with different phases so global median does NOT cancel it.
                let phase = Double((idx * 17 + k * 31) % 97) / 97.0
                let jitter = (k % 2 == 0) ? (0.18 * phase) : (-0.18 * phase)
                luma[idx] = Float(min(1.0, max(0.0, 0.5 + jitter)))
            }
            shakeFrames.append(ShotVideoActivityGridFrame(timeMs: vMs, luma: luma, warm: warm))
        }
        let extractedShake = ShotVideoActivityGridReducer.reduce(frames: shakeFrames)
        let estShake = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: extractedShake,
            telemetryPoints: sparsePoints,
            baselineOffsetMs: 300,
            clipDurationMs: 25_900,
            shotDurationMs: 27_600
        )
        #expect(estShake.confidence == .low)
        #expect(estShake.suggestedDeltaMs == 0)
        #expect(estShake.isEligibleForAutomaticApply == false)
    }

    @Test("ShotVideoAlignmentAnchors snaps frame to first-drip/pump-stop exactly and persists alignmentMethod backward-compatibly")
    func testSemanticAnchorDetectionAndAlignmentMetadataRoundTrip() async throws {
        let points: [ShotPoint] = [
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 20, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 0, temperatureHundredthsC: 9300, weightHundredthsGram: 0, scaleFlowHundredths: 0, brewing: true, beverageHundredthsGram: 0),
            ShotPoint(elapsedMs: 6_400, pressureTenthsBar: 88, machineFlowTenthsMlPerSecond: 18, waterTenthsMl: 120, temperatureHundredthsC: 9300, weightHundredthsGram: 35, scaleFlowHundredths: 40, brewing: true, beverageHundredthsGram: 35),
            ShotPoint(elapsedMs: 14_000, pressureTenthsBar: 92, machineFlowTenthsMlPerSecond: 18, waterTenthsMl: 280, temperatureHundredthsC: 9300, weightHundredthsGram: 1800, scaleFlowHundredths: 180, brewing: true, beverageHundredthsGram: 1800),
            ShotPoint(elapsedMs: 27_600, pressureTenthsBar: 75, machineFlowTenthsMlPerSecond: 15, waterTenthsMl: 480, temperatureHundredthsC: 9300, weightHundredthsGram: 3600, scaleFlowHundredths: 140, brewing: true, beverageHundredthsGram: 3600),
            ShotPoint(elapsedMs: 29_000, pressureTenthsBar: 5, machineFlowTenthsMlPerSecond: 0, waterTenthsMl: 480, temperatureHundredthsC: 9300, weightHundredthsGram: 3750, scaleFlowHundredths: 10, brewing: false, beverageHundredthsGram: 3750),
        ]
        let anchors = ShotVideoAlignmentAnchors.detect(points: points, shotDurationMs: 29_000)
        #expect(anchors.firstDripMs == 6_400)
        #expect(anchors.pumpStopMs == 27_600)
        #expect(anchors.peakPressureMs == 14_000)

        let manualAdjust = ShotVideoAlignmentAnchors.manualAdjustMs(
            forVideoTimeMs: 6_500,
            alignedToShotElapsedMs: 6_400,
            hardwareVideoStartOffsetMs: 400
        )
        #expect(manualAdjust == -500)
        #expect(6_500 + 400 + manualAdjust == 6_400)

        let base = try makeTempDir(prefix: "shot-media-align-meta")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox)

        let src = base.appendingPathComponent("clip.mp4")
        try writeClipData(Data(repeating: 0x5A, count: 512), to: src)
        _ = try await store.saveClip(record: .fixture(shotId: "shot_align_1", createdAtMs: 1_000, sizeBytes: 512), sourceVideoURL: src)

        let autoUpdated = try await store.updateManualOffset(
            adjustMs: 350,
            markCalibrated: true,
            alignmentMethod: .visualAuto,
            autoAlignConfidence: 0.87,
            forShotId: "shot_align_1"
        )
        #expect(autoUpdated.alignmentMethod == .visualAuto)
        #expect(autoUpdated.autoAlignConfidence == 0.87)

        try await store.reload()
        let reloaded = try #require(await store.record(forShotId: "shot_align_1"))
        #expect(reloaded.manualOffsetAdjustMs == 350)
        #expect(reloaded.alignmentMethod == .visualAuto)
        #expect(reloaded.autoAlignConfidence == 0.87)

        // Switching to anchor alignment clears autoAlignConfidence cleanly.
        let anchorUpdated = try await store.updateManualOffset(
            adjustMs: -500,
            markCalibrated: true,
            alignmentMethod: .anchor,
            autoAlignConfidence: nil,
            forShotId: "shot_align_1"
        )
        #expect(anchorUpdated.alignmentMethod == .anchor)
        #expect(anchorUpdated.autoAlignConfidence == nil)
    }
}

private extension ShotMediaRecord {
    static func fixture(
        shotId: String,
        createdAtMs: Int64,
        sizeBytes: Int64,
        calibrationState: ShotMediaCalibrationState = .calibrated,
        transferState: ShotMediaTransferState = .ready
    ) -> ShotMediaRecord {
        ShotMediaRecord(
            shotId: shotId,
            clipId: "clip-\(shotId)",
            sourceKind: .localCamera,
            sourceDisplayName: "Local Camera",
            createdAtMs: createdAtMs,
            durationMs: 30_000,
            videoStartOffsetMs: 0,
            manualOffsetAdjustMs: 0,
            calibrationState: calibrationState,
            calibrationRttMs: nil,
            width: 1280,
            height: 720,
            fps: 30,
            sizeBytes: sizeBytes,
            sha256: "",
            pinned: false,
            transferState: transferState
        )
    }
}
