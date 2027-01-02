import CryptoKit
import Foundation
import HoyiProtocol

// MARK: - Sync Specification & Security Boundaries

/// Canonical specification for zero-entitlement iCloud Drive folder incremental sync (`schemaVersion = 1`).
///
/// Architectural guarantees:
/// - Plaintext, human-readable structured JSON (zero extra passphrase encryption).
/// - Zero iCloud/CloudKit entitlements required (uses user-selected Security-Scoped folder).
/// - Per-device write isolation (`devices/<deviceId>/*.json`) eliminates iCloud conflict copies.
/// - Immutable per-shot shards (`shots/<shotId>.json` + `shots/<shotId>.tsv`) and content-addressed
///   wallpapers (`assets/bg-<sha256>.jpg`) prevent redundant re-uploads.
/// - Hard exclusion firewall: BLE passwords, AI API keys, `credentialEpoch`, BeanShelf HMAC,
///   Open MCP tokens, device-local `"devices"` BLE UUIDs, and `mock-sandbox/` can never enter sync.
public enum CloudDriveSyncSpec {
    public static let format = "openhoyi-icloud-drive-sync"
    public static let schemaVersion = 1

    public static let shotsDirectoryName = "shots"
    public static let devicesDirectoryName = "devices"
    public static let assetsDirectoryName = "assets"

    public static let curvesFileName = "curves.json"
    public static let sequencesFileName = "sequences.json"
    public static let journalFileName = "journal.json"
    public static let shotReviewsFileName = "shot_reviews.json"
    public static let prefsFileName = "prefs.json"
    public static let beansFileName = "beans.json"
    public static let aiSessionsFileName = "ai_sessions.json"
    public static let aiReportsFileName = "ai_reports.json"

    /// Device snapshot files owned exclusively by `coffee-hub/v1/` when `.nativePrivateUbiquity` is active.
    /// In addition, `providerProfiles` (`profiles`, `profileTombstones`, active profile pointers) are
    /// stripped from `ai_sessions.json` so `coffee-hub/v1/devices/*/ai_profiles.json` is the sole authority.
    public static let coffeeHubAuthorityExcludedDeviceFiles: Set<String> = [
        beansFileName,
        journalFileName,
        shotReviewsFileName,
    ]

    public static let localSyncStateDirectoryName = "sync-state"
    public static let localSyncStateFileName = "cloud_sync_local_state_v1.json"

    public static let maxJsonFileBytes = 16 * 1024 * 1024
    public static let maxWallpaperBytes = 16 * 1024 * 1024
    public static let maxSampleFileBytes = ShotHistoryStore.maxSampleFileBytes
    public static let maxDeviceDirectories = 64
    public static let maxShotShards = 5_000
    public static let defaultDownloadTimeoutSeconds: TimeInterval = 8.0

    /// The 22 non-history preference groups derived from `AppBackupSpec.allPreferences`
    /// (`shot_history` is synced natively as immutable per-shot shards under `shots/`).
    public static let syncedPreferenceGroups: [String] = AppBackupSpec.allPreferences.filter {
        $0 != PreferenceGroup.shotHistory.rawValue
    }

    public static let syncedPreferenceGroupSet: Set<String> = Set(syncedPreferenceGroups)

    /// Preference groups gated by `CloudDriveSyncSettings.syncAppearanceAndWallpaper`.
    public static let appearanceAndWallpaperPreferenceGroups: Set<String> = [
        PreferenceGroup.appearance.rawValue,
        PreferenceGroup.pageBackground.rawValue,
    ]

    /// Device-local or secret groups explicitly forbidden from cross-device sync.
    public static let forbiddenPreferenceGroups: Set<String> = [
        PreferencesStore.localDevicesGroup,
        "coffee_credentials",
        "coffee_credential_failures",
        "ai_credentials_v1",
        "ai_automatic_shot_review_setting_v1",
        "ai_consent",
        "beanshelf_sync_secrets",
        "device_auto_connect_session",
        "machine_write_safety",
        "app_backup",
        "open_mcp_service",
        "lan_device_identity",
        "visualizer_credentials_v1",
    ]

    private static let deviceIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{1,64}\z"#)
    private static let sha256LowerRegex = try! NSRegularExpression(pattern: #"\A[0-9a-f]{64}\z"#)
    private static let wallpaperAssetRegex = try! NSRegularExpression(pattern: #"\Abg-([0-9a-f]{64})\.jpg\z"#)

    public static func isValidDeviceId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\n"), !id.contains("\r") else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return deviceIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func isValidSha256Hex(_ hex: String) -> Bool {
        guard hex.count == 64, !hex.contains("\n"), !hex.contains("\r") else { return false }
        let range = NSRange(hex.startIndex..<hex.endIndex, in: hex)
        return sha256LowerRegex.firstMatch(in: hex, options: [], range: range) != nil
    }

    public static func wallpaperAssetFileName(sha256: String) throws -> String {
        let lower = sha256.lowercased()
        guard isValidSha256Hex(lower) else {
            throw CloudDriveSyncError.pathTraversalDetected("invalid wallpaper hash")
        }
        return "bg-\(lower).jpg"
    }

    public static func extractWallpaperAssetSha256(from fileName: String) -> String? {
        guard !fileName.contains("\n"), !fileName.contains("\r") else { return nil }
        let range = NSRange(fileName.startIndex..<fileName.endIndex, in: fileName)
        guard let match = wallpaperAssetRegex.firstMatch(in: fileName, options: [], range: range),
              match.numberOfRanges == 2,
              let hashRange = Range(match.range(at: 1), in: fileName) else {
            return nil
        }
        return String(fileName[hashRange])
    }

    public static func isAllowedPreferenceGroup(_ group: String, includeAppearanceAndWallpaper: Bool) -> Bool {
        guard syncedPreferenceGroupSet.contains(group),
              !forbiddenPreferenceGroups.contains(group) else {
            return false
        }
        if !includeAppearanceAndWallpaper && appearanceAndWallpaperPreferenceGroups.contains(group) {
            return false
        }
        return true
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Re-encodes any JSON string with deterministically sorted keys so cross-device diffs and
    /// hashes never fluctuate due to Swift Dictionary hash-seed randomization.
    public static func canonicalizeJSONString(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let sorted = try? JSONSerialization.data(
                  withJSONObject: obj,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: sorted, encoding: .utf8) else {
            return raw
        }
        return text
    }

    /// Deterministic SHA-256 over a JSON string independent of original dictionary key order.
    public static func canonicalJSONSha256Hex(_ raw: String) -> String {
        if let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data, options: []),
           let digest = try? CanonicalJSONChecksum.sha256Hex(obj) {
            return digest
        }
        return sha256Hex(Data(canonicalizeJSONString(raw).utf8))
    }

    public static func isSafePathComponent(_ name: String) -> Bool {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        return true
    }
}

// MARK: - Sync Transport Mode, Configuration, Outcome, Summary & Errors

/// Selects how OpenHOYI syncs via iCloud:
/// - `.folderBookmark` (default): zero-entitlement user-selected Security-Scoped folder syncing all domains.
/// - `.nativePrivateUbiquity`: paid Apple Developer private-scope Ubiquity Container (`openhoyi/v1/` for
///   OpenHOYI-exclusive domains + `coffee-hub/v1/` as single authority for the 4 shared CoffeeHub domains).
public enum CloudSyncTransportMode: String, Codable, CaseIterable, Equatable, Sendable {
    case folderBookmark = "folder_bookmark"
    case nativePrivateUbiquity = "native_private_ubiquity"

