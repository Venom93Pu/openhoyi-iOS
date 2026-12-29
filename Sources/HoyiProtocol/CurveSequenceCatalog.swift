import CryptoKit
import Foundation

/// Read-only catalog of the exact 10 built-in pour-over sequence presets matching Android `CurveSequenceCatalog`:
/// 5 parametric `AUTO_POUR` presets and 5 xBloom `CUSTOM_GROUP` presets with deterministic UUIDv3 step IDs.
public enum CurveSequenceCatalog {
    public struct PourSpec: Equatable, Sendable {
        public let label: String
        public let volumeMl: Int
        public let temperatureC: Int
        public let flowTenthsMlPerSecond: Int
        public let restAfterSeconds: Int

        public init(
            label: String,
            volumeMl: Int,
            temperatureC: Int,
            flowTenthsMlPerSecond: Int,
            restAfterSeconds: Int
        ) {
            self.label = label
            self.volumeMl = volumeMl
            self.temperatureC = temperatureC
            self.flowTenthsMlPerSecond = flowTenthsMlPerSecond
            self.restAfterSeconds = restAfterSeconds
        }
    }

    public enum Preset: String, CaseIterable, Equatable, Sendable {
        case lightFive = "seq-preset-light-five-pour"
        case hybridTempDrop = "seq-preset-hybrid-temp-drop"
        case kasuyaTenPour = "seq-preset-kasuya-ten-pour"
        case darkGentle = "seq-preset-dark-four-pour"
        case fastThree = "seq-preset-fast-three-pour"

        public var id: String { rawValue }

        public var name: String {
            switch self {
            case .lightFive: return "浅烘五段自动手冲"
            case .hybridTempDrop: return "变温四六法自动手冲"
            case .kasuyaTenPour: return "粕谷哲十段萃自动手冲"
            case .darkGentle: return "深烘柔和四段手冲"
            case .fastThree: return "日常三段快冲手冲"
            }
        }

        public var shortLabel: String {
            switch self {
            case .lightFive: return "浅烘五段"
            case .hybridTempDrop: return "变温四六"
            case .kasuyaTenPour: return "粕谷哲十段萃"
            case .darkGentle: return "深烘柔和"
            case .fastThree: return "三段快冲"
            }
        }

        public var preparationNote: String? {
            switch self {
            case .kasuyaTenPour:
                return "粕谷哲十段萃要点：需使用极粗研磨（参考 C40 40–45 格，接近法压粗度）与高流速滤杯（如 V60 NEO / V60），避免积水过萃；末段注完后自然滴滤至约 3:10–3:30，适合浅/中浅烘豆拉满甜感与醇厚度。"
            case .lightFive, .hybridTempDrop, .darkGentle, .fastThree:
                return nil
            }
        }

        public var config: CurveSequenceDocument.AutoPourConfig {
            switch self {
            case .lightFive:
                return .init(
                    pours: 5,
                    waterPerPourMl: 45,
                    firstPourMl: nil,
                    flowTenthsMlPerSecond: 40,
                    cycleEverySeconds: 30,
                    firstCycleSeconds: nil,
                    startTemperatureC: 93,
                    laterTemperatureC: nil,
                    changeAtPour: 3,
                    doseTenthsGram: 150
                )
            case .hybridTempDrop:
                return .init(
                    pours: 5,
                    waterPerPourMl: 45,
                    firstPourMl: 50,
                    flowTenthsMlPerSecond: 40,
                    cycleEverySeconds: 30,
                    firstCycleSeconds: 35,
                    startTemperatureC: 96,
                    laterTemperatureC: 90,
                    changeAtPour: 3,
                    doseTenthsGram: 150
                )
            case .kasuyaTenPour:
                return .init(
                    pours: 10,
                    waterPerPourMl: 30,
                    firstPourMl: nil,
                    flowTenthsMlPerSecond: 50,
                    cycleEverySeconds: 15,
                    firstCycleSeconds: 30,
                    startTemperatureC: 95,
                    laterTemperatureC: nil,
                    changeAtPour: 3,
                    doseTenthsGram: 200
                )
            case .darkGentle:
                return .init(
                    pours: 4,
                    waterPerPourMl: 50,
                    firstPourMl: 40,
                    flowTenthsMlPerSecond: 30,
                    cycleEverySeconds: 30,
                    firstCycleSeconds: 35,
                    startTemperatureC: 88,
                    laterTemperatureC: nil,
                    changeAtPour: 3,
                    doseTenthsGram: 150
                )
            case .fastThree:
                return .init(
                    pours: 3,
                    waterPerPourMl: 75,
                    firstPourMl: 60,
                    flowTenthsMlPerSecond: 50,
                    cycleEverySeconds: 25,
                    firstCycleSeconds: 30,
                    startTemperatureC: 92,
                    laterTemperatureC: nil,
                    changeAtPour: 2,
                    doseTenthsGram: 140
                )
            }
        }

