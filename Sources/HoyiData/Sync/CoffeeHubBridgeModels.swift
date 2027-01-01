import CryptoKit
import Foundation

// MARK: - CoffeeHub v1 Wire Specification Constants & Guards

/// Normative wire specification for cross-app `coffee-hub/v1/` synchronization
/// shared between OpenHOYI and BeanHub under a paid private-scope iCloud Ubiquity Container.
public enum CoffeeHubSyncSpec {
    public static let format = "coffee-hub-sync"
    public static let schemaVersion = 1

    public static let containerSubpath = "coffee-hub/v1"
    public static let openHoyiContainerSubpath = "openhoyi/v1"

    public static let manifestFileName = "manifest.json"
    public static let devicesDirectoryName = "devices"
    public static let brewsDirectoryName = "brews"
    public static let assetsDirectoryName = "assets"

    public static let beansFileName = "beans.json"
    public static let ledgerFileName = "ledger.json"
    public static let measurementsFileName = "measurements.json"
    public static let roastsFileName = "roasts.json"
    public static let brewOverlaysFileName = "brew_overlays.json"
    public static let aiProfilesFileName = "ai_profiles.json"

    public static let maxJsonFileBytes = 16_777_216
    public static let maxAssetImageBytes = 2_097_152
    public static let maxRoastAssetBytes = 4_194_304
    public static let maxDeviceDirectories = 64
    public static let maxBrewShards = 20_000
    public static let defaultDownloadTimeoutSeconds: TimeInterval = 8.0

    public static let builtInDeepSeekProfileId = "deepseek-official"
    public static let originAppOpenHoyi = "openhoyi"
    public static let originAppBeanHub = "beanhub"
    public static let originAppXBloom = "xbloom"

    public static let defaultCapabilities: [String] = [
        "beans",
        "ledger",
        "measurements",
        "roasts",
        "brews",
        "brew_overlays",
        "ai_profiles",
        "assets",
    ]

    public static let forbiddenSecretKeysLowercased: Set<String> = [
        "apikey",
        "api_key",
        "secret",
        "token",
        "authorization",
    ]