    /// When `true`, `CloudDriveSyncEngine` skips the 4 overlapping CoffeeHub domains
    /// (`beans.json`, `journal.json`, `shot_reviews.json`, and `providerProfiles` in `ai_sessions.json`).
    public var defersSharedDomainsToCoffeeHub: Bool {
        self == .nativePrivateUbiquity
    }
}

public enum CloudDriveSyncOutcome: String, Codable, CaseIterable, Equatable, Sendable {
    case none = "none"
    case success = "success"
    case failed = "failed"
    case permissionLost = "permission_lost"
    case pausedMock = "paused_mock"
    case pausedBrewing = "paused_brewing"
    case skippedNoFolder = "skipped_no_folder"
    case skippedDisabled = "skipped_disabled"
    case skippedBusy = "skipped_busy"
}

public struct CloudDriveSyncSummary: Codable, Equatable, Sendable {
    public var shotsUploaded: Int
    public var shotsDownloaded: Int
    public var shotsDeleted: Int
    public var curvesMerged: Int
    public var sequencesMerged: Int
    public var journalMerged: Int
    public var shotReviewsMerged: Int
    public var beanEventsMerged: Int
    public var beanMetadataMerged: Int
    public var preferenceGroupsMerged: Int
    public var wallpaperSynced: Bool
    public var aiSessionsMerged: Int
    public var aiProfilesMerged: Int
    public var aiReportsMerged: Int
    public var peerDeviceCount: Int
    public var pendingCloudDownloads: Int
    public var localChangesApplied: Bool
    public var syncedAtMs: Int64

    public init(
        shotsUploaded: Int = 0,
        shotsDownloaded: Int = 0,
        shotsDeleted: Int = 0,
        curvesMerged: Int = 0,
        sequencesMerged: Int = 0,
        journalMerged: Int = 0,
        shotReviewsMerged: Int = 0,
        beanEventsMerged: Int = 0,
        beanMetadataMerged: Int = 0,
        preferenceGroupsMerged: Int = 0,
        wallpaperSynced: Bool = false,
        aiSessionsMerged: Int = 0,
        aiProfilesMerged: Int = 0,
        aiReportsMerged: Int = 0,
        peerDeviceCount: Int = 0,
        pendingCloudDownloads: Int = 0,
        localChangesApplied: Bool = false,
        syncedAtMs: Int64 = 0
    ) {
        self.shotsUploaded = max(0, shotsUploaded)
        self.shotsDownloaded = max(0, shotsDownloaded)
        self.shotsDeleted = max(0, shotsDeleted)
        self.curvesMerged = max(0, curvesMerged)
        self.sequencesMerged = max(0, sequencesMerged)
        self.journalMerged = max(0, journalMerged)
        self.shotReviewsMerged = max(0, shotReviewsMerged)
        self.beanEventsMerged = max(0, beanEventsMerged)
        self.beanMetadataMerged = max(0, beanMetadataMerged)
        self.preferenceGroupsMerged = max(0, preferenceGroupsMerged)
        self.wallpaperSynced = wallpaperSynced
        self.aiSessionsMerged = max(0, aiSessionsMerged)
        self.aiProfilesMerged = max(0, aiProfilesMerged)
        self.aiReportsMerged = max(0, aiReportsMerged)
        self.peerDeviceCount = max(0, peerDeviceCount)
        self.pendingCloudDownloads = max(0, pendingCloudDownloads)
        self.localChangesApplied = localChangesApplied
        self.syncedAtMs = max(0, syncedAtMs)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            shotsUploaded: try c.decodeIfPresent(Int.self, forKey: .shotsUploaded) ?? 0,
            shotsDownloaded: try c.decodeIfPresent(Int.self, forKey: .shotsDownloaded) ?? 0,
            shotsDeleted: try c.decodeIfPresent(Int.self, forKey: .shotsDeleted) ?? 0,
            curvesMerged: try c.decodeIfPresent(Int.self, forKey: .curvesMerged) ?? 0,
            sequencesMerged: try c.decodeIfPresent(Int.self, forKey: .sequencesMerged) ?? 0,
            journalMerged: try c.decodeIfPresent(Int.self, forKey: .journalMerged) ?? 0,
            shotReviewsMerged: try c.decodeIfPresent(Int.self, forKey: .shotReviewsMerged) ?? 0,
            beanEventsMerged: try c.decodeIfPresent(Int.self, forKey: .beanEventsMerged) ?? 0,
            beanMetadataMerged: try c.decodeIfPresent(Int.self, forKey: .beanMetadataMerged) ?? 0,
            preferenceGroupsMerged: try c.decodeIfPresent(Int.self, forKey: .preferenceGroupsMerged) ?? 0,
            wallpaperSynced: try c.decodeIfPresent(Bool.self, forKey: .wallpaperSynced) ?? false,
            aiSessionsMerged: try c.decodeIfPresent(Int.self, forKey: .aiSessionsMerged) ?? 0,
            aiProfilesMerged: try c.decodeIfPresent(Int.self, forKey: .aiProfilesMerged) ?? 0,
            aiReportsMerged: try c.decodeIfPresent(Int.self, forKey: .aiReportsMerged) ?? 0,
            peerDeviceCount: try c.decodeIfPresent(Int.self, forKey: .peerDeviceCount) ?? 0,
            pendingCloudDownloads: try c.decodeIfPresent(Int.self, forKey: .pendingCloudDownloads) ?? 0,
            localChangesApplied: try c.decodeIfPresent(Bool.self, forKey: .localChangesApplied) ?? false,
            syncedAtMs: try c.decodeIfPresent(Int64.self, forKey: .syncedAtMs) ?? 0
        )
    }
}

