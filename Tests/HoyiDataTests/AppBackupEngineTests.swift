import CryptoKit
import Foundation
import HoyiProtocol
import HoyiSession
import XCTest
#if canImport(zlib)
import zlib
#endif
@testable import HoyiData

final class AppBackupEngineTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for dir in tempDirs {
            try? fm.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try super.tearDownWithError()
    }

    private func makeTempDir(_ label: String = "backup-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        tempDirs.append(dir)
        return dir
    }

    private func makeSandbox(mode: AppRuntimeMode = .mock) throws -> StorageSandbox {
        let base = try makeTempDir("sandbox")
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    private func sampleAppInfo() -> AppBackupAppInfo {
        AppBackupAppInfo(versionName: "0.2.0-ios-test", versionCode: 260, buildType: "mock")
    }

    // MARK: - Review Focus #5: Full Bidirectional Roundtrip & Secret Isolation

    func testFullRoundTripAll11CoreFiles22PrefGroupsSamplesWallpaperAndExclusions() async throws {
        let sourceSandbox = try makeSandbox(mode: .mock)
        let wallpaperId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        let draftWallpaperId = "11111111-2222-3333-4444-555555555555"
        let orphanWallpaperId = "99999999-8888-7777-6666-555555555555"

        // 1. Custom curve (custom_curves_v1.json)
        let curveStore = try CustomCurveStore(sandbox: sourceSandbox)
        let draftCurve = CustomCurveDocument(
            id: "draft-aaaaaaaa-1111-4222-8333-444444444444",
            name: "晨间花香",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 300),
            ],
            category: nil
        )
        try await curveStore.save(draftCurve)

        // 2. Curve sequence (curve_sequences_v1.json)
        let seqStore = try CurveSequenceStore(sandbox: sourceSandbox)
        let presetKasuya = try XCTUnwrap(CurveSequenceCatalog.find(id: "seq-preset-kasuya-ten-pour"))
        let sequence = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "三段式手冲",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: presetKasuya.autoPour
        )
        try await seqStore.save(sequence)

        // 3. Curve usage ledger (curve_usage_v1.tsv)
        let usageLedger = try CurveUsageLedger(sandbox: sourceSandbox)
        _ = try await usageLedger.record(
            shotId: "shot-roundtrip-1",
            curveId: draftCurve.id,
            startedAtMs: 1_733_800_000_000
        )

        // 4. Bean inventory with emoji (bean_inventory_v1.bin)
        let beanStore = try BeanInventoryStore(sandbox: sourceSandbox)
        _ = try await beanStore.addBatch(
            eventId: "evt-emoji-1",
            batch: BeanBatch(
                id: "batch-emoji-1",
                bean: Bean(id: "bean-emoji-1", name: "☕️ 耶加雪菲 🌺"),
                initialMg: 250_000
            ),
            occurredAtEpochMs: 1_733_800_000_000
        )

        // 5. Bean metadata (bean_metadata_v1.json)
        let metaData = Data(#"{"notes":"floral 茉莉花"}"#.utf8)
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: metaData,
            to: sourceSandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")
        ))

        // 6. Bean preparation (bean_preparation_v1.json)
        let prepData = Data(#"{"version":1,"preparations":[]}"#.utf8)
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: prepData,
            to: sourceSandbox.filesDirectory.appendingPathComponent("bean_preparation_v1.json")
        ))

        // 7. Bean sync links (bean_sync_links_v1.json) with valid canonical SHA-256
        let syncPayload: [String: Any] = [
            "links": [
                "link-1": [
                    "localBeanId": "bean-emoji-1",
                    "localBatchId": "batch-emoji-1",
                ],
            ],
            "peers": [String: Any](),
        ]
        let syncChecksum = try CanonicalJSONChecksum.sha256Hex(syncPayload)
        let syncData = try JSONSerialization.data(
            withJSONObject: ["schema": 1, "payload": syncPayload, "checksum": syncChecksum],
            options: [.sortedKeys]
        )
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: syncData,
            to: sourceSandbox.filesDirectory.appendingPathComponent("bean_sync_links_v1.json")
        ))

        // 8. Brew journal (brew_journal_v1.json)
        let journalStore = try BrewJournalStore(sandbox: sourceSandbox)
        try await journalStore.observe(
            BrewJournalObservation(
                id: "shot-roundtrip-1",
                curveId: draftCurve.id,
                startedAtMs: 1_733_800_000_000,
                endedAtMs: 1_733_800_028_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: "done",
                weightHundredthsGram: 3_650
            )
        )

        // 9. Legacy history (legacy_history.json)
        let legacyHistoryData = Data(
            """
            {"version":1,"items":[{"id":"legacy-1","createdAt":1733800000000,"durationSec":30,"profileName":"Classic","points":{"t":[0,10],"press":[1.0,9.0],"flow":[2.0,1.5],"wFlow":[0.0,1.2],"wTrend":[0.0,1.0]}}]}
            """.utf8
        )
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: legacyHistoryData,
            to: sourceSandbox.filesDirectory.appendingPathComponent("legacy_history.json")
        ))

        // 10. Legacy curves (legacy_curves.json)
        let legacyCurvesData = Data(
            """
            {"format":"openhoyi-legacy-curves-v1","items":[{"name":"Legacy Roast"}]}
            """.utf8
        )
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: legacyCurvesData,
            to: sourceSandbox.filesDirectory.appendingPathComponent("legacy_curves.json")
        ))

        // 11. Automatic shot review cache (ai_automatic_shot_review_attempts_v1.json)
        let reviewData = Data(
            """
            {"shot-roundtrip-1":{"status":"READY","text":"甜感饱满，尾段干净。"}}
            """.utf8
        )
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: reviewData,
            to: sourceSandbox.filesDirectory.appendingPathComponent("ai_automatic_shot_review_attempts_v1.json")
        ))

        // 12. Standalone AI analysis reports (ai_analysis_reports_v1.json)
        let reportStore = AiAnalysisReportStore(sandbox: sourceSandbox, clock: { 1_733_800_150_000 })
        _ = try await reportStore.upsert(AiAnalysisReport(
            id: "rep-roundtrip-1",
            shotId: "shot-roundtrip-1",
            title: "晨间花香单杯分析",
            markdownBody: "前段建压平稳，尾段流速自然收拢。",
            curveId: draftCurve.id,
            curveName: draftCurve.name,
            beanName: "☕️ 耶加雪菲 🌺",
            modelId: "deepseek-flash",
            createdAtMs: 1_733_800_150_000
        ))

        // Shot history + sample files (raw, beverage, compensation)
        let shotStore = try ShotHistoryStore(sandbox: sourceSandbox, nowMs: { 1_733_800_300_000 })
        let shotId = try await shotStore.begin(curveId: "manual", atMs: 1_733_800_100_000, slot: 6)
        try await shotStore.transition(
            status: .ended,
            reason: "done",
            atMs: 1_733_800_128_000,
            timing: ShotTimingEvidence(shotId: shotId, seconds: 28, sampleCoverageMs: 28_000, interrupted: false)
        )
        let rawSampleData = Data("header\n0\t90\t20\t5\t9300\t0\t0\ttrue\n".utf8)
        let bevSampleData = Data("# openhoyi-shot-beverage-v1\n# source=app-shot-baseline-v1\n".utf8)
        let compSampleData = Data("# openhoyi-shot-temp-compensation-v1\n# source=app-shot-settings-v1\nbrewCompensationTenthsC=10\n".utf8)
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: rawSampleData,
            to: sourceSandbox.samplesDirectory.appendingPathComponent("samples-\(shotId).tsv")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: bevSampleData,
            to: sourceSandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(shotId).tsv")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: compSampleData,
            to: sourceSandbox.samplesDirectory.appendingPathComponent("compensation-samples-\(shotId).tsv")
        ))

        // Active wallpaper + excluded draft + excluded orphan wallpaper
        let activeWallpaperBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22, 0x33])
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: activeWallpaperBytes,
            to: sourceSandbox.backgroundsDirectory.appendingPathComponent("image-\(wallpaperId).jpg")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data([0xDE, 0xAD, 0xBE, 0xEF]),
            to: sourceSandbox.backgroundsDirectory.appendingPathComponent("draft-\(draftWallpaperId).jpg")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data([0xCA, 0xFE, 0xBA, 0xBE]),
            to: sourceSandbox.backgroundsDirectory.appendingPathComponent("image-\(orphanWallpaperId).jpg")
        ))

        // Populate all 22 preference groups exercising all 6 PreferenceValue types
        let sourcePrefs = PreferencesStore(sandbox: sourceSandbox)
        for group in PreferenceGroup.allCases {
            switch group {
            case .pageBackground:
                try await sourcePrefs.writeEntries([
                    "applied": .string("photo:\(wallpaperId)|22"),
                ], group: group)
            case .appearance:
                try await sourcePrefs.writeEntries([
                    "dark": .bool(true),
                    "palette": .string("coffee"),
                    "interface_style": .string("studio"),
                    "accent_count": .int(42),
                    "updated_ms": .long(1_733_800_200_000),
                    "alpha": .float(0.75),
                    "tags": .stringSet(["espresso", "pourover"]),
                ], group: group)
            case .shotHistory:
                // Leave custom metadata empty; ShotHistoryStore bridge will populate entries_v1 + timing evidence
                try await sourcePrefs.writeEntries([
                    "bridge_note": .string("keep-me"),
                ], group: group)
            default:
                try await sourcePrefs.writeEntries([
                    "k_\(group.rawValue)": .string("v_\(group.rawValue)"),
                ], group: group)
            }
        }

        // Seed sensitive / excluded files & vault credentials that MUST NOT enter the ZIP
        let vault = sourceSandbox.makeCredentialVault()
        try vault.write(Data("super-secret-coffee-pw".utf8), forKey: "coffee_password")
        let excludedPrefs = [
            "coffee_credentials",
            "coffee_credential_failures",
            "ai_credentials_v1",
            "ai_automatic_shot_review_setting_v1",
            "ai_consent",
            "devices",
            "device_auto_connect_session",
            "machine_write_safety",
            "app_backup",
            "visualizer_credentials_v1",
        ]
        for name in excludedPrefs {
            XCTAssertTrue(DurableFileStore.writeAtomicDurable(
                data: try PreferencesCodec.encode(["secret": .string("DO-NOT-EXPORT-\(name)")]),
                to: sourceSandbox.preferencesDirectory.appendingPathComponent("\(name).json")
            ))
        }
        for name in ["pending_shot.json", "ai-usage-v1.json", "ai_sessions_v1.enc"] {
            XCTAssertTrue(DurableFileStore.writeAtomicDurable(
                data: Data("DO-NOT-EXPORT-\(name)".utf8),
                to: sourceSandbox.filesDirectory.appendingPathComponent(name)
            ))
        }
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("1".utf8),
            to: sourceSandbox.recoveryDirectory.appendingPathComponent("tare.marker")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("crash-log".utf8),
            to: sourceSandbox.crashesDirectory.appendingPathComponent("crash-1.json")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("trace-line\n".utf8),
            to: sourceSandbox.tracesDirectory.appendingPathComponent("trace-1.jsonl")
        ))

        let backupDir = try makeTempDir("export-out")
        let archiveURL = backupDir.appendingPathComponent(AppBackupSpec.manualFileName(createdAtMs: 1_733_800_300_000))
        let engine = AppBackupEngine(
            sandbox: sourceSandbox,
            preferencesStore: sourcePrefs,
            shotHistoryStore: shotStore,
            nowMs: { 1_733_800_300_000 }
        )

        let manifest = try await engine.exportBackup(kind: .manual, appInfo: sampleAppInfo(), to: archiveURL)

        // Verify manifest.json is strictly the FIRST ZIP entry
        let entryNames = try readZipEntryNamesInOrder(at: archiveURL)
        XCTAssertEqual(entryNames.first, "manifest.json")

        // Verify raw manifest JSON uses exact Android wire keys
        let manifestData = try readZipEntryData(at: archiveURL, named: "manifest.json")
        let manifestJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual(manifestJSON["format"] as? String, "openhoyi-app-backup")
        XCTAssertEqual(manifestJSON["schemaVersion"] as? Int, 1)
        XCTAssertEqual(manifestJSON["createdAtMs"] as? Int64, 1_733_800_300_000)
        XCTAssertEqual(manifestJSON["appVersionName"] as? String, "0.2.0-ios-test")
        XCTAssertEqual(manifestJSON["appVersionCode"] as? Int64, 260)
        XCTAssertEqual(manifestJSON["appBuildType"] as? String, "mock")
        XCTAssertEqual(manifestJSON["backupKind"] as? String, "manual")

        // Verify summary counts match upstream semantics (19 app pref groups, 1 sample set, etc.)
        XCTAssertEqual(manifest.summary.customCurves, 1)
        XCTAssertEqual(manifest.summary.curveSequences, 1)
        XCTAssertEqual(manifest.summary.beans, 1)
        XCTAssertEqual(manifest.summary.shots, 2) // shot-roundtrip-1 (journal) + shotId (shot_history)
        XCTAssertEqual(manifest.summary.shotSamples, 1)
        XCTAssertTrue(manifest.summary.hasCustomWallpaper)
        XCTAssertEqual(manifest.summary.preferenceGroups, 19)

        // Verify all 11 core files, all 22 pref groups, 3 sample files, and 1 active wallpaper exist
        let entrySet = Set(manifest.entries.map(\.path))
        for coreFile in AppBackupSpec.coreFiles {
            XCTAssertTrue(entrySet.contains("files/\(coreFile)"), "Missing core file \(coreFile)")
        }
        for pref in AppBackupSpec.allPreferences {
            XCTAssertTrue(entrySet.contains("prefs/\(pref).json"), "Missing pref \(pref)")
        }
        XCTAssertTrue(entrySet.contains("files/shot_samples/samples-\(shotId).tsv"))
        XCTAssertTrue(entrySet.contains("files/shot_samples/beverage-samples-\(shotId).tsv"))
        XCTAssertTrue(entrySet.contains("files/shot_samples/compensation-samples-\(shotId).tsv"))
        XCTAssertTrue(entrySet.contains("backgrounds/image-\(wallpaperId).jpg"))

        // Verify ZERO secrets / BLE / recovery / logs / drafts / unreferenced wallpapers in archive
        for name in entryNames {
            XCTAssertFalse(name.contains("credentials"), "Secret leaked: \(name)")
            XCTAssertFalse(name.contains("devices"), "BLE binding leaked: \(name)")
            XCTAssertFalse(name.contains("device_auto_connect"), "BLE session leaked: \(name)")
            XCTAssertFalse(name.contains("machine_write_safety"), "Safety marker leaked: \(name)")
            XCTAssertFalse(name.contains("pending_shot"), "Pending shot leaked: \(name)")
            XCTAssertFalse(name.contains("recovery"), "Recovery marker leaked: \(name)")
            XCTAssertFalse(name.contains("crash"), "Crash report leaked: \(name)")
            XCTAssertFalse(name.contains("trace"), "Trace leaked: \(name)")
            XCTAssertFalse(name.contains("draft-"), "Draft wallpaper leaked: \(name)")
            XCTAssertFalse(name.contains(orphanWallpaperId), "Unreferenced wallpaper leaked: \(name)")
            XCTAssertFalse(name.contains("app_backup"), "Backup settings leaked: \(name)")
            XCTAssertFalse(name.contains("ai-usage"), "AI usage leaked: \(name)")
            XCTAssertFalse(name.contains("ai_sessions"), "AI sessions leaked: \(name)")
            XCTAssertFalse(name.contains("ai_consent"), "AI consent leaked: \(name)")
            XCTAssertFalse(name.contains("ai_automatic_shot_review_setting"), "AI review setting leaked: \(name)")
        }

        // Capture exact source core bytes for byte-for-byte restore assertion
        var sourceCoreBytes: [String: Data] = [:]
        for coreFile in AppBackupSpec.coreFiles {
            sourceCoreBytes[coreFile] = try XCTUnwrap(
                DurableFileStore.readData(at: sourceSandbox.filesDirectory.appendingPathComponent(coreFile))
            )
        }
        let sourceHistoryTSV = try await shotStore.exportBackupTSV()

        // Prepare fresh target sandbox containing stale data + its own sensitive artifacts that must survive
        let targetSandbox = try makeSandbox(mode: .mock)
        let targetVault = targetSandbox.makeCredentialVault()
        try targetVault.write(Data("target-device-secret".utf8), forKey: "coffee_password")
        let targetMarkerURL = targetSandbox.recoveryDirectory.appendingPathComponent("tare.marker")
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(data: Data("target-marker".utf8), to: targetMarkerURL))
        let targetCredURL = targetSandbox.preferencesDirectory.appendingPathComponent("coffee_credentials.json")
        let targetCredBytes = Data(#"{"entries":[{"key":"token","type":"STRING","value":"target-cred"}]}"#.utf8)
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(data: targetCredBytes, to: targetCredURL))
        let targetDraftURL = targetSandbox.backgroundsDirectory.appendingPathComponent("draft-22222222-3333-4444-5555-666666666666.jpg")
        let targetDraftBytes = Data([0xAA, 0xBB, 0xCC])
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(data: targetDraftBytes, to: targetDraftURL))
        // Seed stale items to verify overwrite-restore cleans them
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("stale".utf8),
            to: targetSandbox.samplesDirectory.appendingPathComponent("samples-stale-shot.tsv")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data([0x01, 0x02]),
            to: targetSandbox.backgroundsDirectory.appendingPathComponent("image-33333333-4444-5555-6666-777777777777.jpg")
        ))

        let targetPrefs = PreferencesStore(sandbox: targetSandbox)
        let targetShotStore = try ShotHistoryStore(sandbox: targetSandbox, nowMs: { 1_733_800_400_000 })
        let targetEngine = AppBackupEngine(
            sandbox: targetSandbox,
            preferencesStore: targetPrefs,
            shotHistoryStore: targetShotStore,
            nowMs: { 1_733_800_400_000 }
        )

        let inspected = try await targetEngine.inspectBackup(at: archiveURL)
        XCTAssertEqual(inspected, manifest)

        let restored = try await targetEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)
        XCTAssertEqual(restored, manifest)

        // Byte-for-byte identity of all 11 core files
        for coreFile in AppBackupSpec.coreFiles {
            let restoredBytes = try DurableFileStore.readData(
                at: targetSandbox.filesDirectory.appendingPathComponent(coreFile)
            )
            XCTAssertEqual(restoredBytes, sourceCoreBytes[coreFile], "Mismatch for core file \(coreFile)")
        }

        // Verify emoji bean inventory decodes faithfully after restore
        let restoredBeans = await (try BeanInventoryStore(sandbox: targetSandbox)).batches()
        XCTAssertEqual(restoredBeans.count, 1)
        XCTAssertEqual(restoredBeans.first?.batch.bean.name, "☕️ 耶加雪菲 🌺")

        // Verify samples & active wallpaper restored and stale ones removed
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.samplesDirectory.appendingPathComponent("samples-\(shotId).tsv")),
            rawSampleData
        )
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(shotId).tsv")),
            bevSampleData
        )
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.samplesDirectory.appendingPathComponent("compensation-samples-\(shotId).tsv")),
            compSampleData
        )
        XCTAssertNil(
            try DurableFileStore.readData(at: targetSandbox.samplesDirectory.appendingPathComponent("samples-stale-shot.tsv"))
        )
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.backgroundsDirectory.appendingPathComponent("image-\(wallpaperId).jpg")),
            activeWallpaperBytes
        )
        XCTAssertNil(
            try DurableFileStore.readData(at: targetSandbox.backgroundsDirectory.appendingPathComponent("image-33333333-4444-5555-6666-777777777777.jpg"))
        )

        // Verify all 22 preference groups & ShotHistoryStore bridge
        let restoredAppearance = try await targetPrefs.readEntries(group: .appearance)
        XCTAssertEqual(restoredAppearance["dark"], .bool(true))
        XCTAssertEqual(restoredAppearance["palette"], .string("coffee"))
        XCTAssertEqual(restoredAppearance["accent_count"], .int(42))
        XCTAssertEqual(restoredAppearance["updated_ms"], .long(1_733_800_200_000))
        XCTAssertEqual(restoredAppearance["alpha"], .float(0.75))
        XCTAssertEqual(restoredAppearance["tags"], .stringSet(["espresso", "pourover"]))
        let restoredShotTSV = try await targetShotStore.exportBackupTSV()
        XCTAssertEqual(restoredShotTSV, sourceHistoryTSV)
        let restoredEntries = await targetShotStore.entries()
        XCTAssertEqual(restoredEntries.map(\.id), [shotId])

        // Verify target's own credentials, recovery marker, and draft wallpaper remained untouched
        XCTAssertEqual(try targetVault.read(key: "coffee_password"), Data("target-device-secret".utf8))
        XCTAssertEqual(try DurableFileStore.readData(at: targetMarkerURL), Data("target-marker".utf8))
        XCTAssertEqual(try DurableFileStore.readData(at: targetCredURL), targetCredBytes)
        XCTAssertEqual(try DurableFileStore.readData(at: targetDraftURL), targetDraftBytes)
    }

    func testRestoreClearsOmittedBackupGroupsForLegacyArchives() async throws {
        let targetSandbox = try makeSandbox(mode: .mock)
        let targetPrefs = PreferencesStore(sandbox: targetSandbox)
        let targetShotStore = try ShotHistoryStore(sandbox: targetSandbox, nowMs: { 1_733_800_400_000 })
        _ = try await targetShotStore.begin(curveId: "manual", atMs: 1_733_800_000_000, slot: 6)
        try await targetPrefs.writeEntries(["bar_signature": .string("OLD BAR")], group: .todayBeanMenu)
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data(#"{"old":true}"#.utf8),
            to: targetSandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")
        ))

        let dir = try makeTempDir("legacy-zip")
        let zipURL = dir.appendingPathComponent("legacy.zip")
        let appearanceBytes = try PreferencesCodec.encode(["dark": .bool(true)])
        let manifestBytes = makeManifestJSON(
            schemaVersion: 1,
            entries: [("prefs/appearance.json", appearanceBytes)]
        )
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifestBytes),
            ZipSpec(name: "prefs/appearance.json", data: appearanceBytes),
        ])

        let engine = AppBackupEngine(
            sandbox: targetSandbox,
            preferencesStore: targetPrefs,
            shotHistoryStore: targetShotStore
        )
        _ = try await engine.restoreBackup(from: zipURL, isDeviceOperationActive: false)

        let appearance = try await targetPrefs.readEntries(group: .appearance)
        let todayMenu = try await targetPrefs.readEntries(group: .todayBeanMenu)
        let shotEntries = await targetShotStore.entries()
        XCTAssertEqual(appearance["dark"], .bool(true))
        XCTAssertTrue(todayMenu.isEmpty)
        XCTAssertTrue(shotEntries.isEmpty)
        XCTAssertNil(try DurableFileStore.readData(
            at: targetSandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")
        ))
    }

    // MARK: - Review Focus #5: Validation & Rejection Matrix

    func testSpecWhitelistMatchesExact12CoreFilesAnd23Preferences() {
        XCTAssertEqual(AppBackupSpec.coreFiles.count, 12)
        XCTAssertEqual(Set(AppBackupSpec.coreFiles).count, 12)
        XCTAssertEqual(AppBackupSpec.corePreferences.count, 4)
        XCTAssertEqual(AppBackupSpec.appPreferences.count, 19)
        XCTAssertEqual(AppBackupSpec.allPreferences.count, 23)
        XCTAssertEqual(Set(AppBackupSpec.allPreferences), Set(PreferenceGroup.allCases.map(\.rawValue)))

        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("../escape.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("files/../escape.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("/files/bean_metadata_v1.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("files\\bean_metadata_v1.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("files/bean_metadata_v1.json\0.txt"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("prefs/coffee_credentials.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("prefs/unknown_group.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("backgrounds/draft-12345678-1234-1234-1234-123456789abc.jpg"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("files/pending_shot.json"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("manifest.json"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/ai_automatic_shot_review_attempts_v1.json"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/ai_analysis_reports_v1.json"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/bean_sync_links_v1.json"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/legacy_history.json"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/legacy_curves.json"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/shot_samples/samples-abc_123.tsv"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/shot_samples/beverage-samples-abc_123.tsv"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("files/shot_samples/compensation-samples-abc_123.tsv"))
        XCTAssertTrue(AppBackupSpec.isAllowedArchivePath("backgrounds/image-12345678-1234-1234-1234-123456789abc.jpg"))
        XCTAssertFalse(AppBackupSpec.isAllowedArchivePath("backgrounds/image-12345678-1234-1234-1234-123456789ABC.jpg"))
    }

    func testInspectRejectsTamperedSHA256() async throws {
        let dir = try makeTempDir("tamper")
        let zipURL = dir.appendingPathComponent("tampered.zip")
        let original = Data(#"{"ok":true}"#.utf8)
        let tampered = Data(#"{"ok":fals}"#.utf8) // same length!
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [("files/bean_metadata_v1.json", original)])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest),
            ZipSpec(name: "files/bean_metadata_v1.json", data: tampered),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected checksum mismatch rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .checksumMismatch(path: "files/bean_metadata_v1.json"))
        }
    }

    func testInspectRejectsPathTraversalEntry() async throws {
        let dir = try makeTempDir("zip-slip")
        let zipURL = dir.appendingPathComponent("slip.zip")
        let evil = Data("pwn".utf8)
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [("../escape.json", evil)])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest),
            ZipSpec(name: "../escape.json", data: evil),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected path traversal rejection")
        } catch let error as AppBackupError {
            if case .disallowedPath = error { return }
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testInspectRejectsMultipleBackgroundImages() async throws {
        let dir = try makeTempDir("multi-bg")
        let zipURL = dir.appendingPathComponent("multi-bg.zip")
        let bg1 = Data([0xFF, 0xD8, 0x01])
        let bg2 = Data([0xFF, 0xD8, 0x02])
        let path1 = "backgrounds/image-11111111-1111-1111-1111-111111111111.jpg"
        let path2 = "backgrounds/image-22222222-2222-2222-2222-222222222222.jpg"
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [(path1, bg1), (path2, bg2)])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest),
            ZipSpec(name: path1, data: bg1),
            ZipSpec(name: path2, data: bg2),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected multiple wallpapers rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .multipleWallpapers)
        }
    }

    func testInspectRejectsUnknownPrefFile() async throws {
        let dir = try makeTempDir("unknown-pref")
        let zipURL = dir.appendingPathComponent("unknown-pref.zip")
        let payload = try PreferencesCodec.encode(["k": .string("v")])
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [("prefs/rogue_pref.json", payload)])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest),
            ZipSpec(name: "prefs/rogue_pref.json", data: payload),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected unknown preference rejection")
        } catch let error as AppBackupError {
            if case .disallowedPath = error { return }
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testInspectRejectsEntryLargerThan32MiB() async throws {
        let dir = try makeTempDir("oversized")
        let zipURL = dir.appendingPathComponent("bomb.zip")
        let oversized = Data(count: 32 * 1024 * 1024 + 1) // compresses cleanly to ~33 KiB via deflate
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [("files/bean_metadata_v1.json", oversized)])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest, deflate: true),
            ZipSpec(name: "files/bean_metadata_v1.json", data: oversized, deflate: true),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected >32 MiB entry rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .entryTooLarge(path: "files/bean_metadata_v1.json"))
        }
    }

    func testInspectRejectsForgedHeaderZipBombAndTooManyEntries() async throws {
        let dir = try makeTempDir("bomb-and-count")
        // 1. Forged tiny uncompressed size in local + central headers hiding a 1 MiB deflate stream
        let bombZip = dir.appendingPathComponent("forged-bomb.zip")
        let realPayload = Data(count: 1024 * 1024)
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [("files/bean_metadata_v1.json", Data(count: 10))])
        try writeCustomZip(to: bombZip, entries: [
            ZipSpec(name: "manifest.json", data: manifest, deflate: true),
            ZipSpec(name: "files/bean_metadata_v1.json", data: realPayload, deflate: true, forgedUncompressedSize: 10),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: bombZip)
            XCTFail("Expected forged-header bomb rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .sizeMismatch(path: "files/bean_metadata_v1.json"))
        }

        // 2. Archive exceeding 10,000 entries
        let manyZip = dir.appendingPathComponent("many.zip")
        var specs: [ZipSpec] = [
            ZipSpec(name: "manifest.json", data: makeManifestJSON(schemaVersion: 1, entries: [])),
        ]
        specs.reserveCapacity(AppBackupSpec.maxEntryCount + 1)
        for index in 0..<AppBackupSpec.maxEntryCount {
            specs.append(ZipSpec(name: "files/shot_samples/samples-\(index).tsv", data: Data()))
        }
        try writeCustomZip(to: manyZip, entries: specs)
        do {
            _ = try await engine.inspectBackup(at: manyZip)
            XCTFail("Expected tooManyEntries rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .tooManyEntries)
        }
    }

    func testInspectRejectsFutureSchemaVersion() async throws {
        let dir = try makeTempDir("future-schema")
        let zipURL = dir.appendingPathComponent("v2.zip")
        let manifest = makeManifestJSON(schemaVersion: 2, entries: [])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected unsupportedVersion(2)")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .unsupportedVersion(2))
        }
    }

    func testInspectRejectsZipSymlinkEntry() async throws {
        let dir = try makeTempDir("zip-symlink")
        let zipURL = dir.appendingPathComponent("symlink.zip")
        let payload = Data("/etc/passwd".utf8)
        let manifest = makeManifestJSON(schemaVersion: 1, entries: [("files/bean_metadata_v1.json", payload)])
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest),
            ZipSpec(name: "files/bean_metadata_v1.json", data: payload, externalAttrs: UInt32(0o120777) << 16),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: zipURL)
            XCTFail("Expected symlink rejection for ZIP entry")
        } catch let error as AppBackupError {
            if case .symlinkDetected = error { return }
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testInspectRejectsMalformedPassthroughDocumentAndPrefsJSON() async throws {
        let dir = try makeTempDir("malformed")

        // Bad bean_sync_links_v1.json checksum
        let badSync = Data(#"{"schema":1,"payload":{"links":{},"peers":{}},"checksum":"0000000000000000000000000000000000000000000000000000000000000000"}"#.utf8)
        let badSyncZip = dir.appendingPathComponent("bad-sync.zip")
        try writeCustomZip(to: badSyncZip, entries: [
            ZipSpec(name: "manifest.json", data: makeManifestJSON(schemaVersion: 1, entries: [("files/bean_sync_links_v1.json", badSync)])),
            ZipSpec(name: "files/bean_sync_links_v1.json", data: badSync),
        ])

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        do {
            _ = try await engine.inspectBackup(at: badSyncZip)
            XCTFail("Expected invalidPassthroughDocument")
        } catch let error as AppBackupError {
            if case .invalidPassthroughDocument(let fileName, _) = error {
                XCTAssertEqual(fileName, "bean_sync_links_v1.json")
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Bad prefs/*.json
        let badPref = Data(#"{"entries":[{"key":"x","type":"BOGUS","value":1}]}"#.utf8)
        let badPrefZip = dir.appendingPathComponent("bad-pref.zip")
        try writeCustomZip(to: badPrefZip, entries: [
            ZipSpec(name: "manifest.json", data: makeManifestJSON(schemaVersion: 1, entries: [("prefs/appearance.json", badPref)])),
            ZipSpec(name: "prefs/appearance.json", data: badPref),
        ])
        do {
            _ = try await engine.inspectBackup(at: badPrefZip)
            XCTFail("Expected invalidPreferences")
        } catch let error as AppBackupError {
            if case .invalidPreferences(let path, _) = error {
                XCTAssertEqual(path, "prefs/appearance.json")
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testInspectAndRestoreAcceptAndroidDataDescriptorZip() async throws {
        let dir = try makeTempDir("android-dd")
        let zipURL = dir.appendingPathComponent("android-style.zip")
        let meta = Data(#"{"from":"android"}"#.utf8)
        let pref = try PreferencesCodec.encode(["dark": .bool(true)])
        let manifest = makeManifestJSON(
            schemaVersion: 1,
            entries: [("files/bean_metadata_v1.json", meta), ("prefs/appearance.json", pref)]
        )
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: manifest, deflate: true, useDataDescriptor: true),
            ZipSpec(name: "files/bean_metadata_v1.json", data: meta, deflate: true, useDataDescriptor: true),
            ZipSpec(name: "prefs/appearance.json", data: pref, deflate: true, useDataDescriptor: true),
        ])

        let sandbox = try makeSandbox()
        let engine = AppBackupEngine(sandbox: sandbox)
        let inspected = try await engine.inspectBackup(at: zipURL)
        XCTAssertEqual(inspected.entries.count, 2)

        _ = try await engine.restoreBackup(from: zipURL, isDeviceOperationActive: false)
        XCTAssertEqual(
            try DurableFileStore.readData(at: sandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")),
            meta
        )
        let appearance = try await PreferencesStore(sandbox: sandbox).readEntries(group: .appearance)
        XCTAssertEqual(appearance["dark"], .bool(true))
    }

    func testRestoreBlocksDuringActiveDeviceOperation() async throws {
        let sandbox = try makeSandbox()
        let dir = try makeTempDir("active-op")
        let zipURL = dir.appendingPathComponent("empty.zip")
        try writeCustomZip(to: zipURL, entries: [
            ZipSpec(name: "manifest.json", data: makeManifestJSON(schemaVersion: 1, entries: [])),
        ])

        let engine = AppBackupEngine(sandbox: sandbox)
        do {
            _ = try await engine.restoreBackup(from: zipURL, isDeviceOperationActive: true)
            XCTFail("Expected deviceOperationActive block")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .deviceOperationActive)
        }
    }

    func testExportAndRestoreRejectSymlinkInsideSandbox() async throws {
        let sandbox = try makeSandbox()
        let outsideFile = try makeTempDir("outside").appendingPathComponent("secret.txt")
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(data: Data("secret".utf8), to: outsideFile))
        let symlinkURL = sandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideFile)

        let dir = try makeTempDir("symlink-sandbox")
        let exportURL = dir.appendingPathComponent("out.zip")
        let engine = AppBackupEngine(sandbox: sandbox)

        do {
            _ = try await engine.exportBackup(kind: .manual, appInfo: sampleAppInfo(), to: exportURL)
            XCTFail("Expected symlink rejection on export")
        } catch let error as AppBackupError {
            if case .symlinkDetected = error {
                // expected
            } else {
                XCTFail("Unexpected export error: \(error)")
            }
        }

        let validZip = dir.appendingPathComponent("valid.zip")
        let meta = Data(#"{"ok":true}"#.utf8)
        try writeCustomZip(to: validZip, entries: [
            ZipSpec(name: "manifest.json", data: makeManifestJSON(schemaVersion: 1, entries: [("files/bean_metadata_v1.json", meta)])),
            ZipSpec(name: "files/bean_metadata_v1.json", data: meta),
        ])

        do {
            _ = try await engine.restoreBackup(from: validZip, isDeviceOperationActive: false)
            XCTFail("Expected symlink rejection on restore")
        } catch let error as AppBackupError {
            if case .symlinkDetected = error {
                // expected
            } else {
                XCTFail("Unexpected restore error: \(error)")
            }
        }
        // Outside symlink target must remain untouched
        XCTAssertEqual(try DurableFileStore.readData(at: outsideFile), Data("secret".utf8))
    }

    // MARK: - Mid-Restore Failure Full Rollback

    func testRestoreRollsBackFullSnapshotOnMidRestoreWriteFailure() async throws {
        let sourceSandbox = try makeSandbox()
        let sourcePrefs = PreferencesStore(sandbox: sourceSandbox)
        let sourceShotStore = try ShotHistoryStore(sandbox: sourceSandbox, nowMs: { 1_733_810_100_000 })
        let backupShotId = try await sourceShotStore.begin(curveId: "manual", atMs: 1_733_810_000_000, slot: 6)
        try await sourceShotStore.transition(status: .ended, reason: "done", atMs: 1_733_810_020_000)
        let backupWallpaperId = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data(#"{"state":"from-backup"}"#.utf8),
            to: sourceSandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data("backup-sample".utf8),
            to: sourceSandbox.samplesDirectory.appendingPathComponent("samples-\(backupShotId).tsv")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: Data([0xFF, 0xD8, 0x99]),
            to: sourceSandbox.backgroundsDirectory.appendingPathComponent("image-\(backupWallpaperId).jpg")
        ))
        try await sourcePrefs.writeEntries(["applied": .string("photo:\(backupWallpaperId)|20")], group: .pageBackground)
        try await sourcePrefs.writeEntries(["dark": .bool(true)], group: .appearance)

        let dir = try makeTempDir("rollback")
        let archiveURL = dir.appendingPathComponent("source.zip")
        _ = try await AppBackupEngine(
            sandbox: sourceSandbox,
            preferencesStore: sourcePrefs,
            shotHistoryStore: sourceShotStore
        ).exportBackup(kind: .manual, appInfo: sampleAppInfo(), to: archiveURL)

        // Seed target sandbox with "before" state
        let targetSandbox = try makeSandbox()
        let targetPrefs = PreferencesStore(sandbox: targetSandbox)
        let targetShotStore = try ShotHistoryStore(sandbox: targetSandbox, nowMs: { 1_733_810_200_000 })
        let beforeShotId = try await targetShotStore.begin(curveId: "manual", atMs: 1_733_800_000_000, slot: 6)
        try await targetShotStore.transition(status: .ended, reason: "done", atMs: 1_733_800_015_000)
        let beforeWallpaperId = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let beforeMeta = Data(#"{"state":"before"}"#.utf8)
        let beforeSample = Data("before-sample".utf8)
        let beforeWallpaper = Data([0xFF, 0xD8, 0x11])
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: beforeMeta,
            to: targetSandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: beforeSample,
            to: targetSandbox.samplesDirectory.appendingPathComponent("samples-\(beforeShotId).tsv")
        ))
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(
            data: beforeWallpaper,
            to: targetSandbox.backgroundsDirectory.appendingPathComponent("image-\(beforeWallpaperId).jpg")
        ))
        try await targetPrefs.writeEntries(["applied": .string("photo:\(beforeWallpaperId)|18")], group: .pageBackground)
        try await targetPrefs.writeEntries(["dark": .bool(false)], group: .appearance)

        let failedOnce = LockedFlag()
        let hooks = AppBackupRestoreHooks(
            writeData: { url, data in
                if url.lastPathComponent == "appearance.json", failedOnce.tripOnce() {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            },
            removeFile: { url in
                DurableFileStore.removeDurable(at: url)
            }
        )
        let targetEngine = AppBackupEngine(
            sandbox: targetSandbox,
            preferencesStore: targetPrefs,
            shotHistoryStore: targetShotStore,
            restoreHooks: hooks
        )

        do {
            _ = try await targetEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)
            XCTFail("Expected simulated mid-restore failure")
        } catch let error as AppBackupError {
            if case .restoreFailed = error {
                // expected
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Everything must be rolled back to the exact "before" snapshot
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.filesDirectory.appendingPathComponent("bean_metadata_v1.json")),
            beforeMeta
        )
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.samplesDirectory.appendingPathComponent("samples-\(beforeShotId).tsv")),
            beforeSample
        )
        XCTAssertNil(
            try DurableFileStore.readData(at: targetSandbox.samplesDirectory.appendingPathComponent("samples-\(backupShotId).tsv"))
        )
        XCTAssertEqual(
            try DurableFileStore.readData(at: targetSandbox.backgroundsDirectory.appendingPathComponent("image-\(beforeWallpaperId).jpg")),
            beforeWallpaper
        )
        XCTAssertNil(
            try DurableFileStore.readData(at: targetSandbox.backgroundsDirectory.appendingPathComponent("image-\(backupWallpaperId).jpg"))
        )
        let restoredAppearance = try await targetPrefs.readEntries(group: .appearance)
        XCTAssertEqual(restoredAppearance["dark"], .bool(false))
        let restoredShotIds = await targetShotStore.entries().map(\.id)
        XCTAssertEqual(restoredShotIds, [beforeShotId])
    }

    func testRollbackRestoresRawShotHistoryTSVWhenImportBackupTSVThrows() async throws {
        // Source backup carries a real shot + timing sidecar so applyRestore mutates timingURL first.
        let sourceSandbox = try makeSandbox()
        let sourcePrefs = PreferencesStore(sandbox: sourceSandbox)
        let sourceShotStore = try ShotHistoryStore(sandbox: sourceSandbox, nowMs: { 1_733_810_100_000 })
        let backupShotId = try await sourceShotStore.begin(curveId: "manual", atMs: 1_733_810_000_000, slot: 6)
        try await sourceShotStore.transition(
            status: .ended,
            reason: "done",
            atMs: 1_733_810_020_000,
            timing: ShotTimingEvidence(shotId: backupShotId, seconds: 20, sampleCoverageMs: 20_000, interrupted: false)
        )
        let dir = try makeTempDir("rollback-raw-tsv")
        let archiveURL = dir.appendingPathComponent("source-with-timing.zip")
        _ = try await AppBackupEngine(
            sandbox: sourceSandbox,
            preferencesStore: sourcePrefs,
            shotHistoryStore: sourceShotStore
        ).exportBackup(kind: .manual, appInfo: sampleAppInfo(), to: archiveURL)

        // Target sandbox has an unrecognized row in entries_v1.tsv and no timing sidecar.
        // During rollback, shotHistoryStore.importBackupTSV throws unrecognizedHistoryRows;
        // raw TSV rollback must still restore entries_v1.tsv and remove the backup's timing sidecar.
        let targetSandbox = try makeSandbox()
        let targetShotStore = try ShotHistoryStore(sandbox: targetSandbox, nowMs: { 1_733_810_200_000 })
        let histURL = targetSandbox.historyDirectory.appendingPathComponent("entries_v1.tsv")
        let timingURL = targetSandbox.historyDirectory.appendingPathComponent("machine_timing_evidence_v1.tsv")
        let originalRawHistory = Data("unrecognized-legacy-row\n".utf8)
        XCTAssertTrue(DurableFileStore.writeAtomicDurable(data: originalRawHistory, to: histURL))
        XCTAssertNil(try DurableFileStore.readData(at: timingURL))

        let failedHistoryWriteOnce = LockedFlag()
        let hooks = AppBackupRestoreHooks(
            writeData: { url, data in
                if url.lastPathComponent == "entries_v1.tsv", failedHistoryWriteOnce.tripOnce() {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            },
            removeFile: { url in
                DurableFileStore.removeDurable(at: url)
            }
        )
        let targetEngine = AppBackupEngine(
            sandbox: targetSandbox,
            shotHistoryStore: targetShotStore,
            restoreHooks: hooks
        )

        do {
            _ = try await targetEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)
            XCTFail("Expected restore failure")
        } catch let error as AppBackupError {
            if case .restoreFailed(let detail) = error {
                XCTAssertTrue(detail.contains("unrecognizedHistoryRows"), "Expected importBackupTSV error detail: \(detail)")
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Disk TSV files must be rolled back verbatim despite importBackupTSV throwing.
        XCTAssertEqual(try DurableFileStore.readData(at: histURL), originalRawHistory)
        XCTAssertNil(try DurableFileStore.readData(at: timingURL))
    }

    func testInspectRollbackRemovesAbsentShotHistoryFilesInsteadOfLeavingEmptyFile() async throws {
        let sourceSandbox = try makeSandbox()
        let sourcePrefs = PreferencesStore(sandbox: sourceSandbox)
        let sourceShotStore = try ShotHistoryStore(sandbox: sourceSandbox, nowMs: { 1_733_810_100_000 })
        let backupShotId = try await sourceShotStore.begin(curveId: "manual", atMs: 1_733_810_000_000, slot: 6)
        try await sourceShotStore.transition(
            status: .ended,
            reason: "done",
            atMs: 1_733_810_020_000,
            timing: ShotTimingEvidence(shotId: backupShotId, seconds: 20, sampleCoverageMs: 20_000, interrupted: false)
        )
        let dir = try makeTempDir("rollback-absent-tsv")
        let archiveURL = dir.appendingPathComponent("source.zip")
        _ = try await AppBackupEngine(
            sandbox: sourceSandbox,
            preferencesStore: sourcePrefs,
            shotHistoryStore: sourceShotStore
        ).exportBackup(kind: .manual, appInfo: sampleAppInfo(), to: archiveURL)

        let targetSandbox = try makeSandbox()
        let targetShotStore = try ShotHistoryStore(sandbox: targetSandbox, nowMs: { 1_733_810_200_000 })
        let histURL = targetSandbox.historyDirectory.appendingPathComponent("entries_v1.tsv")
        let timingURL = targetSandbox.historyDirectory.appendingPathComponent("machine_timing_evidence_v1.tsv")
        XCTAssertNil(try DurableFileStore.readData(at: histURL))
        XCTAssertNil(try DurableFileStore.readData(at: timingURL))

        let failedHistoryWriteOnce = LockedFlag()
        let hooks = AppBackupRestoreHooks(
            writeData: { url, data in
                if url.lastPathComponent == "entries_v1.tsv", failedHistoryWriteOnce.tripOnce() {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            },
            removeFile: { url in
                DurableFileStore.removeDurable(at: url)
            }
        )
        let targetEngine = AppBackupEngine(
            sandbox: targetSandbox,
            shotHistoryStore: targetShotStore,
            restoreHooks: hooks
        )

        do {
            _ = try await targetEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)
            XCTFail("Expected restore failure")
        } catch let error as AppBackupError {
            if case .restoreFailed = error {
                // expected
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertNil(try DurableFileStore.readData(at: histURL))
        XCTAssertNil(try DurableFileStore.readData(at: timingURL))
        let remaining = await targetShotStore.entries()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testInspectRejectsOversizedAndMismatchedCentralDirectoryWithoutBulkAllocation() async throws {
        let dir = try makeTempDir("bad-cd")
        let engine = AppBackupEngine(sandbox: try makeSandbox())

        // 1. Sparse archive claiming a 32 MiB central directory (> 16 MiB cap) with 0 entries.
        let hugeCdURL = dir.appendingPathComponent("huge-cd.zip")
        let hugeCdSize: UInt32 = 32 * 1024 * 1024
        FileManager.default.createFile(atPath: hugeCdURL.path, contents: nil)
        let hugeHandle = try FileHandle(forWritingTo: hugeCdURL)
        var hugeEOCD = Data()
        appendU32(0x06054B50, to: &hugeEOCD)
        appendU16(0, to: &hugeEOCD)
        appendU16(0, to: &hugeEOCD)
        appendU16(0, to: &hugeEOCD)
        appendU16(0, to: &hugeEOCD)
        appendU32(hugeCdSize, to: &hugeEOCD)
        appendU32(0, to: &hugeEOCD)
        appendU16(0, to: &hugeEOCD)
        try hugeHandle.seek(toOffset: UInt64(hugeCdSize))
        try hugeHandle.write(contentsOf: hugeEOCD)
        try hugeHandle.close()

        do {
            _ = try await engine.inspectBackup(at: hugeCdURL)
            XCTFail("Expected oversized central directory rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .invalidArchive("central directory exceeds size limit"))
        }

        // 2. Archive claiming 0 entries with 128 KiB of central directory padding (under 16 MiB cap).
        let mismatchCdURL = dir.appendingPathComponent("mismatch-cd.zip")
        let paddedCdSize: UInt32 = 128 * 1024
        var mismatchData = Data(count: Int(paddedCdSize))
        appendU32(0x06054B50, to: &mismatchData)
        appendU16(0, to: &mismatchData)
        appendU16(0, to: &mismatchData)
        appendU16(0, to: &mismatchData)
        appendU16(0, to: &mismatchData)
        appendU32(paddedCdSize, to: &mismatchData)
        appendU32(0, to: &mismatchData)
        appendU16(0, to: &mismatchData)
        try mismatchData.write(to: mismatchCdURL, options: .atomic)

        do {
            _ = try await engine.inspectBackup(at: mismatchCdURL)
            XCTFail("Expected mismatched central directory rejection")
        } catch let error as AppBackupError {
            XCTAssertEqual(error, .invalidArchive("trailing garbage in central directory"))
        }
    }

    // MARK: - 5-Copy Auto-Rotation & PERMISSION_LOST Schedule

    func testPruneAutoBackupsKeepsFiveNewestAndIgnoresManualAndUnrelatedFiles() throws {
        let dir = try makeTempDir("rotation")
        let fm = FileManager.default
        let names = [
            "openhoyi-auto-backup-20261201-090000.zip",
            "openhoyi-auto-backup-20261202-090000.zip",
            "openhoyi-auto-backup-20261203-090000.zip",
            "openhoyi-auto-backup-20261204-090000.zip",
            "openhoyi-auto-backup-20261205-090000.zip",
            "openhoyi-auto-backup-20261206-090000.zip",
            "openhoyi-auto-backup-20261207-090000.zip",
            "openhoyi-backup-20261201-080000.zip",
            "openhoyi-backup-20261101-080000.zip",
            "user-notes.zip",
        ]
        for (idx, name) in names.enumerated() {
            let url = dir.appendingPathComponent(name)
            try Data("zip-\(idx)".utf8).write(to: url)
            try fm.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx * 60))],
                ofItemAtPath: url.path
            )
        }

        let engine = AppBackupEngine(sandbox: try makeSandbox())
        let deleted = try engine.pruneAutoBackups(in: dir, retention: 5)
        XCTAssertEqual(
            deleted.map(\.lastPathComponent),
            [
                "openhoyi-auto-backup-20261202-090000.zip",
                "openhoyi-auto-backup-20261201-090000.zip",
            ]
        )

        let remaining = Set(try fm.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(
            remaining,
            Set([
                "openhoyi-auto-backup-20261203-090000.zip",
                "openhoyi-auto-backup-20261204-090000.zip",
                "openhoyi-auto-backup-20261205-090000.zip",
                "openhoyi-auto-backup-20261206-090000.zip",
                "openhoyi-auto-backup-20261207-090000.zip",
                "openhoyi-backup-20261201-080000.zip",
                "openhoyi-backup-20261101-080000.zip",
                "user-notes.zip",
            ])
        )
    }

    func testAutoBackupScheduleStateAndPermissionLostHalt() {
        var state = AutoBackupScheduleState(
            autoEnabled: true,
            folderLabel: "iCloud Backups",
            interval: .daily,
            lastAutoBackupAtMs: nil,
            lastAutoOutcome: .none
        )
        XCTAssertTrue(state.isDue(nowMs: 1_000_000))

        // Disabled or missing folder
        var disabled = state
        disabled.autoEnabled = false
        XCTAssertFalse(disabled.isDue(nowMs: 1_000_000))
        var noFolder = state
        noFolder.folderLabel = nil
        XCTAssertFalse(noFolder.isDue(nowMs: 1_000_000))

        // Interval boundaries: daily / every_3_days / weekly + clock rollback guard
        let last: Int64 = 10_000_000
        state.recordAutoSuccess(atMs: last)
        XCTAssertEqual(state.lastAutoOutcome, .success)
        XCTAssertFalse(state.isDue(nowMs: last - 1))
        XCTAssertFalse(state.isDue(nowMs: last + AppBackupInterval.daily.intervalMs - 1))
        XCTAssertTrue(state.isDue(nowMs: last + AppBackupInterval.daily.intervalMs))

        state.interval = .every3Days
        XCTAssertFalse(state.isDue(nowMs: last + AppBackupInterval.daily.intervalMs))
        XCTAssertTrue(state.isDue(nowMs: last + AppBackupInterval.every3Days.intervalMs))

        state.interval = .weekly
        XCTAssertFalse(state.isDue(nowMs: last + AppBackupInterval.every3Days.intervalMs))
        XCTAssertTrue(state.isDue(nowMs: last + AppBackupInterval.weekly.intervalMs))

        // PERMISSION_LOST halts scheduling until re-authorized
        state.markPermissionLost(error: "bookmark revoked")
        XCTAssertEqual(state.lastAutoOutcome, .permissionLost)
        XCTAssertFalse(state.isDue(nowMs: last + AppBackupInterval.weekly.intervalMs * 10))

        // Re-authorization clears PERMISSION_LOST and resumes scheduling
        state.markAuthorized(folderLabel: "iCloud Backups", bookmarkData: Data([0x01, 0x02]))
        XCTAssertEqual(state.lastAutoOutcome, .none)
        XCTAssertNil(state.lastAutoError)
        XCTAssertTrue(state.isDue(nowMs: last + AppBackupInterval.weekly.intervalMs))
    }

    // MARK: - Test ZIP Helpers

    private struct ZipSpec {
        let name: String
        let data: Data
        var deflate: Bool = false
        var useDataDescriptor: Bool = false
        var externalAttrs: UInt32 = UInt32(0o100644) << 16
        var forgedUncompressedSize: UInt32? = nil
    }

    private func makeManifestJSON(schemaVersion: Int, entries: [(String, Data)]) -> Data {
        let entryRows: [[String: Any]] = entries.map { path, data in
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return [
                "path": path,
                "size": data.count,
                "sha256": digest,
            ]
        }
        let root: [String: Any] = [
            "format": "openhoyi-app-backup",
            "schemaVersion": schemaVersion,
            "createdAtMs": 1_733_800_000_000,
            "appVersionName": "0.2.0-test",
            "appVersionCode": 254,
            "appBuildType": "mock",
            "backupKind": "manual",
            "summary": [
                "customCurves": 0,
                "curveSequences": 0,
                "beans": 0,
                "shots": 0,
                "shotSamples": 0,
                "hasCustomWallpaper": false,
                "preferenceGroups": 0,
            ],
            "entries": entryRows,
        ]
        return try! JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    private func writeCustomZip(to url: URL, entries: [ZipSpec]) throws {
        var out = Data()
        struct CD {
            let name: Data
            let flags: UInt16
            let method: UInt16
            let crc: UInt32
            let compSize: UInt32
            let uncompSize: UInt32
            let externalAttrs: UInt32
            let offset: UInt32
        }
        var centralDir: [CD] = []
        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let checksum = computeCRC32(entry.data)
            let method: UInt16 = entry.deflate ? 8 : 0
            let payload = entry.deflate ? try rawDeflate(entry.data) : entry.data
            let flags: UInt16 = 0x0800 | (entry.useDataDescriptor ? 0x0008 : 0)
            let offset = UInt32(out.count)

            appendU32(0x04034B50, to: &out)
            appendU16(20, to: &out)
            appendU16(flags, to: &out)
            appendU16(method, to: &out)
            appendU16(0, to: &out)
            appendU16(0x0021, to: &out)
            let declaredUncompSize = entry.forgedUncompressedSize ?? UInt32(entry.data.count)
            appendU32(entry.useDataDescriptor ? 0 : checksum, to: &out)
            appendU32(entry.useDataDescriptor ? 0 : UInt32(payload.count), to: &out)
            appendU32(entry.useDataDescriptor ? 0 : declaredUncompSize, to: &out)
            appendU16(UInt16(nameBytes.count), to: &out)
            appendU16(0, to: &out)
            out.append(nameBytes)
            out.append(payload)
            if entry.useDataDescriptor {
                appendU32(0x08074B50, to: &out)
                appendU32(checksum, to: &out)
                appendU32(UInt32(payload.count), to: &out)
                appendU32(declaredUncompSize, to: &out)
            }
            centralDir.append(CD(
                name: nameBytes,
                flags: flags,
                method: method,
                crc: checksum,
                compSize: UInt32(payload.count),
                uncompSize: declaredUncompSize,
                externalAttrs: entry.externalAttrs,
                offset: offset
            ))
        }
        let cdOffset = UInt32(out.count)
        for cd in centralDir {
            appendU32(0x02014B50, to: &out)
            appendU16(0x0314, to: &out)
            appendU16(20, to: &out)
            appendU16(cd.flags, to: &out)
            appendU16(cd.method, to: &out)
            appendU16(0, to: &out)
            appendU16(0x0021, to: &out)
            appendU32(cd.crc, to: &out)
            appendU32(cd.compSize, to: &out)
            appendU32(cd.uncompSize, to: &out)
            appendU16(UInt16(cd.name.count), to: &out)
            appendU16(0, to: &out)
            appendU16(0, to: &out)
            appendU16(0, to: &out)
            appendU16(0, to: &out)
            appendU32(cd.externalAttrs, to: &out)
            appendU32(cd.offset, to: &out)
            out.append(cd.name)
        }
        let cdSize = UInt32(out.count) - cdOffset
        appendU32(0x06054B50, to: &out)
        appendU16(0, to: &out)
        appendU16(0, to: &out)
        appendU16(UInt16(centralDir.count), to: &out)
        appendU16(UInt16(centralDir.count), to: &out)
        appendU32(cdSize, to: &out)
        appendU32(cdOffset, to: &out)
        appendU16(0, to: &out)
        try out.write(to: url, options: .atomic)
    }

    private func computeCRC32(_ data: Data) -> UInt32 {
        #if canImport(zlib)
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                return UInt32(truncatingIfNeeded: crc32(0, nil, 0))
            }
            return UInt32(truncatingIfNeeded: crc32(0, base, uInt(raw.count)))
        }
        #else
        return 0
        #endif
    }

    private func rawDeflate(_ data: Data) throws -> Data {
        #if canImport(zlib)
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw NSError(domain: "zlib", code: -1)
        }
        defer { _ = deflateEnd(&stream) }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        try data.withUnsafeBytes { rawIn in
            if let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                stream.next_in = UnsafeMutablePointer(mutating: base)
                stream.avail_in = uInt(rawIn.count)
            }
            var status: Int32 = Z_OK
            while status != Z_STREAM_END {
                let produced = buffer.withUnsafeMutableBytes { rawOut -> Int in
                    stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    stream.avail_out = uInt(rawOut.count)
                    status = deflate(&stream, Z_FINISH)
                    return rawOut.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
                if status != Z_OK && status != Z_STREAM_END {
                    throw NSError(domain: "zlib", code: Int(status))
                }
            }
        }
        return output
        #else
        return data
        #endif
    }

    private func readZipEntryNamesInOrder(at url: URL) throws -> [String] {
        let data = try Data(contentsOf: url)
        var offset = 0
        var names: [String] = []
        while offset + 30 <= data.count {
            let sig = readU32(data, at: offset)
            if sig != 0x04034B50 { break }
            let compSize = Int(readU32(data, at: offset + 18))
            let nameLen = Int(readU16(data, at: offset + 26))
            let extraLen = Int(readU16(data, at: offset + 28))
            let nameStart = offset + 30
            let nameEnd = nameStart + nameLen
            names.append(String(decoding: data[nameStart..<nameEnd], as: UTF8.self))
            offset = nameEnd + extraLen + compSize
        }
        return names
    }

    private func readZipEntryData(at url: URL, named target: String) throws -> Data {
        let data = try Data(contentsOf: url)
        var offset = 0
        while offset + 30 <= data.count {
            let sig = readU32(data, at: offset)
            if sig != 0x04034B50 { break }
            let method = readU16(data, at: offset + 8)
            let compSize = Int(readU32(data, at: offset + 18))
            let nameLen = Int(readU16(data, at: offset + 26))
            let extraLen = Int(readU16(data, at: offset + 28))
            let nameStart = offset + 30
            let nameEnd = nameStart + nameLen
            let name = String(decoding: data[nameStart..<nameEnd], as: UTF8.self)
            let bodyStart = nameEnd + extraLen
            let bodyEnd = bodyStart + compSize
            if name == target {
                let body = data[bodyStart..<bodyEnd]
                if method == 0 { return Data(body) }
                return try rawInflate(Data(body))
            }
            offset = bodyEnd
        }
        throw NSError(domain: "zip", code: -1)
    }

    private func rawInflate(_ data: Data) throws -> Data {
        #if canImport(zlib)
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw NSError(domain: "zlib", code: -2)
        }
        defer { _ = inflateEnd(&stream) }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        try data.withUnsafeBytes { rawIn in
            guard let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(rawIn.count)
            var status: Int32 = Z_OK
            while status != Z_STREAM_END {
                let produced = buffer.withUnsafeMutableBytes { rawOut -> Int in
                    stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    stream.avail_out = uInt(rawOut.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return rawOut.count - Int(stream.avail_out)
                }
                if produced > 0 { output.append(contentsOf: buffer[0..<produced]) }
                if status != Z_OK && status != Z_STREAM_END {
                    throw NSError(domain: "zlib", code: Int(status))
                }
            }
        }
        return output
        #else
        return data
        #endif
    }

    private func appendU16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func readU16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readU32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var tripped = false

    func tripOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if tripped { return false }
        tripped = true
        return true
    }
}
