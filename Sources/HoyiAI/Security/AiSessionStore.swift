import CryptoKit
import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum AiSessionUnreadableReason: String, Equatable, Sendable {
    case missingMasterKey
    case authenticationFailed
    case corruptedFormat
    case oversized
}

public enum AiSessionLoadResult: Equatable, Sendable {
    case empty
    case loaded(Data)
    case unreadable(AiSessionUnreadableReason)
}

public enum AiSessionStoreError: Error, Equatable, Sendable {
    case invalidProfileOrModel
    case payloadTooLarge
    case unreadableSessionMustBePreserved
    case nothingToPreserve
    case preserveVerificationFailed
    case symlinkDetected
    case persistenceFailed
}

/// Encrypted per-(profileId, modelId) session store under `<root>/ai/session/`.
///
/// Security invariants:
/// - AES-256-GCM authenticated with per-profile `credentialEpoch` AAD:
///   `"openhoyi:ai-session:v1:\(profileId):\(credentialEpoch)"`.
/// - Hard `<= 32 MiB` cap and `hasTurnHeadroom` pre-flight check.
/// - Normal provider/model switches keep all slots intact because `credentialEpoch` does not rotate.
/// - Fail-closed when existing ciphertext cannot be decrypted (e.g. missing master key, rotated epoch,
///   or tampering): NEVER silently overwrites existing ciphertext until explicit verified
///   `preserveUnreadable()` completes byte-for-byte readback confirmation.
public actor AiSessionStore {
    private static let magic: [UInt8] = Array("HOYISES1".utf8) // 8 bytes
    private static let formatVersion: UInt8 = 1
    private static let headerLength = magic.count + 1 // 9 bytes
    private static let gcmOverheadBytes = 28 // 12-byte nonce + 16-byte tag

    public let sessionDirectory: URL
    private let keyStore: AiKeyStore
    private let diagnostics: AiDiagnosticRecorder
    private let maxEncryptedBytes: Int

    public init(
        sandbox: StorageSandbox,
        keyStore: AiKeyStore,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        maxEncryptedBytes: Int = AiChatPolicy.maxSessionEncryptedBytes
    ) {
        self.sessionDirectory = sandbox.aiDirectory
            .appendingPathComponent("session", isDirectory: true)
            .standardizedFileURL
        self.keyStore = keyStore
        self.diagnostics = diagnostics
        self.maxEncryptedBytes = maxEncryptedBytes
    }

    public func slotFileURL(forProfileId profileId: String, modelId: String) -> URL {
        let slug = Self.slotSlug(profileId: profileId, modelId: modelId)
        return sessionDirectory.appendingPathComponent("slot-\(slug).v1")
    }

    public func hasTurnHeadroom(
        forProfileId profileId: String,
        modelId: String,
        additionalEstimatedBytes: Int = AiChatPolicy.defaultTurnHeadroomBytes
    ) -> Bool {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else {
            return false
        }
        let url = slotFileURL(forProfileId: profileId, modelId: modelId)
        let currentSize = Self.regularFileSize(at: url) ?? 0
        let needed = max(0, additionalEstimatedBytes) + Self.headerLength + Self.gcmOverheadBytes
        return currentSize <= maxEncryptedBytes && (maxEncryptedBytes - currentSize) >= needed
    }

    public func load(forProfileId profileId: String, modelId: String) throws -> AiSessionLoadResult {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        try ensurePrivateSessionDirectory()
        let url = slotFileURL(forProfileId: profileId, modelId: modelId)
        try rejectSymlink(at: url)

        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return .empty }
            throw AiSessionStoreError.persistenceFailed
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.corruptedFormat)
        }
        if Int64(st.st_size) > Int64(maxEncryptedBytes) {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.oversized)
        }

        guard let raw = try DurableFileStore.readData(at: url) else {
            return .empty
        }
        if raw.count > maxEncryptedBytes {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.oversized)
        }

        guard raw.count >= Self.headerLength + Self.gcmOverheadBytes,
              Array(raw.prefix(Self.magic.count)) == Self.magic,
              raw[Self.magic.count] == Self.formatVersion else {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.corruptedFormat)
        }

        guard let masterKey = try? keyStore.loadMasterKey(account: AiKeyStore.sessionMasterKeyAccount) else {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.missingMasterKey)
        }

        guard let epoch = keyStore.currentCredentialEpochIfPresent(forProfileId: profileId) else {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.authenticationFailed)
        }

        let aad = Self.aad(profileId: profileId, credentialEpoch: epoch)
        let combined = raw.dropFirst(Self.headerLength)
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(sealedBox, using: masterKey, authenticating: aad)
            return .loaded(plaintext)
        } catch {
            diagnostics.record(.sessionFailClosed)
            return .unreadable(.authenticationFailed)
        }
    }

    public func save(payload: Data, forProfileId profileId: String, modelId: String) throws {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        let estimatedEncrypted = payload.count + Self.headerLength + Self.gcmOverheadBytes
        guard estimatedEncrypted <= maxEncryptedBytes else {
            throw AiSessionStoreError.payloadTooLarge
        }

        try ensurePrivateSessionDirectory()
        let url = slotFileURL(forProfileId: profileId, modelId: modelId)
        try rejectSymlink(at: url)

        // Fail closed if an existing file at this slot cannot be decrypted cleanly.
        if case .unreadable = try load(forProfileId: profileId, modelId: modelId) {
            throw AiSessionStoreError.unreadableSessionMustBePreserved
        }

        let epoch: String
        let masterKey: SymmetricKey
        do {
            epoch = try keyStore.credentialEpoch(forProfileId: profileId)
            masterKey = try keyStore.loadOrCreateMasterKey(account: AiKeyStore.sessionMasterKeyAccount)
        } catch {
            throw AiSessionStoreError.persistenceFailed
        }

        let aad = Self.aad(profileId: profileId, credentialEpoch: epoch)
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.seal(payload, using: masterKey, authenticating: aad)
        } catch {
            throw AiSessionStoreError.persistenceFailed
        }
        guard let combined = sealedBox.combined else {
            throw AiSessionStoreError.persistenceFailed
        }

        var wire = Data()
        wire.reserveCapacity(Self.headerLength + combined.count)
        wire.append(contentsOf: Self.magic)
        wire.append(Self.formatVersion)
        wire.append(combined)

        guard wire.count <= maxEncryptedBytes else {
            throw AiSessionStoreError.payloadTooLarge
        }
        guard DurableFileStore.writeAtomicDurable(data: wire, to: url) else {
            throw AiSessionStoreError.persistenceFailed
        }
    }

    /// Durably archives an unreadable ciphertext file, verifies byte-for-byte & SHA-256 readback,
    /// and ONLY THEN deletes the active slot so a fresh encrypted session can be opened.
    @discardableResult
    public func preserveUnreadable(
        forProfileId profileId: String,
        modelId: String,
        atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws -> URL {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        try ensurePrivateSessionDirectory()
        let url = slotFileURL(forProfileId: profileId, modelId: modelId)
        try rejectSymlink(at: url)

        guard let originalBytes = try DurableFileStore.readData(at: url) else {
            throw AiSessionStoreError.nothingToPreserve
        }

        let originalDigest = Data(SHA256.hash(data: originalBytes))
        let slug = Self.slotSlug(profileId: profileId, modelId: modelId)
        let suffix = UUID().uuidString.lowercased().prefix(8)
        let preservedURL = sessionDirectory.appendingPathComponent(
            "unreadable-\(slug)-\(max(0, atMs))-\(suffix).bak"
        )
        try rejectSymlink(at: preservedURL)

        guard DurableFileStore.writeAtomicDurable(data: originalBytes, to: preservedURL) else {
            throw AiSessionStoreError.preserveVerificationFailed
        }

        // Strict byte-for-byte + SHA-256 readback verification before removing original ciphertext.
        guard let readbackBytes = try? DurableFileStore.readData(at: preservedURL),
              readbackBytes == originalBytes,
              Data(SHA256.hash(data: readbackBytes)) == originalDigest else {
            _ = DurableFileStore.removeDurable(at: preservedURL)
            throw AiSessionStoreError.preserveVerificationFailed
        }

        guard DurableFileStore.removeDurable(at: url) else {
            throw AiSessionStoreError.persistenceFailed
        }
        diagnostics.record(.sessionPreservedUnreadable, bytes: originalBytes.count)
        return preservedURL
    }

    /// Explicitly removes a readable (or empty) slot, e.g. when the user taps "New Chat".
    /// Refuses to remove an unreadable slot without calling `preserveUnreadable()` first.
    public func clearReadableSlot(forProfileId profileId: String, modelId: String) throws {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        if case .unreadable = try load(forProfileId: profileId, modelId: modelId) {
            throw AiSessionStoreError.unreadableSessionMustBePreserved
        }
        let url = slotFileURL(forProfileId: profileId, modelId: modelId)
        guard DurableFileStore.removeDurable(at: url) else {
            throw AiSessionStoreError.persistenceFailed
        }
    }

    // MARK: - Helpers

    private static func aad(profileId: String, credentialEpoch: String) -> Data {
        Data("openhoyi:ai-session:v1:\(profileId):\(credentialEpoch)".utf8)
    }

    private static func slotSlug(profileId: String, modelId: String) -> String {
        let digest = SHA256.hash(data: Data("\(profileId)\n\(modelId)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func ensurePrivateSessionDirectory() throws {
        var st = stat()
        if lstat(sessionDirectory.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AiSessionStoreError.symlinkDetected
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AiSessionStoreError.persistenceFailed
            }
            _ = chmod(sessionDirectory.path, S_IRWXU)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: sessionDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(sessionDirectory.path, S_IRWXU)
        } catch {
            throw AiSessionStoreError.persistenceFailed
        }
    }

    private func rejectSymlink(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw AiSessionStoreError.symlinkDetected
        }
    }

    private static func regularFileSize(at url: URL) -> Int? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return Int(st.st_size)
    }
}