/// Device-local sync settings persisted exclusively in local `UserDefaults`.
/// Security-Scoped `bookmarkData` lives in a separate local key and is NEVER serialized into sync files.
public struct CloudDriveSyncSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var transportMode: CloudSyncTransportMode
    public var folderLabel: String?
    public var deviceId: String
    public var lastSyncAtMs: Int64?
    public var syncAppearanceAndWallpaper: Bool
    public var lastOutcome: CloudDriveSyncOutcome
    public var lastError: String?
    public var lastSummary: CloudDriveSyncSummary?

    public init(
        enabled: Bool = false,
        transportMode: CloudSyncTransportMode = .folderBookmark,
        folderLabel: String? = nil,
        deviceId: String = "dev-\(UUID().uuidString.lowercased())",
        lastSyncAtMs: Int64? = nil,
        syncAppearanceAndWallpaper: Bool = true,
        lastOutcome: CloudDriveSyncOutcome = .none,
        lastError: String? = nil,
        lastSummary: CloudDriveSyncSummary? = nil
    ) {
        self.enabled = enabled
        self.transportMode = transportMode
        self.folderLabel = folderLabel
        self.deviceId = CloudDriveSyncSpec.isValidDeviceId(deviceId)
            ? deviceId
            : "dev-\(UUID().uuidString.lowercased())"
        self.lastSyncAtMs = lastSyncAtMs
        self.syncAppearanceAndWallpaper = syncAppearanceAndWallpaper
        self.lastOutcome = lastOutcome
        self.lastError = lastError
        self.lastSummary = lastSummary
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            transportMode: try c.decodeIfPresent(CloudSyncTransportMode.self, forKey: .transportMode) ?? .folderBookmark,
            folderLabel: try c.decodeIfPresent(String.self, forKey: .folderLabel),
            deviceId: try c.decodeIfPresent(String.self, forKey: .deviceId) ?? "dev-\(UUID().uuidString.lowercased())",
            lastSyncAtMs: try c.decodeIfPresent(Int64.self, forKey: .lastSyncAtMs),
            syncAppearanceAndWallpaper: try c.decodeIfPresent(Bool.self, forKey: .syncAppearanceAndWallpaper) ?? true,
            lastOutcome: try c.decodeIfPresent(CloudDriveSyncOutcome.self, forKey: .lastOutcome) ?? .none,
            lastError: try c.decodeIfPresent(String.self, forKey: .lastError),
            lastSummary: try c.decodeIfPresent(CloudDriveSyncSummary.self, forKey: .lastSummary)
        )
    }

    public mutating func markAuthorized(folderLabel: String?) {
        self.folderLabel = folderLabel
        if lastOutcome == .permissionLost {
            lastOutcome = .none
        }
        lastError = nil
    }

    public mutating func markPermissionLost(error: String) {
        lastOutcome = .permissionLost
        lastError = error
    }

    public mutating func recordSuccess(summary: CloudDriveSyncSummary) {
        lastSyncAtMs = summary.syncedAtMs
        lastOutcome = .success
        lastError = nil
        lastSummary = summary
    }

    public mutating func recordFailure(error: String) {
        lastOutcome = .failed
        lastError = error
    }
}

public enum CloudDriveSyncError: Error, Equatable, Sendable {
    case mockSandboxForbidden
    case extractionActive
    case invalidDeviceId(String)
    case symlinkDetected(String)
    case pathTraversalDetected(String)
    case notADirectory(String)
    case permissionLost(String)
    case unsupportedSchemaVersion(Int)
    case corruptedPayload(String)
    case downloadTimeout(String)
    case ioError(String)
}

// MARK: - Soft-Delete Tombstone

/// Deterministic soft-delete tombstone propagated across devices via per-device JSON files.
public struct SyncTombstone: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let deletedAtMs: Int64
    public let deletedByDeviceId: String

    public init(id: String, deletedAtMs: Int64, deletedByDeviceId: String) {
        self.id = id
        self.deletedAtMs = max(0, deletedAtMs)
        self.deletedByDeviceId = deletedByDeviceId
    }
}

// MARK: - Shots Immutable Shard (`shots/<shotId>.json`)