    private static let deviceIdRegex = try! NSRegularExpression(pattern: #"\A[a-z0-9][a-z0-9._-]{0,63}\z"#)
    private static let sha256Regex = try! NSRegularExpression(pattern: #"\A[a-f0-9]{64}\z"#)
    private static let profileIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{1,64}\z"#)
    private static let brewIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9._-]{1,128}\z"#)
    private static let leakedApiKeyRegex = try! NSRegularExpression(
        pattern: #"\b(?:sk-ant-[A-Za-z0-9_-]{12,}|sk-[A-Za-z0-9_-]{16,}|AIza[A-Za-z0-9_-]{20,})\b"#
    )

    public static func isValidDeviceId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\n"), !id.contains("\r") else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return deviceIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    /// Normalizes an OpenHOYI device ID (e.g. `dev-UUID` or custom ID) into a valid
    /// CoffeeHub v1 device ID (`^[a-z0-9][a-z0-9._-]{0,63}$`).
    public static func normalizedOpenHoyiDeviceId(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var filtered = ""
        filtered.reserveCapacity(min(64, lowered.count + 9))
        for ch in lowered {
            if ("a"..."z").contains(ch) || ("0"..."9").contains(ch) || ch == "." || ch == "_" || ch == "-" {
                filtered.append(ch)
            }
        }
        while let first = filtered.first, !(("a"..."z").contains(first) || ("0"..."9").contains(first)) {
            filtered.removeFirst()
        }
        if filtered.isEmpty {
            filtered = "openhoyi-\(UUID().uuidString.lowercased().prefix(12))"
        } else if !filtered.hasPrefix("openhoyi-") && !isValidDeviceId(filtered) {
            filtered = "openhoyi-\(filtered)"
        }
        if filtered.count > 64 {
            filtered = String(filtered.prefix(64))
        }
        return isValidDeviceId(filtered) ? filtered : "openhoyi-device"
    }

    public static func isValidSha256Hex(_ hex: String) -> Bool {
        guard hex.count == 64, !hex.contains("\n"), !hex.contains("\r") else { return false }
        let range = NSRange(hex.startIndex..<hex.endIndex, in: hex)
        return sha256Regex.firstMatch(in: hex, options: [], range: range) != nil
    }

    public static func isValidProfileId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\n"), !id.contains("\r") else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return profileIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func isValidBrewId(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != "..", !id.contains(".."),
              !id.contains("\n"), !id.contains("\r") else {
            return false
        }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return brewIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasSuffix("/"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for comp in components {
            let s = String(comp)
            if s.isEmpty || s == "." || s == ".." || s.contains("..") {
                return false
            }
        }
        return true
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func canonicalEncodedData<T: Encodable>(_ value: T, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func canonicalSha256Hex<T: Encodable>(_ value: T) -> String {
        guard let data = try? canonicalEncodedData(value, pretty: false) else {
            return ""
        }
        return sha256Hex(data)
    }

    /// Recursively checks raw JSON bytes for forbidden secret keys (`apiKey`, `api_key`, `secret`,
    /// `token`, `authorization`) or accidentally leaked API key strings.
    public static func containsForbiddenSecretMaterial(in jsonData: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData, options: []) else {
            return false
        }
        return inspectObjectForSecrets(obj)
    }

    private static func inspectObjectForSecrets(_ value: Any) -> Bool {
        if let dict = value as? [String: Any] {
            for (k, v) in dict {
                let lowered = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if forbiddenSecretKeysLowercased.contains(lowered) {
                    return true
                }
                if inspectObjectForSecrets(v) {
                    return true
                }
            }
            return false
        }
        if let array = value as? [Any] {
            return array.contains(where: inspectObjectForSecrets)
        }
        if let text = value as? String, !text.isEmpty {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if leakedApiKeyRegex.firstMatch(in: text, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }
}

// MARK: - Container Manifest (`coffee-hub/v1/manifest.json`)

public struct CoffeeHubManifest: Codable, Equatable, Sendable {
    public var capabilities: [String]
    public var format: String
    public var schemaVersion: Int
    public var updatedAtMs: Int64
    public var updatedByDeviceId: String

    public init(
        capabilities: [String] = CoffeeHubSyncSpec.defaultCapabilities,
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        updatedAtMs: Int64,
        updatedByDeviceId: String
    ) {
        self.capabilities = capabilities
        self.format = format
        self.schemaVersion = schemaVersion
        self.updatedAtMs = max(0, updatedAtMs)
        self.updatedByDeviceId = updatedByDeviceId
    }
}

// MARK: - BeanLot (`devices/<deviceId>/beans.json`)

public struct CoffeeHubBlendComponent: Codable, Equatable, Hashable, Sendable {
    public var origin: String
    public var estate: String
    public var process: String
    public var variety: String
    public var ratioPct: Double?

    public init(
        origin: String = "",
        estate: String = "",
        process: String = "",
        variety: String = "",
        ratioPct: Double? = nil
    ) {
        self.origin = origin
        self.estate = estate
        self.process = process
        self.variety = variety
        self.ratioPct = ratioPct
    }
}

public struct CoffeeHubAgingEvaluation: Codable, Equatable, Sendable {
    public let effectiveDays: Int
    public let phase: String

    public init(effectiveDays: Int, phase: String) {
        self.effectiveDays = max(0, effectiveDays)
        self.phase = phase
    }
}

public struct CoffeeHubBeanLot: Codable, Equatable, Sendable {
    public var id: String
    public var openHoyiBeanId: String?
    public var name: String
    public var roaster: String
    public var originCountry: String
    public var region: String
    public var farm: String
    public var process: String
    public var variety: String
    public var altitude: String
    public var blendComponents: [CoffeeHubBlendComponent]
    public var roastLevel: String
    public var roastDateISO: String?
    public var purchaseDateISO: String?
    public var openedDateISO: String?
    public var lotCode: String
    public var restDays: Int?
    public var peakDays: Int?
    public var storageStatus: String
    public var frozenSinceISO: String?
    public var accumulatedFrozenDays: Int
    public var brewStyle: String
    public var initialMassMg: Int64
    public var priceCents: Int64?
    public var currency: String
    public var flavorTags: [String]
    public var notes: String
    public var rating: Int?
    public var pinned: Bool
    public var photoAssetSha256s: [String]
    public var defaultDoseMg: Int64?
    public var lastGrind: String?
    public var defaultOpenHoyiCurveId: String?
    public var sourceKind: String
    public var greenBeanLotId: String?
    public var legacyBeanShelfId: String?
    public var fieldUpdatedAtMs: [String: Int64]
    public var createdAtMs: Int64
    public var deletedAtMs: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, openHoyiBeanId, name, roaster, originCountry, region, farm, process, variety, altitude
        case blendComponents, roastLevel, roastDateISO, purchaseDateISO, openedDateISO, lotCode
        case restDays, peakDays, storageStatus, frozenSinceISO, accumulatedFrozenDays, brewStyle
        case initialMassMg, priceCents, currency, flavorTags, notes, rating, pinned, photoAssetSha256s
        case defaultDoseMg, lastGrind, defaultOpenHoyiCurveId, sourceKind, greenBeanLotId
        case legacyBeanShelfId, fieldUpdatedAtMs, createdAtMs, deletedAtMs
    }

    public init(
        id: String,
        openHoyiBeanId: String? = nil,
        name: String,
        roaster: String = "",
        originCountry: String = "",
        region: String = "",
        farm: String = "",
        process: String = "",
        variety: String = "",
        altitude: String = "",
        blendComponents: [CoffeeHubBlendComponent] = [],
        roastLevel: String = "",
        roastDateISO: String? = nil,
        purchaseDateISO: String? = nil,
        openedDateISO: String? = nil,
        lotCode: String = "",
        restDays: Int? = nil,
        peakDays: Int? = nil,
        storageStatus: String = "STOCK",
        frozenSinceISO: String? = nil,
        accumulatedFrozenDays: Int = 0,
        brewStyle: String = "OMNI",
        initialMassMg: Int64,
        priceCents: Int64? = nil,
        currency: String = "CNY",
        flavorTags: [String] = [],
        notes: String = "",
        rating: Int? = nil,
        pinned: Bool = false,
        photoAssetSha256s: [String] = [],
        defaultDoseMg: Int64? = nil,
        lastGrind: String? = nil,
        defaultOpenHoyiCurveId: String? = nil,
        sourceKind: String = "PURCHASED",
        greenBeanLotId: String? = nil,
        legacyBeanShelfId: String? = nil,
        fieldUpdatedAtMs: [String: Int64] = [:],
        createdAtMs: Int64 = 0,
        deletedAtMs: Int64? = nil
    ) {
        self.id = id
        self.openHoyiBeanId = openHoyiBeanId
        self.name = name
        self.roaster = roaster
        self.originCountry = originCountry
        self.region = region
        self.farm = farm
        self.process = process
        self.variety = variety
        self.altitude = altitude
        self.blendComponents = blendComponents
        self.roastLevel = roastLevel
        self.roastDateISO = roastDateISO
        self.purchaseDateISO = purchaseDateISO
        self.openedDateISO = openedDateISO
        self.lotCode = lotCode
        self.restDays = restDays
        self.peakDays = peakDays
        self.storageStatus = storageStatus
        self.frozenSinceISO = frozenSinceISO
        self.accumulatedFrozenDays = max(0, accumulatedFrozenDays)
        self.brewStyle = brewStyle
        self.initialMassMg = initialMassMg
        self.priceCents = priceCents
        self.currency = currency
        self.flavorTags = flavorTags
        self.notes = notes
        self.rating = rating
        self.pinned = pinned
        self.photoAssetSha256s = photoAssetSha256s
        self.defaultDoseMg = defaultDoseMg
        self.lastGrind = lastGrind
        self.defaultOpenHoyiCurveId = defaultOpenHoyiCurveId
        self.sourceKind = sourceKind
        self.greenBeanLotId = greenBeanLotId
        self.legacyBeanShelfId = legacyBeanShelfId
        self.fieldUpdatedAtMs = fieldUpdatedAtMs
        self.createdAtMs = max(0, createdAtMs)
        self.deletedAtMs = deletedAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            openHoyiBeanId: try c.decodeIfPresent(String.self, forKey: .openHoyiBeanId),
            name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
            roaster: try c.decodeIfPresent(String.self, forKey: .roaster) ?? "",
            originCountry: try c.decodeIfPresent(String.self, forKey: .originCountry) ?? "",
            region: try c.decodeIfPresent(String.self, forKey: .region) ?? "",
            farm: try c.decodeIfPresent(String.self, forKey: .farm) ?? "",
            process: try c.decodeIfPresent(String.self, forKey: .process) ?? "",
            variety: try c.decodeIfPresent(String.self, forKey: .variety) ?? "",
            altitude: try c.decodeIfPresent(String.self, forKey: .altitude) ?? "",
            blendComponents: try c.decodeIfPresent([CoffeeHubBlendComponent].self, forKey: .blendComponents) ?? [],
            roastLevel: try c.decodeIfPresent(String.self, forKey: .roastLevel) ?? "",
            roastDateISO: try c.decodeIfPresent(String.self, forKey: .roastDateISO),
            purchaseDateISO: try c.decodeIfPresent(String.self, forKey: .purchaseDateISO),
            openedDateISO: try c.decodeIfPresent(String.self, forKey: .openedDateISO),
            lotCode: try c.decodeIfPresent(String.self, forKey: .lotCode) ?? "",
            restDays: try c.decodeIfPresent(Int.self, forKey: .restDays),
            peakDays: try c.decodeIfPresent(Int.self, forKey: .peakDays),
            storageStatus: try c.decodeIfPresent(String.self, forKey: .storageStatus) ?? "STOCK",
            frozenSinceISO: try c.decodeIfPresent(String.self, forKey: .frozenSinceISO),
            accumulatedFrozenDays: try c.decodeIfPresent(Int.self, forKey: .accumulatedFrozenDays) ?? 0,
            brewStyle: try c.decodeIfPresent(String.self, forKey: .brewStyle) ?? "OMNI",
            initialMassMg: try c.decodeIfPresent(Int64.self, forKey: .initialMassMg) ?? 0,
            priceCents: try c.decodeIfPresent(Int64.self, forKey: .priceCents),
            currency: try c.decodeIfPresent(String.self, forKey: .currency) ?? "CNY",
            flavorTags: try c.decodeIfPresent([String].self, forKey: .flavorTags) ?? [],
            notes: try c.decodeIfPresent(String.self, forKey: .notes) ?? "",
            rating: try c.decodeIfPresent(Int.self, forKey: .rating),
            pinned: try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false,
            photoAssetSha256s: try c.decodeIfPresent([String].self, forKey: .photoAssetSha256s) ?? [],
            defaultDoseMg: try c.decodeIfPresent(Int64.self, forKey: .defaultDoseMg),
            lastGrind: try c.decodeIfPresent(String.self, forKey: .lastGrind),
            defaultOpenHoyiCurveId: try c.decodeIfPresent(String.self, forKey: .defaultOpenHoyiCurveId),
            sourceKind: try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? "PURCHASED",
            greenBeanLotId: try c.decodeIfPresent(String.self, forKey: .greenBeanLotId),
            legacyBeanShelfId: try c.decodeIfPresent(String.self, forKey: .legacyBeanShelfId),
            fieldUpdatedAtMs: try c.decodeIfPresent([String: Int64].self, forKey: .fieldUpdatedAtMs) ?? [:],
            createdAtMs: try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0,
            deletedAtMs: try c.decodeIfPresent(Int64.self, forKey: .deletedAtMs)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(openHoyiBeanId, forKey: .openHoyiBeanId)
        try c.encode(name, forKey: .name)
        try c.encode(roaster, forKey: .roaster)
        try c.encode(originCountry, forKey: .originCountry)
        try c.encode(region, forKey: .region)
        try c.encode(farm, forKey: .farm)
        try c.encode(process, forKey: .process)
        try c.encode(variety, forKey: .variety)
        try c.encode(altitude, forKey: .altitude)
        try c.encode(blendComponents, forKey: .blendComponents)
        try c.encode(roastLevel, forKey: .roastLevel)
        try c.encode(roastDateISO, forKey: .roastDateISO)
        try c.encode(purchaseDateISO, forKey: .purchaseDateISO)
        try c.encode(openedDateISO, forKey: .openedDateISO)
        try c.encode(lotCode, forKey: .lotCode)
        try c.encode(restDays, forKey: .restDays)
        try c.encode(peakDays, forKey: .peakDays)
        try c.encode(storageStatus, forKey: .storageStatus)
        try c.encode(frozenSinceISO, forKey: .frozenSinceISO)
        try c.encode(accumulatedFrozenDays, forKey: .accumulatedFrozenDays)
        try c.encode(brewStyle, forKey: .brewStyle)
        try c.encode(initialMassMg, forKey: .initialMassMg)
        try c.encode(priceCents, forKey: .priceCents)
        try c.encode(currency, forKey: .currency)
        try c.encode(flavorTags, forKey: .flavorTags)
        try c.encode(notes, forKey: .notes)
        try c.encode(rating, forKey: .rating)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(photoAssetSha256s, forKey: .photoAssetSha256s)
        try c.encode(defaultDoseMg, forKey: .defaultDoseMg)
        try c.encode(lastGrind, forKey: .lastGrind)
        try c.encode(defaultOpenHoyiCurveId, forKey: .defaultOpenHoyiCurveId)
        try c.encode(sourceKind, forKey: .sourceKind)
        try c.encode(greenBeanLotId, forKey: .greenBeanLotId)
        try c.encode(legacyBeanShelfId, forKey: .legacyBeanShelfId)
        try c.encode(fieldUpdatedAtMs, forKey: .fieldUpdatedAtMs)
        try c.encode(createdAtMs, forKey: .createdAtMs)
        try c.encode(deletedAtMs, forKey: .deletedAtMs)
    }

    /// Evaluates the CoffeeHub v1 freeze-paused aging formula on calendar date `onDayISO`:
    /// - `effectiveDays = max(0, daysBetween(roastDateISO, frozenSinceISO ?? onDayISO) - accumulatedFrozenDays)`
    /// - `effectiveDays < restDays` => `"resting"`
    /// - `restDays <= effectiveDays <= restDays + peakDays` => `"peak"`
    /// - `> restDays + peakDays` => `"decline"`
    public func evaluateAging(onDayISO: String) -> CoffeeHubAgingEvaluation? {
        guard let roastISO = roastDateISO,
              let roastDay = BeanCalendarDay.parseISO(roastISO),
              let todayDay = BeanCalendarDay.parseISO(onDayISO) else {
            return nil
        }
        guard let effectiveDays = BeanMetadataStore.effectiveAgingDays(
            roastEpochDay: roastDay,
            storageStatus: storageStatus,
            frozenSinceISO: frozenSinceISO,
            accumulatedFrozenDays: accumulatedFrozenDays,
            todayEpochDay: todayDay
        ) else {
            return nil
        }
        let rest = max(0, restDays ?? 0)
        if let restDays, restDays > 0, effectiveDays < restDays {
            return CoffeeHubAgingEvaluation(effectiveDays: effectiveDays, phase: "resting")
        }
        if let peakDays, peakDays > 0 {
            let peakEnd = rest + peakDays
            if effectiveDays <= peakEnd {
                return CoffeeHubAgingEvaluation(effectiveDays: effectiveDays, phase: "peak")
            }
            return CoffeeHubAgingEvaluation(effectiveDays: effectiveDays, phase: "decline")
        }
        return CoffeeHubAgingEvaluation(effectiveDays: effectiveDays, phase: "unknown")
    }
}

public struct CoffeeHubBeansDeviceDocument: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var deviceId: String
    public var updatedAtMs: Int64
    public var lots: [CoffeeHubBeanLot]

    public init(
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        lots: [CoffeeHubBeanLot]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.lots = lots
    }
}

// MARK: - BeanLabMeasurement (`devices/<deviceId>/measurements.json`)

public struct CoffeeHubBeanLabMeasurement: Codable, Equatable, Sendable {
    public var id: String
    public var beanLotId: String
    public var measuredAtMs: Int64
    public var deviceModel: String
    public var captureSource: String
    public var wholeBeanAgtron: Double?
    public var groundAgtron: Double?
    public var moisturePct: Double?
    public var densityGramsPerLiter: Double?
    public var waterActivity: Double?
    public var ambientTempC: Double?
    public var ambientHumidityPct: Double?
    public var altitudeMeters: Double?
    public var photoAssetSha256: String?
    public var notes: String
    public var updatedAtMs: Int64
    public var deletedAtMs: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, beanLotId, measuredAtMs, deviceModel, captureSource, wholeBeanAgtron, groundAgtron
        case moisturePct, densityGramsPerLiter, waterActivity, ambientTempC, ambientHumidityPct
        case altitudeMeters, photoAssetSha256, notes, updatedAtMs, deletedAtMs
    }

    public init(
        id: String,
        beanLotId: String,
        measuredAtMs: Int64,
        deviceModel: String = "LEBREW RoastSee Fusion",
        captureSource: String = "manual",
        wholeBeanAgtron: Double? = nil,
        groundAgtron: Double? = nil,
        moisturePct: Double? = nil,
        densityGramsPerLiter: Double? = nil,
        waterActivity: Double? = nil,
        ambientTempC: Double? = nil,
        ambientHumidityPct: Double? = nil,
        altitudeMeters: Double? = nil,
        photoAssetSha256: String? = nil,
        notes: String = "",
        updatedAtMs: Int64,
        deletedAtMs: Int64? = nil
    ) {
        self.id = id
        self.beanLotId = beanLotId
        self.measuredAtMs = max(0, measuredAtMs)
        self.deviceModel = deviceModel
        self.captureSource = captureSource
        self.wholeBeanAgtron = wholeBeanAgtron
        self.groundAgtron = groundAgtron
        self.moisturePct = moisturePct
        self.densityGramsPerLiter = densityGramsPerLiter
        self.waterActivity = waterActivity
        self.ambientTempC = ambientTempC
        self.ambientHumidityPct = ambientHumidityPct
        self.altitudeMeters = altitudeMeters
        self.photoAssetSha256 = photoAssetSha256
        self.notes = notes
        self.updatedAtMs = max(0, updatedAtMs)
        self.deletedAtMs = deletedAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            beanLotId: try c.decode(String.self, forKey: .beanLotId),
            measuredAtMs: try c.decode(Int64.self, forKey: .measuredAtMs),
            deviceModel: try c.decodeIfPresent(String.self, forKey: .deviceModel) ?? "LEBREW RoastSee Fusion",
            captureSource: try c.decodeIfPresent(String.self, forKey: .captureSource) ?? "manual",
            wholeBeanAgtron: try c.decodeIfPresent(Double.self, forKey: .wholeBeanAgtron),
            groundAgtron: try c.decodeIfPresent(Double.self, forKey: .groundAgtron),
            moisturePct: try c.decodeIfPresent(Double.self, forKey: .moisturePct),
            densityGramsPerLiter: try c.decodeIfPresent(Double.self, forKey: .densityGramsPerLiter),
            waterActivity: try c.decodeIfPresent(Double.self, forKey: .waterActivity),
            ambientTempC: try c.decodeIfPresent(Double.self, forKey: .ambientTempC),
            ambientHumidityPct: try c.decodeIfPresent(Double.self, forKey: .ambientHumidityPct),
            altitudeMeters: try c.decodeIfPresent(Double.self, forKey: .altitudeMeters),
            photoAssetSha256: try c.decodeIfPresent(String.self, forKey: .photoAssetSha256),
            notes: try c.decodeIfPresent(String.self, forKey: .notes) ?? "",
            updatedAtMs: try c.decode(Int64.self, forKey: .updatedAtMs),
            deletedAtMs: try c.decodeIfPresent(Int64.self, forKey: .deletedAtMs)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(beanLotId, forKey: .beanLotId)
        try c.encode(measuredAtMs, forKey: .measuredAtMs)
        try c.encode(deviceModel, forKey: .deviceModel)
        try c.encode(captureSource, forKey: .captureSource)
        try c.encode(wholeBeanAgtron, forKey: .wholeBeanAgtron)
        try c.encode(groundAgtron, forKey: .groundAgtron)
        try c.encode(moisturePct, forKey: .moisturePct)
        try c.encode(densityGramsPerLiter, forKey: .densityGramsPerLiter)
        try c.encode(waterActivity, forKey: .waterActivity)
        try c.encode(ambientTempC, forKey: .ambientTempC)
        try c.encode(ambientHumidityPct, forKey: .ambientHumidityPct)
        try c.encode(altitudeMeters, forKey: .altitudeMeters)
        try c.encode(photoAssetSha256, forKey: .photoAssetSha256)
        try c.encode(notes, forKey: .notes)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
        try c.encode(deletedAtMs, forKey: .deletedAtMs)
    }

    /// Derived RoastSee color spread: `groundAgtron - wholeBeanAgtron`.
    public var deltaAgtron: Double? {
        guard let ground = groundAgtron, ground.isFinite,
              let whole = wholeBeanAgtron, whole.isFinite else {
            return nil
        }
        return ground - whole
    }

    /// OpenHOYI compatibility integer Agtron (`Int(round(groundAgtron ?? wholeBeanAgtron))`).
    public var openHoyiCompatAgtron: Int? {
        guard let raw = groundAgtron ?? wholeBeanAgtron, raw.isFinite else {
            return nil
        }
        let rounded = Int(raw.rounded())
        guard (1...BeanMetadataStore.maxAgtron).contains(rounded) else { return nil }
        return rounded
    }
}

public struct CoffeeHubMeasurementsDeviceDocument: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var deviceId: String
    public var updatedAtMs: Int64
    public var measurements: [CoffeeHubBeanLabMeasurement]

