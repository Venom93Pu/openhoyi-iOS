import CoreFoundation
import Foundation

public enum PassthroughValidationError: Error, Equatable, Sendable {
    case unsupportedFile(String)
    case payloadTooLarge(fileName: String, actualBytes: Int, maxBytes: Int)
    case invalidUTF8(String)
    case invalidJSON(String)
    case invalidSchema(String)
}

/// Strict read-only structural validators for the 4 lossless Android backup passthrough documents.
/// Guarantees malformed or oversized files are rejected before backup restore without rewriting bytes.
public enum PassthroughDocumentValidator {
    public static let legacyHistoryFileName = "legacy_history.json"
    public static let legacyCurvesFileName = "legacy_curves.json"
    public static let beanSyncLinksFileName = "bean_sync_links_v1.json"
    public static let shotReviewAttemptsFileName = "ai_automatic_shot_review_attempts_v1.json"

    public static let maxLegacyHistoryBytes = 16 * 1024 * 1024
    public static let maxLegacyCurvesBytes = 16 * 1024 * 1024
    public static let maxShotReviewAttemptsBytes = 2 * 1024 * 1024
    public static let maxLegacyItems = 2_000
    public static let maxLegacyPoints = 2_000
    public static let maxShotReviewEntries = ShotHistoryStore.maxEntries
    public static let maxShotReviewResponseChars = 360

