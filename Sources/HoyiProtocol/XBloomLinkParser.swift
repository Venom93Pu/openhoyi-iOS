import CryptoKit
import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

// MARK: - xBloom Region, Target & Error Types

public enum XBloomRegion: String, Equatable, Sendable {
    case global
    case china

    public var recipeDetailEndpoint: String {
        switch self {
        case .global:
            return "https://client-api.xbloom.com/RecipeDetail.html"
        case .china:
            return "https://clientcn-api.xbloomcoffee.cn/RecipeDetail.html"
        }
    }

    public var shareReferer: String {
        switch self {
        case .global:
            return "https://share-h5.xbloom.com/"
        case .china:
            return "https://share-h5.xbloomcoffee.cn/"
        }
    }
}

public enum XBloomLinkTarget: Equatable, Sendable {
    case shareId(id: String, region: XBloomRegion)
    case collectiveRecipeId(Int64)
}

public enum XBloomImportError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidLink
    case networkFailure(String?)
    case upstreamRefused(String?)
    case teaRecipeUnsupported
    case pourCountOutOfRange
    case temperatureTooLow
    case temperatureTooHigh
    case temperatureSpanTooWide
    case invalidStageParameter
    case redirectBlocked
    case responseTooLarge
    case httpStatus(Int)
    case invalidPayload(String)

    public var description: String {
        switch self {
        case .invalidLink:
            return "Invalid xBloom share link"
        case .networkFailure(let detail):
            return detail ?? "Network error"
        case .upstreamRefused(let message):
            return message ?? "Upstream refused"
        case .teaRecipeUnsupported:
            return "xBloom tea recipes are not supported"
        case .pourCountOutOfRange:
            return "xBloom pour count out of range (1..10)"
        case .temperatureTooLow:
            return "xBloom temperature below 80C"
        case .temperatureTooHigh:
            return "xBloom temperature above 105C"
        case .temperatureSpanTooWide:
            return "xBloom temperature span exceeds 5C"
        case .invalidStageParameter:
            return "Invalid xBloom pour stage parameter"
        case .redirectBlocked:
            return "HTTP redirect blocked for zero-SSRF safety"
        case .responseTooLarge:
            return "xBloom response exceeded 1 MiB limit"
        case .httpStatus(let code):
            return "Unexpected HTTP status \(code)"
        case .invalidPayload(let detail):
            return detail
        }
    }
}

public struct XBloomMappedImport: Equatable, Sendable {
    public let share: DecodedCurveShare
    public let recipeName: String
    public let doseTenthsGram: Int?
    public let grinderSize: Int?
    public let grinderRpm: Int?
    public let cupTypeName: String?
    public let bypassVolumeMl: Int?
    public let bypassTempC: Int?
    public let clampedPauseCount: Int
    public let hasPatternOrAgitation: Bool
    public let persistedNote: String

    public init(
        share: DecodedCurveShare,
        recipeName: String,
        doseTenthsGram: Int?,
        grinderSize: Int?,
        grinderRpm: Int?,
        cupTypeName: String?,
        bypassVolumeMl: Int?,
        bypassTempC: Int?,
        clampedPauseCount: Int,
        hasPatternOrAgitation: Bool,
        persistedNote: String
    ) {
        self.share = share
        self.recipeName = recipeName
        self.doseTenthsGram = doseTenthsGram
        self.grinderSize = grinderSize
        self.grinderRpm = grinderRpm
        self.cupTypeName = cupTypeName
        self.bypassVolumeMl = bypassVolumeMl
        self.bypassTempC = bypassTempC
        self.clampedPauseCount = clampedPauseCount
        self.hasPatternOrAgitation = hasPatternOrAgitation
        self.persistedNote = persistedNote
    }
}

// MARK: - Unified Local Import Router

public enum CurveImportRoute: Equatable, Sendable {
    case share(DecodedCurveShare)
    case xBloom(XBloomLinkTarget)
}

public enum CurveImportRouter {
    public static let maxInputBytes = CurveSequenceDocument.maxJsonBytes

