import CryptoKit
import Foundation

/// Schema-3/4 curve adapter preserving all four wire slots, scale-stop compensation,
/// and Stage-0 hot-switch profile resolution for Schema 4 advanced curves.
/// Matches Android `CustomCurveAdapter`.
public enum CustomCurveAdapter {
    public static func profile(
        _ document: CustomCurveDocument,
        scaleConnected: Bool,
        slot: Int = 7,
        targetOverrideHundredthsGram: Int? = nil
    ) -> CurveProfile? {
        if let advanced = document.advancedProfile {
            guard slot == HotSwitchFrameBuilder.slot,
                  (try? document.validate()) != nil else {
                return nil
            }
            return advanced.firstStageProfile(
                id: document.id,
                name: document.name,
                temperatureC: document.temperatureC,
                scaleConnected: scaleConnected,
                targetOverrideHundredthsGram: targetOverrideHundredthsGram
            )
        }
        guard let c = document.configuration else {
            return CustomPressureCurveAdapter.profile(document, scaleConnected: scaleConnected, slot: slot)
        }
        guard (try? document.validate()) != nil,
              slot == 7,
              document.targetHundredthsGram % 10 == 0,
              c.compensationHundredthsGram % 10 == 0,
              document.stages.allSatisfy({ $0.waterTenthsMl % 10 == 0 }),
              !(document.targetHundredthsGram > 0 && c.compensationHundredthsGram >= document.targetHundredthsGram) else {
            return nil
        }
        let totalMl = document.totalWaterLimitMl ?? (document.assignedWaterTenthsMl / 10)
        let maximumMl = (scaleConnected && document.targetHundredthsGram > 0)
            ? max(totalMl, (document.targetHundredthsGram + 24) / 25)
            : totalMl
        let s = document.allStages
        let parameters = StartParameters(
            pressureLogic: c.pressureLogic,
            variableFlowLogic: c.variableFlowLogic,
            segmentCount: document.stages.count,
            slot: slot,
            temperatureC: document.temperatureC,
            maximumWaterMl: maximumMl,
            firstSegmentFlowMode: c.firstSegmentFlowMode,
            preinfusionSeconds: c.preinfusionSeconds,
            target1: s[0].target,
            target2: s[1].target,
            target3: s[2].target,
            target4: s[3].target,
            firstFlowTenths: s[0].waterTenthsMl,
            firstDurationSeconds: c.firstDurationSeconds,
            secondFlowTenths: s[1].waterTenthsMl,
            thirdFlowTenths: s[2].waterTenthsMl,
            fourthFlowTenths: s[3].waterTenthsMl
        )
        guard CustomCurveStartPolicy.permits(parameters) else { return nil }
        return CurveProfile(
            id: document.id,
            name: document.name,
            endMode: (scaleConnected && document.targetHundredthsGram > 0) ? "达到目标重量后停止" : "由咖啡机按水量结束",
            targetHundredthsGram: scaleConnected ? document.targetHundredthsGram : 0,
            parameters: parameters,
            compensationHundredthsGram: scaleConnected ? c.compensationHundredthsGram : 0,
            scaleMode: scaleConnected
        )
    }
}

/// Lossless pressure-only curve mapping supporting slots 1...5 and 7.
/// Matches Android `CustomPressureCurveAdapter`.
public enum CustomPressureCurveAdapter {
    public static func profile(
        _ document: CustomCurveDocument,
        scaleConnected: Bool,
        slot: Int = 7
    ) -> CurveProfile? {
        guard (try? document.validate()) != nil,
              document.configuration == nil,
              document.advancedProfile == nil,
              document.controlMode == .pressure,
              (1...5).contains(slot) || slot == 7,
              document.targetHundredthsGram % 10 == 0,
              document.stages.allSatisfy({ $0.waterTenthsMl % 10 == 0 }) else {
            return nil
        }
        let stages = document.stages
        let totalMl = document.totalWaterLimitMl ?? stages.reduce(0) { $0 + ($1.waterTenthsMl / 10) }
        let maximumMl = (scaleConnected && document.targetHundredthsGram > 0)
            ? max(totalMl, (document.targetHundredthsGram + 24) / 25)
            : totalMl
        let targets = stages.map(\.target) + Array(repeating: 0, count: 4 - stages.count)
        let water = stages.map(\.waterTenthsMl) + Array(repeating: 0, count: 4 - stages.count)
        let parameters = StartParameters(
            pressureLogic: false,
            variableFlowLogic: false,
            segmentCount: stages.count,
            slot: slot,
            temperatureC: document.temperatureC,
            maximumWaterMl: maximumMl,
            firstSegmentFlowMode: false,
            preinfusionSeconds: 0,
            target1: targets[0],
            target2: targets[1],
            target3: targets[2],
            target4: targets[3],
            firstFlowTenths: water[0],
            firstDurationSeconds: 0,
            secondFlowTenths: water[1],
            thirdFlowTenths: water[2],
            fourthFlowTenths: water[3]
        )
        return CurveProfile(
            id: document.id,
            name: document.name,
            endMode: "",
            targetHundredthsGram: scaleConnected ? document.targetHundredthsGram : 0,
            parameters: parameters,
            scaleMode: scaleConnected
        )
    }
}

