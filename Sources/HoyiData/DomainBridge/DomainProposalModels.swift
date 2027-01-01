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
        jsonString(error: nil)
    }

    public func jsonString(error: String?) -> String {
        let sanitized: String?
        if self != .awaitingEditor, let raw = error {
            let cleaned = raw
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                sanitized = String(cleaned.prefix(240))
            } else {
                sanitized = nil
            }
        } else {
            sanitized = nil
        }
        guard let sanitized else {
            return "{\"status\":\"\(rawValue)\",\"saved\":false}"
        }
        guard let encodedError = try? JSONSerialization.data(withJSONObject: [sanitized], options: [.withoutEscapingSlashes]),
              let arrText = String(data: encodedError, encoding: .utf8),
              arrText.count >= 2 else {
            return "{\"status\":\"\(rawValue)\",\"saved\":false}"
        }
        let jsonStringLiteral = String(arrText.dropFirst().dropLast())
        return "{\"status\":\"\(rawValue)\",\"saved\":false,\"error\":\(jsonStringLiteral)}"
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

    public static func isValidAdvancedPresetCurveId(_ id: String) -> Bool {
        guard !id.contains("\n"), !id.contains("\r") else { return false }
        return AdvancedCurveProfile.isPresetId(id)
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

    /// Canonical source tag for `copy_from_factory` (`"factory-v3"` or `"advanced-preset"`), or `nil`.
    public var factorySourceTag: String? {
        guard let factorySourceId else { return nil }
        if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(factorySourceId) {
            return "advanced-preset"
        }
        if DomainProposalTextPolicy.isValidFactoryCurveId(factorySourceId) {
            return "factory-v3"
        }
        return nil
    }

    /// Single-line proposal inbox summary shared across HOYI.AI and Open MCP.
    public func inboxSummary() -> String {
        if let adv = after.advancedProfile {
            return "\(after.temperatureC)°C · advanced · \(adv.stages.count) stages"
        }
        let waterMl = after.totalWaterLimitMl ?? (after.assignedWaterTenthsMl / 10)
        return "\(after.temperatureC)°C · \(after.controlMode.rawValue) · \(after.stages.count) stages · \(waterMl) mL"
    }
}

/// Complete 26-field baseline snapshot for `edit_bean_batch` anti-ABA validation.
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
    public let lastGrind: String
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
        lastGrind: String = "",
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
        self.lastGrind = lastGrind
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
            lastGrind: beanMeta.lastGrind,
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
    public let lastGrind: String?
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
        lastGrind: String? = nil,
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
        self.lastGrind = lastGrind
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
            || defaultDoseMg != nil || !(lastGrind?.isEmpty ?? true) || defaultCurveId != nil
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

// MARK: - V2 Direct-Apply & Destructive Proposal Models

public struct DomainStockAdjustItem: Equatable, Sendable {
    public let batchId: String
    public let beanId: String
    public let beanName: String
    public let currentMg: Int64
    public let targetMg: Int64
    public let reason: String
    public let markDone: Bool
    public let previousArchived: Bool
    public let previousStatus: String

    public var deltaMg: Int64 { targetMg - currentMg }

    public init(
        batchId: String,
        beanId: String,
        beanName: String,
        currentMg: Int64,
        targetMg: Int64,
        reason: String,
        markDone: Bool,
        previousArchived: Bool,
        previousStatus: String
    ) {
        self.batchId = batchId
        self.beanId = beanId
        self.beanName = beanName
        self.currentMg = currentMg
        self.targetMg = targetMg
        self.reason = reason
        self.markDone = markDone
        self.previousArchived = previousArchived
        self.previousStatus = previousStatus
    }
}

public struct DomainStockAdjustProposal: Equatable, Sendable {
    public static let maxItems = 10
    public let items: [DomainStockAdjustItem]

    public init(items: [DomainStockAdjustItem]) {
        self.items = items
    }
}

public struct DomainBeanLifecycleItem: Equatable, Sendable {
    public let batchId: String
    public let beanId: String
    public let beanName: String
    public let balanceMg: Int64
    public let shotCount: Int
    public let isDefaultBean: Bool
    public let previousArchived: Bool
    public let previousStatus: String
    public let previousDeleted: Bool

    public init(
        batchId: String,
        beanId: String,
        beanName: String,
        balanceMg: Int64,
        shotCount: Int,
        isDefaultBean: Bool,
        previousArchived: Bool,
        previousStatus: String,
        previousDeleted: Bool
    ) {
        self.batchId = batchId
        self.beanId = beanId
        self.beanName = beanName
        self.balanceMg = balanceMg
        self.shotCount = shotCount
        self.isDefaultBean = isDefaultBean
        self.previousArchived = previousArchived
        self.previousStatus = previousStatus
        self.previousDeleted = previousDeleted
    }
}

public struct DomainBeanLifecycleProposal: Equatable, Sendable {
    public static let maxItems = 20
    public let action: String // "mark_done" | "restore" | "delete"
    public let zeroRemaining: Bool
    public let reason: String?
    public let items: [DomainBeanLifecycleItem]

    public init(
        action: String,
        zeroRemaining: Bool,
        reason: String?,
        items: [DomainBeanLifecycleItem]
    ) {
        self.action = action
        self.zeroRemaining = zeroRemaining
        self.reason = reason
        self.items = items
    }
}

public struct DomainDefaultBeanProposal: Equatable, Sendable {
    public let clear: Bool
    public let beanId: String?
    public let beanName: String?
    public let preferredBatchId: String?
    public let doseMg: Int64?
    public let previousBeanId: String?
    public let previousBeanName: String?
    public let previousBatchId: String?
    public let previousDoseMg: Int64?

