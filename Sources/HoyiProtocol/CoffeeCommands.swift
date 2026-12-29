/// Integer wire units. `maximumWaterMl` is supplied by business policy, never adjusted here.
public struct StartParameters: Equatable, Hashable, Sendable {
    public var pressureLogic: Bool
    public var variableFlowLogic: Bool
    public var segmentCount: Int
    public var slot: Int
    public var temperatureC: Int
    public var maximumWaterMl: Int
    public var firstSegmentFlowMode: Bool
    public var preinfusionSeconds: Int
    public var target1: Int
    public var target2: Int
    public var target3: Int
    public var target4: Int
    public var firstFlowTenths: Int
    public var firstDurationSeconds: Int
    public var secondFlowTenths: Int
    public var thirdFlowTenths: Int
    public var fourthFlowTenths: Int

    public init(
        pressureLogic: Bool,
        variableFlowLogic: Bool,
        segmentCount: Int,
        slot: Int,
        temperatureC: Int,
        maximumWaterMl: Int,
        firstSegmentFlowMode: Bool,
        preinfusionSeconds: Int,
        target1: Int,
        target2: Int,
        target3: Int,
        target4: Int,
        firstFlowTenths: Int,
        firstDurationSeconds: Int,
        secondFlowTenths: Int,
        thirdFlowTenths: Int,
        fourthFlowTenths: Int
    ) {
        self.pressureLogic = pressureLogic
        self.variableFlowLogic = variableFlowLogic
        self.segmentCount = segmentCount
        self.slot = slot
        self.temperatureC = temperatureC
        self.maximumWaterMl = maximumWaterMl
        self.firstSegmentFlowMode = firstSegmentFlowMode
        self.preinfusionSeconds = preinfusionSeconds
        self.target1 = target1
        self.target2 = target2
        self.target3 = target3
        self.target4 = target4
        self.firstFlowTenths = firstFlowTenths
        self.firstDurationSeconds = firstDurationSeconds
        self.secondFlowTenths = secondFlowTenths
        self.thirdFlowTenths = thirdFlowTenths
        self.fourthFlowTenths = fourthFlowTenths
    }
}

public enum MachineSettingChange: Equatable, Sendable {
    public static let standbyDelays = [0, 15, 30, 60, 120]

    case runMode(studio: Bool)
    /// Physical inlet choice (opcode 0x10), never drainage control 0x12.
    case waterSupply(piped: Bool)
    case sleepScheduleEnabled(Bool)
    /// Legacy write uses 0..4 while 0x83 reports 0/15/30/60/120 minutes.
    case standbyDelay(minutes: Int, temperatureC: Int)
    /// Legacy slider is 0..100°C; opcode 0x14 carries both delay code and temperature.
    case standbyTemperature(celsius: Int, minutes: Int)
    case leverMode(pressure: Bool, flow: Bool)
    case brewTemperature(celsius: Int)
    /// Legacy picker is 0..5°C, written in tenths through opcode 0x05.
    case brewCompensation(celsius: Int)
    case steamTemperature(celsius: Int)
    case brewHeating(Bool)
    case steamHeating(Bool)
    case light(Bool)

    public func matches(_ settings: CoffeeSettings) -> Bool {
        switch self {
        case .runMode(let studio):
            return settings.studioMode == studio
        case .waterSupply(let piped):
            return settings.pipedWaterSupply == piped
        case .sleepScheduleEnabled(let enabled):
            return settings.sleepScheduleEnabled == enabled
        case .standbyDelay(let minutes, let temperatureC):
            return settings.standbyMinutes == minutes && settings.standbyTemperatureC == temperatureC
        case .standbyTemperature(let celsius, let minutes):
            return settings.standbyTemperatureC == celsius && settings.standbyMinutes == minutes
        case .leverMode(let pressure, let flow):
            return settings.leverPressureFollow == pressure && settings.leverVariableFlow == flow
        case .brewTemperature(let celsius):
            return settings.brewTemperatureC == celsius
        case .brewCompensation(let celsius):
            return settings.brewCompensationTenthsC == celsius * 10
        case .steamTemperature(let celsius):
            return settings.steamTemperatureC == celsius
        case .brewHeating(let enabled):
            return settings.brewHeating == enabled
        case .steamHeating(let enabled):
            return settings.steamHeating == enabled
        case .light(let enabled):
            return settings.lightEnabled == enabled
        }
    }

