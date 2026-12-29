/// Firmware identity reported after authentication, separate from control permission.
public struct CoffeeFirmware: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func validated(major: Int, minor: Int, patch: Int) throws -> CoffeeFirmware {
        guard (0...255).contains(major), (0...15).contains(minor), (0...15).contains(patch) else {
            throw ProtocolError.invalidArgument("Firmware version components out of wire range")
        }
        return CoffeeFirmware(major: major, minor: minor, patch: patch)
    }

    private var hasValidWireComponents: Bool {
        (0...255).contains(major) && (0...15).contains(minor) && (0...15).contains(patch)
    }

    public var integerVersion: Int {
        (major << 8) | (minor << 4) | patch
    }

    public var isControlSupported: Bool {
        hasValidWireComponents && CoffeeFirmwareProfiles.permitsControl(integerVersion)
    }

    public var supportsFilterFlag: Bool {
        hasValidWireComponents && integerVersion >= CoffeeFirmwareProfiles.fw114
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}

/// Firmware profiles whose control frames have protocol evidence sufficient to enable control.
/// Membership never implies hardware acceptance.
public enum CoffeeFirmwareProfiles {
    public static let fw113 = 0x113
    public static let fw114 = 0x114
    public static let fw115 = 0x115
    public static let fw116 = 0x116

    public static let controlPermitted: Set<Int> = [fw113, fw114, fw115, fw116]

    public static func permitsControl(_ firmwareInteger: Int) -> Bool {
        controlPermitted.contains(firmwareInteger)
    }
}

public struct CoffeeSettings: Equatable, Sendable {
    public let firmwareMajor: Int
    public let firmwareMinor: Int
    public let firmwarePatch: Int
    public let flags: Int
    public let brewTemperatureC: Int
    public let brewCompensationTenthsC: Int
    public let steamTemperatureC: Int
    public let standbyMinutes: Int
    public let standbyTemperatureC: Int
    public let cupCount: Int
    public let filterFlags: Int
    public let raw: ByteFrame

    public init(
        firmwareMajor: Int,
        firmwareMinor: Int,
        firmwarePatch: Int,
        flags: Int,
        brewTemperatureC: Int,
        brewCompensationTenthsC: Int,
        steamTemperatureC: Int,
        standbyMinutes: Int,
        standbyTemperatureC: Int,
        cupCount: Int,
        filterFlags: Int,
        raw: ByteFrame
    ) {
        self.firmwareMajor = firmwareMajor
        self.firmwareMinor = firmwareMinor
        self.firmwarePatch = firmwarePatch
        self.flags = flags
        self.brewTemperatureC = brewTemperatureC
        self.brewCompensationTenthsC = brewCompensationTenthsC
        self.steamTemperatureC = steamTemperatureC
        self.standbyMinutes = standbyMinutes
        self.standbyTemperatureC = standbyTemperatureC
        self.cupCount = cupCount
        self.filterFlags = filterFlags
        self.raw = raw
    }

    public var firmwareInteger: Int { (firmwareMajor << 8) | (firmwareMinor << 4) | firmwarePatch }
    public var firmware: CoffeeFirmware { CoffeeFirmware(major: firmwareMajor, minor: firmwareMinor, patch: firmwarePatch) }
    public var leverPressureFollow: Bool { (flags & 0x80) != 0 }
    public var leverVariableFlow: Bool { (flags & 0x40) != 0 }
    public var brewHeating: Bool { (flags & 32) != 0 }
    public var steamHeating: Bool { (flags & 16) != 0 }
    public var lightEnabled: Bool { (flags & 0x08) != 0 }
    public var studioMode: Bool { (flags & 0x04) != 0 }
    public var pipedWaterSupply: Bool { (flags & 0x02) != 0 }
    public var sleepScheduleEnabled: Bool { (flags & 0x01) != 0 }
    public var filterInstalled: Bool? { firmwareInteger >= CoffeeFirmwareProfiles.fw114 ? (filterFlags & 2) != 0 : nil }
}

public struct IdleTelemetry: Equatable, Sendable {
    public let brewTemperatureHundredthsC: Int
    public let steamTemperatureHundredthsC: Int
    public let brewPressureTenthsBar: Int
    public let steamPressureTenthsBar: Int
    public let sleepStateRaw: Int
    public let alarmBits: UInt16
    public let cupCount: Int
    public let extraSensorRaw: Int
    public let raw: ByteFrame