    public init(
        clear: Bool,
        beanId: String?,
        beanName: String?,
        preferredBatchId: String?,
        doseMg: Int64?,
        previousBeanId: String?,
        previousBeanName: String?,
        previousBatchId: String?,
        previousDoseMg: Int64?
    ) {
        self.clear = clear
        self.beanId = beanId
        self.beanName = beanName
        self.preferredBatchId = preferredBatchId
        self.doseMg = doseMg
        self.previousBeanId = previousBeanId
        self.previousBeanName = previousBeanName
        self.previousBatchId = previousBatchId
        self.previousDoseMg = previousDoseMg
    }
}

public struct DomainBeanPreparationProposal: Equatable, Sendable {
    public let clear: Bool
    public let batchId: String?
    public let beanId: String?
    public let beanName: String?
    public let doseMg: Int64?
    public let previousBatchId: String?
    public let previousBeanName: String?
    public let previousDoseMg: Int64?

    public init(
        clear: Bool,
        batchId: String?,
        beanId: String?,
        beanName: String?,
        doseMg: Int64?,
        previousBatchId: String?,
        previousBeanName: String?,
        previousDoseMg: Int64?
    ) {
        self.clear = clear
        self.batchId = batchId
        self.beanId = beanId
        self.beanName = beanName
        self.doseMg = doseMg
        self.previousBatchId = previousBatchId
        self.previousBeanName = previousBeanName
        self.previousDoseMg = previousDoseMg
    }
}

public struct DomainShotCleanupItem: Equatable, Sendable {
    public let shotId: String
    public let curveId: String
    public let curveName: String
    public let startedAtMs: Int64
    public let beanName: String?
    public let revertBeans: Bool
    public let refundableMg: Int64

    public init(
        shotId: String,
        curveId: String,
        curveName: String,
        startedAtMs: Int64,
        beanName: String?,
        revertBeans: Bool,
        refundableMg: Int64
    ) {
        self.shotId = shotId
        self.curveId = curveId
        self.curveName = curveName
        self.startedAtMs = startedAtMs
        self.beanName = beanName
        self.revertBeans = revertBeans
        self.refundableMg = refundableMg
    }
}

public struct DomainShotCleanupProposal: Equatable, Sendable {
    public static let maxItems = 10
    public let items: [DomainShotCleanupItem]

    public init(items: [DomainShotCleanupItem]) {
        self.items = items
    }
}

public struct DomainCurveMetaProposal: Equatable, Sendable {
    public let curveId: String
    public let beforeName: String
    public let afterName: String
    public let beforeCategory: String?
    public let afterCategory: String?
    public let expectedDocumentJSON: String

    public init(
        curveId: String,
        beforeName: String,
        afterName: String,
        beforeCategory: String?,
        afterCategory: String?,
        expectedDocumentJSON: String
    ) {
        self.curveId = curveId
        self.beforeName = beforeName
        self.afterName = afterName
        self.beforeCategory = beforeCategory
        self.afterCategory = afterCategory
        self.expectedDocumentJSON = expectedDocumentJSON
    }

    /// Reconstructs the updated `CustomCurveDocument` with `afterName` and `afterCategory` applied
    /// while preserving all recipe fields including Schema 4 `advancedProfile`.
    public func updatedDocument() throws -> CustomCurveDocument {
        let expectedDoc = try CustomCurveDocument.decode(expectedDocumentJSON)
        guard expectedDoc.id == curveId else {
            throw DomainProposalValidationError.invalidArguments("Curve meta expectedDocument ID mismatch")
        }
        let updated = Self.applying(name: afterName, category: afterCategory, to: expectedDoc)
        do {
            try updated.validate()
        } catch {
            throw DomainProposalValidationError.invalidArguments("Updated curve metadata failed validation: \(error)")
        }
        return updated
    }

    /// Returns a copy of `document` with updated `name` and `category`, preserving Schema 1–4 fields
    /// (including `configuration` and `advancedProfile`).
    public static func applying(
        name: String,
        category: String?,
        to document: CustomCurveDocument
    ) -> CustomCurveDocument {
        CustomCurveDocument(
            id: document.id,
            name: name,
            temperatureC: document.temperatureC,
            targetHundredthsGram: document.targetHundredthsGram,
            controlMode: document.controlMode,
            stages: document.stages,
            totalWaterLimitMl: document.totalWaterLimitMl,
            configuration: document.configuration,
            category: category,
            advancedProfile: document.advancedProfile
        )
    }
}

public struct DomainCurveDeleteProposal: Equatable, Sendable {
    public let targetId: String
    public let isSequence: Bool
    public let name: String
    public let affectedSlots: [Int]
    public let expectedDocumentJSON: String

    public init(
        targetId: String,
        isSequence: Bool,
        name: String,
        affectedSlots: [Int],
        expectedDocumentJSON: String
    ) {
        self.targetId = targetId
        self.isSequence = isSequence
        self.name = name
        self.affectedSlots = affectedSlots
        self.expectedDocumentJSON = expectedDocumentJSON
    }
}

public struct DomainPresetSlotProposal: Equatable, Sendable {
    public let slot: Int
    public let beforeCurveId: String?
    public let beforeCurveName: String?
    public let afterCurveId: String?
    public let afterCurveName: String?

    public init(
        slot: Int,
        beforeCurveId: String?,
        beforeCurveName: String?,
        afterCurveId: String?,
        afterCurveName: String?
    ) {
        self.slot = slot
        self.beforeCurveId = beforeCurveId
        self.beforeCurveName = beforeCurveName
        self.afterCurveId = afterCurveId
        self.afterCurveName = afterCurveName
    }
}

// MARK: - Persisted Display-Only Action Card (SHA-256 Fingerprinted, Zero Write Authority)

public struct DomainActionCard: Equatable, Sendable, CustomStringConvertible {
    public enum Domain: String, Equatable, Sendable {
        case bean = "BEAN"
        case sequence = "SEQUENCE"
        case brewReview = "BREW_REVIEW"
        case curve = "CURVE"
        case presetSlot = "PRESET_SLOT"
    }

