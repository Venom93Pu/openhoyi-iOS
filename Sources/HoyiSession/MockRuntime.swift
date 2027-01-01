import Foundation
import HoyiProtocol

public enum MockRuntimeError: String, Error, Equatable, Hashable, Sendable {
    case shotRunning = "mock_shot_running"
    case sleeping = "mock_sleeping"
    case preheating = "mock_preheating"
    case notStudioMode = "mock_not_studio"
    case preheatRange = "mock_preheat_range"
    case targetReached = "mock_target_reached"
    case noPreheat = "mock_no_preheat"
    case standbyTemperatureChanged = "mock_standby_temperature_changed"
    case standbyDelayChanged = "mock_standby_delay_changed"
    case scheduleChanged = "mock_schedule_changed"
    case singleDayOnly = "mock_single_day_only"
    case cupsChanged = "mock_cups_changed"
    case invalidSlot = "mock_invalid_slot"
}

public enum MockSingleCurvePhase: Int, Equatable, Hashable, Sendable {
    case stage1 = 1
    case bloom = 2
    case stage2 = 3
    case stage3 = 4
    case stage4 = 5
}

public struct MockSnapshot: Equatable, Sendable {
    public let coffeeState: DeviceState
    public let scaleState: DeviceState
    public let scaleCapabilities: ScaleCapabilities?
    public let coffee: HoyiMessage?
    public let coffeeAt: Int64?
    public let alarmBits: UInt16?
    public let alarmAt: Int64?
    public let settings: CoffeeSettings?
    public let settingsAt: Int64?
    public let sleepFirstAt: Int64?
    public let sleepSecondAt: Int64?
    public let sleepFirst: SleepPart?
    public let sleepSecond: SleepPart?
    public let scaleObservation: ScaleObservation?
    public let scaleEpoch: Int64
    public let confirmedBeverageHundredthsGram: Int?
    public let message: String
    public let coffeeFailure: CoffeeSessionFailure?

    public init(
        coffeeState: DeviceState,
        scaleState: DeviceState,
        scaleCapabilities: ScaleCapabilities?,
        coffee: HoyiMessage?,
        coffeeAt: Int64?,
        alarmBits: UInt16?,
        alarmAt: Int64?,
        settings: CoffeeSettings?,
        settingsAt: Int64?,
        sleepFirstAt: Int64?,
        sleepSecondAt: Int64?,
        sleepFirst: SleepPart?,
        sleepSecond: SleepPart?,
        scaleObservation: ScaleObservation?,
        message: String,
        coffeeFailure: CoffeeSessionFailure? = nil,
        scaleEpoch: Int64 = 0,
        confirmedBeverageHundredthsGram: Int? = nil
    ) {
        self.coffeeState = coffeeState
        self.scaleState = scaleState
        self.scaleCapabilities = scaleCapabilities
        self.coffee = coffee
        self.coffeeAt = coffeeAt
        self.alarmBits = alarmBits
        self.alarmAt = alarmAt
        self.settings = settings
        self.settingsAt = settingsAt
        self.sleepFirstAt = sleepFirstAt
        self.sleepSecondAt = sleepSecondAt
        self.sleepFirst = sleepFirst
        self.sleepSecond = sleepSecond
        self.scaleObservation = scaleObservation
        self.scaleEpoch = scaleEpoch
        self.confirmedBeverageHundredthsGram = confirmedBeverageHundredthsGram
        self.message = message
        self.coffeeFailure = coffeeFailure
    }
}

