import CryptoKit
import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

// MARK: - Factory Curve & Wire Proof

public struct CurveProfile: Equatable, Sendable {
    public let id: String
    public let name: String
    public let endMode: String
    public let targetHundredthsGram: Int
    public let parameters: StartParameters
    public let compensationHundredthsGram: Int
    public let scaleMode: Bool?

    public init(
        id: String,
        name: String,
        endMode: String,
        targetHundredthsGram: Int,
        parameters: StartParameters,
        compensationHundredthsGram: Int = 0,
        scaleMode: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.endMode = endMode
        self.targetHundredthsGram = targetHundredthsGram
        self.parameters = parameters
        self.compensationHundredthsGram = compensationHundredthsGram
        self.scaleMode = scaleMode
    }

    public var temperatureC: Int { parameters.temperatureC }
    public var maximumWaterMl: Int { parameters.maximumWaterMl }
}

public struct FactoryCurve: Equatable, Sendable {
    public let id: String
    public let category: String
    public let name: String
    public let tips: String
    public let iconPath: String
    public let flowMl: Int
    public let weightTenthsGram: Int
    public let weightCompensationTenthsGram: Int
    public let preinfusionSeconds: Int
    public let temperatureC: Int
    public let pressureLogic: Bool
    public let variableFlowLogic: Bool
    public let segmentCount: Int
    public let targets: [Int]
    public let segmentFlowMl: [Int]
    public let firstDurationSeconds: Int

    public init(
        id: String,
        category: String,
        name: String,
        tips: String,
        iconPath: String,
        flowMl: Int,
        weightTenthsGram: Int,
        weightCompensationTenthsGram: Int,
        preinfusionSeconds: Int,
        temperatureC: Int,
        pressureLogic: Bool,
        variableFlowLogic: Bool,
        segmentCount: Int,
        targets: [Int],
        segmentFlowMl: [Int],
        firstDurationSeconds: Int
    ) {
        self.id = id
        self.category = category
        self.name = name
        self.tips = tips
        self.iconPath = iconPath
        self.flowMl = flowMl
        self.weightTenthsGram = weightTenthsGram
        self.weightCompensationTenthsGram = weightCompensationTenthsGram
        self.preinfusionSeconds = preinfusionSeconds
        self.temperatureC = temperatureC
        self.pressureLogic = pressureLogic
        self.variableFlowLogic = variableFlowLogic
        self.segmentCount = segmentCount
        self.targets = targets
        self.segmentFlowMl = segmentFlowMl
        self.firstDurationSeconds = firstDurationSeconds
    }
}

public enum FactoryCurveCatalog {
    public static let version = 3
    public static let sourceSha256 = "b55c8b125d272fcb04e81a9b968dfa193202d94bbd1f1f245bacb33896164037"
    private static let categories: Set<String> = ["dark", "medium", "light", "super"]

    public static func load(tsv: String) throws -> [FactoryCurve] {
        let lines = splitReaderLines(tsv)
        guard lines.first == "# factory-v3\tsource-sha256=\(sourceSha256)" else {
            throw ProtocolError.invalidArgument("Invalid factory_curves_v3 header")
        }
        var curves: [FactoryCurve] = []
        curves.reserveCapacity(100)
        for (index, line) in lines.dropFirst().enumerated() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 22 else {
                throw ProtocolError.invalidArgument("factory curve field count at \(index)")
            }
            let expectedId = String(format: "factory-v3-%03d", index + 1)
            guard fields[0] == expectedId && categories.contains(fields[1]) else {
                throw ProtocolError.invalidArgument("factory curve id/category at \(index)")
            }
            func decodeField(_ at: Int) throws -> String {
                guard let bytes = decodeBase64UrlAllowPadding(fields[at]),
                      let text = String(bytes: bytes, encoding: .utf8) else {
                    throw ProtocolError.invalidArgument("Invalid base64url UTF-8 at curve \(index) field \(at)")
                }
                return text
            }
            func number(_ at: Int) throws -> Int {
                guard let value = Int(fields[at]) else {
                    throw ProtocolError.invalidArgument("Invalid integer at curve \(index) field \(at)")
                }
                return value
            }
            func flag(_ at: Int) throws -> Bool {
                guard fields[at] == "0" || fields[at] == "1" else {
                    throw ProtocolError.invalidArgument("Invalid flag at curve \(index) field \(at)")
                }
                return fields[at] == "1"
            }
            curves.append(FactoryCurve(
                id: expectedId,
                category: fields[1],
                name: try decodeField(2),
                tips: try decodeField(3),
                iconPath: try decodeField(4),
                flowMl: try number(5),
                weightTenthsGram: try number(6),
                weightCompensationTenthsGram: try number(7),
                preinfusionSeconds: try number(8),
                temperatureC: try number(9),
                pressureLogic: try flag(10),
                variableFlowLogic: try flag(11),
                segmentCount: try number(12),
                targets: [try number(13), try number(16), try number(18), try number(20)],
                segmentFlowMl: [try number(14), try number(17), try number(19), try number(21)],
                firstDurationSeconds: try number(15)
            ))
        }
        guard curves.count == 100 else {
            throw ProtocolError.invalidArgument("Expected 100 factory curves")
        }
        for category in categories {
            guard curves.filter({ $0.category == category }).count == 25 else {
                throw ProtocolError.invalidArgument("Expected 25 factory curves in category \(category)")
            }
        }
        for curve in curves {
            guard !curve.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...4).contains(curve.segmentCount),
                  (0...255).contains(curve.temperatureC),
                  (0...65535).contains(curve.flowMl),
                  curve.segmentFlowMl.allSatisfy({ (0...65535).contains($0) }),
                  curve.segmentFlowMl.prefix(curve.segmentCount).reduce(0, +) == curve.flowMl else {
                throw ProtocolError.invalidArgument("Invalid factory curve metadata for \(curve.id)")
            }
        }
        return curves
    }
}

public enum FactoryCurveAdapter {
    public static func profile(_ curve: FactoryCurve, scaleConnected: Bool, slot: Int = 7) throws -> CurveProfile {
        guard (1...5).contains(slot) || slot == 7 else {
            throw ProtocolError.invalidArgument("Unsupported curve slot \(slot)")
        }
        let maximumWater: Int
        if scaleConnected && curve.weightTenthsGram > 0 {
            maximumWater = max(curve.flowMl, (curve.weightTenthsGram * 2 + 4) / 5)
        } else {
            maximumWater = curve.flowMl
        }
        let targets = curve.targets
        let flows = curve.segmentFlowMl
        let parameters = StartParameters(
            pressureLogic: curve.pressureLogic,
            variableFlowLogic: curve.variableFlowLogic,
            segmentCount: curve.segmentCount,
            slot: slot,
            temperatureC: curve.temperatureC,
            maximumWaterMl: maximumWater,
            firstSegmentFlowMode: false,
            preinfusionSeconds: curve.preinfusionSeconds,
            target1: targets[0],
            target2: targets[1],
            target3: targets[2],
            target4: targets[3],
            firstFlowTenths: flows[0] * 10,
            firstDurationSeconds: curve.firstDurationSeconds,
            secondFlowTenths: flows[1] * 10,
            thirdFlowTenths: flows[2] * 10,
            fourthFlowTenths: flows[3] * 10
        )
        return CurveProfile(
            id: curve.id,
            name: curve.name,
            endMode: (scaleConnected && curve.weightTenthsGram > 0) ? "达到目标重量后停止" : "由咖啡机按水量结束",
            targetHundredthsGram: scaleConnected ? curve.weightTenthsGram * 10 : 0,
            parameters: parameters,
            compensationHundredthsGram: scaleConnected ? curve.weightCompensationTenthsGram * 10 : 0,
            scaleMode: scaleConnected
        )
    }
}

/// Independent byte oracle generated from the upstream legacy `startTempChart` encoder.
public struct FactoryWireProof: Sendable {
    private struct SlotKey: Hashable, Sendable {
        let id: String
        let slot: Int
    }

    private let factory: [String: FactoryCurve]
    private let frames: [String: (noScale: String, withScale: String)]
    private let slotFrames: [SlotKey: (noScale: String, withScale: String)]

    public func allowedFrames() -> Set<String> {
        var set = Set<String>()
        set.reserveCapacity((frames.count + slotFrames.count) * 2)
        for pair in frames.values {
            set.insert(pair.noScale)
            set.insert(pair.withScale)
        }
        for pair in slotFrames.values {
            set.insert(pair.noScale)
            set.insert(pair.withScale)
        }
        return set
    }

    public func expected(id: String, scaleConnected: Bool, slot: Int = 7) -> String? {
        let pair = slot == 7 ? frames[id] : slotFrames[SlotKey(id: id, slot: slot)]
        guard let pair else { return nil }
        return scaleConnected ? pair.withScale : pair.noScale
    }

    public func validated(_ profile: CurveProfile) -> Bool {
        guard let mode = profile.scaleMode,
              let curve = factory[profile.id] else {
            return false
        }
        let slot = profile.parameters.slot
        guard (1...5).contains(slot) || slot == 7 else { return false }
        guard let canonical = try? FactoryCurveAdapter.profile(curve, scaleConnected: mode, slot: slot),
              profile == canonical else {
            return false
        }
        let encoded = (try? CoffeeCommands.start(profile.parameters).frame.hex)
        return encoded == expected(id: profile.id, scaleConnected: mode, slot: slot)
    }

