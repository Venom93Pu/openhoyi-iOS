import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiData
import HoyiSession

@Suite("BlindCuppingStore")
struct BlindCuppingStoreTests {
    private func makeTempDir(prefix: String = "blind-cupping-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private func makeSampleSession(
        id: String = "blind-01234567-89ab-cdef-0123-456789abcdef",
        createdAtMs: Int64 = 1_760_000_000_000,
        revealedAtMs: Int64? = nil,
        phase: BlindSessionPhase = .tasting,
        controlVariable: BlindControlVariable = .grind,
        preferredCupCode: String? = "B",
        conclusionSummary: String = "甜感更集中，尾韵更干净"
    ) -> BlindCuppingSession {
        let snapA = BlindCupShotSnapshot(
            shotId: "shot_blind_a",
            elapsedMs: 26_400,
            finalWeightHundredthsGram: 3_620,
            meanResistance: 4.15,
            peakPressureBar: 8.8,
            consistencyScore: 86,
            recordedAtMs: createdAtMs + 1_000
        )
        let snapB = BlindCupShotSnapshot(
            shotId: "shot_blind_b",
            elapsedMs: 29_100,
            finalWeightHundredthsGram: 3_650,
            meanResistance: 4.72,
            peakPressureBar: 9.0,
            consistencyScore: 93,
            recordedAtMs: createdAtMs + 2_000
        )
        let snapC = BlindCupShotSnapshot(
            shotId: "shot_blind_c",
            elapsedMs: 32_500,
            finalWeightHundredthsGram: 3_580,
            meanResistance: 5.38,
            peakPressureBar: 9.1,
            consistencyScore: 81,
            recordedAtMs: createdAtMs + 3_000
        )

        // Intentionally store out of A/B/C order to verify anti-spoiler sorting by blindCode.
        let cups: [BlindCupEntry] = [
            BlindCupEntry(
                id: "cup-entry-1",
                blindCode: "C",
                actualVariableLabel: "2.2 格（极细）",
                actualCurveId: "factory-v3-003",
                actualTemperatureC: 94,
                shotId: "shot_blind_c",
                snapshot: snapC,
                rating: 3,
                flavorTags: ["黑巧", "微苦"],
                tastingNote: "尾段略涩"
            ),
            BlindCupEntry(
                id: "cup-entry-2",
                blindCode: "A",
                actualVariableLabel: "2.6 格（偏粗）",
                actualCurveId: "factory-v3-001",
                actualTemperatureC: 92,
                shotId: "shot_blind_a",
                snapshot: snapA,
                rating: 4,
                flavorTags: ["柑橘"],
                tastingNote: "明亮但醇厚度稍轻"
            ),
            BlindCupEntry(
                id: "cup-entry-3",
                blindCode: "B",
                actualVariableLabel: "2.4 格（均衡）",
                actualCurveId: "factory-v3-002",
                actualTemperatureC: 93,
                shotId: "shot_blind_b",
                snapshot: snapB,
                rating: 5,
                flavorTags: ["焦糖", "白桃"],
                tastingNote: "甜感扎实平衡"
            ),
        ]

        return BlindCuppingSession(
            id: id,
            createdAtMs: createdAtMs,
            revealedAtMs: revealedAtMs,
            sourceMode: .liveBrew,
            phase: phase,
            controlVariable: controlVariable,
            beanId: "bean-ethiopia-01",
            beanName: "耶加雪菲 · 沃卡",
            baselineSummary: "18g 粉 · 93°C · 经典9bar",
            shuffled: true,
            cups: cups,
            preferredCupCode: preferredCupCode,
            wroteBeanNotes: false,
            wroteJournalNotes: false,
            conclusionSummary: conclusionSummary
        )
    }

