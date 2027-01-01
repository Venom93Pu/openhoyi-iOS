import Foundation
import Testing
@testable import HoyiProtocol

@Suite("HOYI Coffee Protocol Golden Parity")
struct CoffeeProtocolGoldenTests {

    private func loadFixtureText(_ name: String, ext: String = "tsv") throws -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") else {
            throw FixtureError.missing("\(name).\(ext)")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func readLines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private func mustHex(_ hex: String) -> ByteFrame {
        guard let frame = ByteFrame(hex: hex) else {
            fatalError("Invalid hex fixture: \(hex)")
        }
        return frame
    }

    private enum FixtureError: Error {
        case missing(String)
    }

    @Test("golden.tsv decodes coffee frames to exact fields and leaves scale row unknown")
    func goldenTsvMatchesByteForByte() throws {
        let lines = readLines(try loadFixtureText("golden"))
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
        #expect(lines.count == 4)

        var coffeeCount = 0
        var scaleCount = 0

        for line in lines {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            #expect(parts.count == 3)
            let role = parts[0]
            let frame = try #require(ByteFrame(hex: parts[1]))
            let expectation = parts[2]

            if role == "coffee" {
                coffeeCount += 1
                let result = HoyiCodec.decodeLive(frame.bytes)
                switch result {
                case .valid(.settings(let settings)):
                    #expect(expectation.contains("firmware=1.1.3"))
                    #expect(settings.firmwareMajor == 1)
                    #expect(settings.firmwareMinor == 1)
                    #expect(settings.firmwarePatch == 3)
                    #expect(settings.firmwareInteger == 0x113)
                    #expect(settings.flags == 253)
                    #expect(settings.brewTemperatureC == 92)
                    #expect(settings.steamTemperatureC == 125)
                    #expect(settings.cupCount == 25)
                    #expect(settings.filterInstalled == nil)
                    #expect(settings.brewHeating)
                    #expect(settings.steamHeating)
                    #expect(settings.raw == frame)
                case .valid(.idle(let idle)):
                    #expect(expectation.contains("brewHundredthsC=9407"))
                    #expect(idle.brewTemperatureHundredthsC == 9407)
                    #expect(idle.steamTemperatureHundredthsC == 12060)
                    #expect(idle.brewPressureTenthsBar == 119)
                    #expect(idle.extraSensorRaw == 801)
                    #expect(idle.alarmBits == 0)
                    #expect(idle.cupCount == 25)
                    #expect(idle.raw == frame)
                case .valid(.extraction(let ext)):
                    #expect(expectation.contains("slotOrPhase=7"))
                    #expect(ext.slotOrPhase == 7)
                    #expect(ext.elapsedSeconds == 0)
                    #expect(ext.totalWaterTenthsMl == 5)
                    #expect(ext.brewTemperatureHundredthsC == 9249)
                    #expect(ext.flowTenthsMlPerSecond == 50)
                    #expect(ext.statusBits == 81)
                    #expect(ext.valveOpen)
                    #expect(!ext.brewWait)
                    #expect(ext.raw == frame)
                default:
                    Issue.record("Unexpected decode result for coffee golden row: \(result)")
                }
            } else if role == "scale" {
                scaleCount += 1
                // Bookoo scale decoding is added in Task 3; HoyiCodec must classify scale frames as unknown.
                let result = HoyiCodec.decodeLive(frame.bytes)
                #expect(result == .unknown(frame))
            } else {
                Issue.record("Unexpected role: \(role)")
            }
        }
        #expect(coffeeCount == 3)
        #expect(scaleCount == 1)

        // Firmware 1.1.5 retains 13-byte settings layout with filter flag support (>= 0x114).
        let fw115Frame = mustHex("830115FD5C007D0F350019026A")
        let fw115Result = HoyiCodec.decodeLive(fw115Frame.bytes)
        guard case .valid(.settings(let fw115)) = fw115Result else {
            Issue.record("Expected valid 1.1.5 settings, got \(fw115Result)")
            return
        }
        #expect(fw115.firmwareInteger == 0x115)
        #expect(fw115.firmwarePatch == 5)
        #expect(fw115.brewTemperatureC == 92)
        #expect(fw115.steamTemperatureC == 125)
        #expect(fw115.cupCount == 25)
        #expect(fw115.filterInstalled == true)
        #expect(fw115.brewHeating && fw115.steamHeating)

        // Firmware whitelist (0x113..0x116)
        for patch in 3...6 {
            let fw = CoffeeFirmware(major: 1, minor: 1, patch: patch)
            #expect(fw.isControlSupported)
            #expect(fw.supportsFilterFlag == (patch >= 4))
            #expect(fw.integerVersion == 0x110 + patch)
        }
        for (maj, min, patch) in [(1, 1, 2), (1, 1, 7), (1, 2, 0), (2, 0, 0)] {
            let fw = CoffeeFirmware(major: maj, minor: min, patch: patch)
            #expect(!fw.isControlSupported)
        }
        #expect(!CoffeeFirmware(major: 1, minor: 1, patch: 3).supportsFilterFlag)
        #expect(CoffeeFirmware(major: 1, minor: 1, patch: 4).supportsFilterFlag)

        // Alarm bit decoding inside 0x40 idle frame (b[12:13])
        var alarmBytes = mustHex("400024BF2F1C770B00000000000000190321AF").bytes
        alarmBytes[12] = 0x42
        alarmBytes[13] = 0x01
        if case .valid(.idle(let alarmIdle)) = HoyiCodec.decode(alarmBytes) {
            #expect(alarmIdle.alarmBits == 0x4201)
        } else {
            Issue.record("Expected valid idle frame for decode without checksum")
        }
        guard case .invalid = HoyiCodec.decodeLive(alarmBytes) else {
            Issue.record("Expected checksum invalid result from decodeLive for mutated idle frame")
            return
        }

        // ByteFrame defensive copy semantics
        var mutable = mustHex("830113FD5C007D0F350019006E").bytes
        let frameCopy = ByteFrame(mutable)
        mutable[0] = 0
        #expect(frameCopy.hex == "830113FD5C007D0F350019006E")

        // Truncation checks on every valid message shape
        let validHexes = [
            "830113FD5C007D0F350019006E",
            "400024BF2F1C770B00000000000000190321AF",
            "80080700000000052421325103",
            "8340FE0A00071E0A00071E0A00071E0A00071E3D",
            "83800A00071E0A00071E0A00071E10",
        ]
        for hex in validHexes {
            let full = mustHex(hex).bytes
            for n in 0..<full.count {
                let truncated = Array(full.prefix(n))
                guard case .invalid = HoyiCodec.decodeLive(truncated) else {
                    Issue.record("Expected invalid for truncated \(hex) length \(n)")
                    return
                }
            }
        }
        #expect(HoyiCodec.decodeLive(mustHex("AABBCC").bytes) == .unknown(mustHex("AABBCC")))
        #expect(HoyiCodec.decodeLive(mustHex("835500").bytes) == .unknown(mustHex("835500")))
    }