    public static func load(
        wireTsv: String,
        curves: [FactoryCurve],
        slotWireTsv: String? = nil
    ) throws -> FactoryWireProof {
        let uniqueIds = Set(curves.map(\.id))
        guard curves.count == 100 && uniqueIds.count == 100 else {
            throw ProtocolError.invalidArgument("Expected 100 unique factory curves")
        }
        let lines = splitReaderLines(wireTsv)
        guard lines.first == "# factory-wire-v1\tsource-sha256=\(FactoryCurveCatalog.sourceSha256)",
              lines.count == curves.count + 1 else {
            throw ProtocolError.invalidArgument("Invalid factory_wire_v1 header or row count")
        }

        func isValidStartHex(_ text: String) -> Bool {
            text.count == 40 && text.hasPrefix("02") && text.utf8.allSatisfy {
                (0x30...0x39).contains($0) || (0x41...0x46).contains($0)
            }
        }

        var frames: [String: (noScale: String, withScale: String)] = [:]
        frames.reserveCapacity(curves.count)
        for (index, curve) in curves.enumerated() {
            let fields = lines[index + 1].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, fields[0] == curve.id else {
                throw ProtocolError.invalidArgument("factory wire ID mismatch at \(index)")
            }
            guard isValidStartHex(fields[1]), isValidStartHex(fields[2]) else {
                throw ProtocolError.invalidArgument("Invalid factory wire hex at \(curve.id)")
            }
            for mode in [false, true] {
                let actual = try CoffeeCommands.start(FactoryCurveAdapter.profile(curve, scaleConnected: mode).parameters).frame.hex
                let expected = mode ? fields[2] : fields[1]
                guard actual == expected else {
                    throw ProtocolError.invalidArgument("factory wire mismatch at \(curve.id) scale=\(mode)")
                }
            }
            frames[curve.id] = (noScale: fields[1], withScale: fields[2])
        }

        var slotFrames: [SlotKey: (noScale: String, withScale: String)] = [:]
        if let slotWireTsv {
            let slotLines = splitReaderLines(slotWireTsv)
            guard slotLines.first == "# factory-slot-wire-v1\tsource-sha256=\(FactoryCurveCatalog.sourceSha256)",
                  slotLines.count == curves.count * 5 + 1 else {
                throw ProtocolError.invalidArgument("Invalid factory_slot_wire_v1 header or row count")
            }
            slotFrames.reserveCapacity(curves.count * 5)
            for (curveIndex, curve) in curves.enumerated() {
                for slot in 1...5 {
                    let fields = slotLines[curveIndex * 5 + slot]
                        .split(separator: "\t", omittingEmptySubsequences: false)
                        .map(String.init)
                    guard fields.count == 4, fields[0] == curve.id, fields[1] == String(slot) else {
                        throw ProtocolError.invalidArgument("factory slot wire key mismatch at \(curve.id) slot=\(slot)")
                    }
                    guard isValidStartHex(fields[2]), isValidStartHex(fields[3]) else {
                        throw ProtocolError.invalidArgument("Invalid factory slot wire hex at \(curve.id) slot=\(slot)")
                    }
                    for mode in [false, true] {
                        let actual = try CoffeeCommands.start(
                            FactoryCurveAdapter.profile(curve, scaleConnected: mode, slot: slot).parameters
                        ).frame.hex
                        let expected = mode ? fields[3] : fields[2]
                        guard actual == expected else {
                            throw ProtocolError.invalidArgument("factory slot wire mismatch at \(curve.id) slot=\(slot) scale=\(mode)")
                        }
                    }
                    slotFrames[SlotKey(id: curve.id, slot: slot)] = (noScale: fields[2], withScale: fields[3])
                }
            }
        }

        let byId = Dictionary(uniqueKeysWithValues: curves.map { ($0.id, $0) })
        return FactoryWireProof(factory: byId, frames: frames, slotFrames: slotFrames)
    }
}

// MARK: - Shareable Curve & Sequence Documents

public enum CurveShareError: Error, Equatable, Sendable, CustomStringConvertible {
    case unsupportedVersion(found: Int, maxSupported: Int)
    case checksumMismatch
    case invalidPayload(String)

    public var description: String {
        switch self {
        case .unsupportedVersion(let found, let maxSupported):
            return "Unsupported curve share protocol version: v\(found) (max supported: v\(maxSupported))"
        case .checksumMismatch:
            return "Curve payload checksum mismatch"
        case .invalidPayload(let message):
            return message
        }
    }
}

public struct CustomCurveDocument: Equatable, Sendable {
    public enum ControlMode: String, Equatable, Sendable {
        case pressure
        case flow
        case flowRaw = "flow-raw"
    }

    public struct Stage: Equatable, Sendable {
        public let target: Int
        public let waterTenthsMl: Int

        public init(target: Int, waterTenthsMl: Int) {
            self.target = target
            self.waterTenthsMl = waterTenthsMl
        }
    }

    public struct Configuration: Equatable, Sendable {
        public let pressureLogic: Bool
        public let variableFlowLogic: Bool
        public let firstSegmentFlowMode: Bool
        public let preinfusionSeconds: Int
        public let firstDurationSeconds: Int
        public let compensationHundredthsGram: Int
        public let inactiveStages: [Stage]

        public init(
            pressureLogic: Bool = false,
            variableFlowLogic: Bool = false,
            firstSegmentFlowMode: Bool = false,
            preinfusionSeconds: Int = 0,
            firstDurationSeconds: Int = 0,
            compensationHundredthsGram: Int = 0,
            inactiveStages: [Stage] = []
        ) {
            self.pressureLogic = pressureLogic
            self.variableFlowLogic = variableFlowLogic
            self.firstSegmentFlowMode = firstSegmentFlowMode
            self.preinfusionSeconds = preinfusionSeconds
            self.firstDurationSeconds = firstDurationSeconds
            self.compensationHundredthsGram = compensationHundredthsGram
            self.inactiveStages = inactiveStages
        }
    }

    public static let maxJsonBytes = 64 * 1024
    public static let allowedCategories: Set<String> = ["深烘", "中烘", "浅烘", "超萃"]
    public static let temperatureRange = 75...105
    public static let targetWeightRange = 0...20000

    public let id: String
    public let name: String
    public let temperatureC: Int
    public let targetHundredthsGram: Int
    public let controlMode: ControlMode
    public let stages: [Stage]
    public let totalWaterLimitMl: Int?
    public let configuration: Configuration?
    public let category: String?
    public let advancedProfile: AdvancedCurveProfile?

    public init(
        id: String,
        name: String,
        temperatureC: Int,
        targetHundredthsGram: Int,
        controlMode: ControlMode,
        stages: [Stage],
        totalWaterLimitMl: Int? = nil,
        configuration: Configuration? = nil,
        category: String? = nil,
        advancedProfile: AdvancedCurveProfile? = nil
    ) {
        self.id = id
        self.name = name
        self.temperatureC = temperatureC
        self.targetHundredthsGram = targetHundredthsGram
        self.controlMode = controlMode
        self.stages = stages
        self.totalWaterLimitMl = totalWaterLimitMl
        self.configuration = configuration
        self.category = category
        self.advancedProfile = advancedProfile
    }

    public var isAdvancedMode: Bool { advancedProfile != nil }
    public var isBuiltInPreset: Bool { AdvancedCurveProfile.isPresetId(id) }
    public var isEditable: Bool { controlMode != .flowRaw }

    public func isFlowStage(index: Int) -> Bool {
        if let advancedProfile, advancedProfile.stages.indices.contains(index) {
            return advancedProfile.stages[index].action.isFlow
        }
        guard let configuration else { return false }
        return configuration.variableFlowLogic && (index > 0 || configuration.firstSegmentFlowMode)
    }

    public var allStages: [Stage] {
        let tail = configuration?.inactiveStages ?? Array(repeating: Stage(target: 0, waterTenthsMl: 0), count: max(0, 4 - stages.count))
        return stages + tail
    }

    public var assignedWaterTenthsMl: Int {
        stages.reduce(0) { $0 + $1.waterTenthsMl }
    }

    public var maximumSupportedWaterLimitMl: Int {
        max((assignedWaterTenthsMl + 9) / 10, 800)
    }