    public init(
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        measurements: [CoffeeHubBeanLabMeasurement]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.measurements = measurements
    }
}

// MARK: - RoastRecord (`devices/<deviceId>/roasts.json`)

public struct CoffeeHubRoastRecord: Codable, Equatable, Sendable {
    public var id: String
    public var beanLotId: String
    public var greenBeanLotId: String?
    public var roasterModel: String
    public var profileName: String
    public var roastedAtMs: Int64
    public var greenWeightMg: Int64?
    public var roastedWeightMg: Int64?
    public var totalDurationSec: Int?
    public var firstCrackSec: Int?
    public var developmentTimeSec: Int?
    public var dropTempC: Double?
    public var ambientTempC: Double?
    public var ambientHumidityPct: Double?
    public var curveAssetSha256: String?
    public var notes: String
    public var updatedAtMs: Int64
    public var deletedAtMs: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, beanLotId, greenBeanLotId, roasterModel, profileName, roastedAtMs
        case greenWeightMg, roastedWeightMg, totalDurationSec, firstCrackSec, developmentTimeSec
        case dropTempC, ambientTempC, ambientHumidityPct, curveAssetSha256, notes
        case updatedAtMs, deletedAtMs
    }

    public init(
        id: String,
        beanLotId: String,
        greenBeanLotId: String? = nil,
        roasterModel: String = "Kaffelogic Nano 7",
        profileName: String = "",
        roastedAtMs: Int64,
        greenWeightMg: Int64? = nil,
        roastedWeightMg: Int64? = nil,
        totalDurationSec: Int? = nil,
        firstCrackSec: Int? = nil,
        developmentTimeSec: Int? = nil,
        dropTempC: Double? = nil,
        ambientTempC: Double? = nil,
        ambientHumidityPct: Double? = nil,
        curveAssetSha256: String? = nil,
        notes: String = "",
        updatedAtMs: Int64,
        deletedAtMs: Int64? = nil
    ) {
        self.id = id
        self.beanLotId = beanLotId
        self.greenBeanLotId = greenBeanLotId
        self.roasterModel = roasterModel
        self.profileName = profileName
        self.roastedAtMs = max(0, roastedAtMs)
        self.greenWeightMg = greenWeightMg
        self.roastedWeightMg = roastedWeightMg
        self.totalDurationSec = totalDurationSec
        self.firstCrackSec = firstCrackSec
        self.developmentTimeSec = developmentTimeSec
        self.dropTempC = dropTempC
        self.ambientTempC = ambientTempC
        self.ambientHumidityPct = ambientHumidityPct
        self.curveAssetSha256 = curveAssetSha256
        self.notes = notes
        self.updatedAtMs = max(0, updatedAtMs)
        self.deletedAtMs = deletedAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            beanLotId: try c.decode(String.self, forKey: .beanLotId),
            greenBeanLotId: try c.decodeIfPresent(String.self, forKey: .greenBeanLotId),
            roasterModel: try c.decodeIfPresent(String.self, forKey: .roasterModel) ?? "Kaffelogic Nano 7",
            profileName: try c.decodeIfPresent(String.self, forKey: .profileName) ?? "",
            roastedAtMs: try c.decode(Int64.self, forKey: .roastedAtMs),
            greenWeightMg: try c.decodeIfPresent(Int64.self, forKey: .greenWeightMg),
            roastedWeightMg: try c.decodeIfPresent(Int64.self, forKey: .roastedWeightMg),
            totalDurationSec: try c.decodeIfPresent(Int.self, forKey: .totalDurationSec),
            firstCrackSec: try c.decodeIfPresent(Int.self, forKey: .firstCrackSec),
            developmentTimeSec: try c.decodeIfPresent(Int.self, forKey: .developmentTimeSec),
            dropTempC: try c.decodeIfPresent(Double.self, forKey: .dropTempC),
            ambientTempC: try c.decodeIfPresent(Double.self, forKey: .ambientTempC),
            ambientHumidityPct: try c.decodeIfPresent(Double.self, forKey: .ambientHumidityPct),
            curveAssetSha256: try c.decodeIfPresent(String.self, forKey: .curveAssetSha256),
            notes: try c.decodeIfPresent(String.self, forKey: .notes) ?? "",
            updatedAtMs: try c.decode(Int64.self, forKey: .updatedAtMs),
            deletedAtMs: try c.decodeIfPresent(Int64.self, forKey: .deletedAtMs)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(beanLotId, forKey: .beanLotId)
        try c.encode(greenBeanLotId, forKey: .greenBeanLotId)
        try c.encode(roasterModel, forKey: .roasterModel)
        try c.encode(profileName, forKey: .profileName)
        try c.encode(roastedAtMs, forKey: .roastedAtMs)
        try c.encode(greenWeightMg, forKey: .greenWeightMg)
        try c.encode(roastedWeightMg, forKey: .roastedWeightMg)
        try c.encode(totalDurationSec, forKey: .totalDurationSec)
        try c.encode(firstCrackSec, forKey: .firstCrackSec)
        try c.encode(developmentTimeSec, forKey: .developmentTimeSec)
        try c.encode(dropTempC, forKey: .dropTempC)
        try c.encode(ambientTempC, forKey: .ambientTempC)
        try c.encode(ambientHumidityPct, forKey: .ambientHumidityPct)
        try c.encode(curveAssetSha256, forKey: .curveAssetSha256)
        try c.encode(notes, forKey: .notes)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
        try c.encode(deletedAtMs, forKey: .deletedAtMs)
    }

    /// Derived weight-loss percentage: `(greenWeightMg - roastedWeightMg) / greenWeightMg * 100`.
    public var weightLossPct: Double? {
        guard let green = greenWeightMg, green > 0,
              let roasted = roastedWeightMg, roasted >= 0 else {
            return nil
        }
        return Double(green - roasted) / Double(green) * 100.0
    }

    /// Derived Development Time Ratio (DTR%): `developmentTimeSec / totalDurationSec * 100`.
    public var dtrPct: Double? {
        guard let dev = developmentTimeSec, dev >= 0,
              let total = totalDurationSec, total > 0 else {
            return nil
        }
        return Double(dev) / Double(total) * 100.0
    }
}

