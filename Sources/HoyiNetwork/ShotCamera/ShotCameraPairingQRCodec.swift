import Foundation

/// Offline Shot Camera pairing QR payload (`openhoyi://cam-pair?v=1&host=...&port=...&pin=...&sid=...&dn=...`).
public struct ShotCameraPairingQRPayload: Equatable, Hashable, Sendable {
    public let version: Int
    public let serverId: String
    public let host: String
    public let port: Int
    public let pin: String
    public let deviceName: String
    public let serverAppId: String
    public let serverBuildType: String

    public init(
        version: Int = ShotCameraProtocol.protocolVersion,
        serverId: String,
        host: String,
        port: Int,
        pin: String = "",
        deviceName: String = "",
        serverAppId: String = "",
        serverBuildType: String = ""
    ) {
        self.version = version
        self.serverId = serverId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.pin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverAppId = serverAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverBuildType = serverBuildType.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(
        version: Int = ShotCameraProtocol.protocolVersion,
        serverId: String,
        host: String,
        port: UInt16,
        pin: String = "",
        wireIdentity: LanWireIdentity
    ) {
        self.init(
            version: version,
            serverId: serverId,
            host: host,
            port: Int(port),
            pin: pin,
            deviceName: wireIdentity.displayName,
            serverAppId: wireIdentity.serverAppId,
            serverBuildType: wireIdentity.serverBuildType
        )
    }

    /// Returns `true` when `host` satisfies the private LAN allowlist and `port` is a valid TCP port.
    public var isAllowedLanTarget: Bool {
        ShotCameraLanAddressPolicy.isAllowedPrivateHost(host) && (1...65_535).contains(port)
    }
}

/// Encodes and decodes `openhoyi://cam-pair?v=1&...` offline pairing QR URIs.
public enum ShotCameraPairingQRCodec {
    public static let scheme = "openhoyi"
    public static let hostAuthority = "cam-pair"
    public static let prefix = "\(scheme)://\(hostAuthority)"

    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    public static func encode(_ payload: ShotCameraPairingQRPayload) -> String {
        let resolvedVersion = payload.version > 0 ? payload.version : ShotCameraProtocol.protocolVersion
        var parts: [String] = [
            "v=\(resolvedVersion)",
            "host=\(percentEncodeQueryValue(payload.host))",
            "port=\(payload.port)",
        ]
        if !payload.pin.isEmpty {
            parts.append("pin=\(percentEncodeQueryValue(payload.pin))")
        }
        parts.append("sid=\(percentEncodeQueryValue(payload.serverId))")
        if !payload.serverAppId.isEmpty {
            parts.append("app=\(percentEncodeQueryValue(payload.serverAppId))")
        }
        if !payload.serverBuildType.isEmpty {
            parts.append("bt=\(percentEncodeQueryValue(payload.serverBuildType))")
        }
        if !payload.deviceName.isEmpty {
            parts.append("dn=\(percentEncodeQueryValue(payload.deviceName))")
        }
        return "\(prefix)?\(parts.joined(separator: "&"))"
    }

    public static func decode(_ uri: String) -> ShotCameraPairingQRPayload? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let requiredPrefix = "\(prefix)?"
        guard trimmed.hasPrefix(requiredPrefix) else { return nil }
        let query = String(trimmed.dropFirst(requiredPrefix.count))
        let params = parseQuery(query)

        guard let versionStr = params["v"],
              let portStr = params["port"],
              let version = Int(versionStr),
              let port = Int(portStr),
              version > 0,
              (1...65_535).contains(port) else {
            return nil
        }

        let host = (params["host"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sid = (params["sid"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !sid.isEmpty else {
            return nil
        }

        return ShotCameraPairingQRPayload(
            version: version,
            serverId: sid,
            host: host,
            port: port,
            pin: params["pin"] ?? "",
            deviceName: params["dn"] ?? "",
            serverAppId: params["app"] ?? "",
            serverBuildType: params["bt"] ?? ""
        )
    }

    private static func percentEncodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? value
    }

    private static func percentDecodeQueryValue(_ value: String) -> String {
        let withSpaces = value.replacingOccurrences(of: "+", with: "%20")
        return withSpaces.removingPercentEncoding ?? ""
    }

    private static func parseQuery(_ query: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            guard let eq = pair.firstIndex(of: "="), eq > pair.startIndex else { continue }
            let key = percentDecodeQueryValue(String(pair[..<eq]))
            let value = percentDecodeQueryValue(String(pair[pair.index(after: eq)...]))
            if !key.isEmpty {
                out[key] = value
            }
        }
        return out
    }
}
