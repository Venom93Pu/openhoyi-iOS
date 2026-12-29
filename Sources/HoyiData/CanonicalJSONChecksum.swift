import CoreFoundation
import CryptoKit
import Foundation

public enum CanonicalJSONChecksumError: Error, Equatable, Sendable {
    case nonFiniteNumber
    case nonStringDictionaryKey
    case unsupportedType(String)
}

/// Canonical JSON serializer and SHA-256 hasher matching Android Kotlin `CurveDocumentJson.checksum`:
/// - `null` -> `"z"`
/// - `Bool` -> `"t"` / `"f"`
/// - `Number` -> `"n<value>;"`
/// - `String` -> `"s<utf16.count>:<value>"` (matches Java/Kotlin `String.length`)
/// - `Array` -> `"[<elements>]"`
/// - `Object` -> `"{<key><value>...}"` sorted lexicographically by UTF-16 code units (matches Java/Kotlin `String.compareTo`)
public enum CanonicalJSONChecksum {
    public static func canonical(_ value: Any) throws -> String {
        var output = ""
        try appendCanonical(value, to: &output)
        return output
    }

    public static func sha256Hex(_ value: Any) throws -> String {
        let serialized = try canonical(value)
        return SHA256.hash(data: Data(serialized.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func appendCanonical(_ raw: Any, to out: inout String) throws {
        // Unwrap Optional values boxed inside `Any`.
        let mirror = Mirror(reflecting: raw)
        if mirror.displayStyle == .optional {
            if let child = mirror.children.first {
                try appendCanonical(child.value, to: &out)
            } else {
                out.append("z")
            }
            return
        }

        if raw is NSNull {
            out.append("z")
            return
        }
        if let flag = raw as? Bool {
            out.append(flag ? "t" : "f")
            return
        }
        if let string = raw as? String {
            out.append("s")
            out.append(String(string.utf16.count))
            out.append(":")
            out.append(string)
            return
        }
        if let int = raw as? Int {
            out.append("n\(int);")
            return
        }
        if let int64 = raw as? Int64 {
            out.append("n\(int64);")
            return
        }
        if let int32 = raw as? Int32 {
            out.append("n\(int32);")
            return
        }
        if let uint64 = raw as? UInt64 {
            out.append("n\(uint64);")
            return
        }
        if let double = raw as? Double {
            guard double.isFinite else { throw CanonicalJSONChecksumError.nonFiniteNumber }
            out.append("n\(double);")
            return
        }
        if let float = raw as? Float {
            guard float.isFinite else { throw CanonicalJSONChecksumError.nonFiniteNumber }
            out.append("n\(float);")
            return
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                out.append(number.boolValue ? "t" : "f")
            } else if CFNumberIsFloatType(number) {
                let doubleValue = number.doubleValue
                guard doubleValue.isFinite else { throw CanonicalJSONChecksumError.nonFiniteNumber }
                out.append("n\(doubleValue);")
            } else {
                out.append("n\(number.int64Value);")
            }
            return
        }
        if let dict = raw as? [String: Any] {
            let sortedKeys = dict.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
            out.append("{")
            for key in sortedKeys {
                try appendCanonical(key, to: &out)
                try appendCanonical(dict[key] ?? NSNull(), to: &out)
            }
            out.append("}")
            return
        }
        if let nsDict = raw as? NSDictionary {
            var pairs: [(String, Any)] = []
            pairs.reserveCapacity(nsDict.count)
            for (k, v) in nsDict {
                guard let key = k as? String else {
                    throw CanonicalJSONChecksumError.nonStringDictionaryKey
                }
                pairs.append((key, v))
            }
            pairs.sort { $0.0.utf16.lexicographicallyPrecedes($1.0.utf16) }
            out.append("{")
            for (key, value) in pairs {
                try appendCanonical(key, to: &out)
                try appendCanonical(value, to: &out)
            }
            out.append("}")
            return
        }
        if let array = raw as? [Any] {
            out.append("[")
            for element in array {
                try appendCanonical(element, to: &out)
            }
            out.append("]")
            return
        }
        if let nsArray = raw as? NSArray {
            out.append("[")
            for element in nsArray {
                try appendCanonical(element, to: &out)
            }
            out.append("]")
            return
        }

        throw CanonicalJSONChecksumError.unsupportedType(String(describing: type(of: raw)))
    }
}
