import Foundation
import Testing
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("Extraction Dynamic Island Priority, Stale Telemetry & Boiler Readback Policies")
struct DynamicIslandPriorityTests {
    private static let emptyFrame = ByteFrame([])

    private func baseFacts(
        extracting: Bool = false,
        observeOnly: Bool = false,
        running: Bool = true,
        alarmBits: UInt16? = 0,
        primaryAlarmShortLabel: String? = nil,
        alarmDetail: String? = nil,
        preheatRecoveryUnknown: Bool = false,
        genericWriteUnknown: Bool = false,
        unknownDetail: String? = nil,
        unknownKind: ExtractionIslandUnknownWriteKind? = nil,
        unconfirmedDoseBeanName: String? = nil,
        unconfirmedDoseAmountMg: Int64? = nil,
        studio: Bool = true,
        targetTempC: Int? = 93,
        correctedTempHundredthsC: Int? = 9_300,
        controlUnresponsive: Bool = false,
        startUnresponsive: Bool = false,
        reconnectedNotice: Bool = false
    ) -> ExtractionIslandFacts {
        ExtractionIslandFacts(
            extracting: extracting,
            observeOnly: observeOnly,
            running: running,
            alarmBits: alarmBits,
            primaryAlarmShortLabel: primaryAlarmShortLabel,
            alarmDetail: alarmDetail,
            preheatRecoveryUnknown: preheatRecoveryUnknown,
            genericWriteUnknown: genericWriteUnknown,
            unknownDetail: unknownDetail,
            unknownKind: unknownKind,
            unconfirmedDoseBeanName: unconfirmedDoseBeanName,
            unconfirmedDoseAmountMg: unconfirmedDoseAmountMg,
            studio: studio,
            targetTempC: targetTempC,
            correctedTempHundredthsC: correctedTempHundredthsC,
            controlUnresponsive: controlUnresponsive,
            startUnresponsive: startUnresponsive,
            reconnectedNotice: reconnectedNotice
        )
    }

    // MARK: - Required Test 1: Idle produces zero pills & 0pt height

    @Test("dynamicIslandIdleHasZeroPills")
    func dynamicIslandIdleHasZeroPills() {
        let idleSnapshot = ExtractionIslandPolicy.evaluate(baseFacts())
        #expect(idleSnapshot.primaryPill == nil)
        #expect(idleSnapshot.overflowCount == 0)
        #expect(idleSnapshot.items.isEmpty)
        #expect(idleSnapshot.isVisible == false)
        #expect(idleSnapshot.preferredHeightPt == 0)

        // C16 (bit 14 = 0x4000) advisory warning alone must NEVER trigger P1 blocking pill.
        let c16Only = ExtractionIslandPolicy.evaluate(baseFacts(alarmBits: 0x4000))
        #expect(c16Only.primaryPill == nil)
        #expect(c16Only.overflowCount == 0)
        #expect(c16Only.preferredHeightPt == 0)

        // Disconnected / not running yields zero pills even with cached alarms or unknown flags.
        let stopped = ExtractionIslandPolicy.evaluate(
            baseFacts(
                running: false,
                alarmBits: 0x0400,
                preheatRecoveryUnknown: true,
                controlUnresponsive: true,
                startUnresponsive: true,
                reconnectedNotice: true
            )
        )
        #expect(stopped.primaryPill == nil)
        #expect(stopped.overflowCount == 0)
        #expect(stopped.preferredHeightPt == 0)
    }

    // MARK: - Required Test 2: Strict 7-tier priority & overflow folding