    @Test("All 32,856 notifications in notifications.tsv replay cleanly with exact counts")
    func replay32856RealMachineNotifications() throws {
        let lines = readLines(try loadFixtureText("notifications"))
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }

        var total = 0
        var coffeeTotal = 0
        var scaleTotal = 0
        var settingsCount = 0
        var sleepPartCount = 0
        var idleCount = 0
        var extractionCount = 0
        var invalidCount = 0
        var coffeeUnknownCount = 0
        var scaleUnknownCount = 0

        for line in lines {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            #expect(parts.count == 5)
            let role = parts[3]
            let frame = try #require(ByteFrame(hex: String(parts[4])))
            let result = HoyiCodec.decodeLive(frame.bytes)
            total += 1

            if role == "coffee" {
                coffeeTotal += 1
                switch result {
                case .valid(.settings): settingsCount += 1
                case .valid(.sleepPart): sleepPartCount += 1
                case .valid(.idle): idleCount += 1
                case .valid(.extraction): extractionCount += 1
                case .unknown: coffeeUnknownCount += 1
                case .invalid: invalidCount += 1
                }
            } else if role == "scale" {
                scaleTotal += 1
                switch result {
                case .unknown: scaleUnknownCount += 1
                case .invalid: invalidCount += 1
                case .valid:
                    Issue.record("Scale frame unexpectedly decoded as coffee message: \(frame.hex)")
                }
            } else {
                Issue.record("Unexpected role: \(role)")
            }
        }

