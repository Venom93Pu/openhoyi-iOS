/// Result of live notification decoding with an indicator of whether a truncated prefix
/// was skipped to resynchronize onto an embedded valid frame boundary.
public struct LiveDecodeOutcome<Value: Equatable & Sendable>: Equatable, Sendable {
    public let result: DecodeResult<Value>
    public let resynchronized: Bool

    public init(result: DecodeResult<Value>, resynchronized: Bool = false) {
        self.result = result
        self.resynchronized = resynchronized
    }
}

/// HOYI coffee machine notification decoder (0x83 settings/sleep, 0x40 idle, 0x80 extraction).
public enum HoyiCodec {
    /// Decodes a notification without verifying XOR checksum (offline/legacy helper).
    public static func decode(_ bytes: [UInt8]) -> DecodeResult<HoyiMessage> {
        decode(bytes, verifyChecksum: false)
    }

    /// Decodes a live notification. XOR checksum applies to Settings, both weekly sleep parts,
    /// and Idle frames, but NOT Extraction frames (0x80).
    public static func decodeLive(_ bytes: [UInt8]) -> DecodeResult<HoyiMessage> {
        decode(bytes, verifyChecksum: true)
    }

    /// Decodes a live notification, resynchronizing onto an embedded `0x83`, `0x40`, or `0x80`
    /// frame boundary when a truncated previous notification tail precedes it in the same packet.
    public static func decodeLiveResynchronized(_ bytes: [UInt8]) -> LiveDecodeOutcome<HoyiMessage> {
        let first = decodeLive(bytes)
        guard case .unknown = first, bytes.count > 13 else {
            return LiveDecodeOutcome(result: first)
        }
        for offset in 1...(bytes.count - 13) {
            let lead = bytes[offset]
            guard lead == 0x83 || lead == 0x40 || lead == 0x80 else {
                continue
            }
            let slice = Array(bytes[offset...])
            if lead == 0x80 && !(slice.count == 13 && slice[1] == 0x08) {
                continue
            }
            let candidate = decodeLive(slice)
            if case .valid = candidate {
                return LiveDecodeOutcome(result: candidate, resynchronized: true)
            }
        }
        return LiveDecodeOutcome(result: first)
    }

    private static func decode(_ bytes: [UInt8], verifyChecksum: Bool) -> DecodeResult<HoyiMessage> {
        let raw = ByteFrame(bytes)
        func invalid() -> DecodeResult<HoyiMessage> {
            .invalid("Unexpected HOYI notification length", raw)
        }
        func invalidChecksum() -> DecodeResult<HoyiMessage> {
            .invalid("HOYI notification XOR mismatch", raw)
        }
        func checksumMatches() -> Bool {
            !verifyChecksum || ByteFrame.xorChecksum(bytes) == 0
        }
        guard !bytes.isEmpty else { return invalid() }

        func u(_ index: Int) -> Int { Int(bytes[index]) }
        func word(_ index: Int) -> Int { ByteFrame.u16BE(bytes, at: index) }

        switch bytes[0] {
        case 0x83:
            guard bytes.count >= 2 else { return invalid() }
            if bytes[1] < 0x40 {
                guard bytes.count == 13 else { return invalid() }
                guard checksumMatches() else { return invalidChecksum() }
                return .valid(.settings(CoffeeSettings(
                    firmwareMajor: u(1),
                    firmwareMinor: u(2) >> 4,
                    firmwarePatch: u(2) & 0x0F,
                    flags: u(3),
                    brewTemperatureC: u(4),
                    brewCompensationTenthsC: u(5),
                    steamTemperatureC: u(6),
                    standbyMinutes: u(7),
                    standbyTemperatureC: u(8),
                    cupCount: word(9),
                    filterFlags: u(11),
                    raw: raw
                )))
            } else if bytes[1] == 0x40 || bytes[1] == 0x80 {
                let first = bytes[1] == 0x40
                guard bytes.count == (first ? 20 : 15) else { return invalid() }
                guard checksumMatches() else { return invalidChecksum() }
                let offset = first ? 3 : 2
                let dayCount = first ? 4 : 3
                var days: [SleepDay] = []
                days.reserveCapacity(dayCount)
                for index in 0..<dayCount {
                    let base = offset + index * 4
                    days.append(SleepDay(
                        sleepHour: u(base),
                        sleepMinute: u(base + 1),
                        wakeHour: u(base + 2),
                        wakeMinute: u(base + 3)
                    ))
                }
                return .valid(.sleepPart(SleepPart(
                    firstDaySundayIndex: first ? 0 : 4,
                    enabledBits: first ? u(2) : nil,
                    days: days,
                    raw: raw
                )))
            } else {
                return .unknown(raw)
            }

        case 0x40:
            guard bytes.count == 19 else { return invalid() }
            guard checksumMatches() else { return invalidChecksum() }
            return .valid(.idle(IdleTelemetry(
                brewTemperatureHundredthsC: word(2),
                steamTemperatureHundredthsC: word(4),
                brewPressureTenthsBar: u(6),
                steamPressureTenthsBar: u(7),
                sleepStateRaw: u(8),
                alarmBits: UInt16(word(12)),
                cupCount: word(14),
                extraSensorRaw: word(16),
                raw: raw
            )))

        case 0x80:
            guard bytes.count == 13 else { return invalid() }
            // Extraction telemetry carries no XOR checksum trailer.
            return .valid(.extraction(ExtractionTelemetry(
                slotOrPhase: u(2),
                elapsedSeconds: word(3),
                pressureTenthsBar: u(5),
                totalWaterTenthsMl: word(6),
                brewTemperatureHundredthsC: word(8),
                flowTenthsMlPerSecond: u(10),
                statusBits: u(11),
                manualStageRaw: u(12),
                raw: raw
            )))

        default:
            return .unknown(raw)
        }
    }
}
