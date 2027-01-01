import Foundation
import HoyiData
import Security

/// Identifies which LAN ecosystem server is being configured or advertised.
public enum LanServiceKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case beanShelf = "beanshelf"
    case openMcp = "open_mcp"
    case shotCamera = "shot_camera"

    /// Apple Bonjour / DNS-SD service type (without trailing dot, matching `NSBonjourServices`).
    public var serviceType: String {
        switch self {
        case .beanShelf: return "_openhoyi-sync._tcp"
        case .openMcp: return "_openhoyi-mcp._tcp"
        case .shotCamera: return "_openhoyi-cam._tcp"
        }
    }

    public var serviceNamePrefix: String {
        switch self {
        case .beanShelf: return "OpenHOYI-"
        case .openMcp: return "OpenHOYI-MCP-"
        case .shotCamera: return "OpenHOYI-Cam-"
        }
    }

    public func defaultPort(for mode: AppRuntimeMode) -> UInt16 {
        switch (self, mode) {
        case (.beanShelf, .live): return LanWireIdentity.liveBeanShelfPort
        case (.beanShelf, .mock): return LanWireIdentity.mockBeanShelfPort
        case (.openMcp, .live): return LanWireIdentity.liveOpenMcpPort
        case (.openMcp, .mock): return LanWireIdentity.mockOpenMcpPort
        case (.shotCamera, .live): return LanWireIdentity.liveShotCameraPort
        case (.shotCamera, .mock): return LanWireIdentity.mockShotCameraPort
        }
    }
}

/// Device form-factor default for the local non-backed-up LAN display alias
/// (avoids iOS 16+ genericized `UIDevice.current.name`).
public enum LanDeviceClass: String, Codable, Equatable, Hashable, Sendable {
    case iPad
    case iPhone

    public var defaultDisplayName: String {
        switch self {
        case .iPad: return "OpenHOYI iPad"
        case .iPhone: return "OpenHOYI iPhone"
        }
    }
}

/// Wire-level LAN identity completely decoupled from the self-signed `PRODUCT_BUNDLE_IDENTIFIER`.
///
/// NEVER reads `Bundle.main.bundleIdentifier`. Fixed mapping:
/// - `.live`: `io.openhoyi.mobile` / `release` (`:19731` BeanShelf, `:19733` Open MCP)
/// - `.mock`: `io.openhoyi.mobile.mock` / `mock` (`:19732` BeanShelf, `:19734` Open MCP)
public struct LanWireIdentity: Equatable, Hashable, Sendable {
    public static let liveServerAppId = "io.openhoyi.mobile"
    public static let mockServerAppId = "io.openhoyi.mobile.mock"
    public static let liveServerBuildType = "release"
    public static let mockServerBuildType = "mock"

    public static let liveBeanShelfPort: UInt16 = 19731
    public static let mockBeanShelfPort: UInt16 = 19732
    public static let liveOpenMcpPort: UInt16 = 19733
    public static let mockOpenMcpPort: UInt16 = 19734
    public static let liveShotCameraPort: UInt16 = 19735
    public static let mockShotCameraPort: UInt16 = 19736

    public static let maxBonjourDisplayNameBytes = 32
    public static let maxBonjourServerIdBytes = 64
    public static let maxBonjourAppIdBytes = 64
    public static let maxBonjourBuildTypeBytes = 24
    public static let maxDisplayAliasChars = 48

    public let mode: AppRuntimeMode
    public let deviceClass: LanDeviceClass
    public let serverAppId: String
    public let serverBuildType: String
    public let beanShelfDefaultPort: UInt16
    public let openMcpDefaultPort: UInt16
    public let shotCameraDefaultPort: UInt16
    public let displayName: String
    public let bonjourDisplayName: String

    public init(
        mode: AppRuntimeMode,
        deviceClass: LanDeviceClass,
        serverAppId: String,
        serverBuildType: String,
        beanShelfDefaultPort: UInt16,
        openMcpDefaultPort: UInt16,
        shotCameraDefaultPort: UInt16? = nil,
        displayName: String
    ) {
        self.mode = mode
        self.deviceClass = deviceClass
        self.serverAppId = serverAppId
        self.serverBuildType = serverBuildType
        self.beanShelfDefaultPort = beanShelfDefaultPort
        self.openMcpDefaultPort = openMcpDefaultPort
        self.shotCameraDefaultPort = shotCameraDefaultPort ?? (mode == .live ? Self.liveShotCameraPort : Self.mockShotCameraPort)
        self.displayName = displayName
        self.bonjourDisplayName = Self.truncateUTF8(displayName, maxBytes: Self.maxBonjourDisplayNameBytes)
    }

