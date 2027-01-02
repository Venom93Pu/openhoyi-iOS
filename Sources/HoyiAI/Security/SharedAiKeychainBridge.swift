import Foundation
import HoyiData
import Security
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Wire and Keychain constants for the opt-in CoffeeHub shared iCloud Keychain contract (`coffeehub.ai.keys.v1`).
public enum SharedAiKeychainContract {
    /// Keychain `kSecAttrService` shared between OpenHOYI and companion CoffeeHub apps.
    public static let serviceName = "coffeehub.ai.keys.v1"

    /// Keychain `kSecAttrAccount` prefix (`"profile:<profileId>"`).
    public static let accountPrefix = "profile:"

    /// `Info.plist` keys mirrored from `Config/App.xcconfig` / `Config/LocalSigning.xcconfig`.
    public static let infoPlistICloudContainerKey = "OpenHoyiSharedICloudContainer"
    public static let infoPlistAppGroupKey = "OpenHoyiSharedAppGroup"
    public static let infoPlistKeychainGroupKey = "OpenHoyiSharedKeychainGroup"

    /// Builds the canonical `kSecAttrAccount` value (`"profile:<profileId>"`).
    public static func accountName(forProfileId profileId: String) -> String {
        "\(accountPrefix)\(profileId)"
    }

    /// Parses a `kSecAttrAccount` value back into a validated `profileId`, returning `nil` if malformed.
    public static func profileId(fromAccountName account: String) -> String? {
        guard account.hasPrefix(accountPrefix) else { return nil }
        let candidate = String(account.dropFirst(accountPrefix.count))
        guard AiProviderProfile.isValidProfileId(candidate) else { return nil }
        return candidate
    }
}

/// Errors emitted exclusively by the opt-in shared iCloud Keychain bridge.
public enum SharedAiKeychainError: Error, Equatable, Sendable {
    case invalidProfileId
    case invalidApiKey
    case unavailable
    case unresolvedConflicts([String])
    case osStatus(OSStatus)
}

/// Reason why the optional shared iCloud Keychain capability is unavailable in the current build.
public enum SharedAiKeychainUnavailableReason: String, Codable, Equatable, Hashable, Sendable {
    case missingConfiguration
    case placeholderConfiguration
}

/// Runtime availability evaluation for the optional paid shared Keychain Access Group.
///
/// Open-source / free self-signed builds carry `com.example.*` placeholder values in
/// `Config/App.xcconfig` and evaluate to `isAvailable == false` with `.placeholderConfiguration`.
public struct SharedAiKeychainAvailability: Equatable, Hashable, Sendable {
    public let isAvailable: Bool
    public let configuredGroup: String?
    public let reason: SharedAiKeychainUnavailableReason?

    public init(
        isAvailable: Bool,
        configuredGroup: String?,
        reason: SharedAiKeychainUnavailableReason?
    ) {
        self.isAvailable = isAvailable
        self.configuredGroup = configuredGroup
        self.reason = reason
    }

    /// Evaluates whether `OpenHoyiSharedKeychainGroup` in the given `Bundle` is a non-empty,
    /// non-placeholder shared Keychain group identifier.
    public static func evaluate(bundle: Bundle = .main) -> SharedAiKeychainAvailability {
        evaluate(infoDictionary: bundle.infoDictionary)
    }

    /// Evaluates an `Info.plist` dictionary for `OpenHoyiSharedKeychainGroup`.
    public static func evaluate(infoDictionary: [String: Any]?) -> SharedAiKeychainAvailability {
        let raw = infoDictionary?[SharedAiKeychainContract.infoPlistKeychainGroupKey] as? String
        return evaluate(configuredGroup: raw)
    }

