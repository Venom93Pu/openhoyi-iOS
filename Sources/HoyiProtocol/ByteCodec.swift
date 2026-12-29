/// Value-semantic immutable wire byte container shared by HOYI and scale codecs.
/// Equality and hashing compare wire bytes only, matching upstream `ByteFrame`.
public struct ByteFrame: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let bytes: [UInt8]
    public let sensitive: Bool

    public init(_ bytes: [UInt8], sensitive: Bool = false) {
        self.bytes = bytes
        self.sensitive = sensitive
    }

    public init?(hex: String, sensitive: Bool = false) {
        let utf8 = Array(hex.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        var decoded: [UInt8] = []
        decoded.reserveCapacity(utf8.count / 2)
        var index = 0
        while index < utf8.count {
            guard let hi = Self.hexNibble(utf8[index]),
                  let lo = Self.hexNibble(utf8[index + 1]) else {
                return nil
            }
            decoded.append((hi << 4) | lo)
            index += 2
        }
        self.bytes = decoded
        self.sensitive = sensitive
    }

    public var count: Int { bytes.count }
    public var isEmpty: Bool { bytes.isEmpty }

    /// Explicit uppercase wire export; callers must never log authentication frames.
    public var hex: String {
        let lut: [UInt8] = [
            0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
            0x38, 0x39, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46,
        ]
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(lut[Int(byte >> 4)])
            out.append(lut[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    public var description: String {
        sensitive ? "ByteFrame([REDACTED], size=\(bytes.count))" : "ByteFrame(\(hex))"
    }

    public static func == (lhs: ByteFrame, rhs: ByteFrame) -> Bool {
        lhs.bytes == rhs.bytes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(bytes)
    }

    public static func xorChecksum(_ bytes: [UInt8]) -> UInt8 {
        var acc: UInt8 = 0
        for byte in bytes { acc ^= byte }
        return acc
    }

    public static func xorChecksum(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var acc: UInt8 = 0
        for byte in bytes { acc ^= byte }
        return acc
    }

    public static func u16BE(_ bytes: [UInt8], at offset: Int) -> Int {
        (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}

public enum DecodeResult<T: Equatable & Sendable>: Equatable, Sendable {
    case valid(T)
    case unknown(ByteFrame)
    case invalid(String, ByteFrame)
}

/// Platform-neutral wall-clock timestamp replacing `java.time.LocalDateTime`.
public struct WallClockDateTime: Equatable, Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int
    public let hour: Int
    public let minute: Int
    public let second: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    public var isValidCalendarDateTime: Bool {
        guard (1...12).contains(month),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else {
            return false
        }
        let maxDay = Self.daysInMonth(month, year: year)
        return (1...maxDay).contains(day)
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }
}

public enum ProtocolError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidArgument(String)

    public var description: String {
        switch self {
        case .invalidArgument(let message): return message
        }
    }
}

internal func hexWord4(_ value: Int) -> String {
    let masked = value & 0xFFFF
    let lut: [UInt8] = [
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46,
    ]
    let chars: [UInt8] = [
        lut[(masked >> 12) & 0xF],
        lut[(masked >> 8) & 0xF],
        lut[(masked >> 4) & 0xF],
        lut[masked & 0xF],
    ]
    return "0x" + String(decoding: chars, as: UTF8.self)
}

internal func hexByte2(_ value: UInt8) -> String {
    let lut: [UInt8] = [
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46,
    ]
    return "0x" + String(decoding: [lut[Int(value >> 4)], lut[Int(value & 0xF)]], as: UTF8.self)
}