/// Deterministic UI and state-machine fixture. Contains zero CoreBluetooth/BLE transport code.
public actor MockDeviceRuntime {
    private static let emptyFrame = ByteFrame([])
    private let clock: @Sendable () -> Int64
    private let noticeMessage: String

    public private(set) var coffeeState: DeviceState = .ready
    public private(set) var coffeeFailure: CoffeeSessionFailure?
    public private(set) var hasPairedCoffeeOnce: Bool = false
    public private(set) var scaleConnected: Bool = true
    public private(set) var scaleBatteryPercent: Int?
    public private(set) var alarmBits: UInt16 = 0

    private var schedule: WeeklySleepSchedule
    private var settings: CoffeeSettings
    private var idleWeightHundredths: Int = 1_250
    private var brewTemperatureHundredths: Int = 9_300
    private var preheatFromHundredths: Int = 9_300
    private var preheatTargetHundredths: Int?
    private var preheatStartedAtMs: Int64 = 0
    private var sleeping: Bool = false
    private var injectedScaleWeightHundredths: Int?
    private var injectedScaleFlowHundredthsPerSec: Int?
    private var scaleEpoch: Int64 = 1
    private var confirmedTareBaselineHundredths: Int?

    public private(set) var lastSetting: MachineSettingChange?
    public private(set) var scheduleChanged: Bool = false
    public private(set) var tareChanged: Bool = false
    public private(set) var cupReset: Bool = false
    public var isSleeping: Bool { sleeping }
    public var preheatActive: Bool { preheatTargetHundredths != nil }
    public private(set) var shotState: ExtractionState = .idle

    private var startedAtMs: Int64 = 0
    private var lastShotElapsedMs: Int64 = 0
    private var activeSlot: Int = 1
    private var singleCurveParameters: StartParameters?
    private var singleLastSampleMs: Int64 = 0
    private var singleFwState: MockSingleCurvePhase = .stage1
    public private(set) var visitedSingleCurvePhases: [MockSingleCurvePhase] = []
    private var singleStageElapsedMs: Int64 = 0
    private var singleWaterTenths: Double = 0.0
    private var singleHotSwitchPriorWaterTenths: Double = 0.0
    private var singleV1ActualTenths: Double = 0.0
    private var singlePressureTenths: Double = 0.0
    private var singleWeightHundredths: Double = 0.0
    private var sequencePourParameters: StartParameters?
    private var sequenceModeActive: Bool = false
    private var sequenceCompletedWaterTenths: Int = 0
    private var sequenceLastSampleMs: Int64 = 0
    private var sequenceDrippedHundredths: Int = 0
    public private(set) var manualLeverActive: Bool = false
    private var manualLeverStartedAtMs: Int64 = 0
    private var manualLeverLastSampleMs: Int64 = 0
    private var manualLeverWaterTenths: Double = 0.0
    private var manualLeverWeightHundredths: Double = 0.0
    private var manualLeverPressureTenths: Double = 0.0

    public static let manualLeverSlot: Int = 7
    public static let manualLeverDurationMs: Int64 = 30_000

    /// Representative ~30s barista manual left-lever profile:
    /// 0-5s pre-infusion ramp (3% -> 35% plateau) -> 5-12s full pressure (85%) ->
    /// 12-20s stepped taper (68%) -> 20-25s tail (42%) -> 25-30s smooth close (12%).
    public nonisolated static func manualLeverOpeningAt(elapsedMs: Int64) -> Int {
        let t = min(max(elapsedMs, 0), manualLeverDurationMs)
        func lerp(_ t0: Int64, _ t1: Int64, _ v0: Int, _ v1: Int) -> Int {
            let frac = Double(t - t0) / Double(t1 - t0)
            return Int((Double(v0) + Double(v1 - v0) * frac).rounded())
        }
        let value: Int
        if t < 2_000 {
            value = lerp(0, 2_000, 3, 35)
        } else if t < 5_000 {
            value = 35
        } else if t < 7_500 {
            value = lerp(5_000, 7_500, 35, 85)
        } else if t < 12_000 {
            value = 85
        } else if t < 14_500 {
            value = lerp(12_000, 14_500, 85, 68)
        } else if t < 20_000 {
            value = 68
        } else if t < 22_500 {
            value = lerp(20_000, 22_500, 68, 42)
        } else if t < 25_000 {
            value = 42
        } else {
            value = lerp(25_000, manualLeverDurationMs, 42, 12)
        }
        return min(max(value, 0), 100)
    }

    public var singleCurvePhase: MockSingleCurvePhase? {
        singleCurveParameters != nil ? singleFwState : nil
    }

    public init(
        clock: @escaping @Sendable () -> Int64 = { 0 },
        noticeMessage: String = "MOCK"
    ) {
        self.clock = clock
        self.noticeMessage = noticeMessage
        let defaultDays = (0..<7).map { index in
            WeeklySleepDay(enabled: (1...5).contains(index), time: SleepDay(sleepHour: 23, sleepMinute: 0, wakeHour: 7, wakeMinute: 0))
        }
        // 7 valid days never throws.
        self.schedule = try! WeeklySleepSchedule(days: defaultDays)
        self.settings = CoffeeSettings(
            firmwareMajor: 1,
            firmwareMinor: 1,
            firmwarePatch: 3,
            flags: 0x31,
            brewTemperatureC: 93,
            brewCompensationTenthsC: 0,
            steamTemperatureC: 120,
            standbyMinutes: 30,
            standbyTemperatureC: 80,
            cupCount: 42,
            filterFlags: 0,
            raw: Self.emptyFrame
        )
    }

    public func setCoffeeState(_ state: DeviceState, failure: CoffeeSessionFailure? = nil) {
        coffeeState = state
        coffeeFailure = failure
    }

    public func setHasPairedCoffeeOnce(_ value: Bool) {
        hasPairedCoffeeOnce = value
    }

    public func setScaleConnected(_ connected: Bool) {
        if connected != scaleConnected {
            scaleEpoch += 1
        }
        scaleConnected = connected
        if !connected {
            confirmedTareBaselineHundredths = nil
        }
    }

    public func setScaleBatteryPercent(_ percent: Int?) {
        if let percent, (0...100).contains(percent) {
            scaleBatteryPercent = percent
        } else {
            scaleBatteryPercent = nil
        }
    }

    public func setScaleWeight(hundredthsGram: Int, flowHundredthsPerSec: Int? = nil) {
        injectedScaleWeightHundredths = hundredthsGram
        injectedScaleFlowHundredthsPerSec = flowHundredthsPerSec
        confirmedTareBaselineHundredths = nil
    }

    public func resetScaleWeightOverride() {
        injectedScaleWeightHundredths = nil
        injectedScaleFlowHundredthsPerSec = nil
    }

    public func setAlarmBits(_ bits: UInt16) {
        alarmBits = bits
    }

    private func mockScaleCapabilities() -> ScaleCapabilities {
        ScaleCapabilities(
            weight: true,
            tare: true,
            deviceFlow: true,
            battery: scaleBatteryPercent != nil,
            validatedWeightControl: true,
            automaticTare: true
        )
    }

    public func start(now: Int64? = nil, slot: Int = 1, parameters: StartParameters? = nil) throws {
        guard (1...8).contains(slot) else { throw MockRuntimeError.invalidSlot }
        let at = now ?? clock()
        manualLeverActive = false
        sequencePourParameters = nil
        sequenceModeActive = false
        singleCurveParameters = parameters
        singleLastSampleMs = at
        singleFwState = .stage1
        visitedSingleCurvePhases = parameters != nil ? [.stage1] : []
        singleStageElapsedMs = 0
        singleWaterTenths = 0.0
        singleHotSwitchPriorWaterTenths = 0.0
        singleV1ActualTenths = 0.0
        singlePressureTenths = 0.0
        singleWeightHundredths = 0.0
        // Captured temporary slot 7 starts report telemetry phase 8.
        activeSlot = (slot == 7) ? 8 : slot
        shotState = .running
        startedAtMs = at
        lastShotElapsedMs = 0
        idleWeightHundredths = 0
        confirmedTareBaselineHundredths = (scaleConnected && injectedScaleWeightHundredths == nil) ? 0 : nil
        if let parameters {
            brewTemperatureHundredths = parameters.temperatureC * 100 + settings.brewCompensationTenthsC * 10
        }
    }

    /// Applies a mid-extraction `0x02` hot-switch update without decompressing pressure or zeroing cup weight.
    /// Accumulates prior water into `singleHotSwitchPriorWaterTenths`, resets per-stage elapsed/water counters,
    /// and recognizes Bloom frames with `firstFlowTenths == 0 || firstFlowTenths == 10` (PR #386 fix).
    @discardableResult
    public func hotSwitch(now: Int64? = nil, parameters: StartParameters) -> Bool {
        guard shotState == .running, !sequenceModeActive, !manualLeverActive else {
            return false
        }
        let at = now ?? clock()
        singleHotSwitchPriorWaterTenths += singleWaterTenths
        singleCurveParameters = parameters
        startedAtMs = at
        lastShotElapsedMs = 0
        singleLastSampleMs = at
        singleStageElapsedMs = 0
        singleWaterTenths = 0.0
        singleV1ActualTenths = 0.0
        let isBloomHotSwitch = parameters.preinfusionSeconds > 0
            && parameters.firstDurationSeconds == 0
            && (parameters.firstFlowTenths == 0 || parameters.firstFlowTenths == 10)
        singleFwState = isBloomHotSwitch ? .bloom : .stage1
        if visitedSingleCurvePhases.last != singleFwState {
            visitedSingleCurvePhases.append(singleFwState)
        }
        brewTemperatureHundredths = parameters.temperatureC * 100 + settings.brewCompensationTenthsC * 10
        return true
    }

    public func startSequencePour(now: Int64? = nil, parameters: StartParameters, firstPour: Bool) {
        let at = now ?? clock()
        manualLeverActive = false
        activeSlot = 8
        sequencePourParameters = parameters
        sequenceModeActive = true
        shotState = .running
        startedAtMs = at
        lastShotElapsedMs = 0
        sequenceLastSampleMs = at
        if firstPour {
            sequenceCompletedWaterTenths = 0
            sequenceDrippedHundredths = 0
            idleWeightHundredths = 0
            confirmedTareBaselineHundredths = (scaleConnected && injectedScaleWeightHundredths == nil) ? 0 : nil
            brewTemperatureHundredths = parameters.temperatureC * 100 + settings.brewCompensationTenthsC * 10
        }
    }

    public func endSequenceMode() {
        sequencePourParameters = nil
        sequenceModeActive = false
    }

    public func stop() {
        if sequenceModeActive {
            if let params = sequencePourParameters, shotState == .running {
                let flowTenths = max(params.target1, 10)
                let durationMs = max((Int64(params.maximumWaterMl) * 10_000) / Int64(flowTenths), 1_500)
                let clampedElapsed = min(max(lastShotElapsedMs, 0), durationMs)
                let subWater = Int((clampedElapsed * Int64(params.maximumWaterMl) * 10) / durationMs)
                sequenceCompletedWaterTenths += subWater
            }
            idleWeightHundredths = sequenceDrippedHundredths
            shotState = .endedObserved
            return
        }
        if singleCurveParameters != nil {
            idleWeightHundredths = Int(singleWeightHundredths)
            shotState = .endedObserved
            return
        }
        idleWeightHundredths = Int((lastShotElapsedMs * 70) / 1_000)
        shotState = .endedObserved
    }

    public func startManualLever(nowMs: Int64? = nil) -> MockRuntimeError? {
        if let err = editableError() { return err }
        let at = nowMs ?? clock()
        sequencePourParameters = nil
        sequenceModeActive = false
        singleCurveParameters = nil
        manualLeverActive = true
        manualLeverStartedAtMs = at
        manualLeverLastSampleMs = at
        manualLeverWaterTenths = 0.0
        manualLeverWeightHundredths = 0.0
        manualLeverPressureTenths = 4.0
        idleWeightHundredths = 0
        confirmedTareBaselineHundredths = (scaleConnected && injectedScaleWeightHundredths == nil) ? 0 : nil
        return nil
    }

    public func stopManualLever() {
        guard manualLeverActive else { return }
        idleWeightHundredths = Int(manualLeverWeightHundredths)
        manualLeverActive = false
    }

    private func editableError() -> MockRuntimeError? {
        if shotState == .running || manualLeverActive { return .shotRunning }
        if sleeping { return .sleeping }
        if preheatActive { return .preheating }
        return nil
    }

    private func advanceTemperature(now: Int64) {
        guard let target = preheatTargetHundredths else { return }
        let elapsed = min(max(now - preheatStartedAtMs, 0), 5_000)
        brewTemperatureHundredths = preheatFromHundredths
            + Int((Int64(target - preheatFromHundredths) * elapsed) / 5_000)
    }

    public func beginPreheat(targetC: Int, now: Int64? = nil) -> MockRuntimeError? {
        if let err = editableError() { return err }
        guard (settings.flags & 0x04) != 0 else { return .notStudioMode }
        guard (75...105).contains(targetC) else { return .preheatRange }
        let targetRaw = targetC * 100 + settings.brewCompensationTenthsC * 10
        if BrewPreparation.isAtTarget(
            correctedHundredthsC: brewTemperatureHundredths - settings.brewCompensationTenthsC * 10,
            targetC: targetC
        ) {
            return .targetReached
        }
        preheatFromHundredths = brewTemperatureHundredths
        preheatTargetHundredths = targetRaw
        preheatStartedAtMs = now ?? clock()
        return nil
    }

    public func cancelPreheat(now: Int64? = nil) -> MockRuntimeError? {
        guard preheatActive else { return .noPreheat }
        advanceTemperature(now: now ?? clock())
        preheatTargetHundredths = nil
        return nil
    }

    public func changeSetting(_ change: MachineSettingChange) -> MockRuntimeError? {
        if let err = editableError() { return err }
        if case .standbyDelay(_, let temperatureC) = change, temperatureC != settings.standbyTemperatureC {
            return .standbyTemperatureChanged
        }
        if case .standbyTemperature(_, let minutes) = change, minutes != settings.standbyMinutes {
            return .standbyDelayChanged
        }
        func flag(_ mask: Int, _ enabled: Bool) -> Int {
            enabled ? (settings.flags | mask) : (settings.flags & ~mask)
        }
        var flags = settings.flags
        var brewTemp = settings.brewTemperatureC
        var brewComp = settings.brewCompensationTenthsC
        var steamTemp = settings.steamTemperatureC
        var standbyMinutes = settings.standbyMinutes
        var standbyTemp = settings.standbyTemperatureC

        switch change {
        case .runMode(let studio): flags = flag(0x04, studio)
        case .waterSupply(let piped): flags = flag(0x02, piped)
        case .sleepScheduleEnabled(let enabled): flags = flag(0x01, enabled)
        case .standbyDelay(let minutes, _): standbyMinutes = minutes
        case .standbyTemperature(let celsius, _): standbyTemp = celsius
        case .leverMode(let pressure, let flow):
            flags = (flags & ~0xC0) | (pressure ? 0x80 : 0) | (flow ? 0x40 : 0)
        case .brewTemperature(let celsius): brewTemp = celsius
        case .brewCompensation(let celsius): brewComp = celsius * 10
        case .steamTemperature(let celsius): steamTemp = celsius
        case .brewHeating(let enabled): flags = flag(0x20, enabled)
        case .steamHeating(let enabled): flags = flag(0x10, enabled)
        case .light(let enabled): flags = flag(0x08, enabled)
        }
        settings = CoffeeSettings(
            firmwareMajor: settings.firmwareMajor,
            firmwareMinor: settings.firmwareMinor,
            firmwarePatch: settings.firmwarePatch,
            flags: flags,
            brewTemperatureC: brewTemp,
            brewCompensationTenthsC: brewComp,
            steamTemperatureC: steamTemp,
            standbyMinutes: standbyMinutes,
            standbyTemperatureC: standbyTemp,
            cupCount: settings.cupCount,
            filterFlags: settings.filterFlags,
            raw: settings.raw
        )
        lastSetting = change
        return nil
    }

    public func changeSchedule(
        expected: WeeklySleepSchedule,
        target: WeeklySleepSchedule,
        allDays: Bool = false
    ) -> MockRuntimeError? {
        if let err = editableError() { return err }
        guard expected.days == schedule.days else { return .scheduleChanged }
        let changed = zip(expected.days, target.days).filter { $0 != $1 }.count
        let accepted = changed > 0 && (allDays ? Set(target.days).count == 1 : changed == 1)
        guard accepted else { return .singleDayOnly }
        schedule = target
        scheduleChanged = true
        return nil
    }

    public func tare() -> MockRuntimeError? {
        if let err = editableError() { return err }
        idleWeightHundredths = 0
        injectedScaleWeightHundredths = nil
        injectedScaleFlowHundredthsPerSec = nil
        scaleEpoch += 1
        confirmedTareBaselineHundredths = scaleConnected ? 0 : nil
        tareChanged = true
        return nil
    }

    public func resetCupCount(expected: Int) -> MockRuntimeError? {
        if let err = editableError() { return err }
        guard expected > 0, settings.cupCount == expected else { return .cupsChanged }
        settings = CoffeeSettings(
            firmwareMajor: settings.firmwareMajor,
            firmwareMinor: settings.firmwareMinor,
            firmwarePatch: settings.firmwarePatch,
            flags: settings.flags,
            brewTemperatureC: settings.brewTemperatureC,
            brewCompensationTenthsC: settings.brewCompensationTenthsC,
            steamTemperatureC: settings.steamTemperatureC,
            standbyMinutes: settings.standbyMinutes,
            standbyTemperatureC: settings.standbyTemperatureC,
            cupCount: 0,
            filterFlags: settings.filterFlags,
            raw: settings.raw
        )
        cupReset = true
        return nil
    }

    public func sleepNow() -> MockRuntimeError? {
        if let err = editableError() { return err }
        sleeping = true
        return nil
    }

    public func sample(now: Int64? = nil) -> MockSnapshot {
        let at = now ?? clock()
        advanceTemperature(now: at)
        if manualLeverActive {
            return sampleManualLever(now: at)
        }
        if sequenceModeActive {
            return sampleSequence(now: at)
        }
        if let singleParams = singleCurveParameters {
            return sampleSingleCurve(now: at, parameters: singleParams)
        }

        let elapsedMs: Int64
        if shotState == .running {
            let rawDelta = at >= startedAtMs ? (at - startedAtMs) : 0
            elapsedMs = min(rawDelta, 32_000)
            lastShotElapsedMs = elapsedMs
            if elapsedMs >= 32_000 { stop() }
        } else {
            elapsedMs = 0
        }
        let elapsed = Int(elapsedMs / 1_000)
        let extracting = shotState == .running
        let coffee: HoyiMessage = extracting
            ? .extraction(ExtractionTelemetry(
                slotOrPhase: activeSlot,
                elapsedSeconds: elapsed,
                pressureTenthsBar: min(Int((elapsedMs * 10) / 1_000), 90),
                totalWaterTenthsMl: Int((elapsedMs * 6) / 1_000),
                brewTemperatureHundredthsC: brewTemperatureHundredths,
                flowTenthsMlPerSecond: elapsed < 4 ? 8 : 20,
                statusBits: 64,
                manualStageRaw: 0,
                raw: Self.emptyFrame
            ))
            : .idle(makeIdleTelemetry())
        let weight = extracting ? Int((elapsedMs * 70) / 1_000) : idleWeightHundredths
        let flow = extracting ? 70 : 0
        return buildSnapshot(now: at, coffee: coffee, weightHundredths: weight, flowHundredths: flow)
    }

    private func sampleSequence(now: Int64) -> MockSnapshot {
        let dtMs: Int64 = sequenceLastSampleMs > 0 ? min(max(now - sequenceLastSampleMs, 0), 2_000) : 250
        sequenceLastSampleMs = now
        if !preheatActive {
            let boilerGoal = settings.brewTemperatureC * 100 + settings.brewCompensationTenthsC * 10
            let diff = boilerGoal - brewTemperatureHundredths
            if diff != 0 {
                let maxStep = max(Int((dtMs * 30) / 1_000), 1)
                brewTemperatureHundredths += min(max(diff, -maxStep), maxStep)
            }
        }
        let params = sequencePourParameters
        let extracting = (shotState == .running && params != nil)
        var activeSubWaterTenths = 0
        let coffee: HoyiMessage
        if extracting, let p = params {
            let flowTenths = max(p.target1, 10)
            let durationMs = max((Int64(p.maximumWaterMl) * 10_000) / Int64(flowTenths), 1_500)
            let rawDelta = now >= startedAtMs ? (now - startedAtMs) : 0
            let elapsedMs = min(rawDelta, durationMs)
            lastShotElapsedMs = elapsedMs
            activeSubWaterTenths = min(
                max(Int((elapsedMs * Int64(p.maximumWaterMl) * 10) / durationMs), 0),
                p.maximumWaterMl * 10
            )
            let pressureTenths = p.variableFlowLogic ? 3 : min(p.target1, 90)
            if elapsedMs >= durationMs {
                sequenceCompletedWaterTenths += p.maximumWaterMl * 10
                activeSubWaterTenths = 0
                shotState = .endedObserved
            }
            coffee = .extraction(ExtractionTelemetry(
                slotOrPhase: activeSlot,
                elapsedSeconds: Int(elapsedMs / 1_000),
                pressureTenthsBar: pressureTenths,
                totalWaterTenthsMl: (shotState == .running) ? activeSubWaterTenths : p.maximumWaterMl * 10,
                brewTemperatureHundredthsC: brewTemperatureHundredths,
                flowTenthsMlPerSecond: flowTenths,
                statusBits: 64,
                manualStageRaw: 0,
                raw: Self.emptyFrame
            ))
        } else {
            coffee = .idle(makeIdleTelemetry())
        }

        let cumulativeWaterTenths = sequenceCompletedWaterTenths + activeSubWaterTenths
        let equilibriumYieldHundredths = cumulativeWaterTenths * 9
        let remainingToDrip = max(equilibriumYieldHundredths - sequenceDrippedHundredths, 0)
        let dripDelta: Int
        if extracting {
            dripDelta = max(Int((Int64(remainingToDrip) * dtMs) / 2_200), remainingToDrip > 0 ? 1 : 0)
        } else {
            dripDelta = max(Int((Int64(remainingToDrip) * dtMs) / 3_500), remainingToDrip > 8 ? 1 : 0)
        }
        sequenceDrippedHundredths = min(sequenceDrippedHundredths + dripDelta, equilibriumYieldHundredths)
        idleWeightHundredths = sequenceDrippedHundredths
        let instantFlowHundredths = dtMs > 0 ? Int((Int64(dripDelta) * 1_000) / dtMs) : 0
        return buildSnapshot(
            now: now,
            coffee: coffee,
            weightHundredths: sequenceDrippedHundredths,
            flowHundredths: instantFlowHundredths
        )
    }

    private func sampleSingleCurve(now: Int64, parameters p: StartParameters) -> MockSnapshot {
        let dtMs: Int64 = singleLastSampleMs > 0 ? min(max(now - singleLastSampleMs, 0), 1_500) : 0
        singleLastSampleMs = now
        let elapsedMs: Int64
        if shotState == .running {
            elapsedMs = now >= startedAtMs ? (now - startedAtMs) : 0
        } else {
            elapsedMs = lastShotElapsedMs
        }
        let elapsedSec = Int(elapsedMs / 1_000)
        var currentFlowTenths = 0
        var inBloom = false

        func transitionPhase(_ next: MockSingleCurvePhase) {
            singleFwState = next
            if visitedSingleCurvePhases.last != next {
                visitedSingleCurvePhases.append(next)
            }
        }

        if shotState == .running {
            lastShotElapsedMs = elapsedMs
            singleStageElapsedMs += dtMs
            let segCount = min(max(p.segmentCount, 1), 4)
            let totalLimitTenths = Double(max(p.maximumWaterMl * 10, 100))

            switch singleFwState {
            case .stage1:
                let isFlow = p.variableFlowLogic && p.firstSegmentFlowMode
                let target = Double(p.target1)
                let goalPressure = isFlow ? min(max(target * 0.45, 4.0), 45.0) : target
                let flowTenths = isFlow ? max(target, 10.0) : min(max(12.0 + target * 0.28, 14.0), 42.0)
                currentFlowTenths = Int(flowTenths)
                singlePressureTenths += (goalPressure - singlePressureTenths) * min(Double(dtMs) / 900.0, 1.0)
                singleWaterTenths += flowTenths * (Double(dtMs) / 1_000.0)
                let stageSec = Int(singleStageElapsedMs / 1_000)
                let timeExit = p.firstDurationSeconds > 0 && stageSec > p.firstDurationSeconds
                let waterExit = p.firstFlowTenths > 0 && singleWaterTenths > Double(p.firstFlowTenths)
                if segCount > 1 && (timeExit || waterExit) {
                    singleV1ActualTenths = singleWaterTenths
                    singleStageElapsedMs = 0
                    transitionPhase(p.preinfusionSeconds > 0 ? .bloom : .stage2)
                } else if segCount == 1 && singleWaterTenths >= totalLimitTenths {
                    stop()
                }

            case .bloom:
                inBloom = true
                currentFlowTenths = 0
                let decayGoal = max(singlePressureTenths * 0.25, 8.0)
                singlePressureTenths += (decayGoal - singlePressureTenths) * min(Double(dtMs) / 1_400.0, 1.0)
                let bloomSec = Int(singleStageElapsedMs / 1_000)
                if bloomSec >= p.preinfusionSeconds {
                    singleStageElapsedMs = 0
                    transitionPhase(.stage2)
                }

            case .stage2, .stage3, .stage4:
                let isFlow = p.variableFlowLogic
                let target: Double
                switch singleFwState {
                case .stage2: target = Double(p.target2)
                case .stage3: target = Double(p.target3)
                default: target = Double(p.target4)
                }
                let goalPressure = isFlow ? min(max(target * 0.65, 5.0), 75.0) : target
                let flowTenths = isFlow ? max(target, 10.0) : min(max(14.0 + target * 0.14, 14.0), 32.0)
                currentFlowTenths = Int(flowTenths)
                singlePressureTenths += (goalPressure - singlePressureTenths) * min(Double(dtMs) / 850.0, 1.0)
                singleWaterTenths += flowTenths * (Double(dtMs) / 1_000.0)
                if singleFwState == .stage2 && segCount > 2 && p.secondFlowTenths > 0
                    && singleWaterTenths > singleV1ActualTenths + Double(p.secondFlowTenths) {
                    singleStageElapsedMs = 0
                    transitionPhase(.stage3)
                } else if singleFwState == .stage3 && segCount > 3 && p.thirdFlowTenths > 0
                    && singleWaterTenths >= singleV1ActualTenths + Double(p.secondFlowTenths + p.thirdFlowTenths) {
                    singleStageElapsedMs = 0
                    transitionPhase(.stage4)
                } else if singleWaterTenths >= totalLimitTenths {
                    stop()
                }
            }
            if elapsedMs >= 120_000 && shotState == .running { stop() }

            let cumulativeWaterTenths = singleHotSwitchPriorWaterTenths + singleWaterTenths
            let yieldRatio = p.variableFlowLogic ? 0.84 : 0.68
            let wetOffsetTenths = p.variableFlowLogic ? 80.0 : 140.0
            let equilibriumHg = max(cumulativeWaterTenths - wetOffsetTenths, 0.0) * 10.0 * yieldRatio
            let deltaHg = max(equilibriumHg - singleWeightHundredths, 0.0)
            singleWeightHundredths += deltaHg * min(Double(dtMs) / 1_100.0, 1.0)
            idleWeightHundredths = Int(singleWeightHundredths)
        }

        let extracting = (shotState == .running)
        let cumulativeWaterTenths = singleHotSwitchPriorWaterTenths + singleWaterTenths
        let instantScaleFlowHg = (extracting && !inBloom && cumulativeWaterTenths > 120.0)
            ? min(max(currentFlowTenths * 7, 10), 450)
            : 0
        let coffee: HoyiMessage = extracting
            ? .extraction(ExtractionTelemetry(
                slotOrPhase: activeSlot,
                elapsedSeconds: elapsedSec,
                pressureTenthsBar: min(max(Int(singlePressureTenths), 0), 140),
                totalWaterTenthsMl: min(max(Int(singleWaterTenths), 0), 65_535),
                brewTemperatureHundredthsC: brewTemperatureHundredths,
                flowTenthsMlPerSecond: min(max(currentFlowTenths, 0), 255),
                statusBits: inBloom ? 0x60 : 0x40,
                manualStageRaw: 0,
                raw: Self.emptyFrame
            ))
            : .idle(makeIdleTelemetry())
        let weight = extracting ? Int(singleWeightHundredths) : idleWeightHundredths
        return buildSnapshot(now: now, coffee: coffee, weightHundredths: weight, flowHundredths: instantScaleFlowHg)
    }

    private func sampleManualLever(now: Int64) -> MockSnapshot {
        let elapsedMs = max(now - manualLeverStartedAtMs, 0)
        if elapsedMs >= Self.manualLeverDurationMs {
            stopManualLever()
        }
        let dtMs = min(max(now - manualLeverLastSampleMs, 0), 1_500)
        manualLeverLastSampleMs = now
        let extracting = manualLeverActive
        var opening = 0
        var flowTenths = 0
        var instantScaleFlowHg = 0
        if extracting {
            opening = Self.manualLeverOpeningAt(elapsedMs: elapsedMs)
            let targetPressureTenths = min(max(Double(opening) * 1.05, 2.0), 92.0)
            if dtMs > 0 {
                manualLeverPressureTenths += (targetPressureTenths - manualLeverPressureTenths)
                    * min(Double(dtMs) / 650.0, 1.0)
            }
            flowTenths = min(max(Int(6.0 + Double(opening) * 0.24), 6), 28)
            manualLeverWaterTenths += Double(flowTenths) * (Double(dtMs) / 1_000.0)
            let equilibriumHg = max(manualLeverWaterTenths - 90.0, 0.0) * 10.0 * 0.74
            let deltaHg = max(equilibriumHg - manualLeverWeightHundredths, 0.0)
            if dtMs > 0 {
                manualLeverWeightHundredths += deltaHg * min(Double(dtMs) / 900.0, 1.0)
                idleWeightHundredths = Int(manualLeverWeightHundredths)
                instantScaleFlowHg = manualLeverWaterTenths > 90.0
                    ? min(max(Int(deltaHg * 1_000.0 / 900.0), 0), 350)
                    : 0
            }
        }
        let tempHundredths = brewTemperatureHundredths
            + (extracting ? Int(sin(Double(elapsedMs) / 4_500.0) * 18.0) : 0)
        let coffee: HoyiMessage = extracting
            ? .extraction(ExtractionTelemetry(
                slotOrPhase: Self.manualLeverSlot,
                elapsedSeconds: Int(elapsedMs / 1_000),
                pressureTenthsBar: min(max(Int(manualLeverPressureTenths), 0), 120),
                totalWaterTenthsMl: min(max(Int(manualLeverWaterTenths), 0), 65_535),
                brewTemperatureHundredthsC: tempHundredths,
                flowTenthsMlPerSecond: flowTenths,
                statusBits: 0x40,
                manualStageRaw: opening,
                raw: Self.emptyFrame
            ))
            : .idle(makeIdleTelemetry())
        let weight = extracting ? Int(manualLeverWeightHundredths) : idleWeightHundredths
        return buildSnapshot(now: now, coffee: coffee, weightHundredths: weight, flowHundredths: instantScaleFlowHg)
    }

    private func makeIdleTelemetry() -> IdleTelemetry {
        IdleTelemetry(
            brewTemperatureHundredthsC: brewTemperatureHundredths,
            steamTemperatureHundredthsC: 12_000,
            brewPressureTenthsBar: 0,
            steamPressureTenthsBar: 8,
            sleepStateRaw: sleeping ? 1 : 0,
            alarmBits: alarmBits,
            cupCount: settings.cupCount,
            extraSensorRaw: 0,
            raw: Self.emptyFrame
        )
    }

    private func buildSnapshot(
        now: Int64,
        coffee: HoyiMessage,
        weightHundredths: Int,
        flowHundredths: Int
    ) -> MockSnapshot {
        let coffeeReady = (coffeeState == .ready)
        let scaleCaps = scaleConnected ? mockScaleCapabilities() : nil
        let enabledBits = schedule.days.enumerated().reduce(0) { acc, pair in
            acc | (pair.element.enabled ? (0x80 >> pair.offset) : 0)
        }
        let sleepFirst = SleepPart(
            firstDaySundayIndex: 0,
            enabledBits: enabledBits,
            days: Array(schedule.days.prefix(4).map(\.time)),
            raw: Self.emptyFrame
        )
        let sleepSecond = SleepPart(
            firstDaySundayIndex: 4,
            enabledBits: nil,
            days: Array(schedule.days.dropFirst(4).map(\.time)),
            raw: Self.emptyFrame
        )
        let observation: ScaleObservation? = scaleCaps.map { caps in
            ScaleObservation(
                hundredthsGram: injectedScaleWeightHundredths ?? weightHundredths,
                hundredthsGramPerSecond: injectedScaleFlowHundredthsPerSec ?? flowHundredths,
                batteryPercent: scaleBatteryPercent,
                unitVerified: true,
                raw: Self.emptyFrame,
                evidence: .offlineCandidate,
                receivedAtMs: now
            )
        }
        let confirmedBeverage: Int? = {
            guard scaleConnected,
                  let obs = observation,
                  let baseline = confirmedTareBaselineHundredths else {
                return nil
            }
            return max(0, obs.hundredthsGram - baseline)
        }()
        return MockSnapshot(
            coffeeState: coffeeState,
            scaleState: scaleConnected ? .ready : .disconnected,
            scaleCapabilities: scaleCaps,
            coffee: coffeeReady ? coffee : nil,
            coffeeAt: coffeeReady ? now : nil,
            alarmBits: coffeeReady ? alarmBits : nil,
            alarmAt: coffeeReady ? now : nil,
            settings: coffeeReady ? settings : nil,
            settingsAt: coffeeReady ? now : nil,
            sleepFirstAt: coffeeReady ? now : nil,
            sleepSecondAt: coffeeReady ? now : nil,
            sleepFirst: coffeeReady ? sleepFirst : nil,
            sleepSecond: coffeeReady ? sleepSecond : nil,
            scaleObservation: observation,
            message: noticeMessage,
            coffeeFailure: coffeeFailure,
            scaleEpoch: scaleEpoch,
            confirmedBeverageHundredthsGram: confirmedBeverage
        )
    }
}

