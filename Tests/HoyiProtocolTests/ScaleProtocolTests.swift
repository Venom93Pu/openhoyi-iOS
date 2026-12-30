import Foundation
import Testing
@testable import HoyiProtocol

@Suite("Scale Protocols, Classifiers, and Reading Policy")
struct ScaleProtocolTests {

    private func mustHex(_ hex: String) -> ByteFrame {
        guard let frame = ByteFrame(hex: hex) else {
            fatalError("Invalid hex fixture: \(hex)")
        }
        return frame
    }

    private func hexBytes(_ hex: String) -> [UInt8] {
        mustHex(hex).bytes
    }

    private func bookooFrame(
        weightSign: UInt8 = 43,
        weight: Int = 1800,
        flowSign: UInt8 = 45,
        flow: Int = 10,
        battery: UInt8 = 0
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[0] = 3
        bytes[1] = 11
        bytes[6] = weightSign
        bytes[7] = UInt8((weight >> 16) & 0xFF)
        bytes[8] = UInt8((weight >> 8) & 0xFF)
        bytes[9] = UInt8(weight & 0xFF)
        bytes[10] = flowSign
        bytes[11] = UInt8((flow >> 8) & 0xFF)
        bytes[12] = UInt8(flow & 0xFF)
        bytes[13] = battery
        bytes[19] = ByteFrame.xorChecksum(bytes[0..<19])
        return bytes
    }

    private func felicitaFrame(
        digits: String = "000000",
        sign: UInt8 = UInt8(ascii: "+"),
        unit: String = " g",
        battery: UInt8 = 137
    ) -> [UInt8] {
        [1, 2, sign]
            + Array(digits.utf8)
            + Array(unit.utf8)
            + [83, 79, 48, 34, battery, 13, 10]
    }

    private func timemoreCRC(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    private func timemoreFrame(op: UInt8, cmd: UInt8, payload: [UInt8], zeroCrc: Bool = false) -> [UInt8] {
        var bytes: [UInt8] = [
            0xA5, 0x5A, op, cmd,
            UInt8((payload.count >> 8) & 0xFF),
            UInt8(payload.count & 0xFF),
        ] + payload
        if zeroCrc {
            bytes += [0, 0]
        } else {
            let crc = timemoreCRC(bytes)
            bytes += [UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF)]
        }
        return bytes
    }