public struct SyncedShotShardDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let shot: ShotHistoryEntry
    public let hasSamples: Bool
    public let samplesSha256: String?
    public let beverageSidecarTSV: String?
    public let compensationSidecarTSV: String?
    public let stageMarkersSidecarTSV: String?
    public let writtenByDeviceId: String
    public let writtenAtMs: Int64

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        shot: ShotHistoryEntry,
        hasSamples: Bool,
        samplesSha256: String? = nil,
        beverageSidecarTSV: String? = nil,
        compensationSidecarTSV: String? = nil,
        stageMarkersSidecarTSV: String? = nil,
        writtenByDeviceId: String,
        writtenAtMs: Int64
    ) {
        self.schemaVersion = schemaVersion
        self.shot = shot
        self.hasSamples = hasSamples
        self.samplesSha256 = samplesSha256
        self.beverageSidecarTSV = beverageSidecarTSV
        self.compensationSidecarTSV = compensationSidecarTSV
        self.stageMarkersSidecarTSV = stageMarkersSidecarTSV
        self.writtenByDeviceId = writtenByDeviceId
        self.writtenAtMs = max(0, writtenAtMs)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try c.decode(Int.self, forKey: .schemaVersion),
            shot: try c.decode(ShotHistoryEntry.self, forKey: .shot),
            hasSamples: try c.decode(Bool.self, forKey: .hasSamples),
            samplesSha256: try c.decodeIfPresent(String.self, forKey: .samplesSha256),
            beverageSidecarTSV: try c.decodeIfPresent(String.self, forKey: .beverageSidecarTSV),
            compensationSidecarTSV: try c.decodeIfPresent(String.self, forKey: .compensationSidecarTSV),
            stageMarkersSidecarTSV: try c.decodeIfPresent(String.self, forKey: .stageMarkersSidecarTSV),
            writtenByDeviceId: try c.decode(String.self, forKey: .writtenByDeviceId),
            writtenAtMs: try c.decode(Int64.self, forKey: .writtenAtMs)
        )
    }
}

// MARK: - Per-Device Curves (`devices/<deviceId>/curves.json`)

public struct SyncedCurveRecord: Codable, Equatable, Sendable {
    public let id: String
    public let documentJSON: String
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(
        id: String,
        documentJSON: String,
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        self.id = id
        self.documentJSON = documentJSON
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedCurvesDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let records: [SyncedCurveRecord]
    public let tombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        records: [SyncedCurveRecord],
        tombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.records = records
        self.tombstones = tombstones
    }
}

// MARK: - Per-Device Sequences (`devices/<deviceId>/sequences.json`)

public struct SyncedSequenceRecord: Codable, Equatable, Sendable {
    public let id: String
    public let documentJSON: String
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(
        id: String,
        documentJSON: String,
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        self.id = id
        self.documentJSON = documentJSON
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedSequencesDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let records: [SyncedSequenceRecord]
    public let tombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        records: [SyncedSequenceRecord],
        tombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.records = records
        self.tombstones = tombstones
    }
}

// MARK: - Per-Device Brew Journal & Shot Tombstones (`devices/<deviceId>/journal.json`)

public struct SyncedJournalObservation: Codable, Equatable, Sendable {
    public let id: String
    public let curveId: String
    public let startedAtMs: Int64
    public var endedAtMs: Int64?
    public var elapsedMs: Int64?
    public var status: ShotStatus
    public var reason: String?
    public var weightHundredthsGram: Int?
    public var observedMachineElapsedSeconds: Int?
    public var timingEvidenceVersion: Int
    public var observedSampleCoverageMs: Int64?
    public var machineTimingInterrupted: Bool?
    public var slot: Int?

    public init(from obs: BrewJournalObservation) {
        self.id = obs.id
        self.curveId = obs.curveId
        self.startedAtMs = obs.startedAtMs
        self.endedAtMs = obs.endedAtMs
        self.elapsedMs = obs.elapsedMs
        self.status = obs.status
        self.reason = obs.reason
        self.weightHundredthsGram = obs.weightHundredthsGram
        self.observedMachineElapsedSeconds = obs.observedMachineElapsedSeconds
        self.timingEvidenceVersion = obs.timingEvidenceVersion
        self.observedSampleCoverageMs = obs.observedSampleCoverageMs
        self.machineTimingInterrupted = obs.machineTimingInterrupted
        self.slot = obs.slot
    }

    public func toDomain() -> BrewJournalObservation {
        BrewJournalObservation(
            id: id,
            curveId: curveId,
            startedAtMs: startedAtMs,
            endedAtMs: endedAtMs,
            elapsedMs: elapsedMs,
            status: status,
            reason: reason,
            weightHundredthsGram: weightHundredthsGram,
            observedMachineElapsedSeconds: observedMachineElapsedSeconds,
            timingEvidenceVersion: timingEvidenceVersion,
            observedSampleCoverageMs: observedSampleCoverageMs,
            machineTimingInterrupted: machineTimingInterrupted,
            slot: slot
        )
    }
}

public struct SyncedJournalNotes: Codable, Equatable, Sendable {
    public var beanId: String?
    public var beanName: String?
    public var doseMg: Int64?
    public var grind: String
    public var curveExpectation: String
    public var taste: String
    public var nextAdjustment: String
    public var rating: Int?
    public var notesUpdatedAtMs: Int64?

    public init(from notes: BrewJournalNotes) {
        self.beanId = notes.beanId
        self.beanName = notes.beanName
        self.doseMg = notes.doseMg
        self.grind = notes.grind
        self.curveExpectation = notes.curveExpectation
        self.taste = notes.taste
        self.nextAdjustment = notes.nextAdjustment
        self.rating = notes.rating
        self.notesUpdatedAtMs = notes.notesUpdatedAtMs
    }

    public func toDomain() -> BrewJournalNotes {
        BrewJournalNotes(
            beanId: beanId,
            beanName: beanName,
            doseMg: doseMg,
            grind: grind,
            curveExpectation: curveExpectation,
            taste: taste,
            nextAdjustment: nextAdjustment,
            rating: rating,
            notesUpdatedAtMs: notesUpdatedAtMs
        )
    }
}

public struct SyncedJournalRecord: Codable, Equatable, Sendable {
    public let shotId: String
    public let observation: SyncedJournalObservation
    public let notes: SyncedJournalNotes
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(
        shotId: String,
        observation: SyncedJournalObservation,
        notes: SyncedJournalNotes,
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        self.shotId = shotId
        self.observation = observation
        self.notes = notes
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }

    public init(entry: BrewJournalEntry, updatedAtMs: Int64, updatedByDeviceId: String) {
        self.init(
            shotId: entry.observation.id,
            observation: SyncedJournalObservation(from: entry.observation),
            notes: SyncedJournalNotes(from: entry.notes),
            updatedAtMs: updatedAtMs,
            updatedByDeviceId: updatedByDeviceId
        )
    }
}