/// Unique sendable ownership token for `MockExtractionScenario`.
public struct MockScenarioOwner: Hashable, Sendable {
    public let id: UUID

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

public enum MockScenarioError: Error, Equatable, Sendable, CustomStringConvertible {
    case unavailableInRealBuild
    case clockNotOwned
    case hubPresent
    case ownerAlreadyInstalled
    case ownerMismatchOrNotInstalled
    case negativeTimestamp
    case coffeeNotReady
    case staleStartCompletion
    case staleStopCompletion
    case invalidFrameType
    case nonIncreasingTimestamp
    case pendingCommandExists

    public var description: String {
        switch self {
        case .unavailableInRealBuild: return "Synthetic extraction is unavailable in a real build"
        case .clockNotOwned: return "Synthetic extraction requires its owned monotonic clock"
        case .hubPresent: return "Synthetic extraction cannot coexist with a device hub"
        case .ownerAlreadyInstalled: return "Synthetic extraction owner already installed"
        case .ownerMismatchOrNotInstalled: return "Synthetic extraction owner mismatch or not installed"
        case .negativeTimestamp: return "Synthetic extraction clock must be non-negative"
        case .coffeeNotReady: return "Coffee state must be ready"
        case .staleStartCompletion: return "Stale synthetic start completion"
        case .staleStopCompletion: return "Stale synthetic stop completion"
        case .invalidFrameType: return "Only typed machine telemetry is accepted"
        case .nonIncreasingTimestamp: return "Synthetic frame time must increase"
        case .pendingCommandExists: return "A synthetic command is already pending"
        }
    }
}

/// Opt-in synthetic input driver for `ExtractionController`. Never fabricates a device acknowledgement.
/// Isolated on `@HoyiSessionActor` alongside `ExtractionController` so `clear(owner:)` and all operations
/// execute atomically with zero cross-actor suspension windows. Contains zero CoreBluetooth/BLE transport code.
@HoyiSessionActor
public final class MockExtractionScenario {
    @HoyiSessionActor
    private final class PendingCommand {
        let id: UInt64
        let beforeDispatch: (() -> Bool)?
        let done: (GattOperationResult) -> Void