    internal func wireCode(forMinutes minutes: Int) throws -> Int {
        guard let index = Self.standbyDelays.firstIndex(of: minutes) else {
            throw ProtocolError.invalidArgument("Standby delay must be one of \(Self.standbyDelays)")
        }
        return index
    }

    public func validate() throws {
        switch self {
        case .standbyDelay(let minutes, let temperatureC):
            _ = try wireCode(forMinutes: minutes)
            guard (0...100).contains(temperatureC) else {
                throw ProtocolError.invalidArgument("Standby temperature must be 0..100°C")
            }
        case .standbyTemperature(let celsius, let minutes):
            guard (0...100).contains(celsius) else {
                throw ProtocolError.invalidArgument("Standby temperature must be 0..100°C")
            }
            _ = try wireCode(forMinutes: minutes)
        case .brewTemperature(let celsius):
            guard (75...105).contains(celsius) else {
                throw ProtocolError.invalidArgument("Brew temperature must be 75..105°C")
            }
        case .brewCompensation(let celsius):
            guard (0...5).contains(celsius) else {
                throw ProtocolError.invalidArgument("Brew compensation must be 0..5°C")
            }
        case .steamTemperature(let celsius):
            guard (110...145).contains(celsius) else {
                throw ProtocolError.invalidArgument("Steam temperature must be 110..145°C")
            }
        case .runMode, .waterSupply, .sleepScheduleEnabled, .leverMode, .brewHeating, .steamHeating, .light:
            break
        }
    }
}

public struct EncodedCommand: Equatable, Sendable, CustomStringConvertible {
    public let frame: ByteFrame
    public let sensitive: Bool

    public init(frame: ByteFrame, sensitive: Bool = false) {
        self.frame = frame
        self.sensitive = sensitive
    }

    public var description: String {
        sensitive ? "EncodedCommand([REDACTED], size=\(frame.count))" : "EncodedCommand(\(frame))"
    }
}

/// Stored lever recipe wire format (opcode 0x08). Not a readback decoder.
/// No slot or target-weight field exists; header byte 1 encodes logic bits and raw segment count.
public enum StoredLeverRecipeFormat {
    public static func candidate(_ parameters: StartParameters) throws -> ByteFrame {
        var bytes = try CoffeeCommands.start(parameters).frame.bytes
        bytes[0] = 0x08
        bytes[1] = (parameters.pressureLogic ? 0x80 : 0)
            | (parameters.variableFlowLogic ? 0x40 : 0)
            | UInt8(parameters.segmentCount)
        bytes[19] = ByteFrame.xorChecksum(bytes[0..<19])
        return ByteFrame(bytes)
    }
}

/// Narrow command encoder API: no public arbitrary opcode builder.
public enum CoffeeCommands {
    private static func checkRange(_ value: Int, maximum: Int, name: String) throws -> Int {
        guard (0...maximum).contains(value) else {
            throw ProtocolError.invalidArgument("\(name) outside wire range 0..\(maximum)")
        }
        return value
    }

    private static func command(_ values: UInt8...) -> EncodedCommand {
        EncodedCommand(frame: ByteFrame(values))
    }

