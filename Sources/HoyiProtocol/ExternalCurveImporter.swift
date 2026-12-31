import Foundation

// MARK: - External Community Curve Formats & Result Types

public enum ExternalCurveSourceFormat: String, Equatable, Hashable, Sendable, CaseIterable {
    case decentTCL = "decent-tcl"
    case decentJSON = "decent-json"
    case gaggiMateJSON = "gaggimate-json"
    case meticulousJSON = "meticulous-json"

    public var displayNameZh: String {
        switch self {
        case .decentTCL: return "Decent Espresso (.tcl)"
        case .decentJSON: return "Decent Espresso (JSON)"
        case .gaggiMateJSON: return "GaggiMate (JSON)"
        case .meticulousJSON: return "Meticulous (JSON)"
        }
    }

    public var displayNameEn: String {
        switch self {
        case .decentTCL: return "Decent Espresso (.tcl)"
        case .decentJSON: return "Decent Espresso (JSON)"
        case .gaggiMateJSON: return "GaggiMate (JSON)"
        case .meticulousJSON: return "Meticulous (JSON)"
        }
    }
}

public enum ExternalCurveImportError: Error, Equatable, Sendable, CustomStringConvertible {
    case emptyPayload
    case payloadTooLarge
    case unrecognizedFormat
    case malformedSyntax(String)
    case noUsableStages
    case conversionFailed(String)

    public var description: String {
        switch self {
        case .emptyPayload:
            return "Empty curve payload"
        case .payloadTooLarge:
            return "Curve payload exceeds maximum supported size (256 KiB)"
        case .unrecognizedFormat:
            return "Unrecognized community curve format (supported: Decent .tcl/JSON, GaggiMate JSON, Meticulous JSON)"
        case .malformedSyntax(let detail):
            return "Malformed curve syntax: \(detail)"
        case .noUsableStages:
            return "Profile contains no usable extraction stages"
        case .conversionFailed(let detail):
            return "Failed to map curve into HOYI 0x02 boundaries: \(detail)"
        }
    }
}

/// Structured lossy conversion result returned by `ExternalCurveImporter`.
/// Callers MUST present `lossyWarnings` to the user and require confirmation before saving `document`.
public struct ExternalCurveImportResult: Equatable, Sendable {
    public let sourceFormat: ExternalCurveSourceFormat
    public let sourceTitle: String
    public let sourceAuthor: String?
    public let originalStageCount: Int
    public let document: CustomCurveDocument
    public let lossyWarnings: [String]

    public init(
        sourceFormat: ExternalCurveSourceFormat,
        sourceTitle: String,
        sourceAuthor: String?,
        originalStageCount: Int,
        document: CustomCurveDocument,
        lossyWarnings: [String]
    ) {
        self.sourceFormat = sourceFormat
        self.sourceTitle = sourceTitle
        self.sourceAuthor = sourceAuthor
        self.originalStageCount = originalStageCount
        self.document = document
        self.lossyWarnings = lossyWarnings
    }
}

// MARK: - Internal Normalized Profile Representation

private enum SourceStageMode: Equatable {
    case pressure
    case flow
    case power
}

private struct SourceStage {
    var name: String
    var mode: SourceStageMode
    var targetValue: Double // bar (pressure), ml/s (flow), or % (power)
    var temperatureC: Double?
    var durationSeconds: Double?
    var volumeMl: Double?
    var exitWeightG: Double?
    var hasConditionalExit: Bool
    var conditionalExitSummary: String?
    var hasLimiter: Bool
    var limiterValue: Double?
    var hasSmoothRamp: Bool
    var hasAdaptiveLock: Bool
}

private struct ParsedExternalProfile {
    var format: ExternalCurveSourceFormat
    var title: String
    var author: String?
    var defaultTemperatureC: Double?
    var targetWeightG: Double?
    var targetVolumeMl: Double?
    var stages: [SourceStage]
    var parserWarnings: [String]
}

// MARK: - Multi-Format Community Curve Approximator

/// Automatically detects and approximates Decent Espresso (`.tcl` / JSON), GaggiMate JSON,
/// and Meticulous JSON profiles into protocol-valid HOYI `0x02` `CustomCurveDocument` drafts
/// with mandatory, explicit `lossyWarnings` for every degraded feature.
public enum ExternalCurveImporter {
    public static let maxInputBytes = 256 * 1024

