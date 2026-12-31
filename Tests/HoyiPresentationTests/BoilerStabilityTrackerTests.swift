import Foundation
import HoyiProtocol
import Testing
@testable import HoyiPresentation

@Suite("M7 Eco-Care: 20s Boiler Stability Tracker, Scale Low-Battery & Quick Grind Adjuster")
struct BoilerStabilityTrackerTests {

    @Test("Continuous 20s sliding window reaches boilerStable strictly at >=20_000ms within ±0.50°C")
    func slidingWindowExact20sBoundary() {
        var tracker = BoilerStabilityTracker()
        let targetC = 93

        // Feed 1 Hz samples at 93.00°C ± 0.50°C from t=0 to t=19_000ms -> still stabilizing
        for sec in 0...19 {
            let offset = (sec % 2 == 0) ? 50 : -50 // exact ±0.50°C boundary
            tracker.recordSample(BoilerStabilitySample(
                timestampMs: Int64(sec) * 1_000,
                temperatureHundredthsC: targetC * 100 + offset
            ))
        }
        let at19s = tracker.assessment(targetTemperatureC: targetC, nowMs: 19_000, heatingEnabled: true)
        #expect(!at19s.isBoilerStable)
        #expect(at19s.status == .stabilizing(stableDurationMs: 19_000, requiredDurationMs: 20_000))
        #expect(at19s.remainingStableSeconds == 1)

        // At t=19_999ms -> still stabilizing (1ms short of 20s)
        tracker.recordSample(BoilerStabilitySample(timestampMs: 19_999, temperatureHundredthsC: 9_300))
        let at19999 = tracker.assessment(targetTemperatureC: targetC, nowMs: 19_999, heatingEnabled: true)
        #expect(!at19999.isBoilerStable)

        // At t=20_000ms -> boilerStable!
        tracker.recordSample(BoilerStabilitySample(timestampMs: 20_000, temperatureHundredthsC: 9_300))
        let at20s = tracker.assessment(targetTemperatureC: targetC, nowMs: 20_000, heatingEnabled: true)
        #expect(at20s.isBoilerStable)
        #expect(at20s.status == .boilerStable(stableDurationMs: 20_000))
    }

    @Test("Single ±0.51°C excursion breaks streak and requires a fresh continuous 20s window")
    func outOfBandExcursionResetsStreak() {
        var tracker = BoilerStabilityTracker()
        for sec in 0...15 {
            tracker.recordSample(BoilerStabilitySample(timestampMs: Int64(sec) * 1_000, temperatureHundredthsC: 9_300))
        }
        // Spike to 93.51°C (+0.51°C -> out of ±0.50°C band)
        tracker.recordSample(BoilerStabilitySample(timestampMs: 16_000, temperatureHundredthsC: 9_351))
        let spike = tracker.assessment(targetTemperatureC: 93, nowMs: 16_000, heatingEnabled: true)
        #expect(!spike.isBoilerStable)
        #expect(spike.status == .outOfBand(deltaHundredthsC: 51))

        // Recover at t=17_000 through t=36_000 (19s after recovery -> still stabilizing!)
        for sec in 17...36 {
            tracker.recordSample(BoilerStabilitySample(timestampMs: Int64(sec) * 1_000, temperatureHundredthsC: 9_300))
        }
        let at19sAfterRecovery = tracker.assessment(targetTemperatureC: 93, nowMs: 36_000, heatingEnabled: true)
        #expect(!at19sAfterRecovery.isBoilerStable)
        #expect(at19sAfterRecovery.status == .stabilizing(stableDurationMs: 19_000, requiredDurationMs: 20_000))

        // At t=37_000 (20s after recovery) -> boilerStable!
        tracker.recordSample(BoilerStabilitySample(timestampMs: 37_000, temperatureHundredthsC: 9_300))
        let at20sAfterRecovery = tracker.assessment(targetTemperatureC: 93, nowMs: 37_000, heatingEnabled: true)
        #expect(at20sAfterRecovery.isBoilerStable)
    }

