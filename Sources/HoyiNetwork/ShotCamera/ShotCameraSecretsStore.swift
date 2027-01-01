import Foundation
import HoyiData
import Security

public enum ShotCameraSecretsStoreError: Error, Equatable, Sendable {
    case invalidRecord(String)
    case corruptedVaultPayload(String)
    case vaultOperationFailed(String)
}

/// Server-side record of a paired controller device authorized to call this device's Shot Camera server.
/// Persisted strictly inside `CredentialVault` under namespace `shot_camera.v1.*`.
public struct ShotCameraPairedClient: Codable, Equatable, Hashable, Sendable {
    public let clientId: String
    public let clientAppId: String
    public let clientDeviceName: String
    public let authToken: String
    public let pairedAtMs: Int64
    public let lastConnectedAtMs: Int64

    public init(
        clientId: String,
        clientAppId: String = "",
        clientDeviceName: String = "",
        authToken: String,
        pairedAtMs: Int64,
        lastConnectedAtMs: Int64? = nil
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientDeviceName = clientDeviceName
        self.authToken = authToken
        self.pairedAtMs = pairedAtMs
        self.lastConnectedAtMs = lastConnectedAtMs ?? pairedAtMs
    }

    public var uiSummary: ShotCameraPairedPeerSummary {
        let trimmed = clientDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShotCameraPairedPeerSummary(
            clientId: clientId,
            clientAppId: clientAppId,
            clientDeviceName: trimmed.isEmpty ? clientId : trimmed,
            pairedAtMs: pairedAtMs,
            lastConnectedAtMs: lastConnectedAtMs
        )
    }
}

/// UI-safe summary of a paired Shot Camera controller peer (strictly omits raw `authToken`).
public struct ShotCameraPairedPeerSummary: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { clientId }

    public let clientId: String
    public let clientAppId: String
    public let clientDeviceName: String
    public let pairedAtMs: Int64
    public let lastConnectedAtMs: Int64

    public init(
        clientId: String,
        clientAppId: String,
        clientDeviceName: String,
        pairedAtMs: Int64,
        lastConnectedAtMs: Int64
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientDeviceName = clientDeviceName
        self.pairedAtMs = pairedAtMs
        self.lastConnectedAtMs = lastConnectedAtMs
    }
}

/// Client-side record of a paired remote Shot Camera host (e.g. an iPhone running Companion Mode).
/// Persisted strictly inside `CredentialVault` under namespace `shot_camera.v1.*`.
public struct ShotCameraPairedHost: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { serverId }

    public let serverId: String
    public let deviceName: String
    public let host: String
    public let port: Int
    public let kind: ShotCameraDeviceKind
    public let mode: ShotCameraCaptureMode
    public let clientId: String
    public let authToken: String
    public let serverAppId: String
    public let serverBuildType: String
    public let pairedAtMs: Int64
    public let lastConnectedAtMs: Int64

    public init(
        serverId: String,
        deviceName: String,
        host: String,
        port: Int,
        kind: ShotCameraDeviceKind = .iphoneCompanion,
        mode: ShotCameraCaptureMode = .clip,
        clientId: String,
        authToken: String,
        serverAppId: String = "",
        serverBuildType: String = "",
        pairedAtMs: Int64,
        lastConnectedAtMs: Int64? = nil
    ) {
        self.serverId = serverId
        self.deviceName = deviceName
        self.host = host
        self.port = port
        self.kind = kind
        self.mode = mode
        self.clientId = clientId
        self.authToken = authToken
        self.serverAppId = serverAppId
        self.serverBuildType = serverBuildType
        self.pairedAtMs = pairedAtMs
        self.lastConnectedAtMs = lastConnectedAtMs ?? pairedAtMs
    }
}