    /// Local zero-network import router.
    /// Priority: CurveShareCodec link/payload/JSON (incl. Markdown fences, prose-wrapped JSON & bare codes) -> XBloomLinkParser -> error.
    /// Always preserves `CurveShareError.unsupportedVersion` after CRC-16 verification.
    public static func decodeLocal(_ raw: String) throws -> CurveImportRoute {
        guard raw.utf8.count <= maxInputBytes else {
            throw CurveShareError.invalidPayload("Curve import input exceeds 128 KiB")
        }
        let trimmed = CurveShareCodec.stripInvisibleFormatChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CurveShareError.invalidPayload("Empty curve input")
        }

        var linkError: CurveShareError?
        if let linkPayload = CurveShareCodec.extractPayloadFromLink(trimmed) {
            do {
                return .share(try CurveShareCodec.decodeSharePayload(linkPayload))
            } catch let error as CurveShareError {
                if case .unsupportedVersion = error {
                    throw error
                }
                linkError = error
            }
        }

        do {
            return .share(try CurveShareCodec.decodeAnyImportInput(trimmed))
        } catch let error as CurveShareError {
            if case .unsupportedVersion = error {
                throw error
            }
        }

        if let xBloomTarget = XBloomLinkParser.parse(trimmed) {
            return .xBloom(xBloomTarget)
        }
        if let linkError {
            throw linkError
        }
        throw CurveShareError.invalidPayload("Unsupported curve import input")
    }
}

// MARK: - Zero-SSRF xBloom Link Parser & Recipe JSON Mapper

public enum XBloomLinkParser {
    public static let minAllowedTemperatureC = 80
    public static let maxAllowedTemperatureC = 105
    public static let maxTemperatureSpanC = 5

    private static let maxInputBytes = CurveSequenceDocument.maxJsonBytes
    private static let maxShareIdUTF16Units = 256
    private static let minPourVolumeMl = 2
    private static let maxPourVolumeMl = 800
    private static let minFlowTenths = 10
    private static let maxFlowTenths = 100
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static let urlCandidatePattern = #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#
    private static let officialHostPattern = #"^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)*xbloom(?:coffee)?\.(?:com|cn)$"#
    private static let collectivePathPattern = #"^(?:/[a-z]{2}(?:-[a-z]{2})?)?/recipes?/(\d+)/?$"#
    private static let collectiveHosts: Set<String> = [
        "collective.xbloom.com",
        "www.collective.xbloom.com",
        "collective.xbloomcoffee.cn",
    ]
    private static let trailingPunctuation: Set<Character> = [
        ".", ",", ";", "!", "?", ")", "]", "}", ">", "'", "\"",
        "。", "，", "；", "：", "！", "？", "）", "】", "」", "》", "、",
    ]

    public static func parse(_ raw: String) -> XBloomLinkTarget? {
        let text = CurveShareCodec.stripInvisibleFormatChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= maxInputBytes else {
            return nil
        }
        if let direct = parseSingleURL(text) {
            return direct
        }
        guard let regex = try? NSRegularExpression(pattern: urlCandidatePattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, options: [], range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let candidate = trimTrailingPunctuation(String(text[swiftRange]))
            if let parsed = parseSingleURL(candidate) {
                return parsed
            }
        }
        return nil
    }

    private static func trimTrailingPunctuation(_ value: String) -> String {
        var out = value
        while let last = out.last, trailingPunctuation.contains(last) {
            out.removeLast()
        }
        return out
    }