    /// Evaluates a raw configured Keychain group string.
    /// Rejects empty strings, unexpanded Xcode `$(...)` variables, `com.example.` placeholders,
    /// `yourteam` templates, whitespace, and malformed identifiers.
    public static func evaluate(configuredGroup raw: String?) -> SharedAiKeychainAvailability {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return SharedAiKeychainAvailability(
                isAvailable: false,
                configuredGroup: nil,
                reason: .missingConfiguration
            )
        }
        guard isValidNonPlaceholderIdentifier(trimmed) else {
            return SharedAiKeychainAvailability(
                isAvailable: false,
                configuredGroup: nil,
                reason: .placeholderConfiguration
            )
        }
        return SharedAiKeychainAvailability(
            isAvailable: true,
            configuredGroup: trimmed,
            reason: nil
        )
    }

    /// Returns `true` when an identifier (Keychain group, App Group, or iCloud container) is
    /// non-empty, expanded, syntactically valid, and NOT a `com.example.` or template placeholder.
    public static func isValidNonPlaceholderIdentifier(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        if trimmed.contains("$(") || trimmed.contains(")") {
            return false
        }
        let lower = trimmed.lowercased()
        if lower == "com.example"
            || lower.contains("com.example.")
            || lower.hasSuffix(".example")
            || lower.contains("com.yourteam.")
            || lower.contains("your_personal_team_id") {
            return false
        }
        guard trimmed.contains(".") else {
            return false
        }
        for scalar in trimmed.unicodeScalars {
            let value = scalar.value
            let isAlphaNum = (48...57).contains(value)
                || (65...90).contains(value)
                || (97...122).contains(value)
            let isPunct = value == 46 || value == 45 || value == 95 // '.', '-', '_'
            guard isAlphaNum || isPunct else {
                return false
            }
        }
        return !trimmed.hasPrefix(".") && !trimmed.hasSuffix(".") && !trimmed.contains("..")
    }

    /// Resolves a Keychain `kSecAttrAccessGroup` string by prepending `appIdentifierPrefix`
    /// when `configuredGroup` does not already begin with a 10-character Apple Team ID prefix.
    public static func resolveAccessGroup(
        configuredGroup: String,
        appIdentifierPrefix: String?
    ) -> String {
        let trimmedGroup = configuredGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasTenCharTeamPrefix(trimmedGroup) {
            return trimmedGroup
        }
        guard let rawPrefix = appIdentifierPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPrefix.isEmpty else {
            return trimmedGroup
        }
        let normalizedPrefix = rawPrefix.hasSuffix(".") ? rawPrefix : "\(rawPrefix)."
        return "\(normalizedPrefix)\(trimmedGroup)"
    }

    internal static func hasTenCharTeamPrefix(_ value: String) -> Bool {
        guard let dotIndex = value.firstIndex(of: ".") else { return false }
        let prefix = value[..<dotIndex]
        guard prefix.count == 10 else { return false }
        return prefix.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (65...90).contains(scalar.value)
        }
    }
}

/// Strictly redacted conflict item surfaced when enabling shared iCloud Keychain sync
/// discovers differing non-empty API keys for the same `profileId` in local and shared slots.
///
/// Guarantees ZERO raw API key bytes are stored or printed.
public struct SharedAiKeyConflict: Equatable, Hashable, Identifiable, Sendable, CustomStringConvertible {
    public var id: String { profileId }
    public let profileId: String
    public let localMaskedHint: String
    public let sharedMaskedHint: String
    public let localKeyUpdatedAtMs: Int64?
    public let sharedKeyUpdatedAtMs: Int64?

    public init(
        profileId: String,
        localMaskedHint: String,
        sharedMaskedHint: String,
        localKeyUpdatedAtMs: Int64? = nil,
        sharedKeyUpdatedAtMs: Int64? = nil
    ) {
        self.profileId = profileId
        self.localMaskedHint = localMaskedHint
        self.sharedMaskedHint = sharedMaskedHint
        self.localKeyUpdatedAtMs = localKeyUpdatedAtMs
        self.sharedKeyUpdatedAtMs = sharedKeyUpdatedAtMs
    }

    public var description: String {
        "SharedAiKeyConflict(profileId=\(profileId), local=\(localMaskedHint), shared=\(sharedMaskedHint))"
    }
}