    public init(
        brewTemperatureHundredthsC: Int,
        steamTemperatureHundredthsC: Int,
        brewPressureTenthsBar: Int,
        steamPressureTenthsBar: Int,
        sleepStateRaw: Int,
        alarmBits: UInt16,
        cupCount: Int,
        extraSensorRaw: Int,
        raw: ByteFrame
    ) {
        self.brewTemperatureHundredthsC = brewTemperatureHundredthsC
        self.steamTemperatureHundredthsC = steamTemperatureHundredthsC
        self.brewPressureTenthsBar = brewPressureTenthsBar
        self.steamPressureTenthsBar = steamPressureTenthsBar
        self.sleepStateRaw = sleepStateRaw
        self.alarmBits = alarmBits
        self.cupCount = cupCount
        self.extraSensorRaw = extraSensorRaw
        self.raw = raw
    }
}

/// Ambiguous fields retain wire names/bits; session inference belongs above this layer.
public struct ExtractionTelemetry: Equatable, Sendable {
    public let slotOrPhase: Int
    public let elapsedSeconds: Int
    public let pressureTenthsBar: Int
    public let totalWaterTenthsMl: Int
    public let brewTemperatureHundredthsC: Int
    public let flowTenthsMlPerSecond: Int
    public let statusBits: Int
    public let manualStageRaw: Int
    public let raw: ByteFrame

    public init(
        slotOrPhase: Int,
        elapsedSeconds: Int,
        pressureTenthsBar: Int,
        totalWaterTenthsMl: Int,
        brewTemperatureHundredthsC: Int,
        flowTenthsMlPerSecond: Int,
        statusBits: Int,
        manualStageRaw: Int,
        raw: ByteFrame
    ) {
        self.slotOrPhase = slotOrPhase
        self.elapsedSeconds = elapsedSeconds
        self.pressureTenthsBar = pressureTenthsBar
        self.totalWaterTenthsMl = totalWaterTenthsMl
        self.brewTemperatureHundredthsC = brewTemperatureHundredthsC
        self.flowTenthsMlPerSecond = flowTenthsMlPerSecond
        self.statusBits = statusBits
        self.manualStageRaw = manualStageRaw
        self.raw = raw
    }

    public var valveOpen: Bool { (statusBits & 64) != 0 }
    public var brewWait: Bool { (statusBits & 32) != 0 }
}

public struct SleepDay: Equatable, Hashable, Sendable {
    public let sleepHour: Int
    public let sleepMinute: Int
    public let wakeHour: Int
    public let wakeMinute: Int

    public init(sleepHour: Int, sleepMinute: Int, wakeHour: Int, wakeMinute: Int) {
        self.sleepHour = sleepHour
        self.sleepMinute = sleepMinute
        self.wakeHour = wakeHour
        self.wakeMinute = wakeMinute
    }

    public var isValidTime: Bool {
        (0...23).contains(sleepHour)
            && (0...59).contains(sleepMinute)
            && (0...23).contains(wakeHour)
            && (0...59).contains(wakeMinute)
    }
}

public struct SleepPart: Equatable, Sendable {
    public let firstDaySundayIndex: Int
    public let enabledBits: Int?
    public let days: [SleepDay]
    public let raw: ByteFrame

    public init(firstDaySundayIndex: Int, enabledBits: Int?, days: [SleepDay], raw: ByteFrame) {
        self.firstDaySundayIndex = firstDaySundayIndex
        self.enabledBits = enabledBits
        self.days = days
        self.raw = raw
    }
}

public struct WeeklySleepDay: Equatable, Hashable, Sendable {
    public let enabled: Bool
    public let time: SleepDay

    public init(enabled: Bool, time: SleepDay) {
        self.enabled = enabled
        self.time = time
    }
}

/// Sunday-first schedule. A complete readback requires both 0x83 sleep fragments (0x40 then 0x80).
public struct WeeklySleepSchedule: Equatable, Sendable {
    public let days: [WeeklySleepDay]

    public init(days: [WeeklySleepDay]) throws {
        guard days.count == 7 else {
            throw ProtocolError.invalidArgument("Weekly sleep schedule requires seven days")
        }
        guard days.allSatisfy({ $0.time.isValidTime }) else {
            throw ProtocolError.invalidArgument("Weekly sleep schedule contains an invalid time")
        }
        self.days = days
    }