        init(id: UInt64, beforeDispatch: (() -> Bool)?, done: @escaping (GattOperationResult) -> Void) {
            self.id = id
            self.beforeDispatch = beforeDispatch
            self.done = done
        }
    }

    @HoyiSessionActor
    private final class SyntheticCoffeeControl: CoffeeControl {
        var coffeeState: DeviceState = .ready
        var approved: StartParameters?
        var pendingStart: PendingCommand?
        var pendingStop: PendingCommand?
        var nextRequestId: UInt64 = 0

        var ready: Bool { coffeeState == .ready }

        func prepareStart(
            _ parameters: StartParameters,
            allowThermalLeadStart: Bool,
            allowTareIdleJitter: Bool
        ) -> Bool {
            guard ready else {
                approved = nil
                return false
            }
            approved = parameters
            return true
        }

        func startConditionsValid(_ parameters: StartParameters) -> Bool {
            ready && approved == parameters
        }

        func start(
            _ parameters: StartParameters,
            beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
            done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
        ) {
            guard startConditionsValid(parameters), pendingStart == nil else {
                done(.rejectedBeforeDispatch(reason: "synthetic start precondition rejected"))
                return
            }
            approved = nil
            nextRequestId &+= 1
            pendingStart = PendingCommand(
                id: nextRequestId,
                beforeDispatch: { (try? beforeDispatch()) ?? false },
                done: done
            )
        }

