import Foundation
import Testing
@testable import HoyiData
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("M5f BeverageWeightEstimator, Sidecar & Projection")
struct BeverageWeightEstimatorTests {
    private func makeTempDir(prefix: String = "hoyi-m5f-beverage") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSandbox(base: URL) throws -> StorageSandbox {
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    // MARK: - 1. Upstream BeverageWeightEstimatorTest Parity

    @Test("firstFreshFallbackIsBaselineNotCupMass")
    func firstFreshFallbackIsBaselineNotCupMass() {
        let estimator = BeverageWeightEstimator()
        #expect(estimator.observe(elapsedMs: 1_000, freshRaw: 20_000, scaleEpoch: 1, confirmedNet: nil) == nil)
        #expect(estimator.observe(elapsedMs: 2_000, freshRaw: nil, scaleEpoch: 1, confirmedNet: nil) == nil)
        #expect(
            estimator.observe(elapsedMs: 2_500, freshRaw: 20_000, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )
        #expect(
            estimator.observe(elapsedMs: 3_000, freshRaw: 20_350, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 350, source: .estimated, segmentId: 0)
        )
    }

    @Test("confirmedBaselineHasPriorityAndNeverDependsOnTwoSecondDelay")
    func confirmedBaselineHasPriorityAndNeverDependsOnTwoSecondDelay() {
        let estimator = BeverageWeightEstimator()
        #expect(
            estimator.observe(elapsedMs: 100, freshRaw: 65, scaleEpoch: 1, confirmedNet: 50)
                == BeverageWeightSample(hundredthsGram: 50, source: .confirmed, segmentId: 0)
        )
        // Missing fresh raw observation never outputs a forged reading even if confirmedNet is passed.
        #expect(estimator.observe(elapsedMs: 200, freshRaw: nil, scaleEpoch: 1, confirmedNet: 50) == nil)
        // Losing confirmed proof breaks segment (segmentId 0 -> 1) and returns explicit nil gap.
        #expect(estimator.observe(elapsedMs: 500, freshRaw: 100, scaleEpoch: 1, confirmedNet: nil) == nil)
        // Still before 2s fallback threshold after proof loss -> stays nil.
        #expect(estimator.observe(elapsedMs: 1_900, freshRaw: 150, scaleEpoch: 1, confirmedNet: nil) == nil)
        // After 2s fallback threshold -> resumes on new segmentId == 1 with new baseline.
        #expect(
            estimator.observe(elapsedMs: 2_100, freshRaw: 200, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 1)
        )
        #expect(
            estimator.observe(elapsedMs: 2_600, freshRaw: 420, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 220, source: .estimated, segmentId: 1)
        )
    }

    @Test("estimatedToConfirmedAndConfirmedToEstimatedBreakSegments")
    func estimatedToConfirmedAndConfirmedToEstimatedBreakSegments() {
        let estimator = BeverageWeightEstimator()
        #expect(
            estimator.observe(elapsedMs: 2_000, freshRaw: 15_000, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )
        #expect(
            estimator.observe(elapsedMs: 2_500, freshRaw: 15_400, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 400, source: .estimated, segmentId: 0)
        )
        // Switching from .estimated to .confirmed inserts an explicit gap and increments segmentId.
        #expect(estimator.observe(elapsedMs: 3_000, freshRaw: 500, scaleEpoch: 1, confirmedNet: 500) == nil)
        #expect(
            estimator.observe(elapsedMs: 3_500, freshRaw: 620, scaleEpoch: 1, confirmedNet: 620)
                == BeverageWeightSample(hundredthsGram: 620, source: .confirmed, segmentId: 1)
        )
        // Losing confirmed proof breaks to segmentId == 2 and leaves an explicit gap.
        #expect(estimator.observe(elapsedMs: 4_000, freshRaw: 700, scaleEpoch: 1, confirmedNet: nil) == nil)
        #expect(
            estimator.observe(elapsedMs: 4_500, freshRaw: 750, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 2)
        )
        #expect(
            estimator.observe(elapsedMs: 5_000, freshRaw: 980, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 230, source: .estimated, segmentId: 2)
        )
    }

    @Test("lateTareAndReconnectBreakCoordinatesInsteadOfConnectingCupMass")
    func lateTareAndReconnectBreakCoordinatesInsteadOfConnectingCupMass() {
        let estimator = BeverageWeightEstimator()
        let first = estimator.observe(elapsedMs: 2_000, freshRaw: 20_000, scaleEpoch: 1, confirmedNet: nil)
        #expect(first == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0))
        #expect(
            estimator.observe(elapsedMs: 2_500, freshRaw: 20_500, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 500, source: .estimated, segmentId: 0)
        )
        // Late zero/tare (old baseline 20_000 > 80 and freshRaw 10 in -50...50) breaks to segment 1.
        #expect(estimator.observe(elapsedMs: 3_000, freshRaw: 10, scaleEpoch: 1, confirmedNet: nil) == nil)
        #expect(
            estimator.observe(elapsedMs: 3_500, freshRaw: 110, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 100, source: .estimated, segmentId: 1)
        )
        // Reconnect / epoch change even with nil freshRaw breaks to segment 2 and clears baseline.
        #expect(estimator.observe(elapsedMs: 4_000, freshRaw: nil, scaleEpoch: 2, confirmedNet: nil) == nil)
        #expect(
            estimator.observe(elapsedMs: 4_500, freshRaw: 30_000, scaleEpoch: 2, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 2)
        )
        #expect(
            estimator.observe(elapsedMs: 5_000, freshRaw: 30_200, scaleEpoch: 2, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 200, source: .estimated, segmentId: 2)
        )
    }

    @Test("lateTareBoundaryRequiresOldBaselineStrictlyAbove80AndFreshWithinMinus50To50")
    func lateTareBoundaryRequiresOldBaselineStrictlyAbove80AndFreshWithinMinus50To50() {
        // old == 80 does NOT trigger late-tare break.
        let lowBaseline = BeverageWeightEstimator()
        #expect(
            lowBaseline.observe(elapsedMs: 2_000, freshRaw: 80, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )
        #expect(
            lowBaseline.observe(elapsedMs: 2_500, freshRaw: 10, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )

        // old == 81 and freshRaw == -50 DOES trigger late-tare break.
        let highBaseline = BeverageWeightEstimator()
        #expect(
            highBaseline.observe(elapsedMs: 2_000, freshRaw: 81, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )
        #expect(highBaseline.observe(elapsedMs: 2_500, freshRaw: -50, scaleEpoch: 1, confirmedNet: nil) == nil)
        #expect(
            highBaseline.observe(elapsedMs: 3_000, freshRaw: 50, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 100, source: .estimated, segmentId: 1)
        )
    }

    @Test("missingFreshSampleNeverBecomesZeroNegativeClampsAndResetClearsState")
    func missingFreshSampleNeverBecomesZeroNegativeClampsAndResetClearsState() {
        let estimator = BeverageWeightEstimator()
        #expect(estimator.observe(elapsedMs: 2_000, freshRaw: nil, scaleEpoch: 1, confirmedNet: nil) == nil)
        _ = estimator.observe(elapsedMs: 2_500, freshRaw: 20, scaleEpoch: 1, confirmedNet: nil)
        #expect(
            estimator.observe(elapsedMs: 3_000, freshRaw: -20, scaleEpoch: 1, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )
        #expect(estimator.observe(elapsedMs: 3_500, freshRaw: nil, scaleEpoch: 1, confirmedNet: nil) == nil)

        // Negative confirmedNet clamps to 0.
        let confirmedEstimator = BeverageWeightEstimator()
        #expect(
            confirmedEstimator.observe(elapsedMs: 100, freshRaw: 5, scaleEpoch: 1, confirmedNet: -35)
                == BeverageWeightSample(hundredthsGram: 0, source: .confirmed, segmentId: 0)
        )

        // Reset restores segmentId to 0 and forgets prior epoch/baseline.
        estimator.reset()
        #expect(
            estimator.observe(elapsedMs: 2_000, freshRaw: 5_000, scaleEpoch: 99, confirmedNet: nil)
                == BeverageWeightSample(hundredthsGram: 0, source: .estimated, segmentId: 0)
        )
    }

    // MARK: - 2. ShotHistoryStore Sidecar Round-Trip & ExtractionSamplesProjection

    @Test("estimatorOutputRoundTripsThroughShotSamplesStoreAndProjectsTo12Columns")
    func estimatorOutputRoundTripsThroughShotSamplesStoreAndProjectsTo12Columns() async throws {
        let base = try makeTempDir(prefix: "m5f-beverage-store")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base)
        let store = try ShotHistoryStore(sandbox: sandbox)

        let shotId = try await store.begin(curveId: "factory-v3-001", atMs: 1_765_000_000_000, slot: 7)
        _ = try await store.observeRunning()

        let estimator = BeverageWeightEstimator()
        struct Step {
            let elapsedMs: Int64
            let raw: Int?
            let epoch: Int64
            let confirmed: Int?
        }
        let steps: [Step] = [
            Step(elapsedMs: 200, raw: 120, epoch: 1, confirmed: 120),    // CONFIRMED seg 0
            Step(elapsedMs: 1_000, raw: 650, epoch: 1, confirmed: 650),  // CONFIRMED seg 0
            Step(elapsedMs: 2_000, raw: 900, epoch: 2, confirmed: nil),  // epoch break -> nil gap (seg -> 1)
            Step(elapsedMs: 2_500, raw: 20_000, epoch: 2, confirmed: nil), // ESTIMATED 0 seg 1
            Step(elapsedMs: 3_500, raw: 21_450, epoch: 2, confirmed: nil), // ESTIMATED 1450 seg 1
        ]

        let points: [ShotPoint] = steps.map { step in
            let bev = estimator.observe(
                elapsedMs: step.elapsedMs,
                freshRaw: step.raw,
                scaleEpoch: step.epoch,
                confirmedNet: step.confirmed
            )
            return ShotPoint(
                elapsedMs: step.elapsedMs,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 22,
                waterTenthsMl: Int(step.elapsedMs / 100),
                temperatureHundredthsC: 9_300,
                weightHundredthsGram: step.raw,
                scaleFlowHundredths: step.raw != nil ? 120 : nil,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: bev?.hundredthsGram,
                beverageSource: bev?.source,
                beverageSegmentId: bev?.segmentId,
                brewCompensationTenthsC: 0
            )
        }

        try await store.saveSamples(id: shotId, points: points)
        let loaded = try await store.loadSamples(id: shotId)
        #expect(loaded == points)
        #expect(loaded[0].beverageHundredthsGram == 120)
        #expect(loaded[0].beverageSource == .confirmed)
        #expect(loaded[0].beverageSegmentId == 0)
        #expect(loaded[2].beverageHundredthsGram == nil)
        #expect(loaded[2].beverageSource == nil)
        #expect(loaded[2].beverageSegmentId == nil)
        #expect(loaded[4].beverageHundredthsGram == 1_450)
        #expect(loaded[4].beverageSource == .estimated)
        #expect(loaded[4].beverageSegmentId == 1)

        // Verify beverage sidecar file exists with SHA-256 binding.
        let sidecarURL = sandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(shotId).tsv")
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))

        // Verify ExtractionSamplesProjection exposes exact 12-column rows including beverage metadata.
        let projectedJSON = ExtractionSamplesProjection.page(
            shotId: shotId,
            points: loaded,
            offset: 0,
            limit: 50
        )
        let decoded = try JSONSerialization.jsonObject(with: Data(projectedJSON.utf8)) as? [String: Any]
        #expect(decoded?["status"] as? String == "available")
        let columns = decoded?["columns"] as? [String] ?? []
        #expect(columns.count == 12)
        #expect(columns[9] == "beverageWeightGrams")
        #expect(columns[10] == "beverageWeightSource")
        #expect(columns[11] == "beverageSegmentId")

        let rows = decoded?["rows"] as? [[Any]] ?? []
        #expect(rows.count == 5)
        #expect((rows[0][9] as? NSNumber)?.doubleValue == 1.2)
        #expect(rows[0][10] as? String == "CONFIRMED")
        #expect((rows[0][11] as? NSNumber)?.intValue == 0)
        #expect(rows[2][9] is NSNull)
        #expect(rows[2][10] is NSNull)
        #expect(rows[2][11] is NSNull)
        #expect((rows[4][9] as? NSNumber)?.doubleValue == 14.5)
        #expect(rows[4][10] as? String == "ESTIMATED")
        #expect((rows[4][11] as? NSNumber)?.intValue == 1)
    }

    // MARK: - 3. MockRuntime & PassiveScaleTareController Read-Only Propagation

    @Test("mockRuntimePropagatesScaleEpochAndConfirmedBeverageAcrossTareAndReconnect")
    func mockRuntimePropagatesScaleEpochAndConfirmedBeverageAcrossTareAndReconnect() async throws {
        let runtime = MockDeviceRuntime(clock: { 10_000 })
        let initial = await runtime.sample(now: 10_000)
        #expect(initial.scaleEpoch >= 1)
        #expect(initial.confirmedBeverageHundredthsGram == nil)

        // Manual tare confirms baseline 0 and increments scaleEpoch.
        #expect(await runtime.tare() == nil)
        let afterTare = await runtime.sample(now: 10_100)
        #expect(afterTare.scaleEpoch == initial.scaleEpoch + 1)
        #expect(afterTare.confirmedBeverageHundredthsGram == 0)

        // Starting a Mock extraction simulates confirmed auto-tare -> BeverageWeightEstimator emits .confirmed immediately.
        try await runtime.start(now: 20_000, slot: 1)
        let estimator = BeverageWeightEstimator()
        let snap1 = await runtime.sample(now: 20_500)
        #expect(snap1.confirmedBeverageHundredthsGram != nil)
        let bev1 = estimator.observe(
            elapsedMs: 500,
            freshRaw: snap1.scaleObservation?.hundredthsGram,
            scaleEpoch: snap1.scaleEpoch,
            confirmedNet: snap1.confirmedBeverageHundredthsGram
        )
        #expect(bev1?.source == .confirmed)
        #expect(bev1?.segmentId == 0)

        // Mid-shot disconnect increments scaleEpoch and clears confirmed proof.
        await runtime.setScaleConnected(false)
        let snapDisc = await runtime.sample(now: 21_500)
        #expect(snapDisc.scaleEpoch > snap1.scaleEpoch)
        #expect(snapDisc.confirmedBeverageHundredthsGram == nil)
        #expect(
            estimator.observe(
                elapsedMs: 1_500,
                freshRaw: snapDisc.scaleObservation?.hundredthsGram,
                scaleEpoch: snapDisc.scaleEpoch,
                confirmedNet: snapDisc.confirmedBeverageHundredthsGram
            ) == nil
        )

        // Reconnect without tare keeps confirmedBeverageHundredthsGram == nil -> estimator falls back to .estimated after 2s.
        await runtime.setScaleConnected(true)
        let snapReconn1 = await runtime.sample(now: 22_500)
        #expect(snapReconn1.scaleEpoch > snapDisc.scaleEpoch)
        #expect(snapReconn1.confirmedBeverageHundredthsGram == nil)
        #expect(
            estimator.observe(
                elapsedMs: 2_500,
                freshRaw: snapReconn1.scaleObservation?.hundredthsGram,
                scaleEpoch: snapReconn1.scaleEpoch,
                confirmedNet: snapReconn1.confirmedBeverageHundredthsGram
            ) == nil
        )
        let snapReconn2 = await runtime.sample(now: 23_000)
        let bevEst = estimator.observe(
            elapsedMs: 3_000,
            freshRaw: snapReconn2.scaleObservation?.hundredthsGram,
            scaleEpoch: snapReconn2.scaleEpoch,
            confirmedNet: snapReconn2.confirmedBeverageHundredthsGram
        )
        #expect(bevEst?.source == .estimated)
        #expect((bevEst?.segmentId ?? 0) >= 2)
    }

    @Test("passiveScaleTareControllerExposesReadOnlyConfirmedBeverageOnlyWhenArmedAndFresh")
    func passiveScaleTareControllerExposesReadOnlyConfirmedBeverageOnlyWhenArmedAndFresh() throws {
        let controller = PassiveScaleTareController()
        try controller.begin(
            id: "passive-1",
            startedAtMs: 1_000,
            initialElapsedSeconds: 0,
            scaleReadyAtStart: true,
            initialScaleEpoch: 1
        )
        // Software tare locks baseline immediately on read-only scale.
        _ = controller.evaluate(
            nowMs: 1_200,
            scaleReady: true,
            scaleCanTare: false,
            reading: WeightReading(hundredthsGram: 12_500, receivedAtMs: 1_200),
            scaleEpoch: 1,
            sampleSerial: 1,
            tareBusy: false,
            scaleCanSoftwareTare: true
        )
        #expect(controller.confirmedBaseline != nil)

        let pouringObs = ScaleObservation(
            hundredthsGram: 14_350,
            hundredthsGramPerSecond: 120,
            unitVerified: true,
            raw: ByteFrame([]),
            evidence: .liveReadOnly,
            receivedAtMs: 2_000
        )
        #expect(
            controller.confirmedBeverageHundredthsGram(
                for: pouringObs,
                scaleReady: true,
                nowMs: 2_100
            ) == 1_850
        )
        // Stale (>1500ms) or scale not ready returns nil.
        #expect(
            controller.confirmedBeverageHundredthsGram(
                for: pouringObs,
                scaleReady: true,
                nowMs: 3_600
            ) == nil
        )
        #expect(
            controller.confirmedBeverageHundredthsGram(
                for: pouringObs,
                scaleReady: false,
                nowMs: 2_100
            ) == nil
        )
        // Disconnect disarms passive tare and clears confirmed output.
        controller.onScaleDisconnected()
        #expect(
            controller.confirmedBeverageHundredthsGram(
                for: pouringObs,
                scaleReady: true,
                nowMs: 2_100
            ) == nil
        )
    }
}