    @Test("dynamicIslandStrictSevenTierPriority")
    func dynamicIslandStrictSevenTierPriority() {
        // Verify exact ascending rank ordering across all 9 v0.10.0 priorities.
        let ordered: [ExtractionIslandPriority] = [
            .p1CriticalAlarm,
            .p1ControlUnresponsive,
            .p1AdvancedScaleDisconnected,
            .p1StartUnresponsive,
            .p2UnknownWrite,
            .p2AdvancedScaleRequired,
            .p3UnconfirmedDose,
            .p4CoolingGuide,
            .p5ReconnectedNotice,
        ]
        #expect(ordered.map(\.rank) == [1, 2, 3, 4, 5, 6, 7, 8, 9])

        // All tiers active simultaneously while idle:
        // Note: `startUnresponsive` is suppressed when `controlUnresponsive` is true, and
        // `reconnectedNotice` is suppressed when either unresponsive flag is true (matching upstream).
        let allWithAlarm = ExtractionIslandPolicy.evaluate(
            baseFacts(
                alarmBits: 0x0400, // C11 water tank empty
                primaryAlarmShortLabel: "水箱缺水",
                alarmDetail: "C11",
                preheatRecoveryUnknown: true,
                unknownDetail: "preheat dropped",
                unconfirmedDoseBeanName: "Ethiopia",
                unconfirmedDoseAmountMg: 18_500,
                studio: true,
                targetTempC: 93,
                correctedTempHundredthsC: 9_450,
                controlUnresponsive: true,
                startUnresponsive: true,
                reconnectedNotice: true
            )
        )
        #expect(allWithAlarm.primaryPill?.priority == .p1CriticalAlarm)
        if case .criticalAlarm(let code, let label, let isWaterTankEmpty, _) = allWithAlarm.primaryPill {
            #expect(code == "C11")
            #expect(label == "水箱缺水")
            #expect(isWaterTankEmpty == true)
        } else {
            Issue.record("Expected P1 criticalAlarm primary pill")
        }
        // Items: P1_CRITICAL_ALARM, P1_CONTROL_UNRESPONSIVE, P2_UNKNOWN_WRITE, P3_UNCONFIRMED_DOSE, P4_COOLING_GUIDE
        #expect(allWithAlarm.items.map(\.priority) == [
            .p1CriticalAlarm,
            .p1ControlUnresponsive,
            .p2UnknownWrite,
            .p3UnconfirmedDose,
            .p4CoolingGuide,
        ])
        #expect(allWithAlarm.overflowCount == 4)
        #expect(allWithAlarm.isVisible == true)
        #expect(allWithAlarm.preferredHeightPt > 0)

        // Check every blocking bit C1..C14 (bits 0..13) and unknown bit15 (0x8000) triggers P1_CRITICAL_ALARM.
        for bit in (0...13).map({ $0 }) + [15] {
            let mask: UInt16 = UInt16(1) << bit
            let eval = ExtractionIslandPolicy.evaluate(baseFacts(alarmBits: mask))
            #expect(eval.primaryPill?.priority == .p1CriticalAlarm, "Expected blocking alarm for bit \(bit)")
        }
        // C16 combined with C1 must still surface C1 as blocking.
        let c16PlusC1 = ExtractionIslandPolicy.evaluate(baseFacts(alarmBits: 0x4001))
        #expect(c16PlusC1.primaryPill?.priority == .p1CriticalAlarm)

        // Step down: remove alarm -> P1_CONTROL_UNRESPONSIVE wins
        let controlDown = ExtractionIslandPolicy.evaluate(
            baseFacts(
                preheatRecoveryUnknown: true,
                unconfirmedDoseBeanName: "Kenya",
                unconfirmedDoseAmountMg: 18_000,
                correctedTempHundredthsC: 9_450,
                controlUnresponsive: true,
                startUnresponsive: true,
                reconnectedNotice: true
            )
        )
        #expect(controlDown.primaryPill?.priority == .p1ControlUnresponsive)
        #expect(controlDown.overflowCount == 3)

        // Step down: remove controlUnresponsive -> P1_START_UNRESPONSIVE wins
        // (#371: safety-critical .preheat/.generic remain P2; quiet .setting/.sleep are suppressed)
        let startDown = ExtractionIslandPolicy.evaluate(
            baseFacts(
                preheatRecoveryUnknown: true,
                unknownKind: .preheat,
                unconfirmedDoseBeanName: "Kenya",
                unconfirmedDoseAmountMg: 18_000,
                correctedTempHundredthsC: 9_450,
                startUnresponsive: true,
                reconnectedNotice: true
            )
        )
        #expect(startDown.primaryPill?.priority == .p1StartUnresponsive)
        #expect(startDown.overflowCount == 3)

        // Step down: remove startUnresponsive -> P2_UNKNOWN_WRITE wins (reconnectedNotice also present -> folded)
        let unknownTop = ExtractionIslandPolicy.evaluate(
            baseFacts(
                genericWriteUnknown: true,
                unknownKind: .generic,
                unconfirmedDoseBeanName: "Kenya",
                unconfirmedDoseAmountMg: 18_000,
                correctedTempHundredthsC: 9_450,
                reconnectedNotice: true
            )
        )
        #expect(unknownTop.primaryPill?.priority == .p2UnknownWrite)
        #expect(unknownTop.items.map(\.priority) == [
            .p2UnknownWrite,
            .p3UnconfirmedDose,
            .p4CoolingGuide,
            .p5ReconnectedNotice,
        ])
        #expect(unknownTop.overflowCount == 3)

        // Step down: remove unknown -> P3_UNCONFIRMED_DOSE wins when idle
        let doseTop = ExtractionIslandPolicy.evaluate(
            baseFacts(
                unconfirmedDoseBeanName: "Geisha",
                unconfirmedDoseAmountMg: 15_200,
                correctedTempHundredthsC: 9_450,
                reconnectedNotice: true
            )
        )
        #expect(doseTop.primaryPill?.priority == .p3UnconfirmedDose)
        #expect(doseTop.overflowCount == 2)

        // While brewing (`extracting == true`): P3 dose, P4 cooling, and P5 reconnected are auto-hidden!
        let duringBrew = ExtractionIslandPolicy.evaluate(
            baseFacts(
                extracting: true,
                unconfirmedDoseBeanName: "Geisha",
                unconfirmedDoseAmountMg: 15_200,
                studio: true,
                targetTempC: 93,
                correctedTempHundredthsC: 9_600,
                reconnectedNotice: true
            )
        )
        #expect(duringBrew.primaryPill == nil)
        #expect(duringBrew.overflowCount == 0)

        // P4_COOLING_GUIDE boundary: Studio idle strictly `> target + 1.00°C`
        let exactBoundary = ExtractionIslandPolicy.evaluate(
            baseFacts(studio: true, targetTempC: 93, correctedTempHundredthsC: 9_400)
        )
        #expect(exactBoundary.primaryPill == nil)

        let nonStudioHot = ExtractionIslandPolicy.evaluate(
            baseFacts(studio: false, targetTempC: 93, correctedTempHundredthsC: 9_600)
        )
        #expect(nonStudioHot.primaryPill == nil)

        let coolingTop = ExtractionIslandPolicy.evaluate(
            baseFacts(
                studio: true,
                targetTempC: 93,
                correctedTempHundredthsC: 9_401,
                reconnectedNotice: true
            )
        )
        #expect(coolingTop.primaryPill?.priority == .p4CoolingGuide)
        #expect(coolingTop.overflowCount == 1)

        // Step down: P5_RECONNECTED_NOTICE alone
        let reconnectedOnly = ExtractionIslandPolicy.evaluate(baseFacts(reconnectedNotice: true))
        #expect(reconnectedOnly.primaryPill?.priority == .p5ReconnectedNotice)
        #expect(reconnectedOnly.overflowCount == 0)

        // Observe-only suppresses non-alarm items while preserving P1_CRITICAL_ALARM
        let observeOnly = ExtractionIslandPolicy.evaluate(
            baseFacts(
                observeOnly: true,
                alarmBits: 0x0001,
                preheatRecoveryUnknown: true,
                unconfirmedDoseBeanName: "A",
                unconfirmedDoseAmountMg: 18_000,
                correctedTempHundredthsC: 9_500,
                controlUnresponsive: true,
                startUnresponsive: true,
                reconnectedNotice: true
            )
        )
        #expect(observeOnly.items.map(\.priority) == [.p1CriticalAlarm])
        #expect(observeOnly.overflowCount == 0)
    }

    // MARK: - Required Test 3: Stale (>1500ms) telemetry renders "—"

    @Test("staleTelemetryDisplaysEmDashPlaceholder")
    func staleTelemetryDisplaysEmDashPlaceholder() {
        let idle = HoyiMessage.idle(
            IdleTelemetry(
                brewTemperatureHundredthsC: 9_350,
                steamTemperatureHundredthsC: 12_140,
                brewPressureTenthsBar: 12,
                steamPressureTenthsBar: 11,
                sleepStateRaw: 0,
                alarmBits: 0,
                cupCount: 12,
                extraSensorRaw: 0,
                raw: Self.emptyFrame
            )
        )

        // Fresh at exact 1500ms boundary -> formatted values with compensation applied.
        let fresh = MachineHomeReadings.from(
            frame: idle,
            receivedAtMs: 10_000,
            nowMs: 11_500,
            brewCompensationTenthsC: 5 // -0.5°C correction => 93.00 °C
        )
        #expect(fresh.brewTemperature == "93.00 °C")
        #expect(fresh.brewPressure == "1.2 bar")
        #expect(fresh.steamTemperature == "121.40 °C")
        #expect(fresh.steamPressure == "1.1 bar")
        #expect(fresh.isFresh == true)
        #expect(fresh.correctedBrewTempC == 93.0)

        // Expired at 1501ms -> every field renders em dash "—".
        let stale = MachineHomeReadings.from(
            frame: idle,
            receivedAtMs: 10_000,
            nowMs: 11_501,
            brewCompensationTenthsC: 5
        )
        #expect(stale.brewTemperature == "—")
        #expect(stale.brewPressure == "—")
        #expect(stale.steamTemperature == "—")
        #expect(stale.steamPressure == "—")
        #expect(stale.isFresh == false)
        #expect(stale.correctedBrewTempC == nil)

        // Future timestamp (clock skew) or missing timestamp -> "—".
        let futureSkew = MachineHomeReadings.from(frame: idle, receivedAtMs: 12_000, nowMs: 11_000)
        #expect(futureSkew.brewTemperature == "—")
        #expect(futureSkew.steamPressure == "—")

        let missingFrame = MachineHomeReadings.from(frame: nil, receivedAtMs: 10_000, nowMs: 10_000)
        #expect(missingFrame.brewTemperature == "—")
        #expect(missingFrame.brewPressure == "—")
        #expect(missingFrame.steamTemperature == "—")
        #expect(missingFrame.steamPressure == "—")

        // Fresh extraction frame exposes brew values and em dash for steam boiler.
        let extraction = HoyiMessage.extraction(
            ExtractionTelemetry(
                slotOrPhase: 1,
                elapsedSeconds: 12,
                pressureTenthsBar: 88,
                totalWaterTenthsMl: 250,
                brewTemperatureHundredthsC: 9_280,
                flowTenthsMlPerSecond: 18,
                statusBits: 0x40,
                manualStageRaw: 0,
                raw: Self.emptyFrame
            )
        )
        let duringShot = MachineHomeReadings.from(
            frame: extraction,
            receivedAtMs: 20_000,
            nowMs: 20_500,
            brewCompensationTenthsC: 0
        )
        #expect(duringShot.brewTemperature == "92.80 °C")
        #expect(duringShot.brewPressure == "8.8 bar")
        #expect(duringShot.steamTemperature == "—")
        #expect(duringShot.steamPressure == "—")

        // Scale weight freshness helper also switches to "—" past 1500ms.
        #expect(MachineHomeReadings.formattedWeight(hundredthsGram: 3_625, receivedAtMs: 5_000, nowMs: 6_500) == "36.3 g")
        #expect(MachineHomeReadings.formattedWeight(hundredthsGram: 3_625, receivedAtMs: 5_000, nowMs: 6_501) == "—")
    }

    // MARK: - Collapse Controller & Boiler In-Place Readback Formatting

    @Test("islandControllerCollapseAndBoilerReadbackRules")
    func islandControllerCollapseAndBoilerReadbackRules() {
        var controller = ExtractionIslandController()
        let cooling = ExtractionIslandItem.coolingGuide(correctedHundredthsC: 9_450, targetTempC: 93)
        let alarm = ExtractionIslandItem.criticalAlarm(code: "C11", shortLabel: "Tank", isWaterTankEmpty: true, detail: "")

        let s1 = controller.update([cooling])
        #expect(s1.isVisible == true)
        #expect(s1.collapsed == false)

        let s2 = controller.collapseTop()
        #expect(s2.collapsed == true)

        // Higher-priority non-dismissible item resets collapse immediately.
        let s3 = controller.update([alarm, cooling])
        #expect(s3.collapsed == false)
        #expect(s3.overflowCount == 1)

        let s4 = controller.togglePopover()
        #expect(s4.popoverOpen == true)

        let s5 = controller.update([])
        #expect(s5.popoverOpen == false)
        #expect(s5.collapsed == false)

        // Boiler in-place readback never introduces confirmation banners or layout shift.
        #expect(BoilerDialReadbackPolicy.reservesConfirmationRow == false)
        #expect(BoilerDialReadbackPolicy.emitsToastOnWrite == false)
        #expect(BoilerDialReadbackPolicy.displayTargetText(targetC: 93, heatingEnabled: true) == "93 °C")
        #expect(BoilerDialReadbackPolicy.displayTargetText(targetC: nil, heatingEnabled: true) == "—")
    }
}