        #expect(total == 32_856)
        #expect(coffeeTotal == 14_016)
        #expect(scaleTotal == 18_840)
        #expect(coffeeUnknownCount == 0)
        #expect(scaleUnknownCount == 18_840)
        #expect(invalidCount == 0)
        #expect(settingsCount + sleepPartCount + idleCount + extractionCount == 14_016)
    }

    @Test("brew_wait_wire.tsv matches CoffeeCommands.brewWait byte-for-byte and rejects invalid temps")
    func brewWaitWireParity() throws {
        let lines = readLines(try loadFixtureText("brew_wait_wire"))
        #expect(lines.first == "# brew-wait-wire-v1\tsource-sha256=b55c8b125d272fcb04e81a9b968dfa193202d94bbd1f1f245bacb33896164037")
        #expect(lines.count == 33)

        for line in lines.dropFirst() {
            let parts = line.split(separator: "\t").map(String.init)
            #expect(parts.count == 2)
            let celsius = try #require(Int(parts[0]))
            let cmd = try CoffeeCommands.brewWait(celsius: celsius)
            #expect(cmd.frame.hex == parts[1])
            #expect(!cmd.sensitive)
        }

        for invalid in [1, 74, 106, -1, 255] {
            #expect(throws: (any Error).self) {
                _ = try CoffeeCommands.brewWait(celsius: invalid)
            }
        }
    }

    @Test("cup_reset, machine_settings, sleep_schedule, auth and stored lever recipe match byte-for-byte")
    func cupResetAndSettingsWireParity() throws {
        let cupLines = readLines(try loadFixtureText("cup_reset_wire"))
        #expect(cupLines.first == "# cup-reset-wire-v1\tsource-sha256=b55c8b125d272fcb04e81a9b968dfa193202d94bbd1f1f245bacb33896164037")
        #expect(cupLines.count == 2)
        #expect(CoffeeCommands.cupReset().frame.hex == cupLines[1])
        #expect(CoffeeCommands.sleepNow().frame.hex == "2001A5A521")

        let settingLines = readLines(try loadFixtureText("machine_settings_wire"))
        #expect(settingLines.first == "# machine-setting-wire-v1\tsource-sha256=b55c8b125d272fcb04e81a9b968dfa193202d94bbd1f1f245bacb33896164037")
        #expect(settingLines.count == 594)
        let standbyDelays = [0, 15, 30, 60, 120]

        for line in settingLines.dropFirst() {
            let parts = line.split(separator: "\t").map(String.init)
            #expect(parts.count == 3)
            let kind = parts[0]
            let value = try #require(Int(parts[1]))
            let expectedHex = parts[2]
            let change: MachineSettingChange
            switch kind {
            case "brew": change = .brewTemperature(celsius: value)
            case "brew_comp": change = .brewCompensation(celsius: value / 10)
            case "steam": change = .steamTemperature(celsius: value)
            case "brew_heat": change = .brewHeating(value == 1)
            case "steam_heat": change = .steamHeating(value == 1)
            case "light": change = .light(value == 1)
            case "lever": change = .leverMode(pressure: value >= 10, flow: value % 10 == 1)
            case "standby":
                change = .standbyDelay(minutes: standbyDelays[value / 256], temperatureC: value % 256)
            case "sleep_enabled": change = .sleepScheduleEnabled(value == 1)
            case "water_supply": change = .waterSupply(piped: value == 1)
            case "run_mode": change = .runMode(studio: value == 1)
            default:
                Issue.record("Unknown setting oracle kind: \(kind)")
                return
            }
            #expect(try CoffeeCommands.setting(change).frame.hex == expectedHex)
            if kind == "standby" {
                let tempChange = MachineSettingChange.standbyTemperature(
                    celsius: value % 256,
                    minutes: standbyDelays[value / 256]
                )
                #expect(try CoffeeCommands.setting(tempChange).frame.hex == expectedHex)
            }
        }

        // Invalid setting ranges reject
        let invalidChanges: [MachineSettingChange] = [
            .standbyDelay(minutes: 45, temperatureC: 92),
            .standbyDelay(minutes: 15, temperatureC: 101),
            .standbyDelay(minutes: 15, temperatureC: 256),
            .standbyTemperature(celsius: -1, minutes: 15),
            .standbyTemperature(celsius: 101, minutes: 15),
            .standbyTemperature(celsius: 70, minutes: 45),
            .brewTemperature(celsius: 74),
            .brewTemperature(celsius: 106),
            .brewCompensation(celsius: -1),
            .brewCompensation(celsius: 6),
            .steamTemperature(celsius: 109),
            .steamTemperature(celsius: 146),
        ]
        for change in invalidChanges {
            #expect(throws: (any Error).self) {
                _ = try CoffeeCommands.setting(change)
            }
        }

        // Sleep schedule: Monday-first 19B + 15B write vs Sunday-first 20B + 15B readback
        let sleepLines = readLines(try loadFixtureText("sleep_schedule_wire"))
        #expect(sleepLines.first == "# sleep-schedule-wire-v2\tsource-sha256=38ec384065ae2b3752c8d0ff6ed84aa62bed5f2330805ea56cc75d99baae594c")
        #expect(sleepLines.count == 4)

        for line in sleepLines.dropFirst() {
            let parts = line.split(separator: "\t").map(String.init)
            #expect(parts.count == 4)
            let days: [WeeklySleepDay]
            switch parts[0] {
            case "all_enabled":
                days = (0..<7).map { _ in WeeklySleepDay(enabled: true, time: SleepDay(sleepHour: 22, sleepMinute: 15, wakeHour: 7, wakeMinute: 30)) }
            case "all_disabled":
                days = (0..<7).map { _ in WeeklySleepDay(enabled: false, time: SleepDay(sleepHour: 0, sleepMinute: 0, wakeHour: 0, wakeMinute: 0)) }
            case "distinct_days":
                days = (0..<7).map { i in
                    WeeklySleepDay(enabled: i % 2 == 1, time: SleepDay(sleepHour: i + 1, sleepMinute: i + 10, wakeHour: 12 + i, wakeMinute: 40 + i))
                }
            default:
                Issue.record("Unexpected sleep oracle case: \(parts[0])")
                return
            }
            let frames = CoffeeCommands.sleepSchedule(try WeeklySleepSchedule(days: days))
            #expect(frames.count == 2)
            #expect(frames[0].frame.count == 19)
            #expect(frames[1].frame.count == 15)
            #expect(frames[0].frame.hex == parts[2])
            #expect(frames[1].frame.hex == parts[3])
        }

        // Roundtrip simulation matching firmware 1.1.4 RAM[1..4], RAM[5,6,0] write and RAM[0..3], RAM[4..6] readback
        let distinct = try WeeklySleepSchedule(days: (0..<7).map { i in
            WeeklySleepDay(enabled: i % 2 == 0, time: SleepDay(sleepHour: i + 1, sleepMinute: i + 10, wakeHour: 12 + i, wakeMinute: 30 + i))
        })
        let written = CoffeeCommands.sleepSchedule(distinct).map { $0.frame.bytes }
        var ramEnable = Array(repeating: false, count: 7)
        var ramTime = Array(repeating: [UInt8](repeating: 0, count: 4), count: 7)
        for i in 0..<4 {
            let base = 2 + i * 4
            ramEnable[i + 1] = (written[0][base] & 0x80) != 0
            ramTime[i + 1] = [written[0][base] & 0x7F, written[0][base + 1], written[0][base + 2], written[0][base + 3]]
        }
        for i in 0..<2 {
            let base = 2 + i * 4
            ramEnable[i + 5] = (written[1][base] & 0x80) != 0
            ramTime[i + 5] = [written[1][base] & 0x7F, written[1][base + 1], written[1][base + 2], written[1][base + 3]]
        }
        ramEnable[0] = (written[1][10] & 0x80) != 0
        ramTime[0] = [written[1][10] & 0x7F, written[1][11], written[1][12], written[1][13]]

        var bits = 0
        for i in 0..<7 {
            bits = (bits | (ramEnable[i] ? 1 : 0)) << 1
        }
        var firstRaw = [UInt8](repeating: 0, count: 20)
        firstRaw[0] = 0x83
        firstRaw[1] = 0x40
        firstRaw[2] = UInt8(bits & 0xFF)
        for i in 0..<4 {
            for j in 0..<4 { firstRaw[3 + i * 4 + j] = ramTime[i][j] }
        }
        firstRaw[19] = ByteFrame.xorChecksum(firstRaw[0..<19])

        var secondRaw = [UInt8](repeating: 0, count: 15)
        secondRaw[0] = 0x83
        secondRaw[1] = 0x80
        for i in 0..<3 {
            for j in 0..<4 { secondRaw[2 + i * 4 + j] = ramTime[i + 4][j] }
        }
        secondRaw[14] = ByteFrame.xorChecksum(secondRaw[0..<14])

        guard case .valid(.sleepPart(let p1)) = HoyiCodec.decodeLive(firstRaw),
              case .valid(.sleepPart(let p2)) = HoyiCodec.decodeLive(secondRaw) else {
            Issue.record("Failed decoding reconstructed sleep readback frames")
            return
        }
        #expect(WeeklySleepSchedule.fromReadback(first: p1, second: p2) == distinct)

        // Known Sunday-first readback vector
        guard case .valid(.sleepPart(let sp1)) = HoyiCodec.decodeLive(mustHex("8340FE0A00071E0A00071E0A00071E0A00071E3D").bytes),
              case .valid(.sleepPart(let sp2)) = HoyiCodec.decodeLive(mustHex("83800A00071E0A00071E0A00071E10").bytes) else {
            Issue.record("Failed decoding known sleep readback vectors")
            return
        }
        let knownWeekly = try #require(WeeklySleepSchedule.fromReadback(first: sp1, second: sp2))
        #expect(knownWeekly.days.allSatisfy { $0.enabled && $0.time == SleepDay(sleepHour: 10, sleepMinute: 0, wakeHour: 7, wakeMinute: 30) })

        // Authentication command redaction and exact parity
        let auth = try CoffeeCommands.authenticate(
            at: WallClockDateTime(year: 2026, month: 9, day: 20, hour: 12, minute: 30, second: 5),
            password: "123456"
        )
        #expect(auth.sensitive)
        #expect(auth.frame.count == 15)
        #expect(auth.frame.hex == "010C1A09140C1E050102030405061A")
        #expect(ByteFrame.xorChecksum(auth.frame.bytes) == 0)
        #expect(!String(describing: auth).contains("123456"))
        #expect(!String(describing: auth.frame).contains("010203040506"))
        #expect(throws: (any Error).self) {
            _ = try CoffeeCommands.authenticate(
                at: WallClockDateTime(year: 2026, month: 9, day: 20, hour: 12, minute: 30, second: 5),
                password: "12abc6"
            )
        }
        #expect(throws: (any Error).self) {
            _ = try CoffeeCommands.authenticate(
                at: WallClockDateTime(year: 2026, month: 9, day: 20, hour: 12, minute: 30, second: 5),
                password: "12345"
            )
        }
        #expect(throws: (any Error).self) {
            _ = try CoffeeCommands.authenticate(
                at: WallClockDateTime(year: 2026, month: 2, day: 30, hour: 12, minute: 30, second: 5),
                password: "123456"
            )
        }

        // StoredLeverRecipeFormat (0x08) parity
        let stored = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let candidate = try CoffeeCommands.storedLeverRecipe(stored).frame
        #expect(candidate.hex == "08825C0046031E5A0000009608019000000000D8")
        #expect(ByteFrame.xorChecksum(candidate.bytes) == 0)
        var slot1Stored = stored
        slot1Stored.slot = 1
        #expect(try CoffeeCommands.storedLeverRecipe(slot1Stored).frame == candidate)
    }

    @Test("All 100 factory_wire_v1 rows and 500 factory_slot_wire_v1 rows match CoffeeCommands.start and FactoryWireProof")
    func factoryWireAndSlotWireParity() throws {
        let curvesTsv = try loadFixtureText("factory_curves_v3")
        let wireTsv = try loadFixtureText("factory_wire_v1")
        let slotWireTsv = try loadFixtureText("factory_slot_wire_v1")

        let curves = try FactoryCurveCatalog.load(tsv: curvesTsv)
        #expect(curves.count == 100)

        let proof = try FactoryWireProof.load(wireTsv: wireTsv, curves: curves, slotWireTsv: slotWireTsv)
        #expect(proof.allowedFrames().count <= 1200)

        for curve in curves {
            for scaleMode in [false, true] {
                let profile = try FactoryCurveAdapter.profile(curve, scaleConnected: scaleMode, slot: 7)
                #expect(proof.validated(profile))
                let encoded = try CoffeeCommands.start(profile.parameters).frame.hex
                #expect(encoded == proof.expected(id: curve.id, scaleConnected: scaleMode, slot: 7))

                for slot in 1...5 {
                    let slotProfile = try FactoryCurveAdapter.profile(curve, scaleConnected: scaleMode, slot: slot)
                    #expect(proof.validated(slotProfile))
                    let slotEncoded = try CoffeeCommands.start(slotProfile.parameters).frame.hex
                    #expect(slotEncoded == proof.expected(id: curve.id, scaleConnected: scaleMode, slot: slot))
                }
            }
        }

        // Tampered profile must fail proof validation
        let tampered = try FactoryCurveAdapter.profile(curves[0], scaleConnected: false, slot: 7)
        var badParams = tampered.parameters
        badParams.temperatureC += 1
        let badProfile = CurveProfile(
            id: tampered.id,
            name: tampered.name,
            endMode: tampered.endMode,
            targetHundredthsGram: tampered.targetHundredthsGram,
            parameters: badParams,
            compensationHundredthsGram: tampered.compensationHundredthsGram,
            scaleMode: tampered.scaleMode
        )
        #expect(!proof.validated(badProfile))

        // FactoryCurveCatalog must reject negative/canceling and overflowing segment flows without trapping.
        func mutateRow1(flowMl: String? = nil, seg1: String? = nil, seg2: String? = nil, seg3: String? = nil) -> String {
            var lines = curvesTsv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var fields = lines[1].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if let flowMl { fields[5] = flowMl }
            if let seg1 { fields[14] = seg1 }
            if let seg2 { fields[17] = seg2 }
            if let seg3 { fields[19] = seg3 }
            lines[1] = fields.joined(separator: "\t")
            return lines.joined(separator: "\n")
        }
        // Row 1 (factory-v3-001) has segmentCount=2, flowMl=70; -10 + 80 == 70 must still be rejected.
        #expect(throws: ProtocolError.self) {
            _ = try FactoryCurveCatalog.load(tsv: mutateRow1(flowMl: "70", seg1: "-10", seg2: "80"))
        }
        // Inactive segment out of 0...65535 must also be rejected.
        #expect(throws: ProtocolError.self) {
            _ = try FactoryCurveCatalog.load(tsv: mutateRow1(seg3: "-1"))
        }
        #expect(throws: ProtocolError.self) {
            _ = try FactoryCurveCatalog.load(tsv: mutateRow1(seg3: "65536"))
        }
        // Huge segment values must throw ProtocolError instead of crashing with integer overflow.
        let huge = String(Int.max)
        #expect(throws: ProtocolError.self) {
            _ = try FactoryCurveCatalog.load(tsv: mutateRow1(flowMl: "70", seg1: huge, seg2: huge))
        }
    }

    @Test("Exhaustive 65,536 alarm bitmasks prove only 0x0000 and 0x4000 (C16) are non-blocking")
    func all65536AlarmCombinations() {
        #expect(CoffeeAlarmPolicy.blockingMask == 0xBFFF)
        #expect(CoffeeAlarmCatalog.entries.count == 16)
        #expect(CoffeeAlarmCatalog.entries.map(\.code) == [
            "C1", "C2", "C3", "C4", "C5", "C6", "C7", "C8",
            "C9", "C10", "C11", "C12", "C13", "C14", "C16", "bit15",
        ])

        var nonBlockingMasks: [UInt16] = []
        for raw in 0...Int(UInt16.max) {
            let bits = UInt16(raw)
            let blocking = CoffeeAlarmPolicy.isBlocking(bits)
            let expectedNonBlocking = (bits == 0x0000 || bits == 0x4000)
            #expect(blocking == !expectedNonBlocking)
            #expect(CoffeeAlarmPolicy.permitsNewControl(bits) == expectedNonBlocking)
            if !blocking {
                nonBlockingMasks.append(bits)
                #expect(CoffeeAlarmPolicy.firstBlockingAlarm(for: bits) == nil)
            } else {
                let alarm = CoffeeAlarmPolicy.firstBlockingAlarm(for: bits)
                #expect(alarm != nil)
                #expect(alarm?.blocking == true)
                #expect(alarm?.bit != 14)
            }
        }
        #expect(nonBlockingMasks == [0x0000, 0x4000])

        // Check specific bits and combined bit15 message formatting
        for bit in 0..<14 {
            let combined = UInt16((1 << bit) | 0x4000)
            #expect(CoffeeAlarmPolicy.firstBlockingBit(for: combined) == bit)
        }
        #expect(CoffeeAlarmPolicy.firstBlockingBit(for: 0xC000) == 15)
        let bit15Alarm = CoffeeAlarmPolicy.firstBlockingAlarm(for: 0xC000)
        #expect(bit15Alarm?.code == "bit15")
        #expect(bit15Alarm?.message == "Unknown alarm bit 15 (raw 0xC000)")
        #expect(bit15Alarm?.localizedMessage == "未知告警位 15（原始 0xC000）")
        #expect(CoffeeAlarmPolicy.firstBlockingBit(for: 0xFFFF) == 0)
        #expect(CoffeeAlarmPolicy.firstBlockingBit(for: 0xC200) == 9)

        let c16 = CoffeeAlarmCatalog.decode(0x4000)
        #expect(c16.count == 1)
        #expect(c16[0].code == "C16")
        #expect(!c16[0].blocking)
        #expect(c16[0].severity == .warning)
    }

    @Test("OutboundWritePolicy accepts valid frames, marks 0x01 sensitive, and rejects forbidden/malformed frames")
    func outboundWritePolicyRejectsForbiddenGroups() throws {
        // Forbidden opcodes, malformed lengths, bad XOR, invalid temp/slot
        let rejectedHexes = [
            "",
            "1701A5A500", // factory reset / alarm ignore conflict
            "2102000100", // brew encouragement LED
            "1802000100",
            "0B02000000",
            "0B0600010203040500",
            "0402004A00", // brew temp 74
            "0402006A00", // brew temp 106
            "0602009200", // steam temp 146
            "0502000100", // brew comp non-multiple of 10
            "0302020100", // invalid lever mode boolean
            "1402056400", // invalid standby wire code
            "1102000100", // brew wait 1
            "0200000000", // stop slot 0
            "0200060000", // stop slot 6
            "0200080000", // stop slot 8
            "0200070001", // stop trailing non-zero
            "02175B006C005A410000015E1600AA00000000DB", // bad XOR on start frame
            "02175B006C", // malformed start length
            "08825C0046031E5A0000009608019000000000D9", // bad XOR on 0x08
            "08925C0046031E5A0000009608019000000000C8", // reserved bits set in 0x08
            "090C" + String(repeating: "00", count: 16) + "00", // 0x09 19B with b[1]=0x0C != count-3
            "0910" + String(repeating: "00", count: 16) + "01", // 0x09 19B non-zero trailing byte
            "090C" + String(repeating: "00", count: 12) + "01", // 0x09 15B non-zero trailing byte
            "09109800071E00000000000000000000000000", // 0x09 sleepHour=24 (with enabled bit 0x80)
            "0910003C071E00000000000000000000000000", // 0x09 sleepMinute=60
            "09100000180000000000000000000000000000", // 0x09 wakeHour=24
            "09100000073C00000000000000000000000000", // 0x09 wakeMinute=60
            "0910183C183C00000000000000000000000000", // 0x09 24:60
            "090B" + String(repeating: "00", count: 11) + "00", // 0x09 wrong length (14B)
            "090D" + String(repeating: "00", count: 13) + "00", // 0x09 wrong length (16B)
            "0911" + String(repeating: "00", count: 17) + "00", // 0x09 wrong length (20B)
        ]
        for hex in rejectedHexes {
            let frame = mustHex(hex)
            let auth = OutboundWritePolicy.authorizeCoffeeWrite(frame)
            #expect(!auth.isAllowed, "Expected rejection for \(hex)")
        }

        // Unsupported opcode sweep
        let supportedOpcodes: Set<UInt8> = [1, 2, 3, 4, 5, 6, 8, 9, 10, 12, 13, 14, 15, 16, 17, 20, 21, 32]
        for op in 0...255 {
            let opcode = UInt8(op)
            if supportedOpcodes.contains(opcode) { continue }
            let probe = ByteFrame([opcode, 2, 0, 1, 0])
            #expect(!OutboundWritePolicy.authorizeCoffeeWrite(probe).isAllowed)
        }

        // 0x01 auth accepted and marked sensitive = true
        let authCmd = try CoffeeCommands.authenticate(
            at: WallClockDateTime(year: 2026, month: 10, day: 1, hour: 12, minute: 34, second: 56),
            password: "123456"
        )
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(authCmd.frame) == .allowed(sensitive: true))

        // Damaged auth rejected without leaking payload
        var badAuthBytes = authCmd.frame.bytes
        badAuthBytes[14] ^= 1
        let badAuthResult = OutboundWritePolicy.authorizeCoffeeWrite(ByteFrame(badAuthBytes))
        #expect(!badAuthResult.isAllowed)
        #expect(!String(describing: badAuthResult).contains("010203040506"))

        // Valid captured starts, stops, settings, sleep fragments, cup reset, sleepNow, brewWait, 0x08
        let validStarts = [
            "02175B006C005A410000015E1600AA00000000DA",
            "02DF5C0046001426140000A0050190008C000059",
            "02DF5C00880014231200009605019000820000AC",
            "08825C0046031E5A0000009608019000000000D8",
        ]
        for hex in validStarts {
            #expect(OutboundWritePolicy.authorizeCoffeeWrite(mustHex(hex)) == .allowed(sensitive: false))
        }
        for slot in [1, 2, 3, 4, 5, 7] {
            let stopFrame = try CoffeeCommands.stop(slot: slot).frame
            #expect(OutboundWritePolicy.authorizeCoffeeWrite(stopFrame) == .allowed(sensitive: false))
        }
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(CoffeeCommands.cupReset().frame) == .allowed(sensitive: false))
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(CoffeeCommands.sleepNow().frame) == .allowed(sensitive: false))
        for temp in [0] + Array(75...105) {
            let bw = try CoffeeCommands.brewWait(celsius: temp).frame
            #expect(OutboundWritePolicy.authorizeCoffeeWrite(bw) == .allowed(sensitive: false))
        }
        let sleepFrames = CoffeeCommands.sleepSchedule(try WeeklySleepSchedule(days: (0..<7).map { i in
            WeeklySleepDay(enabled: i % 2 == 0, time: SleepDay(sleepHour: 23, sleepMinute: 59, wakeHour: 0, wakeMinute: 0))
        }))
        for sf in sleepFrames {
            #expect(OutboundWritePolicy.authorizeCoffeeWrite(sf.frame) == .allowed(sensitive: false))
        }

        // Positive authorization across all 0x03..0x15 setting commands
        var validSettings: [MachineSettingChange] = [
            .leverMode(pressure: false, flow: false),
            .leverMode(pressure: true, flow: false),
            .leverMode(pressure: false, flow: true),
            .leverMode(pressure: true, flow: true),
            .brewTemperature(celsius: 75),
            .brewTemperature(celsius: 92),
            .brewTemperature(celsius: 105),
            .brewCompensation(celsius: 0),
            .brewCompensation(celsius: 5),
            .steamTemperature(celsius: 110),
            .steamTemperature(celsius: 125),
            .steamTemperature(celsius: 145),
            .brewHeating(false),
            .brewHeating(true),
            .steamHeating(false),
            .steamHeating(true),
            .light(false),
            .light(true),
            .runMode(studio: false),
            .runMode(studio: true),
            .waterSupply(piped: false),
            .waterSupply(piped: true),
            .sleepScheduleEnabled(false),
            .sleepScheduleEnabled(true),
        ]
        for minutes in MachineSettingChange.standbyDelays {
            validSettings.append(.standbyDelay(minutes: minutes, temperatureC: 0))
            validSettings.append(.standbyTemperature(celsius: 100, minutes: minutes))
        }
        for change in validSettings {
            let cmd = try CoffeeCommands.setting(change)
            #expect(
                OutboundWritePolicy.authorizeCoffeeWrite(cmd.frame) == .allowed(sensitive: false),
                "Expected OutboundWritePolicy to allow \(change)"
            )
        }
    }

    @Test("Start/firmware policies, JSON codecs, and v1 schema 1/2 share roundtrips match upstream rules")
    func policiesJsonAndLegacySchemaRoundtrips() throws {
        // CustomCurveStartPolicy: valid variable-flow and pressure-follow recipes
        let validFlow = StartParameters(
            pressureLogic: false, variableFlowLogic: true, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 80, firstSegmentFlowMode: true, preinfusionSeconds: 0,
            target1: 30, target2: 40, target3: 0, target4: 0,
            firstFlowTenths: 400, firstDurationSeconds: 0, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        #expect(CustomCurveStartPolicy.permits(validFlow))

        var badFlow = validFlow
        badFlow.slot = 1
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.temperatureC = 74
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.segmentCount = 1
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.variableFlowLogic = false // firstSegmentFlowMode && !variableFlowLogic
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.firstDurationSeconds = 255
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.firstDurationSeconds = 0; badFlow.firstFlowTenths = 0
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.secondFlowTenths = 0
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.firstFlowTenths = 9995
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.target1 = 9
        #expect(!CustomCurveStartPolicy.permits(badFlow))
        badFlow = validFlow; badFlow.maximumWaterMl = 801
        #expect(!CustomCurveStartPolicy.permits(badFlow))

        let validFollow = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        #expect(CustomCurveStartPolicy.permits(validFollow))

        // CustomPressureStartPolicy
        let validPressure = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 3,
            temperatureC: 91, maximumWaterMl: 108, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 90, target2: 65, target3: 0, target4: 0,
            firstFlowTenths: 350, firstDurationSeconds: 0, secondFlowTenths: 170, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        #expect(CustomPressureStartPolicy.permits(validPressure))
        var badPressure = validPressure
        badPressure.pressureLogic = true
        #expect(!CustomPressureStartPolicy.permits(badPressure))
        badPressure = validPressure; badPressure.slot = 6
        #expect(!CustomPressureStartPolicy.permits(badPressure))
        badPressure = validPressure; badPressure.preinfusionSeconds = 1
        #expect(!CustomPressureStartPolicy.permits(badPressure))
        badPressure = validPressure; badPressure.target3 = 10
        #expect(!CustomPressureStartPolicy.permits(badPressure))
        badPressure = validPressure; badPressure.firstFlowTenths = 355
        #expect(!CustomPressureStartPolicy.permits(badPressure))
        badPressure = validPressure; badPressure.maximumWaterMl = 0
        #expect(!CustomPressureStartPolicy.permits(badPressure))

        // CustomCurveFirmwarePolicy & MachineModeFirmwarePolicy
        let fw112 = CoffeeFirmware(major: 1, minor: 1, patch: 2)
        let fw113 = CoffeeFirmware(major: 1, minor: 1, patch: 3)
        let fw116 = CoffeeFirmware(major: 1, minor: 1, patch: 6)
        #expect(CustomCurveFirmwarePolicy.requiresReviewedFlowProfile(validFlow))
        #expect(!CustomCurveFirmwarePolicy.isPressureFollow(validFlow))
        #expect(CustomCurveFirmwarePolicy.isPressureFollow(validFollow))
        #expect(!CustomCurveFirmwarePolicy.permits(validFlow, firmware: nil))
        #expect(!CustomCurveFirmwarePolicy.permits(validFlow, firmware: fw112))
        #expect(CustomCurveFirmwarePolicy.permits(validFlow, firmware: fw113))
        #expect(CustomCurveFirmwarePolicy.permits(validFollow, firmware: fw116))
        #expect(!CustomCurveFirmwarePolicy.permits(validFollow, firmware: nil))
        #expect(CustomCurveFirmwarePolicy.permits(validPressure, firmware: nil))
        #expect(CustomCurveFirmwarePolicy.permitsStoredRecipe(validFollow, firmware: fw113))
        #expect(!CustomCurveFirmwarePolicy.permitsStoredRecipe(validFollow, firmware: fw112))
        var badFollow = validFollow; badFollow.slot = 1
        #expect(!CustomCurveFirmwarePolicy.permitsStoredRecipe(badFollow, firmware: fw113))

        #expect(MachineModeFirmwarePolicy.permits(.leverMode(pressure: false, flow: false), firmware: nil))
        #expect(MachineModeFirmwarePolicy.permits(.leverMode(pressure: true, flow: true), firmware: nil))
        #expect(!MachineModeFirmwarePolicy.permits(.leverMode(pressure: false, flow: true), firmware: nil))
        #expect(!MachineModeFirmwarePolicy.permits(.leverMode(pressure: false, flow: true), firmware: fw112))
        #expect(MachineModeFirmwarePolicy.permits(.leverMode(pressure: false, flow: true), firmware: fw113))
        #expect(MachineModeFirmwarePolicy.permits(.leverMode(pressure: false, flow: true), firmware: fw116))
        #expect(MachineModeFirmwarePolicy.permits(.brewTemperature(celsius: 92), firmware: nil))

        // v1 schema 1 (no limit, no config) & schema 2 (with limit, flow-raw) share + JSON fallback
        let schema1 = CustomCurveDocument(
            id: "draft-12345678-1234-1234-1234-1234567890ab",
            name: "Simple Pressure",
            temperatureC: 94,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [.init(target: 90, waterTenthsMl: 500)],
            totalWaterLimitMl: nil,
            configuration: nil
        )
        let decodedSchema1 = try CurveShareCodec.decodeSingle(try CurveShareCodec.encodeSingle(schema1))
        #expect(decodedSchema1.name == schema1.name)
        #expect(decodedSchema1.totalWaterLimitMl == nil)
        #expect(decodedSchema1.configuration == nil)
        #expect(decodedSchema1.stages == schema1.stages)
        let schema1Json = try schema1.encode()
        #expect(try CustomCurveDocument.decode(schema1Json) == schema1)
        if case .singleCurve(let fromJson) = try CurveShareCodec.decodeAnyImportInput(schema1Json) {
            #expect(fromJson == schema1)
        } else {
            Issue.record("Expected singleCurve from schema 1 JSON fallback")
        }

        let schema2Raw = CustomCurveDocument(
            id: "draft-12345678-1234-1234-1234-1234567890ac",
            name: "Raw Flow",
            temperatureC: 90,
            targetHundredthsGram: 4000,
            controlMode: .flowRaw,
            stages: [.init(target: 45, waterTenthsMl: 300), .init(target: 35, waterTenthsMl: 300)],
            totalWaterLimitMl: 90,
            configuration: nil
        )
        let decodedSchema2 = try CurveShareCodec.decodeSingle(try CurveShareCodec.encodeSingle(schema2Raw))
        #expect(decodedSchema2.controlMode == .flowRaw)
        #expect(decodedSchema2.totalWaterLimitMl == 90)
        #expect(decodedSchema2.configuration == nil)
        #expect(try CustomCurveDocument.decode(try schema2Raw.encode()) == schema2Raw)

        // CurveSequenceDocument JSON encode/decode roundtrip + decodeAnyImportInput fallback
        let seq = CurveSequenceDocument(
            id: "seq-11111111-2222-3333-4444-555555555555",
            name: "四六法 JSON",
            targetHundredthsGram: 22500,
            mode: .autoPour,
            autoPour: .init(
                pours: 5, waterPerPourMl: 45, firstPourMl: 50,
                flowTenthsMlPerSecond: 40, cycleEverySeconds: 30, firstCycleSeconds: 40,
                startTemperatureC: 93, laterTemperatureC: 88, changeAtPour: 4, doseTenthsGram: 150
            ),
            doseTenthsGram: 150,
            brewNote: "中细研磨"
        )
        let seqJson = try seq.encode()
        #expect(try CurveSequenceDocument.decode(seqJson) == seq)
        if case .sequence(let decodedSeq) = try CurveShareCodec.decodeAnyImportInput(seqJson) {
            #expect(decodedSeq == seq)
        } else {
            Issue.record("Expected sequence from JSON fallback")
        }

        // Strict JSON rejects extra keys and bool-vs-int confusion
        let extraKeyJson = schema1Json.dropLast() + ",\"extra\":1}"
        #expect(throws: CurveShareError.self) {
            _ = try CustomCurveDocument.decode(String(extraKeyJson))
        }
        let boolAsIntJson = schema1Json.replacingOccurrences(of: "\"temperatureC\":94", with: "\"temperatureC\":true")
        #expect(throws: CurveShareError.self) {
            _ = try CustomCurveDocument.decode(boolAsIntJson)
        }
    }

    @Test("CurveShareCodec roundtrips v1 single curve and v2 sequences, matches upstream vectors, and rejects 1-bit flip")
    func curveShareRoundtripAndCrcRejection() throws {
        // Cross-platform golden v1 vector from CurveShareCodecTest.kt
        let sampleFlow = CustomCurveDocument(
            id: "draft-11111111-2222-3333-4444-555555555555",
            name: "浅烘花香 · 变流渐降",
            temperatureC: 93,
            targetHundredthsGram: 3800,
            controlMode: .flow,
            stages: [
                .init(target: 30, waterTenthsMl: 150),
                .init(target: 32, waterTenthsMl: 250),
                .init(target: 24, waterTenthsMl: 250),
                .init(target: 16, waterTenthsMl: 200),
            ],
            totalWaterLimitMl: 100,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 4,
                firstDurationSeconds: 8,
                compensationHundredthsGram: -125,
                inactiveStages: []
            )
        )
        let v1Payload = try CurveShareCodec.encodeSingle(sampleFlow)
        #expect(v1Payload == "AXddDtgAZAIECP-DHgCWIAD6GAD6EADIABzmtYXng5joirHpppkgwrcg5Y-Y5rWB5riQ6ZmNnIA")

        let decodedV1 = try CurveShareCodec.decodeSingle(v1Payload)
        #expect(decodedV1.name == sampleFlow.name)
        #expect(decodedV1.temperatureC == sampleFlow.temperatureC)
        #expect(decodedV1.targetHundredthsGram == sampleFlow.targetHundredthsGram)
        #expect(decodedV1.controlMode == sampleFlow.controlMode)
        #expect(decodedV1.stages == sampleFlow.stages)
        #expect(decodedV1.totalWaterLimitMl == sampleFlow.totalWaterLimitMl)
        #expect(decodedV1.configuration == sampleFlow.configuration)

        // Include UUID roundtrip preserves exact ID
        let v1WithUuid = try CurveShareCodec.encodeSingle(sampleFlow, includeUuid: true)
        #expect(try CurveShareCodec.decodeSingle(v1WithUuid) == sampleFlow)

        // Cross-platform golden v2 Auto Pour-Over vector from CurveShareCodecTest.kt
        let autoPour = CurveSequenceDocument(
            id: "seq-11111111-2222-3333-4444-555555555555",
            name: "四六法 · 浅烘手冲",
            targetHundredthsGram: 22500,
            mode: .autoPour,
            autoPour: .init(
                pours: 5,
                waterPerPourMl: 45,
                firstPourMl: 50,
                flowTenthsMlPerSecond: 40,
                cycleEverySeconds: 30,
                firstCycleSeconds: 40,
                startTemperatureC: 93,
                laterTemperatureC: 88,
                changeAtPour: 4,
                doseTenthsGram: 150
            )
        )
        let v2Payload = try CurveShareCodec.encodeSequence(autoPour)
        #expect(v2Payload == "AgBX5AAZ5Zub5YWt5rOVIMK3IOa1heeDmOaJi-WGsgcFLTIoHihdWAQAli0K")

        let decodedV2 = try CurveShareCodec.decodeSequence(v2Payload)
        #expect(decodedV2.name == autoPour.name)
        #expect(decodedV2.targetHundredthsGram == autoPour.targetHundredthsGram)
        #expect(decodedV2.mode == .autoPour)
        #expect(decodedV2.autoPour == autoPour.autoPour)

        // Custom group v2 roundtrip
        let bloomCurve = CustomCurveDocument(
            id: "draft-11111111-2222-3333-4444-555555555556",
            name: "轻柔闷蒸",
            temperatureC: 94,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [.init(target: 30, waterTenthsMl: 200), .init(target: 30, waterTenthsMl: 200)],
            totalWaterLimitMl: 40,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [.init(target: 0, waterTenthsMl: 0), .init(target: 0, waterTenthsMl: 0)]
            )
        )
        let pourCurve = CustomCurveDocument(
            id: "draft-11111111-2222-3333-4444-555555555557",
            name: "恒流主注",
            temperatureC: 90,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [.init(target: 45, waterTenthsMl: 300), .init(target: 45, waterTenthsMl: 300)],
            totalWaterLimitMl: 60,
            configuration: bloomCurve.configuration
        )
        let group = CurveSequenceDocument(
            id: "seq-22222222-3333-4444-5555-666666666666",
            name: "两段变温编排",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: .init(
                steps: [
                    .init(sourceCurveId: "local-lib-id", stepName: "高温闷蒸", curve: bloomCurve, repeatCount: 1, restAfterSeconds: 25),
                    .init(sourceCurveId: nil, stepName: "低温分段", curve: pourCurve, repeatCount: 3, restAfterSeconds: 18),
                ],
                groupRepeatCount: 1
            )
        )
        let groupPayload = try CurveShareCodec.encodeSequence(group)
        let decodedGroup = try CurveShareCodec.decodeSequence(groupPayload)
        #expect(decodedGroup.name == group.name)
        #expect(decodedGroup.customGroup?.steps.count == 2)
        #expect(decodedGroup.customGroup?.steps[0].sourceCurveId == nil)
        #expect(decodedGroup.customGroup?.steps[1].repeatCount == 3)
        #expect(decodedGroup.customGroup?.steps[1].curve.temperatureC == 90)

        // Share URL extraction & multi-line message roundtrip
        let shareUrl = try CurveShareCodec.encodeShareUrl(sampleFlow)
        let message = CurveShareCodec.formatShareMessage(
            headerLine: "【OpenHOYI 配方】\(sampleFlow.name)",
            summaryLine: "93°C · 38g · 4段变流",
            brewNote: "推荐 18g 粉",
            footerLine: "复制整条消息打开 OpenHOYI：",
            shareUrl: shareUrl
        )
        let fromMsg = try CurveShareCodec.decodeAnyImportInput(message)
        if case .singleCurve(let msgDoc) = fromMsg {
            #expect(msgDoc.name == sampleFlow.name)
        } else {
            Issue.record("Expected singleCurve from share message")
        }
        #expect(CurveShareCodec.extractPayloadFromLink("https://example.com/openhoyi/curve/#\(v1Payload)") == nil)
        #expect(CurveShareCodec.extractPayloadFromLink("openhoyi://curve?d=\(v1Payload)") == v1Payload)

        // 1-bit flip in decoded binary must fail CRC-16/CCITT-FALSE
        var v1Bytes = try #require(CurveShareCodec.decodeBase64UrlStrictNoPadding(v1Payload))
        v1Bytes[v1Bytes.count / 2] ^= 0x01
        let flippedV1 = CurveShareCodec.encodeBase64UrlNoPadding(v1Bytes)
        #expect(throws: CurveShareError.checksumMismatch) {
            _ = try CurveShareCodec.decodeSingle(flippedV1)
        }

        var v2Bytes = try #require(CurveShareCodec.decodeBase64UrlStrictNoPadding(v2Payload))
        v2Bytes[2] ^= 0x01
        let flippedV2 = CurveShareCodec.encodeBase64UrlNoPadding(v2Bytes)
        #expect(throws: CurveShareError.checksumMismatch) {
            _ = try CurveShareCodec.decodeSequence(flippedV2)
        }

        // Future protocol version (v4) with valid CRC reports unsupportedVersion; corrupted CRC reports checksumMismatch
        var futureRaw: [UInt8] = [0x04, 0x01, 0x02, 0x03]
        let crc = CurveShareCodec.crc16(futureRaw)
        futureRaw.append(UInt8((crc >> 8) & 0xFF))
        futureRaw.append(UInt8(crc & 0xFF))
        let futurePayload = CurveShareCodec.encodeBase64UrlNoPadding(futureRaw)
        #expect(throws: CurveShareError.unsupportedVersion(found: 4, maxSupported: 3)) {
            _ = try CurveShareCodec.decodeSharePayload(futurePayload)
        }
        futureRaw[futureRaw.count - 1] ^= 0xFF
        let corruptFuture = CurveShareCodec.encodeBase64UrlNoPadding(futureRaw)
        #expect(throws: CurveShareError.checksumMismatch) {
            _ = try CurveShareCodec.decodeSharePayload(corruptFuture)
        }
    }
}
