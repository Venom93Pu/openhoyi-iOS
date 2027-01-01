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
        "lastGrind", "rating", "brewNotes", "lotCode", "priceYuan", "priceCents", "currency",
        "storageStatus", "remark", "defaultCurveId",
    ]

    public enum DomainBeanLifecycleValidationResult: Equatable, Sendable {
        case lifecycle(DomainBeanLifecycleProposal)
        case defaultBean(DomainDefaultBeanProposal)
    }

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
                lastGrind: v3.lastGrind,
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
                lastGrind: v3.lastGrind,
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
            let bMeta = batchMetadata(batch.id)
            guard !bMeta.deleted else {
                throw DomainProposalValidationError.invalidArguments("Batch is deleted: \(batchId)")
            }
            let before = DomainBeanEditSnapshot.from(
                batch: batch,
                beanMeta: beanMetadata(batch.bean.id),
                batchMeta: bMeta
            )
            func clearableString(_ key: String, parsed: String?, fallback: String) -> String {
                guard let raw = root[key] else { return fallback }
                if raw is NSNull { return "" }
                return parsed ?? fallback
            }
            func clearableValue<T>(_ key: String, parsed: T?, fallback: T?) -> T? {
                guard let raw = root[key] else { return fallback }
                if raw is NSNull { return nil }
                return parsed
            }

            let nextName: String
            if let rawName = root["beanName"] {
                guard !(rawName is NSNull) else {
                    throw DomainProposalValidationError.invalidArguments("beanName cannot be null")
                }
                guard let parsedName = try optionalSingleLine(root, "beanName", maxChars: BeanMetadataStore.maxDisplayNameChars) else {
                    throw DomainProposalValidationError.invalidArguments("beanName cannot be blank")
                }
                nextName = parsedName
            } else {
                nextName = before.beanName
            }
            let nextFlavor: String
            if let rawFlavor = root["flavorNotes"] {
                if rawFlavor is NSNull {
                    nextFlavor = ""
                } else {
                    nextFlavor = try optionalNormalizedFlavor(root) ?? before.flavorNotes
                }
            } else {
                nextFlavor = before.flavorNotes
            }
            let nextRoasted: String?
            if let rawRoasted = root["roastedOn"] {
                if rawRoasted is NSNull {
                    nextRoasted = nil
                } else {
                    nextRoasted = try optionalISODate(root, "roastedOn")
                }
            } else {
                nextRoasted = before.roastedOn
            }
            let nextOpened: String?
            if let rawOpened = root["openedOn"] {
                if rawOpened is NSNull {
                    nextOpened = nil
                } else {
                    nextOpened = try optionalISODate(root, "openedOn")
                }
            } else {
                nextOpened = before.openedOn
            }

            let v3 = try parseOptionalBeanV3(root)
            let nextDefaultCurveId: String
            switch try parseDefaultCurveEdit(root, resolveBindableCurve: resolveBindableCurve) {
            case .omitted: nextDefaultCurveId = before.defaultCurveId
            case .clear: nextDefaultCurveId = ""
            case .bind(let curveId): nextDefaultCurveId = curveId
            }
            let priceExplicitlyNull = (root["priceYuan"] is NSNull) || (root["priceCents"] is NSNull)
            let nextPriceCents: Int64?
            if let parsed = v3.priceCents {
                nextPriceCents = parsed
            } else if priceExplicitlyNull {
                nextPriceCents = nil
            } else {
                nextPriceCents = before.priceCents
            }
            let nextCurrency: String
            if nextPriceCents == nil {
                nextCurrency = ""
            } else if root["currency"] is NSNull {
                nextCurrency = BeanMetadataStore.defaultCurrency
            } else if let explicit = v3.currency {
                nextCurrency = explicit
            } else {
                nextCurrency = before.currency.isEmpty ? BeanMetadataStore.defaultCurrency : before.currency
            }
            let nextStorageStatus: String
            if root["storageStatus"] == nil || root["storageStatus"] is NSNull {
                nextStorageStatus = before.storageStatus
            } else {
                nextStorageStatus = v3.storageStatus ?? before.storageStatus
            }

            let after = DomainBeanEditSnapshot(
                beanName: nextName,
                flavorNotes: nextFlavor,
                roaster: clearableString("roaster", parsed: v3.roaster, fallback: before.roaster),
                country: clearableString("country", parsed: v3.country, fallback: before.country),
                region: clearableString("region", parsed: v3.region, fallback: before.region),
                farm: clearableString("farm", parsed: v3.farm, fallback: before.farm),
                process: clearableString("process", parsed: v3.process, fallback: before.process),
                variety: clearableString("variety", parsed: v3.variety, fallback: before.variety),
                altitude: clearableString("altitude", parsed: v3.altitude, fallback: before.altitude),
                roastLevel: clearableString("roastLevel", parsed: v3.roastLevel, fallback: before.roastLevel),
                agtron: clearableValue("agtron", parsed: v3.agtron, fallback: before.agtron),
                restDays: clearableValue("restDays", parsed: v3.restDays, fallback: before.restDays),
                peakDays: clearableValue("peakDays", parsed: v3.peakDays, fallback: before.peakDays),
                brewStyle: clearableString("brewStyle", parsed: v3.brewStyle, fallback: before.brewStyle),
                defaultDoseMg: clearableValue("defaultDoseGrams", parsed: v3.defaultDoseMg, fallback: before.defaultDoseMg),
                lastGrind: clearableString("lastGrind", parsed: v3.lastGrind, fallback: before.lastGrind),
                rating: clearableValue("rating", parsed: v3.rating, fallback: before.rating),
                brewNotes: clearableString("brewNotes", parsed: v3.brewNotes, fallback: before.brewNotes),
                lotCode: clearableString("lotCode", parsed: v3.lotCode, fallback: before.lotCode),
                priceCents: nextPriceCents,
                currency: nextCurrency,
                storageStatus: nextStorageStatus,
                remark: clearableString("remark", parsed: v3.remark, fallback: before.remark),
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
                lastGrind: after.lastGrind.isEmpty ? nil : after.lastGrind,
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

        if let customGroup = seqObj["customGroup"] as? [String: Any],
           let steps = customGroup["steps"] as? [[String: Any]] {
            for step in steps {
                if let srcId = step["sourceCurveId"] as? String,
                   DomainProposalTextPolicy.isValidAdvancedPresetCurveId(srcId) {
                    throw DomainProposalValidationError.invalidArguments(
                        "Advanced curves (adv-preset-*) cannot be used inside curve sequences"
                    )
                }
                if let stepCurve = step["curve"] as? [String: Any] {
                    if stepCurve["advancedProfile"] != nil
                        || (stepCurve["schema"] as? NSNumber)?.intValue == 4
                        || ((stepCurve["id"] as? String).map(DomainProposalTextPolicy.isValidAdvancedPresetCurveId) ?? false) {
                        throw DomainProposalValidationError.invalidArguments(
                            "Advanced curves (schema 4) cannot be used inside curve sequences"
                        )
                    }
                }
            }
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
        if let customGroup = after.customGroup,
           customGroup.steps.contains(where: { step in
               step.curve.isAdvancedMode
                   || step.curve.isBuiltInPreset
                   || (step.sourceCurveId.map(DomainProposalTextPolicy.isValidAdvancedPresetCurveId) ?? false)
           }) {
            throw DomainProposalValidationError.invalidArguments(
                "Advanced curves (schema 4 / adv-preset-*) cannot be used inside curve sequences"
            )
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

        func optionalNoteField(
            _ key: String,
            fallback: String,
            maxChars: Int = 4_000,
            singleLine: Bool = false
        ) throws -> String {
            guard let raw = root[key] else { return fallback }
            if raw is NSNull { return "" }
            guard let str = raw as? String else {
                throw DomainProposalValidationError.invalidArguments("\(key) must be string")
            }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return fallback }
            if singleLine {
                guard DomainProposalTextPolicy.isSafeSingleLine(trimmed, maxChars: maxChars) else {
                    throw DomainProposalValidationError.invalidArguments("\(key) must be at most \(maxChars) single-line characters")
                }
            } else {
                guard DomainProposalTextPolicy.isSafeMultiLine(trimmed, maxChars: maxChars) else {
                    throw DomainProposalValidationError.invalidArguments("\(key) must be at most \(maxChars) characters")
                }
            }
            return trimmed
        }

        let after = BrewJournalNotes(
            beanId: nextBeanId,
            beanName: nextBeanName,
            doseMg: nextDoseMg,
            grind: try optionalNoteField("grind", fallback: before.grind, maxChars: 160, singleLine: true),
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

    // MARK: - V2 Proposals Validation

    public static func validateStockAdjust(
        argumentsJSON: String,
        findBatchBalance: (String) -> BatchBalance?,
        beanMetadata: (String) -> BeanMetadata,
        batchMetadata: (String) -> BatchMetadata,
        isBatchInActiveExtraction: (String) -> Bool = { _ in false },
        requireSeenBatch: (String) throws -> Void = { _ in }
    ) throws -> DomainStockAdjustProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let rawItems: [[String: Any]]
        if let itemsVal = root["items"] {
            guard Set(root.keys) == Set(["items"]),
                  let arr = itemsVal as? [[String: Any]],
                  (1...DomainStockAdjustProposal.maxItems).contains(arr.count) else {
                throw DomainProposalValidationError.invalidArguments("items must contain 1..\(DomainStockAdjustProposal.maxItems) entries")
            }
            rawItems = arr
        } else {
            rawItems = [root]
        }
        let allowed: Set<String> = ["batchId", "mode", "targetGrams", "deltaGrams", "reason", "markDone"]
        var seen = Set<String>()
        var items: [DomainStockAdjustItem] = []
        for item in rawItems {
            let unexpected = Set(item.keys).subtracting(allowed)
            guard unexpected.isEmpty else {
                throw DomainProposalValidationError.invalidArguments("Unexpected keys: \(unexpected.sorted().joined(separator: ", "))")
            }
            let batchId = try requireString(item, "batchId")
            guard seen.insert(batchId).inserted else {
                throw DomainProposalValidationError.invalidArguments("Duplicate batchId: \(batchId)")
            }
            try requireSeenBatch(batchId)
            guard let bb = findBatchBalance(batchId) else {
                throw DomainProposalValidationError.invalidArguments("Batch not found: \(batchId)")
            }
            let bMeta = batchMetadata(batchId)
            guard !bMeta.deleted else {
                throw DomainProposalValidationError.invalidArguments("Batch is deleted: \(batchId)")
            }
            let mode = try requireString(item, "mode")
            let targetMg: Int64
            switch mode {
            case "set_remaining":
                guard let rawTarget = item["targetGrams"], !(rawTarget is NSNull) else {
                    throw DomainProposalValidationError.invalidArguments("targetGrams required for set_remaining")
                }
                guard item["deltaGrams"] == nil || item["deltaGrams"] is NSNull else {
                    throw DomainProposalValidationError.invalidArguments("Do not pass deltaGrams with set_remaining")
                }
                targetMg = try parseNonNegativeGramsToMg(rawTarget, maxGrams: 100_000.0)
            case "delta":
                guard let rawDelta = item["deltaGrams"], !(rawDelta is NSNull) else {
                    throw DomainProposalValidationError.invalidArguments("deltaGrams required for delta")
                }
                guard item["targetGrams"] == nil || item["targetGrams"] is NSNull else {
                    throw DomainProposalValidationError.invalidArguments("Do not pass targetGrams with delta")
                }
                let delta = try parseSignedGramsToMg(rawDelta, maxAbsGrams: 100_000.0)
                guard delta != 0 else {
                    throw DomainProposalValidationError.invalidArguments("deltaGrams must be non-zero")
                }
                let next = bb.balanceMg + delta
                guard next >= 0 else {
                    throw DomainProposalValidationError.invalidArguments("Resulting remaining stock cannot be negative")
                }
                targetMg = next
            default:
                throw DomainProposalValidationError.invalidArguments("mode must be 'set_remaining' or 'delta'")
            }
            let reason = try requireString(item, "reason").trimmingCharacters(in: .whitespacesAndNewlines)
            guard DomainProposalTextPolicy.isSafeSingleLine(reason, maxChars: 300) else {
                throw DomainProposalValidationError.invalidArguments("reason must be 1..300 single-line chars")
            }
            let markDone = try optionalBool(item, "markDone") ?? false
            if markDone || targetMg == 0 {
                guard !isBatchInActiveExtraction(batchId) else {
                    throw DomainProposalValidationError.invalidArguments("Batch is currently in an active extraction")
                }
            }
            let effectiveStatus = BeanMetadataStore.effectiveStorageStatus(bMeta)
            let statusChanges = markDone && (!bMeta.archived || effectiveStatus != BeanMetadataStore.statusDone)
            guard targetMg != bb.balanceMg || statusChanges else {
                throw DomainProposalValidationError.invalidArguments("No change for batch '\(batchId)'")
            }
            let beanMeta = beanMetadata(bb.batch.bean.id)
            let displayName = beanMeta.displayName.isEmpty ? bb.batch.bean.name : beanMeta.displayName
            items.append(DomainStockAdjustItem(
                batchId: batchId,
                beanId: bb.batch.bean.id,
                beanName: displayName,
                currentMg: bb.balanceMg,
                targetMg: targetMg,
                reason: reason,
                markDone: markDone,
                previousArchived: bMeta.archived,
                previousStatus: effectiveStatus
            ))
        }
        return DomainStockAdjustProposal(items: items)
    }

    public static func validateBeanLifecycle(
        argumentsJSON: String,
        findBean: (String) -> Bean?,
        findBatch: (String) -> BeanBatch?,
        findBatchBalance: (String) -> BatchBalance?,
        beanMetadata: (String) -> BeanMetadata,
        batchMetadata: (String) -> BatchMetadata,
        currentDefaultBean: () -> DefaultBeanConfig?,
        shotCountForBean: (String) -> Int = { _ in 0 },
        isBatchInActiveExtraction: (String) -> Bool = { _ in false },
        requireSeenBean: (String) throws -> Void = { _ in },
        requireSeenBatch: (String) throws -> Void = { _ in }
    ) throws -> DomainBeanLifecycleValidationResult {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let op = try requireString(root, "operation")
        let allowed: Set<String>
        switch op {
        case "mark_done": allowed = ["operation", "batchIds", "zeroRemaining", "reason"]
        case "restore": allowed = ["operation", "batchIds"]
        case "delete": allowed = ["operation", "batchIds"]
        case "set_default_bean": allowed = ["operation", "beanId", "batchId", "doseGrams"]
        case "clear_default_bean": allowed = ["operation"]
        default:
            throw DomainProposalValidationError.invalidArguments("Unsupported lifecycle operation '\(op)'")
        }
        let unexpected = Set(root.keys).subtracting(allowed)
        guard unexpected.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Unexpected keys: \(unexpected.sorted().joined(separator: ", "))")
        }

        switch op {
        case "mark_done", "restore", "delete":
            guard let rawArr = root["batchIds"] as? [Any],
                  (1...DomainBeanLifecycleProposal.maxItems).contains(rawArr.count) else {
                throw DomainProposalValidationError.invalidArguments("batchIds must contain 1..\(DomainBeanLifecycleProposal.maxItems) IDs")
            }
            let zeroRemaining: Bool
            if op == "mark_done" {
                zeroRemaining = try optionalBool(root, "zeroRemaining") ?? true
            } else {
                zeroRemaining = false
            }
            let reason = op == "mark_done" ? try optionalSingleLine(root, "reason", maxChars: 300) : nil
            let defaultBeanId = currentDefaultBean()?.beanId
            var seen = Set<String>()
            var items: [DomainBeanLifecycleItem] = []
            for entry in rawArr {
                guard let batchId = entry as? String,
                      !batchId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw DomainProposalValidationError.invalidArguments("batchIds must contain non-empty strings")
                }
                guard seen.insert(batchId).inserted else {
                    throw DomainProposalValidationError.invalidArguments("Duplicate batchId: \(batchId)")
                }
                try requireSeenBatch(batchId)
                guard let bb = findBatchBalance(batchId) else {
                    throw DomainProposalValidationError.invalidArguments("Batch not found: \(batchId)")
                }
                let bMeta = batchMetadata(batchId)
                let effectiveStatus = BeanMetadataStore.effectiveStorageStatus(bMeta)
                switch op {
                case "mark_done":
                    guard !bMeta.deleted else {
                        throw DomainProposalValidationError.invalidArguments("Batch is deleted: \(batchId)")
                    }
                    guard !isBatchInActiveExtraction(batchId) else {
                        throw DomainProposalValidationError.invalidArguments("Batch is in active extraction: \(batchId)")
                    }
                    let alreadyDone = bMeta.archived && effectiveStatus == BeanMetadataStore.statusDone
                    guard !alreadyDone || (zeroRemaining && bb.balanceMg > 0) else {
                        throw DomainProposalValidationError.invalidArguments("Batch '\(batchId)' is already finished")
                    }
                case "restore":
                    guard bMeta.deleted || bMeta.archived || effectiveStatus != BeanMetadataStore.statusStock else {
                        throw DomainProposalValidationError.invalidArguments("Batch '\(batchId)' is already active in stock")
                    }
                case "delete":
                    guard !bMeta.deleted else {
                        throw DomainProposalValidationError.invalidArguments("Batch '\(batchId)' is already deleted")
                    }
                    guard !isBatchInActiveExtraction(batchId) else {
                        throw DomainProposalValidationError.invalidArguments("Batch '\(batchId)' is in active extraction and cannot be deleted")
                    }
                default:
                    break
                }
                let beanMeta = beanMetadata(bb.batch.bean.id)
                let displayName = beanMeta.displayName.isEmpty ? bb.batch.bean.name : beanMeta.displayName
                items.append(DomainBeanLifecycleItem(
                    batchId: batchId,
                    beanId: bb.batch.bean.id,
                    beanName: displayName,
                    balanceMg: bb.balanceMg,
                    shotCount: shotCountForBean(bb.batch.bean.id),
                    isDefaultBean: defaultBeanId == bb.batch.bean.id,
                    previousArchived: bMeta.archived,
                    previousStatus: effectiveStatus,
                    previousDeleted: bMeta.deleted
                ))
            }
            return .lifecycle(DomainBeanLifecycleProposal(
                action: op,
                zeroRemaining: zeroRemaining,
                reason: reason,
                items: items
            ))

        case "set_default_bean":
            let beanId = try requireString(root, "beanId")
            try requireSeenBean(beanId)
            guard let bean = findBean(beanId) else {
                throw DomainProposalValidationError.invalidArguments("Bean not found: \(beanId)")
            }
            let batchId = try optionalSingleLine(root, "batchId", maxChars: 256)
            if let batchId {
                try requireSeenBatch(batchId)
                guard let batch = findBatch(batchId),
                      batch.bean.id == beanId,
                      !batchMetadata(batchId).deleted else {
                    throw DomainProposalValidationError.invalidArguments("Batch '\(batchId)' does not belong to active bean '\(beanId)'")
                }
            }
            let doseMg: Int64?
            if let rawDose = root["doseGrams"], !(rawDose is NSNull) {
                doseMg = try parsePositiveGramsToMg(rawDose, maxGrams: Double(BeanMetadataStore.maxDoseMg) / 1_000.0)
            } else {
                doseMg = nil
            }
            let prev = currentDefaultBean()
            let prevName: String? = prev.flatMap { cfg in
                let dn = beanMetadata(cfg.beanId).displayName
                if !dn.isEmpty { return dn }
                return findBean(cfg.beanId)?.name
            }
            let beanMeta = beanMetadata(beanId)
            let displayName = beanMeta.displayName.isEmpty ? bean.name : beanMeta.displayName
            let effectiveDoseMg = doseMg ?? beanMeta.defaultDoseMg ?? DefaultBeanResolver.fallbackDoseMg
            let noChange = prev?.beanId == beanId
                && (batchId == nil || prev?.preferredBatchId == batchId)
                && (doseMg == nil || prev?.doseMg == doseMg)
            guard !noChange else {
                throw DomainProposalValidationError.invalidArguments("Bean '\(displayName)' is already the default bean with these settings")
            }
            return .defaultBean(DomainDefaultBeanProposal(
                clear: false,
                beanId: beanId,
                beanName: displayName,
                preferredBatchId: batchId,
                doseMg: effectiveDoseMg,
                previousBeanId: prev?.beanId,
                previousBeanName: prevName,
                previousBatchId: prev?.preferredBatchId,
                previousDoseMg: prev?.doseMg
            ))

        default: // clear_default_bean
            guard let prev = currentDefaultBean() else {
                throw DomainProposalValidationError.invalidArguments("No default bean is currently set")
            }
            let dn = beanMetadata(prev.beanId).displayName
            let prevName = dn.isEmpty ? findBean(prev.beanId)?.name : dn
            return .defaultBean(DomainDefaultBeanProposal(
                clear: true,
                beanId: nil,
                beanName: nil,
                preferredBatchId: nil,
                doseMg: nil,
                previousBeanId: prev.beanId,
                previousBeanName: prevName,
                previousBatchId: prev.preferredBatchId,
                previousDoseMg: prev.doseMg
            ))
        }
    }

    public static func validateBeanPreparation(
        argumentsJSON: String,
        currentPreparation: () -> BeanPreparationDose?,
        findBatchBalance: (String) -> BatchBalance?,
        beanMetadata: (String) -> BeanMetadata,
        batchMetadata: (String) -> BatchMetadata,
        requireSeenBatch: (String) throws -> Void = { _ in }
    ) throws -> DomainBeanPreparationProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let op = try requireString(root, "operation")
        let allowed: Set<String>
        switch op {
        case "prepare": allowed = ["operation", "batchId", "doseGrams"]
        case "clear": allowed = ["operation"]
        default: throw DomainProposalValidationError.invalidArguments("operation must be 'prepare' or 'clear'")
        }
        let unexpected = Set(root.keys).subtracting(allowed)
        guard unexpected.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Unexpected keys: \(unexpected.sorted().joined(separator: ", "))")
        }
        let current = currentPreparation()
        if let current, current.shotId != nil && !current.associated {
            throw DomainProposalValidationError.invalidArguments("Cannot change preparation while an extraction is pending settlement")
        }
        let prevPending = current.flatMap { ($0.shotId == nil && $0.deductOnBrew) ? $0 : nil }
        switch op {
        case "prepare":
            let batchId = try requireString(root, "batchId")
            try requireSeenBatch(batchId)
            guard let bb = findBatchBalance(batchId) else {
                throw DomainProposalValidationError.invalidArguments("Batch not found: \(batchId)")
            }
            guard !batchMetadata(batchId).deleted else {
                throw DomainProposalValidationError.invalidArguments("Batch is deleted: \(batchId)")
            }
            let doseMg = try parsePositiveGramsToMg(root["doseGrams"], maxGrams: 500.0)
            guard doseMg <= bb.balanceMg else {
                throw DomainProposalValidationError.invalidArguments("Insufficient batch balance for requested dose")
            }
            let dn = beanMetadata(bb.batch.bean.id).displayName
            let displayName = dn.isEmpty ? bb.batch.bean.name : dn
            return DomainBeanPreparationProposal(
                clear: false,
                batchId: batchId,
                beanId: bb.batch.bean.id,
                beanName: displayName,
                doseMg: doseMg,
                previousBatchId: prevPending?.batchId,
                previousBeanName: prevPending?.beanName,
                previousDoseMg: prevPending?.amountMg
            )
        default: // clear
            guard let active = prevPending else {
                throw DomainProposalValidationError.invalidArguments("No active next-cup preparation to clear")
            }
            return DomainBeanPreparationProposal(
                clear: true,
                batchId: nil,
                beanId: nil,
                beanName: nil,
                doseMg: nil,
                previousBatchId: active.batchId,
                previousBeanName: active.beanName,
                previousDoseMg: active.amountMg
            )
        }
    }

    public static func validateShotCleanup(
        argumentsJSON: String,
        findShot: (String) -> BrewJournalEntry?,
        resolveCurveName: (String) -> String?,
        beanMetadata: (String) -> BeanMetadata,
        refundableMgForShot: (String) -> Int64,
        isShotActive: (String) -> Bool = { _ in false },
        selectedHistoryId: String? = nil,
        requireSeenShot: (String) throws -> Void = { _ in }
    ) throws -> DomainShotCleanupProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let allowed: Set<String> = ["shotIds", "shotId", "revertBeans"]
        let unexpected = Set(root.keys).subtracting(allowed)
        guard unexpected.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Unexpected keys: \(unexpected.sorted().joined(separator: ", "))")
        }
        let rawIds: [String]
        if let arrVal = root["shotIds"], !(arrVal is NSNull) {
            guard let arr = arrVal as? [Any],
                  (1...DomainShotCleanupProposal.maxItems).contains(arr.count) else {
                throw DomainProposalValidationError.invalidArguments("shotIds must contain 1..\(DomainShotCleanupProposal.maxItems) IDs")
            }
            var ids: [String] = []
            for v in arr {
                guard let id = v as? String, ExtractionSamplesProjection.isValidShotId(id) else {
                    throw DomainProposalValidationError.invalidArguments("Invalid shotId in shotIds")
                }
                ids.append(id)
            }
            rawIds = ids
        } else if let singleVal = root["shotId"], !(singleVal is NSNull) {
            guard let id = singleVal as? String, ExtractionSamplesProjection.isValidShotId(id) else {
                throw DomainProposalValidationError.invalidArguments("Invalid shotId")
            }
            rawIds = [id]
        } else {
            throw DomainProposalValidationError.invalidArguments("shotIds or shotId is required")
        }
        let revertBeans = try optionalBool(root, "revertBeans") ?? true
        var seen = Set<String>()
        var items: [DomainShotCleanupItem] = []
        for shotId in rawIds {
            guard seen.insert(shotId).inserted else {
                throw DomainProposalValidationError.invalidArguments("Duplicate shotId: \(shotId)")
            }
            try requireSeenShot(shotId)
            if let selectedHistoryId, shotId != selectedHistoryId {
                throw DomainProposalValidationError.invalidArguments("Shot outside selected history scope")
            }
            guard !isShotActive(shotId) else {
                throw DomainProposalValidationError.invalidArguments("Shot '\(shotId)' is currently active")
            }
            guard let entry = findShot(shotId) else {
                throw DomainProposalValidationError.invalidArguments("Shot not found: \(shotId)")
            }
            let curveName = resolveCurveName(entry.observation.curveId) ?? entry.observation.curveId
            let beanName: String?
            if let beanId = entry.notes.beanId {
                let dn = beanMetadata(beanId).displayName
                beanName = dn.isEmpty ? entry.notes.beanName : dn
            } else {
                beanName = entry.notes.beanName
            }
            let trimmedBean = beanName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let refundableMg = revertBeans ? max(0, refundableMgForShot(shotId)) : 0
            items.append(DomainShotCleanupItem(
                shotId: shotId,
                curveId: entry.observation.curveId,
                curveName: curveName,
                startedAtMs: entry.observation.startedAtMs,
                beanName: trimmedBean,
                revertBeans: revertBeans && refundableMg > 0,
                refundableMg: refundableMg
            ))
        }
        return DomainShotCleanupProposal(items: items)
    }

    public static func validateCurveMeta(
        argumentsJSON: String,
        findCustomCurve: (String) -> CustomCurveDocument?,
        isCurveInUse: (String) -> Bool = { _ in false },
        requireSeenCurve: (String) throws -> Void = { _ in }
    ) throws -> DomainCurveMetaProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        let allowed: Set<String> = ["curveId", "name", "category"]
        let unexpected = Set(root.keys).subtracting(allowed)
        guard unexpected.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Unexpected keys: \(unexpected.sorted().joined(separator: ", "))")
        }
        let curveId = try requireString(root, "curveId")
        if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(curveId) {
            throw DomainProposalValidationError.invalidArguments(
                "Built-in advanced preset curves cannot be renamed directly; use copy_from_factory instead"
            )
        }
        guard DomainProposalTextPolicy.isValidDraftCurveId(curveId) else {
            throw DomainProposalValidationError.invalidArguments("Only editable custom draft-* curves can be renamed")
        }
        try requireSeenCurve(curveId)
        guard let existing = findCustomCurve(curveId) else {
            throw DomainProposalValidationError.invalidArguments("Custom curve not found: \(curveId)")
        }
        guard existing.isEditable, !existing.isBuiltInPreset else {
            throw DomainProposalValidationError.invalidArguments("Curve is not editable")
        }
        guard !isCurveInUse(curveId) else {
            throw DomainProposalValidationError.invalidArguments("Curve is currently in use")
        }
        let nextName: String
        if let rawName = root["name"], !(rawName is NSNull) {
            let trimmed = try requireString(root, "name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard DomainProposalTextPolicy.isSafeSingleLine(trimmed, maxChars: 100) else {
                throw DomainProposalValidationError.invalidArguments("Invalid curve name")
            }
            nextName = trimmed
        } else {
            nextName = existing.name
        }
        let nextCategory: String?
        if root["category"] == nil {
            nextCategory = existing.category
        } else if root["category"] is NSNull {
            nextCategory = nil
        } else {
            let cat = try requireString(root, "category").trimmingCharacters(in: .whitespacesAndNewlines)
            guard CustomCurveDocument.allowedCategories.contains(cat) else {
                let allowedList = CustomCurveDocument.allowedCategories.sorted().joined(separator: ", ")
                throw DomainProposalValidationError.invalidArguments("Unsupported category '\(cat)'. Allowed: \(allowedList)")
            }
            nextCategory = cat
        }
        guard nextName != existing.name || nextCategory != existing.category else {
            throw DomainProposalValidationError.invalidArguments("Curve metadata edit must change name or category")
        }
        let updatedPreview = DomainCurveMetaProposal.applying(
            name: nextName,
            category: nextCategory,
            to: existing
        )
        do {
            try updatedPreview.validate()
        } catch {
            throw DomainProposalValidationError.invalidArguments("Updated curve metadata failed validation: \(error)")
        }
        let expectedJSON: String
        do {
            expectedJSON = try existing.encode()
        } catch {
            throw DomainProposalValidationError.invalidArguments("Failed to encode existing curve: \(error)")
        }
        guard expectedJSON.utf8.count <= DomainReadOnlyQuery.maxCurveDocumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: DomainReadOnlyQuery.maxCurveDocumentBytes)
        }
        return DomainCurveMetaProposal(
            curveId: curveId,
            beforeName: existing.name,
            afterName: nextName,
            beforeCategory: existing.category,
            afterCategory: nextCategory,
            expectedDocumentJSON: expectedJSON
        )
    }

    public static func validateCurveDelete(
        argumentsJSON: String,
        findCustomCurve: (String) -> CustomCurveDocument?,
        findUserSequence: (String) -> CurveSequenceDocument?,
        affectedPresetSlots: (String) -> [Int],
        isCurveInUse: (String) -> Bool = { _ in false },
        requireSeenCurve: (String) throws -> Void = { _ in },
        requireSeenSequence: (String) throws -> Void = { _ in }
    ) throws -> DomainCurveDeleteProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        guard Set(root.keys) == Set(["id"]) else {
            throw DomainProposalValidationError.invalidArguments("Expected exact key 'id'")
        }
        let id = try requireString(root, "id")
        if DomainProposalTextPolicy.isValidFactoryCurveId(id) {
            throw DomainProposalValidationError.invalidArguments("Built-in factory curves cannot be deleted")
        }
        if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id) {
            throw DomainProposalValidationError.invalidArguments("Built-in advanced preset curves cannot be deleted")
        }
        if CurveSequenceDocument.isPresetId(id) {
            throw DomainProposalValidationError.invalidArguments("Built-in preset sequences cannot be deleted")
        }
        if DomainProposalTextPolicy.isValidDraftCurveId(id) {
            try requireSeenCurve(id)
            guard let doc = findCustomCurve(id) else {
                throw DomainProposalValidationError.invalidArguments("Custom curve not found: \(id)")
            }
            guard !isCurveInUse(id) else {
                throw DomainProposalValidationError.invalidArguments("Curve is currently in use by an active extraction")
            }
            let encoded: String
            do {
                encoded = try doc.encode()
            } catch {
                throw DomainProposalValidationError.invalidArguments("Failed to encode curve: \(error)")
            }
            return DomainCurveDeleteProposal(
                targetId: id,
                isSequence: false,
                name: doc.name,
                affectedSlots: affectedPresetSlots(id).filter { PresetSlots.userFacingSlots.contains($0) }.sorted(),
                expectedDocumentJSON: encoded
            )
        }
        if CurveSequenceDocument.isUserId(id) {
            try requireSeenSequence(id)
            guard let doc = findUserSequence(id) else {
                throw DomainProposalValidationError.invalidArguments("Sequence not found: \(id)")
            }
            guard !isCurveInUse(id) else {
                throw DomainProposalValidationError.invalidArguments("Sequence is currently in use by an active extraction")
            }
            let encoded: String
            do {
                encoded = try doc.encode()
            } catch {
                throw DomainProposalValidationError.invalidArguments("Failed to encode sequence: \(error)")
            }
            return DomainCurveDeleteProposal(
                targetId: id,
                isSequence: true,
                name: doc.name,
                affectedSlots: affectedPresetSlots(id).filter { PresetSlots.userFacingSlots.contains($0) }.sorted(),
                expectedDocumentJSON: encoded
            )
        }
        throw DomainProposalValidationError.invalidArguments("Invalid id '\(id)': expected custom draft-<UUID> or user seq-<UUID>")
    }

    public static func validatePresetSlot(
        argumentsJSON: String,
        resolveBindableCurve: (String) -> String?,
        currentPresetSlotCurveId: (Int) -> String?,
        requireSeenCurve: (String) throws -> Void = { _ in },
        requireSeenSequence: (String) throws -> Void = { _ in }
    ) throws -> DomainPresetSlotProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        let root = try parseJSONObject(argumentsJSON)
        guard Set(root.keys) == Set(["slot", "curveId"]) else {
            throw DomainProposalValidationError.invalidArguments("Expected exact keys 'slot' and 'curveId'")
        }
        let slot: Int
        if let str = root["slot"] as? String {
            switch str.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "A", "1": slot = 1
            case "B", "2": slot = 2
            case "C", "3": slot = 3
            case "D", "4": slot = 4
            default:
                throw DomainProposalValidationError.invalidArguments("Invalid slot '\(str)': expected A, B, C, or D (or 1..4)")
            }
        } else if let raw = root["slot"], !(raw is NSNull) {
            let val = try requireExactInt64(raw, label: "slot")
            slot = Int(val)
        } else {
            throw DomainProposalValidationError.invalidArguments("Invalid slot: expected A..D or 1..4")
        }
        guard PresetSlots.userFacingSlots.contains(slot) else {
            throw DomainProposalValidationError.invalidArguments("Slot must be A..D (1..4)")
        }
        let afterId: String?
        if root["curveId"] is NSNull {
            afterId = nil
        } else {
            let trimmed = try requireString(root, "curveId").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw DomainProposalValidationError.invalidArguments("Pass null to clear slot, or an exact curve/sequence ID")
            }
            afterId = trimmed
        }
        let afterName: String?
        if let afterId {
            if DomainProposalTextPolicy.isValidFactoryCurveId(afterId)
                || DomainProposalTextPolicy.isValidDraftCurveId(afterId)
                || DomainProposalTextPolicy.isValidAdvancedPresetCurveId(afterId) {
                try requireSeenCurve(afterId)
            } else if CurveSequenceDocument.isUserId(afterId) || CurveSequenceDocument.isPresetId(afterId) {
                try requireSeenSequence(afterId)
            } else {
                throw DomainProposalValidationError.invalidArguments("Invalid curveId '\(afterId)'")
            }
            guard let resolved = resolveBindableCurve(afterId),
                  !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DomainProposalValidationError.invalidArguments("Curve or sequence '\(afterId)' not found or not startable")
            }
            afterName = resolved
        } else {
            afterName = nil
        }
        let beforeRaw = currentPresetSlotCurveId(slot)
        let beforeId = beforeRaw == PresetSlots.empty ? nil : beforeRaw
        let beforeName = beforeId.map { resolveBindableCurve($0) ?? $0 }
        guard beforeId != afterId else {
            let slotLabel = (try? PresetSlots.label(slot: slot)) ?? String(slot)
            throw DomainProposalValidationError.invalidArguments("Slot \(slotLabel) already has this binding")
        }
        return DomainPresetSlotProposal(
            slot: slot,
            beforeCurveId: beforeId,
            beforeCurveName: beforeName,
            afterCurveId: afterId,
            afterCurveName: afterName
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
        let lastGrind: String?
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
            || DomainProposalTextPolicy.isValidAdvancedPresetCurveId(curveId)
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

        let lastGrind = try optionalSingleLine(root, "lastGrind", maxChars: BeanMetadataStore.maxGrindChars)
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
            lastGrind: lastGrind,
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
        let mg = try parseNonNegativeGramsToMg(raw, maxGrams: maxGrams)
        guard mg > 0 else {
            throw DomainProposalValidationError.invalidArguments("Grams must be positive")
        }
        return mg
    }

    private static func parseNonNegativeGramsToMg(_ raw: Any?, maxGrams: Double) throws -> Int64 {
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
            guard d.isFinite, d >= 0.0, d <= maxGrams else {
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
        guard mg >= 0 && mg <= maxMg else {
            throw DomainProposalValidationError.invalidArguments("Grams out of range")
        }
        return mg
    }

    private static func parseSignedGramsToMg(_ raw: Any?, maxAbsGrams: Double) throws -> Int64 {
        guard let raw, !(raw is NSNull) else {
            throw DomainProposalValidationError.invalidArguments("Missing deltaGrams value")
        }
        let text: String
        if let str = raw as? String {
            text = str.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let num = raw as? NSNumber {
            #if canImport(CoreFoundation)
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else {
                throw DomainProposalValidationError.invalidArguments("deltaGrams must be numeric")
            }
            #endif
            guard num.doubleValue.isFinite else {
                throw DomainProposalValidationError.invalidArguments("deltaGrams must be finite")
            }
            text = num.stringValue
        } else {
            throw DomainProposalValidationError.invalidArguments("Invalid deltaGrams")
        }
        guard let decimal = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DomainProposalValidationError.invalidArguments("Invalid deltaGrams: \(text)")
        }
        let absVal = decimal < 0 ? -decimal : decimal
        guard absVal <= Decimal(maxAbsGrams) else {
            throw DomainProposalValidationError.invalidArguments("deltaGrams out of range")
        }
        var multiplied = decimal * 1_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &multiplied, 0, .plain)
        let mg = NSDecimalNumber(decimal: rounded).int64Value
        guard Decimal(mg) == rounded else {
            throw DomainProposalValidationError.invalidArguments("deltaGrams precision overflow")
        }
        return mg
    }

    private static func optionalBool(_ root: [String: Any], _ key: String) throws -> Bool? {
        guard let raw = root[key], !(raw is NSNull) else { return nil }
        guard let num = raw as? NSNumber else {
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