    private static let legacyHistoryPointKeys = ["t", "press", "flow", "wFlow", "wTrend"]
    private static let legacyIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9-]{1,64}\z"#)
    private static let validReviewStatuses: Set<String> = ["PENDING", "READY", "FAILED", "UNKNOWN"]
    private static let allowedReviewFields: Set<String> = ["status", "text"]

    public static func validate(fileName: String, data: Data) throws {
        switch fileName {
        case legacyHistoryFileName:
            try validateLegacyHistory(data)
        case legacyCurvesFileName:
            try validateLegacyCurves(data)
        case beanSyncLinksFileName:
            try validateBeanSyncLinks(data)
        case shotReviewAttemptsFileName:
            try validateShotReviewAttempts(data)
        default:
            throw PassthroughValidationError.unsupportedFile(fileName)
        }
    }

    // MARK: - legacy_history.json (<= 16 MiB)

    public static func validateLegacyHistory(_ data: Data) throws {
        guard data.count <= maxLegacyHistoryBytes else {
            throw PassthroughValidationError.payloadTooLarge(
                fileName: legacyHistoryFileName,
                actualBytes: data.count,
                maxBytes: maxLegacyHistoryBytes
            )
        }
        guard let root = try decodeJSONObject(data, fileName: legacyHistoryFileName) else {
            throw PassthroughValidationError.invalidSchema("legacy_history root must be an object")
        }
        guard let version = StrictJSON.nonNegativeIntegralLong(root["version"]), version == 1 else {
            throw PassthroughValidationError.invalidSchema("Unsupported legacy_history version")
        }
        guard let items = root["items"] as? [Any], items.count <= maxLegacyItems else {
            throw PassthroughValidationError.invalidSchema("Missing or oversized legacy_history items")
        }

        var seenIds = Set<String>()
        seenIds.reserveCapacity(items.count)

        for (index, rawItem) in items.enumerated() {
            guard let item = rawItem as? [String: Any] else {
                throw PassthroughValidationError.invalidSchema("Invalid legacy_history item \(index)")
            }
            guard let id = item["id"] as? String, StrictJSON.matches(legacyIdRegex, id) else {
                throw PassthroughValidationError.invalidSchema("Invalid legacy_history id at \(index)")
            }
            guard seenIds.insert(id).inserted else {
                throw PassthroughValidationError.invalidSchema("Duplicate legacy_history id \(id)")
            }
            guard let createdAt = StrictJSON.nonNegativeIntegralLong(item["createdAt"]),
                  (946_684_800_000...4_102_444_800_000).contains(createdAt) else {
                throw PassthroughValidationError.invalidSchema("Invalid legacy_history createdAt at \(index)")
            }
            guard let duration = StrictJSON.nonNegativeIntegralLong(item["durationSec"]),
                  (15...7_200).contains(duration) else {
                throw PassthroughValidationError.invalidSchema("Invalid legacy_history durationSec at \(index)")
            }
            if let rawSlot = item["chartSlot"], !(rawSlot is NSNull) {
                guard let slot = StrictJSON.nonNegativeIntegralLong(rawSlot), (0...8).contains(slot) else {
                    throw PassthroughValidationError.invalidSchema("Invalid legacy_history chartSlot at \(index)")
                }
            }
            if let rawName = item["profileName"], !(rawName is NSNull) {
                guard let name = rawName as? String,
                      name.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count <= 500 else {
                    throw PassthroughValidationError.invalidSchema("Invalid legacy_history profileName at \(index)")
                }
            }
            if let rawSnapshot = item["snapshot"], !(rawSnapshot is NSNull) {
                guard rawSnapshot is [String: Any] else {
                    throw PassthroughValidationError.invalidSchema("Invalid legacy_history snapshot at \(index)")
                }
            }
            guard let points = item["points"] as? [String: Any] else {
                throw PassthroughValidationError.invalidSchema("Missing legacy_history points at \(index)")
            }
            var arrays: [[Any]] = []
            arrays.reserveCapacity(legacyHistoryPointKeys.count)
            for key in legacyHistoryPointKeys {
                guard let arr = points[key] as? [Any] else {
                    throw PassthroughValidationError.invalidSchema("Missing legacy_history points.\(key) at \(index)")
                }
                arrays.append(arr)
            }
            let count = arrays[0].count
            guard (1...maxLegacyPoints).contains(count), arrays.allSatisfy({ $0.count == count }) else {
                throw PassthroughValidationError.invalidSchema("Invalid legacy_history points length at \(index)")
            }
            var previousTime = -1.0
            let maxTime = Double(duration) + 10.0
            for pIdx in 0..<count {
                guard let time = StrictJSON.finiteDouble(arrays[0][pIdx]),
                      let press = StrictJSON.finiteDouble(arrays[1][pIdx]),
                      let flow = StrictJSON.finiteDouble(arrays[2][pIdx]),
                      let wFlow = StrictJSON.finiteDouble(arrays[3][pIdx]),
                      let wTrend = StrictJSON.finiteDouble(arrays[4][pIdx]) else {
                    throw PassthroughValidationError.invalidSchema("Non-numeric legacy_history point at \(index):\(pIdx)")
                }
                guard time >= 0.0, time <= maxTime, time >= previousTime,
                      (0.0...20.0).contains(press),
                      (0.0...100.0).contains(flow),
                      (-1_000.0...1_000.0).contains(wFlow),
                      (-1_000.0...1_000.0).contains(wTrend) else {
                    throw PassthroughValidationError.invalidSchema("Out-of-range legacy_history point at \(index):\(pIdx)")
                }
                previousTime = time
            }
        }
    }

    // MARK: - legacy_curves.json (<= 16 MiB)

    public static func validateLegacyCurves(_ data: Data) throws {
        guard data.count <= maxLegacyCurvesBytes else {
            throw PassthroughValidationError.payloadTooLarge(
                fileName: legacyCurvesFileName,
                actualBytes: data.count,
                maxBytes: maxLegacyCurvesBytes
            )
        }
        guard let root = try decodeJSONObject(data, fileName: legacyCurvesFileName) else {
            throw PassthroughValidationError.invalidSchema("legacy_curves root must be an object")
        }
        guard (root["format"] as? String) == "openhoyi-legacy-curves-v1" else {
            throw PassthroughValidationError.invalidSchema("Unsupported legacy_curves format")
        }
        guard let items = root["items"] as? [Any], (1...maxLegacyItems).contains(items.count) else {
            throw PassthroughValidationError.invalidSchema("Invalid legacy_curves items count")
        }
        for (index, rawRow) in items.enumerated() {
            if rawRow is NSNull {
                continue
            }
            guard let row = rawRow as? [String: Any] else {
                throw PassthroughValidationError.invalidSchema("Invalid legacy_curves row \(index)")
            }
            if let rawName = row["name"], !(rawName is NSNull) {
                guard let name = rawName as? String,
                      name.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count <= 500 else {
                    throw PassthroughValidationError.invalidSchema("Invalid legacy_curves name at \(index)")
                }
            }
        }
    }

    // MARK: - bean_sync_links_v1.json (schema 1 canonical SHA-256)

    public static func validateBeanSyncLinks(_ data: Data) throws {
        guard let root = try decodeJSONObject(data, fileName: beanSyncLinksFileName) else {
            throw PassthroughValidationError.invalidSchema("bean_sync_links root must be an object")
        }
        guard Set(root.keys) == Set(["schema", "payload", "checksum"]) else {
            throw PassthroughValidationError.invalidSchema("Unexpected bean_sync_links root keys")
        }
        guard let schema = try? StrictJSON.requireExactInt64(root["schema"], label: "schema"), schema == 1 else {
            throw PassthroughValidationError.invalidSchema("Unsupported bean_sync_links schema")
        }
        guard let payload = root["payload"] as? [String: Any],
              let storedChecksum = root["checksum"] as? String else {
            throw PassthroughValidationError.invalidSchema("Invalid bean_sync_links payload or checksum")
        }
        let expectedChecksum: String
        do {
            expectedChecksum = try CanonicalJSONChecksum.sha256Hex(payload)
        } catch {
            throw PassthroughValidationError.invalidSchema("bean_sync_links payload cannot be canonicalized")
        }
        guard BeanInventoryStore.constantTimeEqual(Data(storedChecksum.utf8), Data(expectedChecksum.utf8)) else {
            throw PassthroughValidationError.invalidSchema("bean_sync_links checksum mismatch")
        }

        guard let links = payload["links"] as? [String: Any],
              let peers = payload["peers"] as? [String: Any] else {
            throw PassthroughValidationError.invalidSchema("bean_sync_links requires links and peers objects")
        }
        for (linkId, rawLink) in links {
            guard !linkId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let link = rawLink as? [String: Any],
                  let localBeanId = link["localBeanId"] as? String,
                  !localBeanId.isEmpty,
                  let localBatchId = link["localBatchId"] as? String,
                  !localBatchId.isEmpty else {
                throw PassthroughValidationError.invalidSchema("Invalid bean_sync_links entry \(linkId)")
            }
        }
        for (peerId, rawPeer) in peers {
            guard let peer = rawPeer as? [String: Any] else {
                throw PassthroughValidationError.invalidSchema("Invalid bean_sync_links peer \(peerId)")
            }
            if let rawShots = peer["syncedShots"], !(rawShots is NSNull) {
                guard let shots = rawShots as? [String: Any],
                      shots.values.allSatisfy({ $0 is [String: Any] }) else {
                    throw PassthroughValidationError.invalidSchema("Invalid bean_sync_links syncedShots for \(peerId)")
                }
            }
            if let rawBaselines = peer["linkBaselines"], !(rawBaselines is NSNull) {
                guard let baselines = rawBaselines as? [String: Any] else {
                    throw PassthroughValidationError.invalidSchema("Invalid bean_sync_links linkBaselines for \(peerId)")
                }
                for rawBaseline in baselines.values {
                    guard let baseline = rawBaseline as? [String: Any] else {
                        throw PassthroughValidationError.invalidSchema("Invalid bean_sync_links baseline for \(peerId)")
                    }
                    if let evIds = baseline["baselineEventIds"], !(evIds is NSNull), !(evIds is [Any]) {
                        throw PassthroughValidationError.invalidSchema("Invalid baselineEventIds for \(peerId)")
                    }
                    if let shotIds = baseline["baselineShotIds"], !(shotIds is NSNull), !(shotIds is [Any]) {
                        throw PassthroughValidationError.invalidSchema("Invalid baselineShotIds for \(peerId)")
                    }
                }
            }
        }
        if let rawSeq = payload["serverEventSeq"], !(rawSeq is NSNull), StrictJSON.finiteDouble(rawSeq) == nil {
            throw PassthroughValidationError.invalidSchema("Invalid serverEventSeq")
        }
        if let rawBrewSeq = payload["serverBrewSeq"], !(rawBrewSeq is NSNull), StrictJSON.finiteDouble(rawBrewSeq) == nil {
            throw PassthroughValidationError.invalidSchema("Invalid serverBrewSeq")
        }
    }

    // MARK: - ai_automatic_shot_review_attempts_v1.json (<= 2 MiB, READY requires 1..360 text)

    public static func validateShotReviewAttempts(_ data: Data) throws {
        guard data.count >= 2 && data.count <= maxShotReviewAttemptsBytes else {
            throw PassthroughValidationError.payloadTooLarge(
                fileName: shotReviewAttemptsFileName,
                actualBytes: data.count,
                maxBytes: maxShotReviewAttemptsBytes
            )
        }
        guard let root = try decodeJSONObject(data, fileName: shotReviewAttemptsFileName) else {
            throw PassthroughValidationError.invalidSchema("ai_automatic_shot_review_attempts root must be an object")
        }
        guard root.count <= maxShotReviewEntries else {
            throw PassthroughValidationError.invalidSchema("Too many shot review attempt entries")
        }
        for (shotId, rawValue) in root {
            guard StrictJSON.matches(legacyIdRegex, shotId),
                  let fields = rawValue as? [String: Any],
                  Set(fields.keys).isSubset(of: allowedReviewFields),
                  let status = fields["status"] as? String,
                  validReviewStatuses.contains(status) else {
                throw PassthroughValidationError.invalidSchema("Invalid shot review attempt \(shotId)")
            }
            if status == "READY" {
                guard let text = fields["text"] as? String,
                      (1...maxShotReviewResponseChars).contains(text.utf16.count) else {
                    throw PassthroughValidationError.invalidSchema("READY shot review requires 1..360 text for \(shotId)")
                }
            } else {
                guard fields["text"] == nil else {
                    throw PassthroughValidationError.invalidSchema("Non-READY shot review must not contain text for \(shotId)")
                }
            }
        }
    }

    private static func decodeJSONObject(_ data: Data, fileName: String) throws -> [String: Any]? {
        guard let text = String(data: data, encoding: .utf8) else {
            throw PassthroughValidationError.invalidUTF8(fileName)
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: []) else {
            throw PassthroughValidationError.invalidJSON(fileName)
        }
        return parsed as? [String: Any]
    }
}