/// Security-isolated actor persisting Shot Camera credentials strictly in an independent
/// `CredentialVault` namespace (`shot_camera.v1.*`), completely separate from `BeanSyncSecretsStore`
/// so camera peers can never gain BeanShelf or Full Sync authorization.
public actor ShotCameraSecretsStore {
    public static let schemaVersion = 1
    public static let keyNamespace = "shot_camera.v1."
    public static let defaultServerPeersVaultKey = "\(keyNamespace)server_peers"
    public static let defaultPairedHostsVaultKey = "\(keyNamespace)paired_hosts"
    public static let defaultOpenCameraTokensVaultKey = "\(keyNamespace)open_camera_tokens"

    private struct ServerPeersDocument: Codable, Equatable, Sendable {
        let schema: Int
        let serverId: String
        let clients: [String: ShotCameraPairedClient]
    }

    private struct PairedHostsDocument: Codable, Equatable, Sendable {
        let schema: Int
        let localClientId: String
        let hosts: [String: ShotCameraPairedHost]
    }

    private struct OpenCameraTokensDocument: Codable, Equatable, Sendable {
        let schema: Int
        let tokens: [String: String]
    }

    private let vault: any CredentialVault
    private let serverPeersKey: String
    private let pairedHostsKey: String
    private let openCameraTokensKey: String
    private let serverIdGenerator: @Sendable () -> String
    private let clientIdGenerator: @Sendable () -> String

    private var currentServerId: String
    private var pairedClientMap: [String: ShotCameraPairedClient]
    private var currentLocalClientId: String
    private var pairedHostMap: [String: ShotCameraPairedHost]
    private var openCameraTokenMap: [String: String]

    public init(
        vault: any CredentialVault,
        keyPrefix: String = ShotCameraSecretsStore.keyNamespace,
        serverIdGenerator: @escaping @Sendable () -> String = { LanDeviceIdentityStore.generateServerId(for: .shotCamera) },
        clientIdGenerator: @escaping @Sendable () -> String = { ShotCameraSecretsStore.generateLocalClientId() }
    ) throws {
        let normalizedPrefix = keyPrefix.hasSuffix(".") ? keyPrefix : "\(keyPrefix)."
        self.vault = vault
        self.serverPeersKey = "\(normalizedPrefix)server_peers"
        self.pairedHostsKey = "\(normalizedPrefix)paired_hosts"
        self.openCameraTokensKey = "\(normalizedPrefix)open_camera_tokens"
        self.serverIdGenerator = serverIdGenerator
        self.clientIdGenerator = clientIdGenerator

        // Load or initialize server-side peers document
        if let raw = try Self.readFromVault(vault, key: self.serverPeersKey) {
            let doc = try Self.decodeServerPeers(raw)
            self.currentServerId = doc.serverId
            self.pairedClientMap = doc.clients
        } else {
            let freshServerId = serverIdGenerator().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !freshServerId.isEmpty else {
                throw ShotCameraSecretsStoreError.invalidRecord("Generated serverId must be non-empty")
            }
            self.currentServerId = freshServerId
            self.pairedClientMap = [:]
            try Self.writeToVault(
                ServerPeersDocument(schema: Self.schemaVersion, serverId: freshServerId, clients: [:]),
                vault: vault,
                key: self.serverPeersKey
            )
        }

        // Load or initialize client-side paired hosts document
        if let raw = try Self.readFromVault(vault, key: self.pairedHostsKey) {
            let doc = try Self.decodePairedHosts(raw)
            self.currentLocalClientId = doc.localClientId
            self.pairedHostMap = doc.hosts
        } else {
            let freshClientId = clientIdGenerator().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !freshClientId.isEmpty else {
                throw ShotCameraSecretsStoreError.invalidRecord("Generated localClientId must be non-empty")
            }
            self.currentLocalClientId = freshClientId
            self.pairedHostMap = [:]
            try Self.writeToVault(
                PairedHostsDocument(schema: Self.schemaVersion, localClientId: freshClientId, hosts: [:]),
                vault: vault,
                key: self.pairedHostsKey
            )
        }

        // Load optional manual open-camera bearer tokens
        if let raw = try Self.readFromVault(vault, key: self.openCameraTokensKey) {
            let doc = try Self.decodeOpenCameraTokens(raw)
            self.openCameraTokenMap = doc.tokens
        } else {
            self.openCameraTokenMap = [:]
        }
    }

    // MARK: - Server-Side Paired Controller Clients

    public func serverId() -> String {
        currentServerId
    }

    public func clientAuthToken(for clientId: String) -> String? {
        pairedClientMap[clientId]?.authToken
    }

    public func findPairedClient(clientId: String) -> ShotCameraPairedClient? {
        pairedClientMap[clientId]
    }

    public func pairedClients() -> [ShotCameraPairedClient] {
        pairedClientMap.values.sorted { lhs, rhs in
            if lhs.lastConnectedAtMs != rhs.lastConnectedAtMs {
                return lhs.lastConnectedAtMs > rhs.lastConnectedAtMs
            }
            return lhs.clientId < rhs.clientId
        }
    }

    public func pairedClientSummaries() -> [ShotCameraPairedPeerSummary] {
        pairedClients().map(\.uiSummary)
    }

    public func savePairedClient(_ client: ShotCameraPairedClient) throws {
        guard !client.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !client.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShotCameraSecretsStoreError.invalidRecord("clientId and authToken must be non-blank")
        }
        var next = pairedClientMap
        next[client.clientId] = client
        try commitServerPeers(serverId: currentServerId, clients: next)
    }

    public func touchClientLastConnected(clientId: String, nowMs: Int64) throws {
        guard let cur = pairedClientMap[clientId], nowMs > cur.lastConnectedAtMs else { return }
        var next = pairedClientMap
        next[clientId] = ShotCameraPairedClient(
            clientId: cur.clientId,
            clientAppId: cur.clientAppId,
            clientDeviceName: cur.clientDeviceName,
            authToken: cur.authToken,
            pairedAtMs: cur.pairedAtMs,
            lastConnectedAtMs: nowMs
        )
        try commitServerPeers(serverId: currentServerId, clients: next)
    }

    @discardableResult
    public func unpairClient(clientId: String) throws -> Bool {
        guard pairedClientMap[clientId] != nil else { return false }
        var next = pairedClientMap
        next.removeValue(forKey: clientId)
        try commitServerPeers(serverId: currentServerId, clients: next)
        return true
    }

    // MARK: - Client-Side Paired Camera Hosts

    public func localClientId() -> String {
        currentLocalClientId
    }

    public func pairedHost(serverId: String) -> ShotCameraPairedHost? {
        pairedHostMap[serverId]
    }

    public func pairedHosts() -> [ShotCameraPairedHost] {
        pairedHostMap.values.sorted { lhs, rhs in
            if lhs.lastConnectedAtMs != rhs.lastConnectedAtMs {
                return lhs.lastConnectedAtMs > rhs.lastConnectedAtMs
            }
            return lhs.serverId < rhs.serverId
        }
    }

    public func savePairedHost(_ host: ShotCameraPairedHost) throws {
        guard !host.serverId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !host.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !host.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShotCameraSecretsStoreError.invalidRecord("serverId, clientId, and authToken must be non-blank")
        }
        var next = pairedHostMap
        next[host.serverId] = host
        try commitPairedHosts(localClientId: currentLocalClientId, hosts: next)
    }

    @discardableResult
    public func removePairedHost(serverId: String) throws -> Bool {
        guard pairedHostMap[serverId] != nil else { return false }
        var next = pairedHostMap
        next.removeValue(forKey: serverId)
        try commitPairedHosts(localClientId: currentLocalClientId, hosts: next)
        return true
    }

    public func updatePairedHostEndpoint(
        serverId: String,
        host: String,
        port: Int,
        nowMs: Int64? = nil
    ) throws {
        guard let cur = pairedHostMap[serverId] else { return }
        var next = pairedHostMap
        next[serverId] = ShotCameraPairedHost(
            serverId: cur.serverId,
            deviceName: cur.deviceName,
            host: host,
            port: port,
            kind: cur.kind,
            mode: cur.mode,
            clientId: cur.clientId,
            authToken: cur.authToken,
            serverAppId: cur.serverAppId,
            serverBuildType: cur.serverBuildType,
            pairedAtMs: cur.pairedAtMs,
            lastConnectedAtMs: nowMs ?? cur.lastConnectedAtMs
        )
        try commitPairedHosts(localClientId: currentLocalClientId, hosts: next)
    }

    // MARK: - Open Dev Camera Static Bearer Tokens

    public func bearerToken(forEndpointId endpointId: String) -> String? {
        openCameraTokenMap[endpointId]
    }

    public func saveBearerToken(_ token: String?, forEndpointId endpointId: String) throws {
        let trimmedId = endpointId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else {
            throw ShotCameraSecretsStoreError.invalidRecord("endpointId must be non-blank")
        }
        var next = openCameraTokenMap
        let cleaned = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cleaned.isEmpty {
            next.removeValue(forKey: trimmedId)
        } else {
            next[trimmedId] = cleaned
        }
        try commitOpenCameraTokens(next)
    }

    public func deleteBearerToken(forEndpointId endpointId: String) throws {
        try saveBearerToken(nil, forEndpointId: endpointId)
    }

    // MARK: - Reload

    public func reloadFromVault() throws {
        if let raw = try Self.readFromVault(vault, key: serverPeersKey) {
            let doc = try Self.decodeServerPeers(raw)
            currentServerId = doc.serverId
            pairedClientMap = doc.clients
        } else {
            let freshServerId = serverIdGenerator().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !freshServerId.isEmpty else {
                throw ShotCameraSecretsStoreError.invalidRecord("Generated serverId must be non-empty")
            }
            try commitServerPeers(serverId: freshServerId, clients: [:])
        }

        if let raw = try Self.readFromVault(vault, key: pairedHostsKey) {
            let doc = try Self.decodePairedHosts(raw)
            currentLocalClientId = doc.localClientId
            pairedHostMap = doc.hosts
        } else {
            let freshClientId = clientIdGenerator().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !freshClientId.isEmpty else {
                throw ShotCameraSecretsStoreError.invalidRecord("Generated localClientId must be non-empty")
            }
            try commitPairedHosts(localClientId: freshClientId, hosts: [:])
        }

        if let raw = try Self.readFromVault(vault, key: openCameraTokensKey) {
            let doc = try Self.decodeOpenCameraTokens(raw)
            openCameraTokenMap = doc.tokens
        } else {
            openCameraTokenMap = [:]
        }
    }

    // MARK: - Helpers

    public static func generateLocalClientId() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            let fallback = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            return "ohcam-cli-\(fallback.prefix(16))"
        }
        return "ohcam-cli-\(bytes.map { String(format: "%02x", $0) }.joined())"
    }

    private func commitServerPeers(serverId: String, clients: [String: ShotCameraPairedClient]) throws {
        if serverId == currentServerId && clients == pairedClientMap {
            return
        }
        let doc = ServerPeersDocument(schema: Self.schemaVersion, serverId: serverId, clients: clients)
        try Self.writeToVault(doc, vault: vault, key: serverPeersKey)
        currentServerId = serverId
        pairedClientMap = clients
    }

    private func commitPairedHosts(localClientId: String, hosts: [String: ShotCameraPairedHost]) throws {
        if localClientId == currentLocalClientId && hosts == pairedHostMap {
            return
        }
        let doc = PairedHostsDocument(schema: Self.schemaVersion, localClientId: localClientId, hosts: hosts)
        try Self.writeToVault(doc, vault: vault, key: pairedHostsKey)
        currentLocalClientId = localClientId
        pairedHostMap = hosts
    }

    private func commitOpenCameraTokens(_ tokens: [String: String]) throws {
        if tokens == openCameraTokenMap {
            return
        }
        let doc = OpenCameraTokensDocument(schema: Self.schemaVersion, tokens: tokens)
        try Self.writeToVault(doc, vault: vault, key: openCameraTokensKey)
        openCameraTokenMap = tokens
    }

    private static func readFromVault(_ vault: any CredentialVault, key: String) throws -> Data? {
        do {
            return try vault.read(key: key)
        } catch {
            throw ShotCameraSecretsStoreError.vaultOperationFailed("read failed: \(error)")
        }
    }

    private static func writeToVault<T: Encodable>(_ doc: T, vault: any CredentialVault, key: String) throws {
        let data: Data
        do {
            data = try ShotCameraDTOCodec.encode(doc)
        } catch {
            throw ShotCameraSecretsStoreError.vaultOperationFailed("encode failed: \(error)")
        }
        do {
            try vault.write(data, forKey: key)
        } catch {
            throw ShotCameraSecretsStoreError.vaultOperationFailed("write failed: \(error)")
        }
    }

    private static func decodeServerPeers(_ data: Data) throws -> ServerPeersDocument {
        let doc: ServerPeersDocument
        do {
            doc = try ShotCameraDTOCodec.decode(ServerPeersDocument.self, from: data)
        } catch {
            throw ShotCameraSecretsStoreError.corruptedVaultPayload("server peers decode failed: \(error)")
        }
        guard doc.schema == schemaVersion,
              !doc.serverId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShotCameraSecretsStoreError.corruptedVaultPayload("invalid server peers document")
        }
        for (clientId, client) in doc.clients {
            guard clientId == client.clientId,
                  !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !client.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ShotCameraSecretsStoreError.corruptedVaultPayload("invalid paired client \(clientId)")
            }
        }
        return doc
    }

    private static func decodePairedHosts(_ data: Data) throws -> PairedHostsDocument {
        let doc: PairedHostsDocument
        do {
            doc = try ShotCameraDTOCodec.decode(PairedHostsDocument.self, from: data)
        } catch {
            throw ShotCameraSecretsStoreError.corruptedVaultPayload("paired hosts decode failed: \(error)")
        }
        guard doc.schema == schemaVersion,
              !doc.localClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShotCameraSecretsStoreError.corruptedVaultPayload("invalid paired hosts document")
        }
        for (serverId, host) in doc.hosts {
            guard serverId == host.serverId,
                  !serverId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !host.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ShotCameraSecretsStoreError.corruptedVaultPayload("invalid paired host \(serverId)")
            }
        }
        return doc
    }

    private static func decodeOpenCameraTokens(_ data: Data) throws -> OpenCameraTokensDocument {
        let doc: OpenCameraTokensDocument
        do {
            doc = try ShotCameraDTOCodec.decode(OpenCameraTokensDocument.self, from: data)
        } catch {
            throw ShotCameraSecretsStoreError.corruptedVaultPayload("open camera tokens decode failed: \(error)")
        }
        guard doc.schema == schemaVersion else {
            throw ShotCameraSecretsStoreError.corruptedVaultPayload("unsupported token schema \(doc.schema)")
        }
        return doc
    }
}
