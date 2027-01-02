import Foundation
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Synced Lot Preservation & Cache Models

/// Persists CoffeeHub v1 fields for each synced `BeanLot` (`batchId`) that do not have a 1:1
/// slot in Android-compatible `BeanMetadataStore` (such as `blendComponents`, `photoAssetSha256s`,
/// `sourceKind`, `greenBeanLotId`, `legacyBeanShelfId`, `createdAtMs`, and per-field LWW clocks),
/// while enabling fast `beanId`/`batchId` lookups for readonly RoastSee & Kaffelogic views.
public struct CoffeeHubSyncedLotMetadata: Codable, Equatable, Sendable {
    public var lotId: String
    public var openHoyiBeanId: String?
    public var legacyBeanShelfId: String?
    public var sourceKind: String
    public var greenBeanLotId: String?
    public var purchaseDateISO: String?
    public var photoAssetSha256s: [String]
    public var blendComponents: [CoffeeHubBlendComponent]
    public var createdAtMs: Int64
    public var deletedAtMs: Int64?
    public var fieldUpdatedAtMs: [String: Int64]
    public var deletedLotSnapshot: CoffeeHubBeanLot?

    public init(
        lotId: String,
        openHoyiBeanId: String? = nil,
        legacyBeanShelfId: String? = nil,
        sourceKind: String = "PURCHASED",
        greenBeanLotId: String? = nil,
        purchaseDateISO: String? = nil,
        photoAssetSha256s: [String] = [],
        blendComponents: [CoffeeHubBlendComponent] = [],
        createdAtMs: Int64 = 0,
        deletedAtMs: Int64? = nil,
        fieldUpdatedAtMs: [String: Int64] = [:],
        deletedLotSnapshot: CoffeeHubBeanLot? = nil
    ) {
        self.lotId = lotId
        self.openHoyiBeanId = openHoyiBeanId
        self.legacyBeanShelfId = legacyBeanShelfId
        self.sourceKind = sourceKind
        self.greenBeanLotId = greenBeanLotId
        self.purchaseDateISO = purchaseDateISO
        self.photoAssetSha256s = photoAssetSha256s
        self.blendComponents = blendComponents
        self.createdAtMs = max(0, createdAtMs)
        self.deletedAtMs = deletedAtMs
        self.fieldUpdatedAtMs = fieldUpdatedAtMs
        self.deletedLotSnapshot = deletedLotSnapshot
    }

    public init(from lot: CoffeeHubBeanLot) {
        self.init(
            lotId: lot.id,
            openHoyiBeanId: lot.openHoyiBeanId,
            legacyBeanShelfId: lot.legacyBeanShelfId,
            sourceKind: lot.sourceKind,
            greenBeanLotId: lot.greenBeanLotId,
            purchaseDateISO: lot.purchaseDateISO,
            photoAssetSha256s: lot.photoAssetSha256s,
            blendComponents: lot.blendComponents,
            createdAtMs: lot.createdAtMs,
            deletedAtMs: lot.deletedAtMs,
            fieldUpdatedAtMs: lot.fieldUpdatedAtMs,
            deletedLotSnapshot: lot.deletedAtMs != nil ? lot : nil
        )
    }
}

public struct CoffeeHubLabRoastCacheSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var updatedAtMs: Int64
    public var lotsByBatchId: [String: CoffeeHubSyncedLotMetadata]
    public var measurementsById: [String: CoffeeHubBeanLabMeasurement]
    public var roastsById: [String: CoffeeHubRoastRecord]
    public var aiProfilesById: [String: CoffeeHubSharedAiProviderProfile]
    public var ledgerEventsById: [String: CoffeeHubInventoryLedgerEvent]
    public var brewOverlaysById: [String: CoffeeHubBrewOverlay]
    public var knownOpenHoyiShotIds: Set<String>
    public var legacyBatchRemap: [String: String]

    public init(
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        updatedAtMs: Int64 = 0,
        lotsByBatchId: [String: CoffeeHubSyncedLotMetadata] = [:],
        measurementsById: [String: CoffeeHubBeanLabMeasurement] = [:],
        roastsById: [String: CoffeeHubRoastRecord] = [:],
        aiProfilesById: [String: CoffeeHubSharedAiProviderProfile] = [:],
        ledgerEventsById: [String: CoffeeHubInventoryLedgerEvent] = [:],
        brewOverlaysById: [String: CoffeeHubBrewOverlay] = [:],
        knownOpenHoyiShotIds: Set<String> = [],
        legacyBatchRemap: [String: String] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAtMs = max(0, updatedAtMs)
        self.lotsByBatchId = lotsByBatchId
        self.measurementsById = measurementsById
        self.roastsById = roastsById
        self.aiProfilesById = aiProfilesById
        self.ledgerEventsById = ledgerEventsById
        self.brewOverlaysById = brewOverlaysById
        self.knownOpenHoyiShotIds = knownOpenHoyiShotIds
        self.legacyBatchRemap = legacyBatchRemap
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? CoffeeHubSyncSpec.schemaVersion,
            updatedAtMs: try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0,
            lotsByBatchId: try c.decodeIfPresent([String: CoffeeHubSyncedLotMetadata].self, forKey: .lotsByBatchId) ?? [:],
            measurementsById: try c.decodeIfPresent([String: CoffeeHubBeanLabMeasurement].self, forKey: .measurementsById) ?? [:],
            roastsById: try c.decodeIfPresent([String: CoffeeHubRoastRecord].self, forKey: .roastsById) ?? [:],
            aiProfilesById: try c.decodeIfPresent([String: CoffeeHubSharedAiProviderProfile].self, forKey: .aiProfilesById) ?? [:],
            ledgerEventsById: try c.decodeIfPresent([String: CoffeeHubInventoryLedgerEvent].self, forKey: .ledgerEventsById) ?? [:],
            brewOverlaysById: try c.decodeIfPresent([String: CoffeeHubBrewOverlay].self, forKey: .brewOverlaysById) ?? [:],
            knownOpenHoyiShotIds: try c.decodeIfPresent(Set<String>.self, forKey: .knownOpenHoyiShotIds) ?? [],
            legacyBatchRemap: try c.decodeIfPresent([String: String].self, forKey: .legacyBatchRemap) ?? [:]
        )
    }
}