        func stop(done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
            guard pendingStop == nil else {
                done(.rejectedBeforeDispatch(reason: "synthetic stop already pending"))
                return
            }
            nextRequestId &+= 1
            pendingStop = PendingCommand(id: nextRequestId, beforeDispatch: nil, done: done)
        }
    }

    @HoyiSessionActor
    private final class SyntheticScaleControl: ScaleControl {
        var ready: Bool { false }
        var startAllowed: Bool { true }
        var capabilities: ScaleCapabilities {
            ScaleCapabilities(tare: false, validatedWeightControl: false)
        }

        func tare(
            beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
            done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
        ) {
            done(.failed(reason: "synthetic scale control is not a validated tare"))
        }
    }

    @HoyiSessionActor
    private final class SessionCore {
        let coffee = SyntheticCoffeeControl()
        let scale = SyntheticScaleControl()
        let controller: ExtractionController
        var lastFrameAt: Int64?
        var offeredFrameSerial: UInt64 = 0
        var isCleared: Bool = false

        init(clock: @escaping @Sendable () -> Int64) {
            self.controller = ExtractionController(
                coffee: coffee,
                scale: scale,
                clock: { clock() }
            )
        }
    }

    private let mockMode: Bool
    private let clockOwned: @Sendable (MockScenarioOwner) -> Bool
    private let hubAbsent: @Sendable () -> Bool
    private let clock: @Sendable () -> Int64
    private let deliverCoffeeFrame: @Sendable (HoyiMessage) -> Void
    private let deliverCoffeeState: @Sendable (DeviceState) -> Void