    private func timemoreWeight(
        tenths: Int32,
        flowTenths: Int16 = -123,
        timer: UInt16 = 0,
        overload: UInt8 = 0,
        zeroCrc: Bool = false
    ) -> [UInt8] {
        let w = UInt32(bitPattern: tenths)
        let f = UInt16(bitPattern: flowTenths)
        return timemoreFrame(
            op: 1,
            cmd: 1,
            payload: [
                UInt8((w >> 24) & 0xFF), UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF),
                UInt8((f >> 8) & 0xFF), UInt8(f & 0xFF),
                UInt8((timer >> 8) & 0xFF), UInt8(timer & 0xFF),
                overload,
            ],
            zeroCrc: zeroCrc
        )
    }

    private func acaiaFrame(type: UInt8, payload: [UInt8]) -> [UInt8] {
        var even = 0
        var odd = 0
        for (i, b) in payload.enumerated() {
            if i % 2 == 0 { even += Int(b) } else { odd += Int(b) }
        }
        return [0xEF, 0xDD, type] + payload + [UInt8(even & 0xFF), UInt8(odd & 0xFF)]
    }

    private func acaiaRecords(_ bodies: [[UInt8]]) -> [UInt8] {
        let joined = bodies.flatMap { $0 }
        return acaiaFrame(type: 12, payload: [UInt8(joined.count + 1)] + joined)
    }

    private func difluidFrame(function: UInt8, cmd: UInt8, payload: [UInt8]) -> [UInt8] {
        let body: [UInt8] = [0xDF, 0xDF, function, cmd, UInt8(payload.count)] + payload
        let checksum = UInt8(body.reduce(0) { $0 + Int($1) } & 0xFF)
        return body + [checksum]
    }

    private func loadGoldenScaleHex() throws -> String {
        guard let url = Bundle.module.url(forResource: "golden", withExtension: "tsv", subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        for line in text.split(separator: "\n") where line.hasPrefix("scale\t") {
            let parts = line.split(separator: "\t")
            return String(parts[1])
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    @Test("Bookoo vector decoding, sign validation, safe init schedule, and golden fixture parity")
    func bookooVectorDecoding() throws {
        let goldenHex = try loadGoldenScaleHex()
        #expect(goldenHex == "030B000000012D007A3A2D03424600C803010084")

        let vector = hexBytes(goldenHex)
        guard case .valid(let obs) = BookooScaleProtocolAdapter.decode(vector, receivedAtMs: 42) else {
            Issue.record("Expected valid Bookoo observation")
            return
        }
        #expect(obs.hundredthsGram == -31_290)
        #expect(obs.hundredthsGramPerSecond == -834)
        #expect(obs.batteryPercent == 70)
        #expect(obs.unitVerified)
        #expect(obs.raw == ByteFrame(vector))
        #expect(BookooScaleProtocolAdapter.evidence == .verifiedTransport)
        #expect(BookooScaleProtocolAdapter.capabilities.eligibleForTargetWeight)

        // Invalid sign byte rejected.
        var badSign = vector
        badSign[6] = 0x01
        badSign[19] = ByteFrame.xorChecksum(badSign[0..<19])
        if case .invalid = BookooScaleProtocolAdapter.decode(badSign, receivedAtMs: 42) {
            // expected
        } else {
            Issue.record("Invalid Bookoo sign byte must be rejected")
        }

        // Bad XOR, truncated, and unknown headers.
        var badXor = vector
        badXor[19] ^= 1
        if case .invalid = BookooScaleProtocolAdapter.decode(badXor, receivedAtMs: 42) {} else {
            Issue.record("XOR mismatch must be invalid")
        }
        if case .invalid = BookooScaleProtocolAdapter.decode([0x03], receivedAtMs: 42) {} else {
            Issue.record("Single 0x03 byte must be invalid")
        }
        if case .unknown = BookooScaleProtocolAdapter.decode([0x01, 0x02], receivedAtMs: 42) {} else {
            Issue.record("Non-Bookoo header must be unknown")
        }

        // Battery values > 100 become nil without breaking weight or flow.
        for (raw, expected) in [(UInt8(0), Optional(0)), (100, Optional(100)), (101, nil), (255, nil)] {
            for adapter in [BookooScaleProtocolAdapter, BookooUltraLegacyScaleProtocolAdapter] as [any ScaleProtocolAdapter] {
                guard case .valid(let o) = adapter.decode(bookooFrame(battery: raw), receivedAtMs: 123) else {
                    Issue.record("Expected valid observation for \(adapter.id) battery=\(raw)")
                    continue
                }
                #expect(o.hundredthsGram == 1800)
                #expect(o.hundredthsGramPerSecond == -10)
                #expect(o.batteryPercent == expected)
            }
        }
        #expect(BookooUltraLegacyScaleProtocolAdapter.evidence == .documentedTransport)

        // Safe init schedule: exactly 3 frames at 500/1000/2000ms, never sending 03 0A 07.
        let initCmds = BookooScaleProtocolAdapter.initializationCommands
        #expect(initCmds.count == 3)
        #expect(initCmds.map(\.delayMs) == [500, 1000, 2000])
        #expect(initCmds.map(\.frame.hex) == ["030A02000308", "030A0300141E", "030A08010000"])
        #expect(initCmds.allSatisfy { !$0.frame.hex.hasPrefix("030A07") })
        #expect(BookooScaleProtocolAdapter.tareCommand?.frame.hex == "030A01000008")

        let writeService = "00000ffe-0000-1000-8000-00805f9b34fb"
        let writeChar = "0000ff12-0000-1000-8000-00805f9b34fb"
        #expect(BookooScaleProtocolAdapter.permitsWrite(serviceUUID: writeService, characteristicUUID: writeChar, bytes: hexBytes("030A01000008"), withResponse: false))
        #expect(!BookooScaleProtocolAdapter.permitsWrite(serviceUUID: writeService, characteristicUUID: writeChar, bytes: hexBytes("030A0700000E"), withResponse: true))
        #expect(!BookooScaleProtocolAdapter.permitsWrite(serviceUUID: writeService, characteristicUUID: "0000ff11-0000-1000-8000-00805f9b34fb", bytes: hexBytes("030A01000008"), withResponse: false))
    }

    @Test("Felicita 18B ASCII stream reassembly, ounce rejection, battery hysteresis, and read-only boundary")
    func felicitaStreamAndBatteryHysteresis() {
        let fZero = hexBytes("01022b303030303030206743e34f55990d0a")
        let fShot = hexBytes("01022b303033343235206743e34f55990d0a")
        let fNeg = hexBytes("01022d303030313235206743e34f55990d0a")

        // Real diagnostic split across 20B + 16B BLE notifications.
        let stream = FelicitaStreamDecoder()
        let first = stream.feed(fZero + Array(fShot.prefix(2)))
        #expect(first.count == 1)
        guard case .valid(let n0) = first[0] else { Issue.record("Expected valid zero"); return }
        #expect(n0.signedHundredths == 0)
        let second = stream.feed(Array(fShot.dropFirst(2)))
        #expect(second.count == 1)
        guard case .valid(let n1) = second[0] else { Issue.record("Expected valid shot"); return }
        #expect(n1.signedHundredths == 3425)

        // Every single split offset.
        for split in 1..<fShot.count {
            let s = FelicitaStreamDecoder()
            #expect(s.feed(Array(fShot.prefix(split))).isEmpty)
            let done = s.feed(Array(fShot.dropFirst(split)))
            #expect(done.count == 1)
            guard case .valid(let n) = done[0] else { Issue.record("Split \(split) failed"); continue }
            #expect(n.signedHundredths == 3425)
        }

        // Three frames split across 20B + 20B + 14B.
        let three = fZero + fShot + fNeg
        let out = stream.feed(Array(three[0..<20])) + stream.feed(Array(three[20..<40])) + stream.feed(Array(three[40..<three.count]))
        let weights = out.compactMap { res -> Int? in
            if case .valid(let v) = res { return v.signedHundredths }
            return nil
        }
        #expect(weights == [0, 3425, -125])

        // Battery empirical mapping (129..158 -> 0..100% in 10% buckets).
        let mapping: [(UInt8, Int?)] = [
            (0, nil), (128, nil), (129, 0), (130, 0), (131, 10), (137, 30),
            (143, 50), (153, 80), (156, 90), (157, 100), (158, 100), (159, nil), (255, nil),
        ]
        for (raw, expected) in mapping {
            guard case .valid(let n) = FelicitaNotificationCodec.decode(felicitaFrame(digits: "001800", battery: raw)) else {
                Issue.record("Battery raw=\(raw) must still decode weight")
                continue
            }
            #expect(n.signedHundredths == 1800)
            #expect(n.batteryPercent == expected)
        }

        // 1-LSB hysteresis + out-of-range clears battery without breaking weight.
        let readOnlyDecoder = FelicitaReadOnlyScaleProtocolAdapter.makeStreamDecoder()
        let seq: [(UInt8, Int?)] = [
            (158, 100), (157, 100), (158, 100), (156, 90), (157, 90), (156, 90), (158, 100),
            (128, nil), (137, 30),
        ]
        for (rawBattery, expected) in seq {
            let batch = readOnlyDecoder.feed(felicitaFrame(digits: "001800", battery: rawBattery), receivedAtMs: 100)
            guard case .valid(let obs) = batch.latest else {
                Issue.record("Out-of-range battery must not break weight")
                continue
            }
            #expect(obs.hundredthsGram == 1800)
            #expect(obs.batteryPercent == expected)
            #expect(obs.unitVerified)
        }

        // Ounce frames dropped with readingInvalidated event.
        let ozBatch = readOnlyDecoder.feed(felicitaFrame(digits: "001234", sign: UInt8(ascii: "-"), unit: "oz"), receivedAtMs: 200)
        if case .unknown = ozBatch.latest {} else { Issue.record("Ounce frame must become unknown") }
        #expect(ozBatch.events.contains(.readingInvalidated))

        // Read-only adapter enforces writeUUID == nil and softwareTare == true.
        #expect(FelicitaReadOnlyScaleProtocolAdapter.evidence == .liveReadOnly)
        #expect(FelicitaReadOnlyScaleProtocolAdapter.binding?.writeUUID == nil)
        #expect(FelicitaReadOnlyScaleProtocolAdapter.capabilities.softwareTare)
        #expect(!FelicitaReadOnlyScaleProtocolAdapter.capabilities.tare)
        #expect(FelicitaReadOnlyScaleProtocolAdapter.capabilities.readOnlyTransport)
        #expect(FelicitaReadOnlyScaleProtocolAdapter.capabilities.eligibleForTargetWeight)
        #expect(FelicitaReadOnlyScaleProtocolAdapter.tareCommand == nil)
        #expect(!FelicitaReadOnlyScaleProtocolAdapter.permitsWrite(
            serviceUUID: "0000ffe0-0000-1000-8000-00805f9b34fb",
            characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb",
            bytes: [0x54],
            withResponse: false
        ))

        // Legacy writable adapter accepts 0x54 tare on FFE1.
        #expect(FelicitaScaleProtocolAdapter.tareCommand?.frame.hex == "54")
        #expect(FelicitaScaleProtocolAdapter.permitsWrite(
            serviceUUID: "0000ffe0-0000-1000-8000-00805f9b34fb",
            characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb",
            bytes: [0x54],
            withResponse: false
        ))
    }

    @Test("Timemore DOT/BasicLink/ESP stream assembly, unit trust, manufacturer classifier, and legacy 0x10")
    func timemoreDotBasicEspAndLegacy() {
        #expect(TimemoreCodec.tare().frame.hex == "A55A030D000064D1")
        #expect(TimemoreCodec.tareEspro().frame == ByteFrame(timemoreFrame(op: 3, cmd: 0x0D, payload: [0, 0])))
        #expect(TimemoreCodec.readBattery().frame == ByteFrame(timemoreFrame(op: 2, cmd: 5, payload: [])))
        #expect(TimemoreCodec.setGrams().frame == ByteFrame(timemoreFrame(op: 3, cmd: 6, payload: [0])))
        #expect(TimemoreCodec.readUnit().frame == ByteFrame(timemoreFrame(op: 2, cmd: 6, payload: [])))

        // Real BM-ESP captures: -1.7g, 81% battery, tare ACK.
        let espWeight = hexBytes("A55A01010009FFFFFFEF00000000009343")
        guard case .valid(.weight(let w)) = TimemoreCodec.decode(espWeight) else {
            Issue.record("Expected valid BM-ESP weight"); return
        }
        #expect(w.hundredthsGram == -170 && w.flowHundredths == 0 && w.timerSeconds == 0 && !w.overloaded)
        guard case .valid(.battery(let b)) = TimemoreCodec.decode(hexBytes("A55A01050002035154DD")) else {
            Issue.record("Expected valid BM-ESP battery"); return
        }
        #expect(b.percent == 81)
        guard case .valid(.ack(let a)) = TimemoreCodec.decode(hexBytes("A55A030D0001010C64")) else {
            Issue.record("Expected valid BM-ESP tare ack"); return
        }
        #expect(a.command == 0x0D && a.success)

        // CRC-16/IBM rejected when corrupted; zero CRC exempted only on opcode 0x01.
        var badCrc = timemoreWeight(tenths: 123)
        badCrc[badCrc.count - 1] ^= 1
        if case .invalid = TimemoreCodec.decode(badCrc) {} else { Issue.record("Bad CRC must be invalid") }
        if case .valid = TimemoreCodec.decode(timemoreWeight(tenths: 123, zeroCrc: true)) {} else { Issue.record("Zero notify CRC should pass") }
        if case .invalid = TimemoreCodec.decode(timemoreFrame(op: 2, cmd: 6, payload: [0], zeroCrc: true)) {} else {
            Issue.record("Zero read CRC must be rejected")
        }

        // Stream assembly across every split + ambiguous restart recovery.
        let zeroFrame = hexBytes("A55A01010009000000000000000000F350")
        for split in 1..<zeroFrame.count {
            let s = TimemoreStreamDecoder()
            #expect(s.feed(Array(zeroFrame.prefix(split))).isEmpty)
            let out = s.feed(Array(zeroFrame.dropFirst(split)))
            #expect(out.count == 1)
            if case .valid(.weight) = out[0] {} else { Issue.record("Split \(split) failed") }
        }
        let nested = TimemoreStreamDecoder()
        #expect(nested.feed(Array(zeroFrame.prefix(7))).isEmpty)
        let restarted = nested.feed(Array(zeroFrame.prefix(7))) + nested.feed(Array(zeroFrame.dropFirst(7)))
        #expect(restarted.count == 1)
        if case .invalid = restarted[0] {} else { Issue.record("Ambiguous restart must emit invalid") }
        let afterRecovery = nested.feed(zeroFrame)
        #expect(afterRecovery.count == 1)
        if case .valid(.weight) = afterRecovery[0] {} else { Issue.record("Expected clean recovery after ambiguous restart") }

        // DOT and Basic Link require 0x06 gram confirmation before trusting weight.
        for adapter in [TimemoreDotScaleProtocolAdapter, TimemoreBasicLinkScaleProtocolAdapter] as [any ScaleProtocolAdapter] {
            #expect(adapter.capabilities.requiresUnitReadback)
            #expect(adapter.capabilities.requiresTareAck)
            #expect(adapter.binding?.subscribeTimeoutMs == 35_000)
            #expect(adapter.binding?.writeMode == .withoutResponse)
            let decoder = adapter.makeStreamDecoder()
            let pre = decoder.feed(timemoreWeight(tenths: 123), receivedAtMs: 10)
            if case .unknown = pre.latest {} else { Issue.record("\(adapter.id) must not trust weight before 0x06") }
            // ACK for setGrams is NOT unit readback.
            let ackBatch = decoder.feed(timemoreFrame(op: 3, cmd: 6, payload: [1]) + timemoreWeight(tenths: 123), receivedAtMs: 20)
            if case .unknown = ackBatch.latest {} else { Issue.record("\(adapter.id) must not treat 0x06 ACK as readback") }
            // Non-gram unit keeps trust revoked.
            let ozBatch = decoder.feed(timemoreFrame(op: 1, cmd: 6, payload: [1]) + timemoreWeight(tenths: 123), receivedAtMs: 30)
            if case .unknown = ozBatch.latest {} else { Issue.record("\(adapter.id) must reject oz unit") }
            // Gram readback unlocks weight.
            let okBatch = decoder.feed(timemoreFrame(op: 1, cmd: 6, payload: [0]) + timemoreWeight(tenths: -123), receivedAtMs: 40)
            guard case .valid(let obs) = okBatch.latest else { Issue.record("\(adapter.id) should emit valid gram weight"); continue }
            #expect(obs.hundredthsGram == -1230)
            #expect(obs.unitVerified)
            // Conflicting tare ACK (true + false) reports failure.
            let conflict = decoder.feed(
                timemoreFrame(op: 3, cmd: 0x0D, payload: [1]) + timemoreFrame(op: 3, cmd: 0x0D, payload: [0]),
                receivedAtMs: 50
            )
            #expect(conflict.events.contains(.tareAcknowledgement(false)))
            #expect(!conflict.events.contains(.tareAcknowledgement(true)))
        }

        // ESP trusts grams by default, uses 2-byte zero tare payload, 35s timeout, and still revokes on oz.
        let esp = TimemoreEspScaleProtocolAdapter
        #expect(!esp.capabilities.requiresUnitReadback)
        #expect(esp.capabilities.requiresTareAck)
        #expect(esp.binding?.subscribeTimeoutMs == 35_000)
        #expect(esp.tareCommand?.frame.bytes.count == 10)
        #expect(esp.tareCommand?.frame == TimemoreCodec.tareEspro().frame)
        let espDecoder = esp.makeStreamDecoder()
        guard case .valid(let espObs) = espDecoder.feed(espWeight, receivedAtMs: 10).latest else {
            Issue.record("ESP must trust gram weight without 0x06 readback"); return
        }
        #expect(espObs.hundredthsGram == -170)
        _ = espDecoder.feed(timemoreFrame(op: 1, cmd: 5, payload: [3, 85]), receivedAtMs: 20)
        guard case .valid(let espWithBat) = espDecoder.feed(timemoreWeight(tenths: 100), receivedAtMs: 30).latest else {
            Issue.record("ESP weight with battery failed"); return
        }
        #expect(espWithBat.batteryPercent == 85)
        let espRevoke = espDecoder.feed(timemoreFrame(op: 1, cmd: 6, payload: [1]), receivedAtMs: 40)
        #expect(espRevoke.events.contains(.readingInvalidated))
        if case .unknown = espDecoder.feed(timemoreWeight(tenths: 100), receivedAtMs: 50).latest {} else {
            Issue.record("ESP oz notification must revoke gram trust")
        }

        // 0xFFFF manufacturer data [0x01, 0x01/0x02/0x03] + FFF0 resolves renamed scales.
        let fff0 = "0000fff0-0000-1000-8000-00805f9b34fb"
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed Scale", serviceUUIDs: [fff0], timemoreManufacturerData: [0x01, 0x01]) == "timemore-dot")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed Scale", serviceUUIDs: [fff0], timemoreManufacturerData: [0x02, 0x02]) == "timemore-basic-link")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed Scale", serviceUUIDs: ["FFF0"], timemoreManufacturerData: [0x01, 0x03]) == "timemore-esp")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed Scale", serviceUUIDs: [], timemoreManufacturerData: [0x01, 0x01]) == nil)
        #expect(ScaleAdvertisementClassifier.protocolId(name: "HOYI-DOT", serviceUUIDs: [fff0], timemoreManufacturerData: [0x01, 0x01]) == nil)
        #expect(ScaleAdvertisementClassifier.protocolId(name: "TIMEMORE SCALE", serviceUUIDs: [], timemoreManufacturerData: nil) == "timemore-legacy-read-only")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "BOOKOO_SC", serviceUUIDs: []) == "bookoo")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "BOOKOO_ULTRA_FAKE", serviceUUIDs: []) == "bookoo")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "ULTRA-01", serviceUUIDs: []) == "bookoo-ultra-legacy")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "FELICITA", serviceUUIDs: []) == "felicita-ascii-legacy")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "LUNAR-123", serviceUUIDs: []) == "acaia-ap-legacy")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "PROCHBT001", serviceUUIDs: []) == "acaia-a-legacy")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Mb Ti 123", serviceUUIDs: []) == "difluid-dd-legacy")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Microbalance", serviceUUIDs: []) == "difluid-ee-legacy")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "BM-ESP-01", serviceUUIDs: []) == "timemore-esp")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Basic3 Link", serviceUUIDs: []) == "timemore-basic-link")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "DOT 123", serviceUUIDs: []) == "timemore-dot")
        #expect(ScaleAdvertisementClassifier.discoveryName(deviceName: "Old", localName: "MyScale", serviceUUIDs: [fff0], timemoreManufacturerData: [0x01, 0x03]) == "MyScale")
        #expect(ScaleAdvertisementClassifier.diagnosticSummary(deviceName: "Old", localName: "MyScale", serviceUUIDs: [fff0], timemoreManufacturerData: [0x01, 0x03], matchedProtocolId: "timemore-esp")?.contains("proto=timemore-esp") == true)
        #expect(ScaleAdvertisementClassifier.diagnosticSummary(deviceName: "Random", localName: nil, serviceUUIDs: ["00000ffe-0000-1000-8000-00805f9b34fb"], timemoreManufacturerData: nil, matchedProtocolId: nil)?.contains("uuids=00000ffe") == true)
        #expect(ScaleAdvertisementClassifier.diagnosticSummary(deviceName: "Random", localName: nil, serviceUUIDs: [], timemoreManufacturerData: nil, matchedProtocolId: nil) == nil)
        #expect(!esp.permitsWrite(serviceUUID: fff0, characteristicUUID: "0000fff2-0000-1000-8000-00805f9b34fb", bytes: TimemoreCodec.tareEspro().frame.bytes, withResponse: true))
        #expect(esp.permitsWrite(serviceUUID: fff0, characteristicUUID: "0000fff2-0000-1000-8000-00805f9b34fb", bytes: TimemoreCodec.tareEspro().frame.bytes, withResponse: false))
        #expect(!esp.permitsWrite(serviceUUID: fff0, characteristicUUID: "0000fff2-0000-1000-8000-00805f9b34fb", bytes: TimemoreCodec.setGrams().frame.bytes, withResponse: false))

        // Timemore legacy read-only 9B 0x10 frame: primary=LE32(5), secondary=LE32(1), battery==nil, unitVerified==false.
        func le32(_ v: Int32) -> [UInt8] {
            let u = UInt32(bitPattern: v)
            return [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 24) & 0xFF)]
        }
        let legacyBytes: [UInt8] = [0x10] + le32(-123_456) + le32(234_567)
        guard case .valid(let legacyObs) = TimemoreLegacyReadOnlyScaleProtocolAdapter.decode(legacyBytes, receivedAtMs: 99) else {
            Issue.record("Expected valid legacy Timemore observation"); return
        }
        #expect(legacyObs.hundredthsGram == 2_345_670)
        #expect(legacyObs.secondaryHundredthsGram == -1_234_560)
        #expect(legacyObs.batteryPercent == nil)
        #expect(!legacyObs.unitVerified)
        #expect(TimemoreLegacyReadOnlyScaleProtocolAdapter.binding?.writeUUID == nil)
        #expect(TimemoreLegacyReadOnlyScaleProtocolAdapter.capabilities.softwareTare)
        #expect(TimemoreLegacyReadOnlyScaleProtocolAdapter.capabilities.eligibleForTargetWeight)
    }

    @Test("Acaia A/AP and DiFluid EE/DD dynamic binding, unit trust, battery, and resync")
    func acaiaAndDiFluidDynamicBindingAndUnitTrust() {
        // Acaia command goldens.
        #expect(AcaiaCodec.identify(.a).frame.hex == "EFDD0B" + String(repeating: "2D", count: 15) + "683B")
        #expect(AcaiaCodec.identify(.ap).frame.hex == "EFDD0B3031323334353637383930313233349A6D")
        #expect(AcaiaCodec.subscribe(.a).frame.hex == "EFDD0C0900010102020503041506")
        #expect(AcaiaCodec.subscribe(.ap).frame.hex == "EFDD0C0900010102020103041106")
        #expect(AcaiaCodec.heartbeat().frame.hex == "EFDD0002000200")
        #expect(AcaiaCodec.getSettings().frame.hex == "EFDD06" + String(repeating: "00", count: 16) + "0000")
        #expect(AcaiaCodec.tare().frame.hex == "EFDD04" + String(repeating: "00", count: 15) + "0400")
        #expect(AcaiaCodec.tarePyxis().frame.hex == "EFDD04000000")

        // Acaia Pearl S 31B status: b[4]=0x60 -> 96%, b[6]=2(g) / 5(oz).
        let pearlSGrams = hexBytes("efdd081f600002010200000101010001000001000000020200033c002c01840301012d55")
        let pearlSOunces = hexBytes("efdd081f600005010200000101010001000001000000020200033c002c01840301012d58")
        guard case .valid(.unit(let gUnit)) = AcaiaCodec.decode(pearlSGrams) else {
            Issue.record("Expected Pearl S gram unit"); return
        }
        #expect(gUnit.unit == 2 && gUnit.batteryPercent == 96)
        guard case .valid(.unit(let ozUnit)) = AcaiaCodec.decode(pearlSOunces) else {
            Issue.record("Expected Pearl S ounce unit"); return
        }
        #expect(ozUnit.unit == 5 && ozUnit.batteryPercent == 96)

        // Status battery bit7 timer flag masked (0x80 | 96 -> 96%), 0xFF -> nil.
        guard case .valid(.unit(let masked)) = AcaiaCodec.decode(acaiaFrame(type: 8, payload: [3, UInt8(0x80 | 96), 2])) else {
            Issue.record("Expected masked battery unit"); return
        }
        #expect(masked.batteryPercent == 96)
        guard case .valid(.unit(let unknownBat)) = AcaiaCodec.decode(acaiaFrame(type: 8, payload: [3, 0xFF, 2])) else {
            Issue.record("Expected unknown battery unit"); return
        }
        #expect(unknownBat.batteryPercent == nil)

        // Acaia A stream: unit 0/2 trusts grams, unit 1/5 revokes, heartbeat 4500ms.
        let acaiaA = AcaiaLegacyScaleProtocolAdapter
        #expect(acaiaA.heartbeat?.intervalMs == 4500)
        #expect(acaiaA.binding?.serviceUUID == "00001820-0000-1000-8000-00805f9b34fb")
        let aDecoder = acaiaA.makeStreamDecoder()
        let weight123 = hexBytes("EFDD0C08053930000002004335")
        if case .unknown = aDecoder.feed(weight123, receivedAtMs: 1).latest {} else {
            Issue.record("Acaia must not trust weight before unit confirmation")
        }
        let unit0 = hexBytes("efdd080948000201000101010c4b") // legacy PROCHBT001 unit=0, bat=72%
        let confirmBatch = aDecoder.feed(unit0 + weight123, receivedAtMs: 2)
        #expect(confirmBatch.events.contains(.unitConfirmed))
        guard case .valid(let aObs) = confirmBatch.latest else { Issue.record("Expected valid Acaia weight"); return }
        #expect(aObs.hundredthsGram == 12_345 && aObs.batteryPercent == 72)
        let revokeOz = aDecoder.feed(pearlSOunces, receivedAtMs: 3)
        #expect(revokeOz.events.contains(.nonGramUnit("oz")))
        if case .unknown = aDecoder.feed(weight123, receivedAtMs: 4).latest {} else {
            Issue.record("Acaia oz must revoke gram trust")
        }
        let confirm2 = aDecoder.feed(pearlSGrams + weight123, receivedAtMs: 5)
        guard case .valid(let aObs2) = confirm2.latest else { Issue.record("Expected unit=2 recovery"); return }
        #expect(aObs2.hundredthsGram == 12_345 && aObs2.batteryPercent == 96)

        // 32-bit magnitude > 655.35g (2000.00g) valid; > 10,000,000 rejected.
        guard case .valid(.weight(let twoKg)) = AcaiaCodec.decode(acaiaRecords([[5, 0x40, 0x0D, 0x03, 0x00, 2, 0]])) else {
            Issue.record("Expected 2kg Acaia weight"); return
        }
        #expect(twoKg.hundredths == 200_000)
        if case .invalid = AcaiaCodec.decode(acaiaRecords([[5, 0x39, 0x30, 0, 1, 2, 0]])) {} else {
            Issue.record("Acaia > 10,000,000 magnitude must be rejected")
        }

        // Acaia AP binding: 49535343 service, Pyxis 6B tare, preferredMtu 247, preferWithoutResponse.
        let acaiaAP = AcaiaPearlScaleProtocolAdapter
        #expect(acaiaAP.binding?.serviceUUID == "49535343-fe7d-4ae5-8fa9-9fafd205e455")
        #expect(acaiaAP.binding?.writeUUID == "49535343-8841-43f4-a8d4-ecbe34729bb3")
        #expect(acaiaAP.binding?.notifyUUID == "49535343-1e4d-4bd9-ba61-23c647249616")
        #expect(acaiaAP.binding?.writeMode == .preferWithoutResponse)
        #expect(acaiaAP.binding?.preferredMtu == 247)
        #expect(acaiaAP.tareCommand?.frame.hex == "EFDD04000000")
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: acaiaAP.binding!.serviceUUID, characteristicUUID: acaiaAP.binding!.writeUUID!, write: false, writeWithoutResponse: true, notify: false, indicate: false),
            ScaleCharacteristicInfo(serviceUUID: acaiaAP.binding!.serviceUUID, characteristicUUID: acaiaAP.binding!.notifyUUID, write: false, writeWithoutResponse: false, notify: true, indicate: false),
        ])?.id == "acaia-ap-legacy")
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: acaiaA.binding!.serviceUUID, characteristicUUID: acaiaA.binding!.writeUUID!, write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ])?.id == "acaia-a-legacy")
        // Duplicate or ambiguous rejected.
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: acaiaA.binding!.serviceUUID, characteristicUUID: acaiaA.binding!.writeUUID!, write: true, writeWithoutResponse: false, notify: true, indicate: false),
            ScaleCharacteristicInfo(serviceUUID: acaiaA.binding!.serviceUUID, characteristicUUID: acaiaA.binding!.writeUUID!, write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ]) == nil)

        // DiFluid command goldens.
        #expect(DiFluidCodec.subscribe().frame.hex == "DFDF01000101C1")
        #expect(DiFluidCodec.setGrams().frame.hex == "DFDF01040100C4")
        #expect(DiFluidCodec.readUnit().frame.hex == "DFDF010400C3")
        #expect(DiFluidCodec.readDeviceStatus().frame.hex == "DFDF030500C6")
        #expect(DiFluidCodec.tare().frame.hex == "DFDF03020101C5")

        let dUnit = DiFluidCodec.setGrams().frame.bytes
        let dRaw12 = hexBytes("DFDF03000C000002F800000000000A27B0A8")
        let dFull13 = hexBytes("DFDF03000D000002F800000000000A27B000A9")
        let dStatus = hexBytes("DFDF030508056401000000000038")

        let eeDecoder = DiFluidScaleProtocolAdapter.makeStreamDecoder()
        // 13B self-contained gram weight decodes without prior unit readback.
        guard case .valid(let dObs1) = eeDecoder.feed(dFull13, receivedAtMs: 1).latest else {
            Issue.record("13B DiFluid frame must be self-contained"); return
        }
        #expect(dObs1.hundredthsGram == 7600 && dObs1.batteryPercent == nil)
        // 12B unitless weight requires prior gram readback.
        let unitlessBlocked = eeDecoder.feed(dRaw12, receivedAtMs: 2)
        if case .unknown = unitlessBlocked.latest {} else { Issue.record("12B DiFluid must require prior gram readback") }
        #expect(unitlessBlocked.events.contains(.readingInvalidated))
        // Status 03 05 attaches battery 100%, unit 0 unlocks 12B.
        _ = eeDecoder.feed(dStatus + dUnit, receivedAtMs: 3)
        guard case .valid(let dObs2) = eeDecoder.feed(dRaw12, receivedAtMs: 4).latest else {
            Issue.record("12B DiFluid should succeed after 01 04 unit=0"); return
        }
        #expect(dObs2.hundredthsGram == 7600 && dObs2.batteryPercent == 100)
        // 13B frame with non-zero unit revokes gram trust.
        var nonGram13 = difluidFrame(function: 3, cmd: 0, payload: [0, 0, 2, 0xF8, 0, 0, 0, 0, 0, 0, 0, 0, 1])
        let dRevoked = eeDecoder.feed(nonGram13, receivedAtMs: 5)
        if case .unknown = dRevoked.latest {} else { Issue.record("DiFluid oz must revoke trust") }
        #expect(dRevoked.events.contains(.readingInvalidated))
        nonGram13[nonGram13.count - 1] ^= 1
        let badChecksum = eeDecoder.feed(nonGram13, receivedAtMs: 6)
        if case .invalid = badChecksum.latest {} else { Issue.record("Corrupt DiFluid frame must be invalid") }
        #expect(badChecksum.events.contains(.readingInvalidated))
        if case .unknown = eeDecoder.feed(dRaw12, receivedAtMs: 7).latest {} else {
            Issue.record("Corrupt DiFluid frame must revoke unit trust for subsequent 12B frames")
        }

        // Valid outer continuation wins over nested DFDF header in payload.
        let freshZeroCheck = hexBytes("dfdf03000d00000000000000000015c2e6008b")
        let nestedOuter = difluidFrame(function: 9, cmd: 9, payload: freshZeroCheck)
        let nestedStream = DiFluidStreamDecoder()
        #expect(nestedStream.feed(Array(nestedOuter.prefix(5))).isEmpty)
        let nestedRes = nestedStream.feed(Array(nestedOuter.dropFirst(5)))
        #expect(nestedRes.count == 1)
        if case .unknown = nestedRes[0] {} else { Issue.record("Nested valid DiFluid outer frame should stay intact") }

        // DiFluid boundary resync: abandoned 6B partial followed by valid fresh frame.
        let resyncDecoder = DiFluidTiScaleProtocolAdapter.makeStreamDecoder()
        let partial = hexBytes("dfdf03020103c7dfdf03020101c5dfdf03000dff")
        let freshZero = hexBytes("dfdf03000d00000000000000000015c2e6008b")
        _ = resyncDecoder.feed(partial, receivedAtMs: 10)
        let resynced = resyncDecoder.feed(freshZero, receivedAtMs: 11)
        #expect(resynced.events.contains(.frameBoundaryResynchronized))
        guard case .valid(let zObs) = resynced.latest else { Issue.record("Expected resynced zero weight"); return }
        #expect(zObs.hundredthsGram == 0)

        // DiFluid dynamic binding resolves shared AA01 on DD service and rejects ambiguous dual services.
        let ddAdapter = DiFluidTiScaleProtocolAdapter
        let sharedEndpoint = ScaleCharacteristicInfo(
            serviceUUID: ddAdapter.binding!.serviceUUID,
            characteristicUUID: ddAdapter.binding!.notifyUUID,
            write: true, writeWithoutResponse: false, notify: true, indicate: false
        )
        let resolved = DiFluidGattBinding.resolve(adapter: DiFluidScaleProtocolAdapter, discovered: [sharedEndpoint])
        #expect(resolved?.binding?.serviceUUID == ddAdapter.binding?.serviceUUID)
        #expect(resolved?.binding?.writeUUID == ddAdapter.binding?.notifyUUID)
        #expect(resolved?.permitsWrite(serviceUUID: ddAdapter.binding!.serviceUUID, characteristicUUID: ddAdapter.binding!.notifyUUID, bytes: DiFluidCodec.tare().frame.bytes, withResponse: true) == true)
        #expect(DiFluidGattBinding.resolve(adapter: DiFluidScaleProtocolAdapter, discovered: [
            sharedEndpoint,
            ScaleCharacteristicInfo(serviceUUID: DiFluidScaleProtocolAdapter.binding!.serviceUUID, characteristicUUID: ddAdapter.binding!.notifyUUID, write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ]) == nil)
    }

    @Test("ScaleReadingPolicy bounds, Int.min safety without abs overflow, and monotonic timestamps")
    func scaleReadingPolicyEdgeCases() {
        #expect(ScaleReadingPolicy.minHundredthsGram == -50_000)
        #expect(ScaleReadingPolicy.maxHundredthsGram == 600_000)
        #expect(ScaleReadingPolicy.freshnessMs == 1_500)
        #expect(ScaleReadingPolicy.nearZeroHundredthsGram == 50)

        // Valid cup removal and inclusive boundaries.
        #expect(ScaleReadingPolicy.isValidWeight(-34_400))
        #expect(ScaleReadingPolicy.isValidWeight(-50_000))
        #expect(ScaleReadingPolicy.isValidWeight(600_000))
        #expect(ScaleReadingPolicy.isValidWeight(0))

        // Invalid spikes & Int.min / Int.max without overflow.
        #expect(!ScaleReadingPolicy.isValidWeight(-50_001))
        #expect(!ScaleReadingPolicy.isValidWeight(600_001))
        #expect(!ScaleReadingPolicy.isValidWeight(Int.min))
        #expect(!ScaleReadingPolicy.isValidWeight(Int.max))

        // Near-zero without abs overflow.
        #expect(!ScaleReadingPolicy.isNearZero(Int.min))
        #expect(!ScaleReadingPolicy.isNearZero(Int.max))
        #expect(ScaleReadingPolicy.isNearZero(-50))
        #expect(ScaleReadingPolicy.isNearZero(0))
        #expect(ScaleReadingPolicy.isNearZero(50))
        #expect(!ScaleReadingPolicy.isNearZero(-51))
        #expect(!ScaleReadingPolicy.isNearZero(51))

        // Timestamp freshness edge cases.
        #expect(!ScaleReadingPolicy.isFresh(readingAtMs: -1, nowMs: 1000, previousAtMs: nil))
        #expect(!ScaleReadingPolicy.isFresh(readingAtMs: Int64.min, nowMs: 0, previousAtMs: nil))
        #expect(!ScaleReadingPolicy.isFresh(readingAtMs: 1001, nowMs: 1000, previousAtMs: nil))
        #expect(!ScaleReadingPolicy.isFresh(readingAtMs: 999, nowMs: 1000, previousAtMs: 1000))
        #expect(!ScaleReadingPolicy.isFresh(readingAtMs: 1000, nowMs: 2501, previousAtMs: nil))
        #expect(!ScaleReadingPolicy.isFresh(readingAtMs: 0, nowMs: Int64.max, previousAtMs: nil))
        #expect(ScaleReadingPolicy.isFresh(readingAtMs: 1000, nowMs: 2500, previousAtMs: 1000))
        #expect(ScaleReadingPolicy.isFresh(readingAtMs: 1000, nowMs: 1000, previousAtMs: 500))
    }

    @Test("Registry has all 12 exact live IDs and 3 offline decoders are never eligible for control")
    func offlineDecodersNeverEligibleForControl() {
        let expectedLiveIds = [
            "bookoo",
            "bookoo-ultra-legacy",
            "felicita-ascii-legacy",
            "timemore-dot",
            "timemore-basic-link",
            "timemore-esp",
            "acaia-a-legacy",
            "acaia-ap-legacy",
            "difluid-ee-legacy",
            "difluid-dd-legacy",
            "felicita-ascii-read-only",
            "timemore-legacy-read-only",
        ]
        #expect(ScaleAdapterRegistry.allLive.map(\.id) == expectedLiveIds)
        #expect(ScaleAdapterRegistry.allLive.allSatisfy { $0.capabilities.eligibleForTargetWeight })
        #expect(ScaleAdapterRegistry.offlineCandidates.map(\.id) == ["acaia", "felicita", "difluid"])

        for adapter in ScaleAdapterRegistry.offlineCandidates {
            #expect(adapter.evidence == .offlineCandidate)
            #expect(!adapter.capabilities.eligibleForTargetWeight)
            #expect(!adapter.capabilities.tare)
            #expect(!adapter.capabilities.validatedWeightControl)
            #expect(adapter.binding == nil)
            #expect(adapter.tareCommand == nil)
            #expect(adapter.initializationCommands.isEmpty)
            #expect(!adapter.permitsWrite(
                serviceUUID: "00000ffe-0000-1000-8000-00805f9b34fb",
                characteristicUUID: "0000ff12-0000-1000-8000-00805f9b34fb",
                bytes: hexBytes("030A01000008"),
                withResponse: false
            ))

            let sample: [UInt8]
            switch adapter.id {
            case "acaia": sample = hexBytes("EFDD0C0005080700000200")
            case "felicita": sample = hexBytes("0708")
            default: sample = hexBytes("DFDF030000000000B4")
            }
            guard case .valid(let obs) = adapter.decode(sample, receivedAtMs: 50) else {
                Issue.record("Expected offline candidate decode for \(adapter.id)"); continue
            }
            #expect(obs.evidence == .offlineCandidate)
            #expect(!ScaleObservation.isEligibleForControl(evidence: obs.evidence, capabilities: adapter.capabilities))
            #expect(!ScaleObservation.isEligibleForTargetWeight(evidence: obs.evidence, capabilities: adapter.capabilities))
            #expect(!ScaleObservation.isEligibleForTargetWeight(
                evidence: .offlineCandidate,
                capabilities: BookooScaleProtocolAdapter.capabilities
            ))
        }
    }

    @Test("Canonical Bluetooth UUID normalization covers 16-bit, 32-bit, 128-bit, bindings, writes, and duplicates")
    func bluetoothUUIDNormalizationAndDuplicates() {
        // Canonical normalizer: 16-bit, 32-bit, 128-bit, and invalid rejections.
        #expect(ScaleBluetoothUUID.canonical("1820") == "00001820-0000-1000-8000-00805f9b34fb")
        #expect(ScaleBluetoothUUID.canonical("FFF0") == "0000fff0-0000-1000-8000-00805f9b34fb")
        #expect(ScaleBluetoothUUID.canonical("00EE") == "000000ee-0000-1000-8000-00805f9b34fb")
        #expect(ScaleBluetoothUUID.canonical("0000FFF0") == "0000fff0-0000-1000-8000-00805f9b34fb")
        #expect(ScaleBluetoothUUID.canonical("000000DD") == "000000dd-0000-1000-8000-00805f9b34fb")
        #expect(ScaleBluetoothUUID.canonical("49535343-FE7D-4AE5-8FA9-9FAFD205E455") == "49535343-fe7d-4ae5-8fa9-9fafd205e455")
        for invalid in ["", "18", "GGGG", "123456", "1234567890", " 1820", "1820 ", "0000182000001000800000805f9b34fb", "00001820-0000-1000-8000_00805f9b34fb"] {
            #expect(ScaleBluetoothUUID.canonical(invalid) == nil)
        }

        // Classifier matches 16-bit, 32-bit, and 128-bit FFF0 and rejects malformed UUIDs.
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed", serviceUUIDs: ["FFF0"], timemoreManufacturerData: [0x01, 0x01]) == "timemore-dot")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed", serviceUUIDs: ["0000FFF0"], timemoreManufacturerData: [0x01, 0x02]) == "timemore-basic-link")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed", serviceUUIDs: ["0000FFF0-0000-1000-8000-00805F9B34FB"], timemoreManufacturerData: [0x01, 0x03]) == "timemore-esp")
        #expect(ScaleAdvertisementClassifier.protocolId(name: "Renamed", serviceUUIDs: ["ZZZ0"], timemoreManufacturerData: [0x01, 0x01]) == nil)

        // AcaiaGattBinding resolves 16-bit/32-bit shorthand and rejects short+full duplicate conflicts or malformed char UUIDs.
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: "1820", characteristicUUID: "2A80", write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ])?.id == "acaia-a-legacy")
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: "00001820", characteristicUUID: "00002A80", write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ])?.id == "acaia-a-legacy")
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: "1820", characteristicUUID: "2A80", write: true, writeWithoutResponse: false, notify: true, indicate: false),
            ScaleCharacteristicInfo(serviceUUID: "00001820-0000-1000-8000-00805f9b34fb", characteristicUUID: "00002a80-0000-1000-8000-00805f9b34fb", write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ]) == nil)
        #expect(AcaiaGattBinding.resolve([
            ScaleCharacteristicInfo(serviceUUID: "1820", characteristicUUID: "2A80", write: true, writeWithoutResponse: false, notify: true, indicate: false),
            ScaleCharacteristicInfo(serviceUUID: "1820", characteristicUUID: "INVALID", write: false, writeWithoutResponse: false, notify: false, indicate: false),
        ]) == nil)

        // DiFluidGattBinding resolves 16-bit/32-bit shorthand, canonicalizes stored binding UUIDs, and rejects short+full duplicates.
        let resolvedShort = DiFluidGattBinding.resolve(adapter: DiFluidScaleProtocolAdapter, discovered: [
            ScaleCharacteristicInfo(serviceUUID: "00DD", characteristicUUID: "AA01", write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ])
        #expect(resolvedShort?.binding?.serviceUUID == "000000dd-0000-1000-8000-00805f9b34fb")
        #expect(resolvedShort?.binding?.writeUUID == "0000aa01-0000-1000-8000-00805f9b34fb")
        #expect(resolvedShort?.binding?.notifyUUID == "0000aa01-0000-1000-8000-00805f9b34fb")
        #expect(resolvedShort?.permitsWrite(serviceUUID: "00DD", characteristicUUID: "AA01", bytes: DiFluidCodec.tare().frame.bytes, withResponse: true) == true)
        #expect(resolvedShort?.permitsWrite(serviceUUID: "000000DD", characteristicUUID: "0000AA01", bytes: DiFluidCodec.tare().frame.bytes, withResponse: true) == true)
        #expect(resolvedShort?.permitsWrite(serviceUUID: "00DD", characteristicUUID: "AA02", bytes: DiFluidCodec.tare().frame.bytes, withResponse: true) == false)

        #expect(DiFluidGattBinding.resolve(adapter: DiFluidScaleProtocolAdapter, discovered: [
            ScaleCharacteristicInfo(serviceUUID: "00DD", characteristicUUID: "AA01", write: true, writeWithoutResponse: false, notify: true, indicate: false),
            ScaleCharacteristicInfo(serviceUUID: "000000dd-0000-1000-8000-00805f9b34fb", characteristicUUID: "0000aa01-0000-1000-8000-00805f9b34fb", write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ]) == nil)
        #expect(DiFluidGattBinding.resolve(adapter: DiFluidScaleProtocolAdapter, discovered: [
            ScaleCharacteristicInfo(serviceUUID: "00EE", characteristicUUID: "AA01", write: true, writeWithoutResponse: false, notify: true, indicate: false),
            ScaleCharacteristicInfo(serviceUUID: "00EE", characteristicUUID: "BAD!", write: false, writeWithoutResponse: false, notify: false, indicate: false),
        ]) == nil)

        // All 10 writable live adapters accept CoreBluetooth 16-bit/32-bit/uppercase UUIDs in permitsWrite.
        let cases: [(any ScaleProtocolAdapter, String, String, Bool)] = [
            (BookooScaleProtocolAdapter, "0FFE", "FF12", false),
            (BookooUltraLegacyScaleProtocolAdapter, "00000FFE", "0000FF12", true),
            (FelicitaScaleProtocolAdapter, "FFE0", "FFE1", false),
            (TimemoreDotScaleProtocolAdapter, "FFF0", "FFF2", false),
            (TimemoreBasicLinkScaleProtocolAdapter, "0000FFF0", "0000FFF2", false),
            (TimemoreEspScaleProtocolAdapter, "FFF0", "FFF2", false),
            (AcaiaLegacyScaleProtocolAdapter, "1820", "2A80", true),
            (AcaiaPearlScaleProtocolAdapter, "49535343-FE7D-4AE5-8FA9-9FAFD205E455", "49535343-8841-43F4-A8D4-ECBE34729BB3", false),
            (DiFluidScaleProtocolAdapter, "00EE", "AA02", true),
            (DiFluidTiScaleProtocolAdapter, "000000DD", "0000AA02", true),
        ]
        for (adapter, service, characteristic, withResponse) in cases {
            let tareBytes = adapter.tareCommand!.frame.bytes
            #expect(adapter.permitsWrite(serviceUUID: service, characteristicUUID: characteristic, bytes: tareBytes, withResponse: withResponse))
            #expect(!adapter.permitsWrite(serviceUUID: "BAD", characteristicUUID: characteristic, bytes: tareBytes, withResponse: withResponse))
        }
    }
}