/// Explicit per-profile user decision resolving a `SharedAiKeyConflict`.
public enum SharedAiKeyConflictResolution: String, Codable, Equatable, Hashable, Sendable {
    case keepShared
    case keepLocal
}

/// Non-sensitive API key revision metadata tracked per profile in `prefs/ai_credentials_v1.json`
/// and mirrored in `coffee-hub/v1/devices/<deviceId>/ai_profiles.json`.
public struct AiKeyRevisionMetadata: Codable, Equatable, Hashable, Sendable {
    public let profileId: String
    public let keyRevision: String
    public let keyUpdatedAtMs: Int64

    public init(profileId: String, keyRevision: String, keyUpdatedAtMs: Int64) {
        self.profileId = profileId
        self.keyRevision = keyRevision
        self.keyUpdatedAtMs = max(0, keyUpdatedAtMs)
    }
}

/// Non-sensitive remote sync signal observed from `coffee-hub/v1/devices/<peer>/ai_profiles.json`.
/// Passing changed `keyRevision`, `baseURL`, or `protocolKind` values to
/// `AiKeyStore.applyRemoteProfileSyncSignals(_:)` automatically rotates the local `credentialEpoch`
/// and immediately invalidates `ShotReviewPreferences` Grant v2.
public struct RemoteAiProfileSyncSignal: Equatable, Hashable, Sendable {
    public let profileId: String
    public let keyRevision: String?
    public let keyUpdatedAtMs: Int64?
    public let baseURL: String?
    public let protocolKind: AiProviderProtocol?

    public init(
        profileId: String,
        keyRevision: String? = nil,
        keyUpdatedAtMs: Int64? = nil,
        baseURL: String? = nil,
        protocolKind: AiProviderProtocol? = nil
    ) {
        self.profileId = profileId
        self.keyRevision = keyRevision
        self.keyUpdatedAtMs = keyUpdatedAtMs
        self.baseURL = baseURL
        self.protocolKind = protocolKind
    }
}

/// Summary of credential-epoch rotations and key-revision updates produced by
/// `AiKeyStore.applyRemoteProfileSyncSignals(_:)`.
public struct RemoteAiProfileSyncResult: Equatable, Sendable {
    public let rotatedProfileIds: Set<String>
    public let updatedKeyRevisions: [String: AiKeyRevisionMetadata]

    public init(
        rotatedProfileIds: Set<String>,
        updatedKeyRevisions: [String: AiKeyRevisionMetadata]
    ) {
        self.rotatedProfileIds = rotatedProfileIds
        self.updatedKeyRevisions = updatedKeyRevisions
    }
}

/// Storage backend abstraction for the opt-in CoffeeHub shared iCloud Keychain (`coffeehub.ai.keys.v1`).
public protocol SharedAiKeychainBackend: Sendable {
    /// Reads raw UTF-8 API key bytes for `profileId`, or `nil` if absent.
    func readKey(forProfileId profileId: String) throws -> Data?

    /// Writes validated UTF-8 API key bytes for `profileId` into the shared Keychain slot.
    func writeKey(_ value: Data, forProfileId profileId: String) throws

    /// Deletes the shared Keychain item for `profileId`.
    /// MUST NEVER be invoked by `disableSharedKeychainSync`; reserved strictly for explicit
    /// user-confirmed cross-app key deletion.
    func deleteKey(forProfileId profileId: String) throws

    /// Lists all valid `profileId`s currently stored in the shared Keychain service.
    func allProfileIds() throws -> Set<String>
}