public struct SyncedJournalDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let records: [SyncedJournalRecord]
    public let tombstones: [SyncTombstone]
    public let shotTombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        records: [SyncedJournalRecord],
        tombstones: [SyncTombstone] = [],
        shotTombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.records = records
        self.tombstones = tombstones
        self.shotTombstones = shotTombstones
    }
}

// MARK: - Per-Device Shot Reviews (`devices/<deviceId>/shot_reviews.json`)

public struct SyncedShotReviewRecord: Codable, Equatable, Sendable {
    public let shotId: String
    public let status: ShotReviewStatus
    public let text: String?
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(
        shotId: String,
        status: ShotReviewStatus,
        text: String? = nil,
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        self.shotId = shotId
        self.status = status
        self.text = status == .ready ? text : nil
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedShotReviewsDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let records: [SyncedShotReviewRecord]
    public let tombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        records: [SyncedShotReviewRecord],
        tombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.records = records
        self.tombstones = tombstones
    }
}

// MARK: - Per-Device Preferences & Wallpaper Reference (`devices/<deviceId>/prefs.json`)

public struct SyncedPreferenceValue: Codable, Equatable, Sendable {
    public let type: String
    public let stringValue: String?
    public let intValue: Int32?
    public let longValue: Int64?
    public let floatValue: Float?
    public let boolValue: Bool?
    public let stringSetValue: [String]?

    public init(from value: PreferenceValue) {
        switch value {
        case .string(let v):
            self.type = "STRING"
            self.stringValue = v
            self.intValue = nil
            self.longValue = nil
            self.floatValue = nil
            self.boolValue = nil
            self.stringSetValue = nil
        case .int(let v):
            self.type = "INT"
            self.stringValue = nil
            self.intValue = v
            self.longValue = nil
            self.floatValue = nil
            self.boolValue = nil
            self.stringSetValue = nil
        case .long(let v):
            self.type = "LONG"
            self.stringValue = nil
            self.intValue = nil
            self.longValue = v
            self.floatValue = nil
            self.boolValue = nil
            self.stringSetValue = nil
        case .float(let v):
            self.type = "FLOAT"
            self.stringValue = nil
            self.intValue = nil
            self.longValue = nil
            self.floatValue = v
            self.boolValue = nil
            self.stringSetValue = nil
        case .bool(let v):
            self.type = "BOOLEAN"
            self.stringValue = nil
            self.intValue = nil
            self.longValue = nil
            self.floatValue = nil
            self.boolValue = v
            self.stringSetValue = nil
        case .stringSet(let v):
            self.type = "STRING_SET"
            self.stringValue = nil
            self.intValue = nil
            self.longValue = nil
            self.floatValue = nil
            self.boolValue = nil
            self.stringSetValue = v.sorted()
        }
    }

    public func toDomain() -> PreferenceValue? {
        switch type {
        case "STRING":
            return stringValue.map { .string($0) }
        case "INT":
            return intValue.map { .int($0) }
        case "LONG":
            return longValue.map { .long($0) }
        case "FLOAT":
            guard let f = floatValue, f.isFinite else { return nil }
            return .float(f)
        case "BOOLEAN":
            return boolValue.map { .bool($0) }
        case "STRING_SET":
            return stringSetValue.map { .stringSet(Set($0)) }
        default:
            return nil
        }
    }
}

public struct SyncedPreferenceGroupRecord: Codable, Equatable, Sendable {
    public let group: String
    public let entries: [String: SyncedPreferenceValue]
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(
        group: String,
        entries: [String: SyncedPreferenceValue],
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        self.group = group
        self.entries = entries
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }

    public init(
        group: String,
        domainEntries: [String: PreferenceValue],
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        var mapped: [String: SyncedPreferenceValue] = [:]
        mapped.reserveCapacity(domainEntries.count)
        for (k, v) in domainEntries {
            mapped[k] = SyncedPreferenceValue(from: v)
        }
        self.init(
            group: group,
            entries: mapped,
            updatedAtMs: updatedAtMs,
            updatedByDeviceId: updatedByDeviceId
        )
    }

    public func toDomainEntries() -> [String: PreferenceValue] {
        var out: [String: PreferenceValue] = [:]
        out.reserveCapacity(entries.count)
        for (k, v) in entries {
            if let decoded = v.toDomain() {
                out[k] = decoded
            }
        }
        return out
    }
}

public struct SyncedWallpaperRef: Codable, Equatable, Sendable {
    public let photoId: String
    public let sha256: String
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(photoId: String, sha256: String, updatedAtMs: Int64, updatedByDeviceId: String) {
        self.photoId = photoId
        self.sha256 = sha256.lowercased()
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedPrefsDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let groups: [SyncedPreferenceGroupRecord]
    public let wallpaperRef: SyncedWallpaperRef?

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        groups: [SyncedPreferenceGroupRecord],
        wallpaperRef: SyncedWallpaperRef? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.groups = groups
        self.wallpaperRef = wallpaperRef
    }
}

// MARK: - Per-Device Beans Ledger & Metadata (`devices/<deviceId>/beans.json`)

public struct SyncedBeanBatchPayload: Codable, Equatable, Sendable {
    public let id: String
    public let beanId: String
    public let beanName: String
    public let initialMg: Int64
    public let purchasedOnEpochDay: Int64?
    public let roastedOnEpochDay: Int64?
    public let openedOnEpochDay: Int64?

    public init(from batch: BeanBatch) {
        self.id = batch.id
        self.beanId = batch.bean.id
        self.beanName = batch.bean.name
        self.initialMg = batch.initialMg
        self.purchasedOnEpochDay = batch.purchasedOnEpochDay
        self.roastedOnEpochDay = batch.roastedOnEpochDay
        self.openedOnEpochDay = batch.openedOnEpochDay
    }

    public init(
        id: String,
        beanId: String,
        beanName: String,
        initialMg: Int64,
        purchasedOnEpochDay: Int64? = nil,
        roastedOnEpochDay: Int64? = nil,
        openedOnEpochDay: Int64? = nil
    ) {
        self.id = id
        self.beanId = beanId
        self.beanName = beanName
        self.initialMg = initialMg
        self.purchasedOnEpochDay = purchasedOnEpochDay
        self.roastedOnEpochDay = roastedOnEpochDay
        self.openedOnEpochDay = openedOnEpochDay
    }

