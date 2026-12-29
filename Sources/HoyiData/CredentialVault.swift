import Foundation
import Security

public enum CredentialVaultError: Error, Equatable, Sendable {
    case invalidKey
    case osStatus(OSStatus)
}

public protocol CredentialVault: Sendable {
    func read(key: String) throws -> Data?
    func write(_ value: Data, forKey key: String) throws
    func delete(key: String) throws
    func allKeys() throws -> Set<String>
}

public extension CredentialVault {
    func readString(key: String) throws -> String? {
        guard let data = try read(key: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func writeString(_ value: String, forKey key: String) throws {
        try write(Data(value.utf8), forKey: key)
    }
}

/// Thread-safe in-memory credential vault for unit tests and `.mock` sandbox isolation.
public final class InMemoryCredentialVault: CredentialVault, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func read(key: String) throws -> Data? {
        guard !key.isEmpty else { throw CredentialVaultError.invalidKey }
        return lock.withLock { storage[key] }
    }

    public func write(_ value: Data, forKey key: String) throws {
        guard !key.isEmpty else { throw CredentialVaultError.invalidKey }
        lock.withLock { storage[key] = value }
    }

    public func delete(key: String) throws {
        guard !key.isEmpty else { throw CredentialVaultError.invalidKey }
        _ = lock.withLock { storage.removeValue(forKey: key) }
    }

    public func allKeys() throws -> Set<String> {
        lock.withLock { Set(storage.keys) }
    }
}

/// Apple Keychain-backed credential vault enforcing:
/// - `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
/// - `kSecAttrSynchronizable = false` (zero iCloud Keychain sync)
public struct KeychainCredentialVault: CredentialVault, Sendable {
    public let service: String

    public init(service: String) {
        precondition(!service.isEmpty, "Keychain service must not be empty")
        self.service = service
    }

    func baseQuery(forKey key: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
        if let key {
            query[kSecAttrAccount as String] = key
        }
        return query
    }

    func addQuery(forKey key: String, value: Data) -> [String: Any] {
        var query = baseQuery(forKey: key)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = value
        return query
    }

    public func read(key: String) throws -> Data? {
        guard !key.isEmpty else { throw CredentialVaultError.invalidKey }
        var query = baseQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw CredentialVaultError.osStatus(status)
        }
    }

    public func write(_ value: Data, forKey key: String) throws {
        guard !key.isEmpty else { throw CredentialVaultError.invalidKey }
        let query = addQuery(forKey: key, value: value)
        let addStatus = SecItemAdd(query as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }
        guard addStatus == errSecDuplicateItem else {
            throw CredentialVaultError.osStatus(addStatus)
        }
        let updateAttributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: value,
        ]
        let updateStatus = SecItemUpdate(baseQuery(forKey: key) as CFDictionary, updateAttributes as CFDictionary)
        guard updateStatus == errSecSuccess else {
            throw CredentialVaultError.osStatus(updateStatus)
        }
    }

    public func delete(key: String) throws {
        guard !key.isEmpty else { throw CredentialVaultError.invalidKey }
        let status = SecItemDelete(baseQuery(forKey: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialVaultError.osStatus(status)
        }
    }

    public func allKeys() throws -> Set<String> {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let items = result as? [[String: Any]] else { return [] }
            return Set(items.compactMap { $0[kSecAttrAccount as String] as? String })
        case errSecItemNotFound:
            return []
        default:
            throw CredentialVaultError.osStatus(status)
        }
    }
}
