import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("v0.11.0 Barista Presence State Machines & Advanced Curve Copy Policies")
struct V011BaristaPresenceAndCopyTests {
    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3000...0x303F).contains(scalar.value)
        }
    }

    private func makeOutOfBandStability(
        tempHundredthsC: Int,
        targetC: Int
    ) -> BoilerStabilityAssessment {
        let targetH = targetC * 100
        return BoilerStabilityAssessment(
            status: .outOfBand(deltaHundredthsC: tempHundredthsC - targetH),
            currentTemperatureHundredthsC: tempHundredthsC,
            targetTemperatureHundredthsC: targetH,
            deltaHundredthsC: tempHundredthsC - targetH,
            sampleCountInWindow: 1
        )
    }

    private func makeStabilizingAssessment(
        tempHundredthsC: Int,
        targetC: Int,
        stableDurationMs: Int64,
        requiredDurationMs: Int64 = 20_000
    ) -> BoilerStabilityAssessment {
        let targetH = targetC * 100
        return BoilerStabilityAssessment(
            status: .stabilizing(stableDurationMs: stableDurationMs, requiredDurationMs: requiredDurationMs),
            currentTemperatureHundredthsC: tempHundredthsC,
            targetTemperatureHundredthsC: targetH,
            deltaHundredthsC: tempHundredthsC - targetH,
            sampleCountInWindow: 5
        )
    }

    private func makeStableAssessment(
        tempHundredthsC: Int,
        targetC: Int,
        stableDurationMs: Int64 = 20_000
    ) -> BoilerStabilityAssessment {
        let targetH = targetC * 100
        return BoilerStabilityAssessment(
            status: .boilerStable(stableDurationMs: stableDurationMs),
            currentTemperatureHundredthsC: tempHundredthsC,
            targetTemperatureHundredthsC: targetH,
            deltaHundredthsC: tempHundredthsC - targetH,
            sampleCountInWindow: 20
        )
    }

    private func makeGhostTrack(
        flowPoints: [(Int64, Double)] = [],
        waterFlowPoints: [(Int64, Double)] = []
    ) -> GhostShotTrack {
        var series: [LiveChartMetric: [[ChartValue]]] = [:]
        if !flowPoints.isEmpty {
            series[.flow] = [flowPoints.map { ChartValue(elapsedMs: $0.0, value: $0.1) }]
        }
        if !waterFlowPoints.isEmpty {
            series[.waterFlow] = [waterFlowPoints.map { ChartValue(elapsedMs: $0.0, value: $0.1) }]
        }
        let maxMs = max(flowPoints.last?.0 ?? 0, waterFlowPoints.last?.0 ?? 0)
        return GhostShotTrack(
            shotId: "ghost-test-1",
            title: "Reference Shot",
            isPinned: true,
            matchTier: .pinned,
            durationMs: maxMs,
            seriesByMetric: series
        )
    }

    // MARK: - 1. PreheatEtaEstimator: 15s + 0.80C threshold, 3-zone EMA slopes & upward damping

    @Test("PreheatEtaEstimator enforces 15s + 0.80C startup gate, learns 3-zone EMA slopes, and damps upward ETA jumps")
    func preheatEstimatorRespects15sThresholdAndLearnsThreeZoneSlopes() {
        var estimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        let targetC = 93

        // Unavailable when heating is off, asleep, not ready, or during active shot
        let offSnap = estimator.update(
            boilerTempHundredthsC: 3000,
            targetTempC: targetC,
            heatingEnabled: false,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: .unavailable,
            soakMinutes: 0,
            nowMs: 0
        )
        #expect(offSnap.phase == .unavailable)
        #expect(offSnap.railInlineStatusText(language: .chinese) == nil)

        // Start heating from 30.00C at 20.0 C/min (low zone < 55C)
        var t: Int64 = 1_000
        let firstSnap = estimator.update(
            boilerTempHundredthsC: 3000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3000, targetC: targetC),
            soakMinutes: 0,
            nowMs: t
        )
        if case .estimating(let currentC, let tgt) = firstSnap.phase {
            #expect(abs(currentC - 30.0) < 0.01)
            #expect(tgt == 93)
        } else {
            Issue.record("Expected .estimating at t=0, got \(firstSnap.phase)")
        }

        // At +10s with +3.3C rise (< 15s duration): MUST stay .estimating
        t = 11_000
        let tenSecSnap = estimator.update(
            boilerTempHundredthsC: 3333,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3333, targetC: targetC),
            soakMinutes: 0,
            nowMs: t
        )
        if case .estimating = tenSecSnap.phase {
            // Expected
        } else {
            Issue.record("Expected .estimating before 15s, got \(tenSecSnap.phase)")
        }

        // Verify < +0.80C rise at 16s stays .estimating on a separate estimator
        var slowEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        _ = slowEstimator.update(
            boilerTempHundredthsC: 3000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3000, targetC: targetC),
            soakMinutes: 0,
            nowMs: 0
        )
        let smallRiseSnap = slowEstimator.update(
            boilerTempHundredthsC: 3070, // only +0.70C (< +0.80C)
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3070, targetC: targetC),
            soakMinutes: 0,
            nowMs: 16_000
        )
        if case .estimating = smallRiseSnap.phase {
            // Expected
        } else {
            Issue.record("Expected .estimating when rise < +0.80C, got \(smallRiseSnap.phase)")
        }

        // Continue main estimator to +15s (+5.0C, rate = 20.0 C/min) -> transitions to .heating
        t = 16_000
        let heatingSnap = estimator.update(
            boilerTempHundredthsC: 3500,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3500, targetC: targetC),
            soakMinutes: 0,
            nowMs: t
        )
        var baselineEta = 0
        if case .heating(let etaSec, let rate, let currentC, let tgt) = heatingSnap.phase {
            baselineEta = etaSec
            #expect(etaSec > 60)
            #expect(rate > 12.0 && rate < 22.0)
            #expect(abs(currentC - 35.0) < 0.01)
            #expect(tgt == 93)
            let railZh = heatingSnap.railInlineStatusText(language: .chinese) ?? ""
            #expect(railZh.contains("35°"))
            #expect(railZh.contains("m"))
            #expect(!railZh.contains("爬坡"))
        } else {
            Issue.record("Expected .heating at 15s +5.0C, got \(heatingSnap.phase)")
        }

        // Test upward jump damping: sudden flat temperature over 5_000 ms slows live rate sharply,
        // but damped ETA MUST NOT jump upward by more than 15s in 5_000 ms.
        t = 21_000
        let lowZoneLearnedSnap = estimator.update(
            boilerTempHundredthsC: 3667, // 20s since t=1_000: +6.67C in 20s -> ~20.0 C/min low zone EMA
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3667, targetC: targetC),
            soakMinutes: 0,
            nowMs: t
        )
        #expect(lowZoneLearnedSnap.updatedSlopeProfile != nil)
        if let updated = lowZoneLearnedSnap.updatedSlopeProfile {
            // Prior 12.0, observed 20.0, alpha 0.25 -> 14.0 C/min
            #expect(abs(updated.lowZoneRateCPerMin - 14.0) < 0.2)
            #expect(updated.lowSamples == 1)
            #expect(updated.midSamples == 0)
            #expect(updated.highSamples == 0)
        }
        if case .heating(let etaAfter5s, _, _, _) = lowZoneLearnedSnap.phase {
            #expect(etaAfter5s - baselineEta <= 15)
        }

        // Verify explicit upward jump clamping when heating stalls for 5s
        var prevEta = 0
        if case .heating(let e, _, _, _) = lowZoneLearnedSnap.phase { prevEta = e }
        let stalledSnap = estimator.update(
            boilerTempHundredthsC: 3668, // almost flat (+0.01C in 5s)
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 3668, targetC: targetC),
            soakMinutes: 0,
            nowMs: 26_000
        )
        if case .heating(let etaStalled, _, _, _) = stalledSnap.phase {
            #expect(etaStalled - prevEta <= 15)
        } else {
            Issue.record("Expected .heating during stall damping check, got \(stalledSnap.phase)")
        }

        // Mid zone learning (55..<80C): 60.0C -> 68.0C in 20s (24.0 C/min, prior 15.0 -> 17.25)
        var zoneEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        _ = zoneEstimator.update(
            boilerTempHundredthsC: 6000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 6000, targetC: targetC),
            soakMinutes: 0,
            nowMs: 0
        )
        _ = zoneEstimator.update(
            boilerTempHundredthsC: 6400,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 6400, targetC: targetC),
            soakMinutes: 0,
            nowMs: 10_000
        )
        let midSnap = zoneEstimator.update(
            boilerTempHundredthsC: 6800,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 6800, targetC: targetC),
            soakMinutes: 0,
            nowMs: 20_000
        )
        #expect(midSnap.updatedSlopeProfile?.midSamples == 1)
        #expect(abs((midSnap.updatedSlopeProfile?.midZoneRateCPerMin ?? 0) - 17.25) < 0.1)

        // High zone learning (>=80C): 82.0C -> 86.0C in 20s (12.0 C/min, prior 8.0 -> 9.0)
        var highEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        _ = highEstimator.update(
            boilerTempHundredthsC: 8200,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 8200, targetC: targetC),
            soakMinutes: 0,
            nowMs: 0
        )
        _ = highEstimator.update(
            boilerTempHundredthsC: 8400,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 8400, targetC: targetC),
            soakMinutes: 0,
            nowMs: 10_000
        )
        let highSnap = highEstimator.update(
            boilerTempHundredthsC: 8600,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 8600, targetC: targetC),
            soakMinutes: 0,
            nowMs: 20_000
        )
        #expect(highSnap.updatedSlopeProfile?.highSamples == 1)
        #expect(abs((highSnap.updatedSlopeProfile?.highZoneRateCPerMin ?? 0) - 9.0) < 0.1)
    }

    // MARK: - 2. PreheatEtaEstimator: Cooling Branch & Small ±1C Nudge Suppression (Review Focus #3)

    @Test("PreheatEtaEstimator enters cooling when target < current - 0.50C and suppresses ready alert on ±1C nudges")
    func preheatEstimatorHandlesCoolingAndSuppressesAlertOnSmall1CNudge() {
        var estimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)

        // Cooling branch: boiler at 94.20C, target 90C
        let coolSnap = estimator.update(
            boilerTempHundredthsC: 9420,
            targetTempC: 90,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9420, targetC: 90),
            soakMinutes: 0,
            nowMs: 1_000
        )
        #expect(coolSnap.phase == .cooling(currentC: 94.2, targetC: 90))
        #expect(coolSnap.shouldFireReadyAlert == false)
        #expect(coolSnap.primaryStatusText(language: .chinese)?.contains("降温中") == true)
        #expect(coolSnap.primaryStatusText(language: .english)?.contains("Cooling") == true)

        // Warm start at 93.0C with target 93C (never >= 5.0C below target)
        var warmEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        let alreadyReady = warmEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: 93,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: 93),
            soakMinutes: 0,
            nowMs: 1_000
        )
        #expect(alreadyReady.phase == .ready(currentC: 93.0, targetC: 93, completedSoak: false))
        #expect(alreadyReady.shouldFireReadyAlert == false)

        // +1C nudge to 94C (only 1.0C below target, < 5.0C cold-arm threshold)
        _ = warmEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: 94,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9300, targetC: 94),
            soakMinutes: 0,
            nowMs: 2_000
        )
        let afterUpNudge = warmEstimator.update(
            boilerTempHundredthsC: 9400,
            targetTempC: 94,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9400, targetC: 94),
            soakMinutes: 0,
            nowMs: 30_000
        )
        #expect(afterUpNudge.phase == .ready(currentC: 94.0, targetC: 94, completedSoak: false))
        #expect(afterUpNudge.shouldFireReadyAlert == false)
        #expect(afterUpNudge.alertCycleId == 0)

        // -1C nudge to 93C (cooling, then stable) -> MUST NOT fire ready alert
        let afterDownCooling = warmEstimator.update(
            boilerTempHundredthsC: 9400,
            targetTempC: 93,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9400, targetC: 93),
            soakMinutes: 0,
            nowMs: 31_000
        )
        #expect(afterDownCooling.phase == .cooling(currentC: 94.0, targetC: 93))
        let afterDownStable = warmEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: 93,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: 93),
            soakMinutes: 0,
            nowMs: 60_000
        )
        #expect(afterDownStable.shouldFireReadyAlert == false)
        #expect(afterDownStable.alertCycleId == 0)
    }

    // MARK: - 3. PreheatEtaEstimator: Soak Timer Pause (>10s Out of Band) & Clean Skip

    @Test("PreheatEtaEstimator starts soak on boiler stability, pauses when out of ±0.50C > 10s, resumes, and supports skipSoak")
    func preheatEstimatorSoakTimerPausesOnOutOfBandAndSkipsCleanly() {
        var estimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        let targetC = 93

        // Arm cold
        _ = estimator.update(
            boilerTempHundredthsC: 4000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 4000, targetC: targetC),
            soakMinutes: 5,
            nowMs: 0
        )

        // Stabilizing phase
        let stabSnap = estimator.update(
            boilerTempHundredthsC: 9290,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStabilizingAssessment(tempHundredthsC: 9290, targetC: targetC, stableDurationMs: 12_000),
            soakMinutes: 5,
            nowMs: 100_000
        )
        #expect(stabSnap.phase == .stabilizing(remainingSeconds: 8, currentC: 92.9, targetC: 93))
        #expect(stabSnap.shouldFireReadyAlert == false)

        // Boiler becomes stable -> 5 min (300s) soak starts
        let soakStart = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 110_000
        )
        #expect(soakStart.phase == .soaking(remainingSeconds: 300, totalSeconds: 300, currentC: 93.0, targetC: 93))
        #expect(soakStart.shouldFireReadyAlert == false)
        #expect(soakStart.railInlineStatusText(language: .chinese) == "热透 5m")

        // Advance 20s in band -> 280s remaining
        let soakTick = estimator.update(
            boilerTempHundredthsC: 9310,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9310, targetC: targetC),
            soakMinutes: 5,
            nowMs: 130_000
        )
        #expect(soakTick.phase == .soaking(remainingSeconds: 280, totalSeconds: 300, currentC: 93.1, targetC: 93))

        // Out of ±0.50C band at 131_000 (92.00C) for 5s -> still within 10s grace, keeps counting
        _ = estimator.update(
            boilerTempHundredthsC: 9200,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9200, targetC: targetC),
            soakMinutes: 5,
            nowMs: 131_000
        )
        let inGrace = estimator.update(
            boilerTempHundredthsC: 9200,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9200, targetC: targetC),
            soakMinutes: 5,
            nowMs: 136_000
        )
        #expect(inGrace.phase == .soaking(remainingSeconds: 274, totalSeconds: 300, currentC: 92.0, targetC: 93))

        // Stay out of band past 10s (> 141_000) -> pauses at the 10s boundary (269s remaining)
        let pausedAt145 = estimator.update(
            boilerTempHundredthsC: 9200,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9200, targetC: targetC),
            soakMinutes: 5,
            nowMs: 145_000
        )
        let pausedAt160 = estimator.update(
            boilerTempHundredthsC: 9200,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9200, targetC: targetC),
            soakMinutes: 5,
            nowMs: 160_000
        )
        if case .soaking(let rem145, _, _, _) = pausedAt145.phase,
           case .soaking(let rem160, _, _, _) = pausedAt160.phase {
            #expect(rem145 == 269)
            #expect(rem160 == 269) // frozen while paused!
        } else {
            Issue.record("Expected paused .soaking phases, got \(pausedAt145.phase) / \(pausedAt160.phase)")
        }

        // Return in band at 165_000 -> resumes cleanly, 10s later at 175_000 -> 259s remaining
        _ = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 165_000
        )
        let resumed = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 175_000
        )
        #expect(resumed.phase == .soaking(remainingSeconds: 259, totalSeconds: 300, currentC: 93.0, targetC: 93))

        // Manual skipSoak transitions immediately to .ready(completedSoak: false)
        estimator.skipSoak(nowMs: 176_000)
        let afterSkip = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 176_000
        )
        #expect(afterSkip.phase == .ready(currentC: 93.0, targetC: 93, completedSoak: false))
        // Honest copy: never claim grouphead is saturated when soak was skipped/off
        #expect(afterSkip.secondaryStatusText(language: .chinese)?.contains("冲煮头未另计热透") == true)

        // Regression A: Cold drop (>= 5.0°C below target) after long gap during soak MUST clear soak and never report .ready
        var coldDropEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        _ = coldDropEstimator.update(
            boilerTempHundredthsC: 4000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 4000, targetC: targetC),
            soakMinutes: 5,
            nowMs: 0
        )
        let startedSoak = coldDropEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 100_000
        )
        #expect(startedSoak.phase == .soaking(remainingSeconds: 300, totalSeconds: 300, currentC: 93.0, targetC: 93))

        let coldReconnect = coldDropEstimator.update(
            boilerTempHundredthsC: 5000, // cooled to 50.0°C after 400s gap
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 5000, targetC: targetC),
            soakMinutes: 5,
            nowMs: 500_000
        )
        #expect(coldReconnect.phase == .estimating(currentC: 50.0, targetC: 93))
        #expect(coldReconnect.shouldFireReadyAlert == false)
        #expect(coldReconnect.alertCycleId == 0)

        // Regression B: Out-of-band telemetry gap (dtMs > 10s, deficit < 5°C) during soak pauses without crediting gap
        var oobGapEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        _ = oobGapEstimator.update(
            boilerTempHundredthsC: 4000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 4000, targetC: targetC),
            soakMinutes: 5,
            nowMs: 0
        )
        _ = oobGapEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 100_000
        )
        let afterOobGap = oobGapEstimator.update(
            boilerTempHundredthsC: 9100, // 2.0°C below target (< 5°C cold arm, outside ±0.50°C) after 400s gap
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9100, targetC: targetC),
            soakMinutes: 5,
            nowMs: 500_000
        )
        #expect(afterOobGap.phase == .soaking(remainingSeconds: 300, totalSeconds: 300, currentC: 91.0, targetC: 93))
        #expect(afterOobGap.shouldFireReadyAlert == false)

        // Regression C: Out-of-band dip crossing end of soak timer MUST NOT complete soak until temp returns in-band
        var tailOobEstimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        _ = tailOobEstimator.update(
            boilerTempHundredthsC: 4000,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 4000, targetC: targetC),
            soakMinutes: 5,
            nowMs: 0
        )
        _ = tailOobEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 100_000
        )
        // Advance to 298s of 300s in band
        _ = tailOobEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 398_000
        )
        // Slip out of band (92.0°C) for 5s crossing 300s -> MUST remain .soaking and NOT fire ready alert
        let oobAtTail = tailOobEstimator.update(
            boilerTempHundredthsC: 9200,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9200, targetC: targetC),
            soakMinutes: 5,
            nowMs: 403_000
        )
        #expect(oobAtTail.phase == .soaking(remainingSeconds: 1, totalSeconds: 300, currentC: 92.0, targetC: 93))
        #expect(oobAtTail.shouldFireReadyAlert == false)

        // Return in-band (93.0°C) -> completes cleanly and fires ready alert once
        let recoveredReady = tailOobEstimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 405_000
        )
        #expect(recoveredReady.phase == .ready(currentC: 93.0, targetC: 93, completedSoak: true))
        #expect(recoveredReady.shouldFireReadyAlert == true)
        #expect(recoveredReady.alertCycleId == 1)
    }

    // MARK: - 4. PreheatEtaEstimator: Single Ready Alert Per Cold Cycle Only (Review Focus #3)

    @Test("PreheatEtaEstimator fires ready alert at most once per >= 5.0C cold cycle and ignores brief stability blips")
    func preheatEstimatorAlertFiresOncePerColdCycleOnly() {
        var estimator = PreheatEtaEstimator(slopeProfile: .defaultPrior)
        let targetC = 93

        // Cold cycle 1: 87.90C (>= 5.0C below 93C)
        _ = estimator.update(
            boilerTempHundredthsC: 8790,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 8790, targetC: targetC),
            soakMinutes: 0,
            nowMs: 0
        )

        // First arrival at .ready -> fires once with alertCycleId == 1
        let firstReady = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 0,
            nowMs: 60_000
        )
        #expect(firstReady.phase == .ready(currentC: 93.0, targetC: 93, completedSoak: false))
        #expect(firstReady.shouldFireReadyAlert == true)
        #expect(firstReady.alertCycleId == 1)

        // Subsequent ready ticks MUST NOT re-fire
        let secondReady = estimator.update(
            boilerTempHundredthsC: 9305,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9305, targetC: targetC),
            soakMinutes: 0,
            nowMs: 61_000
        )
        #expect(secondReady.shouldFireReadyAlert == false)
        #expect(secondReady.alertCycleId == 1)

        // Brief 2.0C dip (< 5.0C threshold) and re-stabilization MUST NOT re-fire
        _ = estimator.update(
            boilerTempHundredthsC: 9100,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 9100, targetC: targetC),
            soakMinutes: 0,
            nowMs: 65_000
        )
        let afterBriefBlip = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 0,
            nowMs: 90_000
        )
        #expect(afterBriefBlip.shouldFireReadyAlert == false)
        #expect(afterBriefBlip.alertCycleId == 1)

        // True second cold cycle (cooled to 85.0C, >= 5.0C below 93C) with 5-min soak completed -> fires alertCycleId == 2
        _ = estimator.update(
            boilerTempHundredthsC: 8500,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeOutOfBandStability(tempHundredthsC: 8500, targetC: targetC),
            soakMinutes: 5,
            nowMs: 200_000
        )
        let soakStart = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 260_000
        )
        #expect(soakStart.shouldFireReadyAlert == false)
        let soakDone = estimator.update(
            boilerTempHundredthsC: 9300,
            targetTempC: targetC,
            heatingEnabled: true,
            coffeeReady: true,
            isAsleep: false,
            isShotActive: false,
            stability: makeStableAssessment(tempHundredthsC: 9300, targetC: targetC),
            soakMinutes: 5,
            nowMs: 560_000 // +300s full soak
        )
        #expect(soakDone.phase == .ready(currentC: 93.0, targetC: 93, completedSoak: true))
        #expect(soakDone.shouldFireReadyAlert == true)
        #expect(soakDone.alertCycleId == 2)
        #expect(soakDone.secondaryStatusText(language: .chinese)?.contains("热透完成") == true)
    }

    // MARK: - 5. BrewAcousticRadarEngine: keyEvents (First Drop, Stage Switch, 3/2/1g Countdown & Voice Yield)

    @Test("BrewAcousticRadarEngine in keyEvents fires firstDrop, stageSwitch, final 3/2/1g countdown once each, yields to voice, and stays silent in .off")
    func acousticRadarKeyEventsFiresFirstDropSwitchFinal3gAndYieldsToVoice() {
        var engine = BrewAcousticRadarEngine()
        engine.beginShot(
            kind: .advancedHotSwitch,
            targetWeightHundredthsGram: 3_600,
            ghostTrack: nil,
            startedAtMs: 0
        )

        // Sub-threshold weight (20 cg) -> no cue
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 1_000,
            nowMs: 1_000,
            pressureTenthsBar: 20,
            waterFlowTenthsMlPerSec: 25,
            scaleFlowHundredthsGPerSec: 5,
            beverageWeightHundredthsGram: 20,
            scaleConnected: true
        ).isEmpty)

        // Two consecutive >= 30 cg with flow > 10 cg/s -> triggers firstDrop on 2nd frame
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 2_000,
            nowMs: 2_000,
            pressureTenthsBar: 20,
            waterFlowTenthsMlPerSec: 20,
            scaleFlowHundredthsGPerSec: 15,
            beverageWeightHundredthsGram: 35,
            scaleConnected: true
        ).isEmpty)
        let firstDropCues = engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 2_200,
            nowMs: 2_200,
            pressureTenthsBar: 25,
            waterFlowTenthsMlPerSec: 20,
            scaleFlowHundredthsGPerSec: 18,
            beverageWeightHundredthsGram: 42,
            scaleConnected: true
        )
        #expect(firstDropCues == [.firstDrop])

        // Further weight >= 50 cg must NOT repeat firstDrop
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 3_000,
            nowMs: 3_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 18,
            scaleFlowHundredthsGPerSec: 120,
            beverageWeightHundredthsGram: 150,
            scaleConnected: true
        ).isEmpty)

        // Stage switch emits .stageSwitch once per new stage
        #expect(engine.noteStageSwitch(stageIndex: 1, nowMs: 4_000) == [.stageSwitch])
        #expect(engine.noteStageSwitch(stageIndex: 1, nowMs: 4_100).isEmpty)

        // Countdown <= 300 cg (33.0g), <= 200 cg (34.0g), <= 100 cg (35.0g) once each
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 24_000,
            nowMs: 24_000,
            pressureTenthsBar: 60,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 140,
            beverageWeightHundredthsGram: 3_300,
            scaleConnected: true
        ) == [.finalCountdown3g])
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 24_500,
            nowMs: 24_500,
            pressureTenthsBar: 60,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 140,
            beverageWeightHundredthsGram: 3_340,
            scaleConnected: true
        ).isEmpty)
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 25_000,
            nowMs: 25_000,
            pressureTenthsBar: 60,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 140,
            beverageWeightHundredthsGram: 3_400,
            scaleConnected: true
        ) == [.finalCountdown2g])
        #expect(engine.observeSample(
            mode: .keyEvents,
            elapsedMs: 26_000,
            nowMs: 26_000,
            pressureTenthsBar: 60,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 140,
            beverageWeightHundredthsGram: 3_500,
            scaleConnected: true
        ) == [.finalCountdown1g])

        // Finish shot yields to voiceEncouragementEnabled == true
        #expect(engine.finishShot(mode: .keyEvents, completedNaturally: true, voiceEncouragementEnabled: true).isEmpty)

        // New shot: natural completion without voice encouragement emits .shotComplete; .off emits nothing
        var engine2 = BrewAcousticRadarEngine()
        engine2.beginShot(kind: .singleCurve, targetWeightHundredthsGram: 3_600, ghostTrack: nil, startedAtMs: 0)
        #expect(engine2.observeSample(
            mode: .off,
            elapsedMs: 2_000,
            nowMs: 2_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 18,
            scaleFlowHundredthsGPerSec: 100,
            beverageWeightHundredthsGram: 80,
            scaleConnected: true
        ).isEmpty)
        #expect(engine2.finishShot(mode: .off, completedNaturally: true, voiceEncouragementEnabled: false).isEmpty)

        var engine3 = BrewAcousticRadarEngine()
        engine3.beginShot(kind: .passiveLever, targetWeightHundredthsGram: nil, ghostTrack: nil, startedAtMs: 0)
        #expect(engine3.observeSample(
            mode: .keyEvents,
            elapsedMs: 2_000,
            nowMs: 2_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 18,
            scaleFlowHundredthsGPerSec: 100,
            beverageWeightHundredthsGram: 60,
            scaleConnected: true
        ) == [.firstDrop])
        #expect(engine3.finishShot(mode: .keyEvents, completedNaturally: true, voiceEncouragementEnabled: false) == [.shotComplete])
    }

    // MARK: - 6. BrewAcousticRadarEngine: 2.5s Hot-Switch 9->6 Bar Suppression (Review Focus #4)

    @Test("BrewAcousticRadarEngine suppresses channeling for 2500ms after 9->6 bar HotSwitch and alerts on real steady-pressure channeling afterward")
    func acousticRadarSuppressesChannelingFor2500msAfter9To6BarHotSwitch() {
        var engine = BrewAcousticRadarEngine()
        engine.beginShot(kind: .advancedHotSwitch, targetWeightHundredthsGram: 3_600, ghostTrack: nil, startedAtMs: 0)

        // First drop at 3_000 ms
        _ = engine.observeSample(
            mode: .full,
            elapsedMs: 3_000,
            nowMs: 3_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 100,
            beverageWeightHundredthsGram: 100,
            scaleConnected: true
        )

        // Steady 9.0 bar, 1.5 mL/s (R = 6.0) at 9_000 ms (past firstDrop + 3_000 ms)
        #expect(engine.observeSample(
            mode: .full,
            elapsedMs: 9_000,
            nowMs: 9_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 140,
            beverageWeightHundredthsGram: 1_000,
            scaleConnected: true
        ).isEmpty)

        // Hot-switch 9 -> 6 bar at 10_000 ms
        #expect(engine.noteStageSwitch(stageIndex: 1, nowMs: 10_000) == [.stageSwitch])

        // Within 2_500 ms suppression window (10_500..12_400 ms): R plunges 6.0 -> 2.4 (-60% > 40%), MUST NOT fire channeling!
        for stepMs: Int64 in [10_500, 11_000, 11_500, 12_000, 12_400] {
            let cues = engine.observeSample(
                mode: .full,
                elapsedMs: stepMs,
                nowMs: stepMs,
                pressureTenthsBar: 60,
                waterFlowTenthsMlPerSec: 25,
                scaleFlowHundredthsGPerSec: 220,
                beverageWeightHundredthsGram: 1_600,
                scaleConnected: true
            )
            #expect(!cues.contains(.channelingWarning), "False channeling alarm during 2.5s hot-switch suppression at \(stepMs)ms")
        }

        // After 2_500 ms suppression expires (>= 12_500 ms): establish fresh steady 6.0 bar baseline (6.0 / 1.5 = R 4.0)
        #expect(engine.observeSample(
            mode: .full,
            elapsedMs: 12_500,
            nowMs: 12_500,
            pressureTenthsBar: 60,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: 140,
            beverageWeightHundredthsGram: 1_900,
            scaleConnected: true
        ).isEmpty)

        // Real steady-pressure channeling at 13_500 ms: 6.0 bar, flow surges 1.5 -> 3.0 mL/s (R 4.0 -> 2.0, -50% > 40%)
        let realChannelingCues = engine.observeSample(
            mode: .full,
            elapsedMs: 13_500,
            nowMs: 13_500,
            pressureTenthsBar: 60,
            waterFlowTenthsMlPerSec: 30,
            scaleFlowHundredthsGPerSec: 280,
            beverageWeightHundredthsGram: 2_100,
            scaleConnected: true
        )
        #expect(realChannelingCues == [.channelingWarning])

        // Also verify manual notePressureTargetReduced suppresses for 2_500 ms
        engine.notePressureTargetReduced(nowMs: 20_000)
        let suppressedAfterManualDrop = engine.observeSample(
            mode: .full,
            elapsedMs: 21_000,
            nowMs: 21_000,
            pressureTenthsBar: 40,
            waterFlowTenthsMlPerSec: 40,
            scaleFlowHundredthsGPerSec: 350,
            beverageWeightHundredthsGram: 2_600,
            scaleConnected: true
        )
        #expect(!suppressedAfterManualDrop.contains(.channelingWarning))
    }

    // MARK: - 7. BrewAcousticRadarEngine: Independent Linear Resistance Drop Without Ghost + Ghost Flow Deviation (Review Focus #4)

    @Test("BrewAcousticRadarEngine detects steady-pressure linear R = P / Q_in drop without Ghost/scale and detects Ghost deviation")
    func acousticRadarDetectsSteadyPressureLinearResistanceDropWithoutGhost() {
        // Part A: No scale, no Ghost track — purely 0x80 P and Q_in past 8_000 ms
        var engine = BrewAcousticRadarEngine()
        engine.beginShot(kind: .singleCurve, targetWeightHundredthsGram: nil, ghostTrack: nil, startedAtMs: 0)

        // Below 8_000 ms without first drop -> gated out
        _ = engine.observeSample(
            mode: .full,
            elapsedMs: 5_000,
            nowMs: 5_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        )
        #expect(engine.observeSample(
            mode: .full,
            elapsedMs: 6_000,
            nowMs: 6_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 40,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        ).isEmpty)

        // Past 8_000 ms: baseline R = 9.0 / 1.5 = 6.0 at 8_500 ms
        #expect(engine.observeSample(
            mode: .full,
            elapsedMs: 8_500,
            nowMs: 8_500,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 15,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        ).isEmpty)

        // Below pressure/flow gate (1.0 bar < 1.5 bar) -> ignored
        #expect(engine.observeSample(
            mode: .full,
            elapsedMs: 9_000,
            nowMs: 9_000,
            pressureTenthsBar: 10,
            waterFlowTenthsMlPerSec: 40,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        ).isEmpty)

        // Real drop within 1_500 ms: 9.0 bar / 3.0 mL/s -> R = 3.0 (50% drop from 6.0 > 40%) -> FIRES!
        let cues = engine.observeSample(
            mode: .full,
            elapsedMs: 9_500,
            nowMs: 9_500,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 30,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        )
        #expect(cues == [.channelingWarning])

        // Part B: Ghost deviation (>35% sustained >= 1_500 ms past firstDrop + 3_000 ms) using scaleFlow when scale connected + Ghost .flow
        let ghost = makeGhostTrack(
            flowPoints: [(4_000, 1.5), (15_000, 1.5)],
            waterFlowPoints: [(4_000, 2.0), (15_000, 2.0)]
        )
        var ghostEngine = BrewAcousticRadarEngine()
        ghostEngine.beginShot(kind: .singleCurve, targetWeightHundredthsGram: 3_600, ghostTrack: ghost, startedAtMs: 0)
        // First drop at 3_000 ms
        #expect(ghostEngine.observeSample(
            mode: .full,
            elapsedMs: 3_000,
            nowMs: 3_000,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 20,
            scaleFlowHundredthsGPerSec: 150,
            beverageWeightHundredthsGram: 80,
            scaleConnected: true
        ) == [.firstDrop])

        // Steady resistance (no channeling), but scaleFlow is 2.4 g/s vs Ghost 1.5 g/s (+60% > 35%) starting at 6_500 ms (past firstDrop+3s)
        #expect(ghostEngine.observeSample(
            mode: .full,
            elapsedMs: 6_500,
            nowMs: 6_500,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 20,
            scaleFlowHundredthsGPerSec: 240,
            beverageWeightHundredthsGram: 800,
            scaleConnected: true
        ).isEmpty)
        #expect(ghostEngine.observeSample(
            mode: .full,
            elapsedMs: 7_500, // only 1_000 ms sustained (< 1_500 ms)
            nowMs: 7_500,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 20,
            scaleFlowHundredthsGPerSec: 240,
            beverageWeightHundredthsGram: 1_040,
            scaleConnected: true
        ).isEmpty)
        let ghostAlert = ghostEngine.observeSample(
            mode: .full,
            elapsedMs: 8_100, // 1_600 ms sustained >= 1_500 ms
            nowMs: 8_100,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 20,
            scaleFlowHundredthsGPerSec: 240,
            beverageWeightHundredthsGram: 1_180,
            scaleConnected: true
        )
        #expect(ghostAlert == [.channelingWarning])

        // Part C: Ghost fallback to 0x80 waterFlow when scale is disconnected (past 8_000 ms, steady resistance)
        var noScaleGhostEngine = BrewAcousticRadarEngine()
        noScaleGhostEngine.beginShot(kind: .singleCurve, targetWeightHundredthsGram: nil, ghostTrack: ghost, startedAtMs: 0)
        // Constant 9.0 bar / 3.0 mL/s (R = 3.0 steady, so resistance drop == 0%), vs Ghost waterFlow 2.0 mL/s (+50% > 35%)
        #expect(noScaleGhostEngine.observeSample(
            mode: .full,
            elapsedMs: 8_500,
            nowMs: 8_500,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 30,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        ).isEmpty)
        let waterFlowGhostAlert = noScaleGhostEngine.observeSample(
            mode: .full,
            elapsedMs: 10_100, // 1_600 ms sustained >= 1_500 ms
            nowMs: 10_100,
            pressureTenthsBar: 90,
            waterFlowTenthsMlPerSec: 30,
            scaleFlowHundredthsGPerSec: nil,
            beverageWeightHundredthsGram: nil,
            scaleConnected: false
        )
        #expect(waterFlowGhostAlert == [.channelingWarning])
    }

    // MARK: - 8. BrewAcousticRadarEngine: PourOver Skip, 5s Cooldown & Max 2 Warnings

    @Test("BrewAcousticRadarEngine always skips pourOverSequence and enforces 5000ms cooldown with max 2 warnings per shot")
    func acousticRadarSkipsPourOverSequenceAndEnforces5sCooldownMax2Warnings() {
        // Pour-over sequence MUST ALWAYS return []
        var pourOver = BrewAcousticRadarEngine()
        pourOver.beginShot(kind: .pourOverSequence, targetWeightHundredthsGram: 25_000, ghostTrack: nil, startedAtMs: 0)
        #expect(pourOver.observeSample(
            mode: .full,
            elapsedMs: 2_000,
            nowMs: 2_000,
            pressureTenthsBar: 30,
            waterFlowTenthsMlPerSec: 50,
            scaleFlowHundredthsGPerSec: 200,
            beverageWeightHundredthsGram: 100,
            scaleConnected: true
        ).isEmpty)
        #expect(pourOver.noteStageSwitch(stageIndex: 1, nowMs: 10_000).isEmpty)
        #expect(pourOver.observeSample(
            mode: .full,
            elapsedMs: 40_000,
            nowMs: 40_000,
            pressureTenthsBar: 30,
            waterFlowTenthsMlPerSec: 50,
            scaleFlowHundredthsGPerSec: 200,
            beverageWeightHundredthsGram: 24_800,
            scaleConnected: true
        ).isEmpty)
        #expect(pourOver.finishShot(mode: .full, completedNaturally: true, voiceEncouragementEnabled: false).isEmpty)

        // Cooldown 5_000 ms + Max 2 warnings per shot
        var engine = BrewAcousticRadarEngine()
        engine.beginShot(kind: .singleCurve, targetWeightHundredthsGram: nil, ghostTrack: nil, startedAtMs: 0)

        // Warning 1 at 9_000 ms
        _ = engine.observeSample(mode: .full, elapsedMs: 8_500, nowMs: 8_500, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 15, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false)
        #expect(engine.observeSample(mode: .full, elapsedMs: 9_000, nowMs: 9_000, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 35, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false) == [.channelingWarning])

        // Another huge drop at 12_000 ms (only 3_000 ms since warning 1 < 5_000 ms cooldown) -> suppressed!
        _ = engine.observeSample(mode: .full, elapsedMs: 11_000, nowMs: 11_000, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 15, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false)
        #expect(engine.observeSample(mode: .full, elapsedMs: 12_000, nowMs: 12_000, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 40, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false).isEmpty)

        // Warning 2 at 14_500 ms (5_500 ms >= 5_000 ms cooldown) -> FIRES!
        _ = engine.observeSample(mode: .full, elapsedMs: 13_800, nowMs: 13_800, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 15, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false)
        #expect(engine.observeSample(mode: .full, elapsedMs: 14_500, nowMs: 14_500, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 35, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false) == [.channelingWarning])

        // Attempt 3 at 22_000 ms (7_500 ms after warning 2) -> blocked by max 2 warnings per shot!
        _ = engine.observeSample(mode: .full, elapsedMs: 21_000, nowMs: 21_000, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 15, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false)
        #expect(engine.observeSample(mode: .full, elapsedMs: 22_000, nowMs: 22_000, pressureTenthsBar: 90, waterFlowTenthsMlPerSec: 40, scaleFlowHundredthsGPerSec: nil, beverageWeightHundredthsGram: nil, scaleConnected: false).isEmpty)
    }

    // MARK: - 9. CupWakeDetector: Ignores Spikes, <10g Vibrations, Slow Drift & Cup Removal (Review Focus #5)

    @Test("CupWakeDetector rejects single-frame spikes, <10g vibrations, slow drift <0.3g/s, and cup removal drops")
    func cupWakeIgnoresVibrationSpikesSlowDriftAndCupRemoval() {
        var detector = CupWakeDetector()
        // Disarmed ignores everything
        #expect(detector.observeScaleSample(weightHundredthsGram: 15_000, atMs: 5_000) == .none)

        detector.arm(atMs: 0)
        // Inside 2_000 ms settle window: even stable +150g does not trigger
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 500) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 1_900) == .none)
        // At 2_000 ms with 2 consecutive samples within 50 cg -> locks baseline W0 = 0
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 2_000) == .none)
        #expect(detector.lockedBaselineHundredthsGram == 0)

        // Single-frame +15g bump followed by return to 0g -> ignored
        #expect(detector.observeScaleSample(weightHundredthsGram: 1_500, atMs: 2_500) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 2_600) == .none)

        // < 10g grinder vibrations (+6g sustained buzz, +9.5g, -3g) -> ignored AND must not hijack baseline W0
        #expect(detector.observeScaleSample(weightHundredthsGram: 600, atMs: 3_000) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 602, atMs: 3_100) == .none)
        #expect(detector.lockedBaselineHundredthsGram == 0)
        #expect(detector.observeScaleSample(weightHundredthsGram: 950, atMs: 3_400) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: -300, atMs: 3_800) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 4_000) == .none)

        // Slow drift (< 30 cg/s = 0.30 g/s): +20 cg every 1_000 ms for 60s -> +12.0g total MUST NOT wake!
        var t: Int64 = 5_000
        for step in 1...60 {
            let w = step * 20
            #expect(detector.observeScaleSample(weightHundredthsGram: w, atMs: t) == .none)
            t += 1_000
        }

        // Negative drop (cup removal -180g) MUST NOT wake
        #expect(detector.observeScaleSample(weightHundredthsGram: -16_800, atMs: t + 100) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: -16_800, atMs: t + 500) == .none)
    }

    // MARK: - 10. CupWakeDetector: Settled >= +10g Placement & Re-Lock After Removal (Review Focus #5)

    @Test("CupWakeDetector wakes on settled >= +10.0g placement spanning >= 300ms and re-locks lower baseline after removal")
    func cupWakeTriggersOnSettled10gPlacementAndRelocksAfterRemoval() {
        var detector = CupWakeDetector()
        detector.arm(atMs: 0)

        // Warm cup (180g) already on the scale during settle window -> locks W0 = 18_000 cg
        #expect(detector.observeScaleSample(weightHundredthsGram: 18_000, atMs: 2_000) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 18_020, atMs: 2_100) == .none)
        #expect(detector.lockedBaselineHundredthsGram != nil)

        // Remove the 180g cup -> drops to 0g (no wake on removal)
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 3_000) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 10, atMs: 3_200) == .none)

        // Re-settle at 0g after 2_000 ms (at 5_000 & 5_100 ms) -> re-locks lower baseline ~0g
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 5_000) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 0, atMs: 5_100) == .none)
        #expect(detector.lockedBaselineHundredthsGram == 0)

        // Bouncing frame (> 5.0g inter-frame jump) should not wake prematurely
        #expect(detector.observeScaleSample(weightHundredthsGram: 12_000, atMs: 6_000) == .none)
        #expect(detector.observeScaleSample(weightHundredthsGram: 18_000, atMs: 6_200) == .none) // jump +60g > 5g -> restarts settled timer
        #expect(detector.observeScaleSample(weightHundredthsGram: 18_010, atMs: 6_400) == .none) // only 200ms since 6_200 (< 300ms)

        // Settled frame spanning >= 300ms since 6_200 with delta <= 5.0g -> triggers .cupPlaced!
        let wakeEvent = detector.observeScaleSample(weightHundredthsGram: 18_020, atMs: 6_550)
        if case .cupPlaced(let deltaGrams) = wakeEvent {
            #expect(abs(deltaGrams - 180.2) < 0.5)
        } else {
            Issue.record("Expected .cupPlaced after cup removal re-lock and replacement, got \(wakeEvent)")
        }

        // Subsequent frames at same cup weight must not double-fire
        #expect(detector.observeScaleSample(weightHundredthsGram: 18_020, atMs: 7_000) == .none)

        // Disarm clears state cleanly
        detector.disarm()
        #expect(detector.isArmed == false)
        #expect(detector.lockedBaselineHundredthsGram == nil)
    }

    // MARK: - 11. BarStandbyDimPolicy & BarStandbyBrightnessState (Review Focus #1)

    @Test("BarStandbyDimPolicy enforces Option 2A two-tier wake, pixel-shift bounds, and capture-once brightness restore without brightening <= 0.12 screens")
    func barStandbyDimPolicyEnforcesTwoTier2AWakeAndOriginalLowBrightness() {
        // Option 2A two-tier wake matrix
        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .dimmed, trigger: .screenTap, cupWakeDestination: .home) == .brightenToStandby)
        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .dimmed, trigger: .machineAwoke, cupWakeDestination: .extraction) == .brightenToStandby)
        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .bright, trigger: .screenTap, cupWakeDestination: .home) == .none)
        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .bright, trigger: .machineAwoke, cupWakeDestination: .home) == .none)

        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .dimmed, trigger: .cupPlaced, cupWakeDestination: .home) == .exitStandby(destination: .home))
        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .bright, trigger: .cupPlaced, cupWakeDestination: .extraction) == .exitStandby(destination: .extraction))

        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .dimmed, trigger: .safetyMustDismiss, cupWakeDestination: .home) == .forceDismissSafety)
        #expect(BarStandbyDimPolicy.wakeAction(currentMode: .bright, trigger: .safetyMustDismiss, cupWakeDestination: .extraction) == .forceDismissSafety)

        // Auto-dim timing & safety gating
        #expect(BarStandbyDimPolicy.shouldEnterDim(isStandbyVisible: true, dimAfterMinutes: 5, idleDurationSeconds: 299, mustDismiss: false) == false)
        #expect(BarStandbyDimPolicy.shouldEnterDim(isStandbyVisible: true, dimAfterMinutes: 5, idleDurationSeconds: 300, mustDismiss: false) == true)
        #expect(BarStandbyDimPolicy.shouldEnterDim(isStandbyVisible: true, dimAfterMinutes: 0, idleDurationSeconds: 999, mustDismiss: false) == false)
        #expect(BarStandbyDimPolicy.shouldEnterDim(isStandbyVisible: true, dimAfterMinutes: 5, idleDurationSeconds: 600, mustDismiss: true) == false)
        #expect(BarStandbyDimPolicy.shouldEnterDim(isStandbyVisible: false, dimAfterMinutes: 5, idleDurationSeconds: 600, mustDismiss: false) == false)

        // Pixel shift Lissajous offsets stay within ±4pt
        #expect(BarStandbyDimPolicy.pixelShiftIntervalSeconds == 60)
        #expect(!BarStandbyDimPolicy.pixelShiftOffsetsPt.isEmpty)
        for (dx, dy) in BarStandbyDimPolicy.pixelShiftOffsetsPt {
            #expect((-4.0...4.0).contains(dx))
            #expect((-4.0...4.0).contains(dy))
        }

        // Brightness state: capture-once & idempotent restore (Review Focus #1)
        var brightness = BarStandbyBrightnessState()
        #expect(brightness.savedBrightness == nil)
        #expect(brightness.beginDim(currentBrightness: 0.65) == 0.12)
        #expect(brightness.savedBrightness == 0.65)
        // Repeated beginDim after already dimmed MUST NOT clobber savedBrightness with 0.12
        #expect(brightness.beginDim(currentBrightness: 0.12) == nil)
        #expect(brightness.savedBrightness == 0.65)
        // Unconditional restore returns original 0.65 and is idempotent on repeat calls (e.g. tap + background + onDisappear)
        #expect(brightness.restore() == 0.65)
        #expect(brightness.savedBrightness == nil)
        #expect(brightness.restore() == nil)

        // Screen already <= 0.12 MUST NEVER be brightened
        var alreadyLow = BarStandbyBrightnessState()
        #expect(alreadyLow.beginDim(currentBrightness: 0.08) == nil)
        #expect(alreadyLow.savedBrightness == nil)
        #expect(alreadyLow.restore() == nil)
        #expect(alreadyLow.beginDim(currentBrightness: 0.12) == nil)
        #expect(alreadyLow.savedBrightness == nil)
    }

    // MARK: - 12. AdvancedCurveEditorCopyPolicy & HoyiV011Strings (Review Focus #2)

    @Test("AdvancedCurveEditorCopyPolicy matches upstream zh/en copy, auto-expands non-zero final compensation, and passes clean-copy audit")
    func advancedCurveCopyPolicyMatchesUpstreamPhrasingAndAutoExpandsNonZeroComp() {
        // Mode capsule & top pills
        #expect(AdvancedCurveEditorCopyPolicy.modeTraditional(language: .chinese) == "传统")
        #expect(AdvancedCurveEditorCopyPolicy.modeAdvanced(language: .chinese) == "高级")
        #expect(AdvancedCurveEditorCopyPolicy.modeTraditional(language: .english) == "Classic")
        #expect(AdvancedCurveEditorCopyPolicy.modeAdvanced(language: .english) == "Advanced")
        #expect(AdvancedCurveEditorCopyPolicy.applyTemplateMenuLabel(language: .chinese) == "套用模板 ▾")
        #expect(AdvancedCurveEditorCopyPolicy.appOnlyBadgeWithInfo(language: .chinese) == "仅 App ⓘ")

        // 4 exact stage action meta explanations
        #expect(AdvancedCurveEditorCopyPolicy.stageActionMetaExplanation(.pressureConstant, language: .chinese) == "压力闭环恒定")
        #expect(AdvancedCurveEditorCopyPolicy.stageActionMetaExplanation(.pressureFollow, language: .chinese) == "平滑线性过渡")
        #expect(AdvancedCurveEditorCopyPolicy.stageActionMetaExplanation(.flow, language: .chinese) == "泵流速闭环恒定")
        #expect(AdvancedCurveEditorCopyPolicy.stageActionMetaExplanation(.bloom, language: .chinese) == "停泵静置排气")

        // Target & cut/end stratified labels
        #expect(AdvancedCurveEditorCopyPolicy.stageHeader(index: 0, total: 4, language: .chinese) == "第 1 / 4 段")
        #expect(AdvancedCurveEditorCopyPolicy.targetValueLabel(for: .pressureConstant, language: .chinese) == "目标压力")
        #expect(AdvancedCurveEditorCopyPolicy.targetValueLabel(for: .flow, language: .chinese) == "目标流速")
        #expect(AdvancedCurveEditorCopyPolicy.exitConditionHeader(isFinalStage: false, language: .chinese) == "满足以下条件切入下一段")
        #expect(AdvancedCurveEditorCopyPolicy.exitConditionHeader(isFinalStage: true, language: .chinese) == "满足以下条件结束萃取")
        #expect(AdvancedCurveEditorCopyPolicy.exitValueStepperLabel(action: .pressureConstant, exitType: .weight, isFinalStage: true, language: .chinese) == "停机目标")
        #expect(AdvancedCurveEditorCopyPolicy.exitValueStepperLabel(action: .pressureConstant, exitType: .weight, isFinalStage: false, language: .chinese) == "累计出液重")
        #expect(AdvancedCurveEditorCopyPolicy.exitValueStepperLabel(action: .bloom, exitType: .time, isFinalStage: false, language: .chinese) == "闷蒸静置时长")
        #expect(AdvancedCurveEditorCopyPolicy.exitValueStepperLabel(action: .pressureConstant, exitType: .time, isFinalStage: false, language: .chinese) == "持续时长")
        #expect(AdvancedCurveEditorCopyPolicy.exitValueStepperLabel(action: .flow, exitType: .water, isFinalStage: false, language: .chinese) == "本段注水")

        // Context hints (3 branches)
        let firstDropStage = AdvancedCurveProfile.Stage(action: .pressureConstant, targetTenths: 20, exitType: .weight, exitValue: 150)
        let midWeightStage = AdvancedCurveProfile.Stage(action: .pressureConstant, targetTenths: 90, exitType: .weight, exitValue: 2500)
        let finalWeightStage = AdvancedCurveProfile.Stage(action: .flow, targetTenths: 16, exitType: .weight, exitValue: 3600)

        #expect(AdvancedCurveEditorCopyPolicy.exitContextHint(stage: firstDropStage, isFinalStage: false, previousWeightExitHundredthsGram: 0, language: .chinese) == "≤ 2.0g 作为首滴/见液触发，润湿后自动转入主萃取")
        #expect(AdvancedCurveEditorCopyPolicy.exitContextHint(stage: midWeightStage, isFinalStage: false, previousWeightExitHundredthsGram: 150, language: .chinese) == "累计出液重自动大于前段（最低 2g）")
        #expect(AdvancedCurveEditorCopyPolicy.exitContextHint(stage: finalWeightStage, isFinalStage: true, previousWeightExitHundredthsGram: 2500, language: .chinese) == "末段出液重即本杯自动停机目标，避免双重冲突")

        // Review Focus #2: Auto-expand non-zero final compensation & surface compensation in collapsed summary
        #expect(AdvancedCurveEditorCopyPolicy.shouldAutoExpandSafetySection(stage: finalWeightStage, isFinalStage: true, compensationHundredthsGram: 0) == false)
        #expect(AdvancedCurveEditorCopyPolicy.shouldAutoExpandSafetySection(stage: finalWeightStage, isFinalStage: true, compensationHundredthsGram: 200) == true)
        #expect(AdvancedCurveEditorCopyPolicy.shouldAutoExpandSafetySection(stage: finalWeightStage, isFinalStage: true, compensationHundredthsGram: -150) == true)
        #expect(AdvancedCurveEditorCopyPolicy.shouldAutoExpandSafetySection(stage: midWeightStage, isFinalStage: false, compensationHundredthsGram: 200) == false)

        let autoSummary = AdvancedCurveEditorCopyPolicy.safetyFallbackSummaryLine(
            effectiveTimeoutSeconds: 59,
            effectiveWaterMl: 93,
            hasManualOverride: false,
            isFinalStage: true,
            exitType: .weight,
            compensationHundredthsGram: 0,
            language: .chinese
        )
        #expect(autoSummary == "安全兜底：超时 59s / 上限 93mL（自动兜底） · 微调 ▾")

        let compSummary = AdvancedCurveEditorCopyPolicy.safetyFallbackSummaryLine(
            effectiveTimeoutSeconds: 59,
            effectiveWaterMl: 93,
            hasManualOverride: false,
            isFinalStage: true,
            exitType: .weight,
            compensationHundredthsGram: 200,
            language: .chinese
        )
        #expect(compSummary.contains("+2g"))
        #expect(compSummary.contains("已微调"))

        // Clean-copy audit across HoyiV011Strings
        let forbiddenExact = ["OBSERVE", "TARGET", "待验证", "预热爬坡", "安全护栏", "停止累计液重", "TODO", "TBD", "小票", "打印机", "硕方"]
        let forbiddenCaseInsensitive = ["TDEM", "printer", "receipt"]
        let catalog = HoyiLocalizationCatalog(entries: [:])
        #expect(!HoyiV011Strings.builtInEntries.isEmpty)
        for (key, pair) in HoyiV011Strings.builtInEntries {
            let zh = pair[AppLanguage.chinese.rawValue] ?? ""
            let en = pair[AppLanguage.english.rawValue] ?? ""
            #expect(!zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh for \(key)")
            #expect(!en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en for \(key)")
            #expect(!containsCJK(en), "Unexpected CJK in en for \(key): \(en)")
            for token in forbiddenExact {
                #expect(!zh.contains(token), "Forbidden '\(token)' in zh for \(key)")
                #expect(!en.contains(token), "Forbidden '\(token)' in en for \(key)")
            }
            for token in forbiddenCaseInsensitive {
                #expect(!zh.localizedCaseInsensitiveContains(token), "Forbidden '\(token)' in zh for \(key)")
                #expect(!en.localizedCaseInsensitiveContains(token), "Forbidden '\(token)' in en for \(key)")
            }
            #expect(catalog.string(forKey: key, language: .chinese) == zh)
            #expect(catalog.string(forKey: key, language: .english) == en)
        }
    }
}
