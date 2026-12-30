import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiData
import HoyiSession

@Suite("M5b Task 1: StorageSandbox.aiDirectory, ATS Local Networking, and 23-Group Backup Isolation")
struct M5bSandboxAndBackupIsolationTests {
    private func makeTempDir(prefix: String = "m5b-sandbox") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    @Test("storageSandboxPreparesPrivateBackupExcludedAiDirectoryAndRejectsSymlink")
    func storageSandboxPreparesPrivateBackupExcludedAiDirectoryAndRejectsSymlink() throws {
        let base = try makeTempDir(prefix: "m5b-ai-dir")
        defer { try? FileManager.default.removeItem(at: base) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: base)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: base)

        #expect(liveSandbox.aiDirectory == liveSandbox.rootDirectory.appendingPathComponent("ai", isDirectory: true))
        #expect(mockSandbox.aiDirectory == mockSandbox.rootDirectory.appendingPathComponent("ai", isDirectory: true))
        #expect(liveSandbox.allSubdirectories.contains(liveSandbox.aiDirectory))
        #expect(mockSandbox.allSubdirectories.contains(mockSandbox.aiDirectory))
        #expect(liveSandbox.contains(liveSandbox.aiDirectory))
        #expect(!liveSandbox.contains(mockSandbox.aiDirectory))
        #expect(!mockSandbox.contains(liveSandbox.aiDirectory))

        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        for sandbox in [liveSandbox, mockSandbox] {
            var st = stat()
            #expect(lstat(sandbox.aiDirectory.path, &st) == 0)
            #expect((st.st_mode & S_IFMT) == S_IFDIR)
            #expect((st.st_mode & 0o777) == 0o700)

            let values = try sandbox.aiDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true)
        }

        // Pre-existing relaxed permissions on aiDirectory must be tightened back to 0o700 and remain excluded.
        #expect(chmod(mockSandbox.aiDirectory.path, 0o755) == 0)
        try mockSandbox.prepareDirectories()
        var tightenedStat = stat()
        #expect(lstat(mockSandbox.aiDirectory.path, &tightenedStat) == 0)
        #expect((tightenedStat.st_mode & 0o777) == 0o700)
        #expect(try mockSandbox.aiDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // Symlink at ai/ must be rejected cleanly.
        let symlinkBase = try makeTempDir(prefix: "m5b-ai-symlink")
        defer { try? FileManager.default.removeItem(at: symlinkBase) }
        let symlinkSandbox = StorageSandbox(mode: .mock, baseDirectory: symlinkBase)
        try FileManager.default.createDirectory(at: symlinkSandbox.rootDirectory, withIntermediateDirectories: true)
        let outsideTarget = try makeTempDir(prefix: "m5b-outside")
        defer { try? FileManager.default.removeItem(at: outsideTarget) }
        try FileManager.default.createSymbolicLink(at: symlinkSandbox.aiDirectory, withDestinationURL: outsideTarget)

        #expect(throws: StorageSandboxError.symlinkPath(symlinkSandbox.aiDirectory.path)) {
            try symlinkSandbox.prepareDirectories()
        }
    }

    @Test("appBackupSpecExcludesAiDirectoryAndKeepsExact23PreferenceGroups")
    func appBackupSpecExcludesAiDirectoryAndKeepsExact23PreferenceGroups() {
        #expect(PreferenceGroup.allCases.count == 23)
        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(Set(AppBackupSpec.allPreferences) == Set(PreferenceGroup.allCases.map(\.rawValue)))
        #expect(AppBackupSpec.excludedArtifacts.contains("ai/"))
        #expect(AppBackupSpec.isAllowedArchivePath("ai/provider_profiles_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("ai/session/ai_current_session_v1") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("ai/ai-usage-v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/ai_credentials_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/ai_automatic_shot_review_setting_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/ai_consent.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("files/ai_automatic_shot_review_attempts_v1.json") == true)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/ai_reasoning.json") == true)
    }

    @Test("preferencesStoreReadsAndWritesAiReasoningEffortPreservingUnknownKeys")
    func preferencesStoreReadsAndWritesAiReasoningEffortPreservingUnknownKeys() async throws {
        let base = try makeTempDir(prefix: "m5b-prefs-ai-reasoning")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let store = PreferencesStore(sandbox: sandbox)
        #expect(PreferencesStore.aiReasoningEffortKey == "effort")
        #expect(try await store.readAiReasoningEffortRaw() == nil)

        try await store.writeEntries(["future_android_flag": .bool(true)], group: .aiReasoning)
        try await store.writeAiReasoningEffortRaw("high")

        #expect(try await store.readAiReasoningEffortRaw() == "high")
        let allEntries = try await store.readEntries(group: .aiReasoning)
        #expect(allEntries["effort"] == .string("high"))
        #expect(allEntries["future_android_flag"] == .bool(true))
    }

    @Test("backupEngineRoundtripsReviewLedgerAndAiReasoningWhileExcludingAllAiDirectoryAndSecrets")
    func backupEngineRoundtripsReviewLedgerAndAiReasoningWhileExcludingAllAiDirectoryAndSecrets() async throws {
        let sourceBase = try makeTempDir(prefix: "m5b-backup-src")
        let targetBase = try makeTempDir(prefix: "m5b-backup-dst")
        defer {
            try? FileManager.default.removeItem(at: sourceBase)
            try? FileManager.default.removeItem(at: targetBase)
        }

        let sourceSandbox = StorageSandbox(mode: .mock, baseDirectory: sourceBase)
        let targetSandbox = StorageSandbox(mode: .mock, baseDirectory: targetBase)
        try sourceSandbox.prepareDirectories()
        try targetSandbox.prepareDirectories()

        // Seed backed-up AI artifacts: ai_reasoning preference & shot review attempts ledger.
        let sourcePrefs = PreferencesStore(sandbox: sourceSandbox)
        try await sourcePrefs.writeAiReasoningEffortRaw("high")

        let reviewStore = ShotReviewAttemptsStore(sandbox: sourceSandbox)
        await reviewStore.publishRetained(["shot-ai-1"])
        #expect(await reviewStore.reserve(shotId: "shot-ai-1") == true)
        let validThreeLine = try ShotReviewAttemptsStore.validateThreeSlotReview(
            good: "前段压力平稳，粉饼阻力建立均匀。",
            deviation: "尾段流速略快 0.4 mL/s。",
            nextCup: "研磨细 1 格并保持 93°C 再试。"
        )
        try await reviewStore.finish(
            shotId: "shot-ai-1",
            result: ShotReviewResult(status: .ready, text: validThreeLine)
        )

        // Seed excluded local-only AI artifacts inside ai/ and non-backed-up prefs.
        let profilesURL = sourceSandbox.aiDirectory.appendingPathComponent("provider_profiles_v1.json")
        let sessionURL = sourceSandbox.aiDirectory
            .appendingPathComponent("session", isDirectory: true)
            .appendingPathComponent("ai_current_session_v1")
        let usageURL = sourceSandbox.aiDirectory.appendingPathComponent("ai-usage-v1.json")
        #expect(DurableFileStore.writeAtomicDurable(data: Data(#"{"activeProfileId":"deepseek-official"}"#.utf8), to: profilesURL))
        #expect(DurableFileStore.writeAtomicDurable(data: Data("encrypted-session-ciphertext".utf8), to: sessionURL))
        #expect(DurableFileStore.writeAtomicDurable(data: Data(#"{"totalRequests":7}"#.utf8), to: usageURL))

        try await sourcePrefs.writeEntries(["epoch": .string("11111111-1111-4111-8111-111111111111")], group: "ai_credentials_v1")
        try await sourcePrefs.writeEntries(["enabled": .bool(true)], group: "ai_automatic_shot_review_setting_v1")
        try await sourcePrefs.writeEntries(["version": .int(1)], group: "ai_consent")

        // Export archive.
        let archiveURL = sourceSandbox.exportsDirectory.appendingPathComponent("m5b-isolation-test.zip")
        let sourceEngine = AppBackupEngine(sandbox: sourceSandbox)
        let manifest = try await sourceEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "mock"),
            to: archiveURL
        )

        let exportedPaths = Set(manifest.entries.map(\.path))
        #expect(exportedPaths.contains("files/ai_automatic_shot_review_attempts_v1.json"))
        #expect(exportedPaths.contains("prefs/ai_reasoning.json"))
        #expect(exportedPaths.allSatisfy { !$0.hasPrefix("ai/") })
        #expect(!exportedPaths.contains("prefs/ai_credentials_v1.json"))
        #expect(!exportedPaths.contains("prefs/ai_automatic_shot_review_setting_v1.json"))
        #expect(!exportedPaths.contains("prefs/ai_consent.json"))

        // Pre-populate destination ai/ to ensure restore never touches or erases destination ai/.
        let dstProfileURL = targetSandbox.aiDirectory.appendingPathComponent("provider_profiles_v1.json")
        let dstProfileBytes = Data(#"{"activeProfileId":"local-destination-profile"}"#.utf8)
        #expect(DurableFileStore.writeAtomicDurable(data: dstProfileBytes, to: dstProfileURL))

        // Restore into targetSandbox.
        let targetEngine = AppBackupEngine(sandbox: targetSandbox)
        _ = try await targetEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)

        let targetPrefs = PreferencesStore(sandbox: targetSandbox)
        #expect(try await targetPrefs.readAiReasoningEffortRaw() == "high")

        let restoredReviewStore = ShotReviewAttemptsStore(sandbox: targetSandbox)
        let restoredReview = await restoredReviewStore.read(shotId: "shot-ai-1")
        #expect(restoredReview == ShotReviewResult(status: .ready, text: validThreeLine))

        // Excluded artifacts must not be written into targetSandbox, and existing target ai/ must remain intact.
        #expect(try await targetPrefs.readEntries(group: "ai_credentials_v1").isEmpty)
        #expect(try await targetPrefs.readEntries(group: "ai_automatic_shot_review_setting_v1").isEmpty)
        #expect(try await targetPrefs.readEntries(group: "ai_consent").isEmpty)
        #expect(try Data(contentsOf: dstProfileURL) == dstProfileBytes)
        #expect(!FileManager.default.fileExists(atPath: targetSandbox.aiDirectory.appendingPathComponent("ai-usage-v1.json").path))
    }

    @Test("infoPlistEnablesOnlyNSAllowsLocalNetworkingWithoutArbitraryLoads")
    func infoPlistEnablesOnlyNSAllowsLocalNetworkingWithoutArbitraryLoads() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // HoyiDataTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let plistURL = repoRoot.appendingPathComponent("Config/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let root = try #require(plist as? [String: Any])
        let ats = try #require(root["NSAppTransportSecurity"] as? [String: Any])

        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
        #expect(Set(ats.keys) == ["NSAllowsLocalNetworking"])
    }
}