public struct CoffeeHubRoastsDeviceDocument: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var deviceId: String
    public var updatedAtMs: Int64
    public var roasts: [CoffeeHubRoastRecord]

    public init(
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        roasts: [CoffeeHubRoastRecord]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.roasts = roasts
    }
}

// MARK: - InventoryLedgerEvent (`devices/<deviceId>/ledger.json`)

public struct CoffeeHubInventoryLedgerEvent: Codable, Equatable, Sendable {
    public var eventId: String
    public var beanLotId: String
    public var deltaMg: Int64
    public var kind: String
    public var occurredAtMs: Int64
    public var originApp: String
    public var relatedBrewId: String?
    public var note: String?

    public init(
        eventId: String,
        beanLotId: String,
        deltaMg: Int64,
        kind: String,
        occurredAtMs: Int64,
        originApp: String,
        relatedBrewId: String? = nil,
        note: String? = nil
    ) {
        self.eventId = eventId
        self.beanLotId = beanLotId
        self.deltaMg = deltaMg
        self.kind = kind
        self.occurredAtMs = max(0, occurredAtMs)
        self.originApp = originApp
        self.relatedBrewId = relatedBrewId
        self.note = note
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(eventId, forKey: .eventId)
        try c.encode(beanLotId, forKey: .beanLotId)
        try c.encode(deltaMg, forKey: .deltaMg)
        try c.encode(kind, forKey: .kind)
        try c.encode(occurredAtMs, forKey: .occurredAtMs)
        try c.encode(originApp, forKey: .originApp)
        try c.encode(relatedBrewId, forKey: .relatedBrewId)
        try c.encode(note, forKey: .note)
    }
}