    public func validate() throws {
        let validDraftId = id.hasPrefix("draft-") && isCanonicalUUID(String(id.dropFirst("draft-".count)))
        let validPresetId = advancedProfile != nil && AdvancedCurveProfile.isPresetId(id)
        guard validDraftId || validPresetId else {
            throw CurveShareError.invalidPayload("Invalid draft ID")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 100 else {
            throw CurveShareError.invalidPayload("Invalid curve name")
        }
        if let category, !Self.allowedCategories.contains(category) {
            throw CurveShareError.invalidPayload("Unsupported curve category")
        }
        guard Self.temperatureRange.contains(temperatureC) else {
            throw CurveShareError.invalidPayload("Temperature out of range")
        }
        guard Self.targetWeightRange.contains(targetHundredthsGram) else {
            throw CurveShareError.invalidPayload("Target weight out of range")
        }
        if let advancedProfile {
            guard controlMode != .flowRaw else {
                throw CurveShareError.invalidPayload("Advanced mode cannot use flow-raw control mode")
            }
            guard configuration == nil else {
                throw CurveShareError.invalidPayload("Advanced mode does not carry legacy configuration")
            }
            try advancedProfile.validate()
            guard (1...4).contains(stages.count) else {
                throw CurveShareError.invalidPayload("Stage count out of range")
            }
            return
        }
        guard (1...4).contains(stages.count) else {
            throw CurveShareError.invalidPayload("Stage count out of range")
        }
        if controlMode == .flow && configuration == nil {
            throw CurveShareError.invalidPayload("Flow curve requires configuration")
        }
        if let c = configuration {
            guard controlMode != .flowRaw,
                  (controlMode == .flow) == c.variableFlowLogic,
                  (!c.firstSegmentFlowMode || c.variableFlowLogic),
                  (0...127).contains(c.preinfusionSeconds),
                  (0...255).contains(c.firstDurationSeconds),
                  (-10000...10000).contains(c.compensationHundredthsGram),
                  c.inactiveStages.count == 4 - stages.count,
                  c.inactiveStages.allSatisfy({ (0...255).contains($0.target) && (0...65535).contains($0.waterTenthsMl) }) else {
                throw CurveShareError.invalidPayload("Invalid curve configuration")
            }
        }
        for (index, stage) in stages.enumerated() {
            let targetRange: ClosedRange<Int>
            if controlMode == .flowRaw {
                targetRange = 0...255
            } else if isFlowStage(index: index) {
                targetRange = 10...100
            } else if controlMode == .flow {
                targetRange = 5...100
            } else {
                targetRange = 0...120
            }
            guard targetRange.contains(stage.target) else {
                throw CurveShareError.invalidPayload("Stage target out of range")
            }
            let minWater = (controlMode == .pressure && configuration == nil) ? 1 : 0
            guard (minWater...65535).contains(stage.waterTenthsMl) else {
                throw CurveShareError.invalidPayload("Stage water out of range")
            }
            if controlMode == .flow && stage.waterTenthsMl > 9990 {
                throw CurveShareError.invalidPayload("Flow stage water exceeds 999 mL")
            }
        }
        if controlMode == .flow, let c = configuration {
            guard (2...4).contains(stages.count),
                  c.firstDurationSeconds <= 254,
                  (stages[0].waterTenthsMl > 0 || c.firstDurationSeconds > 0),
                  stages.dropFirst().allSatisfy({ $0.waterTenthsMl > 0 }) else {
                throw CurveShareError.invalidPayload("Invalid flow curve stages")
            }
        }
        if let limit = totalWaterLimitMl {
            if isEditable {
                guard (1...maximumSupportedWaterLimitMl).contains(limit) else {
                    throw CurveShareError.invalidPayload("Water limit exceeds \(maximumSupportedWaterLimitMl) mL")
                }
            } else {
                guard (1...65535).contains(limit) else {
                    throw CurveShareError.invalidPayload("Water limit out of range")
                }
            }
        }
    }

    public func encode() throws -> String {
        try validate()
        let data = try JSONSerialization.data(withJSONObject: toJSONObject(), options: [])
        guard let text = String(data: data, encoding: .utf8) else {
            throw CurveShareError.invalidPayload("Failed to encode curve JSON")
        }
        return text
    }

    public static func decode(_ raw: String) throws -> CustomCurveDocument {
        guard raw.utf8.count <= maxJsonBytes else {
            throw CurveShareError.invalidPayload("Curve document too large")
        }
        let root = try CurveJSON.parseObject(raw)
        return try fromJSONObject(root)
    }

    fileprivate func toJSONObject() -> [String: Any] {
        let schema: Int
        if advancedProfile != nil {
            schema = 4
        } else if configuration != nil {
            schema = 3
        } else if totalWaterLimitMl == nil {
            schema = 1
        } else {
            schema = 2
        }
        var obj: [String: Any] = [
            "schema": schema,
            "kind": "openhoyi.local-curve",
            "id": id,
            "name": name,
            "temperatureC": temperatureC,
            "targetHundredthsGram": targetHundredthsGram,
            "controlMode": controlMode.rawValue,
            "stages": stages.map { ["target": $0.target, "waterTenthsMl": $0.waterTenthsMl] },
        ]
        if let advancedProfile {
            obj["totalWaterLimitMl"] = totalWaterLimitMl ?? NSNull()
            obj["advancedProfile"] = advancedProfile.toJSONObject()
        } else if let c = configuration {
            obj["totalWaterLimitMl"] = totalWaterLimitMl ?? NSNull()
            obj["configuration"] = [
                "pressureLogic": c.pressureLogic,
                "variableFlowLogic": c.variableFlowLogic,
                "firstSegmentFlowMode": c.firstSegmentFlowMode,
                "preinfusionSeconds": c.preinfusionSeconds,
                "firstDurationSeconds": c.firstDurationSeconds,
                "compensationHundredthsGram": c.compensationHundredthsGram,
                "inactiveStages": c.inactiveStages.map { ["target": $0.target, "waterTenthsMl": $0.waterTenthsMl] },
            ] as [String: Any]
        } else if let totalWaterLimitMl {
            obj["totalWaterLimitMl"] = totalWaterLimitMl
        }
        if let category {
            obj["category"] = category
        }
        return obj
    }

    fileprivate static func fromJSONObject(_ root: [String: Any]) throws -> CustomCurveDocument {
        let schema = try CurveJSON.int(root, "schema")
        guard (1...4).contains(schema) else {
            throw CurveShareError.invalidPayload("Unsupported curve version")
        }
        let baseKeys: Set<String> = ["schema", "kind", "id", "name", "temperatureC", "targetHundredthsGram", "controlMode", "stages"]
        let expectedKeys: Set<String>
        switch schema {
        case 1: expectedKeys = baseKeys
        case 2: expectedKeys = baseKeys.union(["totalWaterLimitMl"])
        case 3: expectedKeys = baseKeys.union(["totalWaterLimitMl", "configuration"])
        default: expectedKeys = baseKeys.union(["totalWaterLimitMl", "advancedProfile"])
        }
        let actualKeys = Set(root.keys)
        guard actualKeys == expectedKeys || actualKeys == expectedKeys.union(["category"]) else {
            throw CurveShareError.invalidPayload("Unexpected curve keys")
        }
        let category = root["category"] != nil ? try CurveJSON.string(root, "category") : nil
        guard try CurveJSON.string(root, "kind") == "openhoyi.local-curve" else {
            throw CurveShareError.invalidPayload("Invalid curve kind")
        }
        let modeText = try CurveJSON.string(root, "controlMode")
        let mode: ControlMode
        switch modeText {
        case "pressure": mode = .pressure
        case "flow":
            guard (3...4).contains(schema) else { throw CurveShareError.invalidPayload("Flow mode requires schema 3 or 4") }
            mode = .flow
        case "flow-raw":
            guard schema != 4 else { throw CurveShareError.invalidPayload("Advanced mode does not support flow-raw") }
            mode = .flowRaw
        default: throw CurveShareError.invalidPayload("Unsupported control mode")
        }
        guard let stageArray = root["stages"] as? [[String: Any]], (1...4).contains(stageArray.count) else {
            throw CurveShareError.invalidPayload("Invalid stages array")
        }
        func parseStage(_ dict: [String: Any]) throws -> Stage {
            try CurveJSON.requireKeys(dict, ["target", "waterTenthsMl"])
            return Stage(target: try CurveJSON.int(dict, "target"), waterTenthsMl: try CurveJSON.int(dict, "waterTenthsMl"))
        }
        let stages = try stageArray.map(parseStage)
        var configuration: Configuration?
        if schema == 3 {
            guard let c = root["configuration"] as? [String: Any] else {
                throw CurveShareError.invalidPayload("Missing configuration object")
            }
            try CurveJSON.requireKeys(c, [
                "pressureLogic", "variableFlowLogic", "firstSegmentFlowMode",
                "preinfusionSeconds", "firstDurationSeconds", "compensationHundredthsGram", "inactiveStages",
            ])
            guard let tailArray = c["inactiveStages"] as? [[String: Any]], tailArray.count == 4 - stages.count else {
                throw CurveShareError.invalidPayload("Invalid inactiveStages")
            }
            configuration = Configuration(
                pressureLogic: try CurveJSON.bool(c, "pressureLogic"),
                variableFlowLogic: try CurveJSON.bool(c, "variableFlowLogic"),
                firstSegmentFlowMode: try CurveJSON.bool(c, "firstSegmentFlowMode"),
                preinfusionSeconds: try CurveJSON.int(c, "preinfusionSeconds"),
                firstDurationSeconds: try CurveJSON.int(c, "firstDurationSeconds"),
                compensationHundredthsGram: try CurveJSON.int(c, "compensationHundredthsGram"),
                inactiveStages: try tailArray.map(parseStage)
            )
        }
        var advancedProfile: AdvancedCurveProfile?
        if schema == 4 {
            guard let adv = root["advancedProfile"] as? [String: Any] else {
                throw CurveShareError.invalidPayload("Missing advancedProfile object")
            }
            advancedProfile = try AdvancedCurveProfile.fromJSONObject(adv)
        }
        let waterLimit: Int?
        if schema == 1 || ((3...4).contains(schema) && root["totalWaterLimitMl"] is NSNull) {
            waterLimit = nil
        } else {
            waterLimit = try CurveJSON.int(root, "totalWaterLimitMl")
        }
        let doc = CustomCurveDocument(
            id: try CurveJSON.string(root, "id"),
            name: try CurveJSON.string(root, "name"),
            temperatureC: try CurveJSON.int(root, "temperatureC"),
            targetHundredthsGram: try CurveJSON.int(root, "targetHundredthsGram"),
            controlMode: mode,
            stages: stages,
            totalWaterLimitMl: waterLimit,
            configuration: configuration,
            category: category,
            advancedProfile: advancedProfile
        )
        try doc.validate()
        return doc
    }
}

public struct CurveSequenceDocument: Equatable, Sendable {
    public enum Mode: String, Equatable, Sendable {
        case autoPour = "auto-pour"
        case customGroup = "custom-group"
    }

    public struct AutoPourConfig: Equatable, Sendable {
        public let pours: Int
        public let waterPerPourMl: Int
        public let firstPourMl: Int?
        public let flowTenthsMlPerSecond: Int
        public let cycleEverySeconds: Int
        public let firstCycleSeconds: Int?
        public let startTemperatureC: Int
        public let laterTemperatureC: Int?
        public let changeAtPour: Int
        public let doseTenthsGram: Int

        public init(
            pours: Int = 5,
            waterPerPourMl: Int = 45,
            firstPourMl: Int? = nil,
            flowTenthsMlPerSecond: Int = 40,
            cycleEverySeconds: Int = 30,
            firstCycleSeconds: Int? = nil,
            startTemperatureC: Int = 93,
            laterTemperatureC: Int? = nil,
            changeAtPour: Int = 3,
            doseTenthsGram: Int = 150
        ) {
            self.pours = pours
            self.waterPerPourMl = waterPerPourMl
            self.firstPourMl = firstPourMl
            self.flowTenthsMlPerSecond = flowTenthsMlPerSecond
            self.cycleEverySeconds = cycleEverySeconds
            self.firstCycleSeconds = firstCycleSeconds
            self.startTemperatureC = startTemperatureC
            self.laterTemperatureC = laterTemperatureC
            self.changeAtPour = changeAtPour
            self.doseTenthsGram = doseTenthsGram
        }

        public var effectiveFirstPourMl: Int { firstPourMl ?? waterPerPourMl }
        public var effectiveFirstCycleSeconds: Int { firstCycleSeconds ?? cycleEverySeconds }
        public var totalWaterMl: Int { effectiveFirstPourMl + (pours - 1) * waterPerPourMl }

        public func pourWaterMl(indexZeroBased: Int) -> Int {
            indexZeroBased == 0 ? effectiveFirstPourMl : waterPerPourMl
        }

        public func pourDurationSeconds(indexZeroBased: Int) -> Int {
            max(1, Int((Double(pourWaterMl(indexZeroBased: indexZeroBased)) * 10.0 / Double(flowTenthsMlPerSecond)).rounded()))
        }

        public func cyclePeriodSeconds(indexZeroBased: Int) -> Int {
            indexZeroBased == 0 ? effectiveFirstCycleSeconds : cycleEverySeconds
        }

        public func temperatureForPour(indexZeroBased: Int) -> Int {
            guard let laterTemperatureC else { return startTemperatureC }
            return (indexZeroBased + 1 >= changeAtPour) ? laterTemperatureC : startTemperatureC
        }
    }

    public struct GroupStep: Equatable, Sendable {
        public let sourceCurveId: String?
        public let stepName: String
        public let curve: CustomCurveDocument
        public let repeatCount: Int
        public let restAfterSeconds: Int

        public init(
            sourceCurveId: String? = nil,
            stepName: String,
            curve: CustomCurveDocument,
            repeatCount: Int = 1,
            restAfterSeconds: Int = 15
        ) {
            self.sourceCurveId = sourceCurveId
            self.stepName = stepName
            self.curve = curve
            self.repeatCount = repeatCount
            self.restAfterSeconds = restAfterSeconds
        }
    }

    public struct CustomGroupConfig: Equatable, Sendable {
        public let steps: [GroupStep]
        public let groupRepeatCount: Int

        public init(steps: [GroupStep], groupRepeatCount: Int = 1) {
            self.steps = steps
            self.groupRepeatCount = groupRepeatCount
        }
    }

    public static let kind = "openhoyi.curve-sequence"
    public static let maxJsonBytes = 128 * 1024
    public static let minSettleSeconds = 4
    public static let maxGroupSteps = 10
    public static let maxBrewNoteChars = 500

    public let id: String
    public let name: String
    public let targetHundredthsGram: Int
    public let mode: Mode
    public let autoPour: AutoPourConfig?
    public let customGroup: CustomGroupConfig?
    public let doseTenthsGram: Int?
    public let brewNote: String?

