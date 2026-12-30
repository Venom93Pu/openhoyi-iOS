import CoreFoundation
import CryptoKit
import Foundation
import Security

// MARK: - Swift 6 Sendable JSON Value

/// Sendable JSON AST enabling strict Swift 6 actor-safe serialization and inspection
/// without passing non-Sendable `[String: Any]` dictionaries across actor boundaries.
public enum OpenMcpJSONValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([OpenMcpJSONValue])
    case object([String: OpenMcpJSONValue])

    public subscript(_ key: String) -> OpenMcpJSONValue? {
        guard case .object(let dict) = self else { return nil }
        return dict[key]
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var int64Value: Int64? {
        if case .int(let n) = self { return n }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let n): return Double(n)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var arrayValue: [OpenMcpJSONValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    public var objectValue: [String: OpenMcpJSONValue]? {
        if case .object(let dict) = self { return dict }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public static func fromFoundation(_ raw: Any) -> OpenMcpJSONValue {
        if raw is NSNull {
            return .null
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let num = raw as? NSNumber {
            #if canImport(CoreFoundation)
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            if !CFNumberIsFloatType(num) {
                return .int(num.int64Value)
            }
            #endif
            let d = num.doubleValue
            if d.isFinite && d.rounded(.towardZero) == d,
               d >= Double(Int64.min), d <= Double(Int64.max),
               let exact = Int64(exactly: d),
               !(raw is Double || raw is Float) {
                return .int(exact)
            }
            return .double(d.isFinite ? d : 0.0)
        }
        if let arr = raw as? [Any] {
            return .array(arr.map(Self.fromFoundation))
        }
        if let dict = raw as? [String: Any] {
            var mapped: [String: OpenMcpJSONValue] = [:]
            mapped.reserveCapacity(dict.count)
            for (k, v) in dict {
                mapped[k] = Self.fromFoundation(v)
            }
            return .object(mapped)
        }
        return .null
    }

    public func toFoundation() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let b):
            return NSNumber(value: b)
        case .int(let n):
            return NSNumber(value: n)
        case .double(let d):
            return NSNumber(value: d.isFinite ? d : 0.0)
        case .string(let s):
            return s
        case .array(let arr):
            return arr.map { $0.toFoundation() }
        case .object(let dict):
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = v.toFoundation()
            }
            return out
        }
    }

    public static func parse(data: Data) throws -> OpenMcpJSONValue {
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return fromFoundation(obj)
    }

    public static func parse(string: String) throws -> OpenMcpJSONValue {
        try parse(data: Data(string.utf8))
    }

    public func encodeData(prettyPrinted: Bool = false) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            options.insert(.prettyPrinted)
        }
        switch self {
        case .object, .array:
            return try JSONSerialization.data(withJSONObject: toFoundation(), options: options)
        default:
            options.insert(.fragmentsAllowed)
            return try JSONSerialization.data(withJSONObject: toFoundation(), options: options)
        }
    }

    public func encodeString(prettyPrinted: Bool = false) -> String {
        guard let data = try? encodeData(prettyPrinted: prettyPrinted),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

// MARK: - Open MCP Protocol Constants & Security Helpers

/// Wire protocol constants, version negotiation, bearer token generation/verification,
/// and resource/event identifiers for the OpenHOYI Open MCP Server (Streamable HTTP + SSE).
public enum OpenMcpProtocol {
    public static let defaultProtocolVersion = "2025-03-26"
    public static let supportedProtocolVersions: Set<String> = [
        "2025-03-26",
        "2025-06-18",
        "2024-11-05",
    ]
    public static let pairProtocolVersion = 1

    public static let defaultPortRelease: UInt16 = LanWireIdentity.liveOpenMcpPort // 19733
    public static let defaultPortMock: UInt16 = LanWireIdentity.mockOpenMcpPort // 19734

    public static let serviceType = "_openhoyi-mcp._tcp"
    public static let serviceNamePrefix = "OpenHOYI-MCP-"

    public static let mcpPath = "/v1/mcp"
    public static let pairHelloPath = "/v1/mcp-pair/hello"
    public static let pairRequestPath = "/v1/mcp-pair/request"
    public static let pairPollPath = "/v1/mcp-pair/poll"

    public static let headerSessionId = "Mcp-Session-Id"
    public static let headerLastEventId = "Last-Event-ID"
    public static let headerAuthorization = "Authorization"

    public static let maxBodyBytes = HoyiHTTPLimits.openMcpMaxBodyBytes
    public static let maxHeaderBytes = HoyiHTTPLimits.defaultMaxHeaderBytes
    public static let maxHeaderCount = HoyiHTTPLimits.defaultMaxHeaderCount
    public static let readTimeoutMs: Int64 = HoyiHTTPLimits.defaultReadTimeoutMs

    public static let maxSessions = 16
    public static let sessionIdleTTLMs: Int64 = 30 * 60 * 1_000
    public static let maxSseConnections = 8
    public static let sseQueueCapacity = 64
    public static let sseKeepaliveMs: Int64 = 25_000

    public static let maxEventLogSize = 200
    public static let maxProposalInboxSize = 20
    public static let maxAuditLogSize = 200

    public static let pairPinTTLMs: Int64 = 60_000
    public static let pairMaxFailures = 5
    public static let pairLockoutMs: Int64 = 300_000

    public static let pairStatusPending = "PENDING_APPROVAL"
    public static let pairStatusApproved = "APPROVED"
    public static let pairStatusRejected = "REJECTED"
    public static let pairStatusExpired = "EXPIRED"

    public static let resourceEvents = "openhoyi://events"
    public static let resourceTelemetryLive = "openhoyi://telemetry/live"

    public static let eventShotCompleted = "shot.completed"
    public static let eventShotUpdated = "shot.updated"
    public static let eventShotReverted = "shot.reverted"
    public static let eventProposalResolved = "proposal.resolved"
    public static let eventDeviceOnline = "device.online"
    public static let eventDeviceOffline = "device.offline"
    public static let eventAlarmRaised = "alarm.raised"
    public static let eventAlarmCleared = "alarm.cleared"

    public static let allEventTypes: Set<String> = [
        eventShotCompleted,
        eventShotUpdated,
        eventShotReverted,
        eventProposalResolved,
        eventDeviceOnline,
        eventDeviceOffline,
        eventAlarmRaised,
        eventAlarmCleared,
    ]

    public static let serverInstructions =
        "OpenHOYI is an espresso & pour-over companion app for HOYI coffee machines, Bluetooth scales, " +
        "bean inventory, and extraction recipes. Units: pressure in bar, temperature in °C, weight/dose in g, " +
        "water in mL, flow in mL/s or g/s, timestamps in Unix epoch ms. " +
        "Call list_extraction_history first to obtain exact shotId values before calling get_extraction_samples. " +
        "Call list_beans first to obtain exact beanId/batchId values before calling get_bean_detail or editing beans. " +
        "Call get_curve_document before replacing or copying a curve. " +
        "UNKNOWN shot status is not a confirmed completed extraction. " +
        "All propose_* tools queue drafts for in-app user confirmation and never save silently. " +
        "Device control is strictly limited to gated Bluetooth transport disconnect (disconnect_device, requires control:device) " +
        "and gated idle coffee machine sleep (sleep_coffee_machine, requires control:power). " +
        "Heating, brewing start/stop, emergency stop, and machine setting writes are never exposed."

    public static let bearerTokenPrefix = "ohmcp_"
    public static let bearerTokenHexLength = 48

    /// Negotiates protocol version: returns `requested` if supported, otherwise falls back to `2025-03-26`.
    public static func negotiateProtocolVersion(_ requested: String?) -> String {
        guard let trimmed = requested?.trimmingCharacters(in: .whitespacesAndNewlines),
              supportedProtocolVersions.contains(trimmed) else {
            return defaultProtocolVersion
        }
        return trimmed
    }

    /// Generates an unbiased 6-digit numeric pairing PIN (`000000...999999`) using `SecRandomCopyBytes`.
    public static func generatePin6() -> String {
        let limit: UInt32 = 1_000_000
        let threshold = UInt32.max - (UInt32.max % limit)
        while true {
            var raw: UInt32 = 0
            let status = withUnsafeMutableBytes(of: &raw) { buf in
                SecRandomCopyBytes(kSecRandomDefault, buf.count, buf.baseAddress!)
            }
            if status != errSecSuccess {
                return String(format: "%06d", Int.random(in: 0..<1_000_000))
            }
            if raw < threshold {
                return String(format: "%06d", raw % limit)
            }
        }
    }

    /// Generates a cryptographically strong bearer token (`ohmcp_<48 lowercase hex>`, 192 bits entropy).
    public static func generateBearerToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return bearerTokenPrefix + hex
    }

    public static func isValidBearerTokenFormat(_ token: String) -> Bool {
        guard token.hasPrefix(bearerTokenPrefix) else { return false }
        let suffix = token.dropFirst(bearerTokenPrefix.count)
        guard suffix.count == bearerTokenHexLength else { return false }
        return suffix.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x61 && scalar.value <= 0x66)
        }
    }

    /// Computes lowercase hex SHA-256 digest of `value` UTF-8 bytes.
    public static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time UTF-8 byte comparison to avoid timing side-channels on PINs and token digests.
    public static func constantTimeEquals(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        let maxLen = max(aBytes.count, bBytes.count)
        var diff: UInt8 = aBytes.count == bBytes.count ? 0 : 1
        for i in 0..<maxLen {
            let av = i < aBytes.count ? aBytes[i] : 0
            let bv = i < bBytes.count ? bBytes[i] : 0
            diff |= (av ^ bv)
        }
        return diff == 0
    }

    /// Verifies a raw bearer token against a stored SHA-256 hex digest in constant time.
    public static func verifyToken(_ rawToken: String, matchesSha256 expectedSha256Hex: String) -> Bool {
        guard !rawToken.isEmpty, expectedSha256Hex.count == 64 else { return false }
        let actual = sha256Hex(rawToken)
        return constantTimeEquals(actual, expectedSha256Hex.lowercased())
    }

    /// Redacts a bearer token into an irreversible display preview (`ohmcp_xxxx...xxxx`).
    public static func redactTokenPreview(_ token: String) -> String {
        LanDiagnosticRecorder.redactTokenPreview(token)
    }
}

