import CoreFoundation
import Foundation
import HoyiSession

// MARK: - Bean Metadata Domain Models

public enum BeanPhase: String, Equatable, Sendable {
    case unknown = "UNKNOWN"
    case resting = "RESTING"
    case peak = "PEAK"
    case decline = "DECLINE"
    case frozen = "FROZEN"
    case chilled = "CHILLED"
    case transit = "TRANSIT"
    case done = "DONE"
}

public struct BeanPhaseInfo: Equatable, Sendable {
    public let phase: BeanPhase
    public let daysSinceRoast: Int?
    public let daysRemainingInPhase: Int?
    public let daysPastPeak: Int?
    public let restDays: Int?
    public let peakDays: Int?
    public let frozenSinceISO: String?
    public let accumulatedFrozenDays: Int
    public let isFreezePaused: Bool

    public init(
        phase: BeanPhase,
        daysSinceRoast: Int? = nil,
        daysRemainingInPhase: Int? = nil,
        daysPastPeak: Int? = nil,
        restDays: Int? = nil,
        peakDays: Int? = nil,
        frozenSinceISO: String? = nil,
        accumulatedFrozenDays: Int = 0,
        isFreezePaused: Bool = false
    ) {
        self.phase = phase
        self.daysSinceRoast = daysSinceRoast
        self.daysRemainingInPhase = daysRemainingInPhase
        self.daysPastPeak = daysPastPeak
        self.restDays = restDays
        self.peakDays = peakDays
        self.frozenSinceISO = frozenSinceISO.flatMap { $0.isEmpty ? nil : $0 }
        self.accumulatedFrozenDays = max(0, accumulatedFrozenDays)
        self.isFreezePaused = isFreezePaused
    }
}

public struct BeanCostInfo: Equatable, Sendable {
    public let priceCents: Int64
    public let currency: String
    public let pricePerGramCents: Double
    public let costPerCupCents: Double?
    public let doseMg: Int64?

    public var pricePerGramYuan: Double { pricePerGramCents / 100.0 }
    public var costPerCupYuan: Double? { costPerCupCents.map { $0 / 100.0 } }

    public init(
        priceCents: Int64,
        currency: String,
        pricePerGramCents: Double,
        costPerCupCents: Double?,
        doseMg: Int64?
    ) {
        self.priceCents = priceCents
        self.currency = currency
        self.pricePerGramCents = pricePerGramCents
        self.costPerCupCents = costPerCupCents
        self.doseMg = doseMg
    }
}

public struct BeanMetadata: Equatable, Sendable {
    public var flavorNotes: String
    public var displayName: String
    public var defaultCurveId: String
    public var defaultDoseMg: Int64?
    public var lastGrind: String
    // v3 extended specialty coffee archive fields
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

    public init(
        flavorNotes: String = "",
        displayName: String = "",
        defaultCurveId: String = "",
        defaultDoseMg: Int64? = nil,
        lastGrind: String = "",
        roaster: String = "",
        country: String = "",
        region: String = "",
        farm: String = "",
        process: String = "",
        variety: String = "",
        altitude: String = "",
        roastLevel: String = "",
        agtron: Int? = nil,
        restDays: Int? = nil,
        peakDays: Int? = nil,
        brewStyle: String = "",
        rating: Int? = nil,
        brewNotes: String = "",
        pinned: Bool = false,
        updatedAt: [String: Int64] = [:]
    ) {
        self.flavorNotes = flavorNotes
        self.displayName = displayName
        self.defaultCurveId = defaultCurveId
        self.defaultDoseMg = defaultDoseMg
        self.lastGrind = lastGrind
        self.roaster = roaster
        self.country = country
        self.region = region
        self.farm = farm
        self.process = process
        self.variety = variety
        self.altitude = altitude
        self.roastLevel = roastLevel
        self.agtron = agtron
        self.restDays = restDays
        self.peakDays = peakDays
        self.brewStyle = brewStyle
        self.rating = rating
        self.brewNotes = brewNotes
        self.pinned = pinned
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool {
        flavorNotes.isEmpty && displayName.isEmpty && defaultCurveId.isEmpty
            && defaultDoseMg == nil && lastGrind.isEmpty && isV2Only
    }

    public var isV1Only: Bool {
        displayName.isEmpty && defaultCurveId.isEmpty && defaultDoseMg == nil
            && lastGrind.isEmpty && isV2Only
    }

    public var isV2Only: Bool {
        roaster.isEmpty && country.isEmpty && region.isEmpty && farm.isEmpty
            && process.isEmpty && variety.isEmpty && altitude.isEmpty && roastLevel.isEmpty
            && agtron == nil && restDays == nil && peakDays == nil
            && brewStyle.isEmpty && rating == nil && brewNotes.isEmpty
            && !pinned && updatedAt.isEmpty
    }

    public var hasSpecialtyArchive: Bool {
        !roaster.isEmpty || !country.isEmpty || !region.isEmpty || !farm.isEmpty
            || !process.isEmpty || !variety.isEmpty || !altitude.isEmpty || !roastLevel.isEmpty
            || agtron != nil || !brewStyle.isEmpty || rating != nil || !brewNotes.isEmpty
    }
}

public struct BatchMetadata: Equatable, Sendable {
    public var openedOn: String
    public var archived: Bool
    public var openedOnCleared: Bool
    // v3 batch-level fields
    public var lotCode: String
    public var roastedOnOverride: String
    public var roastedOnCleared: Bool
    public var priceCents: Int64?
    public var currency: String
    public var storageStatus: String
    public var remark: String
    public var coverHash: String
    public var updatedAt: [String: Int64]
    // v4 soft-delete fields (never mutates immutable BeanInventory ledger)
    public var deleted: Bool
    public var deletedAtMs: Int64?
    // v4 freeze-paused aging fields (shared atomic LWW clock key: "freezeState")
    public var frozenSinceISO: String?
    public var accumulatedFrozenDays: Int

    public init(
        openedOn: String = "",
        archived: Bool = false,
        openedOnCleared: Bool = false,
        lotCode: String = "",
        roastedOnOverride: String = "",
        roastedOnCleared: Bool = false,
        priceCents: Int64? = nil,
        currency: String = "",
        storageStatus: String = "",
        remark: String = "",
        coverHash: String = "",
        updatedAt: [String: Int64] = [:],
        deleted: Bool = false,
        deletedAtMs: Int64? = nil,
        frozenSinceISO: String? = nil,
        accumulatedFrozenDays: Int = 0
    ) {
        self.openedOn = openedOn
        self.archived = archived
        self.openedOnCleared = openedOnCleared
        self.lotCode = lotCode
        self.roastedOnOverride = roastedOnOverride
        self.roastedOnCleared = roastedOnCleared
        self.priceCents = priceCents
        self.currency = currency
        self.storageStatus = storageStatus
        self.remark = remark
        self.coverHash = coverHash
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.deletedAtMs = deleted ? deletedAtMs : nil
        self.frozenSinceISO = frozenSinceISO.flatMap { $0.isEmpty ? nil : $0 }
        self.accumulatedFrozenDays = max(0, accumulatedFrozenDays)
    }

    public var isEmpty: Bool {
        openedOn.isEmpty && !archived && !openedOnCleared && isV2Only && isV3Only
    }

    public var isV2Only: Bool {
        lotCode.isEmpty && roastedOnOverride.isEmpty && !roastedOnCleared
            && priceCents == nil && currency.isEmpty && storageStatus.isEmpty
            && remark.isEmpty && coverHash.isEmpty && updatedAt.isEmpty && isV3Only
    }