    public init(
        id: String,
        name: String,
        targetHundredthsGram: Int,
        mode: Mode,
        autoPour: AutoPourConfig? = nil,
        customGroup: CustomGroupConfig? = nil,
        doseTenthsGram: Int? = nil,
        brewNote: String? = nil
    ) {
        self.id = id
        self.name = name
        self.targetHundredthsGram = targetHundredthsGram
        self.mode = mode
        self.autoPour = autoPour
        self.customGroup = customGroup
        self.doseTenthsGram = doseTenthsGram
        self.brewNote = brewNote
    }

    public static func isUserId(_ value: String) -> Bool {
        guard value.hasPrefix("seq-"), !value.hasPrefix("seq-preset-") else { return false }
        return isCanonicalUUID(String(value.dropFirst("seq-".count)))
    }

    public static func isPresetId(_ value: String) -> Bool {
        guard value.hasPrefix("seq-preset-") else { return false }
        let suffix = String(value.dropFirst("seq-preset-".count))
        return suffix.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    public static func isSequenceId(_ value: String) -> Bool {
        isUserId(value) || isPresetId(value)
    }

    public func validate() throws {
        guard Self.isSequenceId(id) else {
            throw CurveShareError.invalidPayload("Invalid sequence ID: \(id)")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 100 else {
            throw CurveShareError.invalidPayload("Invalid sequence name")
        }
        guard (0...60000).contains(targetHundredthsGram), targetHundredthsGram % 10 == 0 else {
            throw CurveShareError.invalidPayload("Invalid sequence target weight")
        }
        if let doseTenthsGram, !(50...500).contains(doseTenthsGram) {
            throw CurveShareError.invalidPayload("Dose must be 5.0..50.0 g")
        }
        if let brewNote, (brewNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || brewNote.utf16.count > Self.maxBrewNoteChars) {
            throw CurveShareError.invalidPayload("Invalid brew note")
        }
        switch mode {
        case .autoPour:
            guard customGroup == nil, let c = autoPour else {
                throw CurveShareError.invalidPayload("AUTO_POUR requires autoPour config only")
            }
            guard (2...10).contains(c.pours),
                  (10...200).contains(c.waterPerPourMl),
                  (c.firstPourMl.map { (10...200).contains($0) } ?? true),
                  (10...100).contains(c.flowTenthsMlPerSecond),
                  (10...180).contains(c.cycleEverySeconds),
                  (c.firstCycleSeconds.map { (10...180).contains($0) } ?? true),
                  CustomCurveDocument.temperatureRange.contains(c.startTemperatureC),
                  (c.laterTemperatureC.map { CustomCurveDocument.temperatureRange.contains($0) } ?? true),
                  (2...c.pours).contains(c.changeAtPour),
                  (50...500).contains(c.doseTenthsGram),
                  (20...1600).contains(c.totalWaterMl) else {
                throw CurveShareError.invalidPayload("AUTO_POUR parameter out of range")
            }
            for index in 0..<c.pours {
                let waterMl = c.pourWaterMl(indexZeroBased: index)
                let firstMl = max(1, waterMl / 2)
                let secondMl = max(1, waterMl - firstMl)
                let params = StartParameters(
                    pressureLogic: false,
                    variableFlowLogic: true,
                    segmentCount: 2,
                    slot: 7,
                    temperatureC: c.temperatureForPour(indexZeroBased: index),
                    maximumWaterMl: waterMl,
                    firstSegmentFlowMode: true,
                    preinfusionSeconds: 0,
                    target1: c.flowTenthsMlPerSecond,
                    target2: c.flowTenthsMlPerSecond,
                    target3: 0,
                    target4: 0,
                    firstFlowTenths: firstMl * 10,
                    firstDurationSeconds: 0,
                    secondFlowTenths: secondMl * 10,
                    thirdFlowTenths: 0,
                    fourthFlowTenths: 0
                )
                guard CustomCurveStartPolicy.permits(params) else {
                    throw CurveShareError.invalidPayload("AUTO_POUR step \(index) violates start policy")
                }
            }

        case .customGroup:
            guard autoPour == nil, let g = customGroup else {
                throw CurveShareError.invalidPayload("CUSTOM_GROUP requires customGroup config only")
            }
            guard (1...Self.maxGroupSteps).contains(g.steps.count),
                  (1...5).contains(g.groupRepeatCount) else {
                throw CurveShareError.invalidPayload("CUSTOM_GROUP step/repeat count out of range")
            }
            var expanded = 0
            for step in g.steps {
                guard !step.stepName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      step.stepName.utf16.count <= 100,
                      (step.sourceCurveId.map { (1...128).contains($0.utf16.count) } ?? true),
                      (1...10).contains(step.repeatCount),
                      (Self.minSettleSeconds...180).contains(step.restAfterSeconds) else {
                    throw CurveShareError.invalidPayload("Invalid CUSTOM_GROUP step")
                }
                if let sourceCurveId = step.sourceCurveId, AdvancedCurveProfile.isPresetId(sourceCurveId) {
                    throw CurveShareError.invalidPayload("Built-in advanced presets are not supported inside multi-curve sequences")
                }
                try step.curve.validate()
                guard !step.curve.isAdvancedMode else {
                    throw CurveShareError.invalidPayload("Advanced curves (schema 4) are not supported inside multi-curve sequences")
                }
                guard isExecutableOnSlot7(step.curve) else {
                    throw CurveShareError.invalidPayload("Step curve is not executable on slot 7")
                }
                expanded += step.repeatCount
            }
            let totalRuns = expanded * g.groupRepeatCount
            guard (2...20).contains(totalRuns) else {
                throw CurveShareError.invalidPayload("Total sequence runs must be 2..20")
            }
        }
    }

    private func isExecutableOnSlot7(_ doc: CustomCurveDocument) -> Bool {
        guard !doc.isAdvancedMode else { return false }
        if let c = doc.configuration {
            guard doc.targetHundredthsGram % 10 == 0,
                  c.compensationHundredthsGram % 10 == 0,
                  doc.stages.allSatisfy({ $0.waterTenthsMl % 10 == 0 }),
                  !(doc.targetHundredthsGram > 0 && c.compensationHundredthsGram >= doc.targetHundredthsGram) else {
                return false
            }
            let totalMl = doc.totalWaterLimitMl ?? (doc.assignedWaterTenthsMl / 10)
            let s = doc.allStages
            let p = StartParameters(
                pressureLogic: c.pressureLogic,
                variableFlowLogic: c.variableFlowLogic,
                segmentCount: doc.stages.count,
                slot: 7,
                temperatureC: doc.temperatureC,
                maximumWaterMl: totalMl,
                firstSegmentFlowMode: c.firstSegmentFlowMode,
                preinfusionSeconds: c.preinfusionSeconds,
                target1: s[0].target, target2: s[1].target, target3: s[2].target, target4: s[3].target,
                firstFlowTenths: s[0].waterTenthsMl,
                firstDurationSeconds: c.firstDurationSeconds,
                secondFlowTenths: s[1].waterTenthsMl,
                thirdFlowTenths: s[2].waterTenthsMl,
                fourthFlowTenths: s[3].waterTenthsMl
            )
            return CustomCurveStartPolicy.permits(p)
        } else {
            guard doc.controlMode == .pressure,
                  doc.targetHundredthsGram % 10 == 0,
                  doc.stages.allSatisfy({ $0.waterTenthsMl % 10 == 0 }) else {
                return false
            }
            let totalMl = doc.totalWaterLimitMl ?? doc.stages.reduce(0) { $0 + $1.waterTenthsMl / 10 }
            let targets = doc.stages.map(\.target) + Array(repeating: 0, count: 4 - doc.stages.count)
            let water = doc.stages.map(\.waterTenthsMl) + Array(repeating: 0, count: 4 - doc.stages.count)
            let p = StartParameters(
                pressureLogic: false,
                variableFlowLogic: false,
                segmentCount: doc.stages.count,
                slot: 7,
                temperatureC: doc.temperatureC,
                maximumWaterMl: totalMl,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 0,
                target1: targets[0], target2: targets[1], target3: targets[2], target4: targets[3],
                firstFlowTenths: water[0],
                firstDurationSeconds: 0,
                secondFlowTenths: water[1],
                thirdFlowTenths: water[2],
                fourthFlowTenths: water[3]
            )
            return CustomPressureStartPolicy.permits(p)
        }
    }

    public func encode() throws -> String {
        try validate()
        var root: [String: Any] = [
            "schema": 1,
            "kind": Self.kind,
            "id": id,
            "name": name,
            "targetHundredthsGram": targetHundredthsGram,
            "mode": mode.rawValue,
        ]
        if let doseTenthsGram { root["doseTenthsGram"] = doseTenthsGram }
        if let brewNote { root["brewNote"] = brewNote }
        switch mode {
        case .autoPour:
            guard let c = autoPour else { throw CurveShareError.invalidPayload("Missing autoPour config") }
            root["autoPour"] = [
                "pours": c.pours,
                "waterPerPourMl": c.waterPerPourMl,
                "firstPourMl": c.firstPourMl ?? NSNull(),
                "flowTenthsMlPerSecond": c.flowTenthsMlPerSecond,
                "cycleEverySeconds": c.cycleEverySeconds,
                "firstCycleSeconds": c.firstCycleSeconds ?? NSNull(),
                "startTemperatureC": c.startTemperatureC,
                "laterTemperatureC": c.laterTemperatureC ?? NSNull(),
                "changeAtPour": c.changeAtPour,
                "doseTenthsGram": c.doseTenthsGram,
            ] as [String: Any]
        case .customGroup:
            guard let g = customGroup else { throw CurveShareError.invalidPayload("Missing customGroup config") }
            root["customGroup"] = [
                "groupRepeatCount": g.groupRepeatCount,
                "steps": g.steps.map { step in
                    [
                        "sourceCurveId": step.sourceCurveId ?? NSNull(),
                        "stepName": step.stepName,
                        "curve": step.curve.toJSONObject(),
                        "repeatCount": step.repeatCount,
                        "restAfterSeconds": step.restAfterSeconds,
                    ] as [String: Any]
                },
            ] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [])
        guard let text = String(data: data, encoding: .utf8) else {
            throw CurveShareError.invalidPayload("Failed to encode sequence JSON")
        }
        return text
    }

    public static func decode(_ raw: String) throws -> CurveSequenceDocument {
        guard raw.utf8.count <= maxJsonBytes else {
            throw CurveShareError.invalidPayload("Sequence document too large")
        }
        let root = try CurveJSON.parseObject(raw)
        guard try CurveJSON.int(root, "schema") == 1 else {
            throw CurveShareError.invalidPayload("Unsupported sequence version")
        }
        guard try CurveJSON.string(root, "kind") == kind else {
            throw CurveShareError.invalidPayload("Invalid sequence kind")
        }
        let modeText = try CurveJSON.string(root, "mode")
        let id = try CurveJSON.string(root, "id")
        let name = try CurveJSON.string(root, "name")
        let target = try CurveJSON.int(root, "targetHundredthsGram")
        let optionalDose: Int? = (root["doseTenthsGram"] != nil && !(root["doseTenthsGram"] is NSNull))
            ? try CurveJSON.int(root, "doseTenthsGram") : nil
        let optionalNote: String? = (root["brewNote"] != nil && !(root["brewNote"] is NSNull))
            ? try CurveJSON.string(root, "brewNote") : nil

        let doc: CurveSequenceDocument
        switch modeText {
        case "auto-pour":
            let required: Set<String> = ["schema", "kind", "id", "name", "targetHundredthsGram", "mode", "autoPour"]
            let allowed = required.union(["doseTenthsGram", "brewNote"])
            let keys = Set(root.keys)
            guard required.isSubset(of: keys), keys.isSubset(of: allowed) else {
                throw CurveShareError.invalidPayload("Invalid sequence keys")
            }
            guard let c = root["autoPour"] as? [String: Any] else {
                throw CurveShareError.invalidPayload("Missing autoPour object")
            }
            try CurveJSON.requireKeys(c, [
                "pours", "waterPerPourMl", "firstPourMl", "flowTenthsMlPerSecond",
                "cycleEverySeconds", "firstCycleSeconds", "startTemperatureC",
                "laterTemperatureC", "changeAtPour", "doseTenthsGram",
            ])
            doc = CurveSequenceDocument(
                id: id,
                name: name,
                targetHundredthsGram: target,
                mode: .autoPour,
                autoPour: AutoPourConfig(
                    pours: try CurveJSON.int(c, "pours"),
                    waterPerPourMl: try CurveJSON.int(c, "waterPerPourMl"),
                    firstPourMl: c["firstPourMl"] is NSNull ? nil : try CurveJSON.int(c, "firstPourMl"),
                    flowTenthsMlPerSecond: try CurveJSON.int(c, "flowTenthsMlPerSecond"),
                    cycleEverySeconds: try CurveJSON.int(c, "cycleEverySeconds"),
                    firstCycleSeconds: c["firstCycleSeconds"] is NSNull ? nil : try CurveJSON.int(c, "firstCycleSeconds"),
                    startTemperatureC: try CurveJSON.int(c, "startTemperatureC"),
                    laterTemperatureC: c["laterTemperatureC"] is NSNull ? nil : try CurveJSON.int(c, "laterTemperatureC"),
                    changeAtPour: try CurveJSON.int(c, "changeAtPour"),
                    doseTenthsGram: try CurveJSON.int(c, "doseTenthsGram")
                ),
                doseTenthsGram: optionalDose,
                brewNote: optionalNote
            )
        case "custom-group":
            let required: Set<String> = ["schema", "kind", "id", "name", "targetHundredthsGram", "mode", "customGroup"]
            let allowed = required.union(["doseTenthsGram", "brewNote"])
            let keys = Set(root.keys)
            guard required.isSubset(of: keys), keys.isSubset(of: allowed) else {
                throw CurveShareError.invalidPayload("Invalid sequence keys")
            }
            guard let g = root["customGroup"] as? [String: Any] else {
                throw CurveShareError.invalidPayload("Missing customGroup object")
            }
            try CurveJSON.requireKeys(g, ["groupRepeatCount", "steps"])
            guard let stepsArray = g["steps"] as? [[String: Any]], (1...maxGroupSteps).contains(stepsArray.count) else {
                throw CurveShareError.invalidPayload("Invalid steps array")
            }
            let steps = try stepsArray.map { s -> GroupStep in
                try CurveJSON.requireKeys(s, ["sourceCurveId", "stepName", "curve", "repeatCount", "restAfterSeconds"])
                guard let curveDict = s["curve"] as? [String: Any] else {
                    throw CurveShareError.invalidPayload("Missing step curve object")
                }
                return GroupStep(
                    sourceCurveId: s["sourceCurveId"] is NSNull ? nil : try CurveJSON.string(s, "sourceCurveId"),
                    stepName: try CurveJSON.string(s, "stepName"),
                    curve: try CustomCurveDocument.fromJSONObject(curveDict),
                    repeatCount: try CurveJSON.int(s, "repeatCount"),
                    restAfterSeconds: try CurveJSON.int(s, "restAfterSeconds")
                )
            }
            doc = CurveSequenceDocument(
                id: id,
                name: name,
                targetHundredthsGram: target,
                mode: .customGroup,
                customGroup: CustomGroupConfig(
                    steps: steps,
                    groupRepeatCount: try CurveJSON.int(g, "groupRepeatCount")
                ),
                doseTenthsGram: optionalDose,
                brewNote: optionalNote
            )
        default:
            throw CurveShareError.invalidPayload("Unsupported sequence mode: \(modeText)")
        }
        try doc.validate()
        return doc
    }
}

public enum DecodedCurveShare: Equatable, Sendable {
    case singleCurve(CustomCurveDocument)
    case sequence(CurveSequenceDocument)

    public func encodeAsJson() throws -> String {
        switch self {
        case .singleCurve(let doc): return try doc.encode()
        case .sequence(let seq): return try seq.encode()
        }
    }
}

// MARK: - Binary Curve Share Codec (v1 single, v2 sequence, v3 advanced, CRC-16/CCITT-FALSE)

public enum CurveShareCodec {
    private static let versionV1: UInt8 = 0x01
    private static let versionV2: UInt8 = 0x02
    private static let versionV3: UInt8 = 0x03
    public static let maxSupportedVersion = 3
    private static let maxPayloadChars = 2048
    private static let maxNameBytes = 300
    private static let v3Categories = ["深烘", "中烘", "浅烘", "超萃"]

    public static let pagesBaseUrl = "https://boolean93.github.io/openhoyi/curve/#"
    public static let deepLinkPrefix = "openhoyi://curve#"

    public static func encodeSingle(_ document: CustomCurveDocument, includeUuid: Bool = false) throws -> String {
        let body: [UInt8]
        if document.isAdvancedMode {
            body = try encodeV3Body(document, includeUuid: includeUuid)
        } else {
            body = try encodeV1Body(document, includeUuid: includeUuid)
        }
        return try finalizeFrame(body)
    }

    public static func encodeSequence(_ sequence: CurveSequenceDocument) throws -> String {
        try sequence.validate()
        let nameBytes = Array(sequence.name.utf8)
        guard !nameBytes.isEmpty && nameBytes.count <= maxNameBytes else {
            throw CurveShareError.invalidPayload("Sequence name UTF-8 size out of range")
        }
        var out: [UInt8] = []
        out.reserveCapacity(96 + nameBytes.count)
        out.append(versionV2)
        out.append(sequence.mode == .autoPour ? 0x00 : 0x01)
        appendU16(&out, sequence.targetHundredthsGram)
        appendU16(&out, nameBytes.count)
        out.append(contentsOf: nameBytes)

        switch sequence.mode {
        case .autoPour:
            guard let c = sequence.autoPour else {
                throw CurveShareError.invalidPayload("Missing autoPour config")
            }
            let apFlags: UInt8 = (c.firstPourMl != nil ? 0x01 : 0)
                | (c.firstCycleSeconds != nil ? 0x02 : 0)
                | (c.laterTemperatureC != nil ? 0x04 : 0)
            out.append(apFlags)
            out.append(UInt8(c.pours & 0xFF))
            out.append(UInt8(c.waterPerPourMl & 0xFF))
            if let firstPourMl = c.firstPourMl { out.append(UInt8(firstPourMl & 0xFF)) }
            out.append(UInt8(c.flowTenthsMlPerSecond & 0xFF))
            out.append(UInt8(c.cycleEverySeconds & 0xFF))
            if let firstCycle = c.firstCycleSeconds { out.append(UInt8(firstCycle & 0xFF)) }
            out.append(UInt8(c.startTemperatureC & 0xFF))
            if let laterTemp = c.laterTemperatureC { out.append(UInt8(laterTemp & 0xFF)) }
            out.append(UInt8(c.changeAtPour & 0xFF))
            appendU16(&out, c.doseTenthsGram)

        case .customGroup:
            guard let g = sequence.customGroup else {
                throw CurveShareError.invalidPayload("Missing customGroup config")
            }
            out.append(UInt8(g.groupRepeatCount & 0xFF))
            out.append(UInt8(g.steps.count & 0xFF))
            for step in g.steps {
                let stepNameBytes = Array(step.stepName.utf8)
                guard !stepNameBytes.isEmpty && stepNameBytes.count <= maxNameBytes else {
                    throw CurveShareError.invalidPayload("Step name UTF-8 size out of range")
                }
                let curveBody = try encodeV1Body(step.curve, includeUuid: false)
                out.append(UInt8(step.repeatCount & 0xFF))
                out.append(UInt8(step.restAfterSeconds & 0xFF))
                appendU16(&out, stepNameBytes.count)
                out.append(contentsOf: stepNameBytes)
                appendU16(&out, curveBody.count)
                out.append(contentsOf: curveBody)
            }
        }
        return try finalizeFrame(out)
    }

    public static func encodeShareUrl(_ document: CustomCurveDocument) throws -> String {
        pagesBaseUrl + (try encodeSingle(document))
    }

    public static func encodeShareUrl(_ sequence: CurveSequenceDocument) throws -> String {
        pagesBaseUrl + (try encodeSequence(sequence))
    }

    public static func encodeDeepLink(_ document: CustomCurveDocument) throws -> String {
        deepLinkPrefix + (try encodeSingle(document))
    }

    public static func encodeDeepLink(_ sequence: CurveSequenceDocument) throws -> String {
        deepLinkPrefix + (try encodeSequence(sequence))
    }

    public static func decodeSingle(_ payload: String) throws -> CustomCurveDocument {
        switch try decodeSharePayload(payload) {
        case .singleCurve(let doc):
            return doc
        case .sequence:
            throw CurveShareError.invalidPayload("Expected single curve payload, got sequence")
        }
    }

    public static func decodeSequence(_ payload: String) throws -> CurveSequenceDocument {
        switch try decodeSharePayload(payload) {
        case .sequence(let seq):
            return seq
        case .singleCurve:
            throw CurveShareError.invalidPayload("Expected sequence payload, got single curve")
        }
    }

    public static func decodeSharePayload(_ payload: String) throws -> DecodedCurveShare {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty && trimmed.count <= maxPayloadChars else {
            throw CurveShareError.invalidPayload("Invalid curve payload length")
        }
        guard trimmed.utf8.allSatisfy(isBase64UrlChar) else {
            throw CurveShareError.invalidPayload("Invalid base64url character in curve payload")
        }
        guard let bytes = decodeBase64UrlStrictNoPadding(trimmed) else {
            throw CurveShareError.invalidPayload("Invalid or non-canonical base64url payload")
        }
        guard bytes.count >= 4 else {
            throw CurveShareError.invalidPayload("Curve payload truncated")
        }
        let limit = bytes.count - 2
        let expectedCrc = UInt16(ByteFrame.u16BE(bytes, at: limit))
        let actualCrc = crc16(bytes, length: limit)
        // Verify CRC-16 before checking version so corrupted payloads never masquerade as future versions.
        guard expectedCrc == actualCrc else {
            throw CurveShareError.checksumMismatch
        }
        let version = Int(bytes[0])
        if version > maxSupportedVersion {
            throw CurveShareError.unsupportedVersion(found: version, maxSupported: maxSupportedVersion)
        }
        switch bytes[0] {
        case versionV1:
            return .singleCurve(try decodeV1Body(bytes, start: 0, end: limit))
        case versionV2:
            return .sequence(try decodeV2Body(bytes, start: 0, end: limit))
        case versionV3:
            return .singleCurve(try decodeV3Body(bytes, start: 0, end: limit))
        default:
            throw CurveShareError.invalidPayload("Unsupported curve share version: \(version)")
        }
    }

    private static let trailingLinkPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "'", "\"",
        "。", "，", "；", "：", "！", "？", "）", "】", "」", "》", "、",
    ]

    private static let embeddedLinkPattern = #"(?:https://boolean93\.github\.io/openhoyi/curve(?:/index\.html|/)?(?:\?[^\s#"')\]}>，。！？、；：）】」》]*)?#(?:(?:c|d)=)?[A-Za-z0-9_-]+|https://boolean93\.github\.io/openhoyi/curve(?:/index\.html|/)?\?(?:[^\s#"')\]}>，。！？、；：）】」》]*&)?(?:d|c)=[A-Za-z0-9_-]+|openhoyi://curve(?:/|\?[^\s#"')\]}>，。！？、；：）】」》]*)?#(?:(?:c|d)=)?[A-Za-z0-9_-]+|openhoyi://curve/?\?(?:[^\s#"')\]}>，。！？、；：）】」》]*&)?(?:d|c)=[A-Za-z0-9_-]+)"#

    private static let markdownCodeFencePattern = #"```(?:json)?\s*(\{[\s\S]*?\})\s*```"#

    public static func stripInvisibleFormatChars(_ raw: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if (0x200B...0x200F).contains(v)
                || (0x202A...0x202E).contains(v)
                || v == 0x2060
                || v == 0xFEFF
                || v == 0x00AD {
                continue
            }
            result.append(scalar)
        }
        return String(result)
    }