    public static func fromReadback(first: SleepPart?, second: SleepPart?) -> WeeklySleepSchedule? {
        guard let first,
              let second,
              first.firstDaySundayIndex == 0,
              let enabledBits = first.enabledBits,
              first.days.count == 4,
              second.firstDaySundayIndex == 4,
              second.days.count == 3 else {
            return nil
        }
        let combined = first.days + second.days
        let mapped = combined.enumerated().map { index, time in
            WeeklySleepDay(enabled: (enabledBits & (0x80 >> index)) != 0, time: time)
        }
        return try? WeeklySleepSchedule(days: mapped)
    }
}

public enum HoyiMessage: Equatable, Sendable {
    case settings(CoffeeSettings)
    case sleepPart(SleepPart)
    case idle(IdleTelemetry)
    case extraction(ExtractionTelemetry)

    public var raw: ByteFrame {
        switch self {
        case .settings(let value): return value.raw
        case .sleepPart(let value): return value.raw
        case .idle(let value): return value.raw
        case .extraction(let value): return value.raw
        }
    }
}

public enum CoffeeAlarmSeverity: String, Sendable {
    case blocking
    case warning
}

public struct CoffeeAlarmDescriptor: Equatable, Sendable {
    public let bit: Int
    public let code: String
    public let key: String
    public let blocking: Bool
    public let severity: CoffeeAlarmSeverity
    public let messageEn: String
    public let messageZh: String

    public var mask: UInt16 { UInt16(1) << bit }
}

public struct CoffeeAlarm: Equatable, Sendable {
    public let bit: Int
    public let mask: UInt16
    public let code: String
    public let key: String
    public let blocking: Bool
    public let severity: CoffeeAlarmSeverity
    public let message: String
    public let localizedMessage: String
}

/// Single source of truth for HOYI 16-bit machine alarm metadata (0x40 idle frame b[12:13]).
/// Bits 0..13 map to C1..C14 (blocking); bit 14 (0x4000) maps to C16 (non-blocking warning);
/// bit 15 (0x8000) is an unknown high bit and conservatively blocks new control.
public enum CoffeeAlarmCatalog {
    public static let advisoryBit = 14
    public static let advisoryMask: UInt16 = UInt16(1) << advisoryBit // 0x4000
    public static let unknownHighBit = 15
    public static let unknownHighMask: UInt16 = UInt16(1) << unknownHighBit // 0x8000
    public static let wireMask: UInt16 = 0xFFFF
    public static let blockingMask: UInt16 = wireMask & ~advisoryMask // 0xBFFF

    public static let entries: [CoffeeAlarmDescriptor] = [
        CoffeeAlarmDescriptor(bit: 0, code: "C1", key: "steam_boiler_low_water", blocking: true, severity: .blocking,
                              messageEn: "Steam boiler low on water", messageZh: "蒸汽锅炉缺水"),
        CoffeeAlarmDescriptor(bit: 1, code: "C2", key: "steam_boiler_fill_timeout", blocking: true, severity: .blocking,
                              messageEn: "Steam boiler low on water (fill valve timeout)", messageZh: "蒸汽锅炉缺水（补水阀超时）"),
        CoffeeAlarmDescriptor(bit: 2, code: "C3", key: "steam_temperature_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal steam temperature", messageZh: "蒸汽温度异常"),
        CoffeeAlarmDescriptor(bit: 3, code: "C4", key: "steam_hot_water_selector_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal steam/hot water selector position", messageZh: "蒸汽/热水档位异常"),
        CoffeeAlarmDescriptor(bit: 4, code: "C5", key: "brew_temperature_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal brew temperature", messageZh: "冲泡温度异常"),
        CoffeeAlarmDescriptor(bit: 5, code: "C6", key: "brew_selector_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal brew selector position; reset the lever and restart the machine", messageZh: "冲泡档位异常；复原拨杆并重启机器"),
        CoffeeAlarmDescriptor(bit: 6, code: "C7", key: "brew_pressure_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal brew boiler pressure", messageZh: "冲泡锅炉压力异常"),
        CoffeeAlarmDescriptor(bit: 7, code: "C8", key: "flow_meter_fault", blocking: true, severity: .blocking,
                              messageEn: "Flow meter fault", messageZh: "流量计异常"),
        CoffeeAlarmDescriptor(bit: 8, code: "C9", key: "water_pump_timeout", blocking: true, severity: .blocking,
                              messageEn: "Water pump runtime exceeded", messageZh: "水泵工作超时"),
        CoffeeAlarmDescriptor(bit: 9, code: "C10", key: "inlet_pressure_low", blocking: true, severity: .blocking,
                              messageEn: "Inlet pressure too low or no water", messageZh: "进水压力过低或缺水"),
        CoffeeAlarmDescriptor(bit: 10, code: "C11", key: "water_tank_empty", blocking: true, severity: .blocking,
                              messageEn: "Water tank empty", messageZh: "水箱缺水"),
        CoffeeAlarmDescriptor(bit: 11, code: "C12", key: "coffee_puck_pressure_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal coffee puck pressure", messageZh: "粉饼压力异常"),
        CoffeeAlarmDescriptor(bit: 12, code: "C13", key: "steam_pressure_abnormal", blocking: true, severity: .blocking,
                              messageEn: "Abnormal steam pressure", messageZh: "蒸汽压力异常"),
        CoffeeAlarmDescriptor(bit: 13, code: "C14", key: "steam_hot_water_lever_triggered", blocking: true, severity: .blocking,
                              messageEn: "Steam/hot water lever accidentally triggered; return to OFF", messageZh: "蒸汽/热水拨杆误触发；推回 OFF 档"),
        CoffeeAlarmDescriptor(bit: 14, code: "C16", key: "water_tank_level_warning", blocking: false, severity: .warning,
                              messageEn: "Water tank level warning (remaining water use allowed)", messageZh: "水箱液位预警（尾水允许中）"),
        CoffeeAlarmDescriptor(bit: 15, code: "bit15", key: "unknown_alarm_bit_15", blocking: true, severity: .blocking,
                              messageEn: "Unknown alarm bit 15", messageZh: "未知告警位 15"),
    ]