    public enum Kind: String, Equatable, Sendable {
        case beanCreate = "BEAN_CREATE"
        case beanAddBatch = "BEAN_ADD_BATCH"
        case beanFlavor = "BEAN_FLAVOR"
        case beanEdit = "BEAN_EDIT"
        case beanStockAdjust = "BEAN_STOCK_ADJUST"
        case beanMarkDone = "BEAN_MARK_DONE"
        case beanRestore = "BEAN_RESTORE"
        case beanDelete = "BEAN_DELETE"
        case beanDefault = "BEAN_DEFAULT"
        case beanPreparation = "BEAN_PREPARATION"
        case sequenceCreate = "SEQUENCE_CREATE"
        case sequenceReplace = "SEQUENCE_REPLACE"
        case sequenceCopyPreset = "SEQUENCE_COPY_PRESET"
        case brewReview = "BREW_REVIEW"
        case shotCleanup = "SHOT_CLEANUP"
        case curveMeta = "CURVE_META"
        case curveDelete = "CURVE_DELETE"
        case presetSlot = "PRESET_SLOT"

        public var domain: Domain {
            switch self {
            case .beanCreate, .beanAddBatch, .beanFlavor, .beanEdit,
                 .beanStockAdjust, .beanMarkDone, .beanRestore, .beanDelete,
                 .beanDefault, .beanPreparation:
                return .bean
            case .sequenceCreate, .sequenceReplace, .sequenceCopyPreset:
                return .sequence
            case .brewReview, .shotCleanup:
                return .brewReview
            case .curveMeta, .curveDelete:
                return .curve
            case .presetSlot:
                return .presetSlot
            }
        }

        public var isLightweightDirectApply: Bool {
            switch self {
            case .beanStockAdjust, .beanMarkDone, .beanRestore, .beanDefault,
                 .beanPreparation, .curveMeta, .presetSlot:
                return true
            default:
                return false
            }
        }

        public var isDangerConfirm: Bool {
            switch self {
            case .beanDelete, .shotCleanup, .curveDelete:
                return true
            default:
                return false
            }
        }

        public var supportsInlineUndo: Bool {
            isLightweightDirectApply || isDangerConfirm
        }
    }

    public static let maxCardsPerTurn = 6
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
        if let v = proposal.lastGrind { payloadObj["lastGrind"] = v }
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

    public static func stockAdjust(_ proposal: DomainStockAdjustProposal) throws -> DomainActionCard {
        let (payload, baseline) = try encodeStockAdjust(proposal)
        return try make(kind: .beanStockAdjust, payload: payload, baseline: baseline)
    }

    public static func beanLifecycle(_ proposal: DomainBeanLifecycleProposal) throws -> DomainActionCard {
        let kind: Kind
        switch proposal.action {
        case "mark_done": kind = .beanMarkDone
        case "restore": kind = .beanRestore
        case "delete": kind = .beanDelete
        default: throw DomainProposalValidationError.invalidArguments("Unsupported lifecycle action: \(proposal.action)")
        }
        let (payload, baseline) = try encodeBeanLifecycle(proposal)
        return try make(kind: kind, payload: payload, baseline: baseline)
    }

    public static func defaultBean(_ proposal: DomainDefaultBeanProposal) throws -> DomainActionCard {
        let (payload, baseline) = encodeDefaultBean(proposal)
        return try make(kind: .beanDefault, payload: payload, baseline: baseline)
    }

    public static func beanPreparation(_ proposal: DomainBeanPreparationProposal) throws -> DomainActionCard {
        let (payload, baseline) = encodeBeanPreparation(proposal)
        return try make(kind: .beanPreparation, payload: payload, baseline: baseline)
    }

    public static func shotCleanup(_ proposal: DomainShotCleanupProposal) throws -> DomainActionCard {
        let (payload, baseline) = try encodeShotCleanup(proposal)
        return try make(kind: .shotCleanup, payload: payload, baseline: baseline)
    }

    public static func curveMeta(_ proposal: DomainCurveMetaProposal) throws -> DomainActionCard {
        let (payload, baseline) = encodeCurveMeta(proposal)
        return try make(kind: .curveMeta, payload: payload, baseline: baseline)
    }

    public static func curveDelete(_ proposal: DomainCurveDeleteProposal) throws -> DomainActionCard {
        let (payload, baseline) = encodeCurveDelete(proposal)
        return try make(kind: .curveDelete, payload: payload, baseline: baseline)
    }

    public static func presetSlot(_ proposal: DomainPresetSlotProposal) throws -> DomainActionCard {
        let (payload, baseline) = try encodePresetSlot(proposal)
        return try make(kind: .presetSlot, payload: payload, baseline: baseline)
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
        guard kind == .beanCreate || kind == .beanAddBatch || kind == .beanFlavor || kind == .beanEdit else { return nil }
        return try Self.decodeBean(kind: kind, payload: payloadJSON, baseline: baselineJSON)
    }

    public func sequenceProposal(expectedRevision: Int64 = 0) throws -> DomainSequenceProposal? {
        guard domain == .sequence else { return nil }
        return try Self.decodeSequence(kind: kind, payload: payloadJSON, baseline: baselineJSON, expectedRevision: expectedRevision)
    }

    public func reviewProposal() throws -> DomainBrewReviewProposal? {
        guard kind == .brewReview else { return nil }
        return try Self.decodeReview(payload: payloadJSON, baseline: baselineJSON)
    }

    public func stockAdjustProposal() throws -> DomainStockAdjustProposal? {
        guard kind == .beanStockAdjust else { return nil }
        return try Self.decodeStockAdjust(payload: payloadJSON, baseline: baselineJSON)
    }

    public func beanLifecycleProposal() throws -> DomainBeanLifecycleProposal? {
        let expectedAction: String
        switch kind {
        case .beanMarkDone: expectedAction = "mark_done"
        case .beanRestore: expectedAction = "restore"
        case .beanDelete: expectedAction = "delete"
        default: return nil
        }
        return try Self.decodeBeanLifecycle(expectedAction: expectedAction, payload: payloadJSON, baseline: baselineJSON)
    }