/// Thread-safe in-memory implementation of `SharedAiKeychainBackend` for unit tests and mock runs.
/// Scrubs overwritten and deleted buffers using `AiKeyCodec.scrub`.
public final class InMemorySharedAiKeychainBackend: SharedAiKeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init(initialKeys: [String: String] = [:]) {
        for (profileId, rawKey) in initialKeys {
            guard AiProviderProfile.isValidProfileId(profileId),
                  AiKeyCodec.isValid(rawKey) else {
                continue
            }
            storage[profileId] = Data(rawKey.utf8)
        }
    }

    public func readKey(forProfileId profileId: String) throws -> Data? {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw SharedAiKeychainError.invalidProfileId
        }
        return lock.withLock { storage[profileId] }
    }

    public func writeKey(_ value: Data, forProfileId profileId: String) throws {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw SharedAiKeychainError.invalidProfileId
        }
        var bytes = Array(value)
        defer { AiKeyCodec.scrub(&bytes) }
        guard AiKeyCodec.isValidBytes(bytes) else {
            throw SharedAiKeychainError.invalidApiKey
        }
        let copy = Data(bytes)
        lock.withLock {
            if var existing = storage[profileId] {
                AiKeyCodec.scrub(&existing)
            }
            storage[profileId] = copy
        }
    }

    public func deleteKey(forProfileId profileId: String) throws {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw SharedAiKeychainError.invalidProfileId
        }
        lock.withLock {
            if var existing = storage.removeValue(forKey: profileId) {
                AiKeyCodec.scrub(&existing)
            }
        }
    }

    public func allProfileIds() throws -> Set<String> {
        lock.withLock { Set(storage.keys) }
    }
}

/// Darwin Keychain implementation of `SharedAiKeychainBackend` conforming to `coffeehub.ai.keys.v1`:
/// - `kSecClass`: `kSecClassGenericPassword`
/// - `kSecAttrService`: `"coffeehub.ai.keys.v1"`
/// - `kSecAttrAccount`: `"profile:<profileId>"`
/// - `kSecAttrAccessGroup`: `<AppIdentifierPrefix><OPENHOYI_SHARED_KEYCHAIN_GROUP>`
/// - `kSecAttrSynchronizable`: `kCFBooleanTrue`
/// - `kSecAttrAccessible`: `kSecAttrAccessibleAfterFirstUnlock`
/// - Memory buffers zeroized via `AiKeyCodec.scrub` (`memset_s` on Darwin).
public struct DarwinSharedAiKeychainBackend: SharedAiKeychainBackend, Sendable {
    public let service: String
    public let accessGroup: String

    public init(
        accessGroup: String,
        service: String = SharedAiKeychainContract.serviceName
    ) {
        precondition(!service.isEmpty, "Shared Keychain service must not be empty")
        precondition(!accessGroup.isEmpty, "Shared Keychain accessGroup must not be empty")
        self.service = service
        self.accessGroup = accessGroup
    }