public struct CoffeeHubLedgerDeviceDocument: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var deviceId: String
    public var updatedAtMs: Int64
    public var events: [CoffeeHubInventoryLedgerEvent]

    public init(
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        events: [CoffeeHubInventoryLedgerEvent]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.events = events
    }
}

// MARK: - Immutable BrewRecord (`brews/<brewId>.json`) + Mutable BrewOverlay (`brew_overlays.json`)

public struct CoffeeHubOpenHoyiBrewSummary: Codable, Equatable, Sendable {
    public var shotId: String
    public var slotLabel: String?
    public var stopReason: String?
    public var peakPressureBar: Double?
    public var peakFlowMlPerSec: Double?
    public var firstDropSec: Double?
    public var puckDiagnosticTags: [String]

    private enum CodingKeys: String, CodingKey {
        case shotId, slotLabel, stopReason, peakPressureBar, peakFlowMlPerSec, firstDropSec, puckDiagnosticTags
    }

    public init(
        shotId: String,
        slotLabel: String? = nil,
        stopReason: String? = nil,
        peakPressureBar: Double? = nil,
        peakFlowMlPerSec: Double? = nil,
        firstDropSec: Double? = nil,
        puckDiagnosticTags: [String] = []
    ) {
        self.shotId = shotId
        self.slotLabel = slotLabel
        self.stopReason = stopReason
        self.peakPressureBar = peakPressureBar
        self.peakFlowMlPerSec = peakFlowMlPerSec
        self.firstDropSec = firstDropSec
        self.puckDiagnosticTags = puckDiagnosticTags
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            shotId: try c.decode(String.self, forKey: .shotId),
            slotLabel: try c.decodeIfPresent(String.self, forKey: .slotLabel),
            stopReason: try c.decodeIfPresent(String.self, forKey: .stopReason),
            peakPressureBar: try c.decodeIfPresent(Double.self, forKey: .peakPressureBar),
            peakFlowMlPerSec: try c.decodeIfPresent(Double.self, forKey: .peakFlowMlPerSec),
            firstDropSec: try c.decodeIfPresent(Double.self, forKey: .firstDropSec),
            puckDiagnosticTags: try c.decodeIfPresent([String].self, forKey: .puckDiagnosticTags) ?? []
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shotId, forKey: .shotId)
        try c.encode(slotLabel, forKey: .slotLabel)
        try c.encode(stopReason, forKey: .stopReason)
        try c.encode(peakPressureBar, forKey: .peakPressureBar)
        try c.encode(peakFlowMlPerSec, forKey: .peakFlowMlPerSec)
        try c.encode(firstDropSec, forKey: .firstDropSec)
        try c.encode(puckDiagnosticTags, forKey: .puckDiagnosticTags)
    }
}