    public func defaultBeanProposal() throws -> DomainDefaultBeanProposal? {
        guard kind == .beanDefault else { return nil }
        return try Self.decodeDefaultBean(payload: payloadJSON, baseline: baselineJSON)
    }

    public func beanPreparationProposal() throws -> DomainBeanPreparationProposal? {
        guard kind == .beanPreparation else { return nil }
        return try Self.decodeBeanPreparation(payload: payloadJSON, baseline: baselineJSON)
    }

    public func shotCleanupProposal() throws -> DomainShotCleanupProposal? {
        guard kind == .shotCleanup else { return nil }
        return try Self.decodeShotCleanup(payload: payloadJSON, baseline: baselineJSON)
    }

    public func curveMetaProposal() throws -> DomainCurveMetaProposal? {
        guard kind == .curveMeta else { return nil }
        return try Self.decodeCurveMeta(payload: payloadJSON, baseline: baselineJSON)
    }

    public func curveDeleteProposal() throws -> DomainCurveDeleteProposal? {
        guard kind == .curveDelete else { return nil }
        return try Self.decodeCurveDelete(payload: payloadJSON, baseline: baselineJSON)
    }

    public func presetSlotProposal() throws -> DomainPresetSlotProposal? {
        guard kind == .presetSlot else { return nil }
        return try Self.decodePresetSlot(payload: payloadJSON, baseline: baselineJSON)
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
        "roastLevel", "agtron", "restDays", "peakDays", "brewStyle", "defaultDoseMg", "lastGrind",
        "rating", "brewNotes", "lotCode", "priceCents", "currency", "storageStatus", "remark",
        "defaultCurveId",
    ]
    private static let allowedBeanKeys: Set<String> = requiredBeanKeys.union(optionalBeanV3Keys)
    private static let allowedEditSnapshotKeys: Set<String> = [
        "beanName", "flavorNotes", "roaster", "country", "region", "farm", "process", "variety",
        "altitude", "roastLevel", "agtron", "restDays", "peakDays", "brewStyle", "defaultDoseMg",
        "lastGrind", "rating", "brewNotes", "lotCode", "priceCents", "currency", "storageStatus",
        "remark", "roastedOn", "openedOn", "defaultCurveId",
    ]

