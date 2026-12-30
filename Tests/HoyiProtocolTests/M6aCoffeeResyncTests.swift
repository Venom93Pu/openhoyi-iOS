import Foundation
import Testing
@testable import HoyiProtocol

@Suite("M6a Upstream #381: Coffee Live Frame Boundary Resynchronization")
struct M6aCoffeeResyncTests {

    private func mustHex(_ hex: String) -> [UInt8] {
        guard let frame = ByteFrame(hex: hex) else {
            fatalError("Invalid hex vector: \(hex)")
        }
        return frame.bytes
    }

    private func withXorTrailer(_ body: [UInt8]) -> [UInt8] {
        var out = body
        out.append(ByteFrame.xorChecksum(body))
        return out
    }

    @Test("Resynchronizes 0x80 extraction frame preceded by truncated 005c tail while decodeLive stays unknown")
    func resynchronizesPrefixedExtractionGoldenVector() throws {
        let packet = mustHex("005c800808001f3d0382242915415c")

        // Existing decodeLive and decode MUST remain 100% unchanged.
        #expect(HoyiCodec.decodeLive(packet) == .unknown(ByteFrame(packet)))
        #expect(HoyiCodec.decode(packet) == .unknown(ByteFrame(packet)))

        let outcome = HoyiCodec.decodeLiveResynchronized(packet)
        #expect(outcome.resynchronized == true)

        guard case .valid(.extraction(let ext)) = outcome.result else {
            Issue.record("Expected resynchronized .valid(.extraction), got \(outcome.result)")
            return
        }
        #expect(ext.slotOrPhase == 8)
        #expect(ext.elapsedSeconds == 31)
        #expect(ext.pressureTenthsBar == 61)
        #expect(ext.totalWaterTenthsMl == 898)
        #expect(ext.brewTemperatureHundredthsC == 9257)
        #expect(ext.flowTenthsMlPerSecond == 21)
        #expect(ext.statusBits == 0x41)
        #expect(ext.manualStageRaw == 0x5c)
    }

    @Test("Resynchronizes 0x83 settings frame preceded by truncated 005c tail while decodeLive stays unknown")
    func resynchronizesPrefixedSettingsGoldenVector() throws {
        let packet = mustHex("005c8301133d5d0a7d000001db005c")

        #expect(HoyiCodec.decodeLive(packet) == .unknown(ByteFrame(packet)))
        #expect(HoyiCodec.decode(packet) == .unknown(ByteFrame(packet)))

        let outcome = HoyiCodec.decodeLiveResynchronized(packet)
        #expect(outcome.resynchronized == true)

        guard case .valid(.settings(let settings)) = outcome.result else {
            Issue.record("Expected resynchronized .valid(.settings), got \(outcome.result)")
            return
        }
        #expect(settings.firmwareInteger == 0x113)
        #expect(settings.flags == 0x3d)
        #expect(settings.brewTemperatureC == 93)
        #expect(settings.brewCompensationTenthsC == 10)
        #expect(settings.steamTemperatureC == 125)
        #expect(settings.cupCount == 0x01db)
    }

    @Test("Resynchronizes 0x40 idle frame preceded by truncated prefix bytes")
    func resynchronizesPrefixedIdleFrame() throws {
        let cleanIdle = withXorTrailer([
            0x40, 0x00,
            0x24, 0x54, // 93.00C
            0x32, 0x00, // 128.00C
            0x00, 0x0c,
            0x00,       // awake
            0x00, 0x00, 0x00,
            0x00, 0x00, // no alarms
            0x00, 0x2a, // 42 cups
            0x03, 0x21,
        ])
        let prefixed = [0x00, 0x5c] + cleanIdle

        #expect(HoyiCodec.decodeLive(prefixed) == .unknown(ByteFrame(prefixed)))

        let outcome = HoyiCodec.decodeLiveResynchronized(prefixed)
        #expect(outcome.resynchronized == true)
        guard case .valid(.idle(let idle)) = outcome.result else {
            Issue.record("Expected resynchronized .valid(.idle), got \(outcome.result)")
            return
        }
        #expect(idle.brewTemperatureHundredthsC == 9300)
        #expect(idle.steamTemperatureHundredthsC == 12800)
        #expect(idle.cupCount == 42)
        #expect(idle.alarmBits == 0)
        #expect(idle.raw == ByteFrame(cleanIdle))
    }