    private static func parseSingleURL(_ candidate: String) -> XBloomLinkTarget? {
        let cleaned = trimTrailingPunctuation(candidate.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleaned.isEmpty,
              !cleaned.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
              let components = URLComponents(string: cleaned),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.user == nil,
              components.password == nil,
              let host = components.host?.lowercased(),
              host.range(of: officialHostPattern, options: [.regularExpression]) != nil else {
            return nil
        }

        var querySources: [String] = []
        if let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty {
            querySources.append(rawQuery)
        }
        if let rawFragment = components.percentEncodedFragment,
           let qIdx = rawFragment.firstIndex(of: "?") {
            let fragQuery = String(rawFragment[rawFragment.index(after: qIdx)...])
            if !fragQuery.isEmpty {
                querySources.append(fragQuery)
            }
        }

        for rawQuery in querySources {
            for part in rawQuery.split(separator: "&") {
                guard let eq = part.firstIndex(of: "="), eq > part.startIndex else { continue }
                if part[..<eq].lowercased() == "id" {
                    let encodedValue = trimTrailingPunctuation(String(part[part.index(after: eq)...]))
                    // Preserve literal '+' inside Base64 RSA IDs before percent-decoding.
                    let safeEncoded = encodedValue.replacingOccurrences(of: "+", with: "%2B")
                    guard let decoded = safeEncoded.removingPercentEncoding?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                          !decoded.isEmpty,
                          decoded.utf16.count <= maxShareIdUTF16Units,
                          !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                        break
                    }
                    let region: XBloomRegion = host.hasSuffix(".cn") ? .china : .global
                    return .shareId(id: decoded, region: region)
                }
            }
        }

        if collectiveHosts.contains(host),
           let regex = try? NSRegularExpression(pattern: collectivePathPattern, options: [.caseInsensitive]) {
            let path = components.path
            let range = NSRange(path.startIndex..<path.endIndex, in: path)
            if let match = regex.firstMatch(in: path, options: [], range: range),
               match.numberOfRanges == 2,
               let idRange = Range(match.range(at: 1), in: path),
               let numericId = Int64(path[idRange]),
               numericId > 0 {
                return .collectiveRecipeId(numericId)
            }
        }

        return nil
    }

