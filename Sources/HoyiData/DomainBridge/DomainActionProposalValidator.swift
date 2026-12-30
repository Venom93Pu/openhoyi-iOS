import CoreFoundation
import Foundation
import HoyiProtocol

/// Shared validator for Bean (v3), Curve Sequence, and Brew Review draft proposals across
/// M5b (`HoyiAI`) and M5c (`HoyiNetwork` Open MCP).
///
/// Enforces:
/// - Exact allowed JSON keys per operation
/// - Bean v3 archive bounds, `priceYuan`/`priceCents` consistency, and strict `defaultCurveId` resolution
/// - 25-field `DomainBeanEditSnapshot` baseline binding (anti-ABA)
/// - `CurveSequenceStore.revision` binding + `> 2.0 bar` channeling risk detection
/// - `BrewJournalStore` `shotId` + `selectedHistoryId` scope isolation & `BrewJournalNotes` baseline binding
public enum DomainActionProposalValidator {
    public static let maxArgumentBytes = DomainActionCard.maxArgumentBytes
    public static let maxBeanArgumentBytes = 16 * 1_024
    public static let maxReviewArgumentBytes = 16 * 1_024

    private static let v3OptionalKeys: Set<String> = [
        "roaster", "country", "region", "farm", "process", "variety", "altitude",
        "roastLevel", "agtron", "restDays", "peakDays", "brewStyle", "defaultDoseGrams",
        "rating", "brewNotes", "lotCode", "priceYuan", "priceCents", "currency",
        "storageStatus", "remark", "defaultCurveId",
    ]

    // MARK: - Bean Proposal Validation

    public static func validateBean(
        argumentsJSON: String,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        library: CurveLibrary
    ) async throws -> DomainBeanProposal {
        let batches = await inventory.batches()
        let allBeanMeta = await metadata.all()
        let allBatchMeta = await metadata.allBatches()
        let curveItems = await library.items()
        let curveNameById = Dictionary(uniqueKeysWithValues: curveItems.map { ($0.id, $0.name) })

        return try validateBean(
            argumentsJSON: argumentsJSON,
            findBean: { beanId in batches.first(where: { $0.batch.bean.id == beanId })?.batch.bean },
            beanFlavor: { beanId in
                let raw = allBeanMeta[beanId]?.flavorNotes
                return (raw?.isEmpty == false) ? raw : nil
            },
            findBatch: { batchId in batches.first(where: { $0.batch.id == batchId })?.batch },
            beanMetadata: { beanId in allBeanMeta[beanId] ?? BeanMetadata() },
            batchMetadata: { batchId in allBatchMeta[batchId] ?? BatchMetadata() },
            resolveBindableCurve: { curveId in curveNameById[curveId] }
        )
    }

    public static func validateBean(
        argumentsJSON: String,
        findBean: (String) -> Bean?,
        beanFlavor: (String) -> String?,
        findBatch: (String) -> BeanBatch?,
        beanMetadata: (String) -> BeanMetadata,
        batchMetadata: (String) -> BatchMetadata,
        resolveBindableCurve: (String) -> String?
    ) throws -> DomainBeanProposal {
        guard argumentsJSON.utf8.count <= maxBeanArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxBeanArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        guard let op = root["operation"] as? String else {
            throw DomainProposalValidationError.invalidArguments("Missing bean operation")
        }

        let allowedKeys: Set<String>
        switch op {
        case "create_bean_batch":
            allowedKeys = Set(["operation", "beanName", "initialGrams", "flavorNotes", "purchasedOn", "roastedOn", "openedOn"]).union(v3OptionalKeys)
        case "add_batch_to_bean":
            allowedKeys = Set(["operation", "beanId", "initialGrams", "flavorNotes", "purchasedOn", "roastedOn", "openedOn"]).union(v3OptionalKeys)
        case "update_bean_flavor":
            allowedKeys = Set(["operation", "beanId", "flavorNotes"])
        case "edit_bean_batch":
            allowedKeys = Set(["operation", "batchId", "beanName", "flavorNotes", "roastedOn", "openedOn"]).union(v3OptionalKeys)
        default:
            throw DomainProposalValidationError.invalidArguments("Unsupported bean operation: \(op)")
        }
        let unexpected = Set(root.keys).subtracting(allowedKeys)
        guard unexpected.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Unexpected keys: \(unexpected.sorted().joined(separator: ", "))")
        }