    public static func extractPayloadFromLink(_ raw: String) -> String? {
        let text = stripInvisibleFormatChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty && text.utf8.count <= CurveSequenceDocument.maxJsonBytes else { return nil }
        if let exact = extractPayloadFromExactUri(text) {
            return exact
        }
        guard let regex = try? NSRegularExpression(pattern: embeddedLinkPattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var candidates: [String] = []
        for match in regex.matches(in: text, options: [], range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            if let extracted = extractPayloadFromExactUri(String(text[swiftRange])) {
                candidates.append(extracted)
            }
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        for candidate in candidates {
            do {
                _ = try decodeSharePayload(candidate)
                return candidate
            } catch let error as CurveShareError {
                if case .unsupportedVersion = error {
                    return candidate
                }
            } catch {
                continue
            }
        }
        return candidates[0]
    }

    public static func formatShareMessage(
        headerLine: String,
        summaryLine: String,
        brewNote: String?,
        footerLine: String,
        shareUrl: String
    ) -> String {
        var lines: [String] = [headerLine.trimmingCharacters(in: .whitespacesAndNewlines)]
        let trimmedSummary = summaryLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty { lines.append(trimmedSummary) }
        if let note = brewNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            lines.append(note)
        }
        lines.append(footerLine.trimmingCharacters(in: .whitespacesAndNewlines))
        lines.append(shareUrl.trimmingCharacters(in: .whitespacesAndNewlines))
        return lines.joined(separator: "\n")
    }

    public static func decodeAnyImportInput(_ raw: String) throws -> DecodedCurveShare {
        let trimmed = stripInvisibleFormatChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CurveShareError.invalidPayload("Empty curve input")
        }
        if let linkPayload = extractPayloadFromLink(trimmed) {
            return try decodeSharePayload(linkPayload)
        }
        if let decoded = decodeJsonCandidate(trimmed) {
            return decoded
        }
        if let fenceRegex = try? NSRegularExpression(pattern: markdownCodeFencePattern, options: [.caseInsensitive]) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            for match in fenceRegex.matches(in: trimmed, options: [], range: range) {
                guard match.numberOfRanges >= 2,
                      let groupRange = Range(match.range(at: 1), in: trimmed) else {
                    continue
                }
                if let decoded = decodeJsonCandidate(String(trimmed[groupRange])) {
                    return decoded
                }
            }
        }
        if trimmed.range(of: "openhoyi.", options: .caseInsensitive) != nil,
           trimmed.contains("{"),
           trimmed.contains("}"),
           let embedded = extractEmbeddedJsonObject(trimmed),
           let decoded = decodeJsonCandidate(embedded) {
            return decoded
        }
        if let bareCandidate = normalizeExtractedPayload(stripPayloadPrefix(trimmed)) {
            do {
                return try decodeSharePayload(bareCandidate)
            } catch let error as CurveShareError {
                if case .unsupportedVersion = error {
                    throw error
                }
            } catch {
                // Fall through to standard JSON decode error below.
            }
        }
        return .sequence(try CurveSequenceDocument.decode(trimmed))
    }