    public static func start(_ parameters: StartParameters) throws -> EncodedCommand {
        guard (1...4).contains(parameters.segmentCount) else {
            throw ProtocolError.invalidArgument("segmentCount must be 1..4")
        }
        guard (1...5).contains(parameters.slot) || parameters.slot == 7 else {
            throw ProtocolError.invalidArgument("Unsupported curve slot")
        }
        _ = try checkRange(parameters.temperatureC, maximum: 255, name: "temperatureC")
        _ = try checkRange(parameters.maximumWaterMl, maximum: 65535, name: "maximumWaterMl")
        _ = try checkRange(parameters.preinfusionSeconds, maximum: 127, name: "preinfusionSeconds")
        for value in [
            parameters.target1,
            parameters.target2,
            parameters.target3,
            parameters.target4,
            parameters.firstDurationSeconds,
        ] {
            _ = try checkRange(value, maximum: 255, name: "target/time")
        }
        for value in [
            parameters.firstFlowTenths,
            parameters.secondFlowTenths,
            parameters.thirdFlowTenths,
            parameters.fourthFlowTenths,
        ] {
            _ = try checkRange(value, maximum: 65535, name: "flowTenths")
        }

        var b = [UInt8](repeating: 0, count: 20)
        func putWord(_ offset: Int, _ value: Int) {
            b[offset] = UInt8((value >> 8) & 0xFF)
            b[offset + 1] = UInt8(value & 0xFF)
        }
        b[0] = 0x02
        b[1] = (parameters.pressureLogic ? 0x80 : 0)
            | (parameters.variableFlowLogic ? 0x40 : 0)
            | UInt8((parameters.segmentCount << 3) | parameters.slot)
        b[2] = UInt8(parameters.temperatureC)
        putWord(3, parameters.maximumWaterMl)
        b[5] = (parameters.firstSegmentFlowMode ? 0x80 : 0) | UInt8(parameters.preinfusionSeconds)
        b[6] = UInt8(parameters.target1)
        b[7] = UInt8(parameters.target2)
        b[8] = UInt8(parameters.target3)
        b[9] = UInt8(parameters.target4)
        putWord(10, parameters.firstFlowTenths)
        b[12] = UInt8(parameters.firstDurationSeconds)
        putWord(13, parameters.secondFlowTenths)
        putWord(15, parameters.thirdFlowTenths)
        putWord(17, parameters.fourthFlowTenths)
        b[19] = ByteFrame.xorChecksum(b[0..<19])
        return EncodedCommand(frame: ByteFrame(b))
    }

    /// Persistent overwrite; a GATT result is not a durable-save acknowledgement.
    public static func storedLeverRecipe(_ parameters: StartParameters) throws -> EncodedCommand {
        EncodedCommand(frame: try StoredLeverRecipeFormat.candidate(parameters))
    }

    public static func stop(slot: Int) throws -> EncodedCommand {
        guard (1...5).contains(slot) || slot == 7 else {
            throw ProtocolError.invalidArgument("Unsupported stop slot")
        }
        return command(2, 0, UInt8(slot), 0, 0)
    }

    public static func brewTemperature(celsius: Int) throws -> EncodedCommand {
        try setting(.brewTemperature(celsius: celsius))
    }

    public static func brewHeating(_ enabled: Bool) -> EncodedCommand {
        command(12, 2, 0, enabled ? 1 : 0, 0)
    }

    public static func setting(_ change: MachineSettingChange) throws -> EncodedCommand {
        try change.validate()
        switch change {
        case .runMode(let studio):
            return command(15, 2, 0, studio ? 1 : 0, 0)
        case .waterSupply(let piped):
            return command(16, 2, 0, piped ? 1 : 0, 0)
        case .sleepScheduleEnabled(let enabled):
            return command(21, 2, 0, enabled ? 1 : 0, 0)
        case .standbyDelay(let minutes, let temperatureC):
            let code = try change.wireCode(forMinutes: minutes)
            return command(20, 2, UInt8(code), UInt8(temperatureC), 0)
        case .standbyTemperature(let celsius, let minutes):
            let code = try change.wireCode(forMinutes: minutes)
            return command(20, 2, UInt8(code), UInt8(celsius), 0)
        case .leverMode(let pressure, let flow):
            return command(3, 2, pressure ? 1 : 0, flow ? 1 : 0, 0)
        case .brewTemperature(let celsius):
            return command(4, 2, 0, UInt8(celsius), 0)
        case .brewCompensation(let celsius):
            return command(5, 2, 0, UInt8(celsius * 10), 0)
        case .steamTemperature(let celsius):
            return command(6, 2, 0, UInt8(celsius), 0)
        case .brewHeating(let enabled):
            return command(12, 2, 0, enabled ? 1 : 0, 0)
        case .steamHeating(let enabled):
            return command(13, 2, 0, enabled ? 1 : 0, 0)
        case .light(let enabled):
            return command(14, 2, 0, enabled ? 1 : 0, 0)
        }
    }