    private var installedOwner: MockScenarioOwner?
    private var core: SessionCore?

    public var isInstalled: Bool { installedOwner != nil }

    public nonisolated init(
        mockMode: Bool,
        clockOwned: @escaping @Sendable (MockScenarioOwner) -> Bool,
        hubAbsent: @escaping @Sendable () -> Bool,
        clock: @escaping @Sendable () -> Int64,
        deliverCoffeeFrame: @escaping @Sendable (HoyiMessage) -> Void = { _ in },
        deliverCoffeeState: @escaping @Sendable (DeviceState) -> Void = { _ in }
    ) {
        self.mockMode = mockMode
        self.clockOwned = clockOwned
        self.hubAbsent = hubAbsent
        self.clock = clock
        self.deliverCoffeeFrame = deliverCoffeeFrame
        self.deliverCoffeeState = deliverCoffeeState
    }

    private func requireAccess(owner: MockScenarioOwner) throws {
        guard mockMode else { throw MockScenarioError.unavailableInRealBuild }
        guard clockOwned(owner) else { throw MockScenarioError.clockNotOwned }
        guard hubAbsent() else { throw MockScenarioError.hubPresent }
    }

    private func requireOwner(_ owner: MockScenarioOwner) throws -> SessionCore {
        try requireAccess(owner: owner)
        guard installedOwner == owner, let core, !core.isCleared else {
            throw MockScenarioError.ownerMismatchOrNotInstalled
        }
        return core
    }