public struct CoffeeHubXBloomBrewSummary: Codable, Equatable, Sendable {
    public var recipeId: String?
    public var recipeName: String?
    public var podType: String?
    public var grindSize: String?
    public var pourStepsCount: Int?

    public init(
        recipeId: String? = nil,
        recipeName: String? = nil,
        podType: String? = nil,
        grindSize: String? = nil,
        pourStepsCount: Int? = nil
    ) {
        self.recipeId = recipeId
        self.recipeName = recipeName
        self.podType = podType
        self.grindSize = grindSize
        self.pourStepsCount = pourStepsCount
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.recipeId = try c.decodeIfPresent(String.self, forKey: .recipeId)
        self.recipeName = try c.decodeIfPresent(String.self, forKey: .recipeName)
        self.podType = try c.decodeIfPresent(String.self, forKey: .podType)
        if let str = try? c.decodeIfPresent(String.self, forKey: .grindSize) {
            self.grindSize = str
        } else if let num = try? c.decodeIfPresent(Double.self, forKey: .grindSize) {
            self.grindSize = String(num)
        } else {
            self.grindSize = nil
        }
        self.pourStepsCount = try c.decodeIfPresent(Int.self, forKey: .pourStepsCount)
    }
}

public struct CoffeeHubBrewRecord: Codable, Equatable, Sendable {
    public var brewId: String
    public var originApp: String
    public var brewMethod: String
    public var initialBeanLotId: String?
    public var beanNameSnapshot: String
    public var startedAtMs: Int64
    public var durationMs: Int64?
    public var initialDoseMg: Int64?
    public var initialYieldMg: Int64?
    public var waterTempC: Double?
    public var initialGrindSetting: String?
    public var recipeOrCurveName: String?
    public var openHoyiSummary: CoffeeHubOpenHoyiBrewSummary?
    public var xBloomSummary: CoffeeHubXBloomBrewSummary?

    public init(
        brewId: String,
        originApp: String,
        brewMethod: String,
        initialBeanLotId: String? = nil,
        beanNameSnapshot: String = "",
        startedAtMs: Int64,
        durationMs: Int64? = nil,
        initialDoseMg: Int64? = nil,
        initialYieldMg: Int64? = nil,
        waterTempC: Double? = nil,
        initialGrindSetting: String? = nil,
        recipeOrCurveName: String? = nil,
        openHoyiSummary: CoffeeHubOpenHoyiBrewSummary? = nil,
        xBloomSummary: CoffeeHubXBloomBrewSummary? = nil
    ) {
        self.brewId = brewId
        self.originApp = originApp
        self.brewMethod = brewMethod
        self.initialBeanLotId = initialBeanLotId
        self.beanNameSnapshot = beanNameSnapshot
        self.startedAtMs = max(0, startedAtMs)
        self.durationMs = durationMs
        self.initialDoseMg = initialDoseMg
        self.initialYieldMg = initialYieldMg
        self.waterTempC = waterTempC
        self.initialGrindSetting = initialGrindSetting
        self.recipeOrCurveName = recipeOrCurveName
        self.openHoyiSummary = openHoyiSummary
        self.xBloomSummary = xBloomSummary
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(brewId, forKey: .brewId)
        try c.encode(originApp, forKey: .originApp)
        try c.encode(brewMethod, forKey: .brewMethod)
        try c.encode(initialBeanLotId, forKey: .initialBeanLotId)
        try c.encode(beanNameSnapshot, forKey: .beanNameSnapshot)
        try c.encode(startedAtMs, forKey: .startedAtMs)
        try c.encode(durationMs, forKey: .durationMs)
        try c.encode(initialDoseMg, forKey: .initialDoseMg)
        try c.encode(initialYieldMg, forKey: .initialYieldMg)
        try c.encode(waterTempC, forKey: .waterTempC)
        try c.encode(initialGrindSetting, forKey: .initialGrindSetting)
        try c.encode(recipeOrCurveName, forKey: .recipeOrCurveName)
        try c.encode(openHoyiSummary, forKey: .openHoyiSummary)
        try c.encode(xBloomSummary, forKey: .xBloomSummary)
    }
}

public struct CoffeeHubBrewOverlay: Codable, Equatable, Sendable {
    public var brewId: String
    public var aiShortReview: String?
    public var beanLotIdOverride: String?
    public var doseMgOverride: Int64?
    public var yieldMgOverride: Int64?
    public var grindSettingOverride: String?
    public var waterTempCOverride: Double?
    public var rating: Int?
    public var tasteNotes: String?
    public var nextAdjustment: String?
    public var curveExpectation: String?
    public var brewDeletedAtMs: Int64?
    public var fieldUpdatedAtMs: [String: Int64]

    private enum CodingKeys: String, CodingKey {
        case brewId, aiShortReview, beanLotIdOverride, doseMgOverride, yieldMgOverride
        case grindSettingOverride, waterTempCOverride, rating, tasteNotes, nextAdjustment
        case curveExpectation, brewDeletedAtMs, fieldUpdatedAtMs
    }