    private static func decodeJsonCandidate(_ candidate: String) -> DecodedCurveShare? {
        let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.hasPrefix("{"), clean.hasSuffix("}") else { return nil }
        if let single = try? CustomCurveDocument.decode(clean) {
            return .singleCurve(single)
        }
        if let seq = try? CurveSequenceDocument.decode(clean) {
            return .sequence(seq)
        }
        return nil
    }

    private static func extractEmbeddedJsonObject(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              end > start else {
            return nil
        }
        return String(text[start...end])
    }

    private static func trimTrailingLinkPunctuation(_ text: String) -> String {
        var out = text
        while let last = out.last, trailingLinkPunctuation.contains(last) {
            out.removeLast()
        }
        return out
    }

    private static func stripPayloadPrefix(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            trimmed = String(trimmed.dropFirst())
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("c=") || lower.hasPrefix("d=") {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
    }

    private static func normalizeExtractedPayload(_ raw: String) -> String? {
        let cleaned = trimTrailingLinkPunctuation(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleaned.isEmpty,
              cleaned.count <= maxPayloadChars,
              cleaned.utf8.allSatisfy(isBase64UrlChar) else {
            return nil
        }
        return cleaned
    }

    /// CRC-16/CCITT-FALSE (init 0xFFFF, poly 0x1021, non-reflected, xorout 0x0000).
    public static func crc16(_ bytes: [UInt8], length: Int? = nil) -> UInt16 {
        let count = length ?? bytes.count
        var crc: UInt16 = 0xFFFF
        for index in 0..<count {
            crc ^= UInt16(bytes[index]) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = (crc &<< 1) ^ 0x1021
                } else {
                    crc = crc &<< 1
                }
            }
        }
        return crc
    }

    private static func extractPayloadFromExactUri(_ text: String) -> String? {
        let cleaned = trimTrailingLinkPunctuation(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard cleaned.count <= maxPayloadChars + 256,
              !cleaned.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
              let components = URLComponents(string: cleaned),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased() else {
            return nil
        }
        let path = components.path
        let matchesTarget: Bool
        switch scheme {
        case "openhoyi":
            matchesTarget = host == "curve" && (path.isEmpty || path == "/")
        case "https":
            matchesTarget = host == "boolean93.github.io"
                && (path == "/openhoyi/curve" || path == "/openhoyi/curve/" || path == "/openhoyi/curve/index.html")
        default:
            matchesTarget = false
        }
        guard matchesTarget else { return nil }
        if let fragment = components.percentEncodedFragment,
           !fragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return normalizeExtractedPayload(stripPayloadPrefix(fragment))
        }
        guard let query = components.percentEncodedQuery else { return nil }
        for part in query.split(separator: "&") {
            guard let eq = part.firstIndex(of: "="), eq > part.startIndex else { continue }
            let key = String(part[..<eq]).lowercased()
            if key == "d" || key == "c" {
                let rawValue = String(part[part.index(after: eq)...])
                return normalizeExtractedPayload(rawValue)
            }
        }
        return nil
    }

    private static func encodeV1Body(_ document: CustomCurveDocument, includeUuid: Bool) throws -> [UInt8] {
        try document.validate()
        guard !document.isAdvancedMode else {
            throw CurveShareError.invalidPayload("Advanced curves (schema 4) cannot be encoded in v1 body")
        }
        let nameBytes = Array(document.name.utf8)
        guard !nameBytes.isEmpty && nameBytes.count <= maxNameBytes else {
            throw CurveShareError.invalidPayload("Curve name UTF-8 size out of range")
        }
        let schema = document.configuration != nil ? 3 : (document.totalWaterLimitMl != nil ? 2 : 1)
        let modeBits: UInt8
        switch document.controlMode {
        case .pressure: modeBits = 0
        case .flow: modeBits = 1
        case .flowRaw: modeBits = 2
        }
        let hasLimit = document.totalWaterLimitMl != nil
        let flags1: UInt8 = UInt8(schema & 0x03)
            | ((modeBits & 0x03) << 2)
            | (UInt8((document.stages.count - 1) & 0x03) << 4)
            | (hasLimit ? 0x40 : 0)
            | (includeUuid ? 0x80 : 0)

        var out: [UInt8] = []
        out.reserveCapacity(64 + nameBytes.count)
        out.append(versionV1)
        out.append(flags1)
        if includeUuid {
            let uuidText = String(document.id.dropFirst("draft-".count))
            guard let uuid = UUID(uuidString: uuidText) else {
                throw CurveShareError.invalidPayload("Invalid draft UUID")
            }
            let tuple = uuid.uuid
            out.append(contentsOf: [
                tuple.0, tuple.1, tuple.2, tuple.3, tuple.4, tuple.5, tuple.6, tuple.7,
                tuple.8, tuple.9, tuple.10, tuple.11, tuple.12, tuple.13, tuple.14, tuple.15,
            ])
        }
        out.append(UInt8(document.temperatureC & 0xFF))
        appendU16(&out, document.targetHundredthsGram)
        if let limit = document.totalWaterLimitMl {
            appendU16(&out, limit)
        }
        if let config = document.configuration {
            let configFlags: UInt8 = (config.pressureLogic ? 0x01 : 0)
                | (config.variableFlowLogic ? 0x02 : 0)
                | (config.firstSegmentFlowMode ? 0x04 : 0)
            out.append(configFlags)
            out.append(UInt8(config.preinfusionSeconds & 0xFF))
            out.append(UInt8(config.firstDurationSeconds & 0xFF))
            appendU16(&out, Int(UInt16(bitPattern: Int16(config.compensationHundredthsGram))))
        }
        let stagesToWrite = schema == 3 ? document.allStages : document.stages
        for stage in stagesToWrite {
            out.append(UInt8(stage.target & 0xFF))
            appendU16(&out, stage.waterTenthsMl)
        }
        appendU16(&out, nameBytes.count)
        out.append(contentsOf: nameBytes)
        return out
    }