        public var document: CurveSequenceDocument {
            CurveSequenceDocument(
                id: id,
                name: name,
                targetHundredthsGram: 0,
                mode: .autoPour,
                autoPour: config
            )
        }
    }

    public enum XBloomPreset: String, CaseIterable, Equatable, Sendable {
        case lightRoast = "seq-preset-xbloom-light-roast"
        case mediumRoast = "seq-preset-xbloom-medium-roast"
        case darkRoast = "seq-preset-xbloom-dark-roast"
        case omniDripper = "seq-preset-xbloom-omni-dripper"
        case icedBrew = "seq-preset-xbloom-iced-brew"

        public var id: String { rawValue }

        public var name: String {
            switch self {
            case .lightRoast: return "xBloom Light Roast 浅烘"
            case .mediumRoast: return "xBloom Medium Roast 中烘"
            case .darkRoast: return "xBloom Dark Roast 深烘"
            case .omniDripper: return "xBloom Omni 通用手冲"
            case .icedBrew: return "xBloom Iced Brew 冰手冲"
            }
        }

        public var doseTenthsGram: Int { 150 }

        public var brewNote: String {
            switch self {
            case .lightRoast:
                return "参考 xBloom Light Roast 通用预设：15.0 g 粉（1:16），xBloom 参考研磨 63 格（120 RPM）；HOYI 以固定分水网执行，无画圈/摇晃。"
            case .mediumRoast:
                return "参考 xBloom Medium Roast 通用预设：15.0 g 粉（1:16），xBloom 参考研磨 65 格（120 RPM）；后段平缓降温减少苦涩，HOYI 以固定分水网执行。"
            case .darkRoast:
                return "参考 xBloom Dark Roast 通用预设：15.0 g 粉（1:16），xBloom 参考研磨 68 格（120 RPM）；88–90 °C 柔和萃取，HOYI 以固定分水网执行。"
            case .omniDripper:
                return "参考 xBloom Brew on Omni Dripper 通用模板：15.0 g 粉（1:17），xBloom 参考研磨 62 格（120 RPM）；全程 93 °C 恒温适合平底或通用滤杯。"
            case .icedBrew:
                return "参考 xBloom Iced Brew 通用模板：15.0 g 粉（xBloom 参考研磨 52 格，偏细），热注水 210 mL，请提前在下壶放入约 70–90 g 冰块急冷。"
            }
        }