    public static func detectFormat(_ raw: String) -> ExternalCurveSourceFormat? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxInputBytes else { return nil }

        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] {
            // Never hijack OpenHOYI native local curve / sequence JSON.
            if let kind = obj["kind"] as? String,
               kind == "openhoyi.local-curve" || kind == CurveSequenceDocument.kind {
                return nil
            }
            if isMeticulousJSON(obj) {
                return .meticulousJSON
            }
            if isGaggiMateJSON(obj) {
                return .gaggiMateJSON
            }
            if isDecentJSON(obj) {
                return .decentJSON
            }
            return nil
        }

        if looksLikeDecentTCL(trimmed) {
            return .decentTCL
        }
        return nil
    }

    public static func importCurve(_ raw: String, draftId: String? = nil) throws -> ExternalCurveImportResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ExternalCurveImportError.emptyPayload }
        guard trimmed.utf8.count <= maxInputBytes else { throw ExternalCurveImportError.payloadTooLarge }

        guard let format = detectFormat(trimmed) else {
            throw ExternalCurveImportError.unrecognizedFormat
        }

        let parsed: ParsedExternalProfile
        switch format {
        case .decentTCL:
            parsed = try parseDecentTCL(trimmed)
        case .decentJSON:
            parsed = try parseDecentJSON(trimmed)
        case .gaggiMateJSON:
            parsed = try parseGaggiMateJSON(trimmed)
        case .meticulousJSON:
            parsed = try parseMeticulousJSON(trimmed)
        }

        return try approximateToHoyi(parsed, draftId: draftId)
    }

    // MARK: - Format Detection Predicates

    private static func isMeticulousJSON(_ obj: [String: Any]) -> Bool {
        guard let stages = obj["stages"] as? [[String: Any]], !stages.isEmpty else {
            return false
        }
        if obj["final_weight"] != nil || obj["display"] != nil {
            return true
        }
        return stages.contains { stage in
            stage["dynamics"] is [String: Any]
                || stage["exit_triggers"] is [[String: Any]]
                || stage["key"] is String
        }
    }

    private static func isGaggiMateJSON(_ obj: [String: Any]) -> Bool {
        guard let phases = obj["phases"] as? [[String: Any]], !phases.isEmpty else {
            return false
        }
        if obj["label"] is String || obj["type"] is String {
            return true
        }
        return phases.contains { phase in
            phase["phase"] is String || phase["pump"] != nil || phase["targets"] is [[String: Any]]
        }
    }

    private static func isDecentJSON(_ obj: [String: Any]) -> Bool {
        if let steps = obj["steps"] as? [[String: Any]], !steps.isEmpty {
            return steps.contains { $0["pump"] != nil || $0["transition"] != nil || $0["sensor"] != nil }
                || obj["beverage_type"] != nil
                || obj["target_weight"] != nil
                || obj["title"] != nil
        }
        if let advanced = obj["advanced_shot"] as? [[String: Any]], !advanced.isEmpty {
            return true
        }
        return false
    }

    private static func looksLikeDecentTCL(_ text: String) -> Bool {
        let markers = [
            "advanced_shot",
            "profile_title",
            "espresso_temperature",
            "preinfusion_time",
            "espresso_pressure",
            "settings_profile_type",
            "final_desired_shot_weight",
        ]
        var hits = 0
        for marker in markers where text.contains(marker) {
            hits += 1
        }
        return hits >= 2 || text.contains("advanced_shot")
    }

    // MARK: - Decent Espresso .tcl Parser

    private static func parseDecentTCL(_ raw: String) throws -> ParsedExternalProfile {
        let tokens = try tokenizeTCL(raw)
        var pairs: [String: String] = [:]
        var idx = 0
        while idx + 1 < tokens.count {
            let key = tokens[idx]
            let value = tokens[idx + 1]
            pairs[key] = value
            idx += 2
        }

        let title = nonEmptyTrimmed(pairs["profile_title"]) ?? "Decent Profile"
        let author = nonEmptyTrimmed(pairs["author"])
        let defaultTemp = parseDouble(pairs["espresso_temperature"])
            ?? parseDouble(pairs["temperature_0"])
        let targetWeight = positiveDouble(pairs["final_desired_shot_weight_advanced"])
            ?? positiveDouble(pairs["final_desired_shot_weight"])
            ?? positiveDouble(pairs["target_weight"])
        let targetVolume = positiveDouble(pairs["final_desired_shot_volume_advanced"])
            ?? positiveDouble(pairs["final_desired_shot_volume"])
            ?? positiveDouble(pairs["target_volume"])

        var warnings: [String] = []
        var stages: [SourceStage] = []

        if let advancedRaw = pairs["advanced_shot"], !advancedRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let stepBlocks = try tokenizeTCL(advancedRaw)
            for (stepIndex, block) in stepBlocks.enumerated() {
                let stepTokens = try tokenizeTCL(block)
                var dict: [String: String] = [:]
                var i = 0
                while i + 1 < stepTokens.count {
                    dict[stepTokens[i]] = stepTokens[i + 1]
                    i += 2
                }
                if let stage = buildDecentStage(fromStringMap: dict, index: stepIndex, defaultTemp: defaultTemp) {
                    stages.append(stage)
                }
            }
        } else {
            // Legacy simple Decent pressure/flow profile keys
            let preTime = positiveDouble(pairs["preinfusion_time"]) ?? 0
            let preFlow = positiveDouble(pairs["preinfusion_flow_rate"]) ?? 4.0
            let preStopP = positiveDouble(pairs["preinfusion_stop_pressure"])
            let holdTime = positiveDouble(pairs["espresso_hold_time"]) ?? 0
            let declineTime = positiveDouble(pairs["espresso_decline_time"]) ?? 0
            let profileType = pairs["settings_profile_type"] ?? "settings_2a"
            let isFlowSimple = (profileType == "settings_2b")
            let mainPressure = positiveDouble(pairs["espresso_pressure"]) ?? 9.0
            let endPressure = positiveDouble(pairs["pressure_end"]) ?? mainPressure
            let mainFlow = positiveDouble(pairs["flow_profile_hold"]) ?? 2.0
            let endFlow = positiveDouble(pairs["flow_profile_decline"]) ?? mainFlow

            if preTime > 0 {
                stages.append(SourceStage(
                    name: "Preinfusion",
                    mode: .flow,
                    targetValue: preFlow,
                    temperatureC: defaultTemp,
                    durationSeconds: preTime,
                    volumeMl: nil,
                    exitWeightG: nil,
                    hasConditionalExit: preStopP != nil,
                    conditionalExitSummary: preStopP.map { String(format: "pressure_over %.1f bar", $0) },
                    hasLimiter: false,
                    limiterValue: preStopP,
                    hasSmoothRamp: false,
                    hasAdaptiveLock: false
                ))
            }
            if holdTime > 0 || (preTime == 0 && declineTime == 0) {
                stages.append(SourceStage(
                    name: "Hold",
                    mode: isFlowSimple ? .flow : .pressure,
                    targetValue: isFlowSimple ? mainFlow : mainPressure,
                    temperatureC: defaultTemp,
                    durationSeconds: holdTime > 0 ? holdTime : 25.0,
                    volumeMl: nil,
                    exitWeightG: nil,
                    hasConditionalExit: false,
                    conditionalExitSummary: nil,
                    hasLimiter: false,
                    limiterValue: nil,
                    hasSmoothRamp: false,
                    hasAdaptiveLock: false
                ))
            }
            if declineTime > 0 {
                let avgTarget = isFlowSimple ? (mainFlow + endFlow) / 2.0 : (mainPressure + endPressure) / 2.0
                stages.append(SourceStage(
                    name: "Decline",
                    mode: isFlowSimple ? .flow : .pressure,
                    targetValue: avgTarget,
                    temperatureC: defaultTemp,
                    durationSeconds: declineTime,
                    volumeMl: nil,
                    exitWeightG: nil,
                    hasConditionalExit: false,
                    conditionalExitSummary: nil,
                    hasLimiter: false,
                    limiterValue: nil,
                    hasSmoothRamp: true,
                    hasAdaptiveLock: false
                ))
            }
        }

        if stages.isEmpty {
            throw ExternalCurveImportError.noUsableStages
        }
        if parseDouble(pairs["temperature_1"]) != nil || parseDouble(pairs["temperature_2"]) != nil {
            warnings.append("检测到 Decent 多段独立温度键，HOYI 单次萃取仅支持单一恒定温度，已按段平均取整。")
        }

        return ParsedExternalProfile(
            format: .decentTCL,
            title: title,
            author: author,
            defaultTemperatureC: defaultTemp,
            targetWeightG: targetWeight,
            targetVolumeMl: targetVolume,
            stages: stages,
            parserWarnings: warnings
        )
    }

    private static func buildDecentStage(
        fromStringMap dict: [String: String],
        index: Int,
        defaultTemp: Double?
    ) -> SourceStage? {
        let name = nonEmptyTrimmed(dict["name"]) ?? "Stage \(index + 1)"
        let pumpRaw = (dict["pump"] ?? "pressure").lowercased()
        let mode: SourceStageMode = (pumpRaw == "flow") ? .flow : .pressure
        let pressure = parseDouble(dict["pressure"]) ?? 0
        let flow = parseDouble(dict["flow"]) ?? 0
        let targetVal = (mode == .flow) ? flow : pressure
        let seconds = positiveDouble(dict["seconds"])
        let volume = positiveDouble(dict["volume"])
        let weight = positiveDouble(dict["weight"])
        let temp = parseDouble(dict["temperature"]) ?? defaultTemp
        let transition = (dict["transition"] ?? "fast").lowercased()
        let hasSmooth = transition == "smooth"
        let exitIf = (dict["exit_if"] == "1" || dict["exit_if"]?.lowercased() == "true")
        let exitType = nonEmptyTrimmed(dict["exit_type"])
        let hasConditional = exitIf || (exitType != nil && exitType != "none") || weight != nil
        let maxLimit = positiveDouble(dict["max_flow_or_pressure"])
            ?? positiveDouble(dict["maximum_flow"])
            ?? positiveDouble(dict["maximum_pressure"])

        // Skip completely empty 0s + 0ml no-op steps
        if (seconds ?? 0) <= 0 && (volume ?? 0) <= 0 && (weight ?? 0) <= 0 {
            return nil
        }

        return SourceStage(
            name: name,
            mode: mode,
            targetValue: targetVal,
            temperatureC: temp,
            durationSeconds: seconds,
            volumeMl: volume,
            exitWeightG: weight,
            hasConditionalExit: hasConditional,
            conditionalExitSummary: exitType,
            hasLimiter: maxLimit != nil,
            limiterValue: maxLimit,
            hasSmoothRamp: hasSmooth,
            hasAdaptiveLock: false
        )
    }

    /// Minimal, well-bounded TCL list/brace tokenizer handling nested `{...}`, `"..."`, `#` comments, and escapes.
    private static func tokenizeTCL(_ input: String) throws -> [String] {
        let chars = Array(input)
        let n = chars.count
        var i = 0
        var result: [String] = []

        func skipWhitespaceAndComments() {
            while i < n {
                let c = chars[i]
                if c == " " || c == "\t" || c == "\r" || c == "\n" {
                    i += 1
                } else if c == "#" {
                    // Comment extends to end of line
                    while i < n && chars[i] != "\n" { i += 1 }
                } else {
                    break
                }
            }
        }

        while i < n {
            skipWhitespaceAndComments()
            guard i < n else { break }
            let c = chars[i]
            if c == "{" {
                i += 1
                var depth = 1
                var token = ""
                while i < n && depth > 0 {
                    let ch = chars[i]
                    if ch == "\\" && i + 1 < n {
                        let next = chars[i + 1]
                        if next == "{" || next == "}" || next == "\\" {
                            token.append(next)
                            i += 2
                            continue
                        }
                    }
                    if ch == "{" {
                        depth += 1
                        token.append(ch)
                    } else if ch == "}" {
                        depth -= 1
                        if depth > 0 {
                            token.append(ch)
                        }
                    } else {
                        token.append(ch)
                    }
                    i += 1
                }
                guard depth == 0 else {
                    throw ExternalCurveImportError.malformedSyntax("Unbalanced '{' in Decent .tcl")
                }
                result.append(token)
            } else if c == "\"" {
                i += 1
                var token = ""
                var closed = false
                while i < n {
                    let ch = chars[i]
                    if ch == "\\" && i + 1 < n {
                        token.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    if ch == "\"" {
                        i += 1
                        closed = true
                        break
                    }
                    token.append(ch)
                    i += 1
                }
                guard closed else {
                    throw ExternalCurveImportError.malformedSyntax("Unbalanced '\"' in Decent .tcl")
                }
                result.append(token)
            } else {
                var token = ""
                while i < n {
                    let ch = chars[i]
                    if ch == " " || ch == "\t" || ch == "\r" || ch == "\n" {
                        break
                    }
                    token.append(ch)
                    i += 1
                }
                if !token.isEmpty {
                    result.append(token)
                }
            }
        }
        return result
    }

    // MARK: - Decent Espresso JSON Parser

    private static func parseDecentJSON(_ raw: String) throws -> ParsedExternalProfile {
        let obj = try decodeJSONObject(raw, label: "Decent JSON")
        let title = nonEmptyTrimmed(obj["title"] as? String)
            ?? nonEmptyTrimmed(obj["profile_title"] as? String)
            ?? "Decent Profile"
        let author = nonEmptyTrimmed(obj["author"] as? String)
        let targetWeight = positiveJSONDouble(obj["target_weight"])
            ?? positiveJSONDouble(obj["final_desired_shot_weight"])
        let targetVolume = positiveJSONDouble(obj["target_volume"])
            ?? positiveJSONDouble(obj["final_desired_shot_volume"])
        let defaultTemp = jsonDouble(obj["espresso_temperature"]) ?? jsonDouble(obj["temperature"])

        let rawSteps = (obj["steps"] as? [[String: Any]])
            ?? (obj["advanced_shot"] as? [[String: Any]])
            ?? []
        guard !rawSteps.isEmpty else {
            throw ExternalCurveImportError.noUsableStages
        }

        var stages: [SourceStage] = []
        for (idx, step) in rawSteps.enumerated() {
            let name = nonEmptyTrimmed(step["name"] as? String) ?? "Step \(idx + 1)"
            let pump = ((step["pump"] as? String) ?? "pressure").lowercased()
            let mode: SourceStageMode = (pump == "flow") ? .flow : .pressure
            let pressure = jsonDouble(step["pressure"]) ?? 0
            let flow = jsonDouble(step["flow"]) ?? 0
            let seconds = positiveJSONDouble(step["seconds"])
            let volume = positiveJSONDouble(step["volume"])
            let weight = positiveJSONDouble(step["weight"])
            let temp = jsonDouble(step["temperature"]) ?? defaultTemp
            let transition = ((step["transition"] as? String) ?? "fast").lowercased()

            var hasConditional = (weight != nil)
            var exitSummary: String? = weight.map { String(format: "weight >= %.1f g", $0) }
            if let exitObj = step["exit"] as? [String: Any],
               let type = nonEmptyTrimmed(exitObj["type"] as? String) {
                hasConditional = true
                let cond = (exitObj["condition"] as? String) ?? ""
                exitSummary = "\(type) \(cond)".trimmingCharacters(in: .whitespaces)
            } else if (step["exit_if"] as? Bool) == true || (step["exit_if"] as? String) == "1" {
                hasConditional = true
                exitSummary = nonEmptyTrimmed(step["exit_type"] as? String)
            }

            var hasLimiter = false
            var limiterValue: Double?
            if let limiterObj = step["limiter"] as? [String: Any],
               let val = positiveJSONDouble(limiterObj["value"]) {
                hasLimiter = true
                limiterValue = val
            } else if let maxVal = positiveJSONDouble(step["max_flow_or_pressure"]) {
                hasLimiter = true
                limiterValue = maxVal
            }

            if (seconds ?? 0) <= 0 && (volume ?? 0) <= 0 && (weight ?? 0) <= 0 {
                continue
            }

            stages.append(SourceStage(
                name: name,
                mode: mode,
                targetValue: mode == .flow ? flow : pressure,
                temperatureC: temp,
                durationSeconds: seconds,
                volumeMl: volume,
                exitWeightG: weight,
                hasConditionalExit: hasConditional,
                conditionalExitSummary: exitSummary,
                hasLimiter: hasLimiter,
                limiterValue: limiterValue,
                hasSmoothRamp: transition == "smooth",
                hasAdaptiveLock: false
            ))
        }

        guard !stages.isEmpty else {
            throw ExternalCurveImportError.noUsableStages
        }

        return ParsedExternalProfile(
            format: .decentJSON,
            title: title,
            author: author,
            defaultTemperatureC: defaultTemp,
            targetWeightG: targetWeight,
            targetVolumeMl: targetVolume,
            stages: stages,
            parserWarnings: []
        )
    }

    // MARK: - GaggiMate JSON Parser

    private static func parseGaggiMateJSON(_ raw: String) throws -> ParsedExternalProfile {
        let obj = try decodeJSONObject(raw, label: "GaggiMate JSON")
        let title = nonEmptyTrimmed(obj["label"] as? String)
            ?? nonEmptyTrimmed(obj["name"] as? String)
            ?? "GaggiMate Profile"
        let author = nonEmptyTrimmed(obj["author"] as? String)
        let defaultTemp = jsonDouble(obj["temperature"])
        var targetWeight = positiveJSONDouble(obj["target_weight"]) ?? positiveJSONDouble(obj["weight"])
        var targetVolume = positiveJSONDouble(obj["target_volume"]) ?? positiveJSONDouble(obj["volume"])

        guard let phases = obj["phases"] as? [[String: Any]], !phases.isEmpty else {
            throw ExternalCurveImportError.noUsableStages
        }

        var stages: [SourceStage] = []
        for (idx, phase) in phases.enumerated() {
            let name = nonEmptyTrimmed(phase["name"] as? String)
                ?? nonEmptyTrimmed(phase["phase"] as? String)
                ?? "Phase \(idx + 1)"
            let duration = positiveJSONDouble(phase["duration"])
            let phaseTemp = jsonDouble(phase["temperature"]) ?? defaultTemp

            // Parse pump sub-object or flat pressure/flow fields
            var mode: SourceStageMode = .pressure
            var targetVal: Double = 9.0
            var hasLimiter = false
            var limiterValue: Double?

            if let pumpObj = phase["pump"] as? [String: Any] {
                let targetKind = ((pumpObj["target"] as? String) ?? "pressure").lowercased()
                let pVal = jsonDouble(pumpObj["pressure"])
                let fVal = jsonDouble(pumpObj["flow"])
                if targetKind == "flow" {
                    mode = .flow
                    targetVal = fVal ?? 2.0
                    if let pLimit = pVal, pLimit > 0 {
                        hasLimiter = true
                        limiterValue = pLimit
                    }
                } else {
                    mode = .pressure
                    targetVal = pVal ?? 9.0
                    if let fLimit = fVal, fLimit > 0 {
                        hasLimiter = true
                        limiterValue = fLimit
                    }
                }
            } else {
                let pumpStr = (phase["pump"] as? String)?.lowercased()
                let pVal = jsonDouble(phase["pressure"])
                let fVal = jsonDouble(phase["flow"])
                if pumpStr == "flow" || (pumpStr == nil && pVal == nil && fVal != nil) {
                    mode = .flow
                    targetVal = fVal ?? 2.0
                    if let pLimit = pVal, pLimit > 0 {
                        hasLimiter = true
                        limiterValue = pLimit
                    }
                } else {
                    mode = .pressure
                    targetVal = pVal ?? 9.0
                    if let fLimit = fVal, fLimit > 0 {
                        hasLimiter = true
                        limiterValue = fLimit
                    }
                }
            }

            // Transition (ramp / adaptive lock)
            var hasSmooth = false
            var hasAdaptive = false
            if let trans = phase["transition"] as? [String: Any] {
                let tType = ((trans["type"] as? String) ?? "").lowercased()
                if tType != "" && tType != "instant" && tType != "fast" {
                    hasSmooth = true
                }
                if (positiveJSONDouble(trans["duration"]) ?? 0) > 0 {
                    hasSmooth = true
                }
                if (trans["adaptive"] as? Bool) == true {
                    hasAdaptive = true
                }
            }

            // Targets / exit conditions (GaggiMate supports `targets: [...]` or `target: {...}`)
            var targetList: [[String: Any]] = []
            if let arr = phase["targets"] as? [[String: Any]] {
                targetList = arr
            } else if let single = phase["target"] as? [String: Any] {
                targetList = [single]
            }

            var stageVolume: Double?
            var stageExitWeight: Double?
            var hasConditional = false
            var condSummary: String?
            for t in targetList {
                let tType = ((t["type"] as? String) ?? "").lowercased()
                let val = positiveJSONDouble(t["value"])
                switch tType {
                case "volumetric", "volume":
                    stageVolume = val
                    if let val { targetVolume = max(targetVolume ?? 0, val) }
                case "weight", "gravimetric":
                    stageExitWeight = val
                    hasConditional = true
                    condSummary = val.map { String(format: "weight %.1f g", $0) }
                    if let val { targetWeight = max(targetWeight ?? 0, val) }
                case "pressure", "flow", "pumped":
                    hasConditional = true
                    condSummary = tType
                default:
                    if !tType.isEmpty {
                        hasConditional = true
                        condSummary = tType
                    }
                }
            }

            if (duration ?? 0) <= 0 && (stageVolume ?? 0) <= 0 && (stageExitWeight ?? 0) <= 0 {
                continue
            }

            stages.append(SourceStage(
                name: name,
                mode: mode,
                targetValue: targetVal,
                temperatureC: phaseTemp,
                durationSeconds: duration,
                volumeMl: stageVolume,
                exitWeightG: stageExitWeight,
                hasConditionalExit: hasConditional,
                conditionalExitSummary: condSummary,
                hasLimiter: hasLimiter,
                limiterValue: limiterValue,
                hasSmoothRamp: hasSmooth,
                hasAdaptiveLock: hasAdaptive
            ))
        }

        guard !stages.isEmpty else {
            throw ExternalCurveImportError.noUsableStages
        }

        return ParsedExternalProfile(
            format: .gaggiMateJSON,
            title: title,
            author: author,
            defaultTemperatureC: defaultTemp,
            targetWeightG: targetWeight,
            targetVolumeMl: targetVolume,
            stages: stages,
            parserWarnings: []
        )
    }

    // MARK: - Meticulous JSON Parser

    private static func parseMeticulousJSON(_ raw: String) throws -> ParsedExternalProfile {
        let obj = try decodeJSONObject(raw, label: "Meticulous JSON")
        let title = nonEmptyTrimmed(obj["name"] as? String) ?? "Meticulous Profile"
        let author = nonEmptyTrimmed(obj["author"] as? String)
        let defaultTemp = jsonDouble(obj["temperature"])
        let targetWeight = positiveJSONDouble(obj["final_weight"])

        guard let rawStages = obj["stages"] as? [[String: Any]], !rawStages.isEmpty else {
            throw ExternalCurveImportError.noUsableStages
        }

        var stages: [SourceStage] = []
        for (idx, st) in rawStages.enumerated() {
            let name = nonEmptyTrimmed(st["name"] as? String) ?? "Stage \(idx + 1)"
            let typeRaw = ((st["type"] as? String) ?? "pressure").lowercased()
            let mode: SourceStageMode
            switch typeRaw {
            case "flow": mode = .flow
            case "power": mode = .power
            default: mode = .pressure
            }

            // Extract target value & smooth ramp detection from `dynamics.points`
            var targetVal: Double = (mode == .flow) ? 2.0 : (mode == .power ? 50.0 : 9.0)
            var hasSmooth = false
            var dynamicsMaxX: Double?
            var dynamicsOverTime = false

            if let dyn = st["dynamics"] as? [String: Any] {
                let over = ((dyn["over"] as? String) ?? "time").lowercased()
                dynamicsOverTime = (over == "time")
                if let rawPoints = dyn["points"] as? [[Any]], !rawPoints.isEmpty {
                    var ys: [Double] = []
                    var xs: [Double] = []
                    for pt in rawPoints {
                        if pt.count >= 2, let x = jsonDouble(pt[0]), let y = jsonDouble(pt[1]) {
                            xs.append(x)
                            ys.append(y)
                        }
                    }
                    if !ys.isEmpty {
                        targetVal = ys.reduce(0, +) / Double(ys.count)
                        if let minY = ys.min(), let maxY = ys.max(), abs(maxY - minY) > 0.25 {
                            hasSmooth = true
                        }
                    }
                    if let lastX = xs.max(), lastX > 0 {
                        dynamicsMaxX = lastX
                    }
                }
            }

            // Exit triggers
            var durationSec: Double?
            var exitWeight: Double?
            var hasConditional = false
            var condSummary: String?
            if let triggers = st["exit_triggers"] as? [[String: Any]] {
                for tr in triggers {
                    let tType = ((tr["type"] as? String) ?? "").lowercased()
                    let val = positiveJSONDouble(tr["value"])
                    switch tType {
                    case "time":
                        if let val {
                            durationSec = durationSec.map { min($0, val) } ?? val
                        }
                    case "weight":
                        exitWeight = val
                        hasConditional = true
                        condSummary = val.map { String(format: "weight >= %.1f g", $0) }
                    case "pressure", "flow", "piston_position", "power":
                        hasConditional = true
                        condSummary = tType
                    default:
                        if !tType.isEmpty {
                            hasConditional = true
                            condSummary = tType
                        }
                    }
                }
            }
            if durationSec == nil && dynamicsOverTime {
                durationSec = dynamicsMaxX
            }

            // Limits
            var hasLimiter = false
            var limiterVal: Double?
            if let limits = st["limits"] as? [[String: Any]], !limits.isEmpty {
                hasLimiter = true
                for lim in limits {
                    if let val = positiveJSONDouble(lim["value"]) {
                        limiterVal = val
                        break
                    }
                }
            }

            let stageTemp = jsonDouble(st["temperature"]) ?? defaultTemp
            stages.append(SourceStage(
                name: name,
                mode: mode,
                targetValue: targetVal,
                temperatureC: stageTemp,
                durationSeconds: durationSec ?? 10.0,
                volumeMl: nil,
                exitWeightG: exitWeight,
                hasConditionalExit: hasConditional,
                conditionalExitSummary: condSummary,
                hasLimiter: hasLimiter,
                limiterValue: limiterVal,
                hasSmoothRamp: hasSmooth,
                hasAdaptiveLock: false
            ))
        }

        guard !stages.isEmpty else {
            throw ExternalCurveImportError.noUsableStages
        }

        return ParsedExternalProfile(
            format: .meticulousJSON,
            title: title,
            author: author,
            defaultTemperatureC: defaultTemp,
            targetWeightG: targetWeight,
            targetVolumeMl: nil,
            stages: stages,
            parserWarnings: []
        )
    }

    // MARK: - HOYI 0x02 Approximation Pipeline

    private static func approximateToHoyi(
        _ profile: ParsedExternalProfile,
        draftId: String?
    ) throws -> ExternalCurveImportResult {
        var warnings = profile.parserWarnings
        let originalStageCount = profile.stages.count
        guard originalStageCount > 0 else {
            throw ExternalCurveImportError.noUsableStages
        }

        // 1. Single constant temperature resolution (75..105°C)
        let stageTemps = profile.stages.compactMap(\.temperatureC)
        let rawTempC: Double
        if !stageTemps.isEmpty {
            let minT = stageTemps.min()!
            let maxT = stageTemps.max()!
            rawTempC = stageTemps.reduce(0, +) / Double(stageTemps.count)
            if (maxT - minT) >= 0.5 {
                let roundedMean = Int(rawTempC.rounded())
                warnings.append(
                    String(
                        format: "原配方含多段变温（%.1f–%.1f°C），HOYI 0x02 单次萃取仅支持单一恒温，已取均值 %d°C。",
                        minT,
                        maxT,
                        roundedMean
                    )
                )
            }
        } else {
            rawTempC = profile.defaultTemperatureC ?? 93.0
        }
        let roundedTemp = Int(rawTempC.rounded())
        let clampedTemp = min(max(roundedTemp, CustomCurveDocument.temperatureRange.lowerBound), CustomCurveDocument.temperatureRange.upperBound)
        if clampedTemp != roundedTemp {
            warnings.append("温度 \(roundedTemp)°C 超出 HOYI 安全范围（75–105°C），已钳位至 \(clampedTemp)°C。")
        }

        // 2. Convert any `power` stages to pressure/flow with explicit warning
        var workingStages: [WorkingStage] = []
        var convertedPowerCount = 0
        var conditionalExitCount = 0
        var limiterCount = 0
        var smoothRampCount = 0
        var adaptiveLockCount = 0
        var timeDrivenCount = 0

        for stage in profile.stages {
            let resolvedMode: WorkingStageMode
            let resolvedTarget: Double
            switch stage.mode {
            case .pressure:
                resolvedMode = .pressure
                resolvedTarget = stage.targetValue
            case .flow:
                resolvedMode = .flow
                resolvedTarget = stage.targetValue
            case .power:
                convertedPowerCount += 1
                resolvedMode = .pressure
                // Approximate 0..100% pump power linearly to 1.0..9.0 bar
                resolvedTarget = min(max(stage.targetValue / 100.0 * 9.0, 1.0), 9.0)
            }

            if stage.hasConditionalExit { conditionalExitCount += 1 }
            if stage.hasLimiter { limiterCount += 1 }
            if stage.hasSmoothRamp { smoothRampCount += 1 }
            if stage.hasAdaptiveLock { adaptiveLockCount += 1 }

            let estWaterMl = estimateStageWaterMl(
                stage: stage,
                resolvedMode: resolvedMode,
                resolvedTarget: resolvedTarget,
                targetWeightG: profile.targetWeightG,
                usedTimeEstimate: &timeDrivenCount
            )
            workingStages.append(WorkingStage(
                name: stage.name,
                mode: resolvedMode,
                target: resolvedTarget,
                waterMl: estWaterMl,
                limiterValue: stage.limiterValue
            ))
        }

        if convertedPowerCount > 0 {
            warnings.append("原配方包含 \(convertedPowerCount) 段水泵功率（power）模式，HOYI 协议无功率直控，已近似映射为压力段。")
        }
        if timeDrivenCount > 0 {
            warnings.append("原配方包含 \(timeDrivenCount) 段按时长推进阶段，HOYI 0x02 协议按水量推进各段，已估算并折算为对应水量（mL）。")
        }
        if conditionalExitCount > 0 {
            warnings.append("原配方包含 \(conditionalExitCount) 处条件跳步（压/流/重量触发退出），HOYI 0x02 不支持条件跳步，已退化为估算水量推进。")
        }
        if limiterCount > 0 {
            warnings.append("原配方包含 \(limiterCount) 处压/流互锁限幅（limiter / max_flow_or_pressure），HOYI 0x02 无法同时执行双目标限幅，已忽略限幅约束。")
        }
        if smoothRampCount > 0 {
            warnings.append("原配方包含 \(smoothRampCount) 段平滑斜坡或多点动态轨迹，HOYI 每段为固定目标值，已按段均值近似。")
        }
        if adaptiveLockCount > 0 {
            warnings.append("原配方包含 \(adaptiveLockCount) 处自适应锁值（adaptive），HOYI 协议不支持动态锁定，已退化为固定设定值。")
        }

        // 3. Compress stages if > 4 down to 4 stages
        if workingStages.count > 4 {
            workingStages = compressStages(workingStages, maxCount: 4)
            warnings.append("原配方包含 \(originalStageCount) 段，超出 HOYI 0x02 协议 4 段上限，已按相邻目标相似度压缩拟合为 4 段。")
        }

        // 4. Determine legal HOYI 0x02 control-mode layout:
        //    Layout A: All Pressure (variableFlowLogic = false)
        //    Layout B: All Flow (variableFlowLogic = true, firstSegmentFlowMode = true)
        //    Layout C: Hybrid Stage 1 Pressure + Stages 2..N Flow (variableFlowLogic = true, firstSegmentFlowMode = false)
        let layout = resolveLegalModeLayout(&workingStages, warnings: &warnings)

        // 5. Ensure stage count obeys CustomCurveStartPolicy (2..4 stages for configuration != nil).
        //    For single-stage flow, split evenly into 2 identical stages to preserve water & flow.
        //    For single-stage pressure, keep 1 stage with configuration == nil (valid under CustomPressureStartPolicy)
        //    OR split into 2 stages? Keeping configuration == nil for 1-stage pure pressure is lossless!
        let useConfiguration: Bool
        if workingStages.count == 1 {
            if layout.variableFlowLogic {
                let only = workingStages[0]
                let w1 = max(1, only.waterMl / 2)
                let w2 = max(1, only.waterMl - w1)
                workingStages = [
                    WorkingStage(name: "\(only.name) A", mode: only.mode, target: only.target, waterMl: w1, limiterValue: only.limiterValue),
                    WorkingStage(name: "\(only.name) B", mode: only.mode, target: only.target, waterMl: w2, limiterValue: only.limiterValue),
                ]
                useConfiguration = true
                warnings.append("原单段流控配方已拆分为 2 段等水量流控以满足 HOYI 槽位 7 至少 2 段的协议要求。")
            } else {
                useConfiguration = false
            }
        } else {
            useConfiguration = true
        }

        // 6. Clamp targets and water to exact HOYI wire ranges
        var clampedTargets = 0
        var clampedWaters = 0
        var finalStages: [CustomCurveDocument.Stage] = []
        for (index, stage) in workingStages.enumerated() {
            let isFlow = layout.variableFlowLogic && (index > 0 || layout.firstSegmentFlowMode)
            let range: ClosedRange<Int>
            if isFlow {
                range = 10...100 // 1.0 - 10.0 ml/s
            } else if layout.variableFlowLogic {
                range = 5...100 // Stage 1 pressure in hybrid flow curve: 0.5 - 10.0 bar
            } else if useConfiguration {
                range = (index == 0) ? (5...120) : (10...120)
            } else {
                range = 0...120
            }
            let rawTenths = Int((stage.target * 10.0).rounded())
            let clampedTarget = min(max(rawTenths, range.lowerBound), range.upperBound)
            if clampedTarget != rawTenths {
                clampedTargets += 1
            }

            let clampedMl = min(max(stage.waterMl, 1), 999)
            if clampedMl != stage.waterMl {
                clampedWaters += 1
            }
            finalStages.append(CustomCurveDocument.Stage(target: clampedTarget, waterTenthsMl: clampedMl * 10))
        }

        if clampedTargets > 0 {
            warnings.append("有 \(clampedTargets) 个阶段设定目标超出 HOYI 协议上下限，已自动钳位至合法范围。")
        }
        if clampedWaters > 0 {
            warnings.append("有 \(clampedWaters) 个阶段估算水量超出单段 1–999 mL 范围，已自动钳位。")
        }

        // 7. Target weight (must be multiple of 10 in 0...20000 for CustomCurveAdapter)
        let targetHundredthsGram: Int
        if let weightG = profile.targetWeightG, weightG > 0 {
            let tenthsG = Int((weightG * 10.0).rounded())
            let clampedTenths = min(max(tenthsG, 0), 2_000)
            targetHundredthsGram = clampedTenths * 10
        } else {
            targetHundredthsGram = 0
        }

        // 8. Total water limit
        let assignedMl = finalStages.reduce(0) { $0 + ($1.waterTenthsMl / 10) }
        let desiredLimitMl = max(assignedMl, Int((profile.targetVolumeMl ?? 0).rounded()))
        let maxSupportedLimit = max(assignedMl, 800)
        let totalWaterLimitMl = min(max(desiredLimitMl, 1), maxSupportedLimit)

        // 9. Clean title (<= 100 UTF-16 code units)
        let safeTitle = sanitizeCurveName(profile.title)
        let resolvedId = draftId ?? "draft-\(UUID().uuidString.lowercased())"

        let config: CustomCurveDocument.Configuration?
        if useConfiguration {
            let inactiveCount = max(0, 4 - finalStages.count)
            config = CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: layout.variableFlowLogic,
                firstSegmentFlowMode: layout.firstSegmentFlowMode,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: Array(repeating: CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0), count: inactiveCount)
            )
        } else {
            config = nil
        }

        let document = CustomCurveDocument(
            id: resolvedId,
            name: safeTitle,
            temperatureC: clampedTemp,
            targetHundredthsGram: targetHundredthsGram,
            controlMode: layout.variableFlowLogic ? .flow : .pressure,
            stages: finalStages,
            totalWaterLimitMl: totalWaterLimitMl,
            configuration: config,
            category: nil
        )

        // Mandatory invariant check: document must validate & build executable profiles with AND without scale!
        do {
            try document.validate()
        } catch {
            throw ExternalCurveImportError.conversionFailed("Validation failed: \(error)")
        }
        guard let noScaleProfile = CustomCurveAdapter.profile(document, scaleConnected: false),
              let scaleProfile = CustomCurveAdapter.profile(document, scaleConnected: true),
              let noScaleCmd = try? CoffeeCommands.start(noScaleProfile.parameters),
              let scaleCmd = try? CoffeeCommands.start(scaleProfile.parameters),
              OutboundWritePolicy.authorizeCoffeeWrite(noScaleCmd.frame).isAllowed,
              OutboundWritePolicy.authorizeCoffeeWrite(scaleCmd.frame).isAllowed else {
            throw ExternalCurveImportError.conversionFailed("Mapped curve failed HOYI 0x02 wire policy verification")
        }

        return ExternalCurveImportResult(
            sourceFormat: profile.format,
            sourceTitle: profile.title,
            sourceAuthor: profile.author,
            originalStageCount: originalStageCount,
            document: document,
            lossyWarnings: warnings
        )
    }

    // MARK: - Stage Estimation, Compression & Legal Mode Mapping

    private enum WorkingStageMode {
        case pressure
        case flow
    }

    private struct WorkingStage {
        var name: String
        var mode: WorkingStageMode
        var target: Double
        var waterMl: Int
        var limiterValue: Double?
    }

    private struct ModeLayout {
        let variableFlowLogic: Bool
        let firstSegmentFlowMode: Bool
    }

    private static func estimateStageWaterMl(
        stage: SourceStage,
        resolvedMode: WorkingStageMode,
        resolvedTarget: Double,
        targetWeightG: Double?,
        usedTimeEstimate: inout Int
    ) -> Int {
        // Explicit reasonable volume (not Decent's default 100/500ml safety guard when seconds is also short)
        if let vol = stage.volumeMl, vol > 0 {
            let isLikelyGuardCap = vol >= 99.0 && (stage.durationSeconds ?? 0) > 0
            if !isLikelyGuardCap {
                return max(1, min(Int(vol.rounded()), 999))
            }
        }

        if let seconds = stage.durationSeconds, seconds > 0 {
            usedTimeEstimate += 1
            let estFlowMlPerSec: Double
            if resolvedMode == .flow {
                estFlowMlPerSec = min(max(resolvedTarget, 0.8), 6.0)
            } else {
                // Pressure-stage heuristic puck flow rate
                estFlowMlPerSec = resolvedTarget < 4.0 ? 2.5 : 2.0
            }
            var ml = seconds * estFlowMlPerSec
            // Conditional exits (e.g. pressure_over during preinfusion) normally fire well before timeout
            if stage.hasConditionalExit && seconds >= 15.0 {
                ml = min(ml * 0.55, 45.0)
            }
            if let volCap = stage.volumeMl, volCap > 0 {
                ml = min(ml, volCap)
            }
            if let exitWeight = stage.exitWeightG, exitWeight > 0 {
                ml = min(ml, max(exitWeight * 1.4, 8.0))
            }
            return max(1, min(Int(ml.rounded()), 999))
        }

        if let exitWeight = stage.exitWeightG, exitWeight > 0 {
            return max(1, min(Int((exitWeight * 1.25).rounded()), 999))
        }

        let fallback = max(15, Int(((targetWeightG ?? 36.0) * 0.5).rounded()))
        return min(fallback, 999)
    }

    private static func compressStages(_ input: [WorkingStage], maxCount: Int) -> [WorkingStage] {
        var list = input
        while list.count > maxCount {
            var bestIndex = 0
            var bestCost = Double.greatestFiniteMagnitude
            for i in 0..<(list.count - 1) {
                let a = list[i]
                let b = list[i + 1]
                let modePenalty = (a.mode == b.mode) ? 0.0 : 50.0
                let targetDelta = abs(a.target - b.target)
                let waterPenalty = Double(a.waterMl + b.waterMl) * 0.02
                let cost = modePenalty + targetDelta * 2.0 + waterPenalty
                if cost < bestCost {
                    bestCost = cost
                    bestIndex = i
                }
            }
            let a = list[bestIndex]
            let b = list[bestIndex + 1]
            let totalWater = max(1, a.waterMl + b.waterMl)
            let chosenMode: WorkingStageMode = (a.waterMl >= b.waterMl) ? a.mode : b.mode
            let weightedTarget: Double
            if a.mode == b.mode {
                weightedTarget = (a.target * Double(a.waterMl) + b.target * Double(b.waterMl)) / Double(totalWater)
            } else {
                weightedTarget = (a.waterMl >= b.waterMl) ? a.target : b.target
            }
            let merged = WorkingStage(
                name: "\(a.name) + \(b.name)",
                mode: chosenMode,
                target: weightedTarget,
                waterMl: min(totalWater, 999),
                limiterValue: a.limiterValue ?? b.limiterValue
            )
            list.replaceSubrange(bestIndex...(bestIndex + 1), with: [merged])
        }
        return list
    }

    private static func resolveLegalModeLayout(
        _ stages: inout [WorkingStage],
        warnings: inout [String]
    ) -> ModeLayout {
        guard !stages.isEmpty else {
            return ModeLayout(variableFlowLogic: false, firstSegmentFlowMode: false)
        }
        let allPressure = stages.allSatisfy { $0.mode == .pressure }
        if allPressure {
            return ModeLayout(variableFlowLogic: false, firstSegmentFlowMode: false)
        }
        let allFlow = stages.allSatisfy { $0.mode == .flow }
        if allFlow {
            return ModeLayout(variableFlowLogic: true, firstSegmentFlowMode: true)
        }
        // Check native HOYI hybrid: Stage 1 pressure + Stages 2..N all flow
        if stages[0].mode == .pressure && stages.dropFirst().allSatisfy({ $0.mode == .flow }) {
            return ModeLayout(variableFlowLogic: true, firstSegmentFlowMode: false)
        }

        // Mixed illegal layout (e.g. Stage 1 Flow -> Stage 2..N Pressure, or mixed tail):
        // Decide whether tail stages are predominantly flow or pressure.
        let tail = stages.dropFirst()
        let tailFlowCount = tail.filter { $0.mode == .flow }.count
        let tailPressureCount = tail.count - tailFlowCount

        if tailFlowCount > tailPressureCount {
            // Convert any remaining tail pressure stages into flow; keep Stage 0's native mode!
            var converted = 0
            for idx in 1..<stages.count where stages[idx].mode == .pressure {
                let approxFlow = stages[idx].limiterValue
                    .map { min(max($0, 1.0), 10.0) }
                    ?? min(max(stages[idx].target * 0.25, 1.0), 4.0)
                stages[idx].mode = .flow
                stages[idx].target = approxFlow
                converted += 1
            }
            if converted > 0 {
                warnings.append("HOYI 0x02 变流模式要求第 2–4 段均为流速控制，已将后续 \(converted) 个压力段近似转换为流速段。")
            }
            return ModeLayout(
                variableFlowLogic: true,
                firstSegmentFlowMode: stages[0].mode == .flow
            )
        } else {
            // Tail is predominantly pressure: convert any flow stages into pressure (All Pressure layout)
            var converted = 0
            for idx in 0..<stages.count where stages[idx].mode == .flow {
                let approxBar: Double
                if let limit = stages[idx].limiterValue, limit >= 0.5, limit <= 12.0 {
                    approxBar = limit
                } else if idx == 0 {
                    // Preinfusion flow stage -> low pressure saturation approximation
                    approxBar = min(max(stages[idx].target * 0.8, 1.5), 4.0)
                } else {
                    approxBar = min(max(stages[idx].target * 2.5, 2.0), 9.0)
                }
                stages[idx].mode = .pressure
                stages[idx].target = approxBar
                converted += 1
            }
            if converted > 0 {
                warnings.append("HOYI 0x02 不支持「首段流速 + 后续压力」或后段混合压/流模式，已将 \(converted) 个流速段近似转换为压力段。")
            }
            return ModeLayout(variableFlowLogic: false, firstSegmentFlowMode: false)
        }
    }

    // MARK: - Helpers

    private static func decodeJSONObject(_ raw: String, label: String) throws -> [String: Any] {
        guard let data = raw.data(using: .utf8) else {
            throw ExternalCurveImportError.malformedSyntax("\(label) is not valid UTF-8")
        }
        do {
            let parsed = try JSONSerialization.jsonObject(with: data, options: [])
            guard let obj = parsed as? [String: Any] else {
                throw ExternalCurveImportError.malformedSyntax("\(label) root must be a JSON object")
            }
            return obj
        } catch let err as ExternalCurveImportError {
            throw err
        } catch {
            throw ExternalCurveImportError.malformedSyntax("\(label): \(error.localizedDescription)")
        }
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseDouble(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }

    private static func positiveDouble(_ raw: String?) -> Double? {
        guard let value = parseDouble(raw), value > 0 else { return nil }
        return value
    }

    private static func jsonDouble(_ raw: Any?) -> Double? {
        switch raw {
        case let num as NSNumber:
            // Avoid interpreting JSON booleans as 0/1 numbers
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let val = num.doubleValue
            return val.isFinite ? val : nil
        case let str as String:
            return parseDouble(str)
        default:
            return nil
        }
    }

    private static func positiveJSONDouble(_ raw: Any?) -> Double? {
        guard let val = jsonDouble(raw), val > 0 else { return nil }
        return val
    }

    private static func sanitizeCurveName(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Imported Curve" }
        if cleaned.utf16.count <= 100 {
            return cleaned
        }
        var out = ""
        for ch in cleaned {
            if out.utf16.count + ch.utf16.count > 100 { break }
            out.append(ch)
        }
        return out.isEmpty ? "Imported Curve" : out
    }
}