    @Test("sandboxHardensBlindCuppingDirectoryAndPreserves23PreferenceGroups")
    func sandboxHardensBlindCuppingDirectoryAndPreserves23PreferenceGroups() async throws {
        let base = try makeTempDir(prefix: "blind-sandbox")
        defer { try? FileManager.default.removeItem(at: base) }

        let live = StorageSandbox(mode: .live, baseDirectory: base)
        let mock = StorageSandbox(mode: .mock, baseDirectory: base)

        #expect(live.blindCuppingDirectory == live.rootDirectory.appendingPathComponent("blind_cupping_v1", isDirectory: true))
        #expect(mock.blindCuppingDirectory == mock.rootDirectory.appendingPathComponent("blind_cupping_v1", isDirectory: true))
        #expect(live.blindCuppingDirectory.path != mock.blindCuppingDirectory.path)
        #expect(live.allSubdirectories.contains(live.blindCuppingDirectory))
        #expect(mock.allSubdirectories.contains(mock.blindCuppingDirectory))
        #expect(live.contains(live.blindCuppingDirectory))
        #expect(!live.contains(mock.blindCuppingDirectory))
        #expect(!mock.contains(live.blindCuppingDirectory))

        try live.prepareDirectories()
        try mock.prepareDirectories()

        for sandbox in [live, mock] {
            var st = stat()
            #expect(lstat(sandbox.blindCuppingDirectory.path, &st) == 0)
            #expect((st.st_mode & S_IFMT) == S_IFDIR)
            #expect((st.st_mode & 0o777) == 0o700)

            let values = try sandbox.blindCuppingDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true)
        }

        // Relaxed permissions must be tightened back to 0o700 on prepareDirectories.
        #expect(chmod(mock.blindCuppingDirectory.path, 0o755) == 0)
        try mock.prepareDirectories()
        var tightenedStat = stat()
        #expect(lstat(mock.blindCuppingDirectory.path, &tightenedStat) == 0)
        #expect((tightenedStat.st_mode & 0o777) == 0o700)
        #expect(try mock.blindCuppingDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // Live and Mock stores must remain physically isolated.
        let liveStore = BlindCuppingStore(sandbox: live)
        let mockStore = BlindCuppingStore(sandbox: mock)
        try await mockStore.saveSession(makeSampleSession(id: "blind-mock-only", revealedAtMs: 1_760_000_050_000, phase: .revealed))
        #expect(try await mockStore.loadSessions().map(\.id) == ["blind-mock-only"])
        #expect(try await liveStore.loadSessions().isEmpty)

        // Symlink at blind_cupping_v1/ must be rejected cleanly by StorageSandbox and BlindCuppingStore.
        let symlinkBase = try makeTempDir(prefix: "blind-dir-symlink")
        defer { try? FileManager.default.removeItem(at: symlinkBase) }
        let symlinkSandbox = StorageSandbox(mode: .mock, baseDirectory: symlinkBase)
        try FileManager.default.createDirectory(at: symlinkSandbox.rootDirectory, withIntermediateDirectories: true)
        let outsideTarget = try makeTempDir(prefix: "blind-outside")
        defer { try? FileManager.default.removeItem(at: outsideTarget) }
        try FileManager.default.createSymbolicLink(at: symlinkSandbox.blindCuppingDirectory, withDestinationURL: outsideTarget)