/// Recipe-parameter SHA-256 fingerprint matching Android `CustomCurveFingerprint`.
/// Ignores curve display name, ID, category, and live scale connection state.
public enum CustomCurveFingerprint {
    public static func of(_ document: CustomCurveDocument) throws -> String {
        try document.validate()
        let controlModeName: String
        switch document.controlMode {
        case .pressure: controlModeName = "PRESSURE"
        case .flow: controlModeName = "FLOW"
        case .flowRaw: controlModeName = "FLOW_RAW"
        }

        var normalized = "custom-curve-parameters-v1|\(document.temperatureC)|\(document.targetHundredthsGram)|\(controlModeName)|\(document.stages.count)|"
        for stage in document.stages {
            normalized.append("\(stage.target),\(stage.waterTenthsMl);")
        }
        // Preserve historical schema-1 fingerprints until an explicit totalWaterLimitMl is saved.
        if let totalWaterLimitMl = document.totalWaterLimitMl {
            normalized.append("|totalWaterLimitMl=\(totalWaterLimitMl)")
        }
        if let c = document.configuration {
            normalized.append("|configuration-v3=\(c.pressureLogic),\(c.variableFlowLogic),\(c.firstSegmentFlowMode),\(c.preinfusionSeconds),\(c.firstDurationSeconds),\(c.compensationHundredthsGram)")
            for stage in c.inactiveStages {
                normalized.append(";\(stage.target),\(stage.waterTenthsMl)")
            }
        }
        if let adv = document.advancedProfile {
            normalized.append("|advanced-v4=\(adv.compensationHundredthsGram)")
            for stage in adv.stages {
                normalized.append(";\(stage.action.fingerprintName),\(stage.targetTenths),\(stage.exitType.fingerprintName),\(stage.exitValue),\(stage.safetyTimeoutSeconds ?? -1),\(stage.safetyWaterMl ?? -1)")
            }
        }
        return SHA256.hash(data: Data(normalized.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

public extension CurveSequenceDocument {
    var isPreset: Bool { Self.isPresetId(id) }
    var isUserEditable: Bool { Self.isUserId(id) }
    var effectiveDoseTenthsGram: Int? { autoPour?.doseTenthsGram ?? doseTenthsGram }

    static func newId() -> String {
        "seq-\(UUID().uuidString.lowercased())"
    }

    /// SHA-256 fingerprint matching Android `CurveSequenceDocument.fingerprint`:
    /// `SHA-256(org.json.JSONArray().put(document.toJson()).toString().toByteArray(UTF_8))`.
    static func fingerprint(_ document: CurveSequenceDocument) throws -> String {
        try document.validate()
        let jsonArray = "[\(sequenceJSONString(document))]"
        return SHA256.hash(data: Data(jsonArray.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func sequenceJSONString(_ doc: CurveSequenceDocument) -> String {
        var fields: [String] = [
            pair("schema", "1"),
            pair("kind", quoteJSON(Self.kind)),
            pair("id", quoteJSON(doc.id)),
            pair("name", quoteJSON(doc.name)),
            pair("targetHundredthsGram", String(doc.targetHundredthsGram)),
            pair("mode", quoteJSON(doc.mode.rawValue)),
        ]
        if let dose = doc.doseTenthsGram {
            fields.append(pair("doseTenthsGram", String(dose)))
        }
        if let note = doc.brewNote {
            fields.append(pair("brewNote", quoteJSON(note)))
        }
        switch doc.mode {
        case .autoPour:
            guard let c = doc.autoPour else { break }
            let autoFields = [
                pair("pours", String(c.pours)),
                pair("waterPerPourMl", String(c.waterPerPourMl)),
                pair("firstPourMl", c.firstPourMl.map(String.init) ?? "null"),
                pair("flowTenthsMlPerSecond", String(c.flowTenthsMlPerSecond)),
                pair("cycleEverySeconds", String(c.cycleEverySeconds)),
                pair("firstCycleSeconds", c.firstCycleSeconds.map(String.init) ?? "null"),
                pair("startTemperatureC", String(c.startTemperatureC)),
                pair("laterTemperatureC", c.laterTemperatureC.map(String.init) ?? "null"),
                pair("changeAtPour", String(c.changeAtPour)),
                pair("doseTenthsGram", String(c.doseTenthsGram)),
            ]
            fields.append(pair("autoPour", "{\(autoFields.joined(separator: ","))}"))
        case .customGroup:
            guard let g = doc.customGroup else { break }
            let stepsJSON = g.steps.map { step -> String in
                let stepFields = [
                    pair("sourceCurveId", step.sourceCurveId.map(quoteJSON) ?? "null"),
                    pair("stepName", quoteJSON(step.stepName)),
                    pair("curve", curveJSONString(step.curve)),
                    pair("repeatCount", String(step.repeatCount)),
                    pair("restAfterSeconds", String(step.restAfterSeconds)),
                ]
                return "{\(stepFields.joined(separator: ","))}"
            }
            let groupFields = [
                pair("groupRepeatCount", String(g.groupRepeatCount)),
                pair("steps", "[\(stepsJSON.joined(separator: ","))]"),
            ]
            fields.append(pair("customGroup", "{\(groupFields.joined(separator: ","))}"))
        }
        return "{\(fields.joined(separator: ","))}"
    }

    private static func curveJSONString(_ curve: CustomCurveDocument) -> String {
        let schema = curve.configuration != nil ? 3 : (curve.totalWaterLimitMl == nil ? 1 : 2)
        let stages = curve.stages.map { "{\(pair("target", String($0.target))),\(pair("waterTenthsMl", String($0.waterTenthsMl)))}" }
        var fields: [String] = [
            pair("schema", String(schema)),
            pair("kind", quoteJSON("openhoyi.local-curve")),
            pair("id", quoteJSON(curve.id)),
            pair("name", quoteJSON(curve.name)),
            pair("temperatureC", String(curve.temperatureC)),
            pair("targetHundredthsGram", String(curve.targetHundredthsGram)),
            pair("controlMode", quoteJSON(curve.controlMode.rawValue)),
            pair("stages", "[\(stages.joined(separator: ","))]"),
        ]
        if let c = curve.configuration {
            let inactive = c.inactiveStages.map { "{\(pair("target", String($0.target))),\(pair("waterTenthsMl", String($0.waterTenthsMl)))}" }
            let configFields = [
                pair("pressureLogic", c.pressureLogic ? "true" : "false"),
                pair("variableFlowLogic", c.variableFlowLogic ? "true" : "false"),
                pair("firstSegmentFlowMode", c.firstSegmentFlowMode ? "true" : "false"),
                pair("preinfusionSeconds", String(c.preinfusionSeconds)),
                pair("firstDurationSeconds", String(c.firstDurationSeconds)),
                pair("compensationHundredthsGram", String(c.compensationHundredthsGram)),
                pair("inactiveStages", "[\(inactive.joined(separator: ","))]"),
            ]
            fields.append(pair("totalWaterLimitMl", curve.totalWaterLimitMl.map(String.init) ?? "null"))
            fields.append(pair("configuration", "{\(configFields.joined(separator: ","))}"))
        } else if let limit = curve.totalWaterLimitMl {
            fields.append(pair("totalWaterLimitMl", String(limit)))
        }
        if let category = curve.category {
            fields.append(pair("category", quoteJSON(category)))
        }
        return "{\(fields.joined(separator: ","))}"
    }

    private static func pair(_ key: String, _ rawJSONValue: String) -> String {
        "\(quoteJSON(key)):\(rawJSONValue)"
    }

    /// Matches Android `org.json.JSONObject.quote`: leaves `/` unescaped except inside `</`.
    private static func quoteJSON(_ string: String) -> String {
        var out = "\""
        var prevScalar: UnicodeScalar?
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x2F:
                if prevScalar == "<" {
                    out.append("\\/")
                } else {
                    out.append("/")
                }
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00...0x1F:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
            prevScalar = scalar
        }
        out.append("\"")
        return out
    }
}
