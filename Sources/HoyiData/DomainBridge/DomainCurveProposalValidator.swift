import Foundation
import HoyiProtocol

/// Shared custom-curve proposal validator for M5b (`HoyiAI`) and M5c (`HoyiNetwork` Open MCP).
///
/// Enforces:
/// - Duplicate-key scanning on raw JSON (blocking disguised `transcribe_screenshot` envelopes)
/// - Deterministic `transcribe_screenshot` -> schema-3 mapping restricted to app-trusted attachment IDs
/// - Dual-scale (`scaleConnected = false` & `true`) `CustomCurveStartPolicy` / `CustomPressureStartPolicy` checks
/// - `CustomCurveStore` revision anti-ABA binding on save
public enum DomainCurveProposalValidator {
    public static let maxArgumentBytes = 36 * 1_024
    public static let maxCurvePayloadBytes = 32 * 1_024

    private static let decimalNumberRegex = try! NSRegularExpression(pattern: #"\A-?[0-9]+(?:\.[0-9]+)?\z"#)

    /// Scans raw JSON text for duplicate keys within any JSON object scope.
    /// When `onlyForScreenshotOperation == true`, returns `true` iff a duplicate key exists AND
    /// the root object declares (or previously declared before normalization) `"operation": "transcribe_screenshot"`.
    public static func hasDuplicateJSONKeys(
        _ raw: String,
        onlyForScreenshotOperation: Bool = false
    ) throws -> Bool {
        let chars = Array(raw)
        var scopes: [Set<String>] = []
        var sawScreenshotOp = !onlyForScreenshotOperation
        var sawDuplicate = false
        var index = 0

        func stringEnd(from start: Int) throws -> Int {
            var pos = start + 1
            while pos < chars.count {
                if chars[pos] == "\\" {
                    pos += 2
                    continue
                }
                if chars[pos] == "\"" {
                    return pos + 1
                }
                pos += 1
            }
            throw DomainProposalValidationError.invalidArguments("Unterminated JSON string")
        }

        func decodeString(start: Int, end: Int) throws -> String {
            let slice = String(chars[start..<end])
            if !slice.contains("\\") {
                return String(chars[(start + 1)..<(end - 1)])
            }
            guard let data = slice.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let text = parsed as? String else {
                throw DomainProposalValidationError.invalidArguments("Malformed JSON string escape")
            }
            return text
        }

        func skipWhitespace(from start: Int) -> Int {
            var pos = start
            while pos < chars.count && (chars[pos] == " " || chars[pos] == "\t" || chars[pos] == "\r" || chars[pos] == "\n") {
                pos += 1
            }
            return pos
        }

        while index < chars.count {
            let ch = chars[index]
            index += 1
            switch ch {
            case "{":
                scopes.append([])
            case "}":
                guard !scopes.isEmpty else {
                    throw DomainProposalValidationError.invalidArguments("Unbalanced JSON brace")
                }
                scopes.removeLast()
            case "\"":
                let start = index - 1
                let end = try stringEnd(from: start)
                index = end
                let colon = skipWhitespace(from: end)
                if colon < chars.count && chars[colon] == ":" {
                    guard !scopes.isEmpty else {
                        throw DomainProposalValidationError.invalidArguments("Key outside object")
                    }
                    let key = try decodeString(start: start, end: end)
                    if !scopes[scopes.count - 1].insert(key).inserted {
                        sawDuplicate = true
                    }
                    if !sawScreenshotOp && scopes.count == 1 && key == "operation" {
                        let valStart = skipWhitespace(from: colon + 1)
                        if valStart < chars.count && chars[valStart] == "\"" {
                            let valEnd = try stringEnd(from: valStart)
                            if try decodeString(start: valStart, end: valEnd) == "transcribe_screenshot" {
                                sawScreenshotOp = true
                            }
                        }
                    }
                }
            default:
                break
            }
        }
        return sawScreenshotOp && sawDuplicate
    }

    /// Deterministically transcribes a HOYI screenshot transcription envelope into a validated schema-3
    /// `CustomCurveDocument` wrapped in `{"operation":"create","curve":{...}}` (without `"id"`).
    public static func transcribeScreenshot(
        rawJSON: String,
        availableImageIds: Set<String>
    ) throws -> (document: CustomCurveDocument, attachmentId: String) {
        guard rawJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        if try hasDuplicateJSONKeys(rawJSON, onlyForScreenshotOperation: false) {
            throw DomainProposalValidationError.duplicateKey("Duplicate key in screenshot transcription")
        }
        let root = try parseJSONObject(rawJSON)
        let transcription: [String: Any]
        if let op = root["operation"] as? String, op == "transcribe_screenshot" {
            guard Set(root.keys) == Set(["operation", "transcription"]),
                  let nested = root["transcription"] as? [String: Any] else {
                throw DomainProposalValidationError.invalidArguments("Expected exact keys operation & transcription")
            }
            let nestedBytes = DomainReadOnlyQuery.serializeObject(nested).utf8.count
            guard nestedBytes <= maxCurvePayloadBytes else {
                throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxCurvePayloadBytes)
            }
            transcription = nested
        } else {
            transcription = root
        }

        let requiredKeys: Set<String> = [
            "sourceAttachmentId", "name", "mode", "logic", "firstStageUnit",
            "temperatureC", "totalWaterMl", "targetWeightG", "compensationG",
            "preinfusionSeconds", "firstDurationSeconds", "stages",
        ]
        guard Set(transcription.keys) == requiredKeys else {
            throw DomainProposalValidationError.invalidArguments("Missing or extra screenshot transcription keys")
        }

        func requireText(_ obj: [String: Any], _ key: String) throws -> String {
            guard let text = obj[key] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DomainProposalValidationError.invalidArguments("Missing screenshot value \(key)")
            }
            return text
        }