// MARK: - 7-Level Minimal Scope Model

/// 7-level Open MCP authorization scopes.
/// New clients strictly default to `[.read]` only; deserializing legacy records NEVER implicitly grants
/// `propose`, `write:*`, `control:device`, or `control:power`.
public enum OpenMcpScope: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case read = "read"
    case propose = "propose"
    case writeNotes = "write:notes"
    case writeBeans = "write:beans"
    case writeCurves = "write:curves"
    case controlDevice = "control:device"
    case controlPower = "control:power"

    public var wire: String { rawValue }

    public static let defaultScopes: Set<OpenMcpScope> = [.read]

    public var isWriteScope: Bool {
        switch self {
        case .writeNotes, .writeBeans, .writeCurves: return true
        case .read, .propose, .controlDevice, .controlPower: return false
        }
    }

    public var isControlScope: Bool {
        switch self {
        case .controlDevice, .controlPower: return true
        case .read, .propose, .writeNotes, .writeBeans, .writeCurves: return false
        }
    }

    public static func fromWire(_ value: String?) -> OpenMcpScope? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        return allCases.first(where: { $0.wire == trimmed })
    }

    /// Parses wire scope strings strictly without ever implicitly elevating unknown or absent scopes.
    public static func parseList(_ raw: [String]?) -> Set<OpenMcpScope> {
        guard let raw, !raw.isEmpty else {
            return defaultScopes
        }
        var parsed = Set(raw.compactMap(fromWire))
        if parsed.isEmpty {
            parsed.insert(.read)
        }
        return parsed
    }

    /// Canonical wire-ordered array for deterministic JSON encoding.
    public static func sortedWires(_ scopes: Set<OpenMcpScope>) -> [String] {
        allCases.filter { scopes.contains($0) }.map(\.wire)
    }
}