// MARK: - Internal Strict JSON Type Helpers

enum StrictJSON {
    struct TypeError: Error, Sendable {
        let message: String
    }

    static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }

    static func requireString(_ raw: Any?, label: String) throws -> String {
        guard let raw, type(of: raw) == String.self || (raw is NSString && !(raw is NSNumber)),
              let str = raw as? String else {
            throw TypeError(message: "\(label) must be a string")
        }
        return str
    }

    static func nullableString(_ raw: Any?, label: String) throws -> String? {
        guard let raw else {
            throw TypeError(message: "Missing \(label)")
        }
        if raw is NSNull { return nil }
        return try requireString(raw, label: label)
    }

    static func requireExactBool(_ raw: Any?, label: String) throws -> Bool {
        guard let raw else {
            throw TypeError(message: "Missing \(label)")
        }
        if type(of: raw) == Bool.self, let flag = raw as? Bool {
            return flag
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        throw TypeError(message: "\(label) must be a boolean")
    }

    static func nullableExactBool(_ raw: Any?, label: String) throws -> Bool? {
        guard let raw else {
            throw TypeError(message: "Missing \(label)")
        }
        if raw is NSNull { return nil }
        return try requireExactBool(raw, label: label)
    }

    static func optionalExactBool(_ raw: Any?, label: String) throws -> Bool? {
        guard let raw, !(raw is NSNull) else { return nil }
        return try requireExactBool(raw, label: label)
    }

    static func requireExactInt64(_ raw: Any?, label: String) throws -> Int64 {
        guard let raw else {
            throw TypeError(message: "Missing \(label)")
        }
        if let exact = raw as? Int64, type(of: raw) == Int64.self {
            return exact
        }
        if let exact = raw as? Int, type(of: raw) == Int.self {
            return Int64(exact)
        }
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number) else {
            throw TypeError(message: "\(label) must be an exact integer")
        }
        if number.objCType.pointee == 0x51 /* 'Q' unsigned long long */ {
            let unsigned = number.uint64Value
            guard unsigned <= UInt64(Int64.max) else {
                throw TypeError(message: "\(label) overflows Int64")
            }
            return Int64(unsigned)
        }
        return number.int64Value
    }

    static func nullableExactInt64(_ raw: Any?, label: String) throws -> Int64? {
        guard let raw else {
            throw TypeError(message: "Missing \(label)")
        }
        if raw is NSNull { return nil }
        return try requireExactInt64(raw, label: label)
    }

    static func optionalExactInt64(_ raw: Any?, label: String) throws -> Int64? {
        guard let raw, !(raw is NSNull) else { return nil }
        return try requireExactInt64(raw, label: label)
    }

    static func finiteDouble(_ raw: Any?) -> Double? {
        guard let raw else { return nil }
        if type(of: raw) == Bool.self { return nil }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        if let double = raw as? Double, double.isFinite {
            return double
        }
        return nil
    }

    static func nonNegativeIntegralLong(_ raw: Any?) -> Int64? {
        guard let value = finiteDouble(raw), value >= 0.0, value.truncatingRemainder(dividingBy: 1.0) == 0.0 else {
            return nil
        }
        return Int64(exactly: value)
    }
}