        func requireScaledInt(_ obj: [String: Any], _ key: String, decimalPlaces: Int) throws -> Int {
            guard let raw = obj[key], !(raw is NSNull), !(raw is String),
                  let number = raw as? NSNumber else {
                throw DomainProposalValidationError.invalidArguments("Missing numeric screenshot value \(key)")
            }
            #if canImport(CoreFoundation)
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw DomainProposalValidationError.invalidArguments("\(key) must be numeric")
            }
            #endif
            let decimalText: String
            if let decNum = raw as? NSDecimalNumber {
                decimalText = decNum.stringValue
            } else {
                #if canImport(CoreFoundation)
                if CFNumberIsFloatType(number) {
                    decimalText = String(number.doubleValue)
                } else {
                    decimalText = String(number.int64Value)
                }
                #else
                decimalText = String(number.doubleValue)
                #endif
            }
            guard StrictJSON.matches(decimalNumberRegex, decimalText),
                  let decimal = Decimal(string: decimalText, locale: Locale(identifier: "en_US_POSIX")) else {
                throw DomainProposalValidationError.invalidArguments("Invalid decimal format for \(key)")
            }
            var factor: Decimal = 1
            for _ in 0..<decimalPlaces { factor *= 10 }
            let scaled = decimal * factor
            var rounded = Decimal()
            var mutableScaled = scaled
            NSDecimalRound(&rounded, &mutableScaled, 0, .plain)
            guard rounded == scaled else {
                throw DomainProposalValidationError.invalidArguments("Excess precision for \(key)")
            }
            let ns = NSDecimalNumber(decimal: scaled)
            let asInt64 = ns.int64Value
            guard Decimal(asInt64) == scaled, let exact = Int(exactly: asInt64) else {
                throw DomainProposalValidationError.invalidArguments("Integer overflow for \(key)")
            }
            return exact
        }

        let attachmentId = try requireText(transcription, "sourceAttachmentId")
        guard availableImageIds.contains(attachmentId) else {
            throw DomainProposalValidationError.invalidArguments("Untrusted sourceAttachmentId")
        }

        let name = try requireText(transcription, "name")
        guard DomainProposalTextPolicy.isSafeSingleLine(name, maxChars: 100) else {
            throw DomainProposalValidationError.invalidArguments("Unsafe curve name")
        }

        let modeText = try requireText(transcription, "mode")
        let flow: Bool
        switch modeText {
        case "pressure": flow = false
        case "flow": flow = true
        default: throw DomainProposalValidationError.invalidArguments("Unknown screenshot mode")
        }

        let logicText = try requireText(transcription, "logic")
        let pressureLogic: Bool
        switch logicText {
        case "constant":
            guard !flow else { throw DomainProposalValidationError.invalidArguments("constant logic requires pressure mode") }
            pressureLogic = false
        case "follow":
            guard !flow else { throw DomainProposalValidationError.invalidArguments("follow logic requires pressure mode") }
            pressureLogic = true
        case "ls":
            guard flow else { throw DomainProposalValidationError.invalidArguments("ls logic requires flow mode") }
            pressureLogic = false
        case "hs":
            guard flow else { throw DomainProposalValidationError.invalidArguments("hs logic requires flow mode") }
            pressureLogic = true
        default:
            throw DomainProposalValidationError.invalidArguments("Unknown screenshot logic")
        }

        let firstUnit = try requireText(transcription, "firstStageUnit")
        let firstSegmentFlow: Bool
        switch firstUnit {
        case "bar":
            firstSegmentFlow = false
        case "ml_per_second":
            guard flow else { throw DomainProposalValidationError.invalidArguments("ml_per_second first stage requires flow mode") }
            firstSegmentFlow = true
        default:
            throw DomainProposalValidationError.invalidArguments("Unknown firstStageUnit")
        }

        guard let rawStages = transcription["stages"] as? [[String: Any]],
              (2...4).contains(rawStages.count) else {
            throw DomainProposalValidationError.invalidArguments("Screenshot transcription requires 2..4 stages")
        }

        var stages: [CustomCurveDocument.Stage] = []
        stages.reserveCapacity(rawStages.count)
        for (index, stageObj) in rawStages.enumerated() {
            guard Set(stageObj.keys) == Set(["target", "unit", "waterMl"]) else {
                throw DomainProposalValidationError.invalidArguments("Invalid stage keys at \(index)")
            }
            let expectedUnit = (flow && (index > 0 || firstSegmentFlow)) ? "ml_per_second" : "bar"
            guard try requireText(stageObj, "unit") == expectedUnit else {
                throw DomainProposalValidationError.invalidArguments("Stage unit mismatch at \(index)")
            }
            let target = try requireScaledInt(stageObj, "target", decimalPlaces: 1)
            let waterTenths = try requireScaledInt(stageObj, "waterMl", decimalPlaces: 1)
            guard waterTenths % 10 == 0 else {
                throw DomainProposalValidationError.invalidArguments("Stage water must be whole mL")
            }
            stages.append(CustomCurveDocument.Stage(target: target, waterTenthsMl: waterTenths))
        }

        let inactiveStages = Array(repeating: CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0), count: 4 - stages.count)
        let document = CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: name,
            temperatureC: try requireScaledInt(transcription, "temperatureC", decimalPlaces: 0),
            targetHundredthsGram: try requireScaledInt(transcription, "targetWeightG", decimalPlaces: 2),
            controlMode: flow ? .flow : .pressure,
            stages: stages,
            totalWaterLimitMl: try requireScaledInt(transcription, "totalWaterMl", decimalPlaces: 0),
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: pressureLogic,
                variableFlowLogic: flow,
                firstSegmentFlowMode: firstSegmentFlow,
                preinfusionSeconds: try requireScaledInt(transcription, "preinfusionSeconds", decimalPlaces: 0),
                firstDurationSeconds: try requireScaledInt(transcription, "firstDurationSeconds", decimalPlaces: 0),
                compensationHundredthsGram: try requireScaledInt(transcription, "compensationG", decimalPlaces: 2),
                inactiveStages: inactiveStages
            )
        )

        do {
            try document.validate()
        } catch {
            throw DomainProposalValidationError.invalidArguments("Transcribed curve failed validation: \(error)")
        }
        guard document.targetHundredthsGram % 10 == 0,
              (document.configuration?.compensationHundredthsGram ?? 0) % 10 == 0 else {
            throw DomainProposalValidationError.invalidArguments("Weights must align to 0.1g")
        }
        try verifyExecutableBothScaleModes(document)
        return (document, attachmentId)
    }

    /// Validates any `propose_custom_curve` payload and binds the current `CustomCurveStore` revision.
    public static func validate(
        argumentsJSON: String,
        store: CustomCurveStore,
        resolveFactory: @Sendable (String) async -> FactoryCurve? = { _ in nil },
        availableImageIds: Set<String> = [],
        resolveAdvancedPreset: @Sendable (String) async -> CustomCurveDocument? = { id in
            guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id),
                  let spec = AdvancedCurveCatalog.template(for: id) else {
                return nil
            }
            return try? AdvancedCurveCatalog.toDocument(spec)
        }
    ) async throws -> DomainCustomCurveProposal {
        guard argumentsJSON.utf8.count <= maxArgumentBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxArgumentBytes)
        }
        if try hasDuplicateJSONKeys(argumentsJSON, onlyForScreenshotOperation: true) {
            throw DomainProposalValidationError.duplicateKey("Duplicate key detected in screenshot proposal")
        }

        let root = try parseJSONObject(argumentsJSON)
        guard let opStr = root["operation"] as? String,
              let operation = DomainCustomCurveProposal.Operation(rawValue: opStr) else {
            throw DomainProposalValidationError.invalidArguments("Unsupported curve operation")
        }

        if operation == .transcribeScreenshot {
            let (doc, attachmentId) = try transcribeScreenshot(
                rawJSON: argumentsJSON,
                availableImageIds: availableImageIds
            )
            let (revision, _) = await store.aiWriteSnapshot(id: nil)
            return DomainCustomCurveProposal(
                operation: .transcribeScreenshot,
                before: nil,
                after: doc,
                expectedRevision: revision,
                sourceAttachmentId: attachmentId
            )
        }

        guard argumentsJSON.utf8.count <= maxCurvePayloadBytes else {
            throw DomainProposalValidationError.payloadTooLarge(maxBytes: maxCurvePayloadBytes)
        }

        let expectedKeys: Set<String>
        switch operation {
        case .create: expectedKeys = ["operation", "curve"]
        case .replace: expectedKeys = ["operation", "targetId", "curve"]
        case .copyFromFactory: expectedKeys = ["operation", "sourceId", "curve"]
        case .transcribeScreenshot: expectedKeys = ["operation", "transcription"]
        }
        guard Set(root.keys) == expectedKeys else {
            throw DomainProposalValidationError.invalidArguments("Unexpected curve proposal keys")
        }

        let targetId: String?
        if operation == .replace {
            guard let t = root["targetId"] as? String, DomainProposalTextPolicy.isValidDraftCurveId(t) else {
                throw DomainProposalValidationError.invalidArguments("replace requires valid draft-<uuid> targetId")
            }
            targetId = t
        } else {
            targetId = nil
        }

        let (revision, existingBefore) = await store.aiWriteSnapshot(id: targetId)
        if operation == .replace {
            guard let existingBefore, existingBefore.id == targetId, existingBefore.isEditable else {
                throw DomainProposalValidationError.invalidArguments("Editable custom curve required for replace")
            }
        }

        guard let curveObj = root["curve"] as? [String: Any], curveObj["id"] == nil else {
            throw DomainProposalValidationError.invalidArguments("curve must be a JSON object without id")
        }

        let factorySourceId: String?
        let factorySourceFingerprint: String?
        let factoryBaseline: CustomCurveDocument?
        let resolvedId = targetId ?? CustomCurveDocument.newId()

        if operation == .copyFromFactory {
            guard let sourceId = root["sourceId"] as? String else {
                throw DomainProposalValidationError.invalidArguments("Valid existing factory or advanced preset sourceId required")
            }
            if DomainProposalTextPolicy.isValidFactoryCurveId(sourceId) {
                guard let factory = await resolveFactory(sourceId),
                      factory.id == sourceId else {
                    throw DomainProposalValidationError.invalidArguments("Valid existing factory sourceId required")
                }
                let baseDoc = try CustomCurveDocument.fromFactory(factory, id: resolvedId)
                factorySourceId = sourceId
                factorySourceFingerprint = try CustomCurveFingerprint.of(baseDoc)
                factoryBaseline = baseDoc
            } else if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(sourceId) {
                guard let preset = await resolveAdvancedPreset(sourceId),
                      preset.id == sourceId,
                      preset.isBuiltInPreset,
                      preset.isAdvancedMode else {
                    throw DomainProposalValidationError.invalidArguments("Valid existing built-in advanced preset sourceId required")
                }
                let baseDoc = try CustomCurveDocument.fromAdvancedPreset(preset, id: resolvedId)
                factorySourceId = sourceId
                factorySourceFingerprint = try CustomCurveFingerprint.of(baseDoc)
                factoryBaseline = baseDoc
            } else {
                throw DomainProposalValidationError.invalidArguments("Valid existing factory-v3-* or adv-preset-* sourceId required")
            }
        } else {
            factorySourceId = nil
            factorySourceFingerprint = nil
            factoryBaseline = nil
        }

        var curveWithId = curveObj
        curveWithId["id"] = resolvedId
        let encodedCurve = DomainReadOnlyQuery.serializeObject(curveWithId)
        let after: CustomCurveDocument
        do {
            after = try CustomCurveDocument.decode(encodedCurve)
        } catch {
            throw DomainProposalValidationError.invalidArguments("Invalid curve document: \(error)")
        }
        if operation == .replace,
           let existingBefore,
           existingBefore.isAdvancedMode,
           !after.isAdvancedMode {
            throw DomainProposalValidationError.invalidArguments(
                "Cannot replace an existing schema 4 advanced curve with a legacy schema 1-3 curve; keep schema 4 with advancedProfile or use propose_curve_meta to rename/recategorize."
            )
        }
        guard after.isEditable, !after.isBuiltInPreset else {
            throw DomainProposalValidationError.invalidArguments("Proposal curve must be editable")
        }
        guard DomainProposalTextPolicy.isSafeSingleLine(after.name, maxChars: 100) else {
            throw DomainProposalValidationError.invalidArguments("Unsafe curve name")
        }
        if let adv = after.advancedProfile {
            for (idx, stage) in adv.stages.enumerated() where !stage.name.isEmpty {
                guard DomainProposalTextPolicy.isSafeSingleLine(
                    stage.name,
                    maxChars: AdvancedCurveProfile.maxStageNameLength
                ) else {
                    throw DomainProposalValidationError.invalidArguments("Unsafe stage name at stage \(idx + 1)")
                }
            }
        }
        try verifyExecutableBothScaleModes(after)

        return DomainCustomCurveProposal(
            operation: operation,
            before: existingBefore ?? factoryBaseline,
            after: after,
            expectedRevision: revision,
            factorySourceId: factorySourceId,
            factorySourceFingerprint: factorySourceFingerprint
        )
    }

    /// Commits a user-confirmed curve editor document with strict `CustomCurveStore.revision` anti-ABA check.
    @discardableResult
    public static func verifyAndSave(
        proposal: DomainCustomCurveProposal,
        edited: CustomCurveDocument,
        store: CustomCurveStore,
        permitted: @Sendable () -> Bool = { true }
    ) async throws -> CustomCurveDocument {
        guard edited.id == proposal.after.id,
              edited.isEditable,
              !edited.isBuiltInPreset,
              DomainProposalTextPolicy.isValidDraftCurveId(edited.id) else {
            throw DomainProposalValidationError.invalidArguments("Edited curve ID/mode mismatch")
        }
        if proposal.operation == .replace,
           proposal.before?.isAdvancedMode == true,
           !edited.isAdvancedMode {
            throw DomainProposalValidationError.invalidArguments(
                "Cannot replace an existing schema 4 advanced curve with a legacy schema 1-3 curve"
            )
        }
        try verifyExecutableBothScaleModes(edited)
        let expectedBefore = proposal.operation == .replace ? proposal.before : nil
        try await store.saveAiConfirmed(
            edited,
            expected: expectedBefore,
            expectedRevision: proposal.expectedRevision,
            permitted: permitted
        )
        return edited
    }

    private static func verifyExecutableBothScaleModes(_ document: CustomCurveDocument) throws {
        if let advanced = document.advancedProfile {
            do {
                try advanced.validate()
            } catch {
                throw DomainProposalValidationError.invalidArguments("Invalid advanced curve profile: \(error)")
            }
            for scaleConnected in [false, true] {
                guard let profile = CustomCurveAdapter.profile(document, scaleConnected: scaleConnected) else {
                    throw DomainProposalValidationError.invalidArguments("Advanced curve cannot be adapted safely (scale=\(scaleConnected))")
                }
                guard advanced.permitsHotSwitchParameters(
                    temperatureC: document.temperatureC,
                    parameters: profile.parameters
                ) else {
                    throw DomainProposalValidationError.invalidArguments("Advanced curve violates hot-switch safety policy (scale=\(scaleConnected))")
                }
            }
            for stageIndex in advanced.stages.indices {
                do {
                    let stageParams = try advanced.buildStageParameters(
                        stageIndex: stageIndex,
                        temperatureC: document.temperatureC,
                        remainingSafetyWaterMl: advanced.totalSafetyWaterBudgetMl
                    )
                    guard advanced.permitsHotSwitchParameters(
                        temperatureC: document.temperatureC,
                        parameters: stageParams
                    ) else {
                        throw DomainProposalValidationError.invalidArguments(
                            "Advanced stage \(stageIndex + 1) violates hot-switch safety policy"
                        )
                    }
                } catch let err as DomainProposalValidationError {
                    throw err
                } catch {
                    throw DomainProposalValidationError.invalidArguments(
                        "Advanced stage \(stageIndex + 1) failed hot-switch validation: \(error)"
                    )
                }
            }
            return
        }
        for scaleConnected in [false, true] {
            guard let profile = CustomCurveAdapter.profile(document, scaleConnected: scaleConnected) else {
                throw DomainProposalValidationError.invalidArguments("Curve cannot be adapted safely (scale=\(scaleConnected))")
            }
            let allowed = document.configuration == nil
                ? CustomPressureStartPolicy.permits(profile.parameters)
                : CustomCurveStartPolicy.permits(profile.parameters)
            guard allowed else {
                throw DomainProposalValidationError.invalidArguments("Curve violates start safety policy (scale=\(scaleConnected))")
            }
        }
    }

    private static func parseJSONObject(_ raw: String) throws -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let obj = parsed as? [String: Any] else {
            throw DomainProposalValidationError.invalidArguments("Invalid JSON object")
        }
        return obj
    }
}