    public static func forMode(
        _ mode: AppRuntimeMode,
        deviceClass: LanDeviceClass = .iPad,
        customAlias: String? = nil
    ) -> LanWireIdentity {
        let resolvedDisplayName = sanitizeAlias(customAlias) ?? deviceClass.defaultDisplayName
        switch mode {
        case .live:
            return LanWireIdentity(
                mode: .live,
                deviceClass: deviceClass,
                serverAppId: liveServerAppId,
                serverBuildType: liveServerBuildType,
                beanShelfDefaultPort: liveBeanShelfPort,
                openMcpDefaultPort: liveOpenMcpPort,
                shotCameraDefaultPort: liveShotCameraPort,
                displayName: resolvedDisplayName
            )
        case .mock:
            return LanWireIdentity(
                mode: .mock,
                deviceClass: deviceClass,
                serverAppId: mockServerAppId,
                serverBuildType: mockServerBuildType,
                beanShelfDefaultPort: mockBeanShelfPort,
                openMcpDefaultPort: mockOpenMcpPort,
                shotCameraDefaultPort: mockShotCameraPort,
                displayName: resolvedDisplayName
            )
        }
    }

    public func defaultPort(for service: LanServiceKind) -> UInt16 {
        switch service {
        case .beanShelf: return beanShelfDefaultPort
        case .openMcp: return openMcpDefaultPort
        case .shotCamera: return shotCameraDefaultPort
        }
    }

    /// Sanitizes user-edited display alias (strips control characters, collapses whitespace, bounds length).
    public static func sanitizeAlias(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let strippedScalars = raw.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return " "
            }
            return Character(scalar)
        }
        let collapsed = String(strippedScalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= maxDisplayAliasChars {
            return collapsed
        }
        return String(collapsed.prefix(maxDisplayAliasChars))
    }

    /// Truncates `value` strictly to `<= maxBytes` UTF-8 bytes without splitting any Unicode scalar or grapheme cluster.
    public static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if value.utf8.count <= maxBytes {
            return value
        }
        var result = ""
        result.reserveCapacity(min(value.count, maxBytes))
        var usedBytes = 0
        for character in value {
            let charBytes = character.utf8.count
            if usedBytes + charBytes > maxBytes {
                break
            }
            result.append(character)
            usedBytes += charBytes
        }
        return result
    }
}

/// Device-local non-backed-up store persisting optional LAN display name alias and independent
/// per-service `serverId` under preference group `"lan_device_identity"` (excluded from cross-device backups).
public actor LanDeviceIdentityStore {
    public static let preferenceGroup = "lan_device_identity"
    public static let aliasKey = "alias"
    public static let beanShelfServerIdKey = "beanshelf_server_id"
    public static let openMcpServerIdKey = "open_mcp_server_id"
    public static let shotCameraServerIdKey = "shot_camera_server_id"

    private let preferencesStore: PreferencesStore

    public init(sandbox: StorageSandbox) {
        self.preferencesStore = PreferencesStore(sandbox: sandbox)
    }

    public init(preferencesStore: PreferencesStore) {
        self.preferencesStore = preferencesStore
    }

    public func readAlias() async throws -> String? {
        let entries = try await preferencesStore.readEntries(group: Self.preferenceGroup)
        guard case .string(let raw) = entries[Self.aliasKey] else { return nil }
        return LanWireIdentity.sanitizeAlias(raw)
    }

    @discardableResult
    public func writeAlias(_ alias: String?) async throws -> String? {
        var entries = try await preferencesStore.readEntries(group: Self.preferenceGroup)
        let sanitized = LanWireIdentity.sanitizeAlias(alias)
        if let sanitized {
            entries[Self.aliasKey] = .string(sanitized)
        } else {
            entries.removeValue(forKey: Self.aliasKey)
        }
        try await preferencesStore.writeEntries(entries, group: Self.preferenceGroup)
        return sanitized
    }

    public func resolvedIdentity(
        mode: AppRuntimeMode,
        deviceClass: LanDeviceClass = .iPad
    ) async throws -> LanWireIdentity {
        let alias = try await readAlias()
        return LanWireIdentity.forMode(mode, deviceClass: deviceClass, customAlias: alias)
    }

    /// Returns a durable, per-sandbox, per-service random `serverId` (never included in backups).
    /// - `.beanShelf`: `"hoyi-srv-<uuid>"`
    /// - `.openMcp`: `"ohmcp-srv-<16 lowercase hex>"`
    /// - `.shotCamera`: `"ohcam-srv-<16 lowercase hex>"`
    public func serverId(for service: LanServiceKind) async throws -> String {
        let key: String
        switch service {
        case .beanShelf: key = Self.beanShelfServerIdKey
        case .openMcp: key = Self.openMcpServerIdKey
        case .shotCamera: key = Self.shotCameraServerIdKey
        }
        var entries = try await preferencesStore.readEntries(group: Self.preferenceGroup)
        if case .string(let existing) = entries[key],
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing
        }
        let generated = Self.generateServerId(for: service)
        entries[key] = .string(generated)
        try await preferencesStore.writeEntries(entries, group: Self.preferenceGroup)
        return generated
    }

    public static func generateServerId(for service: LanServiceKind) -> String {
        switch service {
        case .beanShelf:
            return "hoyi-srv-\(UUID().uuidString.lowercased())"
        case .openMcp:
            return "ohmcp-srv-\(randomLowerHex(byteCount: 8))"
        case .shotCamera:
            return "ohcam-srv-\(randomLowerHex(byteCount: 8))"
        }
    }

    private static func randomLowerHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: max(1, byteCount))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // Fallback to UUID entropy if SecRandomCopyBytes is unavailable in unusual environments.
            let fallback = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            return String(fallback.prefix(byteCount * 2))
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