    public static func sleepNow() -> EncodedCommand {
        command(32, 1, 165, 165, 33)
    }

    /// Fixed legacy maintenance command; caller must require explicit confirmation.
    public static func cupReset() -> EncodedCommand {
        command(10, 1, 165, 165, 0)
    }

    /// Writes Monday-Thursday (19B), then Friday-Sunday (15B), whereas
    /// `WeeklySleepSchedule` and 0x83 0x40/0x80 readbacks are Sunday-first.
    public static func sleepSchedule(_ schedule: WeeklySleepSchedule) -> [EncodedCommand] {
        let chunks: [[WeeklySleepDay]] = [
            Array(schedule.days[1..<5]),
            Array(schedule.days[5..<7]) + [schedule.days[0]],
        ]
        return chunks.map { days in
            var bytes: [UInt8] = [0x09, UInt8(days.count * 4)]
            bytes.reserveCapacity(3 + days.count * 4)
            for day in days {
                bytes.append(UInt8(day.time.sleepHour) | (day.enabled ? 0x80 : 0))
                bytes.append(UInt8(day.time.sleepMinute))
                bytes.append(UInt8(day.time.wakeHour))
                bytes.append(UInt8(day.time.wakeMinute))
            }
            bytes.append(0x00)
            return EncodedCommand(frame: ByteFrame(bytes))
        }
    }

    /// Studio-mode temperature preparation; zero cancels the legacy wait.
    public static func brewWait(celsius: Int) throws -> EncodedCommand {
        guard celsius == 0 || (75...105).contains(celsius) else {
            throw ProtocolError.invalidArgument("brewWait target must be 0 or 75..105°C")
        }
        return command(17, 2, 0, UInt8(celsius), 0)
    }

    /// Six ASCII decimal digits. Password omitted from diagnostic strings and error messages.
    public static func authenticate(at time: WallClockDateTime, password: String) throws -> EncodedCommand {
        let digits = Array(password.utf8)
        guard digits.count == 6 && digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            throw ProtocolError.invalidArgument("Password must contain exactly six ASCII digits")
        }
        guard (2000...2099).contains(time.year) else {
            throw ProtocolError.invalidArgument("Authentication year must be 2000..2099")
        }
        guard time.isValidCalendarDateTime else {
            throw ProtocolError.invalidArgument("Authentication timestamp is not a valid calendar date/time")
        }
        var b: [UInt8] = [
            0x01,
            0x0C,
            UInt8(time.year - 2000),
            UInt8(time.month),
            UInt8(time.day),
            UInt8(time.hour),
            UInt8(time.minute),
            UInt8(time.second),
            digits[0] - 0x30,
            digits[1] - 0x30,
            digits[2] - 0x30,
            digits[3] - 0x30,
            digits[4] - 0x30,
            digits[5] - 0x30,
            0x00,
        ]
        b[14] = ByteFrame.xorChecksum(b[0..<14])
        return EncodedCommand(frame: ByteFrame(b, sensitive: true), sensitive: true)
    }
}

/// Document-only boundaries, deliberately without generic dispatch/encode methods.
public enum UnsupportedCommandGroup: String, CaseIterable, Sendable {
    case ota = "No recoverable hardware validation"
    case passwordChange = "No captured modification, readback, reconnect or recovery sequence"
    case leverCalibration = "Legacy encoded/write length mismatch"
    case factoryResetAndAlarmIgnore = "Opcode 0x17 conflict"
    case curveReadback = "No verified complete recipe readback or durable-save acknowledgement"
    case brewEncouragementLed = "Legacy automatic opcode 0x21; no captured execution/readback/recovery evidence"
    case otherSettings = "Outside captured safe subset"
}