    private static func decodeV1Body(_ bytes: [UInt8], start: Int, end: Int) throws -> CustomCurveDocument {
        let bodyLen = end - start
        guard bodyLen >= 10 else {
            throw CurveShareError.invalidPayload("Curve payload truncated")
        }
        var offset = start
        func need(_ count: Int) throws {
            guard offset + count <= end else {
                throw CurveShareError.invalidPayload("Curve payload truncated")
            }
        }
        func nextU8() throws -> Int {
            try need(1)
            defer { offset += 1 }
            return Int(bytes[offset])
        }
        func nextU16() throws -> Int {
            try need(2)
            defer { offset += 2 }
            return ByteFrame.u16BE(bytes, at: offset)
        }
        func nextI16() throws -> Int {
            Int(Int16(bitPattern: UInt16(try nextU16())))
        }

        let version = try nextU8()
        guard version == Int(versionV1) else {
            throw CurveShareError.invalidPayload("Invalid v1 curve version: \(version)")
        }
        let flags1 = try nextU8()
        let schema = flags1 & 0x03
        guard (1...3).contains(schema) else {
            throw CurveShareError.invalidPayload("Unsupported curve schema: \(schema)")
        }
        let mode: CustomCurveDocument.ControlMode
        switch (flags1 >> 2) & 0x03 {
        case 0: mode = .pressure
        case 1: mode = .flow
        case 2: mode = .flowRaw
        default: throw CurveShareError.invalidPayload("Unsupported control mode")
        }
        let stageCount = ((flags1 >> 4) & 0x03) + 1
        let hasLimit = (flags1 & 0x40) != 0
        let hasUuid = (flags1 & 0x80) != 0

        let id: String
        if hasUuid {
            try need(16)
            let uuid = UUID(uuid: (
                bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3],
                bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7],
                bytes[offset + 8], bytes[offset + 9], bytes[offset + 10], bytes[offset + 11],
                bytes[offset + 12], bytes[offset + 13], bytes[offset + 14], bytes[offset + 15]
            ))
            offset += 16
            id = "draft-\(uuid.uuidString.lowercased())"
        } else {
            var seed = Array("openhoyi-share-v1:".utf8)
            seed.append(contentsOf: bytes[start..<end])
            id = "draft-\(nameUUIDFromBytes(seed))"
        }

        let temperatureC = try nextU8()
        let targetHundredthsGram = try nextU16()
        let totalWaterLimitMl = hasLimit ? try nextU16() : nil
        guard !(schema == 1 && hasLimit) else {
            throw CurveShareError.invalidPayload("Schema 1 cannot carry totalWaterLimitMl")
        }
        guard !(schema == 2 && !hasLimit) else {
            throw CurveShareError.invalidPayload("Schema 2 requires totalWaterLimitMl")
        }

        let configHeader: (Bool, Bool, Bool, Int, Int, Int)?
        if schema == 3 {
            let configFlags = try nextU8()
            guard (configFlags & 0xF8) == 0 else {
                throw CurveShareError.invalidPayload("Unknown configuration flag bits")
            }
            let preinfusion = try nextU8()
            let firstDuration = try nextU8()
            let compensation = try nextI16()
            configHeader = (
                (configFlags & 0x01) != 0,
                (configFlags & 0x02) != 0,
                (configFlags & 0x04) != 0,
                preinfusion,
                firstDuration,
                compensation
            )
        } else {
            configHeader = nil
        }

        let stageTotal = schema == 3 ? 4 : stageCount
        var rawStages: [CustomCurveDocument.Stage] = []
        rawStages.reserveCapacity(stageTotal)
        for _ in 0..<stageTotal {
            let target = try nextU8()
            let water = try nextU16()
            rawStages.append(.init(target: target, waterTenthsMl: water))
        }
        let activeStages = Array(rawStages.prefix(stageCount))
        let configuration = configHeader.map { header in
            CustomCurveDocument.Configuration(
                pressureLogic: header.0,
                variableFlowLogic: header.1,
                firstSegmentFlowMode: header.2,
                preinfusionSeconds: header.3,
                firstDurationSeconds: header.4,
                compensationHundredthsGram: header.5,
                inactiveStages: Array(rawStages.dropFirst(stageCount))
            )
        }

        let nameLen = try nextU16()
        guard (1...maxNameBytes).contains(nameLen) else {
            throw CurveShareError.invalidPayload("Invalid curve name length")
        }
        try need(nameLen)
        guard let name = String(bytes: bytes[offset..<(offset + nameLen)], encoding: .utf8) else {
            throw CurveShareError.invalidPayload("Invalid UTF-8 in curve name")
        }
        offset += nameLen
        guard offset == end else {
            throw CurveShareError.invalidPayload("Unexpected trailing bytes in curve payload")
        }

        let doc = CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: temperatureC,
            targetHundredthsGram: targetHundredthsGram,
            controlMode: mode,
            stages: activeStages,
            totalWaterLimitMl: totalWaterLimitMl,
            configuration: configuration
        )
        try doc.validate()
        return doc
    }

    private static func decodeV2Body(_ bytes: [UInt8], start: Int, end: Int) throws -> CurveSequenceDocument {
        let bodyLen = end - start
        guard bodyLen >= 10 else {
            throw CurveShareError.invalidPayload("Sequence payload truncated")
        }
        var offset = start
        func need(_ count: Int) throws {
            guard offset + count <= end else {
                throw CurveShareError.invalidPayload("Sequence payload truncated")
            }
        }
        func nextU8() throws -> Int {
            try need(1)
            defer { offset += 1 }
            return Int(bytes[offset])
        }
        func nextU16() throws -> Int {
            try need(2)
            defer { offset += 2 }
            return ByteFrame.u16BE(bytes, at: offset)
        }

        let version = try nextU8()
        guard version == Int(versionV2) else {
            throw CurveShareError.invalidPayload("Invalid v2 sequence version: \(version)")
        }
        let seqFlags = try nextU8()
        guard (seqFlags & 0xFE) == 0 else {
            throw CurveShareError.invalidPayload("Unknown sequence flag bits")
        }
        let mode: CurveSequenceDocument.Mode = (seqFlags & 0x01) == 0 ? .autoPour : .customGroup
        let targetHundredthsGram = try nextU16()
        let nameLen = try nextU16()
        guard (1...maxNameBytes).contains(nameLen) else {
            throw CurveShareError.invalidPayload("Invalid sequence name length")
        }
        try need(nameLen)
        guard let name = String(bytes: bytes[offset..<(offset + nameLen)], encoding: .utf8) else {
            throw CurveShareError.invalidPayload("Invalid UTF-8 in sequence name")
        }
        offset += nameLen

        var seed = Array("openhoyi-share-v2:".utf8)
        seed.append(contentsOf: bytes[start..<end])
        let id = "seq-\(nameUUIDFromBytes(seed))"

        let doc: CurveSequenceDocument
        switch mode {
        case .autoPour:
            let apFlags = try nextU8()
            guard (apFlags & 0xF8) == 0 else {
                throw CurveShareError.invalidPayload("Unknown auto-pour flag bits")
            }
            let pours = try nextU8()
            let waterPerPourMl = try nextU8()
            let firstPourMl = (apFlags & 0x01) != 0 ? try nextU8() : nil
            let flowTenths = try nextU8()
            let cycleEvery = try nextU8()
            let firstCycle = (apFlags & 0x02) != 0 ? try nextU8() : nil
            let startTemp = try nextU8()
            let laterTemp = (apFlags & 0x04) != 0 ? try nextU8() : nil
            let changeAtPour = try nextU8()
            let doseTenths = try nextU16()
            doc = CurveSequenceDocument(
                id: id,
                name: name,
                targetHundredthsGram: targetHundredthsGram,
                mode: .autoPour,
                autoPour: .init(
                    pours: pours,
                    waterPerPourMl: waterPerPourMl,
                    firstPourMl: firstPourMl,
                    flowTenthsMlPerSecond: flowTenths,
                    cycleEverySeconds: cycleEvery,
                    firstCycleSeconds: firstCycle,
                    startTemperatureC: startTemp,
                    laterTemperatureC: laterTemp,
                    changeAtPour: changeAtPour,
                    doseTenthsGram: doseTenths
                )
            )
        case .customGroup:
            let groupRepeatCount = try nextU8()
            let stepCount = try nextU8()
            guard (1...CurveSequenceDocument.maxGroupSteps).contains(stepCount) else {
                throw CurveShareError.invalidPayload("Sequence step count out of range")
            }
            var steps: [CurveSequenceDocument.GroupStep] = []
            steps.reserveCapacity(stepCount)
            for _ in 0..<stepCount {
                let repeatCount = try nextU8()
                let restAfter = try nextU8()
                let stepNameLen = try nextU16()
                guard (1...maxNameBytes).contains(stepNameLen) else {
                    throw CurveShareError.invalidPayload("Invalid step name length")
                }
                try need(stepNameLen)
                guard let stepName = String(bytes: bytes[offset..<(offset + stepNameLen)], encoding: .utf8) else {
                    throw CurveShareError.invalidPayload("Invalid UTF-8 in step name")
                }
                offset += stepNameLen
                let curveBodyLen = try nextU16()
                guard curveBodyLen >= 10 else {
                    throw CurveShareError.invalidPayload("Invalid embedded curve length")
                }
                try need(curveBodyLen)
                let curve = try decodeV1Body(bytes, start: offset, end: offset + curveBodyLen)
                offset += curveBodyLen
                steps.append(.init(
                    sourceCurveId: nil,
                    stepName: stepName,
                    curve: curve,
                    repeatCount: repeatCount,
                    restAfterSeconds: restAfter
                ))
            }
            doc = CurveSequenceDocument(
                id: id,
                name: name,
                targetHundredthsGram: targetHundredthsGram,
                mode: .customGroup,
                customGroup: .init(steps: steps, groupRepeatCount: groupRepeatCount)
            )
        }
        guard offset == end else {
            throw CurveShareError.invalidPayload("Unexpected trailing bytes in sequence payload")
        }
        try doc.validate()
        return doc
    }

    private static func encodeV3Body(_ document: CustomCurveDocument, includeUuid: Bool) throws -> [UInt8] {
        try document.validate()
        guard let advanced = document.advancedProfile else {
            throw CurveShareError.invalidPayload("v3 share payload requires advancedProfile")
        }
        let nameBytes = Array(document.name.utf8)
        guard !nameBytes.isEmpty && nameBytes.count <= maxNameBytes else {
            throw CurveShareError.invalidPayload("Curve name UTF-8 size out of range")
        }
        let canEmbedUuid = includeUuid && document.id.hasPrefix("draft-")
        let categoryIdx = document.category.flatMap { v3Categories.firstIndex(of: $0) }
        let flags: UInt8 = (canEmbedUuid ? 0x01 : 0) | (categoryIdx != nil ? 0x02 : 0)

        var out: [UInt8] = []
        out.reserveCapacity(96 + nameBytes.count + advanced.stages.count * 16)
        out.append(versionV3)
        out.append(flags)
        if canEmbedUuid {
            let uuidText = String(document.id.dropFirst("draft-".count))
            guard let uuid = UUID(uuidString: uuidText) else {
                throw CurveShareError.invalidPayload("Invalid draft UUID")
            }
            let tuple = uuid.uuid
            out.append(contentsOf: [
                tuple.0, tuple.1, tuple.2, tuple.3, tuple.4, tuple.5, tuple.6, tuple.7,
                tuple.8, tuple.9, tuple.10, tuple.11, tuple.12, tuple.13, tuple.14, tuple.15,
            ])
        }
        out.append(UInt8(document.temperatureC & 0xFF))
        appendU16(&out, document.targetHundredthsGram)
        appendU16(&out, Int(UInt16(bitPattern: Int16(advanced.compensationHundredthsGram))))
        if let categoryIdx {
            out.append(UInt8(categoryIdx & 0xFF))
        }
        out.append(UInt8(advanced.stages.count & 0xFF))
        for st in advanced.stages {
            let stNameBytes = Array(st.name.utf8)
            guard stNameBytes.count <= 120 else {
                throw CurveShareError.invalidPayload("Stage name UTF-8 size out of range")
            }
            let packed: UInt8 = UInt8(st.action.code & 0x07)
                | UInt8((st.exitType.code & 0x07) << 3)
                | (st.safetyTimeoutSeconds != nil ? 0x40 : 0)
                | (st.safetyWaterMl != nil ? 0x80 : 0)
            out.append(packed)
            out.append(UInt8(st.targetTenths & 0xFF))
            appendU16(&out, st.exitValue)
            if let safetyTimeout = st.safetyTimeoutSeconds {
                out.append(UInt8(safetyTimeout & 0xFF))
            }
            if let safetyWater = st.safetyWaterMl {
                appendU16(&out, safetyWater)
            }
            out.append(UInt8(stNameBytes.count & 0xFF))
            out.append(contentsOf: stNameBytes)
        }
        appendU16(&out, nameBytes.count)
        out.append(contentsOf: nameBytes)
        return out
    }

    private static func decodeV3Body(_ bytes: [UInt8], start: Int, end: Int) throws -> CustomCurveDocument {
        let bodyLen = end - start
        guard bodyLen >= 10 else {
            throw CurveShareError.invalidPayload("Advanced curve payload truncated")
        }
        var offset = start
        func need(_ count: Int) throws {
            guard offset + count <= end else {
                throw CurveShareError.invalidPayload("Advanced curve payload truncated")
            }
        }
        func nextU8() throws -> Int {
            try need(1)
            defer { offset += 1 }
            return Int(bytes[offset])
        }
        func nextU16() throws -> Int {
            try need(2)
            defer { offset += 2 }
            return ByteFrame.u16BE(bytes, at: offset)
        }
        func nextI16() throws -> Int {
            Int(Int16(bitPattern: UInt16(try nextU16())))
        }

        let version = try nextU8()
        guard version == Int(versionV3) else {
            throw CurveShareError.invalidPayload("Invalid v3 curve version: \(version)")
        }
        let flags = try nextU8()
        guard (flags & 0xFC) == 0 else {
            throw CurveShareError.invalidPayload("Unknown v3 curve flag bits")
        }
        let hasUuid = (flags & 0x01) != 0
        let hasCategory = (flags & 0x02) != 0

        let id: String
        if hasUuid {
            try need(16)
            let uuid = UUID(uuid: (
                bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3],
                bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7],
                bytes[offset + 8], bytes[offset + 9], bytes[offset + 10], bytes[offset + 11],
                bytes[offset + 12], bytes[offset + 13], bytes[offset + 14], bytes[offset + 15]
            ))
            offset += 16
            id = "draft-\(uuid.uuidString.lowercased())"
        } else {
            var seed = Array("openhoyi-share-v3:".utf8)
            seed.append(contentsOf: bytes[start..<end])
            id = "draft-\(nameUUIDFromBytes(seed))"
        }

        let temperatureC = try nextU8()
        let targetHundredthsGram = try nextU16()
        let compensation = try nextI16()
        let category: String?
        if hasCategory {
            let idx = try nextU8()
            guard v3Categories.indices.contains(idx) else {
                throw CurveShareError.invalidPayload("Invalid v3 category index")
            }
            category = v3Categories[idx]
        } else {
            category = nil
        }

        let stageCount = try nextU8()
        guard (1...AdvancedCurveProfile.maxStages).contains(stageCount) else {
            throw CurveShareError.invalidPayload("Advanced stage count out of range")
        }
        var stages: [AdvancedCurveProfile.Stage] = []
        stages.reserveCapacity(stageCount)
        for _ in 0..<stageCount {
            let packed = try nextU8()
            let action = try AdvancedCurveProfile.StageAction.fromCode(packed & 0x07)
            let exitType = try AdvancedCurveProfile.ExitConditionType.fromCode((packed >> 3) & 0x07)
            let hasTimeout = (packed & 0x40) != 0
            let hasWater = (packed & 0x80) != 0
            let targetTenths = try nextU8()
            let exitValue = try nextU16()
            let safetyTimeout = hasTimeout ? try nextU8() : nil
            let safetyWater = hasWater ? try nextU16() : nil
            let stNameLen = try nextU8()
            guard stNameLen <= 120 else {
                throw CurveShareError.invalidPayload("Invalid stage name length")
            }
            try need(stNameLen)
            let stName: String
            if stNameLen == 0 {
                stName = ""
            } else {
                guard let decoded = String(bytes: bytes[offset..<(offset + stNameLen)], encoding: .utf8) else {
                    throw CurveShareError.invalidPayload("Invalid UTF-8 in stage name")
                }
                stName = decoded
            }
            offset += stNameLen
            stages.append(AdvancedCurveProfile.Stage(
                name: stName,
                action: action,
                targetTenths: targetTenths,
                exitType: exitType,
                exitValue: exitValue,
                safetyTimeoutSeconds: safetyTimeout,
                safetyWaterMl: safetyWater
            ))
        }

        let nameLen = try nextU16()
        guard (1...maxNameBytes).contains(nameLen) else {
            throw CurveShareError.invalidPayload("Invalid curve name length")
        }
        try need(nameLen)
        guard let name = String(bytes: bytes[offset..<(offset + nameLen)], encoding: .utf8) else {
            throw CurveShareError.invalidPayload("Invalid UTF-8 in curve name")
        }
        offset += nameLen
        guard offset == end else {
            throw CurveShareError.invalidPayload("Unexpected trailing bytes in v3 curve payload")
        }

        let advanced = AdvancedCurveProfile(stages: stages, compensationHundredthsGram: compensation)
        try advanced.validate()
        let doc = CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: temperatureC,
            targetHundredthsGram: targetHundredthsGram,
            controlMode: (advanced.hasFlow && !advanced.hasPressure) ? .flow : .pressure,
            stages: advanced.legacySummaryStages(),
            totalWaterLimitMl: advanced.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: category,
            advancedProfile: advanced
        )
        try doc.validate()
        return doc
    }

    private static func finalizeFrame(_ body: [UInt8]) throws -> String {
        var frame = body
        let crc = crc16(body)
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(UInt8(crc & 0xFF))
        let encoded = encodeBase64UrlNoPadding(frame)
        guard encoded.count <= maxPayloadChars else {
            throw CurveShareError.invalidPayload("Encoded share payload exceeds QR limit")
        }
        return encoded
    }

    internal static func encodeBase64UrlNoPadding(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    internal static func decodeBase64UrlStrictNoPadding(_ text: String) -> [UInt8]? {
        guard !text.isEmpty, text.utf8.allSatisfy(isBase64UrlChar), text.count % 4 != 1 else {
            return nil
        }
        var standard = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder != 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: standard) else { return nil }
        let bytes = Array(data)
        return encodeBase64UrlNoPadding(bytes) == text ? bytes : nil
    }

    private static func isBase64UrlChar(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte)
            || (0x61...0x7A).contains(byte)
            || (0x30...0x39).contains(byte)
            || byte == 0x2D // '-'
            || byte == 0x5F // '_'
    }

    private static func appendU16(_ out: inout [UInt8], _ value: Int) {
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8(value & 0xFF))
    }

    private static func nameUUIDFromBytes(_ seed: [UInt8]) -> String {
        var hash = Array(Insecure.MD5.hash(data: seed))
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
}