    internal func baseQuery(forProfileId profileId: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
        ]
        if let profileId {
            query[kSecAttrAccount as String] = SharedAiKeychainContract.accountName(forProfileId: profileId)
        }
        return query
    }

    internal func addQuery(forProfileId profileId: String, value: Data) -> [String: Any] {
        var query = baseQuery(forProfileId: profileId)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        query[kSecValueData as String] = value
        return query
    }

    internal func updateAttributes(value: Data) -> [String: Any] {
        [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: value,
        ]
    }

    public func readKey(forProfileId profileId: String) throws -> Data? {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw SharedAiKeychainError.invalidProfileId
        }
        var query = baseQuery(forProfileId: profileId)
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let rawData = result as? Data else { return nil }
            var bytes = Array(rawData)
            defer { AiKeyCodec.scrub(&bytes) }
            return Data(bytes)
        case errSecItemNotFound:
            return nil
        default:
            throw SharedAiKeychainError.osStatus(status)
        }
    }

    public func writeKey(_ value: Data, forProfileId profileId: String) throws {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw SharedAiKeychainError.invalidProfileId
        }
        var bytes = Array(value)
        defer { AiKeyCodec.scrub(&bytes) }
        guard AiKeyCodec.isValidBytes(bytes) else {
            throw SharedAiKeychainError.invalidApiKey
        }
        var payload = Data(bytes)
        defer { AiKeyCodec.scrub(&payload) }

        let addStatus = SecItemAdd(addQuery(forProfileId: profileId, value: payload) as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }
        guard addStatus == errSecDuplicateItem else {
            throw SharedAiKeychainError.osStatus(addStatus)
        }
        let updateStatus = SecItemUpdate(
            baseQuery(forProfileId: profileId) as CFDictionary,
            updateAttributes(value: payload) as CFDictionary
        )
        guard updateStatus == errSecSuccess else {
            throw SharedAiKeychainError.osStatus(updateStatus)
        }
    }

    public func deleteKey(forProfileId profileId: String) throws {
        guard AiProviderProfile.isValidProfileId(profileId) else {
            throw SharedAiKeychainError.invalidProfileId
        }
        let status = SecItemDelete(baseQuery(forProfileId: profileId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SharedAiKeychainError.osStatus(status)
        }
    }

    public func allProfileIds() throws -> Set<String> {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let items = result as? [[String: Any]] else { return [] }
            var ids = Set<String>()
            for item in items {
                if let account = item[kSecAttrAccount as String] as? String,
                   let profileId = SharedAiKeychainContract.profileId(fromAccountName: account) {
                    ids.insert(profileId)
                }
            }
            return ids
        case errSecItemNotFound:
            return []
        default:
            throw SharedAiKeychainError.osStatus(status)
        }
    }

    /// Discovers the running app's `<TeamID>.` Keychain `AppIdentifierPrefix` at runtime
    /// via a temporary local probe item that is immediately deleted. Returns `nil` when running
    /// unsigned or when Keychain attributes are unavailable.
    public static func discoverAppIdentifierPrefix() -> String? {
        let probeService = "io.openhoyi.keychain.prefix.probe.v1"
        let probeAccount = "prefix_probe"
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: probeAccount,
            kSecAttrSynchronizable as String: false,
        ]

        var query = base
        query[kSecReturnAttributes as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            var add = base
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecValueData as String] = Data([0x30])
            add[kSecReturnAttributes as String] = kCFBooleanTrue as Any
            status = SecItemAdd(add as CFDictionary, &result)
        }

        defer {
            if status == errSecSuccess {
                _ = SecItemDelete(base as CFDictionary)
            }
        }

        guard status == errSecSuccess,
              let attributes = result as? [String: Any],
              let fullGroup = attributes[kSecAttrAccessGroup as String] as? String,
              SharedAiKeychainAvailability.hasTenCharTeamPrefix(fullGroup),
              let dotIndex = fullGroup.firstIndex(of: ".") else {
            return nil
        }
        return String(fullGroup[...dotIndex])
    }
}

public extension AiKeyCodec {
    /// Produces a strictly redacted human-readable hint from validated API key bytes
    /// (never exposing the full key or interior secret characters).
    static func maskedHint(for bytes: [UInt8]) -> String {
        guard isValidBytes(bytes) else {
            return "••••"
        }
        if bytes.count >= 16 {
            let prefix = String(decoding: bytes.prefix(3), as: UTF8.self)
            let suffix = String(decoding: bytes.suffix(4), as: UTF8.self)
            return "\(prefix)••••\(suffix)"
        }
        if bytes.count >= 10 {
            let prefix = String(decoding: bytes.prefix(2), as: UTF8.self)
            let suffix = String(decoding: bytes.suffix(3), as: UTF8.self)
            return "\(prefix)••••\(suffix)"
        }
        let suffix = String(decoding: bytes.suffix(3), as: UTF8.self)
        return "••••\(suffix)"
    }
}

// MARK: - CoffeeHub v1 Non-Sensitive AI Profile Bridge Adapter

