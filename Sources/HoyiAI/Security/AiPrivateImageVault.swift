import CryptoKit
import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Encrypted private image vault (`<root>/ai/attachments/images_v2/`) using:
/// - Magic `0x484F5932` (`"HOY2"`)
/// - Version byte `0x01`
/// - Per-profile `credentialEpoch` length + bytes
/// - Plaintext SHA-256 (32 bytes)
/// - AES-256-GCM ciphertext authenticated with header + profileId + epoch + imageId AAD
/// - Quotas `<= 128` items / `<= 64 MiB` total bytes
public actor AiPrivateImageVault {
    public static let magicBytes: [UInt8] = [0x48, 0x4F, 0x59, 0x32] // 0x484F5932 ("HOY2")
    private static let formatVersion: UInt8 = 1
    private static let fileExtension = ".hoy2"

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
            .appendingPathComponent("images_v2", isDirectory: true)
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
        return AiVaultStats(itemCount: items.count, totalBytes: items.reduce(0) { $0 + $1.size })
    }

    public func store(id: String, imageData: Data, profileId: String) throws {
        guard AiAttachmentVault.isValidId(id), AiProviderProfile.isValidProfileId(profileId) else {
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

        let epochBytes = Array(epoch.utf8)
        guard epochBytes.count <= Int(UInt16.max) else {
            throw AiVaultError.corruptedFormat
        }
        let sha256Digest = Data(SHA256.hash(data: imageData))

        var header = Data()
        header.reserveCapacity(4 + 1 + 2 + epochBytes.count + 32)
        header.append(contentsOf: Self.magicBytes)
        header.append(Self.formatVersion)
        let len = UInt16(epochBytes.count)
        header.append(UInt8((len >> 8) & 0xFF))
        header.append(UInt8(len & 0xFF))
        header.append(contentsOf: epochBytes)
        header.append(sha256Digest)

        let aad = Self.aad(header: header, profileId: profileId, id: id)
        let combined: Data
        do {
            let box = try AES.GCM.seal(imageData, using: masterKey, authenticating: aad)
            guard let bytes = box.combined else { throw AiVaultError.ioFailed }
            combined = bytes
        } catch {
            throw AiVaultError.ioFailed
        }

        var wire = Data()
        wire.reserveCapacity(header.count + combined.count)
        wire.append(header)
        wire.append(combined)

        let existing = try listVaultFiles()
        let previousSize = existing.first(where: { $0.id == id })?.size ?? 0
        let isNew = !existing.contains(where: { $0.id == id })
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
        guard AiAttachmentVault.isValidId(id), AiProviderProfile.isValidProfileId(profileId) else {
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

        // Minimum: 4 magic + 1 version + 2 epochLen + 32 sha256 + 28 GCM nonce/tag
        guard raw.count >= 4 + 1 + 2 + 32 + 28 else {
            throw AiVaultError.corruptedFormat
        }
        guard Array(raw[0..<4]) == Self.magicBytes,
              raw[4] == Self.formatVersion else {
            throw AiVaultError.corruptedFormat
        }
        let epochLen = (Int(raw[5]) << 8) | Int(raw[6])
        let headerEnd = 7 + epochLen + 32
        guard epochLen > 0, raw.count >= headerEnd + 28 else {
            throw AiVaultError.corruptedFormat
        }
        guard let storedEpoch = String(data: raw[7..<(7 + epochLen)], encoding: .utf8) else {
            throw AiVaultError.corruptedFormat
        }
        let storedDigest = Data(raw[(7 + epochLen)..<headerEnd])
        let header = Data(raw[0..<headerEnd])
        let combined = Data(raw[headerEnd...])

        guard let masterKey = try? keyStore.loadMasterKey(account: AiKeyStore.attachmentsMasterKeyAccount) else {
            throw AiVaultError.missingMasterKey
        }
        guard let currentEpoch = keyStore.currentCredentialEpochIfPresent(forProfileId: profileId),
              storedEpoch == currentEpoch else {
            throw AiVaultError.authenticationFailed
        }

        let aad = Self.aad(header: header, profileId: profileId, id: id)
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            plaintext = try AES.GCM.open(box, using: masterKey, authenticating: aad)
        } catch {
            throw AiVaultError.authenticationFailed
        }

        let actualDigest = Data(SHA256.hash(data: plaintext))
        guard actualDigest == storedDigest else {
            throw AiVaultError.corruptedFormat
        }
        return plaintext
    }

    public func delete(id: String) throws {
        guard AiAttachmentVault.isValidId(id) else {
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

    private static func aad(header: Data, profileId: String, id: String) -> Data {
        var out = Data("openhoyi:ai-private-image:v2:\(profileId):\(id):".utf8)
        out.append(header)
        return out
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
            guard AiAttachmentVault.isValidId(id) else { continue }
            let url = vaultDirectory.appendingPathComponent(name)
            var st = stat()
            guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            result.append((id: id, size: Int(st.st_size)))
        }
        return result
    }
}