        switch op {
        case "create_bean_batch":
            let name = try requireString(root, "beanName").trimmingCharacters(in: .whitespacesAndNewlines)
            guard DomainProposalTextPolicy.isSafeSingleLine(name, maxChars: 200) else {
                throw DomainProposalValidationError.invalidArguments("Invalid beanName")
            }
            let mg = try parsePositiveGramsToMg(root["initialGrams"], maxGrams: 100_000.0)
            let flavor = try optionalNormalizedFlavor(root)
            let purchased = try optionalISODate(root, "purchasedOn")
            let roasted = try optionalISODate(root, "roastedOn")
            let opened = try optionalISODate(root, "openedOn")
            let v3 = try parseOptionalBeanV3(root)
            let defaultCurveId: String?
            switch try parseDefaultCurveEdit(root, resolveBindableCurve: resolveBindableCurve) {
            case .omitted, .clear: defaultCurveId = nil
            case .bind(let curveId): defaultCurveId = curveId
            }
            return DomainBeanProposal(
                operation: op,
                beanId: nil,
                beanName: name,
                initialMg: mg,
                flavorNotes: flavor,
                purchasedOn: purchased,
                roastedOn: roasted,
                openedOn: opened,
                roaster: v3.roaster,
                country: v3.country,
                region: v3.region,
                farm: v3.farm,
                process: v3.process,
                variety: v3.variety,
                altitude: v3.altitude,
                roastLevel: v3.roastLevel,
                agtron: v3.agtron,
                restDays: v3.restDays,
                peakDays: v3.peakDays,
                brewStyle: v3.brewStyle,
                defaultDoseMg: v3.defaultDoseMg,
                rating: v3.rating,
                brewNotes: v3.brewNotes,
                lotCode: v3.lotCode,
                priceCents: v3.priceCents,
                currency: v3.currency,
                storageStatus: v3.storageStatus,
                remark: v3.remark,
                defaultCurveId: defaultCurveId
            )

        case "add_batch_to_bean":
            let beanId = try requireString(root, "beanId")
            guard let bean = findBean(beanId) else {
                throw DomainProposalValidationError.invalidArguments("Bean not found: \(beanId)")
            }
            let mg = try parsePositiveGramsToMg(root["initialGrams"], maxGrams: 100_000.0)
            let flavor = try optionalNormalizedFlavor(root)
            let purchased = try optionalISODate(root, "purchasedOn")
            let roasted = try optionalISODate(root, "roastedOn")
            let opened = try optionalISODate(root, "openedOn")
            let previousFlavor = beanFlavor(bean.id)
            let v3 = try parseOptionalBeanV3(root)
            let existingCurveId = beanMetadata(bean.id).defaultCurveId
            let defaultCurveId: String?
            switch try parseDefaultCurveEdit(root, resolveBindableCurve: resolveBindableCurve) {
            case .omitted: defaultCurveId = nil
            case .clear: defaultCurveId = existingCurveId.isEmpty ? nil : ""
            case .bind(let curveId): defaultCurveId = curveId
            }
            return DomainBeanProposal(
                operation: op,
                beanId: bean.id,
                beanName: bean.name,
                initialMg: mg,
                flavorNotes: flavor,
                purchasedOn: purchased,
                roastedOn: roasted,
                openedOn: opened,
                previousFlavor: previousFlavor,
                roaster: v3.roaster,
                country: v3.country,
                region: v3.region,
                farm: v3.farm,
                process: v3.process,
                variety: v3.variety,
                altitude: v3.altitude,
                roastLevel: v3.roastLevel,
                agtron: v3.agtron,
                restDays: v3.restDays,
                peakDays: v3.peakDays,
                brewStyle: v3.brewStyle,
                defaultDoseMg: v3.defaultDoseMg,
                rating: v3.rating,
                brewNotes: v3.brewNotes,
                lotCode: v3.lotCode,
                priceCents: v3.priceCents,
                currency: v3.currency,
                storageStatus: v3.storageStatus,
                remark: v3.remark,
                defaultCurveId: defaultCurveId
            )

        case "edit_bean_batch":
            let batchId = try requireString(root, "batchId")
            guard let batch = findBatch(batchId) else {
                throw DomainProposalValidationError.invalidArguments("Batch not found: \(batchId)")
            }
            let before = DomainBeanEditSnapshot.from(
                batch: batch,
                beanMeta: beanMetadata(batch.bean.id),
                batchMeta: batchMetadata(batch.id)
            )
            let nextName = try optionalSingleLine(root, "beanName", maxChars: BeanMetadataStore.maxDisplayNameChars) ?? before.beanName
            let nextFlavor = try optionalNormalizedFlavor(root) ?? before.flavorNotes
            let nextRoasted = try optionalISODate(root, "roastedOn") ?? before.roastedOn
            let nextOpened = try optionalISODate(root, "openedOn") ?? before.openedOn
            let v3 = try parseOptionalBeanV3(root)
            let nextDefaultCurveId: String
            switch try parseDefaultCurveEdit(root, resolveBindableCurve: resolveBindableCurve) {
            case .omitted: nextDefaultCurveId = before.defaultCurveId
            case .clear: nextDefaultCurveId = ""
            case .bind(let curveId): nextDefaultCurveId = curveId
            }
            let nextPriceCents = v3.priceCents ?? before.priceCents
            let nextCurrency: String
            if let explicit = v3.currency {
                nextCurrency = explicit
            } else if nextPriceCents != nil {
                nextCurrency = before.currency.isEmpty ? BeanMetadataStore.defaultCurrency : before.currency
            } else {
                nextCurrency = ""
            }

            let after = DomainBeanEditSnapshot(
                beanName: nextName,
                flavorNotes: nextFlavor,
                roaster: v3.roaster ?? before.roaster,
                country: v3.country ?? before.country,
                region: v3.region ?? before.region,
                farm: v3.farm ?? before.farm,
                process: v3.process ?? before.process,
                variety: v3.variety ?? before.variety,
                altitude: v3.altitude ?? before.altitude,
                roastLevel: v3.roastLevel ?? before.roastLevel,
                agtron: v3.agtron ?? before.agtron,
                restDays: v3.restDays ?? before.restDays,
                peakDays: v3.peakDays ?? before.peakDays,
                brewStyle: v3.brewStyle ?? before.brewStyle,
                defaultDoseMg: v3.defaultDoseMg ?? before.defaultDoseMg,
                rating: v3.rating ?? before.rating,
                brewNotes: v3.brewNotes ?? before.brewNotes,
                lotCode: v3.lotCode ?? before.lotCode,
                priceCents: nextPriceCents,
                currency: nextCurrency,
                storageStatus: v3.storageStatus ?? before.storageStatus,
                remark: v3.remark ?? before.remark,
                roastedOn: nextRoasted,
                openedOn: nextOpened,
                defaultCurveId: nextDefaultCurveId
            )
            guard after != before else {
                throw DomainProposalValidationError.invalidArguments("Bean edit draft must change at least one field")
            }
            let proposalDefaultCurveId: String?
            if !after.defaultCurveId.isEmpty {
                proposalDefaultCurveId = after.defaultCurveId
            } else if !before.defaultCurveId.isEmpty {
                proposalDefaultCurveId = ""
            } else {
                proposalDefaultCurveId = nil
            }
            return DomainBeanProposal(
                operation: op,
                beanId: batch.bean.id,
                beanName: after.beanName,
                initialMg: nil,
                flavorNotes: after.flavorNotes.isEmpty ? nil : after.flavorNotes,
                purchasedOn: nil,
                roastedOn: after.roastedOn,
                openedOn: after.openedOn,
                previousFlavor: before.flavorNotes.isEmpty ? nil : before.flavorNotes,
                batchId: batch.id,
                roaster: after.roaster.isEmpty ? nil : after.roaster,
                country: after.country.isEmpty ? nil : after.country,
                region: after.region.isEmpty ? nil : after.region,
                farm: after.farm.isEmpty ? nil : after.farm,
                process: after.process.isEmpty ? nil : after.process,
                variety: after.variety.isEmpty ? nil : after.variety,
                altitude: after.altitude.isEmpty ? nil : after.altitude,
                roastLevel: after.roastLevel.isEmpty ? nil : after.roastLevel,
                agtron: after.agtron,
                restDays: after.restDays,
                peakDays: after.peakDays,
                brewStyle: after.brewStyle.isEmpty ? nil : after.brewStyle,
                defaultDoseMg: after.defaultDoseMg,
                rating: after.rating,
                brewNotes: after.brewNotes.isEmpty ? nil : after.brewNotes,
                lotCode: after.lotCode.isEmpty ? nil : after.lotCode,
                priceCents: after.priceCents,
                currency: after.currency.isEmpty ? nil : after.currency,
                storageStatus: after.storageStatus.isEmpty ? nil : after.storageStatus,
                remark: after.remark.isEmpty ? nil : after.remark,
                defaultCurveId: proposalDefaultCurveId,
                editBaseline: before
            )

        default: // update_bean_flavor
            let beanId = try requireString(root, "beanId")
            guard let bean = findBean(beanId) else {
                throw DomainProposalValidationError.invalidArguments("Bean not found: \(beanId)")
            }
            let rawFlavor = try requireString(root, "flavorNotes")
            guard DomainProposalTextPolicy.isSafeMultiLine(rawFlavor, maxChars: BeanMetadataStore.maxFlavorChars) else {
                throw DomainProposalValidationError.invalidArguments("Invalid flavorNotes")
            }
            let flavor: String
            do {
                flavor = try BeanMetadataStore.normalizeFlavor(rawFlavor)
            } catch {
                throw DomainProposalValidationError.invalidArguments("Invalid flavorNotes: \(error)")
            }
            let previousFlavor = beanFlavor(bean.id) ?? ""
            guard flavor != previousFlavor else {
                throw DomainProposalValidationError.invalidArguments("No flavor change")
            }
            return DomainBeanProposal(
                operation: op,
                beanId: bean.id,
                beanName: bean.name,
                initialMg: nil,
                flavorNotes: flavor,
                purchasedOn: nil,
                roastedOn: nil,
                openedOn: nil,
                previousFlavor: previousFlavor.isEmpty ? nil : previousFlavor
            )
        }
    }

    // MARK: - Curve Sequence Proposal Validation

    public static func validateSequence(
        argumentsJSON: String,
        store: CurveSequenceStore,
        findPreset: @Sendable (String) -> CurveSequenceDocument? = CurveSequenceCatalog.find(id:)
    ) async throws -> DomainSequenceProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let op = try requireString(root, "operation")
        let expectedKeys: Set<String>
        switch op {
        case "create": expectedKeys = ["operation", "sequence"]
        case "replace": expectedKeys = ["operation", "targetId", "sequence"]
        case "copy_from_preset": expectedKeys = ["operation", "sourceId", "sequence"]
        default: throw DomainProposalValidationError.invalidArguments("Unsupported sequence operation")
        }
        guard Set(root.keys) == expectedKeys else {
            throw DomainProposalValidationError.invalidArguments("Unexpected sequence proposal keys")
        }
        guard let seqObj = root["sequence"] as? [String: Any], seqObj["id"] == nil else {
            throw DomainProposalValidationError.invalidArguments("sequence must be a JSON object without id")
        }

        let currentRevision = await store.revision
        let resolvedId: String
        let before: CurveSequenceDocument?
        let sourcePresetId: String?

        switch op {
        case "replace":
            let targetId = try requireString(root, "targetId")
            guard CurveSequenceDocument.isUserId(targetId),
                  let existing = await store.find(id: targetId) else {
                throw DomainProposalValidationError.invalidArguments("User sequence not found: \(targetId)")
            }
            resolvedId = targetId
            before = existing
            sourcePresetId = nil
        case "copy_from_preset":
            let sourceId = try requireString(root, "sourceId")
            guard CurveSequenceDocument.isPresetId(sourceId),
                  let preset = findPreset(sourceId) else {
                throw DomainProposalValidationError.invalidArguments("Preset sequence not found: \(sourceId)")
            }
            resolvedId = CurveSequenceDocument.newId()
            before = preset
            sourcePresetId = sourceId
        default:
            resolvedId = CurveSequenceDocument.newId()
            before = nil
            sourcePresetId = nil
        }

        var seqWithId = seqObj
        seqWithId["id"] = resolvedId
        let encoded = DomainReadOnlyQuery.serializeObject(seqWithId)
        let after: CurveSequenceDocument
        do {
            after = try CurveSequenceDocument.decode(encoded)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid sequence document: \(error)")
        }
        guard after.isUserEditable,
              DomainProposalTextPolicy.isSafeSingleLine(after.name, maxChars: 100) else {
            throw DomainProposalValidationError.invalidArguments("Sequence must be editable with safe name")
        }
        if let brewNote = after.brewNote,
           !DomainProposalTextPolicy.isSafeMultiLine(brewNote, maxChars: CurveSequenceDocument.maxBrewNoteChars) {
            throw DomainProposalValidationError.invalidArguments("Unsafe sequence brewNote")
        }

        return DomainSequenceProposal(
            operation: op,
            sourcePresetId: sourcePresetId,
            before: before,
            after: after,
            expectedRevision: currentRevision,
            hasHighPressureChannelingRisk: after.hasHighPressureChannelingRisk
        )
    }

    // MARK: - Brew Review Proposal Validation

    public static func validateReview(
        argumentsJSON: String,
        journal: BrewJournalStore,
        findBean: @Sendable (String) async -> Bean?,
        selectedHistoryId: String? = nil
    ) async throws -> DomainBrewReviewProposal {
        guard argumentsJSON.utf8.count <= maxReviewArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxReviewArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let allowed: Set<String> = [
            "shotId", "beanId", "doseGrams", "grind", "curveExpectation", "taste", "nextAdjustment", "rating",
        ]
        guard root["shotId"] != nil, Set(root.keys).isSubset(of: allowed) else {
            throw DomainProposalValidationError.invalidArguments("Invalid brew review keys")
        }
        let shotId = try requireString(root, "shotId")
        guard ExtractionSamplesProjection.isValidShotId(shotId) else {
            throw DomainProposalValidationError.invalidArguments("Invalid shotId")
        }
        if let selectedHistoryId, shotId != selectedHistoryId {
            throw DomainProposalValidationError.invalidArguments("Shot outside selected history scope")
        }
        guard let entry = await journal.find(id: shotId) else {
            throw DomainProposalValidationError.invalidArguments("Shot not found: \(shotId)")
        }

        let before = entry.notes
        var nextBeanId = before.beanId
        var nextBeanName = before.beanName
        if let rawBean = root["beanId"] {
            if rawBean is NSNull {
                nextBeanId = nil
                nextBeanName = nil
            } else {
                let requestedId = try requireString(root, "beanId")
                let resolved: Bean?
                if let found = await findBean(requestedId) {
                    resolved = found
                } else if requestedId == before.beanId, let existingName = before.beanName {
                    resolved = Bean(id: requestedId, name: existingName)
                } else {
                    resolved = nil
                }
                guard let trusted = resolved else {
                    throw DomainProposalValidationError.invalidArguments("Bean not found: \(requestedId)")
                }
                nextBeanId = trusted.id
                nextBeanName = trusted.name
            }
        }

        let nextDoseMg: Int64?
        if let rawDose = root["doseGrams"] {
            if rawDose is NSNull {
                nextDoseMg = nil
            } else {
                nextDoseMg = try parsePositiveGramsToMg(rawDose, maxGrams: 500.0)
            }
        } else {
            nextDoseMg = before.doseMg
        }

        let nextRating: Int?
        if let rawRating = root["rating"] {
            if rawRating is NSNull {
                nextRating = nil
            } else {
                let value = try requireExactInt64(rawRating, label: "rating")
                guard value == 1 || value == 3 || value == 5 else {
                    throw DomainProposalValidationError.invalidArguments("rating must be 1, 3, or 5")
                }
                nextRating = Int(value)
            }
        } else {
            nextRating = before.rating
        }

        func optionalNoteField(_ key: String, fallback: String) throws -> String {
            guard let raw = root[key], !(raw is NSNull) else { return fallback }
            guard let str = raw as? String else {
                throw DomainProposalValidationError.invalidArguments("\(key) must be string")
            }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return fallback }
            guard DomainProposalTextPolicy.isSafeMultiLine(trimmed, maxChars: 4_000) else {
                throw DomainProposalValidationError.invalidArguments("Invalid \(key)")
            }
            return trimmed
        }

        let after = BrewJournalNotes(
            beanId: nextBeanId,
            beanName: nextBeanName,
            doseMg: nextDoseMg,
            grind: try optionalNoteField("grind", fallback: before.grind),
            curveExpectation: try optionalNoteField("curveExpectation", fallback: before.curveExpectation),
            taste: try optionalNoteField("taste", fallback: before.taste),
            nextAdjustment: try optionalNoteField("nextAdjustment", fallback: before.nextAdjustment),
            rating: nextRating,
            notesUpdatedAtMs: before.notesUpdatedAtMs
        )
        guard after != before else {
            throw DomainProposalValidationError.invalidArguments("Review draft must change at least one field")
        }
        return DomainBrewReviewProposal(
            shotId: entry.observation.id,
            curveId: entry.observation.curveId,
            startedAtMs: entry.observation.startedAtMs,
            before: before,
            after: after
        )
    }

    // MARK: - Internal Parsers

    private enum DefaultCurveEdit {
        case omitted
        case clear
        case bind(String)
    }

    private struct ParsedBeanV3 {
        let roaster: String?
        let country: String?
        let region: String?
        let farm: String?
        let process: String?
        let variety: String?
        let altitude: String?
        let roastLevel: String?
        let agtron: Int?
        let restDays: Int?
        let peakDays: Int?
        let brewStyle: String?
        let defaultDoseMg: Int64?
        let rating: Int?
        let brewNotes: String?
        let lotCode: String?
        let priceCents: Int64?
        let currency: String?
        let storageStatus: String?
        let remark: String?
    }

    private static func parseDefaultCurveEdit(
        _ root: [String: Any],
        resolveBindableCurve: (String) -> String?
    ) throws -> DefaultCurveEdit {
        guard let raw = root["defaultCurveId"] else { return .omitted }
        if raw is NSNull { return .clear }
        guard let curveId = raw as? String else {
            throw DomainProposalValidationError.invalidArguments("defaultCurveId must be string or null")
        }
        guard !curveId.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("defaultCurveId cannot be empty string; pass null to unbind")
        }
        guard DomainProposalTextPolicy.isSafeSingleLine(curveId, maxChars: BeanMetadataStore.maxCurveIdChars),
              curveId == curveId.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw DomainProposalValidationError.invalidArguments("Invalid defaultCurveId format")
        }
        let validFormat = DomainProposalTextPolicy.isValidFactoryCurveId(curveId)
            || DomainProposalTextPolicy.isValidDraftCurveId(curveId)
            || CurveSequenceDocument.isUserId(curveId)
            || CurveSequenceDocument.isPresetId(curveId)
        guard validFormat else {
            throw DomainProposalValidationError.invalidArguments("Unsupported defaultCurveId: \(curveId)")
        }
        guard let resolvedName = resolveBindableCurve(curveId),
              !resolvedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Curve not found: \(curveId)")
        }
        return .bind(curveId)
    }

    private static func parseOptionalBeanV3(_ root: [String: Any]) throws -> ParsedBeanV3 {
        let roaster = try optionalSingleLine(root, "roaster", maxChars: BeanMetadataStore.maxRoasterChars)
        let country = try optionalSingleLine(root, "country", maxChars: BeanMetadataStore.maxCountryChars)
        let region = try optionalSingleLine(root, "region", maxChars: BeanMetadataStore.maxRegionChars)
        let farm = try optionalSingleLine(root, "farm", maxChars: BeanMetadataStore.maxFarmChars)
        let process = try optionalSingleLine(root, "process", maxChars: BeanMetadataStore.maxProcessChars)
        let variety = try optionalSingleLine(root, "variety", maxChars: BeanMetadataStore.maxVarietyChars)
        let altitude = try optionalSingleLine(root, "altitude", maxChars: BeanMetadataStore.maxAltitudeChars)
        let roastLevel = try optionalSingleLine(root, "roastLevel", maxChars: BeanMetadataStore.maxRoastLevelChars)
        let agtron = try optionalIntInRange(root, "agtron", 1...BeanMetadataStore.maxAgtron)
        let restDays = try optionalIntInRange(root, "restDays", 0...BeanMetadataStore.maxRestDays)
        let peakDays = try optionalIntInRange(root, "peakDays", 0...BeanMetadataStore.maxPeakDays)

        let brewStyle: String?
        if let rawStyle = try optionalSingleLine(root, "brewStyle", maxChars: 16) {
            do {
                let normalized = try BeanMetadataStore.normalizeBrewStyle(rawStyle)
                guard !normalized.isEmpty else { throw DomainProposalValidationError.invalidArguments("Empty brewStyle") }
                brewStyle = normalized
            } catch let err as DomainProposalValidationError {
                throw err
            } catch {
                throw DomainProposalValidationError.invalidArguments("Invalid brewStyle")
            }
        } else {
            brewStyle = nil
        }

        let defaultDoseMg: Int64?
        if let rawDose = root["defaultDoseGrams"], !(rawDose is NSNull) {
            defaultDoseMg = try parsePositiveGramsToMg(rawDose, maxGrams: Double(BeanMetadataStore.maxDoseMg) / 1_000.0)
        } else {
            defaultDoseMg = nil
        }

        let rating = try optionalIntInRange(root, "rating", 1...5)
        let brewNotes = try optionalMultiLine(root, "brewNotes", maxChars: BeanMetadataStore.maxBrewNotesChars)
        let lotCode = try optionalSingleLine(root, "lotCode", maxChars: BeanMetadataStore.maxLotCodeChars)

        let priceFromYuan: Int64?
        if let rawYuan = root["priceYuan"], !(rawYuan is NSNull) {
            priceFromYuan = try parsePositiveYuanToCents(rawYuan)
        } else {
            priceFromYuan = nil
        }
        let priceFromCents: Int64?
        if let rawCents = root["priceCents"], !(rawCents is NSNull) {
            let cents = try requireExactInt64(rawCents, label: "priceCents")
            guard (1...BeanMetadataStore.maxPriceCents).contains(cents) else {
                throw DomainProposalValidationError.invalidArguments("priceCents out of range")
            }
            priceFromCents = cents
        } else {
            priceFromCents = nil
        }
        if let yuan = priceFromYuan, let cents = priceFromCents, yuan != cents {
            throw DomainProposalValidationError.invalidArguments("Conflicting priceYuan and priceCents")
        }
        let priceCents = priceFromCents ?? priceFromYuan
        let rawCurrency = try optionalSingleLine(root, "currency", maxChars: BeanMetadataStore.maxCurrencyChars)?.uppercased()
        let currency = rawCurrency ?? (priceCents != nil ? BeanMetadataStore.defaultCurrency : nil)

        let storageStatus: String?
        if let rawStatus = try optionalSingleLine(root, "storageStatus", maxChars: 16) {
            do {
                let normalized = try BeanMetadataStore.normalizeStorageStatus(rawStatus)
                guard !normalized.isEmpty else { throw DomainProposalValidationError.invalidArguments("Empty storageStatus") }
                storageStatus = normalized
            } catch let err as DomainProposalValidationError {
                throw err
            } catch {
                throw DomainProposalValidationError.invalidArguments("Invalid storageStatus")
            }
        } else {
            storageStatus = nil
        }

        let remark = try optionalMultiLine(root, "remark", maxChars: BeanMetadataStore.maxRemarkChars)
        return ParsedBeanV3(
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
            remark: remark
        )
    }

    private static func optionalSingleLine(_ root: [String: Any], _ key: String, maxChars: Int) throws -> String? {
        guard let raw = root[key], !(raw is NSNull) else { return nil }
        guard let str = raw as? String else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be string")
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard DomainProposalTextPolicy.isSafeSingleLine(trimmed, maxChars: maxChars) else {
            throw DomainProposalValidationError.invalidArguments("Unsafe \(key)")
        }
        do {
            return try BeanMetadataStore.cleanSingleLine(str, maxChars: maxChars, label: key)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid \(key)")
        }
    }

    private static func optionalMultiLine(_ root: [String: Any], _ key: String, maxChars: Int) throws -> String? {
        guard let raw = root[key], !(raw is NSNull) else { return nil }
        guard let str = raw as? String else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be string")
        }
        if str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        guard DomainProposalTextPolicy.isSafeMultiLine(str, maxChars: maxChars) else {
            throw DomainProposalValidationError.invalidArguments("Unsafe \(key)")
        }
        do {
            return try BeanMetadataStore.cleanMultiLine(str, maxChars: maxChars, label: key)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid \(key)")
        }
    }

    private static func optionalNormalizedFlavor(_ root: [String: Any]) throws -> String? {
        guard let raw = root["flavorNotes"], !(raw is NSNull) else { return nil }
        guard let str = raw as? String else {
            throw DomainProposalValidationError.invalidArguments("flavorNotes must be string")
        }
        guard DomainProposalTextPolicy.isSafeMultiLine(str, maxChars: BeanMetadataStore.maxFlavorChars) else {
            throw DomainProposalValidationError.invalidArguments("Invalid flavorNotes")
        }
        do {
            let normalized = try BeanMetadataStore.normalizeFlavor(str)
            return normalized.isEmpty ? nil : normalized
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid flavorNotes")
        }
    }

    private static func optionalISODate(_ root: [String: Any], _ key: String) throws -> String? {
        guard let raw = root[key], !(raw is NSNull) else { return nil }
        guard let str = raw as? String else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be string")
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard DomainProposalTextPolicy.isValidISODate(trimmed) else {
            throw DomainProposalValidationError.invalidArguments("Invalid ISO date for \(key)")
        }
        return trimmed
    }

    private static func optionalIntInRange(_ root: [String: Any], _ key: String, _ range: ClosedRange<Int>) throws -> Int? {
        guard let raw = root[key], !(raw is NSNull) else { return nil }
        let val = try requireExactInt64(raw, label: key)
        guard (Int64(range.lowerBound)...Int64(range.upperBound)).contains(val) else {
            throw DomainProposalValidationError.invalidArguments("\(key) out of range")
        }
        return Int(val)
    }

    private static func parsePositiveYuanToCents(_ raw: Any) throws -> Int64 {
        let decString: String
        if let str = raw as? String {
            decString = str.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let num = raw as? NSNumber {
            #if canImport(CoreFoundation)
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else {
                throw DomainProposalValidationError.invalidArguments("priceYuan must be numeric")
            }
            #endif
            guard num.doubleValue.isFinite else {
                throw DomainProposalValidationError.invalidArguments("priceYuan must be finite")
            }
            decString = num.stringValue
        } else {
            throw DomainProposalValidationError.invalidArguments("Invalid priceYuan")
        }
        guard let decimal = Decimal(string: decString, locale: Locale(identifier: "en_US_POSIX")),
              decimal > 0 else {
            throw DomainProposalValidationError.invalidArguments("priceYuan must be positive")
        }
        var multiplied = decimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &multiplied, 0, .plain)
        let cents = NSDecimalNumber(decimal: rounded).int64Value
        guard Decimal(cents) == rounded, (1...BeanMetadataStore.maxPriceCents).contains(cents) else {
            throw DomainProposalValidationError.invalidArguments("priceYuan out of range")
        }
        return cents
    }

    private static func parsePositiveGramsToMg(_ raw: Any?, maxGrams: Double) throws -> Int64 {
        guard let raw, !(raw is NSNull) else {
            throw DomainProposalValidationError.invalidArguments("Missing grams value")
        }
        let text: String
        if let str = raw as? String {
            text = str.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let num = raw as? NSNumber {
            #if canImport(CoreFoundation)
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else {
                throw DomainProposalValidationError.invalidArguments("Grams must be numeric")
            }
            #endif
            let d = num.doubleValue
            guard d.isFinite, d > 0.0, d <= maxGrams else {
                throw DomainProposalValidationError.invalidArguments("Grams out of range")
            }
            text = num.stringValue
        } else {
            throw DomainProposalValidationError.invalidArguments("Invalid grams value")
        }
        let mg: Int64
        do {
            mg = try BeanQuantity.parseGrams(text)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid grams precision: \(text)")
        }
        let maxMg = Int64((maxGrams * 1_000.0).rounded())
        guard mg > 0 && mg <= maxMg else {
            throw DomainProposalValidationError.invalidArguments("Grams out of range")
        }
        return mg
    }

    private static func parseJSONObject(_ raw: String) throws -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let obj = parsed as? [String: Any] else {
            throw DomainProposalValidationError.invalidArguments("Invalid JSON object")
        }
        return obj
    }

    private static func requireString(_ root: [String: Any], _ key: String) throws -> String {
        guard let str = root[key] as? String else {
            throw DomainProposalValidationError.invalidArguments("\(key) must be string")
        }
        return str
    }

    private static func requireExactInt64(_ raw: Any, label: String) throws -> Int64 {
        do {
            return try StrictJSON.requireExactInt64(raw, label: label)
        } catch {
            throw DomainProposalValidationError.invalidArguments("\(label) must be integer")
        }
    }
}
