/// Normalized CoreBluetooth peripheral identity or legacy Android Bluetooth MAC address.
/// Canonical UUIDs format as uppercase `8-4-4-4-12`; legacy MACs format as uppercase `XX:XX:XX:XX:XX:XX`.
/// Rejects malformed, non-hex, wrong-length, or whitespace-padded strings.
public struct DeviceIdentity: Equatable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let canonical: String
    public let isLegacyMac: Bool

    public var isUUID: Bool { !isLegacyMac }
    public var description: String { canonical }

    public init?(parsing raw: String) {
        let utf8 = Array(raw.utf8)
        func isHex(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte)
                || (0x41...0x46).contains(byte)
                || (0x61...0x66).contains(byte)
        }
        func uppercasedASCII(_ bytes: [UInt8]) -> String {
            String(decoding: bytes.map { (0x61...0x7A).contains($0) ? $0 - 32 : $0 }, as: UTF8.self)
        }

        switch utf8.count {
        case 36:
            // Canonical hyphenated UUID: 8-4-4-4-12
            for (index, byte) in utf8.enumerated() {
                if index == 8 || index == 13 || index == 18 || index == 23 {
                    guard byte == 0x2D else { return nil }
                } else {
                    guard isHex(byte) else { return nil }
                }
            }
            self.canonical = uppercasedASCII(utf8)
            self.isLegacyMac = false

        case 17:
            // Legacy Android Bluetooth MAC: XX:XX:XX:XX:XX:XX
            for (index, byte) in utf8.enumerated() {
                if index % 3 == 2 {
                    guard byte == 0x3A else { return nil }
                } else {
                    guard isHex(byte) else { return nil }
                }
            }
            self.canonical = uppercasedASCII(utf8)
            self.isLegacyMac = true

        default:
            return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = DeviceIdentity(parsing: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid device identity format"
            )
        }
        self = parsed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(canonical)
    }

    public func matches(_ rawCandidate: String?) -> Bool {
        guard let rawCandidate, let parsed = DeviceIdentity(parsing: rawCandidate) else {
            return false
        }
        return self == parsed
    }
}
