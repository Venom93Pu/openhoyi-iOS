import Foundation
import HoyiData

public enum BeanSyncSecretsStoreError: Error, Equatable, Sendable {
    case invalidDevice(String)
    case corruptedVaultPayload(String)
    case vaultOperationFailed(String)
}

/// Paired BeanShelf client credential record persisted strictly inside `CredentialVault`.
public struct BeanSyncPairedDevice: Equatable, Hashable, Codable, Sendable {
    public let clientId: String
    public let clientAppId: String
    public let clientVersionName: String
    public let clientDeviceName: String
    public let authToken: String
    public let pairedAtMs: Int64
    public let lastConnectedAtMs: Int64

    public init(
        clientId: String,
        clientAppId: String = "",
        clientVersionName: String = "",
        clientDeviceName: String = "",
        authToken: String,
        pairedAtMs: Int64,
        lastConnectedAtMs: Int64? = nil
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientVersionName = clientVersionName
        self.clientDeviceName = clientDeviceName
        self.authToken = authToken
        self.pairedAtMs = pairedAtMs
        self.lastConnectedAtMs = lastConnectedAtMs ?? pairedAtMs
    }
}

/// Security-isolated actor persisting BeanShelf `serverId` and paired peer HMAC `authToken`s
/// STRICTLY inside the injected `CredentialVault` (`.live` -> `KeychainCredentialVault`,
/// `.mock` -> `InMemoryCredentialVault`), with ZERO disk copy in `files/` or `network/`.
public actor BeanSyncSecretsStore {
    public static let schemaVersion = 1
    public static let defaultVaultKey = "beanshelf.sync.secrets.v1"

    private struct VaultDocument: Codable, Equatable, Sendable {
        let schema: Int
        let serverId: String
        let devices: [String: BeanSyncPairedDevice]
    }

    private let vault: any CredentialVault
    private let vaultKey: String
    private let serverIdGenerator: @Sendable () -> String
    private var currentServerId: String
    private var devices: [String: BeanSyncPairedDevice]

    public init(
        vault: any CredentialVault,
        vaultKey: String = BeanSyncSecretsStore.defaultVaultKey,
        serverIdGenerator: @escaping @Sendable () -> String = { "hoyi-srv-\(UUID().uuidString.lowercased())" }
    ) throws {
        self.vault = vault
        self.vaultKey = vaultKey
        self.serverIdGenerator = serverIdGenerator

        if let rawData = try Self.readFromVault(vault, key: vaultKey) {
            let doc = try Self.decode(rawData)
            self.currentServerId = doc.serverId
            self.devices = doc.devices
        } else {
            let freshServerId = serverIdGenerator().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !freshServerId.isEmpty else {
                throw BeanSyncSecretsStoreError.invalidDevice("Generated serverId must be non-empty")
            }
            self.currentServerId = freshServerId
            self.devices = [:]
            try Self.writeToVault(
                VaultDocument(schema: Self.schemaVersion, serverId: freshServerId, devices: [:]),
                vault: vault,
                key: vaultKey
            )
        }
    }

    // MARK: - Queries

    public func serverId() -> String {
        currentServerId
    }

    public func authToken(for clientId: String) -> String? {
        devices[clientId]?.authToken
    }

    public func findDevice(clientId: String) -> BeanSyncPairedDevice? {
        devices[clientId]
    }

    public func pairedDevices() -> [BeanSyncPairedDevice] {
        devices.values.sorted { lhs, rhs in
            if lhs.lastConnectedAtMs != rhs.lastConnectedAtMs {
                return lhs.lastConnectedAtMs > rhs.lastConnectedAtMs
            }
            return lhs.clientId < rhs.clientId
        }
    }

    // MARK: - Mutations

    public func savePairedDevice(_ device: BeanSyncPairedDevice) throws {
        guard !device.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !device.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BeanSyncSecretsStoreError.invalidDevice("clientId and authToken must be non-blank")
        }
        var next = devices
        next[device.clientId] = device
        try commit(serverId: currentServerId, devices: next)
    }

    public func touchLastConnected(clientId: String, nowMs: Int64) throws {
        guard let cur = devices[clientId], nowMs > cur.lastConnectedAtMs else { return }
        var next = devices
        next[clientId] = BeanSyncPairedDevice(
            clientId: cur.clientId,
            clientAppId: cur.clientAppId,
            clientVersionName: cur.clientVersionName,
            clientDeviceName: cur.clientDeviceName,
            authToken: cur.authToken,
            pairedAtMs: cur.pairedAtMs,
            lastConnectedAtMs: nowMs
        )
        try commit(serverId: currentServerId, devices: next)
    }

    @discardableResult
    public func unpairDevice(clientId: String) throws -> Bool {
        guard devices[clientId] != nil else { return false }
        var next = devices
        next.removeValue(forKey: clientId)
        try commit(serverId: currentServerId, devices: next)
        return true
    }

    public func reloadFromVault() throws {
        if let rawData = try Self.readFromVault(vault, key: vaultKey) {
            let doc = try Self.decode(rawData)
            currentServerId = doc.serverId
            devices = doc.devices
        } else {
            let freshServerId = serverIdGenerator().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !freshServerId.isEmpty else {
                throw BeanSyncSecretsStoreError.invalidDevice("Generated serverId must be non-empty")
            }
            try commit(serverId: freshServerId, devices: [:])
        }
    }

    // MARK: - Private Vault Serialization

    private func commit(serverId: String, devices nextDevices: [String: BeanSyncPairedDevice]) throws {
        if serverId == currentServerId && nextDevices == devices {
            return
        }
        let doc = VaultDocument(schema: Self.schemaVersion, serverId: serverId, devices: nextDevices)
        try Self.writeToVault(doc, vault: vault, key: vaultKey)
        self.currentServerId = serverId
        self.devices = nextDevices
    }

    private static func readFromVault(_ vault: any CredentialVault, key: String) throws -> Data? {
        do {
            return try vault.read(key: key)
        } catch {
            throw BeanSyncSecretsStoreError.vaultOperationFailed("read failed: \(error)")
        }
    }

    private static func writeToVault(_ doc: VaultDocument, vault: any CredentialVault, key: String) throws {
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            data = try encoder.encode(doc)
        } catch {
            throw BeanSyncSecretsStoreError.vaultOperationFailed("encode failed: \(error)")
        }
        do {
            try vault.write(data, forKey: key)
        } catch {
            throw BeanSyncSecretsStoreError.vaultOperationFailed("write failed: \(error)")
        }
    }

    private static func decode(_ data: Data) throws -> VaultDocument {
        let doc: VaultDocument
        do {
            doc = try JSONDecoder().decode(VaultDocument.self, from: data)
        } catch {
            throw BeanSyncSecretsStoreError.corruptedVaultPayload("decode failed: \(error)")
        }
        guard doc.schema == schemaVersion else {
            throw BeanSyncSecretsStoreError.corruptedVaultPayload("unsupported schema \(doc.schema)")
        }
        guard !doc.serverId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BeanSyncSecretsStoreError.corruptedVaultPayload("blank serverId")
        }
        for (clientId, dev) in doc.devices {
            guard clientId == dev.clientId,
                  !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !dev.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BeanSyncSecretsStoreError.corruptedVaultPayload("invalid paired device \(clientId)")
            }
        }
        return doc
    }
}
