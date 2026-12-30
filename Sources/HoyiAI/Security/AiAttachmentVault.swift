import CryptoKit
import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum AiVaultError: Error, Equatable, Sendable {
    case invalidIdentifier
    case quotaExceeded
    case missingMasterKey
    case corruptedFormat
    case authenticationFailed
    case symlinkDetected
    case ioFailed
}

public struct AiVaultStats: Equatable, Sendable {
    public let itemCount: Int
    public let totalBytes: Int

    public init(itemCount: Int, totalBytes: Int) {
        self.itemCount = itemCount
        self.totalBytes = totalBytes
    }
}

/// Encrypted general attachment vault (`<root>/ai/attachments/v1/`) using AES-256-GCM
/// authenticated with per-profile `credentialEpoch` AAD and bounded quotas (`<= 128` items / `<= 64 MiB`).
public actor AiAttachmentVault {
    private static let idRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{1,64}\z"#)
    private static let magic: [UInt8] = Array("HOYIATT1".utf8)
    private static let formatVersion: UInt8 = 1
    private static let headerLength = magic.count + 1
    private static let fileExtension = ".enc"

    public let vaultDirectory: URL
    public let maxItems: Int
    public let maxTotalBytes: Int

    private let keyStore: AiKeyStore

    public init(
        sandbox: StorageSandbox,
        keyStore: AiKeyStore,
        maxItems: Int = AiChatPolicy.maxVaultItems,
        maxTotalBytes: Int = AiChatPolicy.maxVaultTotalBytes
    ) {
        self.vaultDirectory = sandbox.aiDirectory
            .appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent("v1", isDirectory: true)
            .standardizedFileURL
        self.keyStore = keyStore
        self.maxItems = maxItems
        self.maxTotalBytes = maxTotalBytes
    }

    public func fileURL(for id: String) -> URL {
        vaultDirectory.appendingPathComponent("\(id)\(Self.fileExtension)")
    }

    public func stats() throws -> AiVaultStats {
        try ensurePrivateDirectory()
        let items = try listVaultFiles()
        let total = items.reduce(0) { $0 + $1.size }
        return AiVaultStats(itemCount: items.count, totalBytes: total)
    }

    public func listIds() throws -> [String] {
        try ensurePrivateDirectory()
        return try listVaultFiles().map(\.id).sorted()
    }

    public func store(id: String, data: Data, profileId: String) throws {
        guard Self.isValidId(id), AiProviderProfile.isValidProfileId(profileId) else {
            throw AiVaultError.invalidIdentifier
        }
        try ensurePrivateDirectory()
        let url = fileURL(for: id)
        try rejectSymlink(at: url)

        let epoch: String
        let masterKey: SymmetricKey
        do {
            epoch = try keyStore.credentialEpoch(forProfileId: profileId)
            masterKey = try keyStore.loadOrCreateMasterKey(account: AiKeyStore.attachmentsMasterKeyAccount)
        } catch {
            throw AiVaultError.ioFailed
        }

        let aad = Self.aad(profileId: profileId, credentialEpoch: epoch, id: id)
        let combined: Data
        do {
            let box = try AES.GCM.seal(data, using: masterKey, authenticating: aad)
            guard let bytes = box.combined else { throw AiVaultError.ioFailed }
            combined = bytes
        } catch {
            throw AiVaultError.ioFailed
        }

        var wire = Data()
        wire.reserveCapacity(Self.headerLength + combined.count)
        wire.append(contentsOf: Self.magic)
        wire.append(Self.formatVersion)
        wire.append(combined)

        let existing = try listVaultFiles()
        let previousSize = existing.first(where: { $0.id == id })?.size ?? 0
        let isNew = previousSize == 0 && !existing.contains(where: { $0.id == id })
        let nextCount = existing.count + (isNew ? 1 : 0)
        let nextTotalBytes = existing.reduce(0) { $0 + $1.size } - previousSize + wire.count
        guard nextCount <= maxItems, nextTotalBytes <= maxTotalBytes else {
            throw AiVaultError.quotaExceeded
        }

        guard DurableFileStore.writeAtomicDurable(data: wire, to: url) else {
            throw AiVaultError.ioFailed
        }
    }

    public func load(id: String, profileId: String) throws -> Data? {
        guard Self.isValidId(id), AiProviderProfile.isValidProfileId(profileId) else {
            throw AiVaultError.invalidIdentifier
        }
        try ensurePrivateDirectory()
        let url = fileURL(for: id)
        try rejectSymlink(at: url)

        let maybeRaw: Data?
        do {
            maybeRaw = try DurableFileStore.readData(at: url)
        } catch {
            throw AiVaultError.ioFailed
        }
        guard let raw = maybeRaw else {
            return nil
        }
        guard raw.count >= Self.headerLength + 28,
              Array(raw.prefix(Self.magic.count)) == Self.magic,
              raw[Self.magic.count] == Self.formatVersion else {
            throw AiVaultError.corruptedFormat
        }
        guard let masterKey = try? keyStore.loadMasterKey(account: AiKeyStore.attachmentsMasterKeyAccount) else {
            throw AiVaultError.missingMasterKey
        }
        guard let epoch = keyStore.currentCredentialEpochIfPresent(forProfileId: profileId) else {
            throw AiVaultError.authenticationFailed
        }

        let aad = Self.aad(profileId: profileId, credentialEpoch: epoch, id: id)
        do {
            let box = try AES.GCM.SealedBox(combined: raw.dropFirst(Self.headerLength))
            return try AES.GCM.open(box, using: masterKey, authenticating: aad)
        } catch {
            throw AiVaultError.authenticationFailed
        }
    }

    public func delete(id: String) throws {
        guard Self.isValidId(id) else {
            throw AiVaultError.invalidIdentifier
        }
        let url = fileURL(for: id)
        try rejectSymlink(at: url)
        guard DurableFileStore.removeDurable(at: url) else {
            throw AiVaultError.ioFailed
        }
    }

    public func deleteAll() throws {
        try ensurePrivateDirectory()
        for entry in try listVaultFiles() {
            let url = fileURL(for: entry.id)
            _ = DurableFileStore.removeDurable(at: url)
        }
    }

    // MARK: - Helpers

    public static func isValidId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\n"), !id.contains("\r") else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return idRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    private static func aad(profileId: String, credentialEpoch: String, id: String) -> Data {
        Data("openhoyi:ai-attachment:v1:\(profileId):\(credentialEpoch):\(id)".utf8)
    }

    private func ensurePrivateDirectory() throws {
        var st = stat()
        if lstat(vaultDirectory.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AiVaultError.symlinkDetected
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AiVaultError.ioFailed
            }
            _ = chmod(vaultDirectory.path, S_IRWXU)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: vaultDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(vaultDirectory.path, S_IRWXU)
        } catch {
            throw AiVaultError.ioFailed
        }
    }

    private func rejectSymlink(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw AiVaultError.symlinkDetected
        }
    }

    private func listVaultFiles() throws -> [(id: String, size: Int)] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: vaultDirectory.path)
        } catch {
            throw AiVaultError.ioFailed
        }
        var result: [(id: String, size: Int)] = []
        for name in names where name.hasSuffix(Self.fileExtension) {
            let id = String(name.dropLast(Self.fileExtension.count))
            guard Self.isValidId(id) else { continue }
            let url = vaultDirectory.appendingPathComponent(name)
            var st = stat()
            guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            result.append((id: id, size: Int(st.st_size)))
        }
        return result
    }
}