    @Test("Rejects upstream bad inputs and bad XOR checksum without resynchronizing")
    func rejectsBadInputsAndChecksumMismatch() {
        let badHexVectors = [
            "415c",
            "0b4004",
            "0000000024F20399BF",
            "005c8301133d5d0a7d000001db005d",
        ]
        for hex in badHexVectors {
            let packet = mustHex(hex)
            let outcome = HoyiCodec.decodeLiveResynchronized(packet)
            #expect(outcome.resynchronized == false, "Unexpected resync for \(hex)")
            #expect(outcome.result == .unknown(ByteFrame(packet)), "Expected .unknown for \(hex)")
        }
    }

    @Test("Rejects prefixed 0x80 candidate when protocol header byte b[1] != 0x08 or length != 13")
    func rejectsPrefixedExtractionWithWrongHeaderOrLength() {
        // 2-byte prefix + 13-byte 0x80 whose b[1] is 0x00 instead of 0x08
        let wrongHeader = mustHex("005c800008001f3d0382242915415c")
        let wrongHeaderOutcome = HoyiCodec.decodeLiveResynchronized(wrongHeader)
        #expect(wrongHeaderOutcome.resynchronized == false)
        #expect(wrongHeaderOutcome.result == .unknown(ByteFrame(wrongHeader)))

        // 2-byte prefix + 12-byte truncated 0x80 0x08 (packet total 14 bytes, slice count 12 != 13)
        let truncatedExtraction = mustHex("005c800808001f3d038224291541")
        let truncatedOutcome = HoyiCodec.decodeLiveResynchronized(truncatedExtraction)
        #expect(truncatedOutcome.resynchronized == false)
        #expect(truncatedOutcome.result == .unknown(ByteFrame(truncatedExtraction)))

        // 2-byte prefix + 14-byte overlong 0x80 0x08 (slice count 14 != 13)
        let overlongExtraction = mustHex("005c800808001f3d0382242915415cff")
        let overlongOutcome = HoyiCodec.decodeLiveResynchronized(overlongExtraction)
        #expect(overlongOutcome.resynchronized == false)
        #expect(overlongOutcome.result == .unknown(ByteFrame(overlongExtraction)))
    }

    @Test("Clean valid frames and invalid-lead frames do not trigger resynchronization")
    func cleanValidAndInvalidLeadFramesDoNotResync() {
        let cleanExtraction = mustHex("80080800203d0387242815415c")
        let extOutcome = HoyiCodec.decodeLiveResynchronized(cleanExtraction)
        #expect(extOutcome.resynchronized == false)
        #expect(extOutcome == LiveDecodeOutcome(result: HoyiCodec.decodeLive(cleanExtraction)))
        if case .valid(.extraction(let ext)) = extOutcome.result {
            #expect(ext.elapsedSeconds == 32)
        } else {
            Issue.record("Expected clean extraction frame to decode cleanly")
        }

        let cleanSettings = mustHex("8301133d5d0a7d000001db005c")
        let settingsOutcome = HoyiCodec.decodeLiveResynchronized(cleanSettings)
        #expect(settingsOutcome.resynchronized == false)
        if case .valid(.settings) = settingsOutcome.result {
            // Expected
        } else {
            Issue.record("Expected clean settings frame to decode cleanly")
        }

        // First byte 0x80 with 15 bytes returns .invalid from decodeLive, NOT .unknown -> must not resync.
        let invalidLead = mustHex("805c800808001f3d0382242915415c")
        let invalidOutcome = HoyiCodec.decodeLiveResynchronized(invalidLead)
        #expect(invalidOutcome.resynchronized == false)
        if case .invalid = invalidOutcome.result {
            // Expected
        } else {
            Issue.record("Expected .invalid lead frame to remain .invalid, got \(invalidOutcome.result)")
        }
    }
}