/// Dependency-inverted bridge implementing `CoffeeHubAiProfileSyncBridge` (`HoyiData`) on top of
/// `AiProviderProfileStore`, `AiKeyStore`, and the converged `<sandbox>/coffeehub_cache/` baseline.
///
/// Merge-clock & security invariants:
/// - Exports strictly non-sensitive provider metadata + `(keyRevision, keyUpdatedAtMs)` (ZERO API keys).
/// - Compares each local profile against the last synced baseline (`CoffeeHubLabRoastCacheStore`):
///   - Unchanged profiles preserve `cached.updatedAtMs` and `cached.preferredForBeanCapture` (NEVER
///     stamping `nowMs`, so remote BeanHub edits and deletions are never clobbered or resurrected).
///   - Untouched factory `deepseek-official` with no prior sync baseline exports `updatedAtMs = 0` so
///     any prior companion customization wins on first sync.
///   - Genuine local edits advance `updatedAtMs = max(nowMs, cached.updatedAtMs + 1)` while preserving
///     `cached.preferredForBeanCapture`.
///   - Local deletions of previously synced non-built-in profiles emit a `deletedAtMs` tombstone, and
///     existing baseline tombstones are preserved verbatim.
/// - Applies merged remote profiles via `AiProviderProfileStore.applyRemoteSyncProfiles(...)`,
///   protecting `deepseek-official` and rotating `credentialEpoch` (invalidating `ShotReviewPreferences`
///   Grant v2) whenever remote `keyRevision`, `baseURL`, or `protocolKind` drifts.
public struct CoffeeHubAiProfileSyncBridgeAdapter: CoffeeHubAiProfileSyncBridge, Sendable {
    private let sandbox: StorageSandbox
    private let profileStore: AiProviderProfileStore
    private let keyStore: AiKeyStore

    public init(
        sandbox: StorageSandbox,
        profileStore: AiProviderProfileStore,
        keyStore: AiKeyStore
    ) {
        self.sandbox = sandbox
        self.profileStore = profileStore
        self.keyStore = keyStore
    }

