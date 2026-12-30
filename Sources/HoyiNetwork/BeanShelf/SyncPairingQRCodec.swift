import Foundation

public enum SyncPairingQRError: Error, Equatable, Sendable {
    case emptyHost
    case invalidPort(Int)
    case emptyServerId
}

/// Offline BeanShelf pairing QR payload (`openhoyi://sync-pair?v=1&host=...&port=...&pin=...&sid=...&app=...&bt=...&dn=...`).
public struct SyncPairingQRPayload: Equatable, Hashable, Sendable {
    public let protocolVersion: Int
    public let host: String
    public let port: Int
    public let pin: String
    public let serverId: String
    public let serverAppId: String
    public let serverBuildType: String
    public let deviceName: String

    public init(
        protocolVersion: Int = SyncProtocol.protocolVersion,
        host: String,
        port: Int,
        pin: String = "",
        serverId: String,
        serverAppId: String = "",
        serverBuildType: String = "",
        deviceName: String = ""
    ) {
        self.protocolVersion = protocolVersion
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.pin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverId = serverId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverAppId = serverAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverBuildType = serverBuildType.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(
        protocolVersion: Int = SyncProtocol.protocolVersion,
        host: String,
        port: UInt16,
        pin: String = "",
        serverId: String,
        wireIdentity: LanWireIdentity
    ) {
        self.init(
            protocolVersion: protocolVersion,
            host: host,
            port: Int(port),
            pin: pin,
            serverId: serverId,
            serverAppId: wireIdentity.serverAppId,
            serverBuildType: wireIdentity.serverBuildType,
            deviceName: wireIdentity.displayName
        )
    }
}

/// Encodes and decodes BeanShelf offline pairing QR URIs compatible with Android `PairingQrCodec`.
public enum SyncPairingQRCodec {
    public static let scheme = "openhoyi"
    public static let hostAuthority = "sync-pair"
    public static let prefix = "\(scheme)://\(hostAuthority)"

    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    public static func encode(_ payload: SyncPairingQRPayload) throws -> String {
        guard !payload.host.isEmpty else {
            throw SyncPairingQRError.emptyHost
        }
        guard (1...65_535).contains(payload.port) else {
            throw SyncPairingQRError.invalidPort(payload.port)
        }
        guard !payload.serverId.isEmpty else {
            throw SyncPairingQRError.emptyServerId
        }

        let resolvedVersion = payload.protocolVersion > 0 ? payload.protocolVersion : SyncProtocol.protocolVersion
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

    public static func decode(_ uri: String) -> SyncPairingQRPayload? {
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

        return SyncPairingQRPayload(
            protocolVersion: version,
            host: host,
            port: port,
            pin: params["pin"] ?? "",
            serverId: sid,
            serverAppId: params["app"] ?? "",
            serverBuildType: params["bt"] ?? "",
            deviceName: params["dn"] ?? ""
        )
    }

    private static func percentEncodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? value
    }

    private static func percentDecodeQueryValue(_ value: String) -> String {
        // Accept '+' as space for seamless interoperability with Java URLEncoder.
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
