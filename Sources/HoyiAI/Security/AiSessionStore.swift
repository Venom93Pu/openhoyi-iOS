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

/// Non-sensitive slot locator identifying an encrypted global (`shotScopeId == nil`)
/// or per-shot (`shotScopeId != nil`) session stored in `AiSessionStore`.
public struct AiSessionSlotDescriptor: Codable, Equatable, Hashable, Sendable {
    public let profileId: String
    public let modelId: String
    public let shotScopeId: String?

    public init(profileId: String, modelId: String, shotScopeId: String? = nil) {
        self.profileId = profileId
        self.modelId = modelId
        self.shotScopeId = shotScopeId
    }
}

/// Encrypted per-(profileId, modelId) and optional per-shot session store under `<root>/ai/session/`.
///
/// Security invariants:
/// - AES-256-GCM authenticated with per-profile `credentialEpoch` AAD:
///   - Global slot (`shotScopeId == nil`): `"openhoyi:ai-session:v1:\(profileId):\(credentialEpoch)"`
///   - Per-shot slot (`shotScopeId != nil`): `"openhoyi:ai-session:v1:\(profileId):\(credentialEpoch):shot:\(shotId)"`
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
    private static let slotIndexFileName = "session_slot_index_v1.json"

    private struct SlotIndexEnvelope: Codable, Equatable, Sendable {
        var schemaVersion: Int = 1
        var slots: [AiSessionSlotDescriptor] = []
    }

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

    // MARK: - Global Slot Compatibility Overloads (shotScopeId == nil)

    public func slotFileURL(forProfileId profileId: String, modelId: String) -> URL {
        slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: nil)
    }

    public func hasTurnHeadroom(
        forProfileId profileId: String,
        modelId: String,
        additionalEstimatedBytes: Int = AiChatPolicy.defaultTurnHeadroomBytes
    ) -> Bool {
        hasTurnHeadroom(
            forProfileId: profileId,
            modelId: modelId,
            shotScopeId: nil,
            additionalEstimatedBytes: additionalEstimatedBytes
        )
    }

    public func load(forProfileId profileId: String, modelId: String) throws -> AiSessionLoadResult {
        try load(forProfileId: profileId, modelId: modelId, shotScopeId: nil)
    }

    public func save(payload: Data, forProfileId profileId: String, modelId: String) throws {
        try save(payload: payload, forProfileId: profileId, modelId: modelId, shotScopeId: nil)
    }

    @discardableResult
    public func preserveUnreadable(
        forProfileId profileId: String,
        modelId: String,
        atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws -> URL {
        try preserveUnreadable(forProfileId: profileId, modelId: modelId, shotScopeId: nil, atMs: atMs)
    }

    public func clearReadableSlot(forProfileId profileId: String, modelId: String) throws {
        try clearReadableSlot(forProfileId: profileId, modelId: modelId, shotScopeId: nil)
    }

    // MARK: - Scoped (Global + Per-Shot) Session Operations

    public func slotFileURL(forProfileId profileId: String, modelId: String, shotScopeId: String?) -> URL {
        let slug = Self.slotSlug(profileId: profileId, modelId: modelId)
        if let shotScopeId {
            let shotSlug = Self.shotIdSlug(shotScopeId)
            return sessionDirectory.appendingPathComponent("shot-\(shotSlug)-\(slug).v1")
        }
        return sessionDirectory.appendingPathComponent("slot-\(slug).v1")
    }

    public func hasTurnHeadroom(
        forProfileId profileId: String,
        modelId: String,
        shotScopeId: String?,
        additionalEstimatedBytes: Int = AiChatPolicy.defaultTurnHeadroomBytes
    ) -> Bool {
        guard Self.isValidScope(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId) else {
            return false
        }
        let url = slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        let currentSize = Self.regularFileSize(at: url) ?? 0
        let needed = max(0, additionalEstimatedBytes) + Self.headerLength + Self.gcmOverheadBytes
        return currentSize <= maxEncryptedBytes && (maxEncryptedBytes - currentSize) >= needed
    }

    public func load(
        forProfileId profileId: String,
        modelId: String,
        shotScopeId: String?
    ) throws -> AiSessionLoadResult {
        guard Self.isValidScope(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId) else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        try ensurePrivateSessionDirectory()
        let url = slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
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

        let aad = Self.aad(profileId: profileId, credentialEpoch: epoch, shotScopeId: shotScopeId)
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

    public func save(
        payload: Data,
        forProfileId profileId: String,
        modelId: String,
        shotScopeId: String?
    ) throws {
        guard Self.isValidScope(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId) else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        let estimatedEncrypted = payload.count + Self.headerLength + Self.gcmOverheadBytes
        guard estimatedEncrypted <= maxEncryptedBytes else {
            throw AiSessionStoreError.payloadTooLarge
        }

        try ensurePrivateSessionDirectory()
        let url = slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        try rejectSymlink(at: url)

        // Fail closed if an existing file at this slot cannot be decrypted cleanly.
        if case .unreadable = try load(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId) {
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

        let aad = Self.aad(profileId: profileId, credentialEpoch: epoch, shotScopeId: shotScopeId)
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
        recordSlotInIndex(AiSessionSlotDescriptor(
            profileId: profileId,
            modelId: modelId,
            shotScopeId: shotScopeId
        ))
    }

    /// Durably archives an unreadable ciphertext file, verifies byte-for-byte & SHA-256 readback,
    /// and ONLY THEN deletes the active slot so a fresh encrypted session can be opened.
    @discardableResult
    public func preserveUnreadable(
        forProfileId profileId: String,
        modelId: String,
        shotScopeId: String?,
        atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws -> URL {
        guard Self.isValidScope(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId) else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        try ensurePrivateSessionDirectory()
        let url = slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        try rejectSymlink(at: url)

        guard let originalBytes = try DurableFileStore.readData(at: url) else {
            throw AiSessionStoreError.nothingToPreserve
        }

        let originalDigest = Data(SHA256.hash(data: originalBytes))
        let slug = Self.slotSlug(profileId: profileId, modelId: modelId)
        let suffix = UUID().uuidString.lowercased().prefix(8)
        let preservedFileName: String
        if let shotScopeId {
            let shotSlug = Self.shotIdSlug(shotScopeId)
            preservedFileName = "unreadable-shot-\(shotSlug)-\(slug)-\(max(0, atMs))-\(suffix).bak"
        } else {
            preservedFileName = "unreadable-\(slug)-\(max(0, atMs))-\(suffix).bak"
        }
        let preservedURL = sessionDirectory.appendingPathComponent(preservedFileName)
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
        removeSlotFromIndex(AiSessionSlotDescriptor(
            profileId: profileId,
            modelId: modelId,
            shotScopeId: shotScopeId
        ))
        diagnostics.record(.sessionPreservedUnreadable, bytes: originalBytes.count)
        return preservedURL
    }

    /// Explicitly removes a readable (or empty) slot, e.g. when the user taps "New Chat".
    /// Refuses to remove an unreadable slot without calling `preserveUnreadable()` first.
    public func clearReadableSlot(
        forProfileId profileId: String,
        modelId: String,
        shotScopeId: String?
    ) throws {
        guard Self.isValidScope(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId) else {
            throw AiSessionStoreError.invalidProfileOrModel
        }
        if case .unreadable = try load(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId) {
            throw AiSessionStoreError.unreadableSessionMustBePreserved
        }
        let url = slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        guard DurableFileStore.removeDurable(at: url) else {
            throw AiSessionStoreError.persistenceFailed
        }
        removeSlotFromIndex(AiSessionSlotDescriptor(
            profileId: profileId,
            modelId: modelId,
            shotScopeId: shotScopeId
        ))
    }

    /// Returns all currently present global and per-shot session slot descriptors recorded in
    /// the local non-sensitive slot index whose corresponding regular `.v1` files exist on disk.
    public func listKnownSlots() -> [AiSessionSlotDescriptor] {
        guard Self.isRegularDirectory(at: sessionDirectory) else {
            return []
        }
        let indexed = loadSlotIndex()
        var seen = Set<AiSessionSlotDescriptor>()
        var present: [AiSessionSlotDescriptor] = []
        for descriptor in indexed {
            guard Self.isValidScope(
                profileId: descriptor.profileId,
                modelId: descriptor.modelId,
                shotScopeId: descriptor.shotScopeId
            ) else { continue }
            guard seen.insert(descriptor).inserted else { continue }
            let url = slotFileURL(
                forProfileId: descriptor.profileId,
                modelId: descriptor.modelId,
                shotScopeId: descriptor.shotScopeId
            )
            if (Self.regularFileSize(at: url) ?? 0) > 0 {
                present.append(descriptor)
            }
        }
        return present.sorted { lhs, rhs in
            if lhs.profileId != rhs.profileId { return lhs.profileId < rhs.profileId }
            if lhs.modelId != rhs.modelId { return lhs.modelId < rhs.modelId }
            return (lhs.shotScopeId ?? "") < (rhs.shotScopeId ?? "")
        }
    }

    /// Returns `true` when a regular non-empty encrypted session file exists for the exact slot.
    public func hasSession(
        forProfileId profileId: String,
        modelId: String,
        shotScopeId: String? = nil
    ) -> Bool {
        guard Self.isValidScope(profileId: profileId, modelId: modelId, shotScopeId: shotScopeId),
              Self.isRegularDirectory(at: sessionDirectory) else {
            return false
        }
        let url = slotFileURL(forProfileId: profileId, modelId: modelId, shotScopeId: shotScopeId)
        return (Self.regularFileSize(at: url) ?? 0) > 0
    }

    /// Returns `true` if ANY per-shot session file (`shot-<shotIdSlug>-*.v1`) exists for `shotScopeId`
    /// across any historical `(profileId, modelId)` pair.
    public func hasAnySession(forShotScopeId shotScopeId: String) -> Bool {
        guard ExtractionSamplesProjection.isValidShotId(shotScopeId),
              Self.isRegularDirectory(at: sessionDirectory),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: sessionDirectory,
                  includingPropertiesForKeys: nil,
                  options: []
              ) else {
            return false
        }
        let prefix = "shot-\(Self.shotIdSlug(shotScopeId))-"
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(".v1") else { continue }
            if (Self.regularFileSize(at: entry) ?? 0) > 0 {
                return true
            }
        }
        return false
    }

    /// Removes all regular per-shot session files (`shot-<shotIdSlug>-*.v1`) and matching preserved
    /// `.bak` archives (`unreadable-shot-<shotIdSlug>-*.bak`) for `shotScopeId` across all profiles
    /// and models, strictly rejecting symlinks.
    public func deleteSessions(forShotScopeId shotScopeId: String) {
        guard ExtractionSamplesProjection.isValidShotId(shotScopeId),
              Self.isRegularDirectory(at: sessionDirectory),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: sessionDirectory,
                  includingPropertiesForKeys: nil,
                  options: []
              ) else {
            return
        }
        let shotSlug = Self.shotIdSlug(shotScopeId)
        let slotPrefix = "shot-\(shotSlug)-"
        let bakPrefix = "unreadable-shot-\(shotSlug)-"
        for entry in entries {
            let name = entry.lastPathComponent
            let matchesSlot = name.hasPrefix(slotPrefix) && name.hasSuffix(".v1")
            let matchesBak = name.hasPrefix(bakPrefix) && name.hasSuffix(".bak")
            guard matchesSlot || matchesBak else { continue }
            var st = stat()
            guard lstat(entry.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                continue
            }
            _ = DurableFileStore.removeDurable(at: entry)
        }
        removeSlotsFromIndex(forShotScopeId: shotScopeId)
    }

    // MARK: - Helpers

    private var slotIndexFileURL: URL {
        sessionDirectory.appendingPathComponent(Self.slotIndexFileName)
    }

    private func loadSlotIndex() -> [AiSessionSlotDescriptor] {
        var st = stat()
        guard lstat(slotIndexFileURL.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              let data = try? DurableFileStore.readData(at: slotIndexFileURL),
              let envelope = try? JSONDecoder().decode(SlotIndexEnvelope.self, from: data) else {
            return []
        }
        return envelope.slots
    }

    private func saveSlotIndex(_ slots: [AiSessionSlotDescriptor]) {
        guard Self.isRegularDirectory(at: sessionDirectory) else { return }
        var st = stat()
        if lstat(slotIndexFileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(SlotIndexEnvelope(schemaVersion: 1, slots: slots)) else {
            return
        }
        _ = DurableFileStore.writeAtomicDurable(data: data, to: slotIndexFileURL)
        _ = chmod(slotIndexFileURL.path, S_IRUSR | S_IWUSR)
    }

    private func recordSlotInIndex(_ descriptor: AiSessionSlotDescriptor) {
        var slots = loadSlotIndex()
        guard !slots.contains(descriptor) else { return }
        slots.append(descriptor)
        saveSlotIndex(slots)
    }

    private func removeSlotFromIndex(_ descriptor: AiSessionSlotDescriptor) {
        var slots = loadSlotIndex()
        let before = slots.count
        slots.removeAll { $0 == descriptor }
        if slots.count != before {
            saveSlotIndex(slots)
        }
    }

    private func removeSlotsFromIndex(forShotScopeId shotScopeId: String) {
        var slots = loadSlotIndex()
        let before = slots.count
        slots.removeAll { $0.shotScopeId == shotScopeId }
        if slots.count != before {
            saveSlotIndex(slots)
        }
    }

    private static func isValidScope(profileId: String, modelId: String, shotScopeId: String?) -> Bool {
        guard AiProviderProfile.isValidProfileId(profileId), !modelId.isEmpty else {
            return false
        }
        if let shotScopeId {
            return ExtractionSamplesProjection.isValidShotId(shotScopeId)
        }
        return true
    }

    private static func aad(profileId: String, credentialEpoch: String, shotScopeId: String?) -> Data {
        if let shotScopeId {
            return Data("openhoyi:ai-session:v1:\(profileId):\(credentialEpoch):shot:\(shotScopeId)".utf8)
        }
        return Data("openhoyi:ai-session:v1:\(profileId):\(credentialEpoch)".utf8)
    }

    private static func slotSlug(profileId: String, modelId: String) -> String {
        let digest = SHA256.hash(data: Data("\(profileId)\n\(modelId)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func shotIdSlug(_ shotId: String) -> String {
        let digest = SHA256.hash(data: Data(shotId.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func isRegularDirectory(at url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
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
