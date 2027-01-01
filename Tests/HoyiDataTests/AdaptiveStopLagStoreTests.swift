import Foundation
import Testing
@testable import HoyiData
@testable import HoyiSession

@Suite("M7 Brew Control — AdaptiveStopLagStore Persistence, Moving Average & Outlier Rejection")
struct AdaptiveStopLagStoreTests {
    private func makeTempDir(prefix: String = "hoyi-m7-lag") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeObservation(
        curveId: String = "factory-v3-001",
        targetCg: Int = 3_600,
        netAtStopCg: Int = 3_450,
        settledCg: Int = 3_650,
        rateCgPerSec: Double = 200.0,
        impliedLagMs: Int64? = nil
    ) -> PostStopDripObservation {
        let drip = settledCg - netAtStopCg
        let lag = impliedLagMs ?? Int64(((Double(drip) / max(rateCgPerSec, 1.0)) * 1_000.0).rounded())
        return PostStopDripObservation(
            curveId: curveId,
            stopAtMs: 25_000,
            settledAtMs: 28_500,
            targetHundredthsGram: targetCg,
            netAtStopHundredthsGram: netAtStopCg,
            settledNetHundredthsGram: settledCg,
            actualDripHundredthsGram: drip,
            overshootHundredthsGram: settledCg - targetCg,
            rateAtStopHundredthsGramPerSecond: rateCgPerSec,
            impliedLagMs: lag
        )
    }

    @Test("AdaptiveStopLagStore persists per-curve buckets with moving average and hard [150, 2500]ms clamp")
    func persistenceMovingAverageAndClamping() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sandbox = StorageSandbox(mode: .live, baseDirectory: dir)
        try sandbox.prepareDirectories()
        let store = AdaptiveStopLagStore(sandbox: sandbox)

        // Default lag before learning
        #expect(await store.effectiveLagMs(for: "factory-v3-001") == PredictiveStopConfiguration.defaultLagMs)

        // Record 1st shot: impliedLag = 1000ms
        let r1 = try await store.recordObservation(
            makeObservation(curveId: "factory-v3-001", netAtStopCg: 3_400, settledCg: 3_600, rateCgPerSec: 200.0, impliedLagMs: 1_000),
            nowMs: 1_760_000_000_000
        )
        guard case .accepted(let e1) = r1 else {
            Issue.record("Expected accepted entry")
            return
        }
        #expect(e1.learnedLagMs == 1_000)
        #expect(e1.sampleCount == 1)
        #expect(e1.lastOvershootHundredthsGram == 0)

        // Record 2nd shot: impliedLag = 1400ms -> mean(1000, 1400) = 1200ms
        let r2 = try await store.recordObservation(
            makeObservation(curveId: "factory-v3-001", netAtStopCg: 3_400, settledCg: 3_680, rateCgPerSec: 200.0, impliedLagMs: 1_400),
            nowMs: 1_760_000_060_000
        )
        guard case .accepted(let e2) = r2 else {
            Issue.record("Expected accepted entry")
            return
        }
        #expect(e2.learnedLagMs == 1_200)
        #expect(e2.sampleCount == 2)
        #expect(e2.lastOvershootHundredthsGram == 80)

        // Separate curve bucket with very low impliedLag (50ms -> hard clamped to 150ms)
        let rLow = try await store.recordObservation(
            makeObservation(curveId: "draft-low", netAtStopCg: 3_590, settledCg: 3_600, rateCgPerSec: 200.0, impliedLagMs: 50),
            nowMs: 1_760_000_120_000
        )
        guard case .accepted(let eLow) = rLow else {
            Issue.record("Expected accepted low-clamped entry")
            return
        }
        #expect(eLow.learnedLagMs == 150)

        // Separate curve bucket with high impliedLag (3200ms <= 4000ms acceptance, hard clamped to 2500ms)
        let rHigh = try await store.recordObservation(
            makeObservation(curveId: "draft-high", netAtStopCg: 3_000, settledCg: 3_640, rateCgPerSec: 200.0, impliedLagMs: 3_200),
            nowMs: 1_760_000_180_000
        )
        guard case .accepted(let eHigh) = rHigh else {
            Issue.record("Expected accepted high-clamped entry")
            return
        }
        #expect(eHigh.learnedLagMs == 2_500)