// MARK: - Offline Pairing QR Codec

public enum OpenMcpPairingQRError: Error, Equatable, Sendable {
    case missingHost
    case invalidPort(UInt16)
    case missingServerId
}

/// Offline pairing QR URI codec for OpenHOYI Open MCP:
/// `openhoyi://mcp-pair?v=1&host=192.168.1.20&port=19733&pin=482916&sid=...&app=...&bt=...&dn=...&path=/v1/mcp`
public enum OpenMcpPairingQRCodec {
    public static let scheme = "openhoyi"
    public static let hostAuthority = "mcp-pair"
    public static let prefix = "\(scheme)://\(hostAuthority)"

    public struct Payload: Equatable, Hashable, Sendable {
        public let protocolVersion: Int
        public let host: String
        public let port: UInt16
        public let pin: String
        public let serverId: String
        public let serverAppId: String
        public let serverBuildType: String
        public let deviceName: String
        public let mcpPath: String

        public init(
            protocolVersion: Int = OpenMcpProtocol.pairProtocolVersion,
            host: String,
            port: UInt16,
            pin: String,
            serverId: String,
            serverAppId: String,
            serverBuildType: String,
            deviceName: String,
            mcpPath: String = OpenMcpProtocol.mcpPath
        ) {
            self.protocolVersion = protocolVersion
            self.host = host
            self.port = port
            self.pin = pin
            self.serverId = serverId
            self.serverAppId = serverAppId
            self.serverBuildType = serverBuildType
            self.deviceName = deviceName
            self.mcpPath = mcpPath
        }
    }

    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    public static func encode(_ payload: Payload) throws -> String {
        let host = payload.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw OpenMcpPairingQRError.missingHost }
        guard payload.port > 0 else { throw OpenMcpPairingQRError.invalidPort(payload.port) }
        let sid = payload.serverId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw OpenMcpPairingQRError.missingServerId }

        var parts: [String] = [
            "v=\(payload.protocolVersion)",
            "host=\(encodeComponent(host))",
            "port=\(payload.port)",
        ]
        let pin = payload.pin.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pin.isEmpty {
            parts.append("pin=\(encodeComponent(pin))")
        }
        parts.append("sid=\(encodeComponent(sid))")
        let app = payload.serverAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !app.isEmpty {
            parts.append("app=\(encodeComponent(app))")
        }
        let bt = payload.serverBuildType.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bt.isEmpty {
            parts.append("bt=\(encodeComponent(bt))")
        }
        let dn = payload.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dn.isEmpty {
            parts.append("dn=\(encodeComponent(dn))")
        }
        let path = payload.mcpPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty {
            parts.append("path=\(encodeComponent(path))")
        }
        return "\(prefix)?\(parts.joined(separator: "&"))"
    }

    public static func decode(_ uri: String?) -> Payload? {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("\(prefix)?") else {
            return nil
        }
        let query = String(raw.dropFirst(prefix.count + 1))
        let params = parseQuery(query)
        guard let versionStr = params["v"], let version = Int(versionStr), version > 0,
              let portStr = params["port"], let portInt = Int(portStr), (1...65535).contains(portInt),
              let host = params["host"]?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty,
              let sid = params["sid"]?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty else {
            return nil
        }
        let rawPath = params["path"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Payload(
            protocolVersion: version,
            host: host,
            port: UInt16(portInt),
            pin: params["pin"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            serverId: sid,
            serverAppId: params["app"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            serverBuildType: params["bt"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            deviceName: params["dn"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            mcpPath: rawPath.isEmpty ? OpenMcpProtocol.mcpPath : rawPath
        )
    }

    private static func encodeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? value
    }

    private static func parseQuery(_ query: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in query.split(separator: "&", omittingEmptySubsequences: true) {
            let s = String(part)
            let key: String
            let val: String
            if let eq = s.firstIndex(of: "=") {
                key = String(s[..<eq])
                val = String(s[s.index(after: eq)...])
            } else {
                key = s
                val = ""
            }
            let decodedKey = key.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? key
            let decodedVal = val.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? val
            result[decodedKey] = decodedVal
        }
        return result
    }
}
