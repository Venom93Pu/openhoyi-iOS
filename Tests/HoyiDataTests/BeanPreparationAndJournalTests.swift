import CryptoKit
import Foundation
@testable import HoyiData
import HoyiProtocol
import HoyiSession
import XCTest

final class BeanPreparationAndJournalTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-task5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeSandbox(name: String = "live-test") throws -> StorageSandbox {
        let base = tempRoot.appendingPathComponent(name, isDirectory: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    private func sha256UTF8Hex(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func makeBrewingPoints(
        durationSeconds: Int,
        pressure: Int = 90,
        flow: Int = 25,
        waterEnd: Int = 400,
        beverageEnd: Int? = nil,
        brewingFlag: Bool? = true
    ) -> [ShotPoint] {
        let stepMs: Int64 = 1_000
        return (0...durationSeconds).map { idx in
            let water = durationSeconds == 0 ? 0 : (waterEnd * idx) / durationSeconds
            let beverage = beverageEnd.map { durationSeconds == 0 ? 0 : ($0 * idx) / durationSeconds }
            return ShotPoint(
                elapsedMs: Int64(idx) * stepMs,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: flow,
                waterTenthsMl: water,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: beverage,
                brewing: brewingFlag,
                beverageHundredthsGram: beverage,
                beverageSource: beverage == nil ? nil : .confirmed
            )
        }
    }

    private func makeBackflushPoints(durationSeconds: Int = 18) -> [ShotPoint] {
        (0...durationSeconds).map { idx in
            let pressure = idx < 2 ? 20 : 85
            let flow = idx < 2 ? 12 : 0
            let water = idx < 2 ? 40 : 95
            return ShotPoint(
                elapsedMs: Int64(idx) * 1_000,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: flow,
                waterTenthsMl: water,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
    }

    // MARK: - RealExtractionClassifier Tests

    func testRealExtractionClassifierConstantsMatchUpstream() {
        XCTAssertEqual(RealExtractionClassifier.appMinBrewingSeconds, 8)
        XCTAssertEqual(RealExtractionClassifier.passiveMinBrewingSeconds, 15)
        XCTAssertEqual(RealExtractionClassifier.passiveLowPressureProfileMinSeconds, 20)
        XCTAssertEqual(RealExtractionClassifier.passiveManualPourOverMinSeconds, 25)
        XCTAssertEqual(RealExtractionClassifier.minBeverageHundredthsGram, 500)
        XCTAssertEqual(RealExtractionClassifier.rightLeverTargetStopMinBeverageHundredthsGram, 800)
        XCTAssertEqual(RealExtractionClassifier.lowPressurePourMinBeverageHundredthsGram, 1_500)
        XCTAssertEqual(RealExtractionClassifier.lowPressureProfileMinWaterTenthsMl, 400)
        XCTAssertEqual(RealExtractionClassifier.passivePeakPressureTenthsBar, 25)
        XCTAssertEqual(RealExtractionClassifier.passiveSustainedPressureTenthsBar, 20)
        XCTAssertEqual(RealExtractionClassifier.passiveSustainedPressureMinMs, 3_000)
        XCTAssertEqual(RealExtractionClassifier.rightLeverFastSustainedPressureMinMs, 2_000)
        XCTAssertEqual(RealExtractionClassifier.highFlowRinseMaxPeakPressureTenthsBar, 30)
        XCTAssertEqual(RealExtractionClassifier.highFlowRinseAvgFlowTenthsMlPerSec, 45.0)
        XCTAssertEqual(RealExtractionClassifier.highFlowRinseWaterTenthsMl, 450)
        XCTAssertEqual(RealExtractionClassifier.highFlowRinseMedianPressureTenthsBar, 15)
        XCTAssertEqual(RealExtractionClassifier.backflushPeakPressureTenthsBar, 50)
        XCTAssertEqual(RealExtractionClassifier.backflushHighPressureTenthsBar, 40)
        XCTAssertEqual(RealExtractionClassifier.backflushMaxNetWaterTenthsMl, 200)
        XCTAssertEqual(RealExtractionClassifier.backflushMinPostPressureWaterTenthsMl, 120)
    }

    func testRealExtractionClassifierRejectsNonEndedShortManualRinseAndBackflush() {
        let unknownResult = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .unknown,
                source: .appCurve,
                curveId: "factory-v3-001",
                observedRunning: true,
                points: makeBrewingPoints(durationSeconds: 25)
            )
        )
        XCTAssertFalse(unknownResult.isRealExtraction)
        XCTAssertEqual(unknownResult.reason, .notEnded)

        let shortManual = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .leftLeverManual,
                curveId: ShotHistoryStore.manualCurveId,
                observedRunning: true,
                observedMachineElapsedSeconds: 10,
                machineTimingInterrupted: false,
                points: makeBrewingPoints(durationSeconds: 10, pressure: 40, flow: 30, waterEnd: 350)
            )
        )
        XCTAssertFalse(shortManual.isRealExtraction)
        XCTAssertEqual(shortManual.reason, .shortManualRinse)

        let backflushApp = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .appCurve,
                curveId: "factory-v3-001",
                observedRunning: true,
                points: makeBackflushPoints(durationSeconds: 16)
            )
        )
        XCTAssertFalse(backflushApp.isRealExtraction)
        XCTAssertEqual(backflushApp.reason, .suspectedBackflush)

        let backflushManual = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .leftLeverManual,
                curveId: ShotHistoryStore.manualCurveId,
                observedRunning: true,
                observedMachineElapsedSeconds: 18,
                machineTimingInterrupted: false,
                points: makeBackflushPoints(durationSeconds: 18)
            )
        )
        XCTAssertFalse(backflushManual.isRealExtraction)
        XCTAssertEqual(backflushManual.reason, .suspectedBackflush)

        let sequenceLowFlow = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .appCurve,
                curveId: "seq-11111111-1111-1111-1111-111111111111",
                observedRunning: true,
                points: makeBackflushPoints(durationSeconds: 16)
            )
        )
        XCTAssertTrue(sequenceLowFlow.isRealExtraction)
        XCTAssertEqual(sequenceLowFlow.reason, .qualified)

        let lowPressurePassive = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: ShotHistoryStore.leverAutoCurveId,
                observedRunning: true,
                points: makeBrewingPoints(durationSeconds: 15, pressure: 12, flow: 40, waterEnd: 600)
            )
        )
        XCTAssertFalse(lowPressurePassive.isRealExtraction)
        XCTAssertEqual(lowPressurePassive.reason, .lowPressureRinse)

        let targetStopRightLever = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: ShotHistoryStore.leverAutoCurveId,
                stopReason: StopReason.targetWeight.rawValue,
                points: makeBrewingPoints(durationSeconds: 9, pressure: 80, flow: 20, waterEnd: 250, beverageEnd: 950)
            )
        )
        XCTAssertTrue(targetStopRightLever.isRealExtraction)
        XCTAssertEqual(targetStopRightLever.reason, .qualified)

        let lowBeverage = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .appCurve,
                curveId: "factory-v3-001",
                points: makeBrewingPoints(durationSeconds: 20, beverageEnd: 350)
            )
        )
        XCTAssertFalse(lowBeverage.isRealExtraction)
        XCTAssertEqual(lowBeverage.reason, .lowBeverageWeight)
    }

    // MARK: - BeanPreparationStore Review Focus #2 Tests

    func testPrepareLeavesInventoryUntouchedAndNonExtractionsReleaseClaim() async throws {
        let sandbox = try makeSandbox()
        let clockBox = LockedClock(nowMs: 1_700_000_000_000)
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { clockBox.nowMs })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { clockBox.nowMs })
        let prep = try BeanPreparationStore(sandbox: sandbox, clock: { clockBox.nowMs })

        let batch = BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Yirgacheffe"), initialMg: 100_000)
        _ = try await inventory.addBatch(eventId: "add-1", batch: batch)

        let prepared = try await prep.prepare(
            eventId: "prep-1",
            batchId: "b1",
            beanId: "bean1",
            beanName: "Yirgacheffe",
            amountMg: 18_500,
            inventory: inventory
        )
        XCTAssertTrue(prepared.deductOnBrew)
        XCTAssertTrue(prepared.isReadyForBrew)
        XCTAssertFalse(prepared.stockDeducted)
        let balanceAfterPrepare = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balanceAfterPrepare, 100_000)
        let islandReady = await prep.unconfirmedDoseForIsland(active: false)
        XCTAssertNil(islandReady)

        // Verify raw file uses plain UTF-8 sha256(payload) wrapper
        let rawPrepData = try Data(contentsOf: sandbox.filesDirectory.appendingPathComponent(BeanPreparationStore.fileName))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: rawPrepData) as? [String: Any])
        XCTAssertEqual(root["version"] as? Int, 1)
        let payload = try XCTUnwrap(root["payload"] as? String)
        let sha256 = try XCTUnwrap(root["sha256"] as? String)
        XCTAssertEqual(sha256, sha256UTF8Hex(payload))

        // 1) UNKNOWN shot releases claim with 0 deduction
        let unknownShot = BrewJournalObservation(
            id: "shot-unknown",
            curveId: "factory-v3-001",
            startedAtMs: 1_700_000_010_000,
            endedAtMs: nil,
            elapsedMs: 5_000,
            status: .unknown,
            reason: nil,
            weightHundredthsGram: nil
        )
        try await journal.observe(unknownShot)
        _ = try await prep.claim(shotId: "shot-unknown")
        let unknownReport = try await prep.settlePending(journal: journal, inventory: inventory)
        XCTAssertEqual(unknownReport.outcome, .releasedNonExtraction)
        XCTAssertEqual(unknownReport.classifierReason, .notEnded)
        let afterUnknown = await prep.current()
        XCTAssertNil(afterUnknown?.shotId)
        XCTAssertEqual(afterUnknown?.isReadyForBrew, true)
        let bal1 = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(bal1, 100_000)

        // 2) Short <12s manual rinse releases claim with 0 deduction
        let rinseShot = BrewJournalObservation(
            id: "shot-rinse",
            curveId: ShotHistoryStore.manualCurveId,
            startedAtMs: 1_700_000_020_000,
            endedAtMs: 1_700_000_029_000,
            elapsedMs: 9_000,
            status: .ended,
            reason: nil,
            weightHundredthsGram: nil,
            observedMachineElapsedSeconds: 9,
            timingEvidenceVersion: 1,
            observedSampleCoverageMs: 9_000,
            machineTimingInterrupted: false
        )
        try await journal.observe(rinseShot)
        _ = try await prep.claimPassive(shotId: "shot-rinse", nowMs: 1_700_000_029_000)
        let rinseReport = try await prep.settlePending(journal: journal, inventory: inventory)
        XCTAssertEqual(rinseReport.outcome, .releasedNonExtraction)
        XCTAssertEqual(rinseReport.classifierReason, .shortManualRinse)
        let afterRinse = await prep.current()
        XCTAssertNil(afterRinse?.shotId)
        let bal2 = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(bal2, 100_000)

        // 3) High-pressure low-water backflush releases claim with 0 deduction
        let backflushShot = BrewJournalObservation(
            id: "shot-backflush",
            curveId: "factory-v3-001",
            startedAtMs: 1_700_000_040_000,
            endedAtMs: 1_700_000_058_000,
            elapsedMs: 18_000,
            status: .ended,
            reason: nil,
            weightHundredthsGram: nil
        )
        try await journal.observe(backflushShot)
        _ = try await prep.claim(shotId: "shot-backflush")
        let backflushPoints = makeBackflushPoints(durationSeconds: 18)
        let backflushReport = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { id in
                id == "shot-backflush" ? BeanPreparationShotEvidence(
                    status: .ended,
                    curveId: "factory-v3-001",
                    observedRunning: true,
                    endedAtMs: 1_700_000_058_000,
                    points: backflushPoints
                ) : nil
            }
        )
        XCTAssertEqual(backflushReport.outcome, .releasedNonExtraction)
        XCTAssertEqual(backflushReport.classifierReason, .suspectedBackflush)
        let afterBackflush = await prep.current()
        XCTAssertNil(afterBackflush?.shotId)
        let bal3 = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(bal3, 100_000)
    }

    func testSettleIdempotentDeductAndRevertPreservesTastingNotes() async throws {
        let sandbox = try makeSandbox()
        let clockBox = LockedClock(nowMs: 1_700_000_000_000)
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { clockBox.nowMs })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { clockBox.nowMs })
        let prep = try BeanPreparationStore(sandbox: sandbox, clock: { clockBox.nowMs })

        let batch = BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Gesha"), initialMg: 50_000)
        _ = try await inventory.addBatch(eventId: "add-1", batch: batch)
        _ = try await prep.prepare(
            eventId: "prep-1",
            batchId: "b1",
            beanId: "bean1",
            beanName: "Gesha",
            amountMg: 18_000,
            inventory: inventory
        )

        let shotId = "shot-real-1"
        try await journal.observe(
            BrewJournalObservation(
                id: shotId,
                curveId: "factory-v3-002",
                startedAtMs: 1_700_000_100_000,
                endedAtMs: 1_700_000_128_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 3_600
            )
        )
        _ = try await prep.claim(shotId: shotId)

        let goodPoints = makeBrewingPoints(durationSeconds: 28, pressure: 90, flow: 20, waterEnd: 520, beverageEnd: 3_600)
        let report = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in
                BeanPreparationShotEvidence(
                    status: .ended,
                    curveId: "factory-v3-002",
                    observedRunning: true,
                    endedAtMs: 1_700_000_128_000,
                    points: goodPoints
                )
            }
        )
        XCTAssertEqual(report.outcome, .settledDeducted)
        XCTAssertTrue(report.settled)

        let eventsAfterSettle = await inventory.events()
        XCTAssertTrue(eventsAfterSettle.contains { $0.eventId == "shot-dose:\(shotId)" && $0.deltaMg == -18_000 })
        let balAfterSettle = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterSettle, 32_000)

        // Calling settlePending again is a no-op (no double deduction)
        let secondReport = try await prep.settlePending(journal: journal, inventory: inventory)
        XCTAssertEqual(secondReport.outcome, .none)
        let balAfterSecond = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterSecond, 32_000)

        // User records tasting / grind / rating notes
        let rawLinked = await journal.find(id: shotId)
        let linked = try XCTUnwrap(rawLinked)
        XCTAssertEqual(linked.notes.beanId, "bean1")
        XCTAssertEqual(linked.notes.beanName, "Gesha")
        XCTAssertEqual(linked.notes.doseMg, 18_000)
        try await journal.editUserNotes(
            id: shotId,
            notes: BrewJournalNotes(
                beanId: linked.notes.beanId,
                beanName: linked.notes.beanName,
                doseMg: linked.notes.doseMg,
                grind: "1.8",
                curveExpectation: "sweet floral",
                taste: "jasmine bergamot",
                nextAdjustment: "keep",
                rating: 5
            ),
            nowMs: 1_700_000_200_000
        )

        // Revert refunds once via shot-revert:<shotId> and preserves tasting/grind/rating
        let revert1 = try await prep.revertSettledShot(
            shotId: shotId,
            inventory: inventory,
            journal: journal,
            reason: "误关联空放"
        )
        XCTAssertEqual(revert1, .reverted)
        let balAfterRevert = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterRevert, 50_000)
        let eventsAfterRevert = await inventory.events()
        XCTAssertTrue(eventsAfterRevert.contains { $0.eventId == "shot-revert:\(shotId)" && $0.deltaMg == 18_000 })

        let revert2 = try await prep.revertSettledShot(
            shotId: shotId,
            inventory: inventory,
            journal: journal,
            reason: "重复点击"
        )
        XCTAssertEqual(revert2, .alreadyReverted)
        let balAfterRepeatRevert = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterRepeatRevert, 50_000)

        let rawAfterRevert = await journal.find(id: shotId)
        let afterRevertEntry = try XCTUnwrap(rawAfterRevert)
        XCTAssertNil(afterRevertEntry.notes.beanId)
        XCTAssertNil(afterRevertEntry.notes.beanName)
        XCTAssertNil(afterRevertEntry.notes.doseMg)
        XCTAssertEqual(afterRevertEntry.notes.grind, "1.8")
        XCTAssertEqual(afterRevertEntry.notes.curveExpectation, "sweet floral")
        XCTAssertEqual(afterRevertEntry.notes.taste, "jasmine bergamot")
        XCTAssertEqual(afterRevertEntry.notes.nextAdjustment, "keep")
        XCTAssertEqual(afterRevertEntry.notes.rating, 5)
        XCTAssertEqual(afterRevertEntry.notes.notesUpdatedAtMs, 1_700_000_200_000)

        let rawRestored = await prep.current()
        let restoredDose = try XCTUnwrap(rawRestored)
        XCTAssertNil(restoredDose.shotId)
        XCTAssertTrue(restoredDose.isReadyForBrew)
    }

    func testSettleInsufficientStockLinksJournalWithoutNegativeBalanceOrThrow() async throws {
        let sandbox = try makeSandbox()
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { 1_700_000_000_000 })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_700_000_000_000 })
        let prep = try BeanPreparationStore(sandbox: sandbox, clock: { 1_700_000_000_000 })

        let batch = BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Sidama"), initialMg: 20_000)
        _ = try await inventory.addBatch(eventId: "add-1", batch: batch)
        _ = try await prep.prepare(
            eventId: "prep-1",
            batchId: "b1",
            beanId: "bean1",
            beanName: "Sidama",
            amountMg: 18_000,
            inventory: inventory
        )
        // Drain stock before shot settles
        _ = try await inventory.consume(eventId: "manual-drain", batchId: "b1", amountMg: 15_000)

        let shotId = "shot-low-stock"
        try await journal.observe(
            BrewJournalObservation(
                id: shotId,
                curveId: "factory-v3-001",
                startedAtMs: 1_700_000_010_000,
                endedAtMs: 1_700_000_038_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 3_500
            )
        )
        _ = try await prep.claim(shotId: shotId)
        let points = makeBrewingPoints(durationSeconds: 28, beverageEnd: 3_500)
        let report = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in
                BeanPreparationShotEvidence(status: .ended, curveId: "factory-v3-001", observedRunning: true, points: points)
            }
        )
        XCTAssertEqual(report.outcome, .settledInsufficientStock)
        XCTAssertTrue(report.settled)
        let bal = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(bal, 5_000)

        let rawEntry = await journal.find(id: shotId)
        let entry = try XCTUnwrap(rawEntry)
        XCTAssertEqual(entry.notes.beanId, "bean1")
        XCTAssertEqual(entry.notes.beanName, "Sidama")
        XCTAssertEqual(entry.notes.doseMg, 18_000)
    }

    func testPassiveAutoClaimRejectsNilTimestampNegativeDriftAndExpiredWindow() async throws {
        let sandbox = try makeSandbox()
        let baseMs: Int64 = 1_700_000_000_000
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { baseMs })
        _ = try await inventory.addBatch(
            eventId: "add-1",
            batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Kenya"), initialMg: 100_000)
        )

        // 1) Legacy dose without preparedAtMs / confirmedAtMs -> rejected
        let legacyPayload = """
        {"usedIds":["legacy-1"],"dose":{"eventId":"legacy-1","batchId":"b1","beanId":"bean1","beanName":"Kenya","amountMg":18000,"attempted":true,"confirmed":true,"shotId":null,"associated":false}}
        """
        let legacyEnvelope: [String: Any] = [
            "version": 1,
            "payload": legacyPayload,
            "sha256": sha256UTF8Hex(legacyPayload),
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyEnvelope, options: [])
        let prepURL = sandbox.filesDirectory.appendingPathComponent(BeanPreparationStore.fileName)
        try legacyData.write(to: prepURL)

        let legacyPrep = try BeanPreparationStore(sandbox: sandbox, clock: { baseMs })
        let legacyClaim = try await legacyPrep.claimPassive(shotId: "p-nil", nowMs: baseMs)
        XCTAssertNil(legacyClaim)
        // Legacy unconfirmed dose surfaces on island only when not active
        let unconfirmedLegacyPayload = """
        {"usedIds":["legacy-u"],"dose":{"eventId":"legacy-u","batchId":"b1","beanId":"bean1","beanName":"Kenya","amountMg":18000,"attempted":true,"confirmed":false,"shotId":null,"associated":false}}
        """
        let unconfirmedEnvelope: [String: Any] = [
            "version": 1,
            "payload": unconfirmedLegacyPayload,
            "sha256": sha256UTF8Hex(unconfirmedLegacyPayload),
        ]
        try JSONSerialization.data(withJSONObject: unconfirmedEnvelope).write(to: prepURL)
        let unconfirmedPrep = try BeanPreparationStore(sandbox: sandbox, clock: { baseMs })
        let islandInactive = await unconfirmedPrep.unconfirmedDoseForIsland(active: false)
        let islandActive = await unconfirmedPrep.unconfirmedDoseForIsland(active: true)
        XCTAssertEqual(islandInactive?.eventId, "legacy-u")
        XCTAssertNil(islandActive)

        // 2) Negative drift and > 7_200_000ms rejected; exact 7_200_000ms accepted
        let sandbox2 = try makeSandbox(name: "passive-window")
        let inv2 = try BeanInventoryStore(sandbox: sandbox2, clock: { baseMs })
        _ = try await inv2.addBatch(
            eventId: "add-1",
            batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Kenya"), initialMg: 100_000)
        )
        let prep2 = try BeanPreparationStore(sandbox: sandbox2, clock: { baseMs })
        _ = try await prep2.prepare(
            eventId: "prep-w",
            batchId: "b1",
            beanId: "bean1",
            beanName: "Kenya",
            amountMg: 18_000,
            inventory: inv2
        )

        let negativeDrift = try await prep2.claimPassive(shotId: "p-neg", nowMs: baseMs - 1)
        XCTAssertNil(negativeDrift)
        let tooOld = try await prep2.claimPassive(shotId: "p-old", nowMs: baseMs + 7_200_001)
        XCTAssertNil(tooOld)
        let exactBoundary = try await prep2.claimPassive(shotId: "p-ok", nowMs: baseMs + 7_200_000)
        XCTAssertEqual(exactBoundary?.shotId, "p-ok")
    }

    // MARK: - BrewJournalStore Tests

    func testBrewJournalSchemaSelectionNotesUpdatedAtInvarianceAndColdStartDowngrade() async throws {
        let sandbox = try makeSandbox()
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_700_000_000_000 })
        let fileURL = sandbox.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)

        // Schema 3 when no v5 notes and no inline interruption exported
        try await journal.observe(
            BrewJournalObservation(
                id: "s1",
                curveId: "factory-v3-001",
                startedAtMs: 1_700_000_001_000,
                endedAtMs: 1_700_000_029_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 3_600
            )
        )
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(root["schema"] as? Int, 3)

        // Schema 4 via exportJSON when machineTimingInterrupted is present
        try await journal.observe(
            BrewJournalObservation(
                id: "s-int",
                curveId: ShotHistoryStore.manualCurveId,
                startedAtMs: 1_700_000_002_000,
                endedAtMs: 1_700_000_022_000,
                elapsedMs: 20_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: nil,
                observedMachineElapsedSeconds: 15,
                timingEvidenceVersion: 1,
                observedSampleCoverageMs: 20_000,
                machineTimingInterrupted: true
            )
        )
        let exportedV4 = try await journal.exportJSON()
        let exportedV4Obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(exportedV4.utf8)) as? [String: Any])
        XCTAssertEqual(exportedV4Obj["schema"] as? Int, 4)

        // Schema 5 when rating/notesUpdatedAtMs are set; notesUpdatedAtMs invariant on bean-only edits
        try await journal.editUserNotes(
            id: "s1",
            notes: BrewJournalNotes(grind: "2.0", taste: "cocoa", rating: 4),
            nowMs: 1_700_000_111_000
        )
        root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(root["schema"] as? Int, 5)
        let rawEntry1a = await journal.find(id: "s1")
        var entry1 = try XCTUnwrap(rawEntry1a)
        XCTAssertEqual(entry1.notes.notesUpdatedAtMs, 1_700_000_111_000)

        try await journal.editUserNotes(
            id: "s1",
            notes: BrewJournalNotes(
                beanId: "bean-x",
                beanName: "Brazil",
                doseMg: 19_000,
                grind: "2.0",
                taste: "cocoa",
                rating: 4,
                notesUpdatedAtMs: 9_999_999_999_999
            ),
            nowMs: 1_700_000_999_000
        )
        let rawEntry1b = await journal.find(id: "s1")
        entry1 = try XCTUnwrap(rawEntry1b)
        XCTAssertEqual(entry1.notes.beanId, "bean-x")
        XCTAssertEqual(entry1.notes.notesUpdatedAtMs, 1_700_000_111_000)

        // Mismatched beanId/beanName throws
        do {
            try await journal.edit(id: "s1", notes: BrewJournalNotes(beanId: "only-id"))
            XCTFail("Expected invalidArgument when beanId != nil && beanName == nil")
        } catch let error as BrewJournalError {
            if case .invalidArgument = error {
                // expected
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Cold-start downgrade of STARTING / RUNNING / STOP_REQUESTED -> UNKNOWN
        let sandbox2 = try makeSandbox(name: "cold-start")
        let entriesArray: [[String: Any]] = [
            [
                "shot": [
                    "id": "r1",
                    "curveId": "factory-v3-001",
                    "startedAtMs": 1_700_000_010_000,
                    "endedAtMs": NSNull(),
                    "elapsedMs": NSNull(),
                    "status": "RUNNING",
                    "reason": NSNull(),
                    "weightHundredthsGram": NSNull(),
                ],
                "notes": [
                    "beanId": NSNull(),
                    "beanName": NSNull(),
                    "doseMg": NSNull(),
                    "grind": "",
                    "curveExpectation": "",
                    "taste": "",
                    "nextAdjustment": "",
                ],
            ]
        ]
        let coldDoc: [String: Any] = [
            "schema": 1,
            "entries": entriesArray,
            "checksum": try CanonicalJSONChecksum.sha256Hex(entriesArray),
        ]
        let coldURL = sandbox2.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)
        try JSONSerialization.data(withJSONObject: coldDoc).write(to: coldURL)
        let recoveredJournal = try BrewJournalStore(sandbox: sandbox2)
        let rawRecovered = await recoveredJournal.find(id: "r1")
        let recoveredEntry = try XCTUnwrap(rawRecovered)
        XCTAssertEqual(recoveredEntry.observation.status, .unknown)

        // Corrupted checksum throws without deleting/overwriting original disk bytes
        let sandbox3 = try makeSandbox(name: "corrupt-journal")
        let corruptBytes = Data(#"{"schema":3,"entries":[],"checksum":"deadbeef"}"#.utf8)
        let corruptURL = sandbox3.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)
        try corruptBytes.write(to: corruptURL)
        XCTAssertThrowsError(try BrewJournalStore(sandbox: sandbox3))
        XCTAssertEqual(try Data(contentsOf: corruptURL), corruptBytes)

        let prepCorruptURL = sandbox3.filesDirectory.appendingPathComponent(BeanPreparationStore.fileName)
        let prepCorruptBytes = Data(#"{"version":1,"payload":"{\"usedIds\":[],\"dose\":null}","sha256":"0000"}"#.utf8)
        try prepCorruptBytes.write(to: prepCorruptURL)
        XCTAssertThrowsError(try BeanPreparationStore(sandbox: sandbox3))
        XCTAssertEqual(try Data(contentsOf: prepCorruptURL), prepCorruptBytes)
    }

    // MARK: - PassthroughDocumentValidator Tests

    func testPassthroughDocumentValidatorAcceptsValidAndRejectsMalformed() throws {
        // 1) legacy_history.json
        let validLegacyHistory = Data("""
        {
          "version": 1,
          "items": [{
            "id": "legacy-shot-1",
            "createdAt": 1700000000000,
            "durationSec": 30,
            "chartSlot": 1,
            "profileName": "Classic",
            "snapshot": {"temp": 93},
            "points": {
              "t": [0, 15, 30],
              "press": [1.0, 9.0, 6.0],
              "flow": [4.0, 2.0, 1.5],
              "wFlow": [0.0, 1.8, 1.2],
              "wTrend": [0.0, 0.2, -0.1]
            }
          }]
        }
        """.utf8)
        XCTAssertNoThrow(try PassthroughDocumentValidator.validateLegacyHistory(validLegacyHistory))
        XCTAssertNoThrow(try PassthroughDocumentValidator.validate(fileName: PassthroughDocumentValidator.legacyHistoryFileName, data: validLegacyHistory))

        let badLegacyHistoryVersion = Data(#"{"version":2,"items":[]}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyHistory(badLegacyHistoryVersion))
        let badLegacyHistoryPoints = Data("""
        {"version":1,"items":[{"id":"a1","createdAt":1700000000000,"durationSec":20,"chartSlot":null,"profileName":"x","snapshot":null,"points":{"t":[5,4],"press":[1,1],"flow":[1,1],"wFlow":[0,0],"wTrend":[0,0]}}]}
        """.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyHistory(badLegacyHistoryPoints))

        // 2) legacy_curves.json
        let validLegacyCurves = Data("""
        {
          "format": "openhoyi-legacy-curves-v1",
          "factoryVersion": 3,
          "categoryConfig": {"labels": {"classic": "Classic"}},
          "items": [
            {"name": "Slot 1", "category": "classic", "factory": true, "temp": 93, "flow": 45, "weight": 360, "seg": 3},
            null
          ]
        }
        """.utf8)
        XCTAssertNoThrow(try PassthroughDocumentValidator.validateLegacyCurves(validLegacyCurves))
        let badLegacyCurvesFormat = Data(#"{"format":"wrong","items":[{}]}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyCurves(badLegacyCurvesFormat))
        let emptyLegacyCurves = Data(#"{"format":"openhoyi-legacy-curves-v1","items":[]}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyCurves(emptyLegacyCurves))

        // 3) bean_sync_links_v1.json (schema 1 canonical SHA-256)
        let syncPayload: [String: Any] = [
            "links": [
                "link-1": [
                    "localBeanId": "bean1",
                    "localBatchId": "b1",
                    "externalBeanId": "ext1",
                    "peerId": "peer1",
                    "linkedAtMs": 1_700_000_000_000,
                ]
            ],
            "peers": [:],
            "serverEventSeq": 1,
            "serverBrewSeq": 2,
        ]
        let syncDoc: [String: Any] = [
            "schema": 1,
            "payload": syncPayload,
            "checksum": try CanonicalJSONChecksum.sha256Hex(syncPayload),
        ]
        let validSync = try JSONSerialization.data(withJSONObject: syncDoc)
        XCTAssertNoThrow(try PassthroughDocumentValidator.validateBeanSyncLinks(validSync))

        var badSync = syncDoc
        badSync["checksum"] = "bad"
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateBeanSyncLinks(JSONSerialization.data(withJSONObject: badSync)))

        // 4) ai_automatic_shot_review_attempts_v1.json
        let validReviews = Data(#"{"shot-1":{"status":"READY","text":"Balanced extraction"},"shot-2":{"status":"FAILED"}}"#.utf8)
        XCTAssertNoThrow(try PassthroughDocumentValidator.validateShotReviewAttempts(validReviews))
        let readyWithoutText = Data(#"{"shot-1":{"status":"READY"}}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateShotReviewAttempts(readyWithoutText))
        let tooLongText = String(repeating: "a", count: 361)
        let readyTooLong = Data("{\"shot-1\":{\"status\":\"READY\",\"text\":\"\(tooLongText)\"}}".utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateShotReviewAttempts(readyTooLong))
        let failedWithText = Data(#"{"shot-1":{"status":"FAILED","text":"should not exist"}}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateShotReviewAttempts(failedWithText))
        let invalidShotId = Data(#"{"bad_id!":{"status":"PENDING"}}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateShotReviewAttempts(invalidShotId))
        XCTAssertThrowsError(try PassthroughDocumentValidator.validate(fileName: "unknown.json", data: Data("{}".utf8)))
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyHistory(Data(count: PassthroughDocumentValidator.maxLegacyHistoryBytes + 1)))
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyCurves(Data(count: PassthroughDocumentValidator.maxLegacyCurvesBytes + 1)))
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateShotReviewAttempts(Data("{".utf8)))
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateShotReviewAttempts(Data(count: PassthroughDocumentValidator.maxShotReviewAttemptsBytes + 1)))

        let trailingGarbage = Data(#"{"version":1,"items":[]} junk"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyHistory(trailingGarbage))
        let floatSchemaSync = Data(#"{"schema":1.0,"payload":{"links":{},"peers":{}},"checksum":"0000"}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateBeanSyncLinks(floatSchemaSync))
        let badLegacyDupId = Data("""
        {"version":1,"items":[
          {"id":"d1","createdAt":1700000000000,"durationSec":20,"chartSlot":null,"profileName":"a","snapshot":null,"points":{"t":[0],"press":[1],"flow":[1],"wFlow":[0],"wTrend":[0]}},
          {"id":"d1","createdAt":1700000000001,"durationSec":20,"chartSlot":null,"profileName":"b","snapshot":null,"points":{"t":[0],"press":[1],"flow":[1],"wFlow":[0],"wTrend":[0]}}
        ]}
        """.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyHistory(badLegacyDupId))
        let badCurveName = Data(#"{"format":"openhoyi-legacy-curves-v1","items":[{"name":123}]}"#.utf8)
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateLegacyCurves(badCurveName))
        let badSyncShots = [
            "schema": 1,
            "payload": ["links": [:], "peers": ["p1": ["syncedShots": "not-an-object"]]],
            "checksum": try CanonicalJSONChecksum.sha256Hex(["links": [:], "peers": ["p1": ["syncedShots": "not-an-object"]]]),
        ] as [String: Any]
        XCTAssertThrowsError(try PassthroughDocumentValidator.validateBeanSyncLinks(JSONSerialization.data(withJSONObject: badSyncShots)))
    }

    func testBrewJournalEmojiUTF16ChecksumAndShortRinseHidingAndInlineMigrationBarrier() async throws {
        // Emoji ("☕️" / "🫘") surrogate-pair UTF-16 length parity
        let sandbox = try makeSandbox(name: "emoji-journal")
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_700_000_000_000 })
        try await journal.observe(
            BrewJournalObservation(
                id: "s-emoji",
                curveId: "factory-v3-001",
                startedAtMs: 1_700_000_001_000,
                endedAtMs: 1_700_000_029_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 3_600
            )
        )
        try await journal.editUserNotes(
            id: "s-emoji",
            notes: BrewJournalNotes(beanId: "b-e", beanName: "埃塞🫘豆", taste: "柑橘🍊花香"),
            nowMs: 1_700_000_050_000
        )
        let reloaded = try BrewJournalStore(sandbox: sandbox)
        let reloadedRaw = await reloaded.find(id: "s-emoji")
        let reloadedEntry = try XCTUnwrap(reloadedRaw)
        XCTAssertEqual(reloadedEntry.notes.taste, "柑橘🍊花香")

        // Short unannotated manual rinse (<12s) is ignored on observe when timing evidence is readable
        let rinseSandbox = try makeSandbox(name: "rinse-journal")
        let rinseJournal = try BrewJournalStore(sandbox: rinseSandbox)
        let rinseObs = BrewJournalObservation(
            id: "rinse-1",
            curveId: ShotHistoryStore.manualCurveId,
            startedAtMs: 1_700_000_010_000,
            endedAtMs: 1_700_000_019_000,
            elapsedMs: 9_000,
            status: .ended,
            reason: nil,
            weightHundredthsGram: nil,
            observedMachineElapsedSeconds: 9,
            timingEvidenceVersion: 1,
            observedSampleCoverageMs: 9_000,
            machineTimingInterrupted: false
        )
        try await rinseJournal.observe(rinseObs)
        let rejectedList = await rinseJournal.entries()
        XCTAssertTrue(rejectedList.isEmpty)
        let rejectedFind = await rinseJournal.find(id: "rinse-1")
        XCTAssertNil(rejectedFind)

        // When timing evidence is unreadable, a short manual rinse (without short coverage removal) is stored & visible;
        // reopening with readable timing evidence hides it via isHiddenRinse while retaining it on disk when coverageMs is nil.
        let unreadableJournal = try BrewJournalStore(
            sandbox: rinseSandbox,
            timingEvidence: { throw ShotHistoryError.unreadableTimingEvidence }
        )
        let legacyRinseObs = BrewJournalObservation(
            id: "rinse-stored",
            curveId: ShotHistoryStore.manualCurveId,
            startedAtMs: 1_700_000_012_000,
            endedAtMs: 1_700_000_021_000,
            elapsedMs: 9_000,
            status: .ended,
            reason: nil,
            weightHundredthsGram: nil,
            observedMachineElapsedSeconds: 9,
            timingEvidenceVersion: 1,
            observedSampleCoverageMs: nil,
            machineTimingInterrupted: false
        )
        try await unreadableJournal.observe(legacyRinseObs)
        let hiddenWhenUnreadable = await unreadableJournal.isHiddenRinse(id: "rinse-stored")
        XCTAssertFalse(hiddenWhenUnreadable)
        let visibleWhenUnreadable = await unreadableJournal.find(id: "rinse-stored")
        XCTAssertNotNil(visibleWhenUnreadable)

        let reopenedReadable = try BrewJournalStore(
            sandbox: rinseSandbox,
            timingEvidence: {
                [legacyRinseObs.timingIdentity: ShotTimingEvidence(shotId: "rinse-stored", seconds: 9, sampleCoverageMs: nil, interrupted: false)]
            }
        )
        let hiddenWhenReadable = await reopenedReadable.isHiddenRinse(id: "rinse-stored")
        XCTAssertTrue(hiddenWhenReadable)
        let findWhenReadable = await reopenedReadable.find(id: "rinse-stored")
        XCTAssertNil(findWhenReadable)
        let visibleList = await reopenedReadable.entries()
        XCTAssertTrue(visibleList.isEmpty)

        // Inline v4 timing evidence is NOT overwritten before external sidecar matches
        let v4Sandbox = try makeSandbox(name: "v4-inline")
        let v4Entries: [[String: Any]] = [
            [
                "shot": [
                    "id": "v4-1",
                    "curveId": "manual",
                    "startedAtMs": 1_700_000_010_000,
                    "endedAtMs": 1_700_000_030_000,
                    "elapsedMs": 20_000,
                    "status": "RUNNING",
                    "reason": NSNull(),
                    "weightHundredthsGram": NSNull(),
                    "observedMachineElapsedSeconds": 10,
                    "timingEvidenceVersion": 1,
                    "observedSampleCoverageMs": 20_000,
                    "machineTimingInterrupted": true,
                ],
                "notes": [
                    "beanId": NSNull(),
                    "beanName": NSNull(),
                    "doseMg": NSNull(),
                    "grind": "",
                    "curveExpectation": "",
                    "taste": "",
                    "nextAdjustment": "",
                ],
            ]
        ]
        let v4Doc: [String: Any] = [
            "schema": 4,
            "entries": v4Entries,
            "checksum": try CanonicalJSONChecksum.sha256Hex(v4Entries),
        ]
        let v4URL = v4Sandbox.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)
        let v4Bytes = try JSONSerialization.data(withJSONObject: v4Doc)
        try v4Bytes.write(to: v4URL)
        let barrierJournal = try BrewJournalStore(sandbox: v4Sandbox, timingEvidence: { [:] })
        let barrierRaw = await barrierJournal.find(id: "v4-1")
        XCTAssertEqual(barrierRaw?.observation.status, .unknown)
        XCTAssertEqual(try Data(contentsOf: v4URL), v4Bytes)
        do {
            try await barrierJournal.edit(id: "v4-1", notes: BrewJournalNotes(taste: "blocked"))
            XCTFail("Expected inlineEvidencePendingMigration")
        } catch let error as BrewJournalError {
            XCTAssertEqual(error, .inlineEvidencePendingMigration)
        }
        // Strict float / bool / trailing garbage checks
        XCTAssertThrowsError(try BrewJournalStore.validateDocumentData(Data(#"{"schema":3.0,"entries":[],"checksum":"0000"}"#.utf8)))
        XCTAssertThrowsError(try BeanPreparationStore.validateDocumentData(Data(#"{"version":1.0,"payload":"{}","sha256":"0000"}"#.utf8)))
        XCTAssertThrowsError(try BeanPreparationStore.validateDocumentData(Data(#"{"version":1,"payload":"{\"usedIds\":[],\"dose\":null}","sha256":"\#(sha256UTF8Hex("{\"usedIds\":[],\"dose\":null}"))"} junk"#.utf8)))
    }

    func testBeanPreparationConcurrentClaimPassiveAndSettleIdempotency() async throws {
        let sandbox = try makeSandbox(name: "concurrency")
        let nowMs: Int64 = 1_700_000_000_000
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { nowMs })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })
        let prep = try BeanPreparationStore(sandbox: sandbox, clock: { nowMs })

        _ = try await inventory.addBatch(
            eventId: "add-1",
            batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Colombia"), initialMg: 100_000)
        )
        _ = try await prep.prepare(
            eventId: "prep-c",
            batchId: "b1",
            beanId: "bean1",
            beanName: "Colombia",
            amountMg: 20_000,
            inventory: inventory
        )

        async let c1 = prep.claimPassive(shotId: "shot-A", nowMs: nowMs + 1_000)
        async let c2 = prep.claimPassive(shotId: "shot-B", nowMs: nowMs + 1_000)
        let results = try await [c1, c2]
        let winners = results.compactMap { $0?.shotId }
        XCTAssertEqual(winners.count, 1)
        let winnerId = winners[0]

        try await journal.observe(
            BrewJournalObservation(
                id: winnerId,
                curveId: ShotHistoryStore.leverAutoCurveId,
                startedAtMs: nowMs + 1_000,
                endedAtMs: nowMs + 29_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 4_000
            )
        )
        let points = makeBrewingPoints(durationSeconds: 28, pressure: 85, flow: 22, waterEnd: 550, beverageEnd: 4_000)
        async let s1 = prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in
                BeanPreparationShotEvidence(status: .ended, curveId: ShotHistoryStore.leverAutoCurveId, observedRunning: true, points: points)
            }
        )
        async let s2 = prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in
                BeanPreparationShotEvidence(status: .ended, curveId: ShotHistoryStore.leverAutoCurveId, observedRunning: true, points: points)
            }
        )
        let settleOutcomes = try await [s1, s2].map(\.outcome)
        XCTAssertEqual(settleOutcomes.filter { $0 == .settledDeducted }.count, 1)
        XCTAssertEqual(settleOutcomes.filter { $0 == .none }.count, 1)
        let finalBalance = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(finalBalance, 80_000)
    }

    func testWithSerializedEnforcesStrictFIFOOrderUnderBarging() async throws {
        let sandbox = try makeSandbox(name: "fifo")
        let prep = try BeanPreparationStore(sandbox: sandbox, clock: { 1_700_000_000_000 })
        let order = LockedStringArray()
        let gateA = AsyncGate()
        let enteredA = AsyncGate()

        // Task A acquires the turnstile and holds it open while B and C queue behind it.
        let taskA = Task {
            try await prep.withSerialized {
                order.append("A")
                await enteredA.open()
                await gateA.wait()
            }
        }
        await enteredA.wait()

        let taskB = Task {
            try await prep.withSerialized {
                order.append("B")
                await Task.yield()
            }
        }
        while await prep.serializedWaiterCount < 1 {
            await Task.yield()
        }

        let taskC = Task {
            try await prep.withSerialized {
                order.append("C")
                await Task.yield()
            }
        }
        while await prep.serializedWaiterCount < 2 {
            await Task.yield()
        }

        // Open A's gate and immediately spawn bargers D and E; direct handoff must keep B and C ahead.
        await gateA.open()
        let taskD = Task {
            try await prep.withSerialized {
                order.append("D")
            }
        }
        let taskE = Task {
            try await prep.withSerialized {
                order.append("E")
            }
        }

        try await taskA.value
        try await taskB.value
        try await taskC.value
        try await taskD.value
        try await taskE.value

        let recorded = order.snapshot()
        XCTAssertEqual(Array(recorded.prefix(3)), ["A", "B", "C"])
        XCTAssertEqual(Set(recorded), ["A", "B", "C", "D", "E"])
    }

    func testRevertSettledShotRetriesPartialJournalAndPrepFailuresWithoutDoubleRefund() async throws {
        let sandbox = try makeSandbox(name: "revert-partial-failure")
        let nowMs: Int64 = 1_700_000_000_000
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { nowMs })
        let journalFailSwitch = LockedFlag()
        let prepFailSwitch = LockedFlag()

        let journalURL = sandbox.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)
        let journal = try BrewJournalStore(
            fileURL: journalURL,
            clock: { nowMs },
            writer: { data, url in
                if journalFailSwitch.value { return false }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            }
        )
        let prepURL = sandbox.filesDirectory.appendingPathComponent(BeanPreparationStore.fileName)
        let prep = try BeanPreparationStore(
            fileURL: prepURL,
            clock: { nowMs },
            writer: { data, url in
                if prepFailSwitch.value { return false }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            }
        )

        _ = try await inventory.addBatch(
            eventId: "add-1",
            batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Ethiopia"), initialMg: 60_000)
        )
        let goodPoints = makeBrewingPoints(durationSeconds: 28, pressure: 90, flow: 20, waterEnd: 520, beverageEnd: 3_600)

        // Scenario A: step (1) inventory.adjust succeeds, step (2) journal.edit fails; retry finishes cleanup with 0 double-refund
        _ = try await prep.prepare(
            eventId: "prep-1",
            batchId: "b1",
            beanId: "bean1",
            beanName: "Ethiopia",
            amountMg: 18_000,
            inventory: inventory
        )
        let shot1 = "shot-fail-journal"
        try await journal.observe(
            BrewJournalObservation(
                id: shot1,
                curveId: "factory-v3-001",
                startedAtMs: nowMs + 1_000,
                endedAtMs: nowMs + 29_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 3_600
            )
        )
        _ = try await prep.claim(shotId: shot1)
        let settle1 = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in
                BeanPreparationShotEvidence(status: .ended, curveId: "factory-v3-001", observedRunning: true, points: goodPoints)
            }
        )
        XCTAssertEqual(settle1.outcome, .settledDeducted)
        let rawLinked1 = await journal.find(id: shot1)
        let linked1 = try XCTUnwrap(rawLinked1)
        try await journal.editUserNotes(
            id: shot1,
            notes: BrewJournalNotes(
                beanId: linked1.notes.beanId,
                beanName: linked1.notes.beanName,
                doseMg: linked1.notes.doseMg,
                grind: "1.9",
                taste: "peach tea",
                rating: 5
            ),
            nowMs: nowMs + 50_000
        )

        journalFailSwitch.value = true
        do {
            _ = try await prep.revertSettledShot(shotId: shot1, inventory: inventory, journal: journal, reason: "partial test")
            XCTFail("Expected BrewJournalError.persistenceFailed")
        } catch let error as BrewJournalError {
            if case .persistenceFailed = error {
                // expected
            } else {
                XCTFail("Unexpected journal error: \(error)")
            }
        }
        let balAfterPartialA = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterPartialA, 60_000)
        let rawDirty1 = await journal.find(id: shot1)
        XCTAssertEqual(rawDirty1?.notes.beanId, "bean1")
        let prepBeforeRetryA = await prep.current()
        XCTAssertEqual(prepBeforeRetryA?.shotId, shot1)
        XCTAssertEqual(prepBeforeRetryA?.associated, true)

        journalFailSwitch.value = false
        let retryA = try await prep.revertSettledShot(shotId: shot1, inventory: inventory, journal: journal, reason: "retry cleanup")
        XCTAssertEqual(retryA, .alreadyReverted)
        let balAfterRetryA = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterRetryA, 60_000)
        let revertEventsA = await inventory.events().filter { $0.eventId == BeanPreparationStore.revertEventId(shotId: shot1) }
        XCTAssertEqual(revertEventsA.count, 1)
        let rawClean1 = await journal.find(id: shot1)
        let clean1 = try XCTUnwrap(rawClean1)
        XCTAssertNil(clean1.notes.beanId)
        XCTAssertNil(clean1.notes.beanName)
        XCTAssertNil(clean1.notes.doseMg)
        XCTAssertEqual(clean1.notes.grind, "1.9")
        XCTAssertEqual(clean1.notes.taste, "peach tea")
        XCTAssertEqual(clean1.notes.rating, 5)
        XCTAssertEqual(clean1.notes.notesUpdatedAtMs, nowMs + 50_000)
        let restoredA = await prep.current()
        XCTAssertNil(restoredA?.shotId)
        XCTAssertEqual(restoredA?.isReadyForBrew, true)

        // Third call is a pure no-op short-circuit
        let journalRevBeforeNoOp = await journal.revision
        let prepRevBeforeNoOp = await prep.revision
        let noOpA = try await prep.revertSettledShot(shotId: shot1, inventory: inventory, journal: journal, reason: "noop")
        XCTAssertEqual(noOpA, .alreadyReverted)
        let journalRevAfterNoOp = await journal.revision
        let prepRevAfterNoOp = await prep.revision
        XCTAssertEqual(journalRevAfterNoOp, journalRevBeforeNoOp)
        XCTAssertEqual(prepRevAfterNoOp, prepRevBeforeNoOp)

        // Manually re-associating a different bean/dose on an already-reverted shot is preserved
        try await journal.edit(
            id: shot1,
            notes: BrewJournalNotes(
                beanId: "bean-other",
                beanName: "Other Bean",
                doseMg: 15_000,
                grind: "1.9",
                taste: "peach tea",
                rating: 5,
                notesUpdatedAtMs: nowMs + 50_000
            )
        )
        let keepOther = try await prep.revertSettledShot(shotId: shot1, inventory: inventory, journal: journal, reason: "noop")
        XCTAssertEqual(keepOther, .alreadyReverted)
        let rawOther1 = await journal.find(id: shot1)
        XCTAssertEqual(rawOther1?.notes.beanId, "bean-other")
        XCTAssertEqual(rawOther1?.notes.doseMg, 15_000)

        // Scenario B: steps (1) & (2) succeed, step (3) prep restore commit fails; retry restores prep without double-refund
        let shot2 = "shot-fail-prep"
        try await journal.observe(
            BrewJournalObservation(
                id: shot2,
                curveId: "factory-v3-002",
                startedAtMs: nowMs + 100_000,
                endedAtMs: nowMs + 128_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: nil,
                weightHundredthsGram: 3_600
            )
        )
        _ = try await prep.claim(shotId: shot2)
        let settle2 = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in
                BeanPreparationShotEvidence(status: .ended, curveId: "factory-v3-002", observedRunning: true, points: goodPoints)
            }
        )
        XCTAssertEqual(settle2.outcome, .settledDeducted)

        prepFailSwitch.value = true
        do {
            _ = try await prep.revertSettledShot(shotId: shot2, inventory: inventory, journal: journal, reason: "fail prep")
            XCTFail("Expected BeanPreparationError.persistenceFailed")
        } catch let error as BeanPreparationError {
            if case .persistenceFailed = error {
                // expected
            } else {
                XCTFail("Unexpected prep error: \(error)")
            }
        }
        let prepBeforeRetryB = await prep.current()
        XCTAssertEqual(prepBeforeRetryB?.shotId, shot2)
        XCTAssertEqual(prepBeforeRetryB?.associated, true)

        prepFailSwitch.value = false
        let retryB = try await prep.revertSettledShot(shotId: shot2, inventory: inventory, journal: journal, reason: "retry prep")
        XCTAssertEqual(retryB, .alreadyReverted)
        let balAfterRetryB = await inventory.batch(id: "b1")?.balanceMg
        XCTAssertEqual(balAfterRetryB, 60_000)
        let revertEventsB = await inventory.events().filter { $0.eventId == BeanPreparationStore.revertEventId(shotId: shot2) }
        XCTAssertEqual(revertEventsB.count, 1)
        let restoredB = await prep.current()
        XCTAssertNil(restoredB?.shotId)
        XCTAssertEqual(restoredB?.isReadyForBrew, true)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false

    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}

private final class LockedStringArray: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private final class LockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _nowMs: Int64

    var nowMs: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return _nowMs }
        set { lock.lock(); defer { lock.unlock() }; _nowMs = newValue }
    }

    init(nowMs: Int64) {
        self._nowMs = nowMs
    }
}
