import Foundation
@preconcurrency import Network
#if canImport(Darwin)
import Darwin
#endif

/// Configuration for advertising an OpenHOYI LAN service via `NWListener.Service` + `NWTXTRecord`.
public struct BonjourServiceConfig: Equatable, Hashable, Sendable {
    public let serviceKind: LanServiceKind
    public let protocolVersion: Int
    public let serverId: String
    public let wireIdentity: LanWireIdentity
    public let endpointPath: String?
    public let extraTXT: [String: String]

    public init(
        serviceKind: LanServiceKind,
        protocolVersion: Int = 1,
        serverId: String,
        wireIdentity: LanWireIdentity,
        endpointPath: String? = nil,
        extraTXT: [String: String] = [:]
    ) {
        self.serviceKind = serviceKind
        self.protocolVersion = protocolVersion
        self.serverId = serverId
        self.wireIdentity = wireIdentity
        self.endpointPath = endpointPath
        self.extraTXT = extraTXT
    }

    public var serviceType: String {
        BonjourServiceAdvertiser.normalizeServiceType(serviceKind.serviceType)
    }

    public var serviceName: String {
        BonjourServiceAdvertiser.buildServiceName(
            prefix: serviceKind.serviceNamePrefix,
            serverId: serverId
        )
    }
}

/// Builds Apple `NWListener.Service` + `NWTXTRecord` descriptors matching upstream BeanShelf (`_openhoyi-sync._tcp`)
/// and Open MCP (`_openhoyi-mcp._tcp`) TXT contracts, and classifies local-network permission / port-conflict faults.
public enum BonjourServiceAdvertiser {
    /// Apple `kDNSServiceErr_PolicyDenied` (`-65570`) reported when iOS Local Network permission is denied.
    public static let dnsServicePolicyDeniedCode: Int32 = -65570

    public static func normalizeServiceType(_ raw: String) -> String {
        raw.hasSuffix(".") ? String(raw.dropLast()) : raw
    }

    public static func buildServiceName(prefix: String, serverId: String) -> String {
        let alnum = serverId.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        }
        let cleaned = String(String.UnicodeScalarView(alnum))
        let suffix = cleaned.isEmpty ? "000000" : String(cleaned.suffix(6))
        return "\(prefix)\(suffix)"
    }

    /// Deterministic TXT dictionary matching Android NSD TXT attributes:
    /// `v`, `sid` (`<=64B`), `app` (`<=64B`), `bt` (`<=24B`), `dn` (`<=32B` UTF-8), optional `path`.
    public static func buildTXTDictionary(config: BonjourServiceConfig) -> [String: String] {
        var dict: [String: String] = [
            "v": String(config.protocolVersion),
            "sid": LanWireIdentity.truncateUTF8(config.serverId, maxBytes: LanWireIdentity.maxBonjourServerIdBytes),
            "app": LanWireIdentity.truncateUTF8(config.wireIdentity.serverAppId, maxBytes: LanWireIdentity.maxBonjourAppIdBytes),
            "bt": LanWireIdentity.truncateUTF8(config.wireIdentity.serverBuildType, maxBytes: LanWireIdentity.maxBonjourBuildTypeBytes),
            "dn": LanWireIdentity.truncateUTF8(config.wireIdentity.displayName, maxBytes: LanWireIdentity.maxBonjourDisplayNameBytes),
        ]
        if let path = config.endpointPath, !path.isEmpty {
            dict["path"] = LanWireIdentity.truncateUTF8(path, maxBytes: 64)
        }
        for key in config.extraTXT.keys.sorted() {
            guard dict[key] == nil, let value = config.extraTXT[key], !value.isEmpty else { continue }
            dict[key] = LanWireIdentity.truncateUTF8(value, maxBytes: 64)
        }
        return dict
    }

    public static func makeTXTRecord(config: BonjourServiceConfig) -> NWTXTRecord {
        let dict = buildTXTDictionary(config: config)
        var record = NWTXTRecord()
        for key in dict.keys.sorted() {
            if let value = dict[key] {
                record[key] = value
            }
        }
        return record
    }

    public static func makeListenerService(config: BonjourServiceConfig) -> NWListener.Service {
        NWListener.Service(
            name: config.serviceName,
            type: config.serviceType,
            domain: nil,
            txtRecord: makeTXTRecord(config: config)
        )
    }

    public static func isLocalNetworkPermissionDenied(_ error: NWError) -> Bool {
        switch error {
        case .dns(let dnsCode):
            return isLocalNetworkPermissionDenied(posixErrorCode: nil, dnsErrorCode: Int32(dnsCode))
        case .posix(let posixCode):
            return isLocalNetworkPermissionDenied(posixErrorCode: posixCode.rawValue, dnsErrorCode: nil)
        default:
            return false
        }
    }

    public static func isLocalNetworkPermissionDenied(posixErrorCode: Int32?, dnsErrorCode: Int32?) -> Bool {
        if let dnsErrorCode, dnsErrorCode == dnsServicePolicyDeniedCode {
            return true
        }
        if let posixErrorCode {
            #if canImport(Darwin)
            if posixErrorCode == EACCES || posixErrorCode == EPERM {
                return true
            }
            #else
            if posixErrorCode == 13 || posixErrorCode == 1 {
                return true
            }
            #endif
        }
        return false
    }

    public static func isAddressAlreadyInUse(_ error: NWError) -> Bool {
        if case .posix(let posixCode) = error {
            return posixCode == .EADDRINUSE
        }
        return false
    }
}