    public static func mapRecipeDetailJSON(_ data: Data) throws -> XBloomMappedImport {
        let root = try parseStrictUTF8JSONObject(data)
        let result = (root["result"] as? String) ?? ""
        guard result == "success" else {
            throw XBloomImportError.upstreamRefused(nonBlank(root["info"] as? String))
        }
        guard let vo = root["recipeVo"] as? [String: Any] else {
            throw XBloomImportError.invalidPayload("Missing recipeVo")
        }

        let cupType = optInt(vo, "cupType", default: 1)
        if cupType == 4 {
            throw XBloomImportError.teaRecipeUnsupported
        }

        guard let pourArray = vo["pourList"] as? [Any] else {
            throw XBloomImportError.invalidPayload("Missing pourList")
        }
        let declaredCount: Int
        if let rawCount = vo["pourCount"], !(rawCount is NSNull) {
            declaredCount = optInt(vo, "pourCount", default: pourArray.count)
        } else {
            declaredCount = pourArray.count
        }
        let count = min(declaredCount, pourArray.count)
        guard (1...CurveSequenceDocument.maxGroupSteps).contains(count) else {
            throw XBloomImportError.pourCountOutOfRange
        }

        struct ParsedPour {
            let label: String
            let volumeMl: Int
            let temperatureC: Int
            let flowTenths: Int
            let rawPauseSeconds: Int
            let pattern: Int
            let vibrationBefore: Bool
            let vibrationAfter: Bool
        }

        var pours: [ParsedPour] = []
        pours.reserveCapacity(count)
        for idx in 0..<count {
            guard let obj = pourArray[idx] as? [String: Any] else {
                throw XBloomImportError.invalidPayload("Invalid pour entry at \(idx)")
            }
            let rawTemp = try requireFiniteDouble(obj, "temperature")
            let tempC = roundHalfUp(rawTemp)
            let rawVol = try requireFiniteDouble(obj, "volume")
            let volMl = roundHalfUp(rawVol)
            guard (minPourVolumeMl...maxPourVolumeMl).contains(volMl) else {
                throw XBloomImportError.invalidStageParameter
            }
            let rawFlow = try requireFiniteDouble(obj, "flowRate")
            let flowTenths = roundHalfUp(rawFlow * 10.0)
            guard (minFlowTenths...maxFlowTenths).contains(flowTenths) else {
                throw XBloomImportError.invalidStageParameter
            }
            let pauseSec: Int
            if let rawPause = obj["pausing"], !(rawPause is NSNull) {
                pauseSec = max(0, roundHalfUp(try requireFiniteDouble(obj, "pausing")))
            } else {
                pauseSec = 0
            }
            let defaultLabel = idx == 0 ? "Bloom" : "Pour \(idx)"
            let label = truncateUTF16(nonBlank(obj["theName"] as? String) ?? defaultLabel, maxUnits: 40)
            pours.append(ParsedPour(
                label: label,
                volumeMl: volMl,
                temperatureC: tempC,
                flowTenths: flowTenths,
                rawPauseSeconds: pauseSec,
                pattern: optInt(obj, "pattern", default: 2),
                vibrationBefore: optInt(obj, "isEnableVibrationBefore", default: 2) == 1,
                vibrationAfter: optInt(obj, "isEnableVibrationAfter", default: 2) == 1
            ))
        }

        guard let minTempC = pours.map(\.temperatureC).min(),
              let maxTempC = pours.map(\.temperatureC).max() else {
            throw XBloomImportError.pourCountOutOfRange
        }
        if minTempC < minAllowedTemperatureC {
            throw XBloomImportError.temperatureTooLow
        }
        if maxTempC > maxAllowedTemperatureC {
            throw XBloomImportError.temperatureTooHigh
        }
        if maxTempC - minTempC > maxTemperatureSpanC {
            throw XBloomImportError.temperatureSpanTooWide
        }

        let podsVo = vo["podsVo"] as? [String: Any]
        let rawName = trimmed(vo["theName"] as? String)
        let podName = trimmed(podsVo?["theName"] as? String)
        let baseName: String
        if !rawName.isEmpty {
            baseName = rawName
        } else if !podName.isEmpty {
            baseName = podName
        } else {
            baseName = "xBloom Recipe"
        }
        let prefixedName = baseName.range(of: "xbloom", options: [.caseInsensitive]) != nil
            ? baseName
            : "xBloom · \(baseName)"
        let recipeName = truncateUTF16(prefixedName, maxUnits: 100)

        let doseRaw = optDouble(vo, "dose")
        let doseTenths: Int? = (doseRaw.isFinite && (5.0...50.0).contains(doseRaw))
            ? roundHalfUp(doseRaw * 10.0)
            : nil

        let grinderEnabled = optInt(vo, "isSetGrinderSize", default: 2) == 1
        let grinderRaw = optDouble(vo, "grinderSize")
        let grinderSize: Int? = (grinderEnabled && grinderRaw.isFinite && (1.0...80.0).contains(grinderRaw))
            ? roundHalfUp(grinderRaw)
            : nil
        let rpmRaw = optInt(vo, "rpm", default: 0)
        let grinderRpm: Int? = (grinderSize != nil && (60...120).contains(rpmRaw)) ? rpmRaw : nil

        let cupTypeName: String? = nonBlank(vo["cupTypeName"] as? String) ?? {
            switch cupType {
            case 1: return "XPOD"
            case 2: return "OMNI"
            case 3: return "OTHER"
            default: return nil
            }
        }()

        let bypassEnabled = optInt(vo, "isEnableBypassWater", default: 2) == 1
        let bypassVolRaw = optDouble(vo, "bypassVolume")
        let bypassTempRaw = optDouble(vo, "bypassTemp")
        let bypassVolumeMl: Int? = (bypassEnabled && bypassVolRaw.isFinite && (1.0...10_000.0).contains(bypassVolRaw))
            ? roundHalfUp(bypassVolRaw)
            : nil
        let bypassTempC: Int? = (bypassVolumeMl != nil && bypassTempRaw.isFinite && (0.0...105.0).contains(bypassTempRaw))
            ? roundHalfUp(bypassTempRaw)
            : nil

        var clampedPauseCount = 0
        for idx in 0..<max(0, pours.count - 1) {
            if pours[idx].rawPauseSeconds < CurveSequenceDocument.minSettleSeconds {
                clampedPauseCount += 1
            }
        }
        let hasPatternOrAgitation = pours.contains {
            (1...3).contains($0.pattern) || $0.vibrationBefore || $0.vibrationAfter
        }

        let totalWaterMl = pours.reduce(0) { $0 + $1.volumeMl }
        let persistedNote = buildPersistedNote(
            doseTenths: doseTenths,
            totalWaterMl: totalWaterMl,
            grinderSize: grinderSize,
            grinderRpm: grinderRpm,
            cupTypeName: cupTypeName,
            bypassVolumeMl: bypassVolumeMl,
            bypassTempC: bypassTempC,
            clampedPauseCount: clampedPauseCount
        )

        let tableId = optInt64(vo, "tableId", default: 0)
        let tableIdSeed: String
        if tableId > 0 {
            tableIdSeed = String(tableId)
        } else {
            let signature = pours.map { "\($0.volumeMl)@\($0.temperatureC)@\($0.flowTenths)" }.joined(separator: "|")
            tableIdSeed = "\(recipeName):\(signature)"
        }

        let share: DecodedCurveShare
        do {
            if pours.count == 1 {
                let p = pours[0]
                let single = try buildPourCurve(
                    seedKey: "xbloom-single-\(tableIdSeed)",
                    name: recipeName,
                    temperatureC: p.temperatureC,
                    flowTenths: p.flowTenths,
                    volumeMl: p.volumeMl
                )
                share = .singleCurve(single)
            } else {
                var steps: [CurveSequenceDocument.GroupStep] = []
                steps.reserveCapacity(pours.count)
                for (idx, p) in pours.enumerated() {
                    let stepCurve = try buildPourCurve(
                        seedKey: "xbloom-\(tableIdSeed)-step-\(idx)",
                        name: truncateUTF16("\(recipeName) #\(idx + 1)", maxUnits: 100),
                        temperatureC: p.temperatureC,
                        flowTenths: p.flowTenths,
                        volumeMl: p.volumeMl
                    )
                    let rest = min(180, max(CurveSequenceDocument.minSettleSeconds, p.rawPauseSeconds))
                    let stepName = truncateUTF16(
                        String(format: "%@ (%d mL)", locale: posixLocale, p.label, p.volumeMl),
                        maxUnits: 100
                    )
                    steps.append(CurveSequenceDocument.GroupStep(
                        sourceCurveId: nil,
                        stepName: stepName,
                        curve: stepCurve,
                        repeatCount: 1,
                        restAfterSeconds: rest
                    ))
                }
                let seqId = "seq-\(uuidV3(seed: "xbloom-import:\(tableIdSeed)"))"
                let seqDoc = CurveSequenceDocument(
                    id: seqId,
                    name: recipeName,
                    targetHundredthsGram: 0,
                    mode: .customGroup,
                    customGroup: CurveSequenceDocument.CustomGroupConfig(steps: steps, groupRepeatCount: 1),
                    doseTenthsGram: doseTenths,
                    brewNote: persistedNote
                )
                try seqDoc.validate()
                share = .sequence(seqDoc)
            }
        } catch let error as CurveShareError {
            throw XBloomImportError.invalidPayload(error.description)
        }

        return XBloomMappedImport(
            share: share,
            recipeName: recipeName,
            doseTenthsGram: doseTenths,
            grinderSize: grinderSize,
            grinderRpm: grinderRpm,
            cupTypeName: cupTypeName,
            bypassVolumeMl: bypassVolumeMl,
            bypassTempC: bypassTempC,
            clampedPauseCount: clampedPauseCount,
            hasPatternOrAgitation: hasPatternOrAgitation,
            persistedNote: persistedNote
        )
    }