    public static func descriptor(forBit bit: Int) -> CoffeeAlarmDescriptor? {
        guard (0..<entries.count).contains(bit) else { return nil }
        return entries[bit]
    }

    public static func code(forBit bit: Int) -> String {
        descriptor(forBit: bit)?.code ?? "bit\(bit)"
    }

    public static func formatHex(_ bits: UInt16) -> String {
        hexWord4(Int(bits))
    }

    public static func decode(_ bits: UInt16, rawBitsForUnknownBit: UInt16? = nil) -> [CoffeeAlarm] {
        guard bits != 0 else { return [] }
        let rawHex = formatHex(rawBitsForUnknownBit ?? bits)
        var result: [CoffeeAlarm] = []
        for desc in entries where (bits & desc.mask) != 0 {
            let en = desc.bit == unknownHighBit ? "Unknown alarm bit 15 (raw \(rawHex))" : desc.messageEn
            let zh = desc.bit == unknownHighBit ? "未知告警位 15（原始 \(rawHex)）" : desc.messageZh
            result.append(CoffeeAlarm(
                bit: desc.bit,
                mask: desc.mask,
                code: desc.code,
                key: desc.key,
                blocking: desc.blocking,
                severity: desc.severity,
                message: en,
                localizedMessage: zh
            ))
        }
        return result
    }
}

public enum CoffeeAlarmPolicy {
    public static let blockingMask: UInt16 = CoffeeAlarmCatalog.blockingMask // 0xBFFF

    public static func firstBlockingBit(for bits: UInt16) -> Int? {
        let blocking = bits & blockingMask
        return blocking == 0 ? nil : blocking.trailingZeroBitCount
    }

    public static func firstBlockingAlarm(for bits: UInt16) -> CoffeeAlarm? {
        guard let bit = firstBlockingBit(for: bits) else { return nil }
        return CoffeeAlarmCatalog.decode(UInt16(1) << bit, rawBitsForUnknownBit: bits).first
    }

    public static func isBlocking(_ bits: UInt16) -> Bool {
        (bits & blockingMask) != 0
    }

    public static func permitsNewControl(_ bits: UInt16) -> Bool {
        !isBlocking(bits)
    }
}

