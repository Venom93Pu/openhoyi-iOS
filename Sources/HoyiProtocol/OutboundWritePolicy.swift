public enum WriteAuthorization: Equatable, Sendable {
    case allowed(sensitive: Bool)
    case rejected(reason: String)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    public var isSensitive: Bool {
        if case .allowed(let sensitive) = self { return sensitive }
        return false
    }
}

/// Wire-format boundary for outbound HOYI coffee machine GATT writes.
/// Authentication, freshness, firmware and alarm gating live above this layer.
/// Never invents, repairs, retries, or logs payloads.
public enum OutboundWritePolicy {
    public static func authorizeCoffeeWrite(_ frame: ByteFrame) -> WriteAuthorization {
        let b = frame.bytes
        guard !b.isEmpty else {
            return .rejected(reason: "Empty outbound coffee frame")
        }

        func u(_ index: Int) -> Int { Int(b[index]) }
        func word(_ index: Int) -> Int { ByteFrame.u16BE(b, at: index) }
        func same(_ cmd: EncodedCommand) -> Bool { b == cmd.frame.bytes }

        do {
            switch b[0] {
            case 0x01:
                guard b.count == 15, b[1] == 12, (8...13).allSatisfy({ b[$0] <= 9 }) else {
                    return .rejected(reason: "Malformed authentication frame")
                }
                let time = WallClockDateTime(
                    year: 2000 + u(2),
                    month: u(3),
                    day: u(4),
                    hour: u(5),
                    minute: u(6),
                    second: u(7)
                )
                let password = String(decoding: b[8...13].map { $0 + 0x30 }, as: UTF8.self)
                let expected = try CoffeeCommands.authenticate(at: time, password: password)
                return same(expected)
                    ? .allowed(sensitive: true)
                    : .rejected(reason: "Authentication frame failed canonical verification")

            case 0x02:
                switch b.count {
                case 5:
                    let expected = try CoffeeCommands.stop(slot: u(2))
                    return same(expected)
                        ? .allowed(sensitive: false)
                        : .rejected(reason: "Malformed stop frame")
                case 20:
                    let params = StartParameters(
                        pressureLogic: (u(1) & 128) != 0,
                        variableFlowLogic: (u(1) & 64) != 0,
                        segmentCount: (u(1) >> 3) & 7,
                        slot: u(1) & 7,
                        temperatureC: u(2),
                        maximumWaterMl: word(3),
                        firstSegmentFlowMode: (u(5) & 128) != 0,
                        preinfusionSeconds: u(5) & 127,
                        target1: u(6),
                        target2: u(7),
                        target3: u(8),
                        target4: u(9),
                        firstFlowTenths: word(10),
                        firstDurationSeconds: u(12),
                        secondFlowTenths: word(13),
                        thirdFlowTenths: word(15),
                        fourthFlowTenths: word(17)
                    )
                    let expected = try CoffeeCommands.start(params)
                    return same(expected)
                        ? .allowed(sensitive: false)
                        : .rejected(reason: "Start frame failed canonical or checksum verification")
                default:
                    return .rejected(reason: "Invalid opcode 0x02 frame length")
                }

            case 0x08:
                guard b.count == 20, (u(1) & 0x30) == 0 else {
                    return .rejected(reason: "Malformed stored lever recipe frame")
                }
                let params = StartParameters(
                    pressureLogic: (u(1) & 128) != 0,
                    variableFlowLogic: (u(1) & 64) != 0,
                    segmentCount: u(1) & 15,
                    slot: 7,
                    temperatureC: u(2),
                    maximumWaterMl: word(3),
                    firstSegmentFlowMode: (u(5) & 128) != 0,
                    preinfusionSeconds: u(5) & 127,
                    target1: u(6),
                    target2: u(7),
                    target3: u(8),
                    target4: u(9),
                    firstFlowTenths: word(10),
                    firstDurationSeconds: u(12),
                    secondFlowTenths: word(13),
                    thirdFlowTenths: word(15),
                    fourthFlowTenths: word(17)
                )
                let expected = try CoffeeCommands.storedLeverRecipe(params)
                return same(expected)
                    ? .allowed(sensitive: false)
                    : .rejected(reason: "Stored lever recipe failed canonical or checksum verification")

            case 0x09:
                guard (b.count == 15 || b.count == 19),
                      u(1) == b.count - 3,
                      b[b.count - 1] == 0 else {
                    return .rejected(reason: "Malformed sleep schedule frame")
                }
                var index = 2
                while index < b.count - 1 {
                    let sleepHour = u(index) & 127
                    let sleepMinute = u(index + 1)
                    let wakeHour = u(index + 2)
                    let wakeMinute = u(index + 3)
                    guard (0...23).contains(sleepHour),
                          (0...59).contains(sleepMinute),
                          (0...23).contains(wakeHour),
                          (0...59).contains(wakeMinute) else {
                        return .rejected(reason: "Sleep schedule contains invalid time")
                    }
                    index += 4
                }
                return .allowed(sensitive: false)

            case 0x0A:
                return same(CoffeeCommands.cupReset())
                    ? .allowed(sensitive: false)
                    : .rejected(reason: "Malformed cup reset frame")

            case 0x11:
                guard b.count == 5 else {
                    return .rejected(reason: "Invalid brewWait frame length")
                }
                let expected = try CoffeeCommands.brewWait(celsius: u(3))
                return same(expected)
                    ? .allowed(sensitive: false)
                    : .rejected(reason: "Malformed brewWait frame")

            case 0x20:
                return same(CoffeeCommands.sleepNow())
                    ? .allowed(sensitive: false)
                    : .rejected(reason: "Malformed sleepNow frame")

            case 0x03, 0x04, 0x05, 0x06, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x14, 0x15:
                guard b.count == 5 else {
                    return .rejected(reason: "Invalid setting frame length for opcode \(hexByte2(b[0]))")
                }
                func strictBool(_ value: Int) throws -> Bool {
                    guard value == 0 || value == 1 else {
                        throw ProtocolError.invalidArgument("Setting boolean byte must be 0 or 1")
                    }
                    return value == 1
                }
                let change: MachineSettingChange
                switch b[0] {
                case 0x03:
                    change = .leverMode(pressure: try strictBool(u(2)), flow: try strictBool(u(3)))
                case 0x04:
                    change = .brewTemperature(celsius: u(3))
                case 0x05:
                    guard u(3) % 10 == 0 else {
                        return .rejected(reason: "Brew compensation byte must be a multiple of 10")
                    }
                    change = .brewCompensation(celsius: u(3) / 10)
                case 0x06:
                    change = .steamTemperature(celsius: u(3))
                case 0x0C:
                    change = .brewHeating(try strictBool(u(3)))
                case 0x0D:
                    change = .steamHeating(try strictBool(u(3)))
                case 0x0E:
                    change = .light(try strictBool(u(3)))
                case 0x0F:
                    change = .runMode(studio: try strictBool(u(3)))
                case 0x10:
                    change = .waterSupply(piped: try strictBool(u(3)))
                case 0x14:
                    let code = u(2)
                    guard (0..<MachineSettingChange.standbyDelays.count).contains(code) else {
                        return .rejected(reason: "Invalid standby delay wire code")
                    }
                    change = .standbyTemperature(celsius: u(3), minutes: MachineSettingChange.standbyDelays[code])
                case 0x15:
                    change = .sleepScheduleEnabled(try strictBool(u(3)))
                default:
                    return .rejected(reason: "Unsupported opcode \(hexByte2(b[0]))")
                }
                let expected = try CoffeeCommands.setting(change)
                return same(expected)
                    ? .allowed(sensitive: false)
                    : .rejected(reason: "Setting frame failed canonical verification")

            default:
                return .rejected(reason: "Unsupported opcode \(hexByte2(b[0]))")
            }
        } catch let error as ProtocolError {
            return .rejected(reason: error.description)
        } catch {
            return .rejected(reason: "Rejected malformed coffee frame")
        }
    }
}