    public func toDomain() -> BeanBatch {
        BeanBatch(
            id: id,
            bean: Bean(id: beanId, name: beanName),
            initialMg: initialMg,
            purchasedOnEpochDay: purchasedOnEpochDay,
            roastedOnEpochDay: roastedOnEpochDay,
            openedOnEpochDay: openedOnEpochDay
        )
    }
}

public enum SyncedBeanEventKind: String, Codable, Equatable, Sendable {
    case add = "ADD"
    case consume = "CONSUME"
    case adjust = "ADJUST"

    public init(domain: InventoryEventKind) {
        switch domain {
        case .add: self = .add
        case .consume: self = .consume
        case .adjust: self = .adjust
        }
    }
}

public struct SyncedBeanEventRecord: Codable, Equatable, Sendable {
    public let eventId: String
    public let batchId: String
    public let kind: SyncedBeanEventKind
    public let deltaMg: Int64
    public let reason: String?
    public let occurredAtEpochMs: Int64?
    public let batch: SyncedBeanBatchPayload?
    public let recordedByDeviceId: String

    public init(
        eventId: String,
        batchId: String,
        kind: SyncedBeanEventKind,
        deltaMg: Int64,
        reason: String? = nil,
        occurredAtEpochMs: Int64? = nil,
        batch: SyncedBeanBatchPayload? = nil,
        recordedByDeviceId: String
    ) {
        self.eventId = eventId
        self.batchId = batchId
        self.kind = kind
        self.deltaMg = deltaMg
        self.reason = reason
        self.occurredAtEpochMs = occurredAtEpochMs
        self.batch = batch
        self.recordedByDeviceId = recordedByDeviceId
    }
}

public struct SyncedBeanMetadataPayload: Codable, Equatable, Sendable {
    public var flavorNotes: String
    public var displayName: String
    public var defaultCurveId: String
    public var defaultDoseMg: Int64?
    public var lastGrind: String
    public var roaster: String
    public var country: String
    public var region: String
    public var farm: String
    public var process: String
    public var variety: String
    public var altitude: String
    public var roastLevel: String
    public var agtron: Int?
    public var restDays: Int?
    public var peakDays: Int?
    public var brewStyle: String
    public var rating: Int?
    public var brewNotes: String
    public var pinned: Bool
    public var updatedAt: [String: Int64]

    public init(from meta: BeanMetadata) {
        self.flavorNotes = meta.flavorNotes
        self.displayName = meta.displayName
        self.defaultCurveId = meta.defaultCurveId
        self.defaultDoseMg = meta.defaultDoseMg
        self.lastGrind = meta.lastGrind
        self.roaster = meta.roaster
        self.country = meta.country
        self.region = meta.region
        self.farm = meta.farm
        self.process = meta.process
        self.variety = meta.variety
        self.altitude = meta.altitude
        self.roastLevel = meta.roastLevel
        self.agtron = meta.agtron
        self.restDays = meta.restDays
        self.peakDays = meta.peakDays
        self.brewStyle = meta.brewStyle
        self.rating = meta.rating
        self.brewNotes = meta.brewNotes
        self.pinned = meta.pinned
        self.updatedAt = meta.updatedAt
    }

    public func toDomain() -> BeanMetadata {
        BeanMetadata(
            flavorNotes: flavorNotes,
            displayName: displayName,
            defaultCurveId: defaultCurveId,
            defaultDoseMg: defaultDoseMg,
            lastGrind: lastGrind,
            roaster: roaster,
            country: country,
            region: region,
            farm: farm,
            process: process,
            variety: variety,
            altitude: altitude,
            roastLevel: roastLevel,
            agtron: agtron,
            restDays: restDays,
            peakDays: peakDays,
            brewStyle: brewStyle,
            rating: rating,
            brewNotes: brewNotes,
            pinned: pinned,
            updatedAt: updatedAt
        )
    }
}

public struct SyncedBatchMetadataPayload: Codable, Equatable, Sendable {
    public var openedOn: String
    public var archived: Bool
    public var openedOnCleared: Bool
    public var lotCode: String
    public var roastedOnOverride: String
    public var roastedOnCleared: Bool
    public var priceCents: Int64?
    public var currency: String
    public var storageStatus: String
    public var remark: String
    public var coverHash: String
    public var updatedAt: [String: Int64]
    public var deleted: Bool
    public var deletedAtMs: Int64?
    public var frozenSinceISO: String?
    public var accumulatedFrozenDays: Int

    public init(from meta: BatchMetadata) {
        self.openedOn = meta.openedOn
        self.archived = meta.archived
        self.openedOnCleared = meta.openedOnCleared
        self.lotCode = meta.lotCode
        self.roastedOnOverride = meta.roastedOnOverride
        self.roastedOnCleared = meta.roastedOnCleared
        self.priceCents = meta.priceCents
        self.currency = meta.currency
        self.storageStatus = meta.storageStatus
        self.remark = meta.remark
        self.coverHash = meta.coverHash
        self.updatedAt = meta.updatedAt
        self.deleted = meta.deleted
        self.deletedAtMs = meta.deleted ? meta.deletedAtMs : nil
        self.frozenSinceISO = meta.frozenSinceISO
        self.accumulatedFrozenDays = max(0, meta.accumulatedFrozenDays)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.openedOn = try c.decodeIfPresent(String.self, forKey: .openedOn) ?? ""
        self.archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        self.openedOnCleared = try c.decodeIfPresent(Bool.self, forKey: .openedOnCleared) ?? false
        self.lotCode = try c.decodeIfPresent(String.self, forKey: .lotCode) ?? ""
        self.roastedOnOverride = try c.decodeIfPresent(String.self, forKey: .roastedOnOverride) ?? ""
        self.roastedOnCleared = try c.decodeIfPresent(Bool.self, forKey: .roastedOnCleared) ?? false
        self.priceCents = try c.decodeIfPresent(Int64.self, forKey: .priceCents)
        self.currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? ""
        self.storageStatus = try c.decodeIfPresent(String.self, forKey: .storageStatus) ?? ""
        self.remark = try c.decodeIfPresent(String.self, forKey: .remark) ?? ""
        self.coverHash = try c.decodeIfPresent(String.self, forKey: .coverHash) ?? ""
        self.updatedAt = try c.decodeIfPresent([String: Int64].self, forKey: .updatedAt) ?? [:]
        let isDeleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        self.deleted = isDeleted
        self.deletedAtMs = isDeleted ? try c.decodeIfPresent(Int64.self, forKey: .deletedAtMs) : nil
        self.frozenSinceISO = try c.decodeIfPresent(String.self, forKey: .frozenSinceISO)
        self.accumulatedFrozenDays = max(0, try c.decodeIfPresent(Int.self, forKey: .accumulatedFrozenDays) ?? 0)
    }