public enum CustomCurveStartPolicy {
    public static func permits(_ p: StartParameters) -> Bool {
        if !(75...105).contains(p.temperatureC)
            || !(2...4).contains(p.segmentCount)
            || p.slot != 7
            || !(0...127).contains(p.preinfusionSeconds)
            || !(0...254).contains(p.firstDurationSeconds)
            || (p.firstSegmentFlowMode && !p.variableFlowLogic) {
            return false
        }
        let targets = [p.target1, p.target2, p.target3, p.target4]
        let water = [p.firstFlowTenths, p.secondFlowTenths, p.thirdFlowTenths, p.fourthFlowTenths]
        if targets.contains(where: { !(0...255).contains($0) })
            || water.contains(where: { !(0...65535).contains($0) })
            || water.prefix(p.segmentCount).contains(where: { !(0...9990).contains($0) || $0 % 10 != 0 }) {
            return false
        }
        if p.variableFlowLogic {
            if p.firstDurationSeconds == 255
                || (p.firstDurationSeconds == 0 && p.firstFlowTenths == 0) {
                return false
            }
            if water.prefix(p.segmentCount).contains(where: { $0 > 9990 })
                || water.prefix(p.segmentCount).dropFirst().contains(where: { $0 == 0 }) {
                return false
            }
        } else if water.prefix(p.segmentCount).contains(where: { $0 < 10 }) {
            return false
        }
        for index in 0..<p.segmentCount {
            let flow = p.variableFlowLogic && (index > 0 || p.firstSegmentFlowMode)
            let range: ClosedRange<Int>
            if flow {
                range = 10...100
            } else if p.variableFlowLogic {
                range = 5...100
            } else if index == 0 {
                range = 5...120
            } else {
                range = 10...120
            }
            if !range.contains(targets[index]) { return false }
        }
        let assigned = water.prefix(p.segmentCount).reduce(0, +) / 10
        return (1...max(assigned, 800)).contains(p.maximumWaterMl)
    }
}

public enum CustomPressureStartPolicy {
    public static func permits(_ p: StartParameters) -> Bool {
        if p.pressureLogic || p.variableFlowLogic || p.firstSegmentFlowMode
            || p.preinfusionSeconds != 0 || p.firstDurationSeconds != 0
            || !(75...105).contains(p.temperatureC)
            || !(1...4).contains(p.segmentCount)
            || !((1...5).contains(p.slot) || p.slot == 7) {
            return false
        }
        let targets = [p.target1, p.target2, p.target3, p.target4]
        let water = [p.firstFlowTenths, p.secondFlowTenths, p.thirdFlowTenths, p.fourthFlowTenths]
        if targets.prefix(p.segmentCount).contains(where: { !(0...120).contains($0) })
            || water.prefix(p.segmentCount).contains(where: { !(10...65530).contains($0) || $0 % 10 != 0 })
            || targets.dropFirst(p.segmentCount).contains(where: { $0 != 0 })
            || water.dropFirst(p.segmentCount).contains(where: { $0 != 0 }) {
            return false
        }
        let totalMl = water.reduce(0, +) / 10
        return (1...max(totalMl, 800)).contains(p.maximumWaterMl)
    }
}

public enum CustomCurveFirmwarePolicy {
    private static let permittedFirmwares: Set<CoffeeFirmware> = [
        CoffeeFirmware(major: 1, minor: 1, patch: 3),
        CoffeeFirmware(major: 1, minor: 1, patch: 4),
        CoffeeFirmware(major: 1, minor: 1, patch: 5),
        CoffeeFirmware(major: 1, minor: 1, patch: 6),
    ]

    public static func requiresReviewedFlowProfile(_ p: StartParameters) -> Bool {
        p.variableFlowLogic && (!p.pressureLogic || p.firstSegmentFlowMode)
    }

    public static func isPressureFollow(_ p: StartParameters) -> Bool {
        p.pressureLogic && !p.variableFlowLogic
    }

    public static func permits(_ p: StartParameters, firmware: CoffeeFirmware?) -> Bool {
        if isPressureFollow(p) || requiresReviewedFlowProfile(p) {
            guard let firmware else { return false }
            return permittedFirmwares.contains(firmware)
        }
        return true
    }

    public static func permitsStoredRecipe(_ p: StartParameters, firmware: CoffeeFirmware?) -> Bool {
        guard let firmware, permittedFirmwares.contains(firmware) else { return false }
        return !isPressureFollow(p) || CustomCurveStartPolicy.permits(p)
    }
}

public enum MachineModeFirmwarePolicy {
    private static let permittedFirmwares: Set<CoffeeFirmware> = [
        CoffeeFirmware(major: 1, minor: 1, patch: 3),
        CoffeeFirmware(major: 1, minor: 1, patch: 4),
        CoffeeFirmware(major: 1, minor: 1, patch: 5),
        CoffeeFirmware(major: 1, minor: 1, patch: 6),
    ]

    public static func permits(_ change: MachineSettingChange, firmware: CoffeeFirmware?) -> Bool {
        guard case .leverMode(let pressure, let flow) = change else { return true }
        if !flow || pressure { return true }
        guard let firmware else { return false }
        return permittedFirmwares.contains(firmware)
    }
}
