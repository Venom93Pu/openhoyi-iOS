import Foundation

public enum ModifiedUTF8Error: Error, Equatable, Sendable {
    case payloadTooLong(Int)
    case truncatedSequence(offset: Int)
    case invalidByteSequence(offset: Int)
    case overlongEncoding(offset: Int)
    case unpairedSurrogate(utf16Offset: Int)
}

/// Java `DataOutputStream.writeUTF` / `DataInputStream.readUTF` compatible Modified UTF-8 codec.
///
/// - Encodes `U+0000` as `[0xC0, 0x80]` (never raw `0x00`).
/// - Encodes supplementary plane scalars (`U+10000...U+10FFFF`) as 6-byte CESU-8 surrogate pairs.
/// - Enforces the 65,535-byte Java `writeUTF` payload limit without prepending the 2-byte length header.
public enum ModifiedUTF8 {
    public static let maxEncodedBytes = 65_535

    public static func encode(_ string: String) throws -> Data {
        var output: [UInt8] = []
        output.reserveCapacity(string.utf16.count)

        for unit in string.utf16 {
            if unit >= 0x0001 && unit <= 0x007F {
                output.append(UInt8(unit))
            } else if unit <= 0x07FF {
                output.append(UInt8(0xC0 | ((unit >> 6) & 0x1F)))
                output.append(UInt8(0x80 | (unit & 0x3F)))
            } else {
                output.append(UInt8(0xE0 | ((unit >> 12) & 0x0F)))
                output.append(UInt8(0x80 | ((unit >> 6) & 0x3F)))
                output.append(UInt8(0x80 | (unit & 0x3F)))
            }
            if output.count > maxEncodedBytes {
                // Compute exact total byte count only on overflow so callers get the true attempted size.
                let totalBytes = encodedByteCount(string)
                throw ModifiedUTF8Error.payloadTooLong(totalBytes)
            }
        }
        return Data(output)
    }

    public static func decode(_ data: Data) throws -> String {
        guard data.count <= maxEncodedBytes else {
            throw ModifiedUTF8Error.payloadTooLong(data.count)
        }
        let bytes = Array(data)
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count)

        var index = 0
        while index < bytes.count {
            let lead = bytes[index]
            if lead >= 0x01 && lead <= 0x7F {
                units.append(UInt16(lead))
                index += 1
            } else if lead >= 0xC0 && lead <= 0xDF {
                guard index + 1 < bytes.count else {
                    throw ModifiedUTF8Error.truncatedSequence(offset: index)
                }
                let cont = bytes[index + 1]
                guard (cont & 0xC0) == 0x80 else {
                    throw ModifiedUTF8Error.invalidByteSequence(offset: index)
                }
                let unit = UInt16(((Int(lead) & 0x1F) << 6) | (Int(cont) & 0x3F))
                guard unit == 0x0000 || unit >= 0x0080 else {
                    throw ModifiedUTF8Error.overlongEncoding(offset: index)
                }
                units.append(unit)
                index += 2
            } else if lead >= 0xE0 && lead <= 0xEF {
                guard index + 2 < bytes.count else {
                    throw ModifiedUTF8Error.truncatedSequence(offset: index)
                }
                let cont1 = bytes[index + 1]
                let cont2 = bytes[index + 2]
                guard (cont1 & 0xC0) == 0x80 && (cont2 & 0xC0) == 0x80 else {
                    throw ModifiedUTF8Error.invalidByteSequence(offset: index)
                }
                let unit = UInt16(
                    ((Int(lead) & 0x0F) << 12)
                        | ((Int(cont1) & 0x3F) << 6)
                        | (Int(cont2) & 0x3F)
                )
                guard unit >= 0x0800 else {
                    throw ModifiedUTF8Error.overlongEncoding(offset: index)
                }
                units.append(unit)
                index += 3
            } else {
                throw ModifiedUTF8Error.invalidByteSequence(offset: index)
            }
        }

        // Reject unpaired UTF-16 surrogates so decoded strings always preserve valid Unicode scalars.
        var pos = 0
        while pos < units.count {
            let unit = units[pos]
            if (0xD800...0xDBFF).contains(unit) {
                guard pos + 1 < units.count, (0xDC00...0xDFFF).contains(units[pos + 1]) else {
                    throw ModifiedUTF8Error.unpairedSurrogate(utf16Offset: pos)
                }
                pos += 2
            } else if (0xDC00...0xDFFF).contains(unit) {
                throw ModifiedUTF8Error.unpairedSurrogate(utf16Offset: pos)
            } else {
                pos += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func encodedByteCount(_ string: String) -> Int {
        var total = 0
        for unit in string.utf16 {
            if unit >= 0x0001 && unit <= 0x007F {
                total += 1
            } else if unit <= 0x07FF {
                total += 2
            } else {
                total += 3
            }
        }
        return total
    }
}