    private static func make(kind: Kind, payload: String, baseline: String?) throws -> DomainActionCard {
        guard payload.utf8.count <= maxPayloadBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxPayloadBytes)
        }
        if let baseline, baseline.utf8.count > maxBaselineBytes {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxBaselineBytes)
        }
        switch kind {
        case .beanCreate, .beanAddBatch, .beanFlavor, .beanEdit:
            _ = try decodeBean(kind: kind, payload: payload, baseline: baseline)
        case .beanStockAdjust:
            _ = try decodeStockAdjust(payload: payload, baseline: baseline)
        case .beanMarkDone:
            _ = try decodeBeanLifecycle(expectedAction: "mark_done", payload: payload, baseline: baseline)
        case .beanRestore:
            _ = try decodeBeanLifecycle(expectedAction: "restore", payload: payload, baseline: baseline)
        case .beanDelete:
            _ = try decodeBeanLifecycle(expectedAction: "delete", payload: payload, baseline: baseline)
        case .beanDefault:
            _ = try decodeDefaultBean(payload: payload, baseline: baseline)
        case .beanPreparation:
            _ = try decodeBeanPreparation(payload: payload, baseline: baseline)
        case .sequenceCreate, .sequenceReplace, .sequenceCopyPreset:
            _ = try decodeSequence(kind: kind, payload: payload, baseline: baseline, expectedRevision: 0)
        case .brewReview:
            _ = try decodeReview(payload: payload, baseline: baseline)
        case .shotCleanup:
            _ = try decodeShotCleanup(payload: payload, baseline: baseline)
        case .curveMeta:
            _ = try decodeCurveMeta(payload: payload, baseline: baseline)
        case .curveDelete:
            _ = try decodeCurveDelete(payload: payload, baseline: baseline)
        case .presetSlot:
            _ = try decodePresetSlot(payload: payload, baseline: baseline)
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
        if !s.lastGrind.isEmpty { obj["lastGrind"] = s.lastGrind }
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
        let lastGrind = try optString(obj, "lastGrind") ?? ""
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
            lastGrind: lastGrind,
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
        let lastGrind = try optString(p, "lastGrind")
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
            || brewStyle != nil || defaultDoseMg != nil || lastGrind != nil || rating != nil || brewNotes != nil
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
            lastGrind: lastGrind,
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

    // MARK: - V2 Action Card Codecs

    private static func encodeStockAdjust(_ proposal: DomainStockAdjustProposal) throws -> (String, String) {
        guard (1...DomainStockAdjustProposal.maxItems).contains(proposal.items.count) else {
            throw DomainProposalValidationError.invalidArguments("Stock adjust requires 1..\(DomainStockAdjustProposal.maxItems) items")
        }
        var itemsArr: [[String: Any]] = []
        var baseArr: [[String: Any]] = []
        for item in proposal.items {
            itemsArr.append([
                "batchId": item.batchId,
                "beanId": item.beanId,
                "beanName": item.beanName,
                "currentMg": item.currentMg,
                "targetMg": item.targetMg,
                "reason": item.reason,
                "markDone": item.markDone,
            ])
            baseArr.append([
                "batchId": item.batchId,
                "balanceMg": item.currentMg,
                "archived": item.previousArchived,
                "storageStatus": item.previousStatus,
            ])
        }
        return (
            DomainReadOnlyQuery.serializeObject(["items": itemsArr]),
            DomainReadOnlyQuery.serializeObject(["before": baseArr])
        )
    }

    private static func decodeStockAdjust(payload: String, baseline: String?) throws -> DomainStockAdjustProposal {
        let p = try parseJSONObject(payload)
        guard let baseline, Set(p.keys) == Set(["items"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid stock adjust card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["before"]),
              let arr = p["items"] as? [[String: Any]],
              let baseArr = b["before"] as? [[String: Any]],
              (1...DomainStockAdjustProposal.maxItems).contains(arr.count),
              arr.count == baseArr.count else {
            throw DomainProposalValidationError.invalidArguments("Malformed stock adjust items")
        }
        var seen = Set<String>()
        var items: [DomainStockAdjustItem] = []
        for idx in 0..<arr.count {
            let o = arr[idx]
            let bo = baseArr[idx]
            let batchId = try reqBoundedString(o, "batchId", maxChars: 256)
            guard seen.insert(batchId).inserted,
                  try reqBoundedString(bo, "batchId", maxChars: 256) == batchId else {
                throw DomainProposalValidationError.invalidArguments("Duplicate or mismatched stock adjust batchId")
            }
            let currentMg = try reqInt64(o, "currentMg")
            guard currentMg >= 0, try reqInt64(bo, "balanceMg") == currentMg else {
                throw DomainProposalValidationError.invalidArguments("Invalid stock adjust currentMg")
            }
            let targetMg = try reqInt64(o, "targetMg")
            guard (0...100_000_000).contains(targetMg) else {
                throw DomainProposalValidationError.invalidArguments("targetMg out of range")
            }
            let reason = try reqBoundedString(o, "reason", maxChars: 300)
            let markDone = try reqBool(o, "markDone")
            items.append(DomainStockAdjustItem(
                batchId: batchId,
                beanId: try reqBoundedString(o, "beanId", maxChars: 256),
                beanName: try reqBoundedString(o, "beanName", maxChars: 200),
                currentMg: currentMg,
                targetMg: targetMg,
                reason: reason,
                markDone: markDone,
                previousArchived: try reqBool(bo, "archived"),
                previousStatus: try reqBoundedString(bo, "storageStatus", maxChars: 16)
            ))
        }
        return DomainStockAdjustProposal(items: items)
    }

    private static func encodeBeanLifecycle(_ proposal: DomainBeanLifecycleProposal) throws -> (String, String) {
        guard ["mark_done", "restore", "delete"].contains(proposal.action),
              (1...DomainBeanLifecycleProposal.maxItems).contains(proposal.items.count) else {
            throw DomainProposalValidationError.invalidArguments("Invalid bean lifecycle proposal")
        }
        var itemsArr: [[String: Any]] = []
        var baseArr: [[String: Any]] = []
        for item in proposal.items {
            itemsArr.append([
                "batchId": item.batchId,
                "beanId": item.beanId,
                "beanName": item.beanName,
                "balanceMg": item.balanceMg,
                "shotCount": item.shotCount,
                "isDefaultBean": item.isDefaultBean,
            ])
            baseArr.append([
                "batchId": item.batchId,
                "balanceMg": item.balanceMg,
                "archived": item.previousArchived,
                "storageStatus": item.previousStatus,
                "deleted": item.previousDeleted,
            ])
        }
        let payload = DomainReadOnlyQuery.serializeObject([
            "action": proposal.action,
            "zeroRemaining": proposal.zeroRemaining,
            "reason": proposal.reason ?? NSNull(),
            "items": itemsArr,
        ])
        let baseline = DomainReadOnlyQuery.serializeObject(["before": baseArr])
        return (payload, baseline)
    }

    private static func decodeBeanLifecycle(
        expectedAction: String,
        payload: String,
        baseline: String?
    ) throws -> DomainBeanLifecycleProposal {
        let p = try parseJSONObject(payload)
        guard let baseline,
              Set(p.keys) == Set(["action", "zeroRemaining", "reason", "items"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid bean lifecycle card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["before"]),
              try reqBoundedString(p, "action", maxChars: 32) == expectedAction,
              let arr = p["items"] as? [[String: Any]],
              let baseArr = b["before"] as? [[String: Any]],
              (1...DomainBeanLifecycleProposal.maxItems).contains(arr.count),
              arr.count == baseArr.count else {
            throw DomainProposalValidationError.invalidArguments("Malformed bean lifecycle items")
        }
        let zeroRemaining = try reqBool(p, "zeroRemaining")
        let reason = try optBoundedString(p, "reason", maxChars: 300)
        var seen = Set<String>()
        var items: [DomainBeanLifecycleItem] = []
        for idx in 0..<arr.count {
            let o = arr[idx]
            let bo = baseArr[idx]
            let batchId = try reqBoundedString(o, "batchId", maxChars: 256)
            guard seen.insert(batchId).inserted,
                  try reqBoundedString(bo, "batchId", maxChars: 256) == batchId else {
                throw DomainProposalValidationError.invalidArguments("Duplicate or mismatched lifecycle batchId")
            }
            let balanceMg = try reqInt64(o, "balanceMg")
            guard balanceMg >= 0, try reqInt64(bo, "balanceMg") == balanceMg else {
                throw DomainProposalValidationError.invalidArguments("Invalid lifecycle balanceMg")
            }
            let shotCount = try reqInt64(o, "shotCount")
            guard (0...1_000_000).contains(shotCount) else {
                throw DomainProposalValidationError.invalidArguments("Invalid lifecycle shotCount")
            }
            items.append(DomainBeanLifecycleItem(
                batchId: batchId,
                beanId: try reqBoundedString(o, "beanId", maxChars: 256),
                beanName: try reqBoundedString(o, "beanName", maxChars: 200),
                balanceMg: balanceMg,
                shotCount: Int(shotCount),
                isDefaultBean: try reqBool(o, "isDefaultBean"),
                previousArchived: try reqBool(bo, "archived"),
                previousStatus: try reqBoundedString(bo, "storageStatus", maxChars: 16),
                previousDeleted: try reqBool(bo, "deleted")
            ))
        }
        return DomainBeanLifecycleProposal(
            action: expectedAction,
            zeroRemaining: zeroRemaining,
            reason: reason,
            items: items
        )
    }

    private static func encodeDefaultBean(_ proposal: DomainDefaultBeanProposal) -> (String, String) {
        let payload = DomainReadOnlyQuery.serializeObject([
            "clear": proposal.clear,
            "beanId": proposal.beanId ?? NSNull(),
            "beanName": proposal.beanName ?? NSNull(),
            "preferredBatchId": proposal.preferredBatchId ?? NSNull(),
            "doseMg": proposal.doseMg ?? NSNull(),
        ])
        let baseline = DomainReadOnlyQuery.serializeObject([
            "beanId": proposal.previousBeanId ?? NSNull(),
            "beanName": proposal.previousBeanName ?? NSNull(),
            "preferredBatchId": proposal.previousBatchId ?? NSNull(),
            "doseMg": proposal.previousDoseMg ?? NSNull(),
        ])
        return (payload, baseline)
    }

    private static func decodeDefaultBean(payload: String, baseline: String?) throws -> DomainDefaultBeanProposal {
        let p = try parseJSONObject(payload)
        guard let baseline,
              Set(p.keys) == Set(["clear", "beanId", "beanName", "preferredBatchId", "doseMg"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid default bean card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["beanId", "beanName", "preferredBatchId", "doseMg"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid default bean baseline")
        }
        let clear = try reqBool(p, "clear")
        let beanId = try optBoundedString(p, "beanId", maxChars: 256)
        let beanName = try optBoundedString(p, "beanName", maxChars: 200)
        let preferredBatchId = try optBoundedString(p, "preferredBatchId", maxChars: 256)
        let doseMg = try optInt64(p, "doseMg")
        if let doseMg, !(1...BeanMetadataStore.maxDoseMg).contains(doseMg) {
            throw DomainProposalValidationError.invalidArguments("Invalid default bean doseMg")
        }
        if clear {
            guard beanId == nil else {
                throw DomainProposalValidationError.invalidArguments("clear default bean cannot include beanId")
            }
        } else {
            guard let beanId, !beanId.isEmpty, let beanName, !beanName.isEmpty else {
                throw DomainProposalValidationError.invalidArguments("Default bean requires beanId and beanName")
            }
        }
        let prevDoseMg = try optInt64(b, "doseMg")
        if let prevDoseMg, !(1...BeanMetadataStore.maxDoseMg).contains(prevDoseMg) {
            throw DomainProposalValidationError.invalidArguments("Invalid baseline default bean doseMg")
        }
        return DomainDefaultBeanProposal(
            clear: clear,
            beanId: beanId,
            beanName: beanName,
            preferredBatchId: preferredBatchId,
            doseMg: doseMg,
            previousBeanId: try optBoundedString(b, "beanId", maxChars: 256),
            previousBeanName: try optBoundedString(b, "beanName", maxChars: 200),
            previousBatchId: try optBoundedString(b, "preferredBatchId", maxChars: 256),
            previousDoseMg: prevDoseMg
        )
    }

    private static func encodeBeanPreparation(_ proposal: DomainBeanPreparationProposal) -> (String, String) {
        let payload = DomainReadOnlyQuery.serializeObject([
            "clear": proposal.clear,
            "batchId": proposal.batchId ?? NSNull(),
            "beanId": proposal.beanId ?? NSNull(),
            "beanName": proposal.beanName ?? NSNull(),
            "doseMg": proposal.doseMg ?? NSNull(),
        ])
        let baseline = DomainReadOnlyQuery.serializeObject([
            "batchId": proposal.previousBatchId ?? NSNull(),
            "beanName": proposal.previousBeanName ?? NSNull(),
            "doseMg": proposal.previousDoseMg ?? NSNull(),
        ])
        return (payload, baseline)
    }

    private static func decodeBeanPreparation(payload: String, baseline: String?) throws -> DomainBeanPreparationProposal {
        let p = try parseJSONObject(payload)
        guard let baseline,
              Set(p.keys) == Set(["clear", "batchId", "beanId", "beanName", "doseMg"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid bean preparation card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["batchId", "beanName", "doseMg"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid bean preparation baseline")
        }
        let clear = try reqBool(p, "clear")
        let batchId = try optBoundedString(p, "batchId", maxChars: 256)
        let beanId = try optBoundedString(p, "beanId", maxChars: 256)
        let beanName = try optBoundedString(p, "beanName", maxChars: 200)
        let doseMg = try optInt64(p, "doseMg")
        if let doseMg, !(1...BeanMetadataStore.maxDoseMg).contains(doseMg) {
            throw DomainProposalValidationError.invalidArguments("Invalid preparation doseMg")
        }
        if clear {
            guard batchId == nil else {
                throw DomainProposalValidationError.invalidArguments("clear preparation cannot include batchId")
            }
        } else {
            guard let batchId, !batchId.isEmpty,
                  let beanId, !beanId.isEmpty,
                  let beanName, !beanName.isEmpty,
                  doseMg != nil else {
                throw DomainProposalValidationError.invalidArguments("Preparation requires batchId, beanId, beanName, doseMg")
            }
        }
        let prevDoseMg = try optInt64(b, "doseMg")
        if let prevDoseMg, !(1...BeanMetadataStore.maxDoseMg).contains(prevDoseMg) {
            throw DomainProposalValidationError.invalidArguments("Invalid baseline preparation doseMg")
        }
        return DomainBeanPreparationProposal(
            clear: clear,
            batchId: batchId,
            beanId: beanId,
            beanName: beanName,
            doseMg: doseMg,
            previousBatchId: try optBoundedString(b, "batchId", maxChars: 256),
            previousBeanName: try optBoundedString(b, "beanName", maxChars: 200),
            previousDoseMg: prevDoseMg
        )
    }

    private static func encodeShotCleanup(_ proposal: DomainShotCleanupProposal) throws -> (String, String) {
        guard (1...DomainShotCleanupProposal.maxItems).contains(proposal.items.count) else {
            throw DomainProposalValidationError.invalidArguments("Shot cleanup requires 1..\(DomainShotCleanupProposal.maxItems) items")
        }
        var itemsArr: [[String: Any]] = []
        var baseArr: [[String: Any]] = []
        for item in proposal.items {
            itemsArr.append([
                "shotId": item.shotId,
                "curveId": item.curveId,
                "curveName": item.curveName,
                "startedAtMs": item.startedAtMs,
                "beanName": item.beanName ?? NSNull(),
                "revertBeans": item.revertBeans,
                "refundableMg": item.refundableMg,
            ])
            baseArr.append([
                "shotId": item.shotId,
                "refundableMg": item.refundableMg,
            ])
        }
        return (
            DomainReadOnlyQuery.serializeObject(["items": itemsArr]),
            DomainReadOnlyQuery.serializeObject(["before": baseArr])
        )
    }

    private static func decodeShotCleanup(payload: String, baseline: String?) throws -> DomainShotCleanupProposal {
        let p = try parseJSONObject(payload)
        guard let baseline, Set(p.keys) == Set(["items"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid shot cleanup card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["before"]),
              let arr = p["items"] as? [[String: Any]],
              let baseArr = b["before"] as? [[String: Any]],
              (1...DomainShotCleanupProposal.maxItems).contains(arr.count),
              arr.count == baseArr.count else {
            throw DomainProposalValidationError.invalidArguments("Malformed shot cleanup items")
        }
        var seen = Set<String>()
        var items: [DomainShotCleanupItem] = []
        for idx in 0..<arr.count {
            let o = arr[idx]
            let bo = baseArr[idx]
            let shotId = try reqBoundedString(o, "shotId", maxChars: 64)
            guard ExtractionSamplesProjection.isValidShotId(shotId),
                  seen.insert(shotId).inserted,
                  try reqBoundedString(bo, "shotId", maxChars: 64) == shotId else {
                throw DomainProposalValidationError.invalidArguments("Invalid or duplicate shotId in cleanup card")
            }
            let refundableMg = try reqInt64(o, "refundableMg")
            guard refundableMg >= 0, try reqInt64(bo, "refundableMg") == refundableMg else {
                throw DomainProposalValidationError.invalidArguments("Invalid shot cleanup refundableMg")
            }
            let startedAtMs = try reqInt64(o, "startedAtMs")
            guard startedAtMs >= 0 else {
                throw DomainProposalValidationError.invalidArguments("Invalid shot cleanup startedAtMs")
            }
            items.append(DomainShotCleanupItem(
                shotId: shotId,
                curveId: try reqBoundedString(o, "curveId", maxChars: 256),
                curveName: try reqBoundedString(o, "curveName", maxChars: 200),
                startedAtMs: startedAtMs,
                beanName: try optBoundedString(o, "beanName", maxChars: 200),
                revertBeans: try reqBool(o, "revertBeans"),
                refundableMg: refundableMg
            ))
        }
        return DomainShotCleanupProposal(items: items)
    }

    private static func encodeCurveMeta(_ proposal: DomainCurveMetaProposal) -> (String, String) {
        let payload = DomainReadOnlyQuery.serializeObject([
            "curveId": proposal.curveId,
            "afterName": proposal.afterName,
            "afterCategory": proposal.afterCategory ?? NSNull(),
        ])
        let baseline = DomainReadOnlyQuery.serializeObject([
            "beforeName": proposal.beforeName,
            "beforeCategory": proposal.beforeCategory ?? NSNull(),
            "expectedDocument": proposal.expectedDocumentJSON,
        ])
        return (payload, baseline)
    }

    private static func decodeCurveMeta(payload: String, baseline: String?) throws -> DomainCurveMetaProposal {
        let p = try parseJSONObject(payload)
        guard let baseline,
              Set(p.keys) == Set(["curveId", "afterName", "afterCategory"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid curve meta card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["beforeName", "beforeCategory", "expectedDocument"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid curve meta baseline")
        }
        let curveId = try reqBoundedString(p, "curveId", maxChars: 80)
        guard DomainProposalTextPolicy.isValidDraftCurveId(curveId) else {
            throw DomainProposalValidationError.invalidArguments("Invalid draft curveId")
        }
        let afterName = try reqBoundedString(p, "afterName", maxChars: 100)
        guard DomainProposalTextPolicy.isSafeSingleLine(afterName, maxChars: 100) else {
            throw DomainProposalValidationError.invalidArguments("Unsafe afterName")
        }
        let afterCategory = try optBoundedString(p, "afterCategory", maxChars: 40)
        if let afterCategory, !CustomCurveDocument.allowedCategories.contains(afterCategory) {
            throw DomainProposalValidationError.invalidArguments("Unsupported afterCategory")
        }
        let beforeName = try reqBoundedString(b, "beforeName", maxChars: 100)
        let beforeCategory = try optBoundedString(b, "beforeCategory", maxChars: 40)
        let expectedDoc = try reqBoundedString(b, "expectedDocument", maxChars: DomainReadOnlyQuery.maxCurveDocumentBytes)
        let decodedDoc: CustomCurveDocument
        do {
            decodedDoc = try CustomCurveDocument.decode(expectedDoc)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid curve meta expectedDocument")
        }
        guard decodedDoc.id == curveId,
              beforeName != afterName || beforeCategory != afterCategory else {
            throw DomainProposalValidationError.invalidArguments("Curve meta card has no change or ID mismatch")
        }
        return DomainCurveMetaProposal(
            curveId: curveId,
            beforeName: beforeName,
            afterName: afterName,
            beforeCategory: beforeCategory,
            afterCategory: afterCategory,
            expectedDocumentJSON: expectedDoc
        )
    }

    private static func encodeCurveDelete(_ proposal: DomainCurveDeleteProposal) -> (String, String) {
        let payload = DomainReadOnlyQuery.serializeObject([
            "targetId": proposal.targetId,
            "isSequence": proposal.isSequence,
            "name": proposal.name,
            "affectedSlots": proposal.affectedSlots,
        ])
        let baseline = DomainReadOnlyQuery.serializeObject([
            "expectedDocument": proposal.expectedDocumentJSON,
        ])
        return (payload, baseline)
    }

    private static func decodeCurveDelete(payload: String, baseline: String?) throws -> DomainCurveDeleteProposal {
        let p = try parseJSONObject(payload)
        guard let baseline,
              Set(p.keys) == Set(["targetId", "isSequence", "name", "affectedSlots"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid curve delete card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["expectedDocument"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid curve delete baseline")
        }
        let targetId = try reqBoundedString(p, "targetId", maxChars: 80)
        let isSequence = try reqBool(p, "isSequence")
        if isSequence {
            guard CurveSequenceDocument.isUserId(targetId) else {
                throw DomainProposalValidationError.invalidArguments("Invalid user sequence id")
            }
        } else {
            guard DomainProposalTextPolicy.isValidDraftCurveId(targetId) else {
                throw DomainProposalValidationError.invalidArguments("Invalid draft curve id")
            }
        }
        let name = try reqBoundedString(p, "name", maxChars: 120)
        guard let rawSlots = p["affectedSlots"] as? [Any] else {
            throw DomainProposalValidationError.invalidArguments("Invalid affectedSlots")
        }
        var slots: [Int] = []
        for raw in rawSlots {
            let val: Int64
            do {
                val = try StrictJSON.requireExactInt64(raw, label: "affectedSlots")
            } catch {
                throw DomainProposalValidationError.invalidArguments("Invalid affectedSlot value")
            }
            guard PresetSlots.userFacingSlots.contains(Int(val)) else {
                throw DomainProposalValidationError.invalidArguments("affectedSlot out of range")
            }
            slots.append(Int(val))
        }
        let sortedUniqueSlots = Array(Set(slots)).sorted()
        let expectedDoc = try reqBoundedString(b, "expectedDocument", maxChars: 32_768)
        do {
            if isSequence {
                guard try CurveSequenceDocument.decode(expectedDoc).id == targetId else {
                    throw DomainProposalValidationError.invalidArguments("Sequence delete id mismatch")
                }
            } else {
                guard try CustomCurveDocument.decode(expectedDoc).id == targetId else {
                    throw DomainProposalValidationError.invalidArguments("Curve delete id mismatch")
                }
            }
        } catch let err as DomainProposalValidationError {
            throw err
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid expectedDocument in delete card")
        }
        return DomainCurveDeleteProposal(
            targetId: targetId,
            isSequence: isSequence,
            name: name,
            affectedSlots: sortedUniqueSlots,
            expectedDocumentJSON: expectedDoc
        )
    }

    private static func encodePresetSlot(_ proposal: DomainPresetSlotProposal) throws -> (String, String) {
        guard PresetSlots.userFacingSlots.contains(proposal.slot) else {
            throw DomainProposalValidationError.invalidArguments("Preset slot must be 1..4")
        }
        let payload = DomainReadOnlyQuery.serializeObject([
            "slot": proposal.slot,
            "afterCurveId": proposal.afterCurveId ?? NSNull(),
            "afterCurveName": proposal.afterCurveName ?? NSNull(),
        ])
        let baseline = DomainReadOnlyQuery.serializeObject([
            "beforeCurveId": proposal.beforeCurveId ?? NSNull(),
            "beforeCurveName": proposal.beforeCurveName ?? NSNull(),
        ])
        return (payload, baseline)
    }

    private static func decodePresetSlot(payload: String, baseline: String?) throws -> DomainPresetSlotProposal {
        let p = try parseJSONObject(payload)
        guard let baseline,
              Set(p.keys) == Set(["slot", "afterCurveId", "afterCurveName"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid preset slot card")
        }
        let b = try parseJSONObject(baseline)
        guard Set(b.keys) == Set(["beforeCurveId", "beforeCurveName"]) else {
            throw DomainProposalValidationError.invalidArguments("Invalid preset slot baseline")
        }
        let slot64 = try reqInt64(p, "slot")
        guard PresetSlots.userFacingSlots.contains(Int(slot64)) else {
            throw DomainProposalValidationError.invalidArguments("Preset slot out of range")
        }
        let afterId = try optBoundedString(p, "afterCurveId", maxChars: 80)
        let afterName = try optBoundedString(p, "afterCurveName", maxChars: 120)
        let beforeId = try optBoundedString(b, "beforeCurveId", maxChars: 80)
        let beforeName = try optBoundedString(b, "beforeCurveName", maxChars: 120)
        guard beforeId != afterId else {
            throw DomainProposalValidationError.invalidArguments("Preset slot card requires change")
        }
        return DomainPresetSlotProposal(
            slot: Int(slot64),
            beforeCurveId: beforeId,
            beforeCurveName: beforeName,
            afterCurveId: afterId,
            afterCurveName: afterName
        )
    }

    private static func reqBoundedString(_ obj: [String: Any], _ key: String, maxChars: Int) throws -> String {
        guard let raw = obj[key], !(raw is NSNull), let str = raw as? String,
              !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              str.utf16.count <= maxChars else {
            throw DomainProposalValidationError.invalidArguments("Invalid \(key)")
        }
        return str
    }

    private static func optBoundedString(_ obj: [String: Any], _ key: String, maxChars: Int) throws -> String? {
        guard let raw = obj[key], !(raw is NSNull) else { return nil }
        guard let str = raw as? String, str.utf16.count <= maxChars else {
            throw DomainProposalValidationError.invalidArguments("Invalid \(key)")
        }
        return str.isEmpty ? nil : str
    }

    private static func reqInt64(_ obj: [String: Any], _ key: String) throws -> Int64 {
        guard let val = try optInt64(obj, key) else {
            throw DomainProposalValidationError.invalidArguments("Missing integer \(key)")
        }
        return val
    }

    private static func reqBool(_ obj: [String: Any], _ key: String) throws -> Bool {
        guard let raw = obj[key], !(raw is NSNull), let num = raw as? NSNumber else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be boolean")
        }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(num) == CFBooleanGetTypeID() else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be boolean")
        }
        #endif
        return num.boolValue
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