        public var pours: [PourSpec] {
            switch self {
            case .lightRoast:
                return [
                    PourSpec(label: "Bloom", volumeMl: 50, temperatureC: 93, flowTenthsMlPerSecond: 30, restAfterSeconds: 11),
                    PourSpec(label: "Pour 1", volumeMl: 65, temperatureC: 95, flowTenthsMlPerSecond: 35, restAfterSeconds: 10),
                    PourSpec(label: "Pour 2", volumeMl: 65, temperatureC: 94, flowTenthsMlPerSecond: 35, restAfterSeconds: 8),
                    PourSpec(label: "Pour 3", volumeMl: 60, temperatureC: 93, flowTenthsMlPerSecond: 35, restAfterSeconds: 5),
                ]
            case .mediumRoast:
                return [
                    PourSpec(label: "Bloom", volumeMl: 50, temperatureC: 92, flowTenthsMlPerSecond: 30, restAfterSeconds: 11),
                    PourSpec(label: "Pour 1", volumeMl: 70, temperatureC: 91, flowTenthsMlPerSecond: 35, restAfterSeconds: 11),
                    PourSpec(label: "Pour 2", volumeMl: 65, temperatureC: 90, flowTenthsMlPerSecond: 35, restAfterSeconds: 11),
                    PourSpec(label: "Pour 3", volumeMl: 55, temperatureC: 90, flowTenthsMlPerSecond: 35, restAfterSeconds: 6),
                ]
            case .darkRoast:
                return [
                    PourSpec(label: "Bloom", volumeMl: 40, temperatureC: 88, flowTenthsMlPerSecond: 30, restAfterSeconds: 12),
                    PourSpec(label: "Pour 1", volumeMl: 90, temperatureC: 90, flowTenthsMlPerSecond: 35, restAfterSeconds: 12),
                    PourSpec(label: "Pour 2", volumeMl: 60, temperatureC: 88, flowTenthsMlPerSecond: 35, restAfterSeconds: 11),
                    PourSpec(label: "Pour 3", volumeMl: 50, temperatureC: 88, flowTenthsMlPerSecond: 35, restAfterSeconds: 5),
                ]
            case .omniDripper:
                return [
                    PourSpec(label: "Bloom", volumeMl: 50, temperatureC: 93, flowTenthsMlPerSecond: 30, restAfterSeconds: 15),
                    PourSpec(label: "Pour 1", volumeMl: 80, temperatureC: 93, flowTenthsMlPerSecond: 35, restAfterSeconds: 12),
                    PourSpec(label: "Pour 2", volumeMl: 65, temperatureC: 93, flowTenthsMlPerSecond: 35, restAfterSeconds: 8),
                    PourSpec(label: "Pour 3", volumeMl: 60, temperatureC: 93, flowTenthsMlPerSecond: 35, restAfterSeconds: 5),
                ]
            case .icedBrew:
                return [
                    PourSpec(label: "Bloom", volumeMl: 50, temperatureC: 92, flowTenthsMlPerSecond: 30, restAfterSeconds: 12),
                    PourSpec(label: "Pour 1", volumeMl: 50, temperatureC: 92, flowTenthsMlPerSecond: 35, restAfterSeconds: 12),
                    PourSpec(label: "Pour 2", volumeMl: 50, temperatureC: 92, flowTenthsMlPerSecond: 35, restAfterSeconds: 7),
                    PourSpec(label: "Pour 3", volumeMl: 60, temperatureC: 92, flowTenthsMlPerSecond: 35, restAfterSeconds: 5),
                ]
            }
        }

        public var document: CurveSequenceDocument {
            let steps = pours.enumerated().map { index, spec -> CurveSequenceDocument.GroupStep in
                let firstHalfMl = max(1, spec.volumeMl / 2)
                let secondHalfMl = max(1, spec.volumeMl - firstHalfMl)
                let stepId = "draft-\(CurveSequenceCatalog.uuidV3(seed: "\(id)-pour-\(index)"))"
                let stepCurve = CustomCurveDocument(
                    id: stepId,
                    name: "\(name) #\(index + 1)",
                    temperatureC: spec.temperatureC,
                    targetHundredthsGram: 0,
                    controlMode: .flow,
                    stages: [
                        CustomCurveDocument.Stage(target: spec.flowTenthsMlPerSecond, waterTenthsMl: firstHalfMl * 10),
                        CustomCurveDocument.Stage(target: spec.flowTenthsMlPerSecond, waterTenthsMl: secondHalfMl * 10),
                    ],
                    totalWaterLimitMl: spec.volumeMl,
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
                return CurveSequenceDocument.GroupStep(
                    sourceCurveId: nil,
                    stepName: "\(spec.label) (\(spec.volumeMl) mL)",
                    curve: stepCurve,
                    repeatCount: 1,
                    restAfterSeconds: min(180, max(CurveSequenceDocument.minSettleSeconds, spec.restAfterSeconds))
                )
            }
            return CurveSequenceDocument(
                id: id,
                name: name,
                targetHundredthsGram: 0,
                mode: .customGroup,
                customGroup: CurveSequenceDocument.CustomGroupConfig(steps: steps, groupRepeatCount: 1),
                doseTenthsGram: doseTenthsGram,
                brewNote: brewNote
            )
        }
    }

    public static let autoPourPresets: [CurveSequenceDocument] = Preset.allCases.map(\.document)
    public static let xBloomPresets: [CurveSequenceDocument] = XBloomPreset.allCases.map(\.document)
    public static let allPresets: [CurveSequenceDocument] = autoPourPresets + xBloomPresets

    public static func find(id: String) -> CurveSequenceDocument? {
        allPresets.first { $0.id == id }
    }

    public static func preparationNote(for document: CurveSequenceDocument) -> String? {
        if let byId = Preset.allCases.first(where: { $0.id == document.id })?.preparationNote {
            return byId
        }
        if let auto = document.autoPour,
           let matched = Preset.allCases.first(where: { $0.config == auto }) {
            return matched.preparationNote
        }
        return nil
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
}
