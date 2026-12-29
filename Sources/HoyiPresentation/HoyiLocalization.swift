import Foundation
import HoyiData

/// Safe 64-bit string formatter that widens Android-originated `%d` / `%N$d` integer specifiers
/// to `%lld` / `%N$lld` so `String(format:)` cannot truncate or crash on 64-bit Apple platforms.
public enum HoyiStringFormatter {
    private static let intConversionChars: Set<Character> = ["d", "i", "u", "x", "X", "o"]
    private static let flagChars: Set<Character> = ["+", "-", " ", "0", "#"]
    private static let lengthStartChars: Set<Character> = ["h", "l", "q", "z", "t", "j"]

    public static func convertIntegerSpecifiers(_ format: String) -> String {
        let chars = Array(format)
        var out = String()
        out.reserveCapacity(chars.count + 8)
        var i = 0

        while i < chars.count {
            if chars[i] != "%" {
                out.append(chars[i])
                i += 1
                continue
            }
            if i + 1 < chars.count && chars[i + 1] == "%" {
                out.append("%%")
                i += 2
                continue
            }

            var cursor = i + 1
            // Optional positional index: `\d+$`
            let posStart = cursor
            while cursor < chars.count && chars[cursor].isNumber {
                cursor += 1
            }
            if cursor > posStart && cursor < chars.count && chars[cursor] == "$" {
                cursor += 1
            } else {
                cursor = i + 1
            }

            // Optional flags
            while cursor < chars.count && flagChars.contains(chars[cursor]) {
                cursor += 1
            }
            // Optional width
            while cursor < chars.count && chars[cursor].isNumber {
                cursor += 1
            }
            // Optional precision
            if cursor < chars.count && chars[cursor] == "." {
                cursor += 1
                while cursor < chars.count && chars[cursor].isNumber {
                    cursor += 1
                }
            }

            // Optional length modifier
            let hasLengthModifier: Bool
            if cursor < chars.count && lengthStartChars.contains(chars[cursor]) {
                hasLengthModifier = true
                if cursor + 1 < chars.count && chars[cursor] == chars[cursor + 1]
                    && (chars[cursor] == "h" || chars[cursor] == "l") {
                    cursor += 2
                } else {
                    cursor += 1
                }
            } else {
                hasLengthModifier = false
            }

            if cursor < chars.count {
                let spec = chars[cursor]
                out.append(contentsOf: chars[i..<cursor])
                if !hasLengthModifier && intConversionChars.contains(spec) {
                    out.append("ll")
                }
                out.append(spec)
                i = cursor + 1
            } else {
                out.append(contentsOf: chars[i..<chars.count])
                break
            }
        }
        return out
    }

    public static func format(_ pattern: String, language: AppLanguage, _ arguments: CVarArg...) -> String {
        format(pattern, language: language, arguments: arguments)
    }

    public static func format(_ pattern: String, language: AppLanguage, arguments: [CVarArg]) -> String {
        let safePattern = convertIntegerSpecifiers(pattern)
        guard !arguments.isEmpty else { return safePattern }
        let widened: [CVarArg] = arguments.map { arg in
            switch arg {
            case let value as Int:
                return Int64(value)
            case let value as Int32:
                return Int64(value)
            case let value as Int16:
                return Int64(value)
            case let value as Int8:
                return Int64(value)
            case let value as UInt:
                return UInt64(value)
            case let value as UInt32:
                return UInt64(value)
            case let value as UInt16:
                return UInt64(value)
            case let value as UInt8:
                return UInt64(value)
            default:
                return arg
            }
        }
        return String(format: safePattern, locale: Locale(identifier: language.rawValue), arguments: widened)
    }
}

/// Pure JSON loader for `Localizable.xcstrings`, enabling runtime `zh-Hans`/`en` lookup both in
/// SwiftPM tests and when raw `.xcstrings` is bundled alongside compiled `.lproj` tables.
public struct HoyiLocalizationCatalog: Sendable {
    private let entries: [String: [String: String]]

    public init(entries: [String: [String: String]]) {
        self.entries = entries
    }

    public static func load(xcstringsURL: URL) throws -> HoyiLocalizationCatalog {
        let data = try Data(contentsOf: xcstringsURL)
        return try load(xcstringsData: data)
    }

    public static func load(xcstringsData: Data) throws -> HoyiLocalizationCatalog {
        let decoded = try JSONDecoder().decode(XCStringsDocument.self, from: xcstringsData)
        var table: [String: [String: String]] = [:]
        table.reserveCapacity(decoded.strings.count)
        for (key, item) in decoded.strings {
            guard let localizations = item.localizations else { continue }
            var map: [String: String] = [:]
            for (lang, localization) in localizations {
                if let value = localization.stringUnit?.value {
                    map[lang] = value
                }
            }
            if !map.isEmpty {
                table[key] = map
            }
        }
        return HoyiLocalizationCatalog(entries: table)
    }

    public func string(forKey key: String, language: AppLanguage, fallback: String? = nil) -> String {
        if let exact = entries[key]?[language.rawValue] {
            return exact
        }
        if let chinese = entries[key]?[AppLanguage.chinese.rawValue] {
            return chinese
        }
        if let english = entries[key]?[AppLanguage.english.rawValue] {
            return english
        }
        return fallback ?? key
    }

    public func format(key: String, language: AppLanguage, _ arguments: CVarArg...) -> String {
        let pattern = string(forKey: key, language: language)
        return HoyiStringFormatter.format(pattern, language: language, arguments: arguments)
    }

    public func format(key: String, language: AppLanguage, arguments: [CVarArg]) -> String {
        let pattern = string(forKey: key, language: language)
        return HoyiStringFormatter.format(pattern, language: language, arguments: arguments)
    }

    private struct XCStringsDocument: Decodable {
        let strings: [String: Entry]

        struct Entry: Decodable {
            let localizations: [String: Localization]?
        }

        struct Localization: Decodable {
            let stringUnit: StringUnit?
        }

        struct StringUnit: Decodable {
            let value: String
        }
    }
}
