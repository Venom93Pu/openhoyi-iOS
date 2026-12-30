import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Strict URL validation and SSRF firewall shared across all four native wire protocols
/// and outbound web search / markdown link verification.
public enum AiEndpointPolicy {
    // Four hardcoded, non-editable DeepSeek Official HTTPS endpoints.
    public static let deepSeekChatURLString = "https://api.deepseek.com/chat/completions"
    public static let deepSeekWebSearchURLString = "https://api.deepseek.com/v1/tools/search"
    public static let deepSeekOcrURLString = "https://api.deepseek.com/v1/tools/ocr"
    public static let deepSeekFilesURLString = "https://api.deepseek.com/files"

    public static let deepSeekChatURL = URL(string: deepSeekChatURLString)!
    public static let deepSeekWebSearchURL = URL(string: deepSeekWebSearchURLString)!
    public static let deepSeekOcrURL = URL(string: deepSeekOcrURLString)!
    public static let deepSeekFilesURL = URL(string: deepSeekFilesURLString)!

    /// Exact string equality guard for the four official DeepSeek HTTPS URLs.
    public static func assertDeepSeekOfficialURL(_ url: URL, expected: String) throws -> URL {
        guard url.absoluteString == expected else {
            throw AiFailure(kind: .endpointBlocked)
        }
        return url
    }

    /// Validates a user-configured custom Base URL against scheme, credential/query/fragment,
    /// cloud metadata / link-local SSRF rules, and opt-in LAN HTTP boundaries.
    public static func validateCustomBaseURL(
        _ raw: String,
        protocolKind: AiProviderProtocol,
        allowLocalNetworkHTTP: Bool
    ) throws -> URL {
        // DeepSeek Official endpoints are strictly hardcoded and never accept custom base URLs.
        guard protocolKind != .deepseekOfficial else {
            throw AiFailure(kind: .endpointBlocked)
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 2_048,
              !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }) else {
            throw AiFailure(kind: .endpointBlocked)
        }

        guard let components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "https" || rawScheme == "http",
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              let rawHost = components.host,
              !rawHost.isEmpty else {
            throw AiFailure(kind: .endpointBlocked)
        }

        if let port = components.port, !(1...65_535).contains(port) {
            throw AiFailure(kind: .endpointBlocked)
        }

        let host = rawHost.lowercased()
        let hostClass = classifyHost(host)

        switch hostClass {
        case .forbidden:
            // Unconditionally blocked across ALL protocols and ALL flags
            // (169.254.0.0/16, 169.254.169.254, fe80::/10, 0.0.0.0/8, ::, multicast, *.internal).
            throw AiFailure(kind: .endpointBlocked)

        case .localOrPrivate:
            // Local/LAN hosts are allowed ONLY for opt-in openAICompatible local services.
            guard protocolKind == .openAICompatible && allowLocalNetworkHTTP else {
                throw AiFailure(kind: .endpointBlocked)
            }

        case .publicHost:
            // Public internet endpoints MUST strictly use HTTPS (NEVER plaintext HTTP).
            guard rawScheme == "https" else {
                throw AiFailure(kind: .endpointBlocked)
            }
        }