    public func exportLocalSharedProfiles(
        deviceId: String,
        nowMs: Int64
    ) async throws -> [CoffeeHubSharedAiProviderProfile] {
        _ = deviceId
        let safeNow = max(0, nowMs)
        let profiles = await profileStore.allProfiles()
        let keyMetadata = keyStore.allKeyRevisionMetadata(forProfileIds: profiles.map(\.id))

        let cachedProfilesById: [String: CoffeeHubSharedAiProviderProfile]
        if let cacheStore = try? CoffeeHubLabRoastCacheStore(sandbox: sandbox) {
            cachedProfilesById = await cacheStore.snapshot().aiProfilesById
        } else {
            cachedProfilesById = [:]
        }

        let factoryDefaultDeepSeek = AiProviderPresetCatalog.defaultDeepSeekProfile()
        var exportedById: [String: CoffeeHubSharedAiProviderProfile] = [:]

        for profile in profiles {
            let localKeyMeta = keyMetadata[profile.id]
            let cached = cachedProfilesById[profile.id]

            // Pick the winning non-sensitive (keyRevision, keyUpdatedAtMs) between local KeyStore
            // and the last synced baseline without ever regressing a newer shared revision.
            let resolvedKeyRevision: String
            let resolvedKeyUpdatedAtMs: Int64
            if let localKeyMeta, !localKeyMeta.keyRevision.isEmpty {
                if let cached, !cached.keyRevision.isEmpty, cached.keyUpdatedAtMs > localKeyMeta.keyUpdatedAtMs {
                    resolvedKeyRevision = cached.keyRevision
                    resolvedKeyUpdatedAtMs = cached.keyUpdatedAtMs
                } else {
                    resolvedKeyRevision = localKeyMeta.keyRevision
                    resolvedKeyUpdatedAtMs = localKeyMeta.keyUpdatedAtMs
                }
            } else if let cached, !cached.keyRevision.isEmpty {
                resolvedKeyRevision = cached.keyRevision
                resolvedKeyUpdatedAtMs = cached.keyUpdatedAtMs
            } else {
                resolvedKeyRevision = ""
                resolvedKeyUpdatedAtMs = 0
            }

            let resolvedPreferredForBeanCapture: Bool
            let resolvedUpdatedAtMs: Int64

            if let cached {
                resolvedPreferredForBeanCapture = cached.preferredForBeanCapture
                if let prevDeleted = cached.deletedAtMs {
                    // Explicitly re-created locally after a prior remote/local deletion.
                    resolvedUpdatedAtMs = max(safeNow, max(cached.updatedAtMs, prevDeleted) + 1)
                } else if Self.nonSensitiveMetadataMatches(local: profile, cached: cached) {
                    // Unchanged since last sync: preserve baseline clock so newer remote edits/deletes win!
                    resolvedUpdatedAtMs = cached.updatedAtMs
                } else {
                    // Genuine local edit since last sync: advance clock strictly above baseline.
                    resolvedUpdatedAtMs = max(safeNow, cached.updatedAtMs + 1)
                }
            } else {
                resolvedPreferredForBeanCapture = false
                if profile.isBuiltInDefault && Self.profilesEqualForInitialDefault(profile, factoryDefaultDeepSeek) {
                    // Untouched factory `deepseek-official` on first sync yields to any prior peer customization.
                    resolvedUpdatedAtMs = 0
                } else {
                    resolvedUpdatedAtMs = max(safeNow, resolvedKeyUpdatedAtMs)
                }
            }

            exportedById[profile.id] = CoffeeHubSharedAiProviderProfile(
                id: profile.id,
                name: profile.name,
                protocolKind: profile.protocolKind.rawValue,
                baseURL: profile.effectiveBaseURL,
                modelId: profile.modelId,
                supportsVision: profile.supportsVision,
                supportsReasoningEffort: profile.supportsReasoningEffort,
                allowLocalNetworkHTTP: profile.allowLocalNetworkHTTP,
                contextWindowTokens: profile.contextWindowTokens,
                documentExtractionMode: profile.effectiveDocumentExtractionMode.rawValue,
                isBuiltInDefault: profile.isBuiltInDefault,
                preferredForBeanCapture: resolvedPreferredForBeanCapture,
                keyRevision: resolvedKeyRevision,
                keyUpdatedAtMs: resolvedKeyUpdatedAtMs,
                updatedAtMs: resolvedUpdatedAtMs,
                deletedAtMs: nil
            )
        }

        // Emit/preserve tombstones for non-built-in profiles that existed in the last synced baseline
        // and are no longer present in local `AiProviderProfileStore`.
        for (cachedId, cached) in cachedProfilesById where exportedById[cachedId] == nil {
            guard cachedId != AiProviderPresetCatalog.builtInDeepSeekProfileId,
                  !cached.isBuiltInDefault else {
                continue
            }
            if cached.deletedAtMs != nil {
                // Already tombstoned at last sync: preserve tombstone verbatim.
                exportedById[cachedId] = cached
            } else {
                // Previously alive, now deleted locally on OpenHOYI: emit deletion tombstone.
                var tomb = cached
                let deleteTs = max(safeNow, cached.updatedAtMs + 1)
                tomb.updatedAtMs = deleteTs
                tomb.deletedAtMs = deleteTs
                exportedById[cachedId] = tomb
            }
        }

        return exportedById.values.sorted { $0.id < $1.id }
    }

