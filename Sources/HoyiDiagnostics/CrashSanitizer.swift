import Foundation

/// Redacts credentials, tokens, and secrets before persisting or exporting diagnostics.
public enum CrashSanitizer {
    public static let redacted = "[REDACTED]"
    public static let truncatedSuffix = "...[truncated]"

    private final class CompiledPattern: @unchecked Sendable {
        let regex: NSRegularExpression

        init(_ pattern: String) {
            do {
                self.regex = try NSRegularExpression(pattern: pattern, options: [])
            } catch {
                fatalError("Invalid CrashSanitizer regex pattern: \(pattern) — \(error)")
            }
        }

        func replace(in text: String, template: String) -> String {
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: template)
        }
    }

    // 1. Authorization & Proxy-Authorization headers
    private static let authHeaderPattern = CompiledPattern(
        #"(?i)(\b(?:proxy-)?authorization\s*[:=]\s*)(?:(?:bearer|basic|token|digest)\s+)?[^\s,;'"\r\n]+"#
    )
    // 2. Standalone Bearer / Basic credentials
    private static let bearerOrBasicPattern = CompiledPattern(
        #"(?i)(\b(?:bearer|basic)\s+)[A-Za-z0-9._~+/=-]{8,}"#
    )
    // 3. HTTP(S) URL basic auth credentials
    private static let urlBasicAuthPattern = CompiledPattern(
        #"(https?://)([^/\s:@]{1,128}:[^/\s@]{1,256})@"#
    )
    // 4. Known secret token prefixes (OpenAI/Anthropic, Google, GitHub, Slack)
    private static let knownSecretTokenPattern = CompiledPattern(
        #"\b(?:sk-(?:ant-|proj-)?[A-Za-z0-9_-]{12,}|AIza[0-9A-Za-z_-]{20,}|gh[pousr]_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9-]{12,})\b"#
    )
    // 5. JSON secret fields
    private static let jsonSecretFieldPattern = CompiledPattern(
        #"(?i)("(?:api[_-]?key|x-api-key|access[_-]?token|refresh[_-]?token|id[_-]?token|auth[_-]?token|token|client[_-]?secret|secret|password|passwd|pwd|passphrase|cookie|set-cookie)"\s*:\s*")([^"]*)(")"#
    )
    // 6. Key-value secret fields (quoted or unquoted)
    private static let kvSecretFieldPattern = CompiledPattern(
        #"(?i)(\b(?:api[_-]?key|x-api-key|access[_-]?token|refresh[_-]?token|id[_-]?token|auth[_-]?token|token|client[_-]?secret|secret|password|passwd|pwd|passphrase|cookie|set-cookie)\s*[:=]\s*)(['"]?)([^\s&;,)"'}\]\r\n]+)(\2)"#
    )

    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let escapedRedacted = NSRegularExpression.escapedTemplate(for: redacted)
        var result = text
        result = authHeaderPattern.replace(in: result, template: "$1\(escapedRedacted)")
        result = bearerOrBasicPattern.replace(in: result, template: "$1\(escapedRedacted)")
        result = urlBasicAuthPattern.replace(in: result, template: "$1\(escapedRedacted)@")
        result = knownSecretTokenPattern.replace(in: result, template: escapedRedacted)
        result = jsonSecretFieldPattern.replace(in: result, template: "$1\(escapedRedacted)$3")
        result = kvSecretFieldPattern.replace(in: result, template: "$1$2\(escapedRedacted)$4")
        return result
    }

    public static func truncate(
        _ text: String,
        maxChars: Int,
        suffix: String = truncatedSuffix
    ) -> (text: String, truncated: Bool) {
        precondition(maxChars >= 0, "maxChars must be non-negative")
        if text.count <= maxChars {
            return (text, false)
        }
        if maxChars == 0 {
            return ("", true)
        }
        if maxChars <= suffix.count {
            return (String(suffix.prefix(maxChars)), true)
        }
        let keep = maxChars - suffix.count
        return (String(text.prefix(keep)) + suffix, true)
    }

    public static func sanitizeText(_ text: String, maxChars: Int) -> (text: String, truncated: Bool) {
        truncate(redact(text), maxChars: maxChars)
    }
}

/// Minimal deterministic JSON string escaping matching upstream `TraceJson`.
internal enum TraceJson {
    static func quote(_ value: String) -> String {
        var result = String()
        result.reserveCapacity(value.utf8.count + 2)
        result.append("\"")
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: result.append(#"\""#)
            case 0x5C: result.append(#"\\"#)
            case 0x0A: result.append(#"\n"#)
            case 0x0D: result.append(#"\r"#)
            case 0x09: result.append(#"\t"#)
            case 0x08: result.append(#"\b"#)
            case 0x0C: result.append(#"\f"#)
            case 0x00..<0x20:
                result.append(String(format: #"\u%04x"#, scalar.value))
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        result.append("\"")
        return result
    }

    static func nullableQuote(_ value: String?) -> String {
        guard let value else { return "null" }
        return quote(value)
    }
}