        // Reload from disk verifies durable persistence
        let reloaded = AdaptiveStopLagStore(sandbox: sandbox)
        #expect(await reloaded.effectiveLagMs(for: "factory-v3-001") == 1_200)
        #expect(await reloaded.effectiveLagMs(for: "draft-low") == 150)
        #expect(await reloaded.effectiveLagMs(for: "draft-high") == 2_500)

        // Sliding window evicts oldest entries past movingAverageWindowSize (6)
        for i in 1...6 {
            _ = try await reloaded.recordObservation(
                makeObservation(curveId: "factory-v3-001", netAtStopCg: 3_440, settledCg: 3_600, rateCgPerSec: 200.0, impliedLagMs: 800),
                nowMs: 1_760_000_200_000 + Int64(i) * 10_000
            )
        }
        let converged = try #require(await reloaded.entry(for: "factory-v3-001"))
        #expect(converged.recentLagSamplesMs.count == AdaptiveStopLagStore.movingAverageWindowSize)
        #expect(converged.learnedLagMs == 800)
        #expect(converged.sampleCount == 8)

        // Reset single curve persists
        try await reloaded.reset(curveId: "draft-low")
        let afterReset = AdaptiveStopLagStore(sandbox: sandbox)
        #expect(await afterReset.entry(for: "draft-low") == nil)
        #expect(await afterReset.effectiveLagMs(for: "factory-v3-001") == 800)
    }

    @Test("AdaptiveStopLagStore rejects cup removal negative jumps and extreme outliers without mutating learned state")
    func rejectsCupRemovalAndAbnormalOutliers() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sandbox = StorageSandbox(mode: .live, baseDirectory: dir)
        try sandbox.prepareDirectories()
        let store = AdaptiveStopLagStore(sandbox: sandbox)

        // Seed clean baseline of 900ms
        let seeded = try await store.recordObservation(
            makeObservation(curveId: "curve-a", netAtStopCg: 3_420, settledCg: 3_600, rateCgPerSec: 200.0, impliedLagMs: 900),
            nowMs: 1_760_000_000_000
        )
        guard case .accepted = seeded else {
            Issue.record("Seed failed")
            return
        }

        // 1. Cup removed / negative drip
        let negOutcome = try await store.recordObservation(
            makeObservation(curveId: "curve-a", netAtStopCg: 3_420, settledCg: 200, rateCgPerSec: 200.0, impliedLagMs: 0),
            nowMs: 1_760_000_010_000
        )
        #expect(negOutcome == .rejected(.negativeOrCupRemoved))

        // 2. Extreme positive drip (> 15.0g)
        let hugeDripOutcome = try await store.recordObservation(
            makeObservation(curveId: "curve-a", netAtStopCg: 3_420, settledCg: 5_200, rateCgPerSec: 200.0, impliedLagMs: 2_000),
            nowMs: 1_760_000_020_000
        )
        #expect(hugeDripOutcome == .rejected(.abnormalDripTooLarge))

        // 3. Extreme implied lag (> 4000ms)
        let hugeLagOutcome = try await store.recordObservation(
            makeObservation(curveId: "curve-a", netAtStopCg: 3_420, settledCg: 3_800, rateCgPerSec: 50.0, impliedLagMs: 7_600),
            nowMs: 1_760_000_030_000
        )
        #expect(hugeLagOutcome == .rejected(.abnormalImpliedLag))

        // 4. Insufficient flow rate (< 0.3 g/s)
        let lowFlowOutcome = try await store.recordObservation(
            makeObservation(curveId: "curve-a", netAtStopCg: 3_550, settledCg: 3_600, rateCgPerSec: 10.0, impliedLagMs: 1_000),
            nowMs: 1_760_000_040_000
        )
        #expect(lowFlowOutcome == .rejected(.insufficientFlowRate))

        // 5. Empty curveId
        let emptyIdOutcome = try await store.recordObservation(
            makeObservation(curveId: "   ", netAtStopCg: 3_420, settledCg: 3_600, rateCgPerSec: 200.0, impliedLagMs: 900),
            nowMs: 1_760_000_050_000
        )
        #expect(emptyIdOutcome == .rejected(.emptyCurveId))

        // Learned bucket must remain untouched at 900ms with sampleCount == 1
        let untouched = try #require(await store.entry(for: "curve-a"))
        #expect(untouched.learnedLagMs == 900)
        #expect(untouched.sampleCount == 1)
    }

    @Test("AdaptiveStopLagStore enforces physical isolation between live and mock sandboxes and tolerates corrupted JSON")
    func sandboxIsolationAndCorruptionResilience() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: dir)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: dir)
        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        let liveStore = AdaptiveStopLagStore(sandbox: liveSandbox)
        let mockStore = AdaptiveStopLagStore(sandbox: mockSandbox)

        _ = try await mockStore.recordObservation(
            makeObservation(curveId: "factory-v3-001", netAtStopCg: 3_300, settledCg: 3_600, rateCgPerSec: 200.0, impliedLagMs: 1_500),
            nowMs: 1_760_000_000_000
        )

        #expect(await mockStore.effectiveLagMs(for: "factory-v3-001") == 1_500)
        #expect(await liveStore.entry(for: "factory-v3-001") == nil)
        #expect(mockStore.fileURL.path.contains("/mock-sandbox/"))
        #expect(liveStore.fileURL.path.contains("/live/"))

        // Corrupted JSON file must not crash initialization
        let corruptURL = liveSandbox.filesDirectory.appendingPathComponent(AdaptiveStopLagStore.fileName)
        try Data("{not-valid-json".utf8).write(to: corruptURL)
        let recovered = AdaptiveStopLagStore(sandbox: liveSandbox)
        #expect(await recovered.allEntries().isEmpty)
    }

    @Test("ShotHistoryStore and BrewJournalStore updateFinalWeight atomically preserve elapsedMs and user notes")
    func shotHistoryAndBrewJournalUpdateFinalWeightPreserveDurationAndUserNotes() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: dir)
        try sandbox.prepareDirectories()

        let history = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })

        let shotId = try await history.begin(curveId: "factory-v3-001", atMs: nowMs - 32_200)
        // Active shot MUST NOT accept updateFinalWeight before ending.
        #expect(try await history.updateFinalWeight(id: shotId, weightHundredthsGram: 3_600) == false)

        try await history.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_450,
            atMs: nowMs,
            timing: ShotTimingEvidence(shotId: shotId, seconds: 32, sampleCoverageMs: 32_200, interrupted: false)
        )
        try await journal.observe(BrewJournalObservation(
            id: shotId,
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 32_200,
            endedAtMs: nowMs,
            elapsedMs: 32_200,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_450
        ))
        try await journal.editUserNotes(
            id: shotId,
            notes: BrewJournalNotes(taste: "甜感均衡", rating: 5),
            nowMs: nowMs + 1_000
        )
        let notesTsBefore = await journal.find(id: shotId)?.notes.notesUpdatedAtMs

        // Update both stores once post-stop drip settles at 36.0 g (3600 cg).
        #expect(try await history.updateFinalWeight(id: shotId, weightHundredthsGram: 3_600) == true)
        #expect(try await history.updateFinalWeight(id: shotId, weightHundredthsGram: -10) == false)
        #expect(try await journal.updateFinalWeight(id: shotId, weightHundredthsGram: 3_600) == true)

        // Reload both stores from disk to verify durable atomic persistence & untouched duration/notes.
        let reloadedHistory = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        let savedShot = try #require(await reloadedHistory.find(id: shotId))
        #expect(savedShot.weightHundredthsGram == 3_600)
        #expect(savedShot.elapsedMs == 32_200)
        #expect(savedShot.endedAtMs == nowMs)

        let reloadedJournal = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })
        let savedJournal = try #require(await reloadedJournal.find(id: shotId))
        #expect(savedJournal.observation.weightHundredthsGram == 3_600)
        #expect(savedJournal.observation.elapsedMs == 32_200)
        #expect(savedJournal.notes.taste == "甜感均衡")
        #expect(savedJournal.notes.rating == 5)
        #expect(savedJournal.notes.notesUpdatedAtMs == notesTsBefore)
    }
}