    public func applyMergedSharedProfiles(
        _ profiles: [CoffeeHubSharedAiProviderProfile],
        changeSignals: [CoffeeHubRemoteAiProfileChangeSignal],
        nowMs: Int64
    ) async throws -> Bool {
        _ = nowMs
        var upserts: [RemoteAiProfileSyncBatchItem] = []
        var deletedIds = Set<String>()
        var handledSignalIds = Set<String>()

        for shared in profiles {
            guard AiProviderProfile.isValidProfileId(shared.id) else { continue }
            if shared.deletedAtMs != nil {
                if shared.id != AiProviderPresetCatalog.builtInDeepSeekProfileId && !shared.isBuiltInDefault {
                    deletedIds.insert(shared.id)
                }
                continue
            }
            guard let proto = AiProviderProtocol(rawValue: shared.protocolKind) else { continue }
            let docMode = AiDocumentExtractionMode(rawValue: shared.documentExtractionMode)
                ?? (proto == .deepseekOfficial ? .deepSeekCloudOcr : .localOffline)

            let localProfile = AiProviderProfile(
                id: shared.id,
                name: shared.name,
                protocolKind: proto,
                baseURL: proto == .deepseekOfficial ? nil : shared.baseURL,
                modelId: shared.modelId,
                supportsVision: shared.supportsVision,
                supportsReasoningEffort: shared.supportsReasoningEffort,
                allowLocalNetworkHTTP: proto == .openAICompatible ? shared.allowLocalNetworkHTTP : false,
                contextWindowTokens: shared.contextWindowTokens,
                documentExtractionMode: docMode,
                isBuiltInDefault: shared.isBuiltInDefault || shared.id == AiProviderPresetCatalog.builtInDeepSeekProfileId
            )

            let trimmedRev = shared.keyRevision.trimmingCharacters(in: .whitespacesAndNewlines)
            upserts.append(
                RemoteAiProfileSyncBatchItem(
                    profile: localProfile,
                    keyRevision: trimmedRev.isEmpty ? nil : trimmedRev,
                    keyUpdatedAtMs: shared.keyUpdatedAtMs > 0 ? shared.keyUpdatedAtMs : nil
                )
            )
            handledSignalIds.insert(shared.id)
        }

        let applyResult = try await profileStore.applyRemoteSyncProfiles(
            upserts: upserts,
            deletedProfileIds: deletedIds
        )

        var extraSignals: [RemoteAiProfileSyncSignal] = []
        for signal in changeSignals where signal.keyRevisionChanged || signal.baseURLChanged {
            guard !handledSignalIds.contains(signal.profileId),
                  AiProviderProfile.isValidProfileId(signal.profileId) else {
                continue
            }
            extraSignals.append(
                RemoteAiProfileSyncSignal(
                    profileId: signal.profileId,
                    keyRevision: signal.keyRevisionChanged && !signal.newKeyRevision.isEmpty
                        ? signal.newKeyRevision
                        : nil,
                    keyUpdatedAtMs: signal.keyUpdatedAtMs > 0 ? signal.keyUpdatedAtMs : nil,
                    baseURL: signal.baseURLChanged ? (signal.newBaseURL ?? "") : nil,
                    protocolKind: nil
                )
            )
        }
        let extraResult = try keyStore.applyRemoteProfileSyncSignals(extraSignals)

        return !applyResult.upsertedProfileIds.isEmpty
            || !applyResult.deletedProfileIds.isEmpty
            || !applyResult.rotatedCredentialEpochProfileIds.isEmpty
            || !extraResult.rotatedProfileIds.isEmpty
    }

    private static func nonSensitiveMetadataMatches(
        local: AiProviderProfile,
        cached: CoffeeHubSharedAiProviderProfile
    ) -> Bool {
        let localBase = local.protocolKind == .deepseekOfficial ? nil : canonicalOptionalURL(local.effectiveBaseURL)
        let cachedBase = local.protocolKind == .deepseekOfficial ? nil : canonicalOptionalURL(cached.baseURL)
        return local.name == cached.name
            && local.protocolKind.rawValue == cached.protocolKind
            && localBase == cachedBase
            && local.modelId == cached.modelId
            && local.supportsVision == cached.supportsVision
            && local.supportsReasoningEffort == cached.supportsReasoningEffort
            && local.allowLocalNetworkHTTP == cached.allowLocalNetworkHTTP
            && local.contextWindowTokens == cached.contextWindowTokens
            && local.effectiveDocumentExtractionMode.rawValue == cached.documentExtractionMode
            && local.isBuiltInDefault == cached.isBuiltInDefault
    }

    private static func profilesEqualForInitialDefault(
        _ lhs: AiProviderProfile,
        _ rhs: AiProviderProfile
    ) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.protocolKind == rhs.protocolKind
            && lhs.modelId == rhs.modelId
            && lhs.effectiveDocumentExtractionMode == rhs.effectiveDocumentExtractionMode
    }

    private static func canonicalOptionalURL(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        var candidate = trimmed
        while candidate.count > 1 && candidate.hasSuffix("/") {
            candidate.removeLast()
        }
        return candidate
    }
}