        #expect(throws: StorageSandboxError.symlinkPath(symlinkSandbox.blindCuppingDirectory.path)) {
            try symlinkSandbox.prepareDirectories()
        }
        let symlinkStore = BlindCuppingStore(sandbox: symlinkSandbox)
        await #expect(throws: BlindCuppingStoreError.symlinkDetected("blind_cupping_v1")) {
            _ = try await symlinkStore.loadSessions()
        }
        await #expect(throws: BlindCuppingStoreError.symlinkDetected("blind_cupping_v1")) {
            try await symlinkStore.saveSession(makeSampleSession(id: "blind-should-fail"))
        }

        // Symlink at sessions_v1.json must also be rejected on read and write.
        let fileSymBase = try makeTempDir(prefix: "blind-file-symlink")
        defer { try? FileManager.default.removeItem(at: fileSymBase) }
        let fileSymSandbox = StorageSandbox(mode: .live, baseDirectory: fileSymBase)
        try fileSymSandbox.prepareDirectories()
        let outsideFile = outsideTarget.appendingPathComponent("escape.json")
        try Data("{}".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: fileSymSandbox.blindCuppingDirectory.appendingPathComponent(BlindCuppingStore.sessionsFileName),
            withDestinationURL: outsideFile
        )
        let fileSymStore = BlindCuppingStore(sandbox: fileSymSandbox)
        await #expect(throws: BlindCuppingStoreError.symlinkDetected(BlindCuppingStore.sessionsFileName)) {
            _ = try await fileSymStore.loadSessions()
        }
        await #expect(throws: BlindCuppingStoreError.symlinkDetected(BlindCuppingStore.sessionsFileName)) {
            try await fileSymStore.saveSession(makeSampleSession(id: "blind-file-sym-fail"))
        }

        // 23 Android-compatible PreferenceGroups and backup/sync allowlists MUST remain untouched.
        #expect(PreferenceGroup.allCases.count == 23)
        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(Set(AppBackupSpec.allPreferences) == Set(PreferenceGroup.allCases.map(\.rawValue)))
        #expect(AppBackupSpec.isAllowedArchivePath("blind_cupping_v1/sessions_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("files/blind_cupping_v1/sessions_v1.json") == false)
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/blind_cupping_v1.json") == false)
        #expect(LanFullSyncPathValidator.isAllowed("blind_cupping_v1/sessions_v1.json") == false)
        #expect(CloudDriveSyncSpec.syncedPreferenceGroupSet.contains("blind_cupping_v1") == false)

        // End-to-end backup export & restore must neither export nor overwrite blind_cupping_v1/.
        try await liveStore.saveSession(makeSampleSession(id: "blind-live-src", revealedAtMs: 1_760_000_090_000, phase: .revealed))
        let archiveURL = live.exportsDirectory.appendingPathComponent("blind-isolation.zip")
        let exportEngine = AppBackupEngine(sandbox: live)
        let manifest = try await exportEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "0.13.0", versionCode: 130, buildType: "live"),
            to: archiveURL
        )
        #expect(manifest.entries.allSatisfy { !$0.path.contains("blind_cupping_v1") })

        let dstBase = try makeTempDir(prefix: "blind-backup-dst")
        defer { try? FileManager.default.removeItem(at: dstBase) }
        let dstSandbox = StorageSandbox(mode: .live, baseDirectory: dstBase)
        try dstSandbox.prepareDirectories()
        let dstStore = BlindCuppingStore(sandbox: dstSandbox)
        try await dstStore.saveSession(makeSampleSession(id: "blind-live-dst", revealedAtMs: 1_760_000_100_000, phase: .revealed))

        let restoreEngine = AppBackupEngine(sandbox: dstSandbox)
        _ = try await restoreEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)

        let reloadedDst = BlindCuppingStore(sandbox: dstSandbox)
        let dstIds = try await reloadedDst.loadSessions().map(\.id)
        #expect(dstIds == ["blind-live-dst"])
    }

    @Test("masksActualVariablesUntilSessionIsRevealed")
    func masksActualVariablesUntilSessionIsRevealed() {
        for unrevealedPhase in [BlindSessionPhase.setup, .brewing, .tasting] {
            let session = makeSampleSession(phase: unrevealedPhase)
            let visible = BlindCuppingPresentationModel.visibleCups(for: session)

            #expect(visible.count == 3)
            #expect(visible.map(\.blindCode) == ["A", "B", "C"])
            for cup in visible {
                #expect(cup.isRevealed == false)
                #expect(cup.revealedVariableLabel == nil)
                #expect(cup.revealedCurveId == nil)
                #expect(cup.revealedTemperatureC == nil)
                #expect(cup.snapshot == nil)
            }
            #expect(visible[1].isPreferred == true)
            #expect(visible[1].rating == 5)
            #expect(visible[1].flavorTags == ["焦糖", "白桃"])

            // Note builder must also avoid leaking hidden variable labels before reveal.
            let unrevealedNoteZh = BlindCuppingPresentationModel.buildBeanNoteLine(session: session, localeIsZh: true)
            #expect(!unrevealedNoteZh.contains("2.4 格"))
            #expect(!unrevealedNoteZh.contains("factory-v3"))
        }

        let revealedSession = makeSampleSession(
            revealedAtMs: 1_760_000_090_000,
            phase: .revealed
        )
        let revealedCups = BlindCuppingPresentationModel.visibleCups(for: revealedSession)
        #expect(revealedCups.map(\.blindCode) == ["A", "B", "C"])
        #expect(revealedCups.allSatisfy { $0.isRevealed })

        #expect(revealedCups[0].revealedVariableLabel == "2.6 格（偏粗）")
        #expect(revealedCups[0].revealedCurveId == "factory-v3-001")
        #expect(revealedCups[0].revealedTemperatureC == 92)
        #expect(revealedCups[0].snapshot?.shotId == "shot_blind_a")

        #expect(revealedCups[1].revealedVariableLabel == "2.4 格（均衡）")
        #expect(revealedCups[1].revealedCurveId == "factory-v3-002")
        #expect(revealedCups[1].revealedTemperatureC == 93)
        #expect(revealedCups[1].snapshot?.consistencyScore == 93)

        #expect(revealedCups[2].revealedVariableLabel == "2.2 格（极细）")
        #expect(revealedCups[2].revealedCurveId == "factory-v3-003")
        #expect(revealedCups[2].revealedTemperatureC == 94)
        #expect(revealedCups[2].snapshot?.peakPressureBar == 9.1)
    }

    @Test("persistsAtomicallyAcrossReloadAndRetainsSnapshotsAfterHistoryTrim")
    func persistsAtomicallyAcrossReloadAndRetainsSnapshotsAfterHistoryTrim() async throws {
        let base = try makeTempDir(prefix: "blind-persist-trim")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()

        // 1. Create real shot history entries at day 0 and capture their snapshots in a revealed blind session.
        let day0Ms: Int64 = 1_760_000_000_000
        let historyStoreDay0 = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { day0Ms },
            idGenerator: { "shot_blind_b" }
        )
        let startedId = try await historyStoreDay0.begin(curveId: "factory-v3-002", atMs: day0Ms, slot: 2)
        #expect(startedId == "shot_blind_b")
        try await historyStoreDay0.transition(
            status: .ended,
            reason: "target_weight",
            weightHundredthsGram: 3_650,
            atMs: day0Ms + 29_100
        )
        #expect(await historyStoreDay0.entries().count == 1)

        let store = BlindCuppingStore(sandbox: sandbox)
        let revealed = makeSampleSession(
            id: "blind-survives-trim",
            createdAtMs: day0Ms + 5_000,
            revealedAtMs: day0Ms + 60_000,
            phase: .revealed
        )
        try await store.saveSession(revealed)

        // 2. Advance ShotHistoryStore beyond 30-day retention window so source shots are trimmed.
        let day35Ms = day0Ms + ShotHistoryStore.retentionWindowMs + (5 * 24 * 60 * 60 * 1_000)
        let historyStoreDay35 = try ShotHistoryStore(sandbox: sandbox, nowMs: { day35Ms })
        #expect(await historyStoreDay35.entries().isEmpty)

        // 3. Reload BlindCuppingStore from disk and verify every snapshot field survived intact.
        let reloadedStore = BlindCuppingStore(sandbox: sandbox)
        let loaded = try await reloadedStore.loadSessions()
        #expect(loaded.count == 1)
        #expect(loaded[0] == revealed)

        let visibleAfterTrim = BlindCuppingPresentationModel.visibleCups(for: loaded[0])
        let cupB = try #require(visibleAfterTrim.first(where: { $0.blindCode == "B" }))
        let snapB = try #require(cupB.snapshot)
        #expect(snapB.shotId == "shot_blind_b")
        #expect(snapB.elapsedMs == 29_100)
        #expect(snapB.finalWeightHundredthsGram == 3_650)
        #expect(snapB.meanResistance == 4.72)
        #expect(snapB.peakPressureBar == 9.0)
        #expect(snapB.consistencyScore == 93)
        #expect(snapB.recordedAtMs == day0Ms + 7_000)

        // 4. Verify recentRevealedSessions excludes unrevealed sessions and respects limit.
        let draftSession = makeSampleSession(
            id: "blind-draft-unrevealed",
            createdAtMs: day0Ms + 90_000,
            revealedAtMs: nil,
            phase: .tasting
        )
        try await reloadedStore.saveSession(draftSession)
        let recentRevealed = try await reloadedStore.recentRevealedSessions(limit: 10)
        #expect(recentRevealed.map(\.id) == ["blind-survives-trim"])

        // 5. Verify deleteSession persists across reload and rejects path traversal IDs.
        await #expect(throws: BlindCuppingStoreError.pathTraversalDetected("../escape")) {
            try await reloadedStore.deleteSession(id: "../escape")
        }
        await #expect(throws: BlindCuppingStoreError.pathTraversalDetected("nested/bad")) {
            try await reloadedStore.saveSession(makeSampleSession(id: "nested/bad"))
        }
        try await reloadedStore.deleteSession(id: "blind-draft-unrevealed")
        let afterDeleteStore = BlindCuppingStore(sandbox: sandbox)
        #expect(try await afterDeleteStore.loadSessions().map(\.id) == ["blind-survives-trim"])

        // 6. Verify 100-session newest retention cap across reload.
        let capBase = try makeTempDir(prefix: "blind-cap-100")
        defer { try? FileManager.default.removeItem(at: capBase) }
        let capSandbox = StorageSandbox(mode: .mock, baseDirectory: capBase)
        try capSandbox.prepareDirectories()
        let capStore = BlindCuppingStore(sandbox: capSandbox)

        for idx in 1...105 {
            let ts = day0Ms + Int64(idx) * 1_000
            let session = makeSampleSession(
                id: String(format: "blind-cap-%03d", idx),
                createdAtMs: ts,
                revealedAtMs: ts + 500,
                phase: .revealed
            )
            try await capStore.saveSession(session)
        }

        let reloadedCapStore = BlindCuppingStore(sandbox: capSandbox)
        let retained = try await reloadedCapStore.loadSessions()
        #expect(retained.count == BlindCuppingStore.maxRetainedSessions)
        #expect(retained.count == 100)
        #expect(retained.first?.id == "blind-cap-105")
        #expect(retained.last?.id == "blind-cap-006")
        #expect(retained.contains(where: { $0.id == "blind-cap-005" }) == false)
    }

    @Test("appendsBeanNoteLineIdempotentlyWithoutDuplicatingOrWipingExistingNotes")
    func appendsBeanNoteLineIdempotentlyWithoutDuplicatingOrWipingExistingNotes() {
        let existingNotes = "手冲 92°C 茉莉花香明显\n意式 18g 粉 38g 液表现稳定"
        let sessionA = makeSampleSession(
            id: "blind-a1b2c3d4-1111-4222-8333-444455556666",
            revealedAtMs: 1_760_000_090_000,
            phase: .revealed
        )

        let lineZh = BlindCuppingPresentationModel.buildBeanNoteLine(session: sessionA, localeIsZh: true)
        #expect(lineZh.contains("[盲测 a1b2c3d4]"))
        #expect(lineZh.contains("B"))
        #expect(lineZh.contains("2.4 格（均衡）"))
        #expect(!lineZh.contains("\n"))

        let once = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            lineZh,
            sessionId: sessionA.id,
            to: existingNotes
        )
        #expect(once.hasPrefix(existingNotes + "\n"))
        #expect(once.contains(lineZh))

        // Repeated save with identical sessionId MUST NOT duplicate or erase existing notes.
        let twice = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            lineZh,
            sessionId: sessionA.id,
            to: once
        )
        #expect(twice == once)

        // Switching UI locale and saving the same session again MUST remain idempotent.
        let lineEn = BlindCuppingPresentationModel.buildBeanNoteLine(session: sessionA, localeIsZh: false)
        #expect(lineEn.contains("[Blind a1b2c3d4]"))
        let crossLocaleRepeat = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            lineEn,
            sessionId: sessionA.id,
            to: twice
        )
        #expect(crossLocaleRepeat == once)

        // Distinct non-UUID session IDs with shared prefix must NOT collide.
        let session1 = makeSampleSession(
            id: "blind-session-1",
            revealedAtMs: 1_760_000_110_000,
            phase: .revealed,
            controlVariable: .temperature
        )
        let session2 = makeSampleSession(
            id: "blind-session-2",
            revealedAtMs: 1_760_000_120_000,
            phase: .revealed,
            controlVariable: .curve
        )
        let after1 = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            BlindCuppingPresentationModel.buildBeanNoteLine(session: session1, localeIsZh: true),
            sessionId: session1.id,
            to: once
        )
        let after2 = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            BlindCuppingPresentationModel.buildBeanNoteLine(session: session2, localeIsZh: false),
            sessionId: session2.id,
            to: after1
        )
        #expect(after2.contains("[盲测 session-1]"))
        #expect(after2.contains("[Blind session-2]"))
        #expect(after2.hasPrefix(existingNotes + "\n"))

        // Empty existing notes produces a single clean line with no leading newline.
        let fromEmpty = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            lineEn,
            sessionId: sessionA.id,
            to: ""
        )
        #expect(fromEmpty == lineEn)
        #expect(!fromEmpty.hasPrefix("\n"))
    }

    @Test("shufflesCupCodesDeterministicallyWhenRequested")
    func shufflesCupCodesDeterministicallyWhenRequested() {
        #expect(BlindCuppingPresentationModel.makeCupCodes(count: 2, shuffled: false) == ["A", "B"])
        #expect(BlindCuppingPresentationModel.makeCupCodes(count: 3, shuffled: false) == ["A", "B", "C"])

        // Unseeded shuffled calls must always return exact permutations of ["A","B"] or ["A","B","C"].
        for _ in 0..<20 {
            let two = BlindCuppingPresentationModel.makeCupCodes(count: 2, shuffled: true)
            #expect(two.count == 2)
            #expect(Set(two) == Set(["A", "B"]))

            let three = BlindCuppingPresentationModel.makeCupCodes(count: 3, shuffled: true)
            #expect(three.count == 3)
            #expect(Set(three) == Set(["A", "B", "C"]))
        }

        // Deterministic seed overload must be reproducible and actually permute across seeds.
        let firstRun = BlindCuppingPresentationModel.makeCupCodes(count: 3, shuffled: true, seed: 20270101)
        let secondRun = BlindCuppingPresentationModel.makeCupCodes(count: 3, shuffled: true, seed: 20270101)
        #expect(firstRun == secondRun)
        #expect(Set(firstRun) == Set(["A", "B", "C"]))

        let unshuffledSeeded = BlindCuppingPresentationModel.makeCupCodes(count: 3, shuffled: false, seed: 20270101)
        #expect(unshuffledSeeded == ["A", "B", "C"])

        var observedPermutations = Set<[String]>()
        for seed: UInt64 in 0..<32 {
            let perm = BlindCuppingPresentationModel.makeCupCodes(count: 3, shuffled: true, seed: seed)
            #expect(perm.count == 3)
            #expect(Set(perm) == Set(["A", "B", "C"]))
            observedPermutations.insert(perm)
        }
        #expect(observedPermutations.count > 1)
    }
}