    public func toDomain() -> BatchMetadata {
        BatchMetadata(
            openedOn: openedOn,
            archived: archived,
            openedOnCleared: openedOnCleared,
            lotCode: lotCode,
            roastedOnOverride: roastedOnOverride,
            roastedOnCleared: roastedOnCleared,
            priceCents: priceCents,
            currency: currency,
            storageStatus: storageStatus,
            remark: remark,
            coverHash: coverHash,
            updatedAt: updatedAt,
            deleted: deleted,
            deletedAtMs: deleted ? deletedAtMs : nil,
            frozenSinceISO: frozenSinceISO,
            accumulatedFrozenDays: accumulatedFrozenDays
        )
    }
}

public struct SyncedBeanMetadataRecord: Codable, Equatable, Sendable {
    public let beanId: String
    public let metadata: SyncedBeanMetadataPayload
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(beanId: String, metadata: SyncedBeanMetadataPayload, updatedAtMs: Int64, updatedByDeviceId: String) {
        self.beanId = beanId
        self.metadata = metadata
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedBatchMetadataRecord: Codable, Equatable, Sendable {
    public let batchId: String
    public let metadata: SyncedBatchMetadataPayload
    public let updatedAtMs: Int64
    public let updatedByDeviceId: String

    public init(batchId: String, metadata: SyncedBatchMetadataPayload, updatedAtMs: Int64, updatedByDeviceId: String) {
        self.batchId = batchId
        self.metadata = metadata
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedBeansDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let events: [SyncedBeanEventRecord]
    public let beanMetadata: [SyncedBeanMetadataRecord]
    public let batchMetadata: [SyncedBatchMetadataRecord]
    public let tombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        events: [SyncedBeanEventRecord],
        beanMetadata: [SyncedBeanMetadataRecord] = [],
        batchMetadata: [SyncedBatchMetadataRecord] = [],
        tombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.events = events
        self.beanMetadata = beanMetadata
        self.batchMetadata = batchMetadata
        self.tombstones = tombstones
    }
}

// MARK: - Per-Device AI Analysis Reports (`devices/<deviceId>/ai_reports.json`)

public struct SyncedAiReportRecord: Codable, Equatable, Sendable {
    public let report: AiAnalysisReport
    public let updatedByDeviceId: String

    public var id: String { report.id }
    public var updatedAtMs: Int64 { report.updatedAtMs }

    public init(report: AiAnalysisReport, updatedByDeviceId: String) {
        self.report = report
        self.updatedByDeviceId = updatedByDeviceId
    }
}

public struct SyncedAiReportsDeviceDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deviceId: String
    public let updatedAtMs: Int64
    public let records: [SyncedAiReportRecord]
    public let tombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        records: [SyncedAiReportRecord],
        tombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.records = records
        self.tombstones = tombstones
    }
}

// MARK: - Dependency-Inverted Bridge for HoyiAI Portable Session Sync

public struct CloudDriveAiSyncImportResult: Equatable, Sendable {
    public let sessionsMerged: Int
    public let profilesMerged: Int
    public let localChangesApplied: Bool

    public init(sessionsMerged: Int = 0, profilesMerged: Int = 0, localChangesApplied: Bool = false) {
        self.sessionsMerged = max(0, sessionsMerged)
        self.profilesMerged = max(0, profilesMerged)
        self.localChangesApplied = localChangesApplied
    }
}

/// Bridge protocol implemented by `HoyiAI.PortableAiSessionSync` so `HoyiData` stays decoupled
/// from `HoyiAI` while orchestrating `devices/<deviceId>/ai_sessions.json` end-to-end.
public protocol CloudDriveAiSyncBridge: Sendable {
    func exportLocalPortablePayload(deviceId: String, nowMs: Int64) async throws -> Data?
    func importMergedPortablePayloads(
        _ devicePayloads: [Data],
        localDeviceId: String,
        nowMs: Int64
    ) async throws -> CloudDriveAiSyncImportResult
}

/// Strips `providerProfiles` fields from `ai_sessions.json` payloads when `.nativePrivateUbiquity`
/// delegates AI provider profiles exclusively to `coffee-hub/v1/devices/*/ai_profiles.json`.
public enum CloudDriveAiPayloadFilter {
    public static func strippingProviderProfiles(from data: Data) -> Data? {
        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              var dict = parsed as? [String: Any] else {
            return data
        }
        dict["profiles"] = []
        dict["profileTombstones"] = []
        dict.removeValue(forKey: "activeProfileId")
        dict["activeProfileUpdatedAtMs"] = NSNumber(value: Int64(0))
        dict.removeValue(forKey: "shotReviewProfileId")
        dict["shotReviewProfileUpdatedAtMs"] = NSNumber(value: Int64(0))
        return try? JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }
}

public extension CloudDriveAiSyncBridge {
    func exportLocalPortablePayload(
        deviceId: String,
        nowMs: Int64,
        excludeProviderProfiles: Bool
    ) async throws -> Data? {
        guard let raw = try await exportLocalPortablePayload(deviceId: deviceId, nowMs: nowMs) else {
            return nil
        }
        guard excludeProviderProfiles else { return raw }
        return CloudDriveAiPayloadFilter.strippingProviderProfiles(from: raw)
    }