        guard let url = components.url else {
            throw AiFailure(kind: .endpointBlocked)
        }
        return url
    }

    /// Resolves the exact outbound streaming endpoint URL for a provider profile.
    public static func resolveChatURL(
        for profile: AiProviderProfile,
        modelIdOverride: String? = nil
    ) throws -> URL {
        let effectiveModel = (modelIdOverride ?? profile.modelId)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard AiModelPolicy.isValidModelId(effectiveModel, protocolKind: profile.protocolKind) else {
            throw AiFailure(kind: .endpointBlocked)
        }

        switch profile.protocolKind {
        case .deepseekOfficial:
            if profile.baseURL != nil {
                throw AiFailure(kind: .endpointBlocked)
            }
            return try assertDeepSeekOfficialURL(deepSeekChatURL, expected: deepSeekChatURLString)

        case .openAICompatible:
            let rawBase = profile.effectiveBaseURL ?? AiProviderProtocol.openAICompatible.defaultBaseURL!
            let base = try validateCustomBaseURL(
                rawBase,
                protocolKind: .openAICompatible,
                allowLocalNetworkHTTP: profile.allowLocalNetworkHTTP
            )
            let normalizedPath = trimTrailingSlashes(base.path)
            if normalizedHost(base.host) == "api.openai.com" && normalizedPath.isEmpty {
                return try appendPathSuffix(base: base, suffix: "/v1/chat/completions")
            }
            return try appendPathSuffix(base: base, suffix: "/chat/completions")

        case .anthropicNative:
            let rawBase = profile.effectiveBaseURL ?? AiProviderProtocol.anthropicNative.defaultBaseURL!
            let base = try validateCustomBaseURL(
                rawBase,
                protocolKind: .anthropicNative,
                allowLocalNetworkHTTP: false
            )
            let normalizedPath = trimTrailingSlashes(base.path)
            if normalizedPath.hasSuffix("/v1/messages") {
                return base
            } else if normalizedPath.hasSuffix("/v1") {
                return try appendPathSuffix(base: base, suffix: "/messages")
            } else {
                return try appendPathSuffix(base: base, suffix: "/v1/messages")
            }

        case .geminiNative:
            let rawBase = profile.effectiveBaseURL ?? AiProviderProtocol.geminiNative.defaultBaseURL!
            let base = try validateCustomBaseURL(
                rawBase,
                protocolKind: .geminiNative,
                allowLocalNetworkHTTP: false
            )
            let normalizedPath = trimTrailingSlashes(base.path)
            let pathPrefix: String
            if normalizedPath.hasSuffix("/v1beta") {
                pathPrefix = normalizedPath
            } else {
                pathPrefix = normalizedPath + "/v1beta"
            }
            guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
                throw AiFailure(kind: .endpointBlocked)
            }
            components.path = "\(pathPrefix)/models/\(effectiveModel):streamGenerateContent"
            // Strictly ONLY `alt=sse` — NEVER embed API keys in URL query parameters!
            components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            guard let resolved = components.url,
                  let query = resolved.query,
                  query == "alt=sse" else {
                throw AiFailure(kind: .endpointBlocked)
            }
            return resolved
        }
    }

    /// Resolves the OpenAI Responses API (`/v1/responses`) streaming endpoint URL for an
    /// `openAICompatible` provider profile, enforcing the exact same SSRF, HTTPS, and opt-in
    /// LAN HTTP validation rules as `resolveChatURL(for:modelIdOverride:)`.
    public static func resolveResponsesURL(
        for profile: AiProviderProfile,
        modelIdOverride: String? = nil
    ) throws -> URL {
        guard profile.protocolKind == .openAICompatible else {
            throw AiFailure(kind: .endpointBlocked)
        }
        let effectiveModel = (modelIdOverride ?? profile.modelId)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard AiModelPolicy.isValidModelId(effectiveModel, protocolKind: .openAICompatible) else {
            throw AiFailure(kind: .endpointBlocked)
        }

        let rawBase = profile.effectiveBaseURL ?? AiProviderProtocol.openAICompatible.defaultBaseURL!
        let base = try validateCustomBaseURL(
            rawBase,
            protocolKind: .openAICompatible,
            allowLocalNetworkHTTP: profile.allowLocalNetworkHTTP
        )
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw AiFailure(kind: .endpointBlocked)
        }

        let normalizedPath = trimTrailingSlashes(components.path)
        let lowerPath = normalizedPath.lowercased()
        if lowerPath.hasSuffix("/responses") {
            components.path = normalizedPath
        } else if lowerPath.hasSuffix("/chat/completions") {
            let prefix = String(normalizedPath.dropLast("/chat/completions".count))
            components.path = prefix + "/responses"
        } else if normalizedHost(base.host) == "api.openai.com" && normalizedPath.isEmpty {
            components.path = "/v1/responses"
        } else {
            components.path = normalizedPath + "/responses"
        }

        guard let resolved = components.url else {
            throw AiFailure(kind: .endpointBlocked)
        }
        return resolved
    }

    /// Validates public `http`/`https` URLs returned by web search or rendered in Markdown.
    /// Rejects IP literals, loopback/private/local/internal hosts, userinfo, and non-80/443 ports.
    public static func isPublicHttpOrHttpsURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 2_048,
              !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.user == nil,
              components.password == nil,
              let rawHost = components.host,
              !rawHost.isEmpty else {
            return nil
        }
        if let port = components.port, port != 80 && port != 443 {
            return nil
        }
        let host = stripBrackets(rawHost.lowercased())
        // Reject any IPv4/IPv6 literal, single-label host, or private/local/internal domain.
        if parseIPv4(host) != nil || parseIPv6(host) != nil {
            return nil
        }
        guard host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else {
            return nil
        }
        guard classifyHost(host) == .publicHost else {
            return nil
        }
        return components.url
    }

    // MARK: - Host Classification & IPv4/IPv6 Parsing

    private enum HostClass: Equatable {
        case forbidden
        case localOrPrivate
        case publicHost
    }

    private static func classifyHost(_ rawHost: String) -> HostClass {
        let host = stripBrackets(rawHost.lowercased())
        guard !host.isEmpty,
              !host.contains("%"),
              !host.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }) else {
            return .forbidden
        }

        // Block known cloud metadata & internal suffixes unconditionally.
        if host == "metadata.google.internal"
            || host == "metadata"
            || host.hasSuffix(".internal")
            || host.hasSuffix(".arpa") {
            return .forbidden
        }

        // Check IPv4 literals (including decimal/hex/octal/short forms via inet_aton).
        if let ipv4 = parseIPv4(host) {
            return classifyIPv4(ipv4)
        }

        // Check IPv6 literals (including IPv4-mapped ::ffff:a.b.c.d).
        if let ipv6 = parseIPv6(host) {
            return classifyIPv6(ipv6)
        }

        // Hostname checks for loopback / mDNS .local.
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local") {
            return .localOrPrivate
        }

        // Reject single-label non-FQDN hostnames as non-public to prevent intranet SSRF.
        if !host.contains(".") {
            return .forbidden
        }

        return .publicHost
    }

    private static func classifyIPv4(_ addrHostOrder: UInt32) -> HostClass {
        let b0 = (addrHostOrder >> 24) & 0xFF
        let b1 = (addrHostOrder >> 16) & 0xFF

        // 0.0.0.0/8 (unspecified / "this network") -> ALWAYS FORBIDDEN
        if b0 == 0 {
            return .forbidden
        }
        // 169.254.0.0/16 (link-local & cloud metadata 169.254.169.254) -> ALWAYS FORBIDDEN
        if b0 == 169 && b1 == 254 {
            return .forbidden
        }
        // 224.0.0.0/4 (multicast) & 240.0.0.0/4 (reserved/broadcast) -> ALWAYS FORBIDDEN
        if b0 >= 224 {
            return .forbidden
        }
        // 100.64.0.0/10 (CGNAT) -> FORBIDDEN (not RFC 1918 LAN, not public)
        if b0 == 100 && (b1 & 0xC0) == 64 {
            return .forbidden
        }
        // 127.0.0.0/8 (loopback) -> localOrPrivate
        if b0 == 127 {
            return .localOrPrivate
        }
        // RFC 1918 private LAN ranges: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if b0 == 10 {
            return .localOrPrivate
        }
        if b0 == 172 && (16...31).contains(b1) {
            return .localOrPrivate
        }
        if b0 == 192 && b1 == 168 {
            return .localOrPrivate
        }
        return .publicHost
    }

    private static func classifyIPv6(_ bytes: [UInt8]) -> HostClass {
        guard bytes.count == 16 else { return .forbidden }

        // :: (unspecified) -> ALWAYS FORBIDDEN
        if bytes.allSatisfy({ $0 == 0 }) {
            return .forbidden
        }
        // ::1 (loopback) -> localOrPrivate
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
            return .localOrPrivate
        }
        // fe80::/10 (link-local) -> ALWAYS FORBIDDEN
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 {
            return .forbidden
        }
        // ff00::/8 (multicast) -> ALWAYS FORBIDDEN
        if bytes[0] == 0xFF {
            return .forbidden
        }
        // IPv4-mapped IPv6 ::ffff:a.b.c.d -> delegate to IPv4 classifier
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return classifyIPv4(v4)
        }
        // fc00::/7 (unique local IPv6 LAN) -> localOrPrivate
        if (bytes[0] & 0xFE) == 0xFC {
            return .localOrPrivate
        }
        return .publicHost
    }

    private static func parseIPv4(_ host: String) -> UInt32? {
        guard !host.isEmpty, !host.contains(":") else { return nil }
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 {
            return UInt32(bigEndian: addr.s_addr)
        }
        // Catch numeric/short/hex/octal IPv4 encodings (e.g. 2852039166, 0x7f000001, 127.1).
        let isAllIPv4LikeChars = host.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
                || scalar == "." || scalar == "x" || scalar == "X"
        }
        if isAllIPv4LikeChars && inet_aton(host, &addr) != 0 {
            return UInt32(bigEndian: addr.s_addr)
        }
        return nil
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        guard host.contains(":") else { return nil }
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else {
            return nil
        }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func stripBrackets(_ host: String) -> String {
        if host.hasPrefix("[") && host.hasSuffix("]") {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    private static func normalizedHost(_ rawHost: String?) -> String {
        var host = (rawHost ?? "").lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func appendPathSuffix(base: URL, suffix: String) throws -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw AiFailure(kind: .endpointBlocked)
        }
        let normalized = trimTrailingSlashes(components.path)
        if normalized.hasSuffix(suffix) {
            components.path = normalized
        } else {
            components.path = normalized + suffix
        }
        guard let url = components.url else {
            throw AiFailure(kind: .endpointBlocked)
        }
        return url
    }
}