public enum CoffeeHubLabRoastCacheError: Error, Equatable, Sendable {
    case symlinkDetected(String)
    case persistenceFailed(String)
    case corruptedStore(String)
}

// MARK: - CoffeeHubLabRoastCacheStore Actor

/// Atomic, backup-excluded local cache under `<sandbox>/coffeehub_cache/lab_roast_cache_v1.json`.
///
/// Stores synced RoastSee Fusion lab measurements, Kaffelogic Nano 7 roast records, non-sensitive
/// `SharedAiProviderProfile` sync metadata, and `coffee-hub/v1/` bridge bookkeeping strictly outside
/// the 23-group Android-compatible backup.
public actor CoffeeHubLabRoastCacheStore {
    public static let fileName = "lab_roast_cache_v1.json"

    public nonisolated let fileURL: URL
    private var state: CoffeeHubLabRoastCacheSnapshot

    public init(sandbox: StorageSandbox) throws {
        try self.init(fileURL: sandbox.coffeeHubCacheDirectory.appendingPathComponent(Self.fileName))
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.state = try Self.loadSnapshot(from: self.fileURL)
    }

    public func snapshot() -> CoffeeHubLabRoastCacheSnapshot {
        state
    }

    public func reloadFromDisk() throws {
        state = try Self.loadSnapshot(from: fileURL)
    }

    public func replaceSnapshot(_ next: CoffeeHubLabRoastCacheSnapshot) throws {
        try Self.rejectSymlink(at: fileURL.deletingLastPathComponent())
        try Self.rejectSymlink(at: fileURL)
        let encoded = try CoffeeHubSyncSpec.canonicalEncodedData(next, pretty: true)
        guard DurableFileStore.writeAtomicDurable(data: encoded, to: fileURL) else {
            throw CoffeeHubLabRoastCacheError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
        state = next
    }

    // MARK: - Readonly Queries for UI & DomainReadOnlyQuery

    public func lotMetadata(forBatchId batchId: String) -> CoffeeHubSyncedLotMetadata? {
        state.lotsByBatchId[batchId]
    }

    public func batchIds(forBeanId beanId: String, additionalBatchIds: [String] = []) -> Set<String> {
        var ids = Set(additionalBatchIds.filter { !$0.isEmpty })
        if !beanId.isEmpty {
            ids.insert(beanId)
            for (batchId, meta) in state.lotsByBatchId where meta.openHoyiBeanId == beanId {
                ids.insert(batchId)
            }
        }
        return ids
    }

    public func measurements(
        forBatchId batchId: String,
        includeDeleted: Bool = false
    ) -> [CoffeeHubBeanLabMeasurement] {
        guard !batchId.isEmpty else { return [] }
        return state.measurementsById.values
            .filter { $0.beanLotId == batchId && (includeDeleted || $0.deletedAtMs == nil) }
            .sorted(by: Self.measurementNewestFirst)
    }

    public func measurements(
        forBeanId beanId: String,
        batchIds explicitBatchIds: [String] = [],
        includeDeleted: Bool = false
    ) -> [CoffeeHubBeanLabMeasurement] {
        let targetLots = batchIds(forBeanId: beanId, additionalBatchIds: explicitBatchIds)
        guard !targetLots.isEmpty else { return [] }
        return state.measurementsById.values
            .filter { targetLots.contains($0.beanLotId) && (includeDeleted || $0.deletedAtMs == nil) }
            .sorted(by: Self.measurementNewestFirst)
    }

    public func latestMeasurement(forBatchId batchId: String) -> CoffeeHubBeanLabMeasurement? {
        measurements(forBatchId: batchId, includeDeleted: false).first
    }

    public func latestMeasurement(
        forBeanId beanId: String,
        batchIds explicitBatchIds: [String] = []
    ) -> CoffeeHubBeanLabMeasurement? {
        measurements(forBeanId: beanId, batchIds: explicitBatchIds, includeDeleted: false).first
    }

    public func openHoyiCompatAgtron(forBatchId batchId: String) -> Int? {
        latestMeasurement(forBatchId: batchId)?.openHoyiCompatAgtron
    }

    public func openHoyiCompatAgtron(
        forBeanId beanId: String,
        batchIds explicitBatchIds: [String] = []
    ) -> Int? {
        latestMeasurement(forBeanId: beanId, batchIds: explicitBatchIds)?.openHoyiCompatAgtron
    }

    public func roasts(
        forBatchId batchId: String,
        includeDeleted: Bool = false
    ) -> [CoffeeHubRoastRecord] {
        guard !batchId.isEmpty else { return [] }
        return state.roastsById.values
            .filter { $0.beanLotId == batchId && (includeDeleted || $0.deletedAtMs == nil) }
            .sorted(by: Self.roastNewestFirst)
    }

    public func roasts(
        forBeanId beanId: String,
        batchIds explicitBatchIds: [String] = [],
        includeDeleted: Bool = false
    ) -> [CoffeeHubRoastRecord] {
        let targetLots = batchIds(forBeanId: beanId, additionalBatchIds: explicitBatchIds)
        guard !targetLots.isEmpty else { return [] }
        return state.roastsById.values
            .filter { targetLots.contains($0.beanLotId) && (includeDeleted || $0.deletedAtMs == nil) }
            .sorted(by: Self.roastNewestFirst)
    }

    public func latestRoast(forBatchId batchId: String) -> CoffeeHubRoastRecord? {
        roasts(forBatchId: batchId, includeDeleted: false).first
    }

    public func latestRoast(
        forBeanId beanId: String,
        batchIds explicitBatchIds: [String] = []
    ) -> CoffeeHubRoastRecord? {
        roasts(forBeanId: beanId, batchIds: explicitBatchIds, includeDeleted: false).first
    }

    public func allAiProfiles(includeDeleted: Bool = false) -> [CoffeeHubSharedAiProviderProfile] {
        state.aiProfilesById.values
            .filter { includeDeleted || $0.deletedAtMs == nil }
            .sorted { $0.id < $1.id }
    }

    public func aiProfile(id: String) -> CoffeeHubSharedAiProviderProfile? {
        state.aiProfilesById[id]
    }

    public func deletedBrewTombstones(deviceId: String = "coffee-hub") -> [SyncTombstone] {
        state.brewOverlaysById.values
            .compactMap { overlay -> SyncTombstone? in
                guard let deletedAtMs = overlay.brewDeletedAtMs else { return nil }
                return SyncTombstone(
                    id: overlay.brewId,
                    deletedAtMs: deletedAtMs,
                    deletedByDeviceId: deviceId
                )
            }
            .sorted { $0.id < $1.id }
    }

    // MARK: - Internal Helpers

    private static func measurementNewestFirst(
        _ lhs: CoffeeHubBeanLabMeasurement,
        _ rhs: CoffeeHubBeanLabMeasurement
    ) -> Bool {
        if lhs.measuredAtMs != rhs.measuredAtMs { return lhs.measuredAtMs > rhs.measuredAtMs }
        if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
        return lhs.id < rhs.id
    }

    private static func roastNewestFirst(
        _ lhs: CoffeeHubRoastRecord,
        _ rhs: CoffeeHubRoastRecord
    ) -> Bool {
        if lhs.roastedAtMs != rhs.roastedAtMs { return lhs.roastedAtMs > rhs.roastedAtMs }
        if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
        return lhs.id < rhs.id
    }

    private static func loadSnapshot(from url: URL) throws -> CoffeeHubLabRoastCacheSnapshot {
        try rejectSymlink(at: url)
        guard let data = try DurableFileStore.readData(at: url) else {
            return CoffeeHubLabRoastCacheSnapshot()
        }
        do {
            return try JSONDecoder().decode(CoffeeHubLabRoastCacheSnapshot.self, from: data)
        } catch {
            throw CoffeeHubLabRoastCacheError.corruptedStore("failed to decode \(url.lastPathComponent)")
        }
    }

    private static func rejectSymlink(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw CoffeeHubLabRoastCacheError.symlinkDetected(url.lastPathComponent)
        }
    }
}
