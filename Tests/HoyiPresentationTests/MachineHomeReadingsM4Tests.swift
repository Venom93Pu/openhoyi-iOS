import Foundation
import Testing
@testable import HoyiPresentation
@testable import HoyiProtocol

@Suite("M4 MachineHomeReadings: Steam Pause Clarity & Readback Grace")
struct MachineHomeReadingsM4Tests {
    private static let emptyFrame = ByteFrame([])

    private func makeIdle() -> HoyiMessage {
        .idle(
            IdleTelemetry(
                brewTemperatureHundredthsC: 9_340,
                steamTemperatureHundredthsC: 12_250,
                brewPressureTenthsBar: 10,
                steamPressureTenthsBar: 12,
                sleepStateRaw: 0,
                alarmBits: 0,
                cupCount: 25,
                extraSensorRaw: 0,
                raw: Self.emptyFrame
            )
        )
    }

    private func makeExtraction() -> HoyiMessage {
        .extraction(
            ExtractionTelemetry(
                slotOrPhase: 2,
                elapsedSeconds: 18,
                pressureTenthsBar: 90,
                totalWaterTenthsMl: 310,
                brewTemperatureHundredthsC: 9_310,
                flowTenthsMlPerSecond: 19,
                statusBits: 0x40,
                manualStageRaw: 0,
                raw: Self.emptyFrame
            )
        )
    }

    private func makeSettings() -> HoyiMessage {
        .settings(
            CoffeeSettings(
                firmwareMajor: 1,
                firmwareMinor: 1,
                firmwarePatch: 6,
                flags: 0x04,
                brewTemperatureC: 93,
                brewCompensationTenthsC: 0,
                steamTemperatureC: 125,
                standbyMinutes: 30,
                standbyTemperatureC: 70,
                cupCount: 25,
                filterFlags: 0,
                raw: Self.emptyFrame
            )
        )
    }

    private func makeSleepPart() -> HoyiMessage {
        .sleepPart(
            SleepPart(
                firstDaySundayIndex: 0,
                enabledBits: 0,
                days: [],
                raw: Self.emptyFrame
            )
        )
    }

    @Test("extractionSetsSteamPausedWithoutFabricatingTemperatureAndIdleClearsFlag")
    func extractionSetsSteamPausedWithoutFabricatingTemperatureAndIdleClearsFlag() {
        let extractionReadings = MachineHomeReadings.from(
            frame: makeExtraction(),
            receivedAtMs: 10_000,
            nowMs: 10_500,
            brewCompensationTenthsC: 5 // -0.5°C -> 92.60 °C
        )
        #expect(extractionReadings.isFresh == true)
        #expect(extractionReadings.steamPausedDuringExtraction == true)
        #expect(extractionReadings.brewTemperature == "92.60 °C")
        #expect(extractionReadings.brewPressure == "9.0 bar")
        #expect(extractionReadings.steamTemperature == "—")
        #expect(extractionReadings.steamPressure == "—")
        #expect(extractionReadings.steamTempC == nil)

        let idleReadings = MachineHomeReadings.from(
            frame: makeIdle(),
            receivedAtMs: 12_000,
            nowMs: 12_300,
            brewCompensationTenthsC: 0
        )
        #expect(idleReadings.isFresh == true)
        #expect(idleReadings.steamPausedDuringExtraction == false)
        #expect(idleReadings.brewTemperature == "93.40 °C")
        #expect(idleReadings.steamTemperature == "122.50 °C")
        #expect(idleReadings.steamTempC == 122.5)
    }

    @Test("nonTelemetryFramesAndExpiredExtractionAlwaysReturnStale")
    func nonTelemetryFramesAndExpiredExtractionAlwaysReturnStale() {
        // Fresh 0x83 settings and sleepPart never masquerade as live telemetry.
        let fromSettings = MachineHomeReadings.from(frame: makeSettings(), receivedAtMs: 5_000, nowMs: 5_000)
        #expect(fromSettings == .stale)
        #expect(fromSettings.isFresh == false)
        #expect(fromSettings.steamPausedDuringExtraction == false)

        let fromSleepPart = MachineHomeReadings.from(frame: makeSleepPart(), receivedAtMs: 5_000, nowMs: 5_000)
        #expect(fromSleepPart == .stale)
        #expect(fromSleepPart.isFresh == false)
        #expect(fromSleepPart.steamPausedDuringExtraction == false)

        // Expired (>1500ms) extraction must return .stale with steamPausedDuringExtraction == false.
        let expiredExtraction = MachineHomeReadings.from(
            frame: makeExtraction(),
            receivedAtMs: 10_000,
            nowMs: 11_501
        )
        #expect(expiredExtraction == .stale)
        #expect(expiredExtraction.isFresh == false)
        #expect(expiredExtraction.steamPausedDuringExtraction == false)
        #expect(expiredExtraction.brewTemperature == "—")

        // Future-skewed extraction timestamp also returns .stale.
        let futureExtraction = MachineHomeReadings.from(
            frame: makeExtraction(),
            receivedAtMs: 12_000,
            nowMs: 11_000
        )
        #expect(futureExtraction == .stale)
    }

    @Test("readbackGraceEnforcesFourSecondGapAndFiveSecondCoffeeBoundaries")
    func readbackGraceEnforcesFourSecondGapAndFiveSecondCoffeeBoundaries() {
        // Exact boundary: gap age = 4_000ms, coffee age = 5_000ms -> allowed.
        #expect(
            MachineHomeReadings.isWithinReadbackGrace(
                gapAtMs: 10_000,
                coffeeAtMs: 9_000,
                nowMs: 14_000
            ) == true
        )

        // Gap age exceeds 4_000ms -> rejected even if coffee age <= 5_000ms.
        #expect(
            MachineHomeReadings.isWithinReadbackGrace(
                gapAtMs: 10_000,
                coffeeAtMs: 10_000,
                nowMs: 14_001
            ) == false
        )

        // Coffee age exceeds 5_000ms -> rejected even if gap age <= 4_000ms.
        #expect(
            MachineHomeReadings.isWithinReadbackGrace(
                gapAtMs: 12_000,
                coffeeAtMs: 8_999,
                nowMs: 14_000
            ) == false
        )

        // Missing, negative, or future-skewed timestamps are rejected.
        #expect(MachineHomeReadings.isWithinReadbackGrace(gapAtMs: nil, coffeeAtMs: 10_000, nowMs: 10_500) == false)
        #expect(MachineHomeReadings.isWithinReadbackGrace(gapAtMs: 10_000, coffeeAtMs: nil, nowMs: 10_500) == false)
        #expect(MachineHomeReadings.isWithinReadbackGrace(gapAtMs: -1, coffeeAtMs: 10_000, nowMs: 10_500) == false)
        #expect(MachineHomeReadings.isWithinReadbackGrace(gapAtMs: 11_000, coffeeAtMs: 10_000, nowMs: 10_500) == false)
        #expect(MachineHomeReadings.isWithinReadbackGrace(gapAtMs: 10_000, coffeeAtMs: 11_000, nowMs: 10_500) == false)
    }
}
