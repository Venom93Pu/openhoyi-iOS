import Foundation
import HoyiSession
import XCTest
@testable import HoyiData

final class AiAnalysisReportSyncTests: XCTestCase {
    private var tempDirs: [URL] = []
    private let baseNowMs: Int64 = 1_760_100_000_000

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
            .appendingPathComponent("openhoyi-reports-\(label)-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 1. AiAnalysisReportStore CRUD, Soft-Delete Tombstone, Scrubbing, Pinning & 500-Cap

    func testStoreCRUDPinningScrubbingReloadAnd500CapacityProtection() async throws {
        let sandbox = try makeLiveSandbox("store-crud")
        let baseNowMs = self.baseNowMs
        let store = AiAnalysisReportStore(sandbox: sandbox, clock: { baseNowMs + 9_000 })

        // Verify persistence heuristics & title derivation
        XCTAssertFalse(AiAnalysisReport.shouldPersistAssistantReply(text: "好的", shotId: nil, toolCallCount: 0))
        XCTAssertTrue(AiAnalysisReport.shouldPersistAssistantReply(
            text: "这杯前段建压偏慢，建议调细半格研磨度并将水温提升 1°C。",
            shotId: "shot-001",
            toolCallCount: 1
        ))
        XCTAssertEqual(
            AiAnalysisReport.deriveTitle(fromMarkdown: "## 埃塞水洗单杯复盘\n前段表现平稳", shotCurveName: "SOE 浅烘"),
            "埃塞水洗单杯复盘"
        )
        XCTAssertEqual(
            AiAnalysisReport.deriveTitle(fromMarkdown: "前段建压略快，尾段衰减正常。", shotCurveName: "SOE 浅烘", beanName: "耶加雪菲"),
            "单杯分析 · 耶加雪菲 · SOE 浅烘"
        )
        XCTAssertEqual(
            AiAnalysisReport.reportId(forMessageId: "msg_abc-123"),
            "rep-msg_abc-123"
        )

        // Upsert with accidental leaked API key & base64 image URI -> MUST be scrubbed before disk write!
        let leakedKey = "sk-ant-secret-token-abcdef1234567890"
        let leakedImage = "data:image/jpeg;base64,\(Data(repeating: 0xAA, count: 64).base64EncodedString())"
        let report1 = AiAnalysisReport(
            id: AiAnalysisReport.reportId(forMessageId: "turn-1"),
            shotId: "shot-001",
            title: "耶加雪菲单杯诊断",
            markdownBody: "### 结论\n萃取均衡，禁止泄露 \(leakedKey) 与图片 \(leakedImage)",
            curveId: "factory-v3-001",
            curveName: "浅烘变压",
            beanName: "耶加雪菲水洗",
            modelId: "deepseek-v4-pro",
            createdAtMs: baseNowMs + 1_000,
            updatedAtMs: baseNowMs + 1_000,
            isPinned: false
        )
        let saved1 = try await store.upsert(report1)
        XCTAssertFalse(saved1.markdownBody.contains(leakedKey))
        XCTAssertFalse(saved1.markdownBody.contains("data:image/jpeg;base64"))
        XCTAssertTrue(saved1.markdownBody.contains("[REDACTED_KEY]"))
        XCTAssertTrue(saved1.markdownBody.contains("[已省略二进制附件]"))

        // Idempotent upsert on same ID preserves createdAtMs and updates body
        let report1Updated = AiAnalysisReport(
            id: saved1.id,
            shotId: "shot-001",
            title: "耶加雪菲单杯深度复盘",
            markdownBody: "### 结论\n甜感突出，下次可细磨半格。",
            curveId: "factory-v3-001",
            curveName: "浅烘变压",
            beanName: "耶加雪菲水洗",
            modelId: "deepseek-v4-pro",
            createdAtMs: baseNowMs + 2_000,
            updatedAtMs: baseNowMs + 2_000,
            isPinned: false
        )
        let saved1Again = try await store.upsert(report1Updated)
        XCTAssertEqual(saved1Again.createdAtMs, baseNowMs + 1_000)
        XCTAssertEqual(saved1Again.updatedAtMs, baseNowMs + 2_000)
        let afterUpsertCount = await store.allReports().count
        XCTAssertEqual(afterUpsertCount, 1)

        // Pin & query by shotId
        let pinned = try await store.setPinned(id: saved1.id, isPinned: true, updatedAtMs: baseNowMs + 3_000)
        XCTAssertEqual(pinned?.isPinned, true)
        let shotReports = await store.reports(forShotId: "shot-001")
        XCTAssertEqual(shotReports.map(\.id), [saved1.id])

        // Reload from disk in fresh instance
        let reloadedStore = AiAnalysisReportStore(sandbox: sandbox)
        await reloadedStore.reloadFromDisk()
        let reloadedReports = await reloadedStore.allReports()
        XCTAssertEqual(reloadedReports.count, 1)
        XCTAssertEqual(reloadedReports.first?.title, "耶加雪菲单杯深度复盘")
        XCTAssertEqual(reloadedReports.first?.isPinned, true)

        // Delete records tombstone
        let report2 = AiAnalysisReport(
            id: "rep-to-delete",
            shotId: "shot-002",
            title: "临时分析",
            markdownBody: "这是一条待删除的临时分析内容。",
            createdAtMs: baseNowMs + 4_000
        )
        _ = try await store.upsert(report2)
        let didDelete = try await store.delete(
            id: "rep-to-delete",
            deletedAtMs: baseNowMs + 5_000,
            deletedByDeviceId: "dev-a"
        )
        XCTAssertTrue(didDelete)
        let afterDeleteReport = await store.report(id: "rep-to-delete")
        XCTAssertNil(afterDeleteReport)
        let tombstones = await store.allTombstones()
        XCTAssertEqual(tombstones.first(where: { $0.id == "rep-to-delete" })?.deletedAtMs, baseNowMs + 5_000)

        // Verify 500-report capacity protection preserves pinned report even when 510 newer unpinned reports arrive
        var bulk: [AiAnalysisReport] = [try XCTUnwrap(pinned)]
        for idx in 0..<510 {
            bulk.append(AiAnalysisReport(
                id: "rep-bulk-\(idx)",
                title: "批量报告 \(idx)",
                markdownBody: "第 \(idx) 份批量分析正文。",
                createdAtMs: baseNowMs + 10_000 + Int64(idx),
                updatedAtMs: baseNowMs + 10_000 + Int64(idx),
                isPinned: false
            ))
        }
        try await store.replaceFromSync(reports: bulk, tombstones: tombstones)
        let bounded = await store.allReports()
        XCTAssertEqual(bounded.count, AiAnalysisReportStore.maxReports)
        XCTAssertEqual(bounded.first?.id, saved1.id)
        XCTAssertTrue(bounded.first?.isPinned == true)
    }

    // MARK: - 2. Dual-Device `ai_reports.json` Incremental Merge, LWW & Tombstone Propagation (Zero API Key Required)

    func testDualDeviceAiReportsSyncMergeLWWAndTombstonesWithoutAiBridgeOrApiKey() async throws {
        let cloudRoot = try makeTempDir("cloud-ai-reports")
        let sandboxA = try makeLiveSandbox("reports-dev-a")
        let sandboxB = try makeLiveSandbox("reports-dev-b")

        let t1 = baseNowMs + 1_000
        let t2 = baseNowMs + 5_000
        let t3 = baseNowMs + 10_000

        // Device A writes 2 reports: shared report (older edit) + A-only report to be deleted later
        let storeA = AiAnalysisReportStore(sandbox: sandboxA, clock: { t1 })
        _ = try await storeA.upsert(AiAnalysisReport(
            id: "rep-shared",
            shotId: "shot-a-1",
            title: "初版单杯复盘",
            markdownBody: "初版结论：前段流速略快。",
            curveId: "factory-v3-001",
            curveName: "经典浓缩",
            beanName: "哥伦比亚水洗",
            modelId: "deepseek-flash",
            createdAtMs: t1,
            updatedAtMs: t1,
            isPinned: false
        ))
        _ = try await storeA.upsert(AiAnalysisReport(
            id: "rep-delete-me",
            shotId: "shot-a-2",
            title: "待删除报告",
            markdownBody: "这条报告将在对端设备删除并同步回来。",
            createdAtMs: t1,
            updatedAtMs: t1
        ))

        // Device B writes newer version of `rep-shared` + its own `rep-only-b`
        let storeB = AiAnalysisReportStore(sandbox: sandboxB, clock: { t2 })
        _ = try await storeB.upsert(AiAnalysisReport(
            id: "rep-shared",
            shotId: "shot-a-1",
            title: "修订版单杯复盘",
            markdownBody: "修订结论：调细 0.5 格后萃取时间稳定在 29s，甜感更集中。",
            curveId: "factory-v3-001",
            curveName: "经典浓缩",
            beanName: "哥伦比亚水洗",
            modelId: "gpt-5",
            createdAtMs: t1,
            updatedAtMs: t2,
            isPinned: true
        ))
        _ = try await storeB.upsert(AiAnalysisReport(
            id: "rep-only-b",
            shotId: nil,
            title: "近一周萃取趋势总结",
            markdownBody: "本周平均出液比 1:2.1，整体稳定。",
            modelId: "claude-sonnet",
            createdAtMs: t2,
            updatedAtMs: t2
        ))

        // Sync A -> Cloud -> B -> A (strictly NO aiBridge & NO API keys on either device!)
        let summaryA1 = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t1 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        XCTAssertEqual(summaryA1.aiReportsMerged, 2)

        let cloudReportsA = cloudRoot.appendingPathComponent("devices/dev-a/ai_reports.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudReportsA.path))

        let summaryB1 = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t2 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        XCTAssertEqual(summaryB1.aiReportsMerged, 3)
        XCTAssertTrue(summaryB1.localChangesApplied)

        let summaryA2 = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t2 + 1_000 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        XCTAssertEqual(summaryA2.aiReportsMerged, 3)
        XCTAssertTrue(summaryA2.localChangesApplied)

        // Verify both devices converged with Device B's newer LWW version of `rep-shared` + all 3 reports
        for sb in [sandboxA, sandboxB] {
            let reports = await AiAnalysisReportStore(sandbox: sb).allReports()
            XCTAssertEqual(Set(reports.map(\.id)), Set(["rep-shared", "rep-delete-me", "rep-only-b"]))
            let shared = try XCTUnwrap(reports.first(where: { $0.id == "rep-shared" }))
            XCTAssertEqual(shared.title, "修订版单杯复盘")
            XCTAssertEqual(shared.isPinned, true)
            XCTAssertEqual(shared.modelId, "gpt-5")
        }

        // Device B deletes `rep-delete-me` at t3 -> syncs -> Device A syncs -> deleted on A too!
        let reloadStoreB = AiAnalysisReportStore(sandbox: sandboxB, clock: { t3 })
        let deletedOnB = try await reloadStoreB.delete(id: "rep-delete-me", deletedAtMs: t3, deletedByDeviceId: "dev-b")
        XCTAssertTrue(deletedOnB)

        let summaryB2 = try await CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { t3 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        XCTAssertEqual(summaryB2.aiReportsMerged, 2)

        let summaryA3 = try await CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { t3 + 500 })
            .synchronize(syncRootURL: cloudRoot, syncAppearanceAndWallpaper: false)
        XCTAssertEqual(summaryA3.aiReportsMerged, 2)
        XCTAssertTrue(summaryA3.localChangesApplied)

        let finalReportsA = await AiAnalysisReportStore(sandbox: sandboxA).allReports()
        XCTAssertEqual(Set(finalReportsA.map(\.id)), Set(["rep-shared", "rep-only-b"]))
    }

    // MARK: - 3. Backward-Compatible Decoding of Pre-v0.7.2 Settings & Local Sync State JSON

    func testBackwardCompatibleDecodingForLegacySyncSummaryAndLocalStateJSON() throws {
        // v0.7.1 CloudDriveSyncSummary JSON (missing `aiReportsMerged`)
        let legacySummaryJSON = Data("""
        {
            "shotsUploaded": 3,
            "shotsDownloaded": 2,
            "shotsDeleted": 0,
            "curvesMerged": 4,
            "sequencesMerged": 1,
            "journalMerged": 5,
            "shotReviewsMerged": 2,
            "beanEventsMerged": 7,
            "beanMetadataMerged": 3,
            "preferenceGroupsMerged": 18,
            "wallpaperSynced": true,
            "aiSessionsMerged": 1,
            "aiProfilesMerged": 2,
            "peerDeviceCount": 1,
            "pendingCloudDownloads": 0,
            "localChangesApplied": true,
            "syncedAtMs": 1760000000000
        }
        """.utf8)
        let decodedSummary = try JSONDecoder().decode(CloudDriveSyncSummary.self, from: legacySummaryJSON)
        XCTAssertEqual(decodedSummary.shotsUploaded, 3)
        XCTAssertEqual(decodedSummary.aiSessionsMerged, 1)
        XCTAssertEqual(decodedSummary.aiReportsMerged, 0)

        // v0.7.1 CloudDriveSyncLocalState JSON (missing `aiReports` & `aiReportTombstones`)
        let legacyLocalStateJSON = Data("""
        {
            "schemaVersion": 1,
            "knownShotIds": ["shot-1"],
            "shotTombstones": {},
            "curves": {},
            "curveTombstones": {},
            "sequences": {},
            "sequenceTombstones": {},
            "journal": {},
            "journalTombstones": {},
            "shotReviews": {},
            "shotReviewTombstones": {},
            "preferences": {},
            "beanMetadata": {},
            "batchMetadata": {},
            "rawBeanEventsById": {}
        }
        """.utf8)
        let decodedState = try JSONDecoder().decode(CloudDriveSyncLocalState.self, from: legacyLocalStateJSON)
        XCTAssertEqual(decodedState.knownShotIds, ["shot-1"])
        XCTAssertTrue(decodedState.aiReports.isEmpty)
        XCTAssertTrue(decodedState.aiReportTombstones.isEmpty)
    }
}