    public init(
        brewId: String,
        aiShortReview: String? = nil,
        beanLotIdOverride: String? = nil,
        doseMgOverride: Int64? = nil,
        yieldMgOverride: Int64? = nil,
        grindSettingOverride: String? = nil,
        waterTempCOverride: Double? = nil,
        rating: Int? = nil,
        tasteNotes: String? = nil,
        nextAdjustment: String? = nil,
        curveExpectation: String? = nil,
        brewDeletedAtMs: Int64? = nil,
        fieldUpdatedAtMs: [String: Int64] = [:]
    ) {
        self.brewId = brewId
        self.aiShortReview = aiShortReview
        self.beanLotIdOverride = beanLotIdOverride
        self.doseMgOverride = doseMgOverride
        self.yieldMgOverride = yieldMgOverride
        self.grindSettingOverride = grindSettingOverride
        self.waterTempCOverride = waterTempCOverride
        self.rating = rating
        self.tasteNotes = tasteNotes
        self.nextAdjustment = nextAdjustment
        self.curveExpectation = curveExpectation
        self.brewDeletedAtMs = brewDeletedAtMs
        self.fieldUpdatedAtMs = fieldUpdatedAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            brewId: try c.decode(String.self, forKey: .brewId),
            aiShortReview: try c.decodeIfPresent(String.self, forKey: .aiShortReview),
            beanLotIdOverride: try c.decodeIfPresent(String.self, forKey: .beanLotIdOverride),
            doseMgOverride: try c.decodeIfPresent(Int64.self, forKey: .doseMgOverride),
            yieldMgOverride: try c.decodeIfPresent(Int64.self, forKey: .yieldMgOverride),
            grindSettingOverride: try c.decodeIfPresent(String.self, forKey: .grindSettingOverride),
            waterTempCOverride: try c.decodeIfPresent(Double.self, forKey: .waterTempCOverride),
            rating: try c.decodeIfPresent(Int.self, forKey: .rating),
            tasteNotes: try c.decodeIfPresent(String.self, forKey: .tasteNotes),
            nextAdjustment: try c.decodeIfPresent(String.self, forKey: .nextAdjustment),
            curveExpectation: try c.decodeIfPresent(String.self, forKey: .curveExpectation),
            brewDeletedAtMs: try c.decodeIfPresent(Int64.self, forKey: .brewDeletedAtMs),
            fieldUpdatedAtMs: try c.decodeIfPresent([String: Int64].self, forKey: .fieldUpdatedAtMs) ?? [:]
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(brewId, forKey: .brewId)
        try c.encode(aiShortReview, forKey: .aiShortReview)
        try c.encode(beanLotIdOverride, forKey: .beanLotIdOverride)
        try c.encode(doseMgOverride, forKey: .doseMgOverride)
        try c.encode(yieldMgOverride, forKey: .yieldMgOverride)
        try c.encode(grindSettingOverride, forKey: .grindSettingOverride)
        try c.encode(waterTempCOverride, forKey: .waterTempCOverride)
        try c.encode(rating, forKey: .rating)
        try c.encode(tasteNotes, forKey: .tasteNotes)
        try c.encode(nextAdjustment, forKey: .nextAdjustment)
        try c.encode(curveExpectation, forKey: .curveExpectation)
        try c.encode(brewDeletedAtMs, forKey: .brewDeletedAtMs)
        try c.encode(fieldUpdatedAtMs, forKey: .fieldUpdatedAtMs)
    }
}

public struct CoffeeHubBrewOverlaysDeviceDocument: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var deviceId: String
    public var updatedAtMs: Int64
    public var overlays: [CoffeeHubBrewOverlay]

    public init(
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        overlays: [CoffeeHubBrewOverlay]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.overlays = overlays
    }
}

// MARK: - Non-Sensitive SharedAiProviderProfile (`devices/<deviceId>/ai_profiles.json`)

/// Strictly non-sensitive AI provider profile metadata shared via `coffee-hub/v1/`.
/// Contains ZERO API keys, tokens, or secrets.
public struct CoffeeHubSharedAiProviderProfile: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var protocolKind: String
    public var baseURL: String?
    public var modelId: String
    public var supportsVision: Bool
    public var supportsReasoningEffort: Bool
    public var allowLocalNetworkHTTP: Bool
    public var contextWindowTokens: Int
    public var documentExtractionMode: String
    public var isBuiltInDefault: Bool
    public var preferredForBeanCapture: Bool
    public var keyRevision: String
    public var keyUpdatedAtMs: Int64
    public var updatedAtMs: Int64
    public var deletedAtMs: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, name, protocolKind, baseURL, modelId, supportsVision, supportsReasoningEffort
        case allowLocalNetworkHTTP, contextWindowTokens, documentExtractionMode, isBuiltInDefault
        case preferredForBeanCapture, keyRevision, keyUpdatedAtMs, updatedAtMs, deletedAtMs
    }

    public init(
        id: String,
        name: String,
        protocolKind: String,
        baseURL: String? = nil,
        modelId: String,
        supportsVision: Bool = false,
        supportsReasoningEffort: Bool = false,
        allowLocalNetworkHTTP: Bool = false,
        contextWindowTokens: Int = 128_000,
        documentExtractionMode: String = "local_offline",
        isBuiltInDefault: Bool = false,
        preferredForBeanCapture: Bool = false,
        keyRevision: String = "",
        keyUpdatedAtMs: Int64 = 0,
        updatedAtMs: Int64 = 0,
        deletedAtMs: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.protocolKind = protocolKind
        self.baseURL = baseURL
        self.modelId = modelId
        self.supportsVision = supportsVision
        self.supportsReasoningEffort = supportsReasoningEffort
        self.allowLocalNetworkHTTP = allowLocalNetworkHTTP
        self.contextWindowTokens = contextWindowTokens
        self.documentExtractionMode = documentExtractionMode
        self.isBuiltInDefault = isBuiltInDefault || id == CoffeeHubSyncSpec.builtInDeepSeekProfileId
        self.preferredForBeanCapture = preferredForBeanCapture
        self.keyRevision = keyRevision
        self.keyUpdatedAtMs = max(0, keyUpdatedAtMs)
        self.updatedAtMs = max(0, updatedAtMs)
        self.deletedAtMs = self.isBuiltInDefault ? nil : deletedAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            protocolKind: try c.decode(String.self, forKey: .protocolKind),
            baseURL: try c.decodeIfPresent(String.self, forKey: .baseURL),
            modelId: try c.decode(String.self, forKey: .modelId),
            supportsVision: try c.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? false,
            supportsReasoningEffort: try c.decodeIfPresent(Bool.self, forKey: .supportsReasoningEffort) ?? false,
            allowLocalNetworkHTTP: try c.decodeIfPresent(Bool.self, forKey: .allowLocalNetworkHTTP) ?? false,
            contextWindowTokens: try c.decodeIfPresent(Int.self, forKey: .contextWindowTokens) ?? 128_000,
            documentExtractionMode: try c.decodeIfPresent(String.self, forKey: .documentExtractionMode) ?? "local_offline",
            isBuiltInDefault: try c.decodeIfPresent(Bool.self, forKey: .isBuiltInDefault) ?? false,
            preferredForBeanCapture: try c.decodeIfPresent(Bool.self, forKey: .preferredForBeanCapture) ?? false,
            keyRevision: try c.decodeIfPresent(String.self, forKey: .keyRevision) ?? "",
            keyUpdatedAtMs: try c.decodeIfPresent(Int64.self, forKey: .keyUpdatedAtMs) ?? 0,
            updatedAtMs: try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0,
            deletedAtMs: try c.decodeIfPresent(Int64.self, forKey: .deletedAtMs)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(protocolKind, forKey: .protocolKind)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(modelId, forKey: .modelId)
        try c.encode(supportsVision, forKey: .supportsVision)
        try c.encode(supportsReasoningEffort, forKey: .supportsReasoningEffort)
        try c.encode(allowLocalNetworkHTTP, forKey: .allowLocalNetworkHTTP)
        try c.encode(contextWindowTokens, forKey: .contextWindowTokens)
        try c.encode(documentExtractionMode, forKey: .documentExtractionMode)
        try c.encode(isBuiltInDefault, forKey: .isBuiltInDefault)
        try c.encode(preferredForBeanCapture, forKey: .preferredForBeanCapture)
        try c.encode(keyRevision, forKey: .keyRevision)
        try c.encode(keyUpdatedAtMs, forKey: .keyUpdatedAtMs)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
        try c.encode(deletedAtMs, forKey: .deletedAtMs)
    }
}