    @Test("Telemetry gaps >3s, stale clocks, or heating OFF never falsely report boilerStable")
    func gapsStalenessAndHeatingOffGuards() {
        // Two sparse points 20s apart MUST NOT claim continuous 20s stability
        let sparse = [
            BoilerStabilitySample(timestampMs: 0, temperatureHundredthsC: 9_300),
            BoilerStabilitySample(timestampMs: 20_000, temperatureHundredthsC: 9_300),
        ]
        let sparseResult = BoilerStabilityTracker.evaluate(
            samples: sparse,
            targetHundredthsC: 9_300,
            nowMs: 20_000,
            heatingEnabled: true
        )
        #expect(!sparseResult.isBoilerStable)
        #expect(sparseResult.status == .stabilizing(stableDurationMs: 0, requiredDurationMs: 20_000))

        // Continuous window becomes unavailable once stale (>3s after latest sample)
        var tracker = BoilerStabilityTracker()
        for sec in 0...20 {
            tracker.recordSample(BoilerStabilitySample(timestampMs: Int64(sec) * 1_000, temperatureHundredthsC: 9_300))
        }
        #expect(tracker.assessment(targetTemperatureC: 93, nowMs: 20_000, heatingEnabled: true).isBoilerStable)
        #expect(tracker.assessment(targetTemperatureC: 93, nowMs: 23_001, heatingEnabled: true).status == .unavailable)
        #expect(tracker.assessment(targetTemperatureC: 93, nowMs: 20_000, heatingEnabled: false).status == .unavailable)
    }

    @Test("IdleTelemetry 0x40 helper applies 0x83 brew temperature compensation accurately")
    func idleFrameCompensation() {
        var tracker = BoilerStabilityTracker()
        let rawFrame = IdleTelemetry(
            brewTemperatureHundredthsC: 9_500, // 95.00°C raw
            steamTemperatureHundredthsC: 12_500,
            brewPressureTenthsBar: 0,
            steamPressureTenthsBar: 12,
            sleepStateRaw: 0,
            alarmBits: 0,
            cupCount: 10,
            extraSensorRaw: 0,
            raw: ByteFrame([0x40])
        )
        for sec in 0...20 {
            // Compensation of 20 tenths (+2.0°C subtracted by BrewTemperaturePolicy -> 93.00°C display)
            tracker.recordIdleFrame(rawFrame, compensationTenthsC: 20, atMs: Int64(sec) * 1_000)
        }
        let assessment = tracker.assessment(targetTemperatureC: 93, nowMs: 20_000, heatingEnabled: true)
        #expect(assessment.isBoilerStable)
        #expect(assessment.currentTemperatureHundredthsC == 9_300)
    }

    @Test("ScaleBatteryPolicy warns strictly at <=20% and stays silent when battery is nil")
    func scaleLowBatteryThresholds() {
        #expect(!ScaleBatteryPolicy.isLowBattery(nil))
        #expect(!ScaleBatteryPolicy.shouldShowWarning(batteryPercent: nil, scaleConnected: true))
        #expect(ScaleBatteryPolicy.isLowBattery(0))
        #expect(ScaleBatteryPolicy.isLowBattery(20))
        #expect(!ScaleBatteryPolicy.isLowBattery(21))
        #expect(!ScaleBatteryPolicy.isLowBattery(100))
        #expect(ScaleBatteryPolicy.shouldShowWarning(batteryPercent: 18, scaleConnected: true))
        #expect(!ScaleBatteryPolicy.shouldShowWarning(batteryPercent: 18, scaleConnected: false))
    }

    @Test("QuickGrindAdjuster nudges numeric grind tokens by ±0.5 while preserving units")
    func quickGrindAdjustments() {
        #expect(QuickGrindAdjuster.adjust("18.5", delta: 0.5) == "19.0")
        #expect(QuickGrindAdjuster.adjust("18.5", delta: -0.5) == "18.0")
        #expect(QuickGrindAdjuster.adjust("2.5 圈", delta: -0.5) == "2.0 圈")
        #expect(QuickGrindAdjuster.adjust("0.0", delta: -0.5) == "0.0")
        #expect(QuickGrindAdjuster.adjust("", delta: 0.5) == "0.5")
        #expect(QuickGrindAdjuster.adjust("Ek43", delta: 0.5) == "Ek43 0.5")
        #expect(QuickGrindAdjuster.adjust("EK43 4.5", delta: 0.5) == "EK43 5.0")
    }
}