    public func install(owner: MockScenarioOwner) throws {
        try requireAccess(owner: owner)
        guard installedOwner == nil else { throw MockScenarioError.ownerAlreadyInstalled }
        guard clock() >= 0 else { throw MockScenarioError.negativeTimestamp }
        installedOwner = owner
        core = SessionCore(clock: clock)
    }

    public func clear(owner: MockScenarioOwner) throws {
        let core = try requireOwner(owner)
        // Synchronously invalidate core and drop pending commands with zero suspension points.
        core.isCleared = true
        core.coffee.approved = nil
        core.coffee.pendingStart = nil
        core.coffee.pendingStop = nil
        installedOwner = nil
        self.core = nil
    }

    public func state() throws -> ExtractionState {
        guard let core, !core.isCleared else { throw MockScenarioError.ownerMismatchOrNotInstalled }
        return core.controller.state
    }

    public func displayOutcomeWasUnknown() -> Bool {
        guard let core, !core.isCleared else { return false }
        return core.controller.displayOutcomeWasUnknown
    }

    public func stopReason() -> StopReason? {
        guard let core, !core.isCleared else { return nil }
        return core.controller.stopReason
    }

    public func preparingScale() -> Bool {
        guard let core, !core.isCleared else { return false }
        return core.controller.preparingScale
    }

