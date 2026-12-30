import CryptoKit
import Foundation
import HoyiProtocol

// MARK: - Shared Status, Errors & Text/ID Policies

public enum DomainProposalStatus: String, Equatable, Sendable {
    case awaitingEditor = "awaiting_editor"
    case invalidArguments = "invalid_arguments"
    case requiresCancel = "requires_cancel"
    case unavailable = "unavailable"

    public var jsonString: String {
        "{\"status\":\"\(rawValue)\",\"saved\":false}"
    }
}

public enum DomainProposalValidationError: Error, Equatable, Sendable {
    case payloadTooLarge(maxBytes: Int)
    case duplicateKey(String)
    case invalidArguments(String)
    case staleRevision(String)
    case baselineMismatch(String)
    case draftExpired(String)
    case targetInUse(String)
    case unavailable(String)
}

public enum DomainProposalTextPolicy {
    private static let factoryIdRegex = try! NSRegularExpression(pattern: #"\Afactory-v3-(00[1-9]|0[1-9][0-9]|100)\z"#)
    private static let isoDateRegex = try! NSRegularExpression(pattern: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#)

    public static func isValidFactoryCurveId(_ id: String) -> Bool {
        guard !id.contains("\n"), !id.contains("\r") else { return false }
        return StrictJSON.matches(factoryIdRegex, id)
    }

    public static func isValidDraftCurveId(_ id: String) -> Bool {
        guard id.hasPrefix("draft-") else { return false }
        let suffix = String(id.dropFirst("draft-".count))
        guard suffix.count == 36, let parsed = UUID(uuidString: suffix) else { return false }
        return parsed.uuidString.lowercased() == suffix
    }

    public static func isValidISODate(_ value: String) -> Bool {
        guard !value.contains("\n"), !value.contains("\r"),
              StrictJSON.matches(isoDateRegex, value) else {
            return false
        }
        return BeanCalendarDay.parseISO(value) != nil
    }

    public static func isSafeSingleLine(_ value: String, maxChars: Int) -> Bool {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf16.count <= maxChars else {
            return false
        }
        return !value.unicodeScalars.contains(where: isDisallowedSingleLineScalar)
    }

    public static func isSafeMultiLine(_ value: String, maxChars: Int) -> Bool {
        guard value.utf16.count <= maxChars else {
            return false
        }
        return !value.unicodeScalars.contains(where: isDisallowedMultiLineScalar)
    }

    private static func isDisallowedSingleLineScalar(_ scalar: UnicodeScalar) -> Bool {
        if scalar.value <= 0x1F || (0x7F...0x9F).contains(scalar.value) { return true }
        let cat = scalar.properties.generalCategory
        return cat == .format || cat == .lineSeparator || cat == .paragraphSeparator || cat == .control
    }

    private static func isDisallowedMultiLineScalar(_ scalar: UnicodeScalar) -> Bool {
        if scalar == "\n" || scalar == "\r" { return false }
        return isDisallowedSingleLineScalar(scalar)
    }
}

// MARK: - 4 Typed Draft Proposal Models

public struct DomainCustomCurveProposal: Equatable, Sendable {
    public enum Operation: String, Equatable, Sendable {
        case create = "create"
        case replace = "replace"
        case copyFromFactory = "copy_from_factory"
        case transcribeScreenshot = "transcribe_screenshot"
    }

    public let operation: Operation
    public let before: CustomCurveDocument?
    public let after: CustomCurveDocument
    public let expectedRevision: Int64
    public let factorySourceId: String?
    public let factorySourceFingerprint: String?
    public let sourceAttachmentId: String?

    public init(
        operation: Operation,
        before: CustomCurveDocument?,
        after: CustomCurveDocument,
        expectedRevision: Int64,
        factorySourceId: String? = nil,
        factorySourceFingerprint: String? = nil,
        sourceAttachmentId: String? = nil
    ) {
        self.operation = operation
        self.before = before
        self.after = after
        self.expectedRevision = expectedRevision
        self.factorySourceId = factorySourceId
        self.factorySourceFingerprint = factorySourceFingerprint
        self.sourceAttachmentId = sourceAttachmentId
    }
}

/// Complete 25-field baseline snapshot for `edit_bean_batch` anti-ABA validation.
public struct DomainBeanEditSnapshot: Equatable, Sendable {
    public let beanName: String
    public let flavorNotes: String
    public let roaster: String
    public let country: String
    public let region: String
    public let farm: String
    public let process: String
    public let variety: String
    public let altitude: String
    public let roastLevel: String
    public let agtron: Int?
    public let restDays: Int?
    public let peakDays: Int?
    public let brewStyle: String
    public let defaultDoseMg: Int64?
    public let rating: Int?
    public let brewNotes: String
    public let lotCode: String
    public let priceCents: Int64?
    public let currency: String
    public let storageStatus: String
    public let remark: String
    public let roastedOn: String?
    public let openedOn: String?
    public let defaultCurveId: String

    public init(
        beanName: String,
        flavorNotes: String = "",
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
        defaultDoseMg: Int64? = nil,
        rating: Int? = nil,
        brewNotes: String = "",
        lotCode: String = "",
        priceCents: Int64? = nil,
        currency: String = "",
        storageStatus: String = BeanMetadataStore.statusStock,
        remark: String = "",
        roastedOn: String? = nil,
        openedOn: String? = nil,
        defaultCurveId: String = ""
    ) {
        self.beanName = beanName
        self.flavorNotes = flavorNotes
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
        self.defaultDoseMg = defaultDoseMg
        self.rating = rating
        self.brewNotes = brewNotes
        self.lotCode = lotCode
        self.priceCents = priceCents
        self.currency = currency
        self.storageStatus = storageStatus
        self.remark = remark
        self.roastedOn = roastedOn
        self.openedOn = openedOn
        self.defaultCurveId = defaultCurveId
    }

    public static func from(
        batch: BeanBatch,
        beanMeta: BeanMetadata,
        batchMeta: BatchMetadata
    ) -> DomainBeanEditSnapshot {
        let price = batchMeta.priceCents.flatMap { $0 > 0 ? $0 : nil }
        let currency: String
        if price != nil {
            currency = batchMeta.currency.isEmpty ? BeanMetadataStore.defaultCurrency : batchMeta.currency
        } else {
            currency = ""
        }
        return DomainBeanEditSnapshot(
            beanName: beanMeta.displayName.isEmpty ? batch.bean.name : beanMeta.displayName,
            flavorNotes: beanMeta.flavorNotes,
            roaster: beanMeta.roaster,
            country: beanMeta.country,
            region: beanMeta.region,
            farm: beanMeta.farm,
            process: beanMeta.process,
            variety: beanMeta.variety,
            altitude: beanMeta.altitude,
            roastLevel: beanMeta.roastLevel,
            agtron: beanMeta.agtron,
            restDays: beanMeta.restDays,
            peakDays: beanMeta.peakDays,
            brewStyle: beanMeta.brewStyle,
            defaultDoseMg: beanMeta.defaultDoseMg.flatMap { $0 > 0 ? $0 : nil },
            rating: beanMeta.rating,
            brewNotes: beanMeta.brewNotes,
            lotCode: batchMeta.lotCode,
            priceCents: price,
            currency: currency,
            storageStatus: BeanMetadataStore.effectiveStorageStatus(batchMeta),
            remark: batchMeta.remark,
            roastedOn: BeanMetadataStore.effectiveRoastedOn(batch: batch, batchMeta: batchMeta)
                .map { BeanCalendarDay.formatISO(epochDay: $0) },
            openedOn: BeanMetadataStore.effectiveOpenedOn(batch: batch, batchMeta: batchMeta)
                .map { BeanCalendarDay.formatISO(epochDay: $0) },
            defaultCurveId: beanMeta.defaultCurveId
        )
    }
}

public struct DomainBeanProposal: Equatable, Sendable {
    public let operation: String
    public let beanId: String?
    public let beanName: String
    public let initialMg: Int64?
    public let flavorNotes: String?
    public let purchasedOn: String?
    public let roastedOn: String?
    public let openedOn: String?
    public let previousFlavor: String?
    public let batchId: String?
    public let roaster: String?
    public let country: String?
    public let region: String?
    public let farm: String?
    public let process: String?
    public let variety: String?
    public let altitude: String?
    public let roastLevel: String?
    public let agtron: Int?
    public let restDays: Int?
    public let peakDays: Int?
    public let brewStyle: String?
    public let defaultDoseMg: Int64?
    public let rating: Int?
    public let brewNotes: String?
    public let lotCode: String?
    public let priceCents: Int64?
    public let currency: String?
    public let storageStatus: String?
    public let remark: String?
    public let defaultCurveId: String?
    public let editBaseline: DomainBeanEditSnapshot?

    public init(
        operation: String,
        beanId: String?,
        beanName: String,
        initialMg: Int64?,
        flavorNotes: String?,
        purchasedOn: String?,
        roastedOn: String?,
        openedOn: String?,
        previousFlavor: String? = nil,
        batchId: String? = nil,
        roaster: String? = nil,
        country: String? = nil,
        region: String? = nil,
        farm: String? = nil,
        process: String? = nil,
        variety: String? = nil,
        altitude: String? = nil,
        roastLevel: String? = nil,
        agtron: Int? = nil,
        restDays: Int? = nil,
        peakDays: Int? = nil,
        brewStyle: String? = nil,
        defaultDoseMg: Int64? = nil,
        rating: Int? = nil,
        brewNotes: String? = nil,
        lotCode: String? = nil,
        priceCents: Int64? = nil,
        currency: String? = nil,
        storageStatus: String? = nil,
        remark: String? = nil,
        defaultCurveId: String? = nil,
        editBaseline: DomainBeanEditSnapshot? = nil
    ) {
        self.operation = operation
        self.beanId = beanId
        self.beanName = beanName
        self.initialMg = initialMg
        self.flavorNotes = flavorNotes
        self.purchasedOn = purchasedOn
        self.roastedOn = roastedOn
        self.openedOn = openedOn
        self.previousFlavor = previousFlavor
        self.batchId = batchId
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
        self.defaultDoseMg = defaultDoseMg
        self.rating = rating
        self.brewNotes = brewNotes
        self.lotCode = lotCode
        self.priceCents = priceCents
        self.currency = currency
        self.storageStatus = storageStatus
        self.remark = remark
        self.defaultCurveId = defaultCurveId
        self.editBaseline = editBaseline
    }

    public var hasV3RoastFields: Bool {
        !(roaster?.isEmpty ?? true) || !(roastLevel?.isEmpty ?? true)
            || agtron != nil || !(brewStyle?.isEmpty ?? true)
            || defaultDoseMg != nil || defaultCurveId != nil
    }

    public var hasV3OriginFields: Bool {
        !(country?.isEmpty ?? true) || !(region?.isEmpty ?? true)
            || !(farm?.isEmpty ?? true) || !(altitude?.isEmpty ?? true)
            || !(process?.isEmpty ?? true) || !(variety?.isEmpty ?? true)
            || !(lotCode?.isEmpty ?? true)
    }

    public var hasV3TastingFields: Bool {
        restDays != nil || peakDays != nil || priceCents != nil || rating != nil
            || !(brewNotes?.isEmpty ?? true) || !(remark?.isEmpty ?? true)
            || !(storageStatus?.isEmpty ?? true)
    }
}

public struct DomainSequenceProposal: Equatable, Sendable {
    public let operation: String
    public let sourcePresetId: String?
    public let before: CurveSequenceDocument?
    public let after: CurveSequenceDocument
    public let expectedRevision: Int64
    public let hasHighPressureChannelingRisk: Bool

    public init(
        operation: String,
        sourcePresetId: String?,
        before: CurveSequenceDocument?,
        after: CurveSequenceDocument,
        expectedRevision: Int64 = 0,
        hasHighPressureChannelingRisk: Bool? = nil
    ) {
        self.operation = operation
        self.sourcePresetId = sourcePresetId
        self.before = before
        self.after = after
        self.expectedRevision = expectedRevision
        self.hasHighPressureChannelingRisk = hasHighPressureChannelingRisk ?? after.hasHighPressureChannelingRisk
    }
}

public struct DomainBrewReviewProposal: Equatable, Sendable {
    public let shotId: String
    public let curveId: String
    public let startedAtMs: Int64
    public let before: BrewJournalNotes
    public let after: BrewJournalNotes

    public init(
        shotId: String,
        curveId: String,
        startedAtMs: Int64,
        before: BrewJournalNotes,
        after: BrewJournalNotes
    ) {
        self.shotId = shotId
        self.curveId = curveId
        self.startedAtMs = startedAtMs
        self.before = before
        self.after = after
    }
}

// MARK: - Persisted Display-Only Action Card (SHA-256 Fingerprinted, Zero Write Authority)

public struct DomainActionCard: Equatable, Sendable, CustomStringConvertible {
    public enum Domain: String, Equatable, Sendable {
        case bean = "BEAN"
        case sequence = "SEQUENCE"
        case brewReview = "BREW_REVIEW"
    }

    public enum Kind: String, Equatable, Sendable {
        case beanCreate = "BEAN_CREATE"
        case beanAddBatch = "BEAN_ADD_BATCH"
        case beanFlavor = "BEAN_FLAVOR"
        case beanEdit = "BEAN_EDIT"
        case sequenceCreate = "SEQUENCE_CREATE"
        case sequenceReplace = "SEQUENCE_REPLACE"
        case sequenceCopyPreset = "SEQUENCE_COPY_PRESET"
        case brewReview = "BREW_REVIEW"

        public var domain: Domain {
            switch self {
            case .beanCreate, .beanAddBatch, .beanFlavor, .beanEdit: return .bean
            case .sequenceCreate, .sequenceReplace, .sequenceCopyPreset: return .sequence
            case .brewReview: return .brewReview
            }
        }
    }

    public static let maxCardsPerTurn = 2
    public static let maxPayloadBytes = 48 * 1_024
    public static let maxBaselineBytes = 48 * 1_024
    public static let maxEncodedBytes = 96 * 1_024
    public static let maxArgumentBytes = 24 * 1_024

    public let kind: Kind
    public let fingerprint: String
    public let payloadJSON: String
    public let baselineJSON: String?

    public var domain: Domain { kind.domain }
    public var description: String { "DomainActionCard(\(kind.rawValue))" }

    private init(kind: Kind, fingerprint: String, payloadJSON: String, baselineJSON: String?) {
        self.kind = kind
        self.fingerprint = fingerprint
        self.payloadJSON = payloadJSON
        self.baselineJSON = baselineJSON
    }

    public static func bean(_ proposal: DomainBeanProposal) throws -> DomainActionCard {
        let kind: Kind
        switch proposal.operation {
        case "create_bean_batch": kind = .beanCreate
        case "add_batch_to_bean": kind = .beanAddBatch
        case "update_bean_flavor": kind = .beanFlavor
        case "edit_bean_batch": kind = .beanEdit
        default: throw DomainProposalValidationError.invalidArguments("Unsupported bean operation")
        }

        var payloadObj: [String: Any] = [
            "operation": proposal.operation,
            "beanId": proposal.beanId ?? NSNull(),
            "beanName": proposal.beanName,
            "initialMg": proposal.initialMg ?? NSNull(),
            "flavorNotes": proposal.flavorNotes ?? NSNull(),
            "purchasedOn": proposal.purchasedOn ?? NSNull(),
            "roastedOn": proposal.roastedOn ?? NSNull(),
            "openedOn": proposal.openedOn ?? NSNull(),
        ]
        if let v = proposal.batchId { payloadObj["batchId"] = v }
        if let v = proposal.roaster { payloadObj["roaster"] = v }
        if let v = proposal.country { payloadObj["country"] = v }
        if let v = proposal.region { payloadObj["region"] = v }
        if let v = proposal.farm { payloadObj["farm"] = v }
        if let v = proposal.process { payloadObj["process"] = v }
        if let v = proposal.variety { payloadObj["variety"] = v }
        if let v = proposal.altitude { payloadObj["altitude"] = v }
        if let v = proposal.roastLevel { payloadObj["roastLevel"] = v }
        if let v = proposal.agtron { payloadObj["agtron"] = v }
        if let v = proposal.restDays { payloadObj["restDays"] = v }
        if let v = proposal.peakDays { payloadObj["peakDays"] = v }
        if let v = proposal.brewStyle { payloadObj["brewStyle"] = v }
        if let v = proposal.defaultDoseMg { payloadObj["defaultDoseMg"] = v }
        if let v = proposal.rating { payloadObj["rating"] = v }
        if let v = proposal.brewNotes { payloadObj["brewNotes"] = v }
        if let v = proposal.lotCode { payloadObj["lotCode"] = v }
        if let v = proposal.priceCents { payloadObj["priceCents"] = v }
        if let v = proposal.currency { payloadObj["currency"] = v }
        if let v = proposal.storageStatus { payloadObj["storageStatus"] = v }
        if let v = proposal.remark { payloadObj["remark"] = v }
        if let v = proposal.defaultCurveId { payloadObj["defaultCurveId"] = v }

        let payload = DomainReadOnlyQuery.serializeObject(payloadObj)
        let baseline: String?
        switch kind {
        case .beanCreate:
            baseline = nil
        case .beanEdit:
            guard let beanId = proposal.beanId,
                  let batchId = proposal.batchId,
                  let editBaseline = proposal.editBaseline else {
                throw DomainProposalValidationError.invalidArguments("edit_bean_batch requires baseline")
            }
            baseline = DomainReadOnlyQuery.serializeObject([
                "beanId": beanId,
                "batchId": batchId,
                "before": encodeBeanEditSnapshot(editBaseline),
            ])
        default:
            guard let beanId = proposal.beanId else {
                throw DomainProposalValidationError.invalidArguments("beanId required")
            }
            baseline = DomainReadOnlyQuery.serializeObject([
                "beanId": beanId,
                "beanName": proposal.beanName,
                "previousFlavor": proposal.previousFlavor ?? NSNull(),
            ])
        }
        return try make(kind: kind, payload: payload, baseline: baseline)
    }

    public static func sequence(_ proposal: DomainSequenceProposal) throws -> DomainActionCard {
        let kind: Kind
        switch proposal.operation {
        case "create": kind = .sequenceCreate
        case "replace": kind = .sequenceReplace
        case "copy_from_preset": kind = .sequenceCopyPreset
        default: throw DomainProposalValidationError.invalidArguments("Unsupported sequence operation")
        }
        let payload = DomainReadOnlyQuery.serializeObject([
            "operation": proposal.operation,
            "sourcePresetId": proposal.sourcePresetId ?? NSNull(),
            "after": try proposal.after.encode(),
        ])
        let baseline: String?
        if let before = proposal.before {
            baseline = DomainReadOnlyQuery.serializeObject(["before": try before.encode()])
        } else {
            baseline = nil
        }
        return try make(kind: kind, payload: payload, baseline: baseline)
    }

    public static func brewReview(_ proposal: DomainBrewReviewProposal) throws -> DomainActionCard {
        let payload = DomainReadOnlyQuery.serializeObject([
            "shotId": proposal.shotId,
            "curveId": proposal.curveId,
            "startedAtMs": proposal.startedAtMs,
            "after": encodeNotes(proposal.after),
        ])
        let baseline = DomainReadOnlyQuery.serializeObject([
            "before": encodeNotes(proposal.before),
        ])
        return try make(kind: .brewReview, payload: payload, baseline: baseline)
    }

    public func encode() throws -> String {
        let encoded = DomainReadOnlyQuery.serializeObject([
            "schema": 1,
            "kind": kind.rawValue,
            "fingerprint": fingerprint,
            "payload": payloadJSON,
            "baseline": baselineJSON ?? NSNull(),
        ])
        guard encoded.utf8.count <= Self.maxEncodedBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: Self.maxEncodedBytes)
        }
        return encoded
    }