    public var isV3Only: Bool {
        !deleted && deletedAtMs == nil && frozenSinceISO == nil && accumulatedFrozenDays == 0
    }
}

public enum BeanMetadataError: Error, Equatable, Sendable {
    case corruptedStore(String)
    case invalidArgument(String)
    case persistenceFailed(String)
}

// MARK: - BeanMetadataStore Actor

/// Byte-compatible Swift port of Android `BeanMetadataStore` (`files/bean_metadata_v1.json`).
///
/// - Dynamically selects minimal schema (`1`, `2`, or `3`) on write.
/// - Validates UTF-16 canonical SHA-256 checksum (beans only for v1; `{beans, batches}` for v2/v3).
/// - Strict whitelist rejecting unknown keys, float integers, wrong types, and trailing garbage.
/// - Corruption throws `BeanMetadataError.corruptedStore` without modifying the original disk file.
public actor BeanMetadataStore {
    public static let fileName = "bean_metadata_v1.json"

    public static let schemaVersionV1 = 1
    public static let schemaVersionV2 = 2
    public static let schemaVersionV3 = 3
    public static let schemaVersion = 4

    public static let maxBeanIdChars = 256
    public static let maxFlavorChars = 300
    public static let maxDisplayNameChars = 120
    public static let maxCurveIdChars = 256
    public static let maxGrindChars = 80
    public static let maxDoseMg: Int64 = 1_000_000

    public static let maxRoasterChars = 80
    public static let maxCountryChars = 100
    public static let maxRegionChars = 120
    public static let maxFarmChars = 120
    public static let maxProcessChars = 100
    public static let maxVarietyChars = 120
    public static let maxAltitudeChars = 40
    public static let maxRoastLevelChars = 24
    public static let maxAgtron = 150
    public static let maxRestDays = 180
    public static let maxPeakDays = 365
    public static let maxBrewNotesChars = 2_000
    public static let maxLotCodeChars = 80
    public static let maxPriceCents: Int64 = 100_000_000
    public static let maxCurrencyChars = 8
    public static let maxRemarkChars = 500
    public static let maxCoverHashChars = 64
    public static let maxAccumulatedFrozenDays = 36_500
    public static let freezeStateClockKey = "freezeState"

    public static let defaultCurrency = "CNY"
    public static let statusStock = "STOCK"
    public static let statusChilled = "CHILLED"
    public static let statusFrozen = "FROZEN"
    public static let statusTransit = "TRANSIT"
    public static let statusDone = "DONE"

    public static let styleHand = "HAND"
    public static let styleEsp = "ESP"
    public static let styleOmni = "OMNI"

    private static let validStorageStatuses: Set<String> = [
        "", statusStock, statusChilled, statusFrozen, statusTransit, statusDone,
    ]
    private static let validBrewStyles: Set<String> = ["", styleHand, styleEsp, styleOmni]
    private static let allowedBeanKeysV2: Set<String> = [
        "flavorNotes", "displayName", "defaultCurveId", "defaultDoseMg", "lastGrind",
    ]
    private static let allowedBeanKeysV3: Set<String> = allowedBeanKeysV2.union([
        "roaster", "country", "region", "farm", "process", "variety", "altitude",
        "roastLevel", "agtron", "restDays", "peakDays", "brewStyle", "rating",
        "brewNotes", "pinned", "updatedAt",
    ])
    private static let allowedBatchKeysV2: Set<String> = ["openedOn", "openedOnCleared", "archived"]
    private static let allowedBatchKeysV3: Set<String> = allowedBatchKeysV2.union([
        "lotCode", "roastedOnOverride", "roastedOnCleared", "priceCents", "currency",
        "storageStatus", "remark", "coverHash", "updatedAt",
    ])
    private static let allowedBatchKeysV4: Set<String> = allowedBatchKeysV3.union([
        "deleted", "deletedAtMs", "frozenSinceISO", "accumulatedFrozenDays",
    ])
    private static let whitespaceCollapseRegex = try! NSRegularExpression(pattern: #"\s+"#)

    typealias Writer = @Sendable (Data, URL) -> Bool

    private struct Snapshot: Sendable {
        var beans: [String: BeanMetadata] = [:]
        var batches: [String: BatchMetadata] = [:]
    }

    public let fileURL: URL
    public private(set) var revision: Int64 = 0

    private let clock: @Sendable () -> Int64
    private let writer: Writer
    private var entries: [String: BeanMetadata]
    private var batchEntries: [String: BatchMetadata]

    public init(
        sandbox: StorageSandbox,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) throws {
        try self.init(
            fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName),
            clock: clock
        )
    }

    public init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) throws {
        try self.init(
            fileURL: fileURL,
            clock: clock,
            writer: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) }
        )
    }

    init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        writer: @escaping Writer
    ) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.clock = clock
        self.writer = writer

        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            let loaded = try Self.decode(rawData)
            self.entries = loaded.beans
            self.batchEntries = loaded.batches
        } else {
            self.entries = [:]
            self.batchEntries = [:]
        }
    }

    // MARK: - Queries

    public func flavorOf(_ beanId: String?) -> String? {
        nonBlank(beanId).flatMap { nonBlank(entries[$0]?.flavorNotes) }
    }

    public func displayNameOf(_ beanId: String?) -> String? {
        nonBlank(beanId).flatMap { nonBlank(entries[$0]?.displayName) }
    }

    public func defaultCurveIdOf(_ beanId: String?) -> String? {
        nonBlank(beanId).flatMap { nonBlank(entries[$0]?.defaultCurveId) }
    }

    public func defaultDoseMgOf(_ beanId: String?) -> Int64? {
        nonBlank(beanId).flatMap { entries[$0]?.defaultDoseMg }.flatMap { $0 > 0 ? $0 : nil }
    }

    public func lastGrindOf(_ beanId: String?) -> String? {
        nonBlank(beanId).flatMap { nonBlank(entries[$0]?.lastGrind) }
    }

    public func metadataOf(_ beanId: String?) -> BeanMetadata {
        nonBlank(beanId).flatMap { entries[$0] } ?? BeanMetadata()
    }

    public func batchMetadataOf(_ batchId: String?) -> BatchMetadata {
        nonBlank(batchId).flatMap { batchEntries[$0] } ?? BatchMetadata()
    }

    public func openedOnOf(_ batchId: String?) -> Int64? {
        nonBlank(batchId)
            .flatMap { nonBlank(batchEntries[$0]?.openedOn) }
            .flatMap { BeanCalendarDay.parseISO($0) }
    }

    public func isOpenedOnCleared(_ batchId: String?) -> Bool {
        nonBlank(batchId).flatMap { batchEntries[$0]?.openedOnCleared } == true
    }

    public func roastedOnOverrideOf(_ batchId: String?) -> Int64? {
        nonBlank(batchId)
            .flatMap { nonBlank(batchEntries[$0]?.roastedOnOverride) }
            .flatMap { BeanCalendarDay.parseISO($0) }
    }

    public func isRoastedOnCleared(_ batchId: String?) -> Bool {
        nonBlank(batchId).flatMap { batchEntries[$0]?.roastedOnCleared } == true
    }

    public func isArchived(_ batchId: String?) -> Bool {
        nonBlank(batchId).flatMap { batchEntries[$0]?.archived } == true
    }

    public func isDeleted(_ batchId: String?) -> Bool {
        nonBlank(batchId).flatMap { batchEntries[$0]?.deleted } == true
    }

    public func effectiveRoastedOn(batch: BeanBatch) -> Int64? {
        Self.effectiveRoastedOn(batch: batch, batchMeta: batchEntries[batch.id])
    }

    public func effectiveOpenedOn(batch: BeanBatch) -> Int64? {
        Self.effectiveOpenedOn(batch: batch, batchMeta: batchEntries[batch.id])
    }

    public func effectiveStorageStatus(_ batchId: String?) -> String {
        Self.effectiveStorageStatus(nonBlank(batchId).flatMap { batchEntries[$0] })
    }

    /// Computes bean resting/peak/decline phase matching Android `BeanMetadataStore.beanPhase`.
    /// `days < restDays` => `RESTING`; `restDays...peakDays` => `PEAK`; `> peakDays` => `DECLINE`
    /// (`peakDays` is measured from roast date, NOT `restDays + peakDays`).
    public func beanPhase(
        batch: BeanBatch,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay()
    ) -> BeanPhaseInfo {
        Self.beanPhase(
            batch: batch,
            beanMeta: metadataOf(batch.bean.id),
            batchMeta: batchEntries[batch.id],
            todayEpochDay: todayEpochDay
        )
    }

    public func beanCost(batch: BeanBatch, doseMg: Int64? = nil) -> BeanCostInfo? {
        Self.beanCost(
            batch: batch,
            beanMeta: metadataOf(batch.bean.id),
            batchMeta: batchMetadataOf(batch.id),
            doseMg: doseMg
        )
    }

    public func all() -> [String: BeanMetadata] { entries }

    public func allBatches() -> [String: BatchMetadata] { batchEntries }

    // MARK: - v1 / v2 Setters (preserve minimal schema downgrade when updatedAtMs is omitted)

    public func setFlavor(beanId: String, rawFlavor: String) throws {
        try setFlavor(beanId: beanId, rawFlavor: rawFlavor, updatedAtMs: nil)
    }

    public func setFlavor(beanId: String, rawFlavor: String, updatedAtMs: Int64?) throws {
        let cleaned = try Self.normalizeFlavor(rawFlavor)
        try updateBean(beanId) { cur in
            var next = cur
            next.flavorNotes = cleaned
            next.updatedAt = try Self.touch(cur.updatedAt, key: "flavorNotes", ts: updatedAtMs)
            return next
        }
    }

    public func setDisplayName(beanId: String, rawName: String) throws {
        try setDisplayName(beanId: beanId, rawName: rawName, updatedAtMs: nil)
    }

    public func setDisplayName(beanId: String, rawName: String, updatedAtMs: Int64?) throws {
        let cleaned = try Self.normalizeDisplayName(rawName)
        try updateBean(beanId) { cur in
            var next = cur
            next.displayName = cleaned
            // LWW key is "name" (not "displayName") matching upstream BeanShelf schema.
            next.updatedAt = try Self.touch(cur.updatedAt, key: "name", ts: updatedAtMs)
            return next
        }
    }

    public func setDefaultCurveId(beanId: String, rawCurveId: String?) throws {
        let cleaned = try Self.cleanSingleLine(rawCurveId ?? "", maxChars: Self.maxCurveIdChars, label: "Curve ID")
        try updateBean(beanId) { cur in
            var next = cur
            next.defaultCurveId = cleaned
            return next
        }
    }

    public func setDefaultDoseMg(beanId: String, doseMg: Int64?) throws {
        try setDefaultDoseMg(beanId: beanId, doseMg: doseMg, updatedAtMs: nil)
    }

    public func setDefaultDoseMg(beanId: String, doseMg: Int64?, updatedAtMs: Int64?) throws {
        if let doseMg, !(1...Self.maxDoseMg).contains(doseMg) {
            throw BeanMetadataError.invalidArgument("Invalid default dose")
        }
        try updateBean(beanId) { cur in
            var next = cur
            next.defaultDoseMg = doseMg
            next.updatedAt = try Self.touch(cur.updatedAt, key: "defaultDoseMg", ts: updatedAtMs)
            return next
        }
    }

    public func setLastGrind(beanId: String, rawGrind: String) throws {
        let cleaned = try Self.cleanSingleLine(rawGrind, maxChars: Self.maxGrindChars, label: "Grind setting")
        try updateBean(beanId) { cur in
            var next = cur
            next.lastGrind = cleaned
            return next
        }
    }

    public func setOpenedOn(batchId: String, epochDay: Int64?) throws {
        if let epochDay, !BeanCalendarDay.isValidEpochDay(epochDay) {
            throw BeanMetadataError.invalidArgument("Date epochDay out of range: \(epochDay)")
        }
        try updateBatch(batchId) { cur in
            var next = cur
            if let epochDay {
                next.openedOn = BeanCalendarDay.formatISO(epochDay: epochDay)
                next.openedOnCleared = false
            } else {
                next.openedOn = ""
                next.openedOnCleared = true
            }
            return next
        }
    }

    public func setArchived(batchId: String, archived: Bool) throws {
        try setArchived(batchId: batchId, archived: archived, updatedAtMs: nil)
    }

    public func setArchived(batchId: String, archived: Bool, updatedAtMs: Int64?) throws {
        try updateBatch(batchId) { cur in
            var next = cur
            let nextStatus: String
            if !cur.storageStatus.isEmpty || updatedAtMs != nil {
                nextStatus = archived ? Self.statusDone : Self.statusStock
            } else {
                nextStatus = cur.storageStatus
            }
            next.archived = archived
            next.storageStatus = nextStatus
            next.updatedAt = try Self.touch(cur.updatedAt, key: "storageStatus", ts: updatedAtMs)
            return next
        }
    }

    // MARK: - v3 Setters & Profile Editors

    public func setRoastedOnOverride(batchId: String, epochDay: Int64?) throws {
        try setRoastedOnOverride(batchId: batchId, epochDay: epochDay, updatedAtMs: clock())
    }

    public func setRoastedOnOverride(batchId: String, epochDay: Int64?, updatedAtMs: Int64?) throws {
        if let epochDay, !BeanCalendarDay.isValidEpochDay(epochDay) {
            throw BeanMetadataError.invalidArgument("Date epochDay out of range: \(epochDay)")
        }
        try updateBatch(batchId) { cur in
            var next = cur
            // LWW key is "roastDateIso" (not "roastedOnOverride") matching upstream BeanShelf schema.
            next.updatedAt = try Self.touch(cur.updatedAt, key: "roastDateIso", ts: updatedAtMs)
            if let epochDay {
                next.roastedOnOverride = BeanCalendarDay.formatISO(epochDay: epochDay)
                next.roastedOnCleared = false
            } else {
                next.roastedOnOverride = ""
                next.roastedOnCleared = true
            }
            return next
        }
    }

    public func setStorageStatus(batchId: String, rawStatus: String) throws {
        try setStorageStatus(batchId: batchId, rawStatus: rawStatus, updatedAtMs: clock())
    }

    public func setStorageStatus(batchId: String, rawStatus: String, updatedAtMs: Int64?) throws {
        let onEpochDay = BeanCalendarDay.todayEpochDay(nowMs: updatedAtMs ?? clock())
        try setFreezeState(
            batchId: batchId,
            storageStatus: rawStatus,
            onEpochDay: onEpochDay,
            updatedAtMs: updatedAtMs
        )
    }

    /// Atomically transitions a batch's storage status and freeze-paused aging state
    /// (`storageStatus`, `frozenSinceISO`, `accumulatedFrozenDays`) sharing the `"freezeState"` LWW clock.
    public func setFreezeState(
        batchId: String,
        storageStatus rawStatus: String,
        onEpochDay: Int64 = BeanCalendarDay.todayEpochDay()
    ) throws {
        try setFreezeState(
            batchId: batchId,
            storageStatus: rawStatus,
            onEpochDay: onEpochDay,
            updatedAtMs: clock()
        )
    }

    public func setFreezeState(
        batchId: String,
        storageStatus rawStatus: String,
        onEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        updatedAtMs: Int64?
    ) throws {
        guard BeanCalendarDay.isValidEpochDay(onEpochDay) else {
            throw BeanMetadataError.invalidArgument("Date epochDay out of range: \(onEpochDay)")
        }
        try updateBatch(batchId) { cur in
            try Self.transitionFreezeState(
                current: cur,
                toStatus: rawStatus,
                onEpochDay: onEpochDay,
                updatedAtMs: updatedAtMs
            )
        }
    }

    /// Atomically enters `FROZEN` storage status, recording `frozenSinceISO` on `onEpochDay`
    /// and stamping the shared `"freezeState"` field clock.
    public func freezeBatch(
        batchId: String,
        onEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        updatedAtMs: Int64? = nil
    ) throws {
        try setFreezeState(
            batchId: batchId,
            storageStatus: Self.statusFrozen,
            onEpochDay: onEpochDay,
            updatedAtMs: updatedAtMs ?? clock()
        )
    }

    /// Atomically exits `FROZEN` into `targetStatus` (default `STOCK`), accumulating completed
    /// frozen days into `accumulatedFrozenDays`, clearing `frozenSinceISO`, and stamping `"freezeState"`.
    public func unfreezeBatch(
        batchId: String,
        targetStatus: String = statusStock,
        onEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        updatedAtMs: Int64? = nil
    ) throws {
        let normalizedTarget = try Self.normalizeStorageStatus(targetStatus)
        guard normalizedTarget != Self.statusFrozen else {
            throw BeanMetadataError.invalidArgument("Target unfreeze status cannot be FROZEN")
        }
        let resolvedTarget = normalizedTarget.isEmpty ? Self.statusStock : normalizedTarget
        try setFreezeState(
            batchId: batchId,
            storageStatus: resolvedTarget,
            onEpochDay: onEpochDay,
            updatedAtMs: updatedAtMs ?? clock()
        )
    }

    /// Atomically applies a complete freeze-state tuple (e.g. from CoffeeHub v1 merge) under `"freezeState"`.
    public func applyFreezeState(
        batchId: String,
        storageStatus rawStatus: String,
        frozenSinceISO: String?,
        accumulatedFrozenDays: Int,
        freezeStateUpdatedAtMs: Int64?
    ) throws {
        let normalized = try Self.normalizeStorageStatus(rawStatus)
        guard (0...Self.maxAccumulatedFrozenDays).contains(accumulatedFrozenDays) else {
            throw BeanMetadataError.invalidArgument("Invalid accumulatedFrozenDays")
        }
        let normalizedSince: String?
        if let rawSince = frozenSinceISO, !rawSince.isEmpty {
            guard let day = BeanCalendarDay.parseISO(rawSince) else {
                throw BeanMetadataError.invalidArgument("Invalid frozenSinceISO date")
            }
            normalizedSince = BeanCalendarDay.formatISO(epochDay: day)
        } else {
            normalizedSince = nil
        }
        try updateBatch(batchId) { cur in
            var next = cur
            next.storageStatus = normalized
            next.archived = (normalized == Self.statusDone || normalized == Self.statusFrozen) || cur.deleted
            next.frozenSinceISO = (normalized == Self.statusFrozen) ? normalizedSince : nil
            next.accumulatedFrozenDays = accumulatedFrozenDays
            var ts = try Self.touch(cur.updatedAt, key: Self.freezeStateClockKey, ts: freezeStateUpdatedAtMs)
            ts = try Self.touch(ts, key: "storageStatus", ts: freezeStateUpdatedAtMs)
            next.updatedAt = ts
            return next
        }
    }

    // MARK: - v4 Soft-Delete & Lifecycle Helpers

    /// Marks a batch soft-deleted (or restores it) while preserving the immutable `BeanInventoryStore` ledger.
    public func setDeleted(batchId: String, deleted: Bool) throws {
        let now = clock()
        try setDeleted(
            batchId: batchId,
            deleted: deleted,
            deletedAtMs: deleted ? now : nil,
            updatedAtMs: now
        )
    }

    public func setDeleted(
        batchId: String,
        deleted: Bool,
        deletedAtMs: Int64?,
        updatedAtMs: Int64?
    ) throws {
        if let deletedAtMs, deletedAtMs < 0 {
            throw BeanMetadataError.invalidArgument("deletedAtMs must be non-negative")
        }
        try updateBatch(batchId) { cur in
            var next = cur
            if deleted {
                next.deleted = true
                next.deletedAtMs = deletedAtMs ?? clock()
                next.archived = true
                next.storageStatus = Self.statusDone
            } else {
                next.deleted = false
                next.deletedAtMs = nil
                next.archived = false
                next.storageStatus = Self.statusStock
            }
            next.updatedAt = try Self.touch(cur.updatedAt, key: "storageStatus", ts: updatedAtMs)
            return next
        }
    }

    /// Atomically marks a batch finished (`DONE`) and archived without soft-deleting it.
    public func markDoneAndArchive(batchId: String) throws {
        try markDoneAndArchive(batchId: batchId, updatedAtMs: clock())
    }

    public func markDoneAndArchive(batchId: String, updatedAtMs: Int64?) throws {
        let onEpochDay = BeanCalendarDay.todayEpochDay(nowMs: updatedAtMs ?? clock())
        try updateBatch(batchId) { cur in
            var next = try Self.transitionFreezeState(
                current: cur,
                toStatus: Self.statusDone,
                onEpochDay: onEpochDay,
                updatedAtMs: updatedAtMs
            )
            next.deleted = false
            next.deletedAtMs = nil
            next.archived = true
            return next
        }
    }

    /// Restores an archived, done, frozen, or soft-deleted batch back to active `STOCK`.
    public func restore(batchId: String) throws {
        try restore(batchId: batchId, updatedAtMs: clock())
    }

    public func restore(batchId: String, updatedAtMs: Int64?) throws {
        let onEpochDay = BeanCalendarDay.todayEpochDay(nowMs: updatedAtMs ?? clock())
        try updateBatch(batchId) { cur in
            var next = try Self.transitionFreezeState(
                current: cur,
                toStatus: Self.statusStock,
                onEpochDay: onEpochDay,
                updatedAtMs: updatedAtMs
            )
            next.deleted = false
            next.deletedAtMs = nil
            next.archived = false
            return next
        }
    }

    public func setPrice(batchId: String, priceCents: Int64?, currency: String = defaultCurrency) throws {
        try setPrice(batchId: batchId, priceCents: priceCents, currency: currency, updatedAtMs: clock())
    }

    public func setPrice(
        batchId: String,
        priceCents: Int64?,
        currency: String = defaultCurrency,
        updatedAtMs: Int64?
    ) throws {
        if let priceCents, !(0...Self.maxPriceCents).contains(priceCents) {
            throw BeanMetadataError.invalidArgument("Invalid price")
        }
        let normalizedPrice = priceCents.flatMap { $0 > 0 ? $0 : nil }
        let cleanCur: String
        if normalizedPrice == nil {
            cleanCur = ""
        } else {
            let fallback = currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.defaultCurrency
                : currency
            cleanCur = try Self.cleanSingleLine(fallback, maxChars: Self.maxCurrencyChars, label: "Currency")
        }
        try updateBatch(batchId) { cur in
            var next = cur
            var ts = try Self.touch(cur.updatedAt, key: "priceCents", ts: updatedAtMs)
            ts = try Self.touch(ts, key: "currency", ts: updatedAtMs)
            next.priceCents = normalizedPrice
            next.currency = cleanCur
            next.updatedAt = ts
            return next
        }
    }

    public func setLotCode(batchId: String, rawLotCode: String) throws {
        try setLotCode(batchId: batchId, rawLotCode: rawLotCode, updatedAtMs: clock())
    }

    public func setLotCode(batchId: String, rawLotCode: String, updatedAtMs: Int64?) throws {
        let cleaned = try Self.cleanSingleLine(rawLotCode, maxChars: Self.maxLotCodeChars, label: "Lot code")
        try updateBatch(batchId) { cur in
            var next = cur
            next.lotCode = cleaned
            next.updatedAt = try Self.touch(cur.updatedAt, key: "lotCode", ts: updatedAtMs)
            return next
        }
    }

    public func setRemark(batchId: String, rawRemark: String) throws {
        try setRemark(batchId: batchId, rawRemark: rawRemark, updatedAtMs: clock())
    }

    public func setRemark(batchId: String, rawRemark: String, updatedAtMs: Int64?) throws {
        let cleaned = try Self.cleanMultiLine(rawRemark, maxChars: Self.maxRemarkChars, label: "Remark")
        try updateBatch(batchId) { cur in
            var next = cur
            next.remark = cleaned
            next.updatedAt = try Self.touch(cur.updatedAt, key: "remark", ts: updatedAtMs)
            return next
        }
    }

    public func putBeanMetadata(beanId: String, metadata: BeanMetadata) throws {
        let validated = try Self.sanitizeBeanMetadata(metadata)
        try updateBean(beanId) { _ in validated }
    }

    public func putBatchMetadata(batchId: String, metadata: BatchMetadata) throws {
        let validated = try Self.sanitizeBatchMetadata(metadata)
        try updateBatch(batchId) { _ in validated }
    }

    public func editBeanProfile(beanId: String, _ edit: (BeanMetadata) -> BeanMetadata) throws {
        try editBeanProfile(beanId: beanId, updatedAtMs: clock(), edit)
    }

    public func editBeanProfile(
        beanId: String,
        updatedAtMs: Int64,
        _ edit: (BeanMetadata) -> BeanMetadata
    ) throws {
        guard updatedAtMs >= 0 else {
            throw BeanMetadataError.invalidArgument("Timestamp must be non-negative")
        }
        try updateBean(beanId) { cur in
            var candidate = try Self.sanitizeBeanMetadata(edit(cur))
            var ts = candidate.updatedAt
            if candidate.displayName != cur.displayName { ts["name"] = updatedAtMs }
            if candidate.flavorNotes != cur.flavorNotes { ts["flavorNotes"] = updatedAtMs }
            if candidate.defaultDoseMg != cur.defaultDoseMg { ts["defaultDoseMg"] = updatedAtMs }
            if candidate.roaster != cur.roaster { ts["roaster"] = updatedAtMs }
            if candidate.country != cur.country { ts["country"] = updatedAtMs }
            if candidate.region != cur.region { ts["region"] = updatedAtMs }
            if candidate.farm != cur.farm { ts["farm"] = updatedAtMs }
            if candidate.process != cur.process { ts["process"] = updatedAtMs }
            if candidate.variety != cur.variety { ts["variety"] = updatedAtMs }
            if candidate.altitude != cur.altitude { ts["altitude"] = updatedAtMs }
            if candidate.roastLevel != cur.roastLevel { ts["roastLevel"] = updatedAtMs }
            if candidate.agtron != cur.agtron { ts["agtron"] = updatedAtMs }
            if candidate.restDays != cur.restDays { ts["restDays"] = updatedAtMs }
            if candidate.peakDays != cur.peakDays { ts["peakDays"] = updatedAtMs }
            if candidate.brewStyle != cur.brewStyle { ts["brewStyle"] = updatedAtMs }
            if candidate.rating != cur.rating { ts["rating"] = updatedAtMs }
            if candidate.brewNotes != cur.brewNotes { ts["brewNotes"] = updatedAtMs }
            if candidate.pinned != cur.pinned { ts["pinned"] = updatedAtMs }
            candidate.updatedAt = ts
            return candidate
        }
    }

    public func editBatchProfile(batchId: String, _ edit: (BatchMetadata) -> BatchMetadata) throws {
        try editBatchProfile(batchId: batchId, updatedAtMs: clock(), edit)
    }

    public func editBatchProfile(
        batchId: String,
        updatedAtMs: Int64,
        _ edit: (BatchMetadata) -> BatchMetadata
    ) throws {
        guard updatedAtMs >= 0 else {
            throw BeanMetadataError.invalidArgument("Timestamp must be non-negative")
        }
        try updateBatch(batchId) { cur in
            var candidate = try Self.sanitizeBatchMetadata(edit(cur))
            var ts = candidate.updatedAt
            if candidate.lotCode != cur.lotCode { ts["lotCode"] = updatedAtMs }
            if candidate.roastedOnOverride != cur.roastedOnOverride
                || candidate.roastedOnCleared != cur.roastedOnCleared {
                ts["roastDateIso"] = updatedAtMs
            }
            if candidate.priceCents != cur.priceCents { ts["priceCents"] = updatedAtMs }
            if candidate.currency != cur.currency { ts["currency"] = updatedAtMs }
            if candidate.storageStatus != cur.storageStatus || candidate.archived != cur.archived {
                ts["storageStatus"] = updatedAtMs
                ts[Self.freezeStateClockKey] = updatedAtMs
            } else if candidate.frozenSinceISO != cur.frozenSinceISO
                || candidate.accumulatedFrozenDays != cur.accumulatedFrozenDays {
                ts[Self.freezeStateClockKey] = updatedAtMs
            }
            if candidate.remark != cur.remark { ts["remark"] = updatedAtMs }
            candidate.updatedAt = ts
            return candidate
        }
    }

    // MARK: - Pure Domain Helpers

    public static func effectiveRoastedOn(batch: BeanBatch, batchMeta: BatchMetadata?) -> Int64? {
        if batchMeta?.roastedOnCleared == true { return nil }
        if let raw = batchMeta?.roastedOnOverride, !raw.isEmpty,
           let parsed = BeanCalendarDay.parseISO(raw) {
            return parsed
        }
        return batch.roastedOnEpochDay
    }

    public static func effectiveOpenedOn(batch: BeanBatch, batchMeta: BatchMetadata?) -> Int64? {
        if batchMeta?.openedOnCleared == true { return nil }
        if let raw = batchMeta?.openedOn, !raw.isEmpty,
           let parsed = BeanCalendarDay.parseISO(raw) {
            return parsed
        }
        return batch.openedOnEpochDay
    }

    public static func effectiveStorageStatus(_ batchMeta: BatchMetadata?) -> String {
        guard let batchMeta else { return statusStock }
        if !batchMeta.storageStatus.isEmpty { return batchMeta.storageStatus }
        return batchMeta.archived ? statusDone : statusStock
    }

    /// Pure atomic freeze/unfreeze transition helper sharing the `"freezeState"` LWW field clock.
    public static func transitionFreezeState(
        current: BatchMetadata,
        toStatus rawStatus: String,
        onEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        updatedAtMs: Int64?
    ) throws -> BatchMetadata {
        let normalized = try normalizeStorageStatus(rawStatus)
        guard BeanCalendarDay.isValidEpochDay(onEpochDay) else {
            throw BeanMetadataError.invalidArgument("Date epochDay out of range: \(onEpochDay)")
        }
        let wasFrozen = effectiveStorageStatus(current) == statusFrozen
        let willFreeze = normalized == statusFrozen

        var next = current
        next.storageStatus = normalized
        next.archived = (normalized == statusDone || normalized == statusFrozen)

        if !wasFrozen && willFreeze {
            next.frozenSinceISO = BeanCalendarDay.formatISO(epochDay: onEpochDay)
            next.accumulatedFrozenDays = max(0, current.accumulatedFrozenDays)
        } else if wasFrozen && !willFreeze {
            var addedDays = 0
            if let rawSince = current.frozenSinceISO,
               let sinceDay = BeanCalendarDay.parseISO(rawSince),
               onEpochDay > sinceDay {
                let (diff, overflow) = onEpochDay.subtractingReportingOverflow(sinceDay)
                addedDays = overflow ? maxAccumulatedFrozenDays : Int(clamping: diff)
            }
            let base = max(0, current.accumulatedFrozenDays)
            let (sum, sumOverflow) = base.addingReportingOverflow(max(0, addedDays))
            next.accumulatedFrozenDays = sumOverflow ? maxAccumulatedFrozenDays : min(maxAccumulatedFrozenDays, sum)
            next.frozenSinceISO = nil
        } else if wasFrozen && willFreeze {
            if current.frozenSinceISO == nil || current.frozenSinceISO?.isEmpty == true {
                next.frozenSinceISO = BeanCalendarDay.formatISO(epochDay: onEpochDay)
            }
        } else {
            next.frozenSinceISO = nil
            next.accumulatedFrozenDays = max(0, current.accumulatedFrozenDays)
        }

        var ts = try touch(current.updatedAt, key: "storageStatus", ts: updatedAtMs)
        if wasFrozen || willFreeze || current.frozenSinceISO != nil || current.accumulatedFrozenDays > 0
            || current.updatedAt[freezeStateClockKey] != nil {
            ts = try touch(ts, key: freezeStateClockKey, ts: updatedAtMs)
        }
        next.updatedAt = ts
        return next
    }

    /// Computes freeze-paused effective aging days from roast date:
    /// `effectiveDays = max(0, daysBetween(roastDate, frozenSince ?? today) - accumulatedFrozenDays)`.
    public static func effectiveAgingDays(
        roastEpochDay: Int64?,
        storageStatus: String,
        frozenSinceISO: String?,
        accumulatedFrozenDays: Int,
        todayEpochDay: Int64
    ) -> Int? {
        guard let roastEpochDay else { return nil }
        let targetDay: Int64
        if storageStatus == statusFrozen,
           let rawFrozen = frozenSinceISO,
           !rawFrozen.isEmpty,
           let frozenDay = BeanCalendarDay.parseISO(rawFrozen) {
            targetDay = frozenDay
        } else {
            targetDay = todayEpochDay
        }
        let accumulated = Int64(max(0, accumulatedFrozenDays))
        if targetDay <= roastEpochDay {
            return 0
        }
        let (diff, overflow) = targetDay.subtractingReportingOverflow(roastEpochDay)
        if overflow {
            return Int.max
        }
        let (adjusted, subOverflow) = diff.subtractingReportingOverflow(accumulated)
        if subOverflow || adjusted <= 0 {
            return 0
        }
        return Int(clamping: adjusted)
    }

    public static func beanPhase(
        batch: BeanBatch,
        beanMeta: BeanMetadata?,
        batchMeta: BatchMetadata?,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay()
    ) -> BeanPhaseInfo {
        let status = effectiveStorageStatus(batchMeta)
        let roastDay = effectiveRoastedOn(batch: batch, batchMeta: batchMeta)
        let frozenSince = batchMeta?.frozenSinceISO
        let accumulatedFrozen = max(0, batchMeta?.accumulatedFrozenDays ?? 0)
        let isFreezePaused = (status == statusFrozen && frozenSince != nil)
        let days = effectiveAgingDays(
            roastEpochDay: roastDay,
            storageStatus: status,
            frozenSinceISO: frozenSince,
            accumulatedFrozenDays: accumulatedFrozen,
            todayEpochDay: todayEpochDay
        )
        let rest = beanMeta?.restDays
        let peak = beanMeta?.peakDays

        switch status {
        case statusDone:
            return BeanPhaseInfo(
                phase: .done,
                daysSinceRoast: days,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: false
            )
        case statusTransit:
            return BeanPhaseInfo(
                phase: .transit,
                daysSinceRoast: days,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: false
            )
        case statusFrozen:
            return BeanPhaseInfo(
                phase: .frozen,
                daysSinceRoast: days,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: isFreezePaused
            )
        case statusChilled:
            return BeanPhaseInfo(
                phase: .chilled,
                daysSinceRoast: days,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: false
            )
        default:
            break
        }

        guard let days else {
            return BeanPhaseInfo(
                phase: .unknown,
                daysSinceRoast: nil,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: false
            )
        }
        if let rest, rest > 0, days < rest {
            return BeanPhaseInfo(
                phase: .resting,
                daysSinceRoast: days,
                daysRemainingInPhase: rest - days,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: false
            )
        }
        if let peak, peak > 0 {
            if days <= peak {
                return BeanPhaseInfo(
                    phase: .peak,
                    daysSinceRoast: days,
                    daysRemainingInPhase: peak - days,
                    restDays: rest,
                    peakDays: peak,
                    frozenSinceISO: frozenSince,
                    accumulatedFrozenDays: accumulatedFrozen,
                    isFreezePaused: false
                )
            }
            return BeanPhaseInfo(
                phase: .decline,
                daysSinceRoast: days,
                daysPastPeak: days - peak,
                restDays: rest,
                peakDays: peak,
                frozenSinceISO: frozenSince,
                accumulatedFrozenDays: accumulatedFrozen,
                isFreezePaused: false
            )
        }
        return BeanPhaseInfo(
            phase: .unknown,
            daysSinceRoast: days,
            restDays: rest,
            peakDays: peak,
            frozenSinceISO: frozenSince,
            accumulatedFrozenDays: accumulatedFrozen,
            isFreezePaused: false
        )
    }

    public static func beanCost(
        batch: BeanBatch,
        beanMeta: BeanMetadata?,
        batchMeta: BatchMetadata?,
        doseMg: Int64? = nil
    ) -> BeanCostInfo? {
        guard let priceCents = batchMeta?.priceCents, priceCents > 0, batch.initialMg > 0 else {
            return nil
        }
        let currency = (batchMeta?.currency.isEmpty == false) ? batchMeta!.currency : defaultCurrency
        let grams = Double(batch.initialMg) / 1_000.0
        let perGramCents = Double(priceCents) / grams
        let effectiveDose = doseMg.flatMap { $0 > 0 ? $0 : nil }
            ?? beanMeta?.defaultDoseMg.flatMap { $0 > 0 ? $0 : nil }
        let perCupCents = effectiveDose.map {
            Double(priceCents) * Double($0) / Double(batch.initialMg)
        }
        return BeanCostInfo(
            priceCents: priceCents,
            currency: currency,
            pricePerGramCents: perGramCents,
            costPerCupCents: perCupCents,
            doseMg: effectiveDose
        )
    }

    // MARK: - Text & Record Sanitization

    public static func stripControlChars(_ raw: String, allowNewline: Bool) -> String {
        guard !raw.isEmpty else { return "" }
        var out = ""
        out.unicodeScalars.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            if scalar == "\r" { continue }
            if scalar == "\n" {
                out.unicodeScalars.append(allowNewline ? "\n" : " ")
            } else if scalar.value >= 0x20 && scalar.value != 0x7F {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    public static func cleanSingleLine(_ raw: String, maxChars: Int, label: String) throws -> String {
        let stripped = stripControlChars(raw, allowNewline: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
        let collapsed = whitespaceCollapseRegex.stringByReplacingMatches(
            in: stripped,
            options: [],
            range: range,
            withTemplate: " "
        )
        guard collapsed.utf16.count <= maxChars else {
            throw BeanMetadataError.invalidArgument("\(label) must be at most \(maxChars) characters")
        }
        return collapsed
    }

    public static func cleanMultiLine(_ raw: String, maxChars: Int, label: String) throws -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cleaned = stripControlChars(normalized, allowNewline: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.utf16.count <= maxChars else {
            throw BeanMetadataError.invalidArgument("\(label) must be at most \(maxChars) characters")
        }
        return cleaned
    }

    public static func normalizeStorageStatus(_ raw: String) throws -> String {
        let cleaned = try cleanSingleLine(raw, maxChars: 16, label: "Storage status").uppercased()
        guard validStorageStatuses.contains(cleaned) else {
            throw BeanMetadataError.invalidArgument("Invalid storage status: \(cleaned)")
        }
        return cleaned
    }

    public static func normalizeBrewStyle(_ raw: String) throws -> String {
        let cleaned = try cleanSingleLine(raw, maxChars: 16, label: "Brew style").uppercased()
        guard validBrewStyles.contains(cleaned) else {
            throw BeanMetadataError.invalidArgument("Invalid brew style: \(cleaned)")
        }
        return cleaned
    }

    public static func normalizeFlavor(_ raw: String) throws -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cleaned = stripControlChars(normalized, allowNewline: true)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        guard cleaned.utf16.count <= maxFlavorChars else {
            throw BeanMetadataError.invalidArgument("Flavor notes must be at most \(maxFlavorChars) characters")
        }
        return cleaned
    }

    public static func normalizeDisplayName(_ raw: String) throws -> String {
        try cleanSingleLine(raw, maxChars: maxDisplayNameChars, label: "Display name")
    }

    public static func sanitizeBeanMetadata(_ meta: BeanMetadata) throws -> BeanMetadata {
        if let dose = meta.defaultDoseMg, !(1...maxDoseMg).contains(dose) {
            throw BeanMetadataError.invalidArgument("Invalid default dose")
        }
        if let agtron = meta.agtron, !(1...maxAgtron).contains(agtron) {
            throw BeanMetadataError.invalidArgument("Invalid agtron")
        }
        if let restDays = meta.restDays, !(0...maxRestDays).contains(restDays) {
            throw BeanMetadataError.invalidArgument("Invalid restDays")
        }
        if let peakDays = meta.peakDays, !(0...maxPeakDays).contains(peakDays) {
            throw BeanMetadataError.invalidArgument("Invalid peakDays")
        }
        if let rating = meta.rating, !(1...5).contains(rating) {
            throw BeanMetadataError.invalidArgument("Invalid rating")
        }
        for (k, v) in meta.updatedAt {
            guard !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  k.utf16.count <= 64,
                  v >= 0 else {
                throw BeanMetadataError.invalidArgument("Invalid updatedAt entry")
            }
        }
        return BeanMetadata(
            flavorNotes: try normalizeFlavor(meta.flavorNotes),
            displayName: try normalizeDisplayName(meta.displayName),
            defaultCurveId: try cleanSingleLine(meta.defaultCurveId, maxChars: maxCurveIdChars, label: "Curve ID"),
            defaultDoseMg: meta.defaultDoseMg,
            lastGrind: try cleanSingleLine(meta.lastGrind, maxChars: maxGrindChars, label: "Grind setting"),
            roaster: try cleanSingleLine(meta.roaster, maxChars: maxRoasterChars, label: "Roaster"),
            country: try cleanSingleLine(meta.country, maxChars: maxCountryChars, label: "Country"),
            region: try cleanSingleLine(meta.region, maxChars: maxRegionChars, label: "Region"),
            farm: try cleanSingleLine(meta.farm, maxChars: maxFarmChars, label: "Farm"),
            process: try cleanSingleLine(meta.process, maxChars: maxProcessChars, label: "Process"),
            variety: try cleanSingleLine(meta.variety, maxChars: maxVarietyChars, label: "Variety"),
            altitude: try cleanSingleLine(meta.altitude, maxChars: maxAltitudeChars, label: "Altitude"),
            roastLevel: try cleanSingleLine(meta.roastLevel, maxChars: maxRoastLevelChars, label: "Roast level"),
            agtron: meta.agtron,
            restDays: meta.restDays,
            peakDays: meta.peakDays,
            brewStyle: try normalizeBrewStyle(meta.brewStyle),
            rating: meta.rating,
            brewNotes: try cleanMultiLine(meta.brewNotes, maxChars: maxBrewNotesChars, label: "Brew notes"),
            pinned: meta.pinned,
            updatedAt: meta.updatedAt
        )
    }

    public static func sanitizeBatchMetadata(_ meta: BatchMetadata) throws -> BatchMetadata {
        let openedOn: String
        if !meta.openedOn.isEmpty {
            guard let epochDay = BeanCalendarDay.parseISO(meta.openedOn) else {
                throw BeanMetadataError.invalidArgument("Invalid openedOn date")
            }
            openedOn = BeanCalendarDay.formatISO(epochDay: epochDay)
        } else {
            openedOn = ""
        }
        let openedOnCleared = meta.openedOnCleared && openedOn.isEmpty

        let roastedOnOverride: String
        if !meta.roastedOnOverride.isEmpty {
            guard let epochDay = BeanCalendarDay.parseISO(meta.roastedOnOverride) else {
                throw BeanMetadataError.invalidArgument("Invalid roastedOnOverride date")
            }
            roastedOnOverride = BeanCalendarDay.formatISO(epochDay: epochDay)
        } else {
            roastedOnOverride = ""
        }
        let roastedOnCleared = meta.roastedOnCleared && roastedOnOverride.isEmpty

        if let price = meta.priceCents, !(0...maxPriceCents).contains(price) {
            throw BeanMetadataError.invalidArgument("Invalid priceCents")
        }
        if let deletedAtMs = meta.deletedAtMs, deletedAtMs < 0 {
            throw BeanMetadataError.invalidArgument("Invalid deletedAtMs")
        }
        let frozenSinceISO: String?
        if let rawFrozen = meta.frozenSinceISO, !rawFrozen.isEmpty {
            guard let epochDay = BeanCalendarDay.parseISO(rawFrozen) else {
                throw BeanMetadataError.invalidArgument("Invalid frozenSinceISO date")
            }
            frozenSinceISO = BeanCalendarDay.formatISO(epochDay: epochDay)
        } else {
            frozenSinceISO = nil
        }
        guard (0...maxAccumulatedFrozenDays).contains(meta.accumulatedFrozenDays) else {
            throw BeanMetadataError.invalidArgument("Invalid accumulatedFrozenDays")
        }
        for (k, v) in meta.updatedAt {
            guard !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  k.utf16.count <= 64,
                  v >= 0 else {
                throw BeanMetadataError.invalidArgument("Invalid updatedAt entry")
            }
        }
        return BatchMetadata(
            openedOn: openedOn,
            archived: meta.archived,
            openedOnCleared: openedOnCleared,
            lotCode: try cleanSingleLine(meta.lotCode, maxChars: maxLotCodeChars, label: "Lot code"),
            roastedOnOverride: roastedOnOverride,
            roastedOnCleared: roastedOnCleared,
            priceCents: meta.priceCents,
            currency: try cleanSingleLine(meta.currency, maxChars: maxCurrencyChars, label: "Currency"),
            storageStatus: try normalizeStorageStatus(meta.storageStatus),
            remark: try cleanMultiLine(meta.remark, maxChars: maxRemarkChars, label: "Remark"),
            coverHash: try cleanSingleLine(meta.coverHash, maxChars: maxCoverHashChars, label: "Cover hash"),
            updatedAt: meta.updatedAt,
            deleted: meta.deleted,
            deletedAtMs: meta.deleted ? meta.deletedAtMs : nil,
            frozenSinceISO: frozenSinceISO,
            accumulatedFrozenDays: meta.accumulatedFrozenDays
        )
    }

    // MARK: - Internal State Updates

    private func nonBlank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static func touch(_ map: [String: Int64], key: String, ts: Int64?) throws -> [String: Int64] {
        guard let ts else { return map }
        guard ts >= 0 else {
            throw BeanMetadataError.invalidArgument("Timestamp must be non-negative")
        }
        var next = map
        next[key] = ts
        return next
    }

    private func updateBean(_ beanId: String, transform: (BeanMetadata) throws -> BeanMetadata) throws {
        guard !beanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              beanId.utf16.count <= Self.maxBeanIdChars else {
            throw BeanMetadataError.invalidArgument("Invalid bean ID")
        }
        let current = entries[beanId]
        let updated = try transform(current ?? BeanMetadata())
        var next = entries
        if updated.isEmpty {
            guard current != nil else { return }
            next.removeValue(forKey: beanId)
        } else {
            guard current != updated else { return }
            next[beanId] = updated
        }
        let encoded = try Self.encode(beans: next, batches: batchEntries)
        guard writer(encoded, fileURL) else {
            throw BeanMetadataError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
        entries = next
        revision += 1
    }

    private func updateBatch(_ batchId: String, transform: (BatchMetadata) throws -> BatchMetadata) throws {
        guard !batchId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              batchId.utf16.count <= Self.maxBeanIdChars else {
            throw BeanMetadataError.invalidArgument("Invalid batch ID")
        }
        let current = batchEntries[batchId]
        let updated = try transform(current ?? BatchMetadata())
        var next = batchEntries
        if updated.isEmpty {
            guard current != nil else { return }
            next.removeValue(forKey: batchId)
        } else {
            guard current != updated else { return }
            next[batchId] = updated
        }
        let encoded = try Self.encode(beans: entries, batches: next)
        guard writer(encoded, fileURL) else {
            throw BeanMetadataError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
        batchEntries = next
        revision += 1
    }

    // MARK: - JSON Codec (Schema v1 / v2 / v3 / v4 + UTF-16 Canonical SHA-256)

    private static func encode(beans: [String: BeanMetadata], batches: [String: BatchMetadata]) throws -> Data {
        let useV1 = batches.isEmpty && beans.values.allSatisfy(\.isV1Only)
        let useV2 = !useV1 && beans.values.allSatisfy(\.isV2Only) && batches.values.allSatisfy(\.isV2Only)
        let useV3 = !useV1 && !useV2 && batches.values.allSatisfy(\.isV3Only)
        let schema = useV1 ? schemaVersionV1 : (useV2 ? schemaVersionV2 : (useV3 ? schemaVersionV3 : schemaVersion))

        var beansObject: [String: Any] = [:]
        beansObject.reserveCapacity(beans.count)
        for (beanId, meta) in beans {
            var item: [String: Any] = [:]
            if useV1 {
                item["flavorNotes"] = meta.flavorNotes
            } else {
                if !meta.flavorNotes.isEmpty { item["flavorNotes"] = meta.flavorNotes }
                if !meta.displayName.isEmpty { item["displayName"] = meta.displayName }
                if !meta.defaultCurveId.isEmpty { item["defaultCurveId"] = meta.defaultCurveId }
                if let dose = meta.defaultDoseMg { item["defaultDoseMg"] = NSNumber(value: dose) }
                if !meta.lastGrind.isEmpty { item["lastGrind"] = meta.lastGrind }
                if schema >= schemaVersionV3 {
                    if !meta.roaster.isEmpty { item["roaster"] = meta.roaster }
                    if !meta.country.isEmpty { item["country"] = meta.country }
                    if !meta.region.isEmpty { item["region"] = meta.region }
                    if !meta.farm.isEmpty { item["farm"] = meta.farm }
                    if !meta.process.isEmpty { item["process"] = meta.process }
                    if !meta.variety.isEmpty { item["variety"] = meta.variety }
                    if !meta.altitude.isEmpty { item["altitude"] = meta.altitude }
                    if !meta.roastLevel.isEmpty { item["roastLevel"] = meta.roastLevel }
                    if let agtron = meta.agtron { item["agtron"] = NSNumber(value: agtron) }
                    if let restDays = meta.restDays { item["restDays"] = NSNumber(value: restDays) }
                    if let peakDays = meta.peakDays { item["peakDays"] = NSNumber(value: peakDays) }
                    if !meta.brewStyle.isEmpty { item["brewStyle"] = meta.brewStyle }
                    if let rating = meta.rating { item["rating"] = NSNumber(value: rating) }
                    if !meta.brewNotes.isEmpty { item["brewNotes"] = meta.brewNotes }
                    if meta.pinned { item["pinned"] = true }
                    if !meta.updatedAt.isEmpty { item["updatedAt"] = encodeUpdatedAt(meta.updatedAt) }
                }
            }
            beansObject[beanId] = item
        }

        if useV1 {
            let checksum = try CanonicalJSONChecksum.sha256Hex(beansObject)
            let root: [String: Any] = [
                "schema": NSNumber(value: schemaVersionV1),
                "beans": beansObject,
                "checksum": checksum,
            ]
            return try serializeJSON(root)
        }

        var batchesObject: [String: Any] = [:]
        batchesObject.reserveCapacity(batches.count)
        for (batchId, meta) in batches {
            var item: [String: Any] = [:]
            if !meta.openedOn.isEmpty { item["openedOn"] = meta.openedOn }
            if meta.openedOnCleared && meta.openedOn.isEmpty { item["openedOnCleared"] = true }
            if meta.archived { item["archived"] = true }
            if schema >= schemaVersionV3 {
                if !meta.lotCode.isEmpty { item["lotCode"] = meta.lotCode }
                if !meta.roastedOnOverride.isEmpty { item["roastedOnOverride"] = meta.roastedOnOverride }
                if meta.roastedOnCleared && meta.roastedOnOverride.isEmpty { item["roastedOnCleared"] = true }
                if let priceCents = meta.priceCents { item["priceCents"] = NSNumber(value: priceCents) }
                if !meta.currency.isEmpty { item["currency"] = meta.currency }
                if !meta.storageStatus.isEmpty { item["storageStatus"] = meta.storageStatus }
                if !meta.remark.isEmpty { item["remark"] = meta.remark }
                if !meta.coverHash.isEmpty { item["coverHash"] = meta.coverHash }
                if !meta.updatedAt.isEmpty { item["updatedAt"] = encodeUpdatedAt(meta.updatedAt) }
            }
            if schema >= schemaVersion {
                if meta.deleted { item["deleted"] = true }
                if meta.deleted, let deletedAtMs = meta.deletedAtMs {
                    item["deletedAtMs"] = NSNumber(value: deletedAtMs)
                }
                if let frozenSinceISO = meta.frozenSinceISO, !frozenSinceISO.isEmpty {
                    item["frozenSinceISO"] = frozenSinceISO
                }
                if meta.accumulatedFrozenDays > 0 {
                    item["accumulatedFrozenDays"] = NSNumber(value: meta.accumulatedFrozenDays)
                }
            }
            batchesObject[batchId] = item
        }

        let payload: [String: Any] = [
            "beans": beansObject,
            "batches": batchesObject,
        ]
        let checksum = try CanonicalJSONChecksum.sha256Hex(payload)
        let root: [String: Any] = [
            "schema": NSNumber(value: schema),
            "beans": beansObject,
            "batches": batchesObject,
            "checksum": checksum,
        ]
        return try serializeJSON(root)
    }

    private static func encodeUpdatedAt(_ map: [String: Int64]) -> [String: Any] {
        var obj: [String: Any] = [:]
        obj.reserveCapacity(map.count)
        for (k, v) in map {
            obj[k] = NSNumber(value: v)
        }
        return obj
    }

    private static func serializeJSON(_ object: [String: Any]) throws -> Data {
        do {
            return try JSONSerialization.data(
                withJSONObject: object,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw BeanMetadataError.persistenceFailed("JSON serialization failed: \(error)")
        }
    }

    private static func decode(_ data: Data) throws -> Snapshot {
        do {
            let parsed = try JSONSerialization.jsonObject(with: data, options: [])
            guard let root = parsed as? [String: Any] else {
                throw BeanMetadataError.corruptedStore("Root must be a JSON object")
            }
            guard let rawSchema = root["schema"] else {
                throw BeanMetadataError.corruptedStore("Missing schema")
            }
            let schema = try requireExactInt64(rawSchema, label: "schema")
            switch schema {
            case Int64(schemaVersionV1): return try decodeV1(root)
            case Int64(schemaVersionV2): return try decodeV2(root)
            case Int64(schemaVersionV3): return try decodeV3OrV4(root, allowV4: false)
            case Int64(schemaVersion): return try decodeV3OrV4(root, allowV4: true)
            default: throw BeanMetadataError.corruptedStore("Unsupported bean metadata schema: \(schema)")
            }
        } catch let error as BeanMetadataError {
            if case .corruptedStore = error { throw error }
            throw BeanMetadataError.corruptedStore("Bean metadata is damaged or unsupported: \(error)")
        } catch {
            throw BeanMetadataError.corruptedStore("Bean metadata is damaged or unsupported: \(error)")
        }
    }

    private static func decodeV1(_ root: [String: Any]) throws -> Snapshot {
        guard Set(root.keys) == Set(["schema", "beans", "checksum"]) else {
            throw BeanMetadataError.corruptedStore("Unexpected v1 root keys")
        }
        guard let beans = root["beans"] as? [String: Any],
              let storedChecksum = root["checksum"] as? String else {
            throw BeanMetadataError.corruptedStore("Invalid v1 structure")
        }
        let expectedChecksum = try CanonicalJSONChecksum.sha256Hex(beans)
        guard BeanInventoryStore.constantTimeEqual(Data(storedChecksum.utf8), Data(expectedChecksum.utf8)) else {
            throw BeanMetadataError.corruptedStore("Bean metadata checksum mismatch")
        }
        var result: [String: BeanMetadata] = [:]
        for (beanId, rawItem) in beans {
            guard isValidId(beanId),
                  let item = rawItem as? [String: Any],
                  Set(item.keys) == Set(["flavorNotes"]),
                  let rawFlavor = item["flavorNotes"] as? String else {
                throw BeanMetadataError.corruptedStore("Invalid v1 bean entry")
            }
            let normalized = try normalizeFlavor(rawFlavor)
            if !normalized.isEmpty {
                result[beanId] = BeanMetadata(flavorNotes: normalized)
            }
        }
        return Snapshot(beans: result, batches: [:])
    }

    private static func decodeV2(_ root: [String: Any]) throws -> Snapshot {
        let (beansObj, batchesObj) = try verifyPayloadChecksum(root)
        var beanResult: [String: BeanMetadata] = [:]
        for (beanId, rawItem) in beansObj {
            guard isValidId(beanId),
                  let item = rawItem as? [String: Any],
                  Set(item.keys).isSubset(of: allowedBeanKeysV2) else {
                throw BeanMetadataError.corruptedStore("Unexpected v2 bean metadata keys")
            }
            let meta = try decodeBeanV2Fields(item)
            if !meta.isEmpty { beanResult[beanId] = meta }
        }
        var batchResult: [String: BatchMetadata] = [:]
        for (batchId, rawItem) in batchesObj {
            guard isValidId(batchId),
                  let item = rawItem as? [String: Any],
                  Set(item.keys).isSubset(of: allowedBatchKeysV2) else {
                throw BeanMetadataError.corruptedStore("Unexpected v2 batch metadata keys")
            }
            let meta = try decodeBatchV2Fields(item)
            if !meta.isEmpty { batchResult[batchId] = meta }
        }
        return Snapshot(beans: beanResult, batches: batchResult)
    }

    private static func decodeV3OrV4(_ root: [String: Any], allowV4: Bool) throws -> Snapshot {
        let (beansObj, batchesObj) = try verifyPayloadChecksum(root)
        var beanResult: [String: BeanMetadata] = [:]
        for (beanId, rawItem) in beansObj {
            guard isValidId(beanId),
                  let item = rawItem as? [String: Any],
                  Set(item.keys).isSubset(of: allowedBeanKeysV3) else {
                throw BeanMetadataError.corruptedStore("Unexpected v3 bean metadata keys")
            }
            var meta = try decodeBeanV2Fields(item)
            meta.roaster = try optString(item, "roaster").map { try cleanSingleLine($0, maxChars: maxRoasterChars, label: "Roaster") } ?? ""
            meta.country = try optString(item, "country").map { try cleanSingleLine($0, maxChars: maxCountryChars, label: "Country") } ?? ""
            meta.region = try optString(item, "region").map { try cleanSingleLine($0, maxChars: maxRegionChars, label: "Region") } ?? ""
            meta.farm = try optString(item, "farm").map { try cleanSingleLine($0, maxChars: maxFarmChars, label: "Farm") } ?? ""
            meta.process = try optString(item, "process").map { try cleanSingleLine($0, maxChars: maxProcessChars, label: "Process") } ?? ""
            meta.variety = try optString(item, "variety").map { try cleanSingleLine($0, maxChars: maxVarietyChars, label: "Variety") } ?? ""
            meta.altitude = try optString(item, "altitude").map { try cleanSingleLine($0, maxChars: maxAltitudeChars, label: "Altitude") } ?? ""
            meta.roastLevel = try optString(item, "roastLevel").map { try cleanSingleLine($0, maxChars: maxRoastLevelChars, label: "Roast level") } ?? ""
            if let agtron = try optExactInt64(item, "agtron") {
                guard (1...Int64(maxAgtron)).contains(agtron) else { throw BeanMetadataError.corruptedStore("Invalid agtron") }
                meta.agtron = Int(agtron)
            }
            if let restDays = try optExactInt64(item, "restDays") {
                guard (0...Int64(maxRestDays)).contains(restDays) else { throw BeanMetadataError.corruptedStore("Invalid restDays") }
                meta.restDays = Int(restDays)
            }
            if let peakDays = try optExactInt64(item, "peakDays") {
                guard (0...Int64(maxPeakDays)).contains(peakDays) else { throw BeanMetadataError.corruptedStore("Invalid peakDays") }
                meta.peakDays = Int(peakDays)
            }
            meta.brewStyle = try optString(item, "brewStyle").map { try normalizeBrewStyle($0) } ?? ""
            if let rating = try optExactInt64(item, "rating") {
                guard (1...5).contains(rating) else { throw BeanMetadataError.corruptedStore("Invalid rating") }
                meta.rating = Int(rating)
            }
            meta.brewNotes = try optString(item, "brewNotes").map { try cleanMultiLine($0, maxChars: maxBrewNotesChars, label: "Brew notes") } ?? ""
            meta.pinned = try optBool(item, "pinned") ?? false
            meta.updatedAt = try decodeUpdatedAt(item)
            if !meta.isEmpty { beanResult[beanId] = meta }
        }

        let allowedBatchKeys = allowV4 ? allowedBatchKeysV4 : allowedBatchKeysV3
        var batchResult: [String: BatchMetadata] = [:]
        for (batchId, rawItem) in batchesObj {
            guard isValidId(batchId),
                  let item = rawItem as? [String: Any],
                  Set(item.keys).isSubset(of: allowedBatchKeys) else {
                throw BeanMetadataError.corruptedStore("Unexpected batch metadata keys")
            }
            var meta = try decodeBatchV2Fields(item)
            let roastedOnOverride: String
            if let rawDate = try optString(item, "roastedOnOverride"), !rawDate.isEmpty {
                guard let day = BeanCalendarDay.parseISO(rawDate) else {
                    throw BeanMetadataError.corruptedStore("Invalid roastedOnOverride date")
                }
                roastedOnOverride = BeanCalendarDay.formatISO(epochDay: day)
            } else {
                roastedOnOverride = ""
            }
            meta.roastedOnOverride = roastedOnOverride
            meta.roastedOnCleared = (try optBool(item, "roastedOnCleared") ?? false) && roastedOnOverride.isEmpty
            if let priceCents = try optExactInt64(item, "priceCents") {
                guard (0...maxPriceCents).contains(priceCents) else { throw BeanMetadataError.corruptedStore("Invalid priceCents") }
                meta.priceCents = priceCents
            }
            meta.lotCode = try optString(item, "lotCode").map { try cleanSingleLine($0, maxChars: maxLotCodeChars, label: "Lot code") } ?? ""
            meta.currency = try optString(item, "currency").map { try cleanSingleLine($0, maxChars: maxCurrencyChars, label: "Currency") } ?? ""
            meta.storageStatus = try optString(item, "storageStatus").map { try normalizeStorageStatus($0) } ?? ""
            meta.remark = try optString(item, "remark").map { try cleanMultiLine($0, maxChars: maxRemarkChars, label: "Remark") } ?? ""
            meta.coverHash = try optString(item, "coverHash").map { try cleanSingleLine($0, maxChars: maxCoverHashChars, label: "Cover hash") } ?? ""
            meta.updatedAt = try decodeUpdatedAt(item)
            let deleted = allowV4 ? (try optBool(item, "deleted") ?? false) : false
            let deletedAtMs: Int64?
            if allowV4 && deleted, let rawDeletedAt = try optExactInt64(item, "deletedAtMs") {
                guard rawDeletedAt >= 0 else {
                    throw BeanMetadataError.corruptedStore("deletedAtMs must be non-negative")
                }
                deletedAtMs = rawDeletedAt
            } else {
                deletedAtMs = nil
            }
            meta.deleted = deleted
            meta.deletedAtMs = deletedAtMs
            if allowV4 {
                if let rawFrozen = try optString(item, "frozenSinceISO"), !rawFrozen.isEmpty {
                    guard let frozenDay = BeanCalendarDay.parseISO(rawFrozen) else {
                        throw BeanMetadataError.corruptedStore("Invalid frozenSinceISO date")
                    }
                    meta.frozenSinceISO = BeanCalendarDay.formatISO(epochDay: frozenDay)
                } else {
                    meta.frozenSinceISO = nil
                }
                if let rawAccumulated = try optExactInt64(item, "accumulatedFrozenDays") {
                    guard (0...Int64(maxAccumulatedFrozenDays)).contains(rawAccumulated) else {
                        throw BeanMetadataError.corruptedStore("Invalid accumulatedFrozenDays")
                    }
                    meta.accumulatedFrozenDays = Int(rawAccumulated)
                } else {
                    meta.accumulatedFrozenDays = 0
                }
            }
            if !meta.isEmpty { batchResult[batchId] = meta }
        }
        return Snapshot(beans: beanResult, batches: batchResult)
    }

    private static func verifyPayloadChecksum(_ root: [String: Any]) throws -> ([String: Any], [String: Any]) {
        guard Set(root.keys) == Set(["schema", "beans", "batches", "checksum"]) else {
            throw BeanMetadataError.corruptedStore("Unexpected root keys")
        }
        guard let beans = root["beans"] as? [String: Any],
              let batches = root["batches"] as? [String: Any],
              let storedChecksum = root["checksum"] as? String else {
            throw BeanMetadataError.corruptedStore("Invalid metadata structure")
        }
        let payload: [String: Any] = ["beans": beans, "batches": batches]
        let expectedChecksum = try CanonicalJSONChecksum.sha256Hex(payload)
        guard BeanInventoryStore.constantTimeEqual(Data(storedChecksum.utf8), Data(expectedChecksum.utf8)) else {
            throw BeanMetadataError.corruptedStore("Bean metadata checksum mismatch")
        }
        return (beans, batches)
    }

    private static func decodeBeanV2Fields(_ item: [String: Any]) throws -> BeanMetadata {
        let flavor = try optString(item, "flavorNotes").map { try normalizeFlavor($0) } ?? ""
        let displayName = try optString(item, "displayName").map { try normalizeDisplayName($0) } ?? ""
        let defaultCurveId = try optString(item, "defaultCurveId").map { try cleanSingleLine($0, maxChars: maxCurveIdChars, label: "Curve ID") } ?? ""
        let defaultDoseMg = try optExactInt64(item, "defaultDoseMg")
        if let dose = defaultDoseMg, !(1...maxDoseMg).contains(dose) {
            throw BeanMetadataError.corruptedStore("Invalid defaultDoseMg")
        }
        let lastGrind = try optString(item, "lastGrind").map { try cleanSingleLine($0, maxChars: maxGrindChars, label: "Grind setting") } ?? ""
        return BeanMetadata(
            flavorNotes: flavor,
            displayName: displayName,
            defaultCurveId: defaultCurveId,
            defaultDoseMg: defaultDoseMg,
            lastGrind: lastGrind
        )
    }

    private static func decodeBatchV2Fields(_ item: [String: Any]) throws -> BatchMetadata {
        let openedOn: String
        if let rawDate = try optString(item, "openedOn"), !rawDate.isEmpty {
            guard let day = BeanCalendarDay.parseISO(rawDate) else {
                throw BeanMetadataError.corruptedStore("Invalid openedOn date")
            }
            openedOn = BeanCalendarDay.formatISO(epochDay: day)
        } else {
            openedOn = ""
        }
        let openedOnCleared = (try optBool(item, "openedOnCleared") ?? false) && openedOn.isEmpty
        let archived = try optBool(item, "archived") ?? false
        return BatchMetadata(openedOn: openedOn, archived: archived, openedOnCleared: openedOnCleared)
    }

    private static func decodeUpdatedAt(_ item: [String: Any]) throws -> [String: Int64] {
        guard let raw = item["updatedAt"] else { return [:] }
        guard let obj = raw as? [String: Any] else {
            throw BeanMetadataError.corruptedStore("updatedAt must be an object")
        }
        var out: [String: Int64] = [:]
        out.reserveCapacity(obj.count)
        for (k, v) in obj {
            guard !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  k.utf16.count <= 64 else {
                throw BeanMetadataError.corruptedStore("Invalid updatedAt field key")
            }
            let ts = try requireExactInt64(v, label: "updatedAt.\(k)")
            guard ts >= 0 else {
                throw BeanMetadataError.corruptedStore("updatedAt value must be non-negative")
            }
            out[k] = ts
        }
        return out
    }

    private static func isValidId(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf16.count <= maxBeanIdChars
    }

    private static func optString(_ item: [String: Any], _ key: String) throws -> String? {
        guard let raw = item[key] else { return nil }
        guard let value = raw as? String else {
            throw BeanMetadataError.corruptedStore("\(key) must be text")
        }
        return value
    }

    private static func optExactInt64(_ item: [String: Any], _ key: String) throws -> Int64? {
        guard let raw = item[key] else { return nil }
        return try requireExactInt64(raw, label: key)
    }

    private static func optBool(_ item: [String: Any], _ key: String) throws -> Bool? {
        guard let raw = item[key] else { return nil }
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw BeanMetadataError.corruptedStore("\(key) must be boolean")
        }
        return number.boolValue
    }

    private static func requireExactInt64(_ raw: Any, label: String) throws -> Int64 {
        guard !(raw is NSDecimalNumber),
              let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number) else {
            throw BeanMetadataError.corruptedStore("\(label) must be integer")
        }
        if number.objCType.pointee == 0x51 /* 'Q' unsigned long long */ {
            guard let exact = Int64(exactly: number.uint64Value) else {
                throw BeanMetadataError.corruptedStore("\(label) exceeds Int64 range")
            }
            return exact
        }
        return number.int64Value
    }
}