    // MARK: - Helpers

    private static func buildPourCurve(
        seedKey: String,
        name: String,
        temperatureC: Int,
        flowTenths: Int,
        volumeMl: Int
    ) throws -> CustomCurveDocument {
        let firstHalfMl = max(1, volumeMl / 2)
        let secondHalfMl = max(1, volumeMl - firstHalfMl)
        let doc = CustomCurveDocument(
            id: "draft-\(uuidV3(seed: seedKey))",
            name: name,
            temperatureC: temperatureC,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [
                CustomCurveDocument.Stage(target: flowTenths, waterTenthsMl: firstHalfMl * 10),
                CustomCurveDocument.Stage(target: flowTenths, waterTenthsMl: secondHalfMl * 10),
            ],
            totalWaterLimitMl: volumeMl,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
        try doc.validate()
        return doc
    }

    private static func buildPersistedNote(
        doseTenths: Int?,
        totalWaterMl: Int,
        grinderSize: Int?,
        grinderRpm: Int?,
        cupTypeName: String?,
        bypassVolumeMl: Int?,
        bypassTempC: Int?,
        clampedPauseCount: Int
    ) -> String {
        var parts: [String] = []
        parts.append(cupTypeName.map { "xBloom (\($0))" } ?? "xBloom")
        if let doseTenths {
            let ratio = String(format: "1:%.1f", locale: posixLocale, Double(totalWaterMl) * 10.0 / Double(doseTenths))
            parts.append(String(format: "%.1fg (%@)", locale: posixLocale, Double(doseTenths) / 10.0, ratio))
        }
        if let grinderSize {
            let rpmPart = grinderRpm.map { " / \($0) RPM" } ?? ""
            parts.append("Grind #\(grinderSize)\(rpmPart)")
        }
        if let bypassVolumeMl, let bypassTempC {
            parts.append("Bypass +\(bypassVolumeMl)mL@\(bypassTempC)°C")
        }
        if clampedPauseCount > 0 {
            parts.append("Min pause \(CurveSequenceDocument.minSettleSeconds)s")
        }
        return truncateUTF16(parts.joined(separator: " · "), maxUnits: CurveSequenceDocument.maxBrewNoteChars)
    }

    private static func uuidV3(seed: String) -> String {
        var hash = Array(Insecure.MD5.hash(data: Data(seed.utf8)))
        hash[6] = (hash[6] & 0x0F) | 0x30 // RFC 4122 version 3
        hash[8] = (hash[8] & 0x3F) | 0x80 // IETF variant
        let uuid = UUID(uuid: (
            hash[0], hash[1], hash[2], hash[3],
            hash[4], hash[5], hash[6], hash[7],
            hash[8], hash[9], hash[10], hash[11],
            hash[12], hash[13], hash[14], hash[15]
        ))
        return uuid.uuidString.lowercased()
    }

    private static func roundHalfUp(_ value: Double) -> Int {
        if value.isNaN { return 0 }
        if value >= Double(Int32.max) { return Int(Int32.max) }
        if value <= Double(Int32.min) { return Int(Int32.min) }
        let rounded = (value + 0.5).rounded(.down)
        if rounded >= Double(Int32.max) { return Int(Int32.max) }
        if rounded <= Double(Int32.min) { return Int(Int32.min) }
        return Int(rounded)
    }

    private static func trimmed(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func nonBlank(_ value: String?) -> String? {
        let t = trimmed(value)
        return t.isEmpty ? nil : t
    }

    private static func truncateUTF16(_ value: String, maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var used = 0
        var end = value.startIndex
        for ch in value {
            let cost = ch.utf16.count
            if used + cost > maxUnits { break }
            used += cost
            end = value.index(after: end)
        }
        return String(value[..<end])
    }

    private static func parseStrictUTF8JSONObject(_ data: Data) throws -> [String: Any] {
        guard String(bytes: data, encoding: .utf8) != nil else {
            throw XBloomImportError.invalidPayload("Invalid UTF-8 response")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw XBloomImportError.invalidPayload("Invalid JSON")
        }
        guard let object = parsed as? [String: Any] else {
            throw XBloomImportError.invalidPayload("Expected JSON object")
        }
        return object
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(CoreFoundation)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return type(of: number) == type(of: NSNumber(value: true))
        #endif
    }

    private static func optDouble(_ dict: [String: Any], _ key: String) -> Double {
        guard let raw = dict[key], !(raw is NSNull) else { return .nan }
        if let number = raw as? NSNumber {
            return isBoolean(number) ? .nan : number.doubleValue
        }
        if let text = raw as? String {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .nan
        }
        return .nan
    }

    private static func requireFiniteDouble(_ dict: [String: Any], _ key: String) throws -> Double {
        guard let raw = dict[key], !(raw is NSNull) else {
            throw XBloomImportError.invalidPayload("Missing \(key)")
        }
        let value = optDouble(dict, key)
        guard value.isFinite else {
            throw XBloomImportError.invalidPayload("Invalid numeric field \(key)")
        }
        return value
    }

    private static func optInt(_ dict: [String: Any], _ key: String, default fallback: Int) -> Int {
        let value = optDouble(dict, key)
        guard value.isFinite, value >= Double(Int32.min), value <= Double(Int32.max) else {
            return fallback
        }
        return Int(value.rounded(.towardZero))
    }

    private static func optInt64(_ dict: [String: Any], _ key: String, default fallback: Int64) -> Int64 {
        guard let raw = dict[key], !(raw is NSNull) else { return fallback }
        if let number = raw as? NSNumber {
            if isBoolean(number) { return fallback }
            let doubleVal = number.doubleValue
            if doubleVal.isFinite && doubleVal.rounded(.towardZero) == doubleVal {
                return number.int64Value
            }
            return fallback
        }
        if let text = raw as? String,
           let parsed = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        return fallback
    }
}