public struct CoffeeHubAiProfilesDeviceDocument: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var deviceId: String
    public var updatedAtMs: Int64
    public var profiles: [CoffeeHubSharedAiProviderProfile]

    public init(
        format: String = CoffeeHubSyncSpec.format,
        schemaVersion: Int = CoffeeHubSyncSpec.schemaVersion,
        deviceId: String,
        updatedAtMs: Int64,
        profiles: [CoffeeHubSharedAiProviderProfile]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.updatedAtMs = max(0, updatedAtMs)
        self.profiles = profiles
    }
}

// MARK: - Sync Signals, Bridge Protocol, Quarantine Warnings & Outcome

/// Signal emitted when `coffee-hub/v1/` detects a remote `keyRevision` or `baseURL` change
/// on a shared AI provider profile, allowing `HoyiAI.AiKeyStore` to rotate `credentialEpoch`
/// and immediately invalidate `ShotReviewPreferences` Grant v2.
public struct CoffeeHubRemoteAiProfileChangeSignal: Codable, Equatable, Hashable, Sendable {
    public let profileId: String
    public let previousKeyRevision: String?
    public let newKeyRevision: String
    public let keyUpdatedAtMs: Int64
    public let previousBaseURL: String?
    public let newBaseURL: String?
    public let keyRevisionChanged: Bool
    public let baseURLChanged: Bool

    public init(
        profileId: String,
        previousKeyRevision: String?,
        newKeyRevision: String,
        keyUpdatedAtMs: Int64,
        previousBaseURL: String?,
        newBaseURL: String?,
        keyRevisionChanged: Bool,
        baseURLChanged: Bool
    ) {
        self.profileId = profileId
        self.previousKeyRevision = previousKeyRevision
        self.newKeyRevision = newKeyRevision
        self.keyUpdatedAtMs = max(0, keyUpdatedAtMs)
        self.previousBaseURL = previousBaseURL
        self.newBaseURL = newBaseURL
        self.keyRevisionChanged = keyRevisionChanged
        self.baseURLChanged = baseURLChanged
    }
}

/// Optional dependency-inverted bridge implemented by `HoyiAI` / `HoyiApp` so `CoffeeHubBridgeEngine`
/// can export local `AiProviderProfile` metadata (with `keyRevision`) and push merged shared profiles
/// + `credentialEpoch` rotation signals back without `HoyiData` depending on `HoyiAI`.
public protocol CoffeeHubAiProfileSyncBridge: Sendable {
    func exportLocalSharedProfiles(deviceId: String, nowMs: Int64) async throws -> [CoffeeHubSharedAiProviderProfile]
    func applyMergedSharedProfiles(
        _ profiles: [CoffeeHubSharedAiProviderProfile],
        changeSignals: [CoffeeHubRemoteAiProfileChangeSignal],
        nowMs: Int64
    ) async throws -> Bool
}

public enum CoffeeHubQuarantineReason: String, Codable, Equatable, Sendable {
    case symlinkDetected = "symlink_detected"
    case corruptJSON = "corrupt_json"
    case unsupportedSchemaVersion = "unsupported_schema_version"
    case invalidFormat = "invalid_format"
    case forbiddenSecretMaterial = "forbidden_secret_material"
    case oversizedFile = "oversized_file"
    case invalidDeviceId = "invalid_device_id"
}

public struct CoffeeHubQuarantinedPeer: Codable, Equatable, Sendable {
    public let peerId: String
    public let relativePath: String
    public let reason: CoffeeHubQuarantineReason
    public let detail: String

    public init(
        peerId: String,
        relativePath: String,
        reason: CoffeeHubQuarantineReason,
        detail: String
    ) {
        self.peerId = peerId
        self.relativePath = relativePath
        self.reason = reason
        self.detail = detail
    }
}

public enum CoffeeHubBridgeError: Error, Equatable, Sendable {
    case mockSandboxForbidden
    case shotActiveOrUnsettled
    case invalidDeviceId(String)
    case unsafePath(String)
    case symlinkDetected(String)
    case manifestEvictedPendingDownload
    case unsupportedSchemaVersion(Int)
    case corruptedManifest(String)
    case ioError(String)
}

public struct CoffeeHubSyncOutcome: Equatable, Sendable {
    public let syncedAtMs: Int64
    public let peerDeviceCount: Int
    public let lotsMerged: Int
    public let ledgerEventsMerged: Int
    public let measurementsMerged: Int
    public let roastsMerged: Int
    public let brewsPublished: Int
    public let brewsObserved: Int
    public let overlaysMerged: Int
    public let aiProfilesMerged: Int
    public let pendingCloudDownloads: Int
    public let localChangesApplied: Bool
    public let quarantinedPeers: [CoffeeHubQuarantinedPeer]
    public let remoteAiProfileChanges: [CoffeeHubRemoteAiProfileChangeSignal]
    public let deletedBrewTombstones: [SyncTombstone]

    public init(
        syncedAtMs: Int64,
        peerDeviceCount: Int = 0,
        lotsMerged: Int = 0,
        ledgerEventsMerged: Int = 0,
        measurementsMerged: Int = 0,
        roastsMerged: Int = 0,
        brewsPublished: Int = 0,
        brewsObserved: Int = 0,
        overlaysMerged: Int = 0,
        aiProfilesMerged: Int = 0,
        pendingCloudDownloads: Int = 0,
        localChangesApplied: Bool = false,
        quarantinedPeers: [CoffeeHubQuarantinedPeer] = [],
        remoteAiProfileChanges: [CoffeeHubRemoteAiProfileChangeSignal] = [],
        deletedBrewTombstones: [SyncTombstone] = []
    ) {
        self.syncedAtMs = max(0, syncedAtMs)
        self.peerDeviceCount = max(0, peerDeviceCount)
        self.lotsMerged = max(0, lotsMerged)
        self.ledgerEventsMerged = max(0, ledgerEventsMerged)
        self.measurementsMerged = max(0, measurementsMerged)
        self.roastsMerged = max(0, roastsMerged)
        self.brewsPublished = max(0, brewsPublished)
        self.brewsObserved = max(0, brewsObserved)
        self.overlaysMerged = max(0, overlaysMerged)
        self.aiProfilesMerged = max(0, aiProfilesMerged)
        self.pendingCloudDownloads = max(0, pendingCloudDownloads)
        self.localChangesApplied = localChangesApplied
        self.quarantinedPeers = quarantinedPeers
        self.remoteAiProfileChanges = remoteAiProfileChanges
        self.deletedBrewTombstones = deletedBrewTombstones
    }
}
