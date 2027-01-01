/// Per-stage control mode for `0x02` hot-switching while extraction is active.
/// Direct 20-byte `0x02` dispatch updates the active target without venting the
/// 3-way solenoid or zeroing pump PWM (physical hardware behavior marked pending real-device verification).
public enum HotSwitchStageMode: String, CaseIterable, Equatable, Hashable, Sendable {
    case pressureConstant = "pressure_constant"
    case pressureFollow = "pressure_follow"
    case flow = "flow"
    case bloom = "bloom"
}

/// Builds 20-byte `0x02` hot-switch `StartParameters` obeying all firmware safety invariants:
/// - Pressure stages lock `firstDurationSeconds = 254`, `segmentCount = 2`, `target1 == target2`
///   to avoid firmware 1.1.4+ exiting state 1 at `t = 1s` when `firstDurationSeconds == 0`.
/// - Flow stages lock `variableFlowLogic = true`, `firstSegmentFlowMode = true`, `segmentCount = 2`,
///   `firstDurationSeconds = 254`, `target1 == target2`.
/// - Bloom stages enter firmware state 2 (pump off, 3-way solenoid closed) via `preinfusionSeconds`
///   with `firstDurationSeconds = 0`, `target1 = 5`, `target2 = 10`, `firstFlowTenths = 10`.
/// - Every frame carries a bounded remaining safety water hard ceiling (`1...maxSafetyWaterMl`)
///   so the machine stops safely even if the App disconnects or crashes.
public enum HotSwitchFrameBuilder {
    public static let slot = 7
    public static let maxSafetyWaterMl = 500
    public static let pressureFirstDurationLock = 254
    public static let bloomBufferSeconds = 3
    public static let maxBloomWireSeconds = 127

    public static func build(
        mode: HotSwitchStageMode,
        targetTenths: Int,
        temperatureC: Int,
        remainingSafetyWaterMl: Int,
        bloomSeconds: Int = 0
    ) throws -> StartParameters {
        guard (75...105).contains(temperatureC) else {
            throw ProtocolError.invalidArgument("temperatureC outside 75..105")
        }
        guard (1...maxSafetyWaterMl).contains(remainingSafetyWaterMl) else {
            throw ProtocolError.invalidArgument("remainingSafetyWaterMl outside 1..\(maxSafetyWaterMl)")
        }
        let waterTenths = remainingSafetyWaterMl * 10

        switch mode {
        case .pressureConstant, .pressureFollow:
            guard (10...120).contains(targetTenths) else {
                throw ProtocolError.invalidArgument("Pressure hot-switch target outside 10..120 (1.0..12.0 bar)")
            }
            return StartParameters(
                pressureLogic: mode == .pressureFollow,
                variableFlowLogic: false,
                segmentCount: 2,
                slot: slot,
                temperatureC: temperatureC,
                maximumWaterMl: remainingSafetyWaterMl,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 0,
                target1: targetTenths,
                target2: targetTenths,
                target3: 0,
                target4: 0,
                firstFlowTenths: waterTenths,
                firstDurationSeconds: pressureFirstDurationLock,
                secondFlowTenths: waterTenths,
                thirdFlowTenths: 0,
                fourthFlowTenths: 0
            )

        case .flow:
            guard (10...100).contains(targetTenths) else {
                throw ProtocolError.invalidArgument("Flow hot-switch target outside 10..100 (1.0..10.0 mL/s)")
            }
            return StartParameters(
                pressureLogic: false,
                variableFlowLogic: true,
                segmentCount: 2,
                slot: slot,
                temperatureC: temperatureC,
                maximumWaterMl: remainingSafetyWaterMl,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 0,
                target1: targetTenths,
                target2: targetTenths,
                target3: 0,
                target4: 0,
                firstFlowTenths: waterTenths,
                firstDurationSeconds: pressureFirstDurationLock,
                secondFlowTenths: waterTenths,
                thirdFlowTenths: 0,
                fourthFlowTenths: 0
            )

        case .bloom:
            guard (1...120).contains(bloomSeconds) else {
                throw ProtocolError.invalidArgument("Bloom duration outside 1..120s")
            }
            let wireBloom = min(max(bloomSeconds + bloomBufferSeconds, 1), maxBloomWireSeconds)
            return StartParameters(
                pressureLogic: false,
                variableFlowLogic: false,
                segmentCount: 2,
                slot: slot,
                temperatureC: temperatureC,
                maximumWaterMl: remainingSafetyWaterMl,
                firstSegmentFlowMode: false,
                preinfusionSeconds: wireBloom,
                target1: 5,
                target2: 10,
                target3: 0,
                target4: 0,
                firstFlowTenths: 10,
                firstDurationSeconds: 0,
                secondFlowTenths: waterTenths,
                thirdFlowTenths: 0,
                fourthFlowTenths: 0
            )
        }
    }
}

/// Narrow protocol gate for mid-extraction `0x02` hot-switch frames.
public enum HotSwitchFramePolicy {
    public static func permits(_ p: StartParameters) -> Bool {
        guard p.slot == HotSwitchFrameBuilder.slot,
              p.segmentCount >= 2,
              (1...HotSwitchFrameBuilder.maxSafetyWaterMl).contains(p.maximumWaterMl),
              CustomCurveStartPolicy.permits(p) else {
            return false
        }
        if !p.variableFlowLogic && p.preinfusionSeconds > 0 {
            return p.firstDurationSeconds == 0
                && p.target1 == 5
                && p.target2 == 10
                && p.firstFlowTenths == 10
                && !p.pressureLogic
                && !p.firstSegmentFlowMode
        }
        if !p.variableFlowLogic {
            return p.firstDurationSeconds == HotSwitchFrameBuilder.pressureFirstDurationLock
                && p.target1 == p.target2
                && p.preinfusionSeconds == 0
                && !p.firstSegmentFlowMode
        }
        return p.firstSegmentFlowMode
            && p.firstDurationSeconds == HotSwitchFrameBuilder.pressureFirstDurationLock
            && p.target1 == p.target2
            && p.preinfusionSeconds == 0
    }
}
