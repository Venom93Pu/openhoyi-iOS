import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiData
import HoyiSession

@Suite("M5c Task 1: StorageSandbox.networkDirectory, BeanSyncLinkStore, and 23-Group Backup Isolation")
struct M5cSandboxAndBeanSyncLinksTests {
    private func makeTempDir(prefix: String = "m5c-sandbox") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    @Test("storageSandboxPreparesPrivateBackupExcludedNetworkDirectoryAndRejectsSymlink")
    func storageSandboxPreparesPrivateBackupExcludedNetworkDirectoryAndRejectsSymlink() throws {
        let base = try makeTempDir(prefix: "m5c-net-dir")
        defer { try? FileManager.default.removeItem(at: base) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: base)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: base)

        #expect(liveSandbox.networkDirectory == liveSandbox.rootDirectory.appendingPathComponent("network", isDirectory: true))
        #expect(mockSandbox.networkDirectory == mockSandbox.rootDirectory.appendingPathComponent("network", isDirectory: true))
        #expect(liveSandbox.allSubdirectories.contains(liveSandbox.networkDirectory))
        #expect(mockSandbox.allSubdirectories.contains(mockSandbox.networkDirectory))
        #expect(liveSandbox.contains(liveSandbox.networkDirectory))
        #expect(!liveSandbox.contains(mockSandbox.networkDirectory))
        #expect(!mockSandbox.contains(liveSandbox.networkDirectory))

        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        for sandbox in [liveSandbox, mockSandbox] {
            var st = stat()
            #expect(lstat(sandbox.networkDirectory.path, &st) == 0)
            #expect((st.st_mode & S_IFMT) == S_IFDIR)
            #expect((st.st_mode & 0o777) == 0o700)

            let values = try sandbox.networkDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true)
        }

        // Relaxed permissions must be tightened back to 0o700 and stay backup-excluded.
        #expect(chmod(mockSandbox.networkDirectory.path, 0o755) == 0)
        try mockSandbox.prepareDirectories()
        var tightenedStat = stat()
        #expect(lstat(mockSandbox.networkDirectory.path, &tightenedStat) == 0)
        #expect((tightenedStat.st_mode & 0o777) == 0o700)
        #expect(try mockSandbox.networkDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // Symlink at network/ must be rejected cleanly.
        let symlinkBase = try makeTempDir(prefix: "m5c-net-symlink")
        defer { try? FileManager.default.removeItem(at: symlinkBase) }
        let symlinkSandbox = StorageSandbox(mode: .mock, baseDirectory: symlinkBase)
        try FileManager.default.createDirectory(at: symlinkSandbox.rootDirectory, withIntermediateDirectories: true)
        let outsideTarget = try makeTempDir(prefix: "m5c-outside")
        defer { try? FileManager.default.removeItem(at: outsideTarget) }
        try FileManager.default.createSymbolicLink(at: symlinkSandbox.networkDirectory, withDestinationURL: outsideTarget)

        #expect(throws: StorageSandboxError.symlinkPath(symlinkSandbox.networkDirectory.path)) {
            try symlinkSandbox.prepareDirectories()
        }
    }

    @Test("appBackupSpecExcludesNetworkArtifactsAndKeepsExact23PreferenceGroups")
    func appBackupSpecExcludesNetworkArtifactsAndKeepsExact23PreferenceGroups() {
        #expect(PreferenceGroup.allCases.count == 23)
        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(Set(AppBackupSpec.allPreferences) == Set(PreferenceGroup.allCases.map(\.rawValue)))

        let requiredExclusions = [
            "network/",
            "beanshelf_sync_secrets_v1.json",
            "open_mcp_clients_v1.json",
            "open_mcp_proposals_v1.json",
            "open_mcp_audit_v1.json",
            "open_mcp_events_v1.json",
            "open_mcp_service",
            "lan_device_identity",
        ]
        for artifact in requiredExclusions {
            #expect(AppBackupSpec.excludedArtifacts.contains(artifact))
        }

        #expect(AppBackupSpec.isAllowedArchivePath("network/open_mcp_events_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("network/open_mcp_proposals_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("network/open_mcp_audit_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("files/beanshelf_sync_secrets_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("files/open_mcp_clients_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/open_mcp_service.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/lan_device_identity.json") == false)

        #expect(AppBackupSpec.isAllowedArchivePath("files/bean_sync_links_v1.json") == true)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/beanshelf_sync_prefs.json") == true)
    }

    @Test("beanSyncLinkStoreRoundtripsCanonicalChecksumAndFailsClosedOnCorruption")
    func beanSyncLinkStoreRoundtripsCanonicalChecksumAndFailsClosedOnCorruption() async throws {
        let base = try makeTempDir(prefix: "m5c-sync-links")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let store = try BeanSyncLinkStore(sandbox: sandbox)
        #expect(await store.allLinks().isEmpty)
        #expect(await store.currentEventSeq() == 0)
        #expect(await store.currentBrewSeq() == 0)

        let link = BeanSyncLink(
            linkId: "bs:ext-101",
            localBeanId: "bean-ethiopia",
            localBatchId: "batch-01",
            externalBeanId: "ext-101",
            peerId: "peer-beanshelf-1",
            linkedAtMs: 1_760_000_000_000
        )
        try await store.upsertLink(link)
        #expect(await store.findLink(linkId: "bs:ext-101") == link)
        #expect(await store.findLink(byBatchId: "batch-01") == link)
        #expect(await store.findLink(byExternalBeanId: "ext-101") == link)

        let baseline1 = PeerLinkBaseline(
            linkId: "bs:ext-101",
            baselineEventIndex: 3,
            baselineEventIds: ["ev-1", "ev-2"],
            baselineShotIds: ["shot-0"],
            linkedAtMs: 1_760_000_000_000
        )
        let baselineIgnored = PeerLinkBaseline(
            linkId: "bs:ext-101",
            baselineEventIndex: 99,
            baselineEventIds: ["ev-99"],
            baselineShotIds: [],
            linkedAtMs: 1_760_000_999_000
        )
        try await store.recordBaseline(peerId: "peer-beanshelf-1", baseline: baseline1)
        try await store.recordBaseline(peerId: "peer-beanshelf-1", baseline: baselineIgnored)
        #expect(await store.peerCursor(peerId: "peer-beanshelf-1").linkBaselines["bs:ext-101"] == baseline1)

        let bumpedEvent = try await store.nextEventSeq(minValue: 5)
        let bumpedBrew = try await store.bumpBrewSeq()
        #expect(bumpedEvent == 5)
        #expect(bumpedBrew == 1)

        let shotState = PeerShotState(
            shotId: "shot-42",
            linkId: "bs:ext-101",
            syncedAtMs: 1_760_000_010_000,
            revertedPushed: false,
            lastNotesUpdatedAtMs: 1_760_000_012_000
        )
        try await store.commitPeerSync(
            peerId: "peer-beanshelf-1",
            eventSeq: 7,
            brewSeq: 2,
            syncedAtMs: 1_760_000_020_000,
            summary: "同步 1 豆 · 1 出杯",
            syncedShots: [shotState],
            revertedShotIds: []
        )

        let rawData = try Data(contentsOf: store.fileURL)
        try PassthroughDocumentValidator.validateBeanSyncLinks(rawData)

        // Reload in a brand-new actor instance and verify full fidelity.
        let reloaded = try BeanSyncLinkStore(sandbox: sandbox)
        let snap = await reloaded.snapshot()
        #expect(snap.links["bs:ext-101"] == link)
        #expect(snap.serverEventSeq == 7)
        #expect(snap.serverBrewSeq == 2)
        let cursor = await reloaded.peerCursor(peerId: "peer-beanshelf-1")
        #expect(cursor.lastEventSeq == 7)
        #expect(cursor.lastBrewSeq == 2)
        #expect(cursor.lastSyncSummary == "同步 1 豆 · 1 出杯")
        #expect(cursor.linkBaselines["bs:ext-101"] == baseline1)
        #expect(await reloaded.allSyncedShots(peerId: "peer-beanshelf-1")["shot-42"] == shotState)

        // Revert marking & unlinkPeer keep links intact while clearing peer cursor.
        try await reloaded.commitPeerSync(
            peerId: "peer-beanshelf-1",
            eventSeq: 8,
            brewSeq: 3,
            syncedAtMs: 1_760_000_030_000,
            summary: "已撤销 1 条记录",
            syncedShots: [],
            revertedShotIds: ["shot-42"]
        )
        #expect(await reloaded.allSyncedShots(peerId: "peer-beanshelf-1")["shot-42"]?.revertedPushed == true)

        try await reloaded.unlinkPeer(peerId: "peer-beanshelf-1")
        #expect(await reloaded.allPeerCursors().isEmpty)
        #expect(await reloaded.findLink(linkId: "bs:ext-101") == link)

        // Corrupt checksum on disk -> fail-closed on reload & fresh init.
        let tampered = Data(#"{"schema":1,"payload":{"links":{},"peers":{}},"checksum":"0000000000000000000000000000000000000000000000000000000000000000"}"#.utf8)
        #expect(DurableFileStore.writeAtomicDurable(data: tampered, to: store.fileURL))
        do {
            try await reloaded.reloadFromDisk()
            Issue.record("Expected corrupted checksum to fail closed")
        } catch let error as BeanSyncLinkStoreError {
            if case .corruptedDocument = error {
                // expected
            } else {
                Issue.record("Unexpected BeanSyncLinkStoreError: \(error)")
            }
        }
        #expect(throws: BeanSyncLinkStoreError.self) {
            _ = try BeanSyncLinkStore(sandbox: sandbox)
        }
    }

    @Test("backupEngineRoundtripsBeanSyncLinksAndPrefsWhileExcludingNetworkDirectoryAndLocalLanPrefs")
    func backupEngineRoundtripsBeanSyncLinksAndPrefsWhileExcludingNetworkDirectoryAndLocalLanPrefs() async throws {
        let sourceBase = try makeTempDir(prefix: "m5c-backup-src")
        let targetBase = try makeTempDir(prefix: "m5c-backup-dst")
        defer {
            try? FileManager.default.removeItem(at: sourceBase)
            try? FileManager.default.removeItem(at: targetBase)
        }

        let sourceSandbox = StorageSandbox(mode: .mock, baseDirectory: sourceBase)
        let targetSandbox = StorageSandbox(mode: .mock, baseDirectory: targetBase)
        try sourceSandbox.prepareDirectories()
        try targetSandbox.prepareDirectories()

        let sourcePrefs = PreferencesStore(sandbox: sourceSandbox)
        try await sourcePrefs.writeEntries(["enabled": .bool(true)], group: .beanshelfSyncPrefs)
        try await sourcePrefs.writeEntries(["enabled": .bool(true)], group: "open_mcp_service")
        try await sourcePrefs.writeEntries(["alias": .string("工作室主力 iPad")], group: "lan_device_identity")

        let sourceLinks = try BeanSyncLinkStore(sandbox: sourceSandbox)
        try await sourceLinks.upsertLink(BeanSyncLink(
            linkId: "bs:bean-88",
            localBeanId: "local-88",
            localBatchId: "batch-88",
            externalBeanId: "bean-88",
            peerId: "peer-1",
            linkedAtMs: 1_760_000_000_000
        ))
        try await sourceLinks.commitPeerSync(
            peerId: "peer-1",
            eventSeq: 4,
            brewSeq: 1,
            syncedAtMs: 1_760_000_050_000,
            summary: "ok"
        )

        // Seed excluded network runtime files under <root>/network/.
        let srcEventsURL = sourceSandbox.networkDirectory.appendingPathComponent("open_mcp_events_v1.json")
        let srcAuditURL = sourceSandbox.networkDirectory.appendingPathComponent("open_mcp_audit_v1.json")
        #expect(DurableFileStore.writeAtomicDurable(data: Data(#"{"seq":5,"events":[]}"#.utf8), to: srcEventsURL))
        #expect(DurableFileStore.writeAtomicDurable(data: Data(#"{"entries":[]}"#.utf8), to: srcAuditURL))

        let archiveURL = sourceSandbox.exportsDirectory.appendingPathComponent("m5c-isolation-test.zip")
        let sourceEngine = AppBackupEngine(sandbox: sourceSandbox)
        let manifest = try await sourceEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "mock"),
            to: archiveURL
        )

        let exportedPaths = Set(manifest.entries.map(\.path))
        #expect(exportedPaths.contains("files/bean_sync_links_v1.json"))
        #expect(exportedPaths.contains("prefs/beanshelf_sync_prefs.json"))
        #expect(exportedPaths.allSatisfy { !$0.hasPrefix("network/") })
        #expect(!exportedPaths.contains("prefs/open_mcp_service.json"))
        #expect(!exportedPaths.contains("prefs/lan_device_identity.json"))

        // Pre-populate destination network/ file to ensure restore leaves destination network/ untouched.
        let dstNetURL = targetSandbox.networkDirectory.appendingPathComponent("open_mcp_proposals_v1.json")
        let dstNetBytes = Data(#"{"proposals":[{"id":"local-keep"}]}"#.utf8)
        #expect(DurableFileStore.writeAtomicDurable(data: dstNetBytes, to: dstNetURL))

        let targetEngine = AppBackupEngine(sandbox: targetSandbox)
        _ = try await targetEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)

        let restoredLinks = try BeanSyncLinkStore(sandbox: targetSandbox)
        #expect(await restoredLinks.findLink(linkId: "bs:bean-88")?.localBatchId == "batch-88")
        #expect(await restoredLinks.peerCursor(peerId: "peer-1").lastEventSeq == 4)

        let targetPrefs = PreferencesStore(sandbox: targetSandbox)
        #expect(try await targetPrefs.readEntries(group: .beanshelfSyncPrefs)["enabled"] == .bool(true))
        #expect(try await targetPrefs.readEntries(group: "open_mcp_service").isEmpty)
        #expect(try await targetPrefs.readEntries(group: "lan_device_identity").isEmpty)
        #expect(try Data(contentsOf: dstNetURL) == dstNetBytes)
        #expect(!FileManager.default.fileExists(atPath: targetSandbox.networkDirectory.appendingPathComponent("open_mcp_events_v1.json").path))
    }

    @Test("infoPlistRemovesLabelPrinterResidualCopyAndPreservesLocalNetworkKeys")
    func infoPlistRemovesLabelPrinterResidualCopyAndPreservesLocalNetworkKeys() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // HoyiDataTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let plistURL = repoRoot.appendingPathComponent("Config/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let root = try #require(plist as? [String: Any])

        let bluetoothUsage = try #require(root["NSBluetoothAlwaysUsageDescription"] as? String)
        #expect(!bluetoothUsage.localizedCaseInsensitiveContains("label printer"))
        #expect(bluetoothUsage.localizedCaseInsensitiveContains("coffee machine"))
        #expect(bluetoothUsage.localizedCaseInsensitiveContains("scales"))

        let localNetworkUsage = try #require(root["NSLocalNetworkUsageDescription"] as? String)
        #expect(!localNetworkUsage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let bonjourServices = try #require(root["NSBonjourServices"] as? [String])
        #expect(bonjourServices.contains("_openhoyi-sync._tcp"))
        #expect(bonjourServices.contains("_openhoyi-mcp._tcp"))

        let ats = try #require(root["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
    }
}