    public func pendingStartId() -> UInt64? {
        guard let core, !core.isCleared else { return nil }
        return core.coffee.pendingStart?.id
    }

    public func pendingStopId() -> UInt64? {
        guard let core, !core.isCleared else { return nil }
        return core.coffee.pendingStop?.id
    }

    public func offeredFrameSerial() -> UInt64 {
        guard let core, !core.isCleared else { return 0 }
        return core.offeredFrameSerial
    }

    public func start(
        owner: MockScenarioOwner,
        parameters: StartParameters,
        targetHundredthsGram: Int,
        compensationHundredthsGram: Int,
        beforeDispatch: @escaping @Sendable () -> Bool = { true }
    ) throws -> Bool {
        let core = try requireOwner(owner)
        return core.controller.start(
            parameters: parameters,
            targetHundredthsGram: targetHundredthsGram,
            compensationHundredthsGram: compensationHundredthsGram,
            beforeDispatch: { beforeDispatch() }
        )
    }

    public func stop(owner: MockScenarioOwner) throws {
        let core = try requireOwner(owner)
        core.controller.manualStop()
    }

    public func completeStart(
        owner: MockScenarioOwner,
        requestId: UInt64,
        result: GattOperationResult
    ) throws {
        let core = try requireOwner(owner)
        guard let pending = core.coffee.pendingStart,
              pending.id == requestId,
              core.controller.state == .starting else {
            throw MockScenarioError.staleStartCompletion
        }
        core.coffee.pendingStart = nil
        let allowed = pending.beforeDispatch?() ?? true
        pending.done(allowed ? result : .cancelled(reason: "synthetic dispatch guard rejected"))
    }

    public func completeStop(
        owner: MockScenarioOwner,
        requestId: UInt64,
        result: GattOperationResult
    ) throws {
        let core = try requireOwner(owner)
        guard let pending = core.coffee.pendingStop,
              pending.id == requestId,
              core.controller.state == .stopRequested else {
            throw MockScenarioError.staleStopCompletion
        }
        core.coffee.pendingStop = nil
        pending.done(result)
    }

    public func coffeeState(owner: MockScenarioOwner, state: DeviceState) throws {
        let core = try requireOwner(owner)
        core.coffee.coffeeState = state
        deliverCoffeeState(state)
        core.controller.tick()
    }

    /// A tick without an offer has no telemetry or series side effect.
    public func tick(owner: MockScenarioOwner) throws {
        let core = try requireOwner(owner)
        core.controller.tick()
    }

    public func offerReadOnlySettings(owner: MockScenarioOwner, settings: CoffeeSettings) throws {
        let core = try requireOwner(owner)
        guard core.coffee.coffeeState == .ready else {
            throw MockScenarioError.coffeeNotReady
        }
        deliverCoffeeFrame(.settings(settings))
    }

    public func offerCoffeeFrame(owner: MockScenarioOwner, frame: HoyiMessage) throws {
        let core = try requireOwner(owner)
        switch frame {
        case .extraction, .idle:
            break
        case .settings, .sleepPart:
            throw MockScenarioError.invalidFrameType
        }
        let at = clock()
        guard at >= 0, core.lastFrameAt.map({ at > $0 }) ?? true else {
            throw MockScenarioError.nonIncreasingTimestamp
        }
        core.lastFrameAt = at
        // Device-initiated manual cups belong to the passive observer, not an IDLE app-command controller.
        if core.controller.state != .idle {
            core.controller.machineFrame(frame, receivedAtMs: at)
        }
        core.offeredFrameSerial &+= 1
        deliverCoffeeFrame(frame)
    }
}