// MARK: - Internal Helpers

private func splitReaderLines(_ text: String) -> [String] {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
        line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
    }
    if lines.last == "" { lines.removeLast() }
    return lines
}

private func decodeBase64UrlAllowPadding(_ text: String) -> [UInt8]? {
    var standard = text
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let remainder = standard.count % 4
    if remainder == 1 { return nil }
    if remainder != 0 {
        standard.append(String(repeating: "=", count: 4 - remainder))
    }
    guard let data = Data(base64Encoded: standard) else { return nil }
    return Array(data)
}

private func isCanonicalUUID(_ text: String) -> Bool {
    guard text.count == 36, let parsed = UUID(uuidString: text) else { return false }
    return parsed.uuidString.lowercased() == text
}

internal enum CurveJSON {
    static func parseObject(_ raw: String) throws -> [String: Any] {
        guard let data = raw.data(using: .utf8) else {
            throw CurveShareError.invalidPayload("Invalid UTF-8 JSON")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw CurveShareError.invalidPayload("Invalid JSON syntax")
        }
        guard let object = parsed as? [String: Any] else {
            throw CurveShareError.invalidPayload("Expected JSON object")
        }
        return object
    }

    static func requireKeys(_ dict: [String: Any], _ expected: Set<String>) throws {
        guard Set(dict.keys) == expected else {
            throw CurveShareError.invalidPayload("Unexpected JSON keys")
        }
    }

    static func string(_ dict: [String: Any], _ key: String) throws -> String {
        guard let value = dict[key] as? String else {
            throw CurveShareError.invalidPayload("Expected string for key \(key)")
        }
        return value
    }

    static func bool(_ dict: [String: Any], _ key: String) throws -> Bool {
        guard let number = dict[key] as? NSNumber, isBoolean(number) else {
            throw CurveShareError.invalidPayload("Expected boolean for key \(key)")
        }
        return number.boolValue
    }

    static func int(_ dict: [String: Any], _ key: String) throws -> Int {
        guard let number = dict[key] as? NSNumber, !isBoolean(number) else {
            throw CurveShareError.invalidPayload("Expected integer for key \(key)")
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite,
              doubleValue.rounded(.towardZero) == doubleValue,
              doubleValue >= Double(Int32.min),
              doubleValue <= Double(Int32.max) else {
            throw CurveShareError.invalidPayload("Integer out of Int32 range for key \(key)")
        }
        return Int(doubleValue)
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(CoreFoundation)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return type(of: number) == type(of: NSNumber(value: true))
        #endif
    }
}