    func importMergedPortablePayloads(
        _ devicePayloads: [Data],
        localDeviceId: String,
        nowMs: Int64,
        excludeProviderProfiles: Bool
    ) async throws -> CloudDriveAiSyncImportResult {
        let filtered = excludeProviderProfiles
            ? devicePayloads.compactMap(CloudDriveAiPayloadFilter.strippingProviderProfiles(from:))
            : devicePayloads
        return try await importMergedPortablePayloads(
            filtered,
            localDeviceId: localDeviceId,
            nowMs: nowMs
        )
    }
}

// MARK: - Local Sync Baseline State (Device-Private, Outside Backup ZIP)

/// Persisted under `<sandbox.rootDirectory>/sync-state/cloud_sync_local_state_v1.json` so
/// unchanged local records retain their previous `updatedAtMs` and local deletions accurately
/// emit `SyncTombstone` entries without clobbering newer edits from peer devices.
public struct CloudDriveSyncLocalState: Codable, Equatable, Sendable {
    public struct TrackedItem: Codable, Equatable, Sendable {
        public var contentHash: String
        public var updatedAtMs: Int64
        public var updatedByDeviceId: String

        public init(contentHash: String, updatedAtMs: Int64, updatedByDeviceId: String) {
            self.contentHash = contentHash
            self.updatedAtMs = max(0, updatedAtMs)
            self.updatedByDeviceId = updatedByDeviceId
        }
    }

    public var schemaVersion: Int
    public var knownShotIds: Set<String>
    public var shotTombstones: [String: SyncTombstone]

    public var curves: [String: TrackedItem]
    public var curveTombstones: [String: SyncTombstone]

    public var sequences: [String: TrackedItem]
    public var sequenceTombstones: [String: SyncTombstone]

    public var journal: [String: TrackedItem]
    public var journalTombstones: [String: SyncTombstone]

    public var shotReviews: [String: TrackedItem]
    public var shotReviewTombstones: [String: SyncTombstone]

    public var aiReports: [String: TrackedItem]
    public var aiReportTombstones: [String: SyncTombstone]

    public var preferences: [String: TrackedItem]
    public var beanMetadata: [String: TrackedItem]
    public var batchMetadata: [String: TrackedItem]

    /// Preserves raw bean ledger events (including any clamped-at-zero remote deductions) so
    /// cross-device replay never drops an event ID even when local stock hit `0g`.
    public var rawBeanEventsById: [String: SyncedBeanEventRecord]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        knownShotIds: Set<String> = [],
        shotTombstones: [String: SyncTombstone] = [:],
        curves: [String: TrackedItem] = [:],
        curveTombstones: [String: SyncTombstone] = [:],
        sequences: [String: TrackedItem] = [:],
        sequenceTombstones: [String: SyncTombstone] = [:],
        journal: [String: TrackedItem] = [:],
        journalTombstones: [String: SyncTombstone] = [:],
        shotReviews: [String: TrackedItem] = [:],
        shotReviewTombstones: [String: SyncTombstone] = [:],
        aiReports: [String: TrackedItem] = [:],
        aiReportTombstones: [String: SyncTombstone] = [:],
        preferences: [String: TrackedItem] = [:],
        beanMetadata: [String: TrackedItem] = [:],
        batchMetadata: [String: TrackedItem] = [:],
        rawBeanEventsById: [String: SyncedBeanEventRecord] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.knownShotIds = knownShotIds
        self.shotTombstones = shotTombstones
        self.curves = curves
        self.curveTombstones = curveTombstones
        self.sequences = sequences
        self.sequenceTombstones = sequenceTombstones
        self.journal = journal
        self.journalTombstones = journalTombstones
        self.shotReviews = shotReviews
        self.shotReviewTombstones = shotReviewTombstones
        self.aiReports = aiReports
        self.aiReportTombstones = aiReportTombstones
        self.preferences = preferences
        self.beanMetadata = beanMetadata
        self.batchMetadata = batchMetadata
        self.rawBeanEventsById = rawBeanEventsById
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? CloudDriveSyncSpec.schemaVersion,
            knownShotIds: try c.decodeIfPresent(Set<String>.self, forKey: .knownShotIds) ?? [],
            shotTombstones: try c.decodeIfPresent([String: SyncTombstone].self, forKey: .shotTombstones) ?? [:],
            curves: try c.decodeIfPresent([String: TrackedItem].self, forKey: .curves) ?? [:],
            curveTombstones: try c.decodeIfPresent([String: SyncTombstone].self, forKey: .curveTombstones) ?? [:],
            sequences: try c.decodeIfPresent([String: TrackedItem].self, forKey: .sequences) ?? [:],
            sequenceTombstones: try c.decodeIfPresent([String: SyncTombstone].self, forKey: .sequenceTombstones) ?? [:],
            journal: try c.decodeIfPresent([String: TrackedItem].self, forKey: .journal) ?? [:],
            journalTombstones: try c.decodeIfPresent([String: SyncTombstone].self, forKey: .journalTombstones) ?? [:],
            shotReviews: try c.decodeIfPresent([String: TrackedItem].self, forKey: .shotReviews) ?? [:],
            shotReviewTombstones: try c.decodeIfPresent([String: SyncTombstone].self, forKey: .shotReviewTombstones) ?? [:],
            aiReports: try c.decodeIfPresent([String: TrackedItem].self, forKey: .aiReports) ?? [:],
            aiReportTombstones: try c.decodeIfPresent([String: SyncTombstone].self, forKey: .aiReportTombstones) ?? [:],
            preferences: try c.decodeIfPresent([String: TrackedItem].self, forKey: .preferences) ?? [:],
            beanMetadata: try c.decodeIfPresent([String: TrackedItem].self, forKey: .beanMetadata) ?? [:],
            batchMetadata: try c.decodeIfPresent([String: TrackedItem].self, forKey: .batchMetadata) ?? [:],
            rawBeanEventsById: try c.decodeIfPresent([String: SyncedBeanEventRecord].self, forKey: .rawBeanEventsById) ?? [:]
        )
    }
}