    public static func decode(_ rawJSON: String) throws -> DomainActionCard {
        guard rawJSON.utf8.count <= maxEncodedBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxEncodedBytes)
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(rawJSON.utf8), options: []),
              let root = parsed as? [String: Any],
              Set(root.keys) == Set(["schema", "kind", "fingerprint", "payload", "baseline"]),
              (try? StrictJSON.requireExactInt64(root["schema"], label: "schema")) == 1,
              let kindStr = root["kind"] as? String,
              let kind = Kind(rawValue: kindStr),
              let fingerprint = root["fingerprint"] as? String,
              let payload = root["payload"] as? String else {
            throw DomainProposalValidationError.invalidArguments("Malformed DomainActionCard")
        }
        let baseline: String?
        if root["baseline"] is NSNull {
            baseline = nil
        } else if let str = root["baseline"] as? String {
            baseline = str
        } else {
            throw DomainProposalValidationError.invalidArguments("Invalid baseline field")
        }
        let card = try make(kind: kind, payload: payload, baseline: baseline)
        guard card.fingerprint == fingerprint else {
            throw DomainProposalValidationError.invalidArguments("Card fingerprint mismatch")
        }
        return card
    }

    public func beanProposal() throws -> DomainBeanProposal? {
        guard domain == .bean else { return nil }
        return try Self.decodeBean(kind: kind, payload: payloadJSON, baseline: baselineJSON)
    }

    public func sequenceProposal(expectedRevision: Int64 = 0) throws -> DomainSequenceProposal? {
        guard domain == .sequence else { return nil }
        return try Self.decodeSequence(kind: kind, payload: payloadJSON, baseline: baselineJSON, expectedRevision: expectedRevision)
    }

    public func reviewProposal() throws -> DomainBrewReviewProposal? {
        guard domain == .brewReview else { return nil }
        return try Self.decodeReview(payload: payloadJSON, baseline: baselineJSON)
    }

    // MARK: - Internal Verification & Codec

    private static let requiredNoteKeys: Set<String> = [
        "beanId", "beanName", "doseMg", "grind", "curveExpectation", "taste", "nextAdjustment",
    ]
    private static let allowedNoteKeys: Set<String> = requiredNoteKeys.union(["rating", "notesUpdatedAtMs"])
    private static let requiredBeanKeys: Set<String> = [
        "operation", "beanId", "beanName", "initialMg", "flavorNotes", "purchasedOn", "roastedOn", "openedOn",
    ]
    private static let optionalBeanV3Keys: Set<String> = [
        "batchId", "roaster", "country", "region", "farm", "process", "variety", "altitude",
        "roastLevel", "agtron", "restDays", "peakDays", "brewStyle", "defaultDoseMg", "rating",
        "brewNotes", "lotCode", "priceCents", "currency", "storageStatus", "remark", "defaultCurveId",
    ]
    private static let allowedBeanKeys: Set<String> = requiredBeanKeys.union(optionalBeanV3Keys)
    private static let allowedEditSnapshotKeys: Set<String> = [
        "beanName", "flavorNotes", "roaster", "country", "region", "farm", "process", "variety",
        "altitude", "roastLevel", "agtron", "restDays", "peakDays", "brewStyle", "defaultDoseMg",
        "rating", "brewNotes", "lotCode", "priceCents", "currency", "storageStatus", "remark",
        "roastedOn", "openedOn", "defaultCurveId",
    ]

    private static func make(kind: Kind, payload: String, baseline: String?) throws -> DomainActionCard {
        guard payload.utf8.count <= maxPayloadBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxPayloadBytes)
        }
        if let baseline, baseline.utf8.count > maxBaselineBytes {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxBaselineBytes)
        }
        switch kind.domain {
        case .bean:
            _ = try decodeBean(kind: kind, payload: payload, baseline: baseline)
        case .sequence:
            _ = try decodeSequence(kind: kind, payload: payload, baseline: baseline, expectedRevision: 0)
        case .brewReview:
            _ = try decodeReview(payload: payload, baseline: baseline)
        }
        let hashInput = "\(kind.rawValue)\n\(payload)\n\(baseline ?? "")"
        let digest = SHA256.hash(data: Data(hashInput.utf8)).map { String(format: "%02x", $0) }.joined()
        let card = DomainActionCard(kind: kind, fingerprint: digest, payloadJSON: payload, baselineJSON: baseline)
        _ = try card.encode()
        return card
    }

    private static func encodeNotes(_ notes: BrewJournalNotes) -> [String: Any] {
        var obj: [String: Any] = [
            "beanId": notes.beanId ?? NSNull(),
            "beanName": notes.beanName ?? NSNull(),
            "doseMg": notes.doseMg ?? NSNull(),
            "grind": notes.grind,
            "curveExpectation": notes.curveExpectation,
            "taste": notes.taste,
            "nextAdjustment": notes.nextAdjustment,
        ]
        if let rating = notes.rating { obj["rating"] = rating }
        if let updated = notes.notesUpdatedAtMs { obj["notesUpdatedAtMs"] = updated }
        return obj
    }

    private static func decodeNotes(_ obj: [String: Any]) throws -> BrewJournalNotes {
        let keys = Set(obj.keys)
        guard requiredNoteKeys.isSubset(of: keys), keys.isSubset(of: allowedNoteKeys) else {
            throw DomainProposalValidationError.invalidArguments("Unexpected review notes keys")
        }
        let beanId = try optString(obj, "beanId")
        let beanName = try optString(obj, "beanName")
        guard (beanId == nil) == (beanName == nil) else {
            throw DomainProposalValidationError.invalidArguments("beanId/beanName mismatch")
        }
        let doseMg = try optInt64(obj, "doseMg")
        if let doseMg, doseMg <= 0 { throw DomainProposalValidationError.invalidArguments("Invalid doseMg") }
        let rating = try optInt64(obj, "rating").map { val -> Int in
            guard (1...5).contains(val) else { throw DomainProposalValidationError.invalidArguments("Invalid rating") }
            return Int(val)
        }
        let updated = try optInt64(obj, "notesUpdatedAtMs")
        if let updated, updated < 0 { throw DomainProposalValidationError.invalidArguments("Invalid notesUpdatedAtMs") }
        guard let grind = try optString(obj, "grind"),
              let expectation = try optString(obj, "curveExpectation"),
              let taste = try optString(obj, "taste"),
              let nextAdj = try optString(obj, "nextAdjustment") else {
            throw DomainProposalValidationError.invalidArguments("Missing note text field")
        }
        return BrewJournalNotes(
            beanId: beanId,
            beanName: beanName,
            doseMg: doseMg,
            grind: grind,
            curveExpectation: expectation,
            taste: taste,
            nextAdjustment: nextAdj,
            rating: rating,
            notesUpdatedAtMs: updated
        )
    }

    private static func encodeBeanEditSnapshot(_ s: DomainBeanEditSnapshot) -> [String: Any] {
        var obj: [String: Any] = ["beanName": s.beanName]
        if !s.flavorNotes.isEmpty { obj["flavorNotes"] = s.flavorNotes }
        if !s.roaster.isEmpty { obj["roaster"] = s.roaster }
        if !s.country.isEmpty { obj["country"] = s.country }
        if !s.region.isEmpty { obj["region"] = s.region }
        if !s.farm.isEmpty { obj["farm"] = s.farm }
        if !s.process.isEmpty { obj["process"] = s.process }
        if !s.variety.isEmpty { obj["variety"] = s.variety }
        if !s.altitude.isEmpty { obj["altitude"] = s.altitude }
        if !s.roastLevel.isEmpty { obj["roastLevel"] = s.roastLevel }
        if let v = s.agtron { obj["agtron"] = v }
        if let v = s.restDays { obj["restDays"] = v }
        if let v = s.peakDays { obj["peakDays"] = v }
        if !s.brewStyle.isEmpty { obj["brewStyle"] = s.brewStyle }
        if let v = s.defaultDoseMg { obj["defaultDoseMg"] = v }
        if let v = s.rating { obj["rating"] = v }
        if !s.brewNotes.isEmpty { obj["brewNotes"] = s.brewNotes }
        if !s.lotCode.isEmpty { obj["lotCode"] = s.lotCode }
        if let v = s.priceCents { obj["priceCents"] = v }
        if !s.currency.isEmpty { obj["currency"] = s.currency }
        if !s.storageStatus.isEmpty { obj["storageStatus"] = s.storageStatus }
        if !s.remark.isEmpty { obj["remark"] = s.remark }
        if let v = s.roastedOn { obj["roastedOn"] = v }
        if let v = s.openedOn { obj["openedOn"] = v }
        if !s.defaultCurveId.isEmpty { obj["defaultCurveId"] = s.defaultCurveId }
        return obj
    }

    private static func decodeBeanEditSnapshot(_ obj: [String: Any]) throws -> DomainBeanEditSnapshot {
        let keys = Set(obj.keys)
        guard keys.contains("beanName"), keys.isSubset(of: allowedEditSnapshotKeys),
              let beanName = try optString(obj, "beanName"),
              DomainProposalTextPolicy.isSafeSingleLine(beanName, maxChars: 200) else {
            throw DomainProposalValidationError.invalidArguments("Invalid BeanEditSnapshot")
        }
        let flavorNotes = try optString(obj, "flavorNotes") ?? ""
        let roaster = try optString(obj, "roaster") ?? ""
        let country = try optString(obj, "country") ?? ""
        let region = try optString(obj, "region") ?? ""
        let farm = try optString(obj, "farm") ?? ""
        let process = try optString(obj, "process") ?? ""
        let variety = try optString(obj, "variety") ?? ""
        let altitude = try optString(obj, "altitude") ?? ""
        let roastLevel = try optString(obj, "roastLevel") ?? ""
        let agtron = try optInt64(obj, "agtron").map { v -> Int in
            guard (1...Int64(BeanMetadataStore.maxAgtron)).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid agtron") }
            return Int(v)
        }
        let restDays = try optInt64(obj, "restDays").map { v -> Int in
            guard (0...Int64(BeanMetadataStore.maxRestDays)).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid restDays") }
            return Int(v)
        }
        let peakDays = try optInt64(obj, "peakDays").map { v -> Int in
            guard (0...Int64(BeanMetadataStore.maxPeakDays)).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid peakDays") }
            return Int(v)
        }
        let brewStyle = try optString(obj, "brewStyle") ?? ""
        let defaultDoseMg = try optInt64(obj, "defaultDoseMg")
        if let defaultDoseMg, !(1...BeanMetadataStore.maxDoseMg).contains(defaultDoseMg) {
            throw DomainProposalValidationError.invalidArguments("Invalid defaultDoseMg")
        }
        let rating = try optInt64(obj, "rating").map { v -> Int in
            guard (1...5).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid rating") }
            return Int(v)
        }
        let brewNotes = try optString(obj, "brewNotes") ?? ""
        let lotCode = try optString(obj, "lotCode") ?? ""
        let priceCents = try optInt64(obj, "priceCents")
        if let priceCents, !(1...BeanMetadataStore.maxPriceCents).contains(priceCents) {
            throw DomainProposalValidationError.invalidArguments("Invalid priceCents")
        }
        let currency = try optString(obj, "currency") ?? ""
        let storageStatus = try optString(obj, "storageStatus") ?? BeanMetadataStore.statusStock
        let remark = try optString(obj, "remark") ?? ""
        let roastedOn = try optString(obj, "roastedOn")
        if let roastedOn, !DomainProposalTextPolicy.isValidISODate(roastedOn) {
            throw DomainProposalValidationError.invalidArguments("Invalid roastedOn")
        }
        let openedOn = try optString(obj, "openedOn")
        if let openedOn, !DomainProposalTextPolicy.isValidISODate(openedOn) {
            throw DomainProposalValidationError.invalidArguments("Invalid openedOn")
        }
        let defaultCurveId = try optString(obj, "defaultCurveId") ?? ""

        return DomainBeanEditSnapshot(
            beanName: beanName,
            flavorNotes: flavorNotes,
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
            defaultDoseMg: defaultDoseMg,
            rating: rating,
            brewNotes: brewNotes,
            lotCode: lotCode,
            priceCents: priceCents,
            currency: currency,
            storageStatus: storageStatus,
            remark: remark,
            roastedOn: roastedOn,
            openedOn: openedOn,
            defaultCurveId: defaultCurveId
        )
    }

    private static func decodeBean(kind: Kind, payload: String, baseline: String?) throws -> DomainBeanProposal {
        let p = try parseJSONObject(payload)
        let keys = Set(p.keys)
        guard requiredBeanKeys.isSubset(of: keys), keys.isSubset(of: allowedBeanKeys) else {
            throw DomainProposalValidationError.invalidArguments("Invalid bean card keys")
        }
        guard let op = try optString(p, "operation"),
              let beanName = try optString(p, "beanName") else {
            throw DomainProposalValidationError.invalidArguments("Missing bean op/name")
        }
        let beanId = try optString(p, "beanId")
        let initialMg = try optInt64(p, "initialMg")
        let flavor = try optString(p, "flavorNotes")
        let purchased = try optString(p, "purchasedOn")
        let roasted = try optString(p, "roastedOn")
        let opened = try optString(p, "openedOn")
        let batchId = try optString(p, "batchId")
        let roaster = try optString(p, "roaster")
        let country = try optString(p, "country")
        let region = try optString(p, "region")
        let farm = try optString(p, "farm")
        let process = try optString(p, "process")
        let variety = try optString(p, "variety")
        let altitude = try optString(p, "altitude")
        let roastLevel = try optString(p, "roastLevel")
        let agtron = try optInt64(p, "agtron").map { v -> Int in
            guard (1...Int64(BeanMetadataStore.maxAgtron)).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid agtron") }
            return Int(v)
        }
        let restDays = try optInt64(p, "restDays").map { v -> Int in
            guard (0...Int64(BeanMetadataStore.maxRestDays)).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid restDays") }
            return Int(v)
        }
        let peakDays = try optInt64(p, "peakDays").map { v -> Int in
            guard (0...Int64(BeanMetadataStore.maxPeakDays)).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid peakDays") }
            return Int(v)
        }
        let brewStyle = try optString(p, "brewStyle")
        let defaultDoseMg = try optInt64(p, "defaultDoseMg")
        let rating = try optInt64(p, "rating").map { v -> Int in
            guard (1...5).contains(v) else { throw DomainProposalValidationError.invalidArguments("Invalid rating") }
            return Int(v)
        }
        let brewNotes = try optString(p, "brewNotes")
        let lotCode = try optString(p, "lotCode")
        let priceCents = try optInt64(p, "priceCents")
        let currency = try optString(p, "currency")
        let storageStatus = try optString(p, "storageStatus")
        let remark = try optString(p, "remark")
        let defaultCurveId = try optString(p, "defaultCurveId")

        guard DomainProposalTextPolicy.isSafeSingleLine(
            beanName,
            maxChars: kind == .beanEdit ? BeanMetadataStore.maxDisplayNameChars : 200
        ) else {
            throw DomainProposalValidationError.invalidArguments("Unsafe beanName")
        }
        for date in [purchased, roasted, opened].compactMap({ $0 }) {
            guard DomainProposalTextPolicy.isValidISODate(date) else {
                throw DomainProposalValidationError.invalidArguments("Invalid ISO date")
            }
        }

        let hasAnyV3 = batchId != nil || roaster != nil || country != nil || region != nil
            || farm != nil || process != nil || variety != nil || altitude != nil
            || roastLevel != nil || agtron != nil || restDays != nil || peakDays != nil
            || brewStyle != nil || defaultDoseMg != nil || rating != nil || brewNotes != nil
            || lotCode != nil || priceCents != nil || currency != nil || storageStatus != nil
            || remark != nil || defaultCurveId != nil

        let b = try baseline.map(parseJSONObject)
        var prevFlavor: String? = nil
        var editBaseline: DomainBeanEditSnapshot? = nil

        switch kind {
        case .beanCreate:
            guard op == "create_bean_batch", beanId == nil, batchId == nil, b == nil,
                  let initialMg, (1...100_000_000).contains(initialMg) else {
                throw DomainProposalValidationError.invalidArguments("Invalid create_bean_batch card")
            }
        case .beanAddBatch:
            guard op == "add_batch_to_bean",
                  let beanId, !beanId.isEmpty, beanId.utf16.count <= 256,
                  batchId == nil,
                  let initialMg, (1...100_000_000).contains(initialMg),
                  let b, Set(b.keys) == Set(["beanId", "beanName", "previousFlavor"]),
                  (b["beanId"] as? String) == beanId,
                  (b["beanName"] as? String) == beanName else {
                throw DomainProposalValidationError.invalidArguments("Invalid add_batch_to_bean card")
            }
            prevFlavor = try optString(b, "previousFlavor")
        case .beanFlavor:
            guard op == "update_bean_flavor",
                  let beanId, !beanId.isEmpty, beanId.utf16.count <= 256,
                  initialMg == nil, purchased == nil, roasted == nil, opened == nil, flavor != nil, !hasAnyV3,
                  let b, Set(b.keys) == Set(["beanId", "beanName", "previousFlavor"]),
                  (b["beanId"] as? String) == beanId,
                  (b["beanName"] as? String) == beanName else {
                throw DomainProposalValidationError.invalidArguments("Invalid update_bean_flavor card")
            }
            prevFlavor = try optString(b, "previousFlavor")
        case .beanEdit:
            guard op == "edit_bean_batch",
                  let beanId, !beanId.isEmpty, beanId.utf16.count <= 256,
                  let batchId, !batchId.isEmpty, batchId.utf16.count <= 256,
                  initialMg == nil, purchased == nil,
                  let b, Set(b.keys) == Set(["beanId", "batchId", "before"]),
                  (b["beanId"] as? String) == beanId,
                  (b["batchId"] as? String) == batchId,
                  let beforeObj = b["before"] as? [String: Any] else {
                throw DomainProposalValidationError.invalidArguments("Invalid edit_bean_batch card")
            }
            let snapshot = try decodeBeanEditSnapshot(beforeObj)
            editBaseline = snapshot
            prevFlavor = snapshot.flavorNotes.isEmpty ? nil : snapshot.flavorNotes
        default:
            throw DomainProposalValidationError.invalidArguments("Unexpected bean card kind")
        }

        return DomainBeanProposal(
            operation: op,
            beanId: beanId,
            beanName: beanName,
            initialMg: initialMg,
            flavorNotes: flavor,
            purchasedOn: purchased,
            roastedOn: roasted,
            openedOn: opened,
            previousFlavor: prevFlavor,
            batchId: batchId,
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
            defaultDoseMg: defaultDoseMg,
            rating: rating,
            brewNotes: brewNotes,
            lotCode: lotCode,
            priceCents: priceCents,
            currency: currency,
            storageStatus: storageStatus,
            remark: remark,
            defaultCurveId: defaultCurveId,
            editBaseline: editBaseline
        )
    }

    private static func decodeSequence(
        kind: Kind,
        payload: String,
        baseline: String?,
        expectedRevision: Int64
    ) throws -> DomainSequenceProposal {
        let p = try parseJSONObject(payload)
        guard Set(p.keys) == Set(["operation", "sourcePresetId", "after"]),
              let op = try optString(p, "operation"),
              let afterRaw = try optString(p, "after") else {
            throw DomainProposalValidationError.invalidArguments("Invalid sequence card payload")
        }
        let sourcePresetId = try optString(p, "sourcePresetId")
        let after: CurveSequenceDocument
        do {
            after = try CurveSequenceDocument.decode(afterRaw)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid sequence after document: \(error)")
        }
        guard after.isUserEditable, DomainProposalTextPolicy.isSafeSingleLine(after.name, maxChars: 100) else {
            throw DomainProposalValidationError.invalidArguments("Sequence must be editable with safe name")
        }
        let before: CurveSequenceDocument?
        if let baseline {
            let bObj = try parseJSONObject(baseline)
            guard Set(bObj.keys) == Set(["before"]), let beforeRaw = try optString(bObj, "before") else {
                throw DomainProposalValidationError.invalidArguments("Invalid sequence baseline")
            }
            do {
                before = try CurveSequenceDocument.decode(beforeRaw)
            } catch {
                throw DomainProposalValidationError.invalidArguments("Invalid sequence before document: \(error)")
            }
        } else {
            before = nil
        }

        switch kind {
        case .sequenceCreate:
            guard op == "create", sourcePresetId == nil, before == nil else {
                throw DomainProposalValidationError.invalidArguments("Invalid sequence create card")
            }
        case .sequenceReplace:
            guard op == "replace", sourcePresetId == nil, let before, before.isUserEditable, before.id == after.id else {
                throw DomainProposalValidationError.invalidArguments("Invalid sequence replace card")
            }
        case .sequenceCopyPreset:
            guard op == "copy_from_preset",
                  let sourcePresetId, CurveSequenceDocument.isPresetId(sourcePresetId),
                  let before, before.isPreset, before.id == sourcePresetId else {
                throw DomainProposalValidationError.invalidArguments("Invalid sequence copy_from_preset card")
            }
        default:
            throw DomainProposalValidationError.invalidArguments("Unexpected sequence card kind")
        }

        return DomainSequenceProposal(
            operation: op,
            sourcePresetId: sourcePresetId,
            before: before,
            after: after,
            expectedRevision: expectedRevision
        )
    }

    private static func decodeReview(payload: String, baseline: String?) throws -> DomainBrewReviewProposal {
        let p = try parseJSONObject(payload)
        guard Set(p.keys) == Set(["shotId", "curveId", "startedAtMs", "after"]),
              let baseline else {
            throw DomainProposalValidationError.invalidArguments("Invalid brew review card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["before"]),
              let shotId = try optString(p, "shotId"),
              ExtractionSamplesProjection.isValidShotId(shotId),
              let curveId = try optString(p, "curveId"),
              !curveId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              curveId.utf16.count <= 256,
              let startedAtMs = try optInt64(p, "startedAtMs"), startedAtMs >= 0,
              let beforeObj = b["before"] as? [String: Any],
              let afterObj = p["after"] as? [String: Any] else {
            throw DomainProposalValidationError.invalidArguments("Malformed brew review card fields")
        }
        let before = try decodeNotes(beforeObj)
        let after = try decodeNotes(afterObj)
        guard before != after else {
            throw DomainProposalValidationError.invalidArguments("Review card requires at least one change")
        }
        return DomainBrewReviewProposal(
            shotId: shotId,
            curveId: curveId,
            startedAtMs: startedAtMs,
            before: before,
            after: after
        )
    }

    private static func parseJSONObject(_ raw: String) throws -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let obj = parsed as? [String: Any] else {
            throw DomainProposalValidationError.invalidArguments("Invalid JSON object")
        }
        return obj
    }

    private static func optString(_ obj: [String: Any], _ key: String) throws -> String? {
        guard let raw = obj[key], !(raw is NSNull) else { return nil }
        guard let str = raw as? String else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be string")
        }
        return str
    }

    private static func optInt64(_ obj: [String: Any], _ key: String) throws -> Int64? {
        guard let raw = obj[key], !(raw is NSNull) else { return nil }
        do {
            return try StrictJSON.requireExactInt64(raw, label: key)
        } catch {
            throw DomainProposalValidationError.invalidArguments("\(key) must be integer")
        }
    }
}
