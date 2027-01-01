import Foundation

/// Advanced mode (weight-first / `0x02` hot-switch) multi-stage profile supporting 1–20 stages,
/// per-stage independent pressure/flow/bloom control, and cumulative weight/time/water exits.
///
/// Always App-only: cannot be written to physical machine lever EEPROM (`0x08`).
public struct AdvancedCurveProfile: Equatable, Hashable, Sendable {
    public enum StageAction: String, CaseIterable, Equatable, Hashable, Sendable {
        case pressureConstant = "pressure_constant"
        case pressureFollow = "pressure_follow"
        case flow = "flow"
        case bloom = "bloom"

        public var wireKey: String { rawValue }

        public var code: Int {
            switch self {
            case .pressureConstant: return 0
            case .pressureFollow: return 1
            case .flow: return 2
            case .bloom: return 3
            }
        }

        /// Canonical uppercase token used in `CustomCurveFingerprint` (matches upstream enum `.name`).
        public var fingerprintName: String {
            switch self {
            case .pressureConstant: return "PRESSURE_CONSTANT"
            case .pressureFollow: return "PRESSURE_FOLLOW"
            case .flow: return "FLOW"
            case .bloom: return "BLOOM"
            }
        }

        public var isPressure: Bool { self == .pressureConstant || self == .pressureFollow }
        public var isFlow: Bool { self == .flow }
        public var isBloom: Bool { self == .bloom }

        public func toHotSwitchMode() -> HotSwitchStageMode {
            switch self {
            case .pressureConstant: return .pressureConstant
            case .pressureFollow: return .pressureFollow
            case .flow: return .flow
            case .bloom: return .bloom
            }
        }

        public static func fromWire(_ key: String) throws -> StageAction {
            guard let match = StageAction(rawValue: key) else {
                throw CurveShareError.invalidPayload("Unknown stage action: \(key)")
            }
            return match
        }

        public static func fromCode(_ code: Int) throws -> StageAction {
            switch code {
            case 0: return .pressureConstant
            case 1: return .pressureFollow
            case 2: return .flow
            case 3: return .bloom
            default: throw CurveShareError.invalidPayload("Unknown stage action code: \(code)")
            }
        }
    }

    public enum ExitConditionType: String, CaseIterable, Equatable, Hashable, Sendable {
        case weight = "weight"
        case time = "time"
        case water = "water"

        public var wireKey: String { rawValue }

        public var code: Int {
            switch self {
            case .weight: return 0
            case .time: return 1
            case .water: return 2
            }
        }

        /// Canonical uppercase token used in `CustomCurveFingerprint` (matches upstream enum `.name`).
        public var fingerprintName: String {
            switch self {
            case .weight: return "WEIGHT"
            case .time: return "TIME"
            case .water: return "WATER"
            }
        }

        public static func fromWire(_ key: String) throws -> ExitConditionType {
            guard let match = ExitConditionType(rawValue: key) else {
                throw CurveShareError.invalidPayload("Unknown exit condition: \(key)")
            }
            return match
        }

        public static func fromCode(_ code: Int) throws -> ExitConditionType {
            switch code {
            case 0: return .weight
            case 1: return .time
            case 2: return .water
            default: throw CurveShareError.invalidPayload("Unknown exit condition code: \(code)")
            }
        }
    }

    public struct Stage: Equatable, Hashable, Sendable {
        public var name: String
        public var action: StageAction
        /// Tenths of bar (`10...120`) for pressure, tenths of mL/s (`10...100`) for flow, `0` for bloom.
        public var targetTenths: Int
        public var exitType: ExitConditionType
        /// - `.weight`: cumulative beverage weight in hundredths of gram (`50...20000`, step 10).
        /// - `.time`: stage duration in seconds (`1...120`).
        /// - `.water`: stage water volume in tenths of mL (`50...3000`, step 10).
        public var exitValue: Int
        /// Optional explicit timeout override in seconds (`5...180`); `nil` uses silent auto guard.
        public var safetyTimeoutSeconds: Int?
        /// Optional explicit per-stage safety water override in mL (`10...300`); `nil` uses silent auto guard.
        public var safetyWaterMl: Int?

        public init(
            name: String = "",
            action: StageAction,
            targetTenths: Int,
            exitType: ExitConditionType,
            exitValue: Int,
            safetyTimeoutSeconds: Int? = nil,
            safetyWaterMl: Int? = nil
        ) {
            self.name = name
            self.action = action
            self.targetTenths = targetTenths
            self.exitType = exitType
            self.exitValue = exitValue
            self.safetyTimeoutSeconds = safetyTimeoutSeconds
            self.safetyWaterMl = safetyWaterMl
        }

        public var isFirstDropWeight: Bool {
            exitType == .weight && exitValue <= AdvancedCurveProfile.firstDropMaxHundredthsGram
        }

        public func validate() throws {
            guard name.utf16.count <= AdvancedCurveProfile.maxStageNameLength else {
                throw CurveShareError.invalidPayload("Stage name exceeds \(AdvancedCurveProfile.maxStageNameLength) chars")
            }
            switch action {
            case .pressureConstant, .pressureFollow:
                guard (10...120).contains(targetTenths) else {
                    throw CurveShareError.invalidPayload("Pressure target \(targetTenths) outside 10..120")
                }
            case .flow:
                guard (10...100).contains(targetTenths) else {
                    throw CurveShareError.invalidPayload("Flow target \(targetTenths) outside 10..100")
                }
            case .bloom:
                guard targetTenths == 0 else {
                    throw CurveShareError.invalidPayload("Bloom stage target must be 0")
                }
                guard exitType == .time else {
                    throw CurveShareError.invalidPayload("Bloom stage must exit by TIME")
                }
            }
            switch exitType {
            case .weight:
                guard (AdvancedCurveProfile.minWeightExitHundredthsGram...AdvancedCurveProfile.maxWeightExitHundredthsGram).contains(exitValue),
                      exitValue % 10 == 0 else {
                    throw CurveShareError.invalidPayload("Weight exit \(exitValue) outside 50..20000 (0.1g step)")
                }
            case .time:
                guard (AdvancedCurveProfile.minTimeExitSeconds...AdvancedCurveProfile.maxTimeExitSeconds).contains(exitValue) else {
                    throw CurveShareError.invalidPayload("Time exit \(exitValue) outside 1..120s")
                }
            case .water:
                guard (AdvancedCurveProfile.minWaterExitTenths...AdvancedCurveProfile.maxWaterExitTenths).contains(exitValue),
                      exitValue % 10 == 0 else {
                    throw CurveShareError.invalidPayload("Water exit \(exitValue) outside 50..3000 (1mL step)")
                }
            }
            if let safetyTimeoutSeconds {
                guard (AdvancedCurveProfile.minSafetyTimeoutSeconds...AdvancedCurveProfile.maxSafetyTimeoutSeconds).contains(safetyTimeoutSeconds) else {
                    throw CurveShareError.invalidPayload("Safety timeout \(safetyTimeoutSeconds) outside 5..180s")
                }
            }
            if let safetyWaterMl {
                guard (AdvancedCurveProfile.minSafetyWaterMl...AdvancedCurveProfile.maxSafetyWaterMl).contains(safetyWaterMl) else {
                    throw CurveShareError.invalidPayload("Safety water \(safetyWaterMl) outside 10..300mL")
                }
            }
        }
    }

    public static let maxStages = 20
    public static let presetIdPrefix = "adv-preset-"
    public static let maxStageNameLength = 40
    public static let firstDropMaxHundredthsGram = 200
    public static let minWeightExitHundredthsGram = 50
    public static let maxWeightExitHundredthsGram = 20000
    public static let minTimeExitSeconds = 1
    public static let maxTimeExitSeconds = 120
    public static let minWaterExitTenths = 50
    public static let maxWaterExitTenths = 3000
    public static let minSafetyTimeoutSeconds = 5
    public static let maxSafetyTimeoutSeconds = 180
    public static let minSafetyWaterMl = 10
    public static let maxSafetyWaterMl = 300

    public var stages: [Stage]
    public var compensationHundredthsGram: Int

    public init(stages: [Stage], compensationHundredthsGram: Int = 0) {
        self.stages = stages
        self.compensationHundredthsGram = compensationHundredthsGram
    }

    public static func isPresetId(_ id: String) -> Bool {
        guard id.hasPrefix(presetIdPrefix) else { return false }
        let suffix = id.dropFirst(presetIdPrefix.count)
        guard !suffix.isEmpty else { return false }
        let bytes = Array(suffix.utf8)
        guard bytes.first != 0x2D, bytes.last != 0x2D else { return false }
        var previousHyphen = false
        for byte in bytes {
            let isLowerAlpha = (0x61...0x7A).contains(byte)
            let isDigit = (0x30...0x39).contains(byte)
            if byte == 0x2D {
                if previousHyphen { return false }
                previousHyphen = true
            } else if isLowerAlpha || isDigit {
                previousHyphen = false
            } else {
                return false
            }
        }
        return true
    }

    public var requiresScale: Bool {
        stages.contains { $0.exitType == .weight }
    }

    /// Single source of truth for cup stop weight: when final stage exits by `.weight`, it IS the stop target.
    public var finalTargetWeightHundredthsGram: Int {
        guard let last = stages.last, last.exitType == .weight else { return 0 }
        return last.exitValue
    }

    public var hasPressure: Bool { stages.contains { $0.action.isPressure } }
    public var hasFlow: Bool { stages.contains { $0.action.isFlow } }
    public var hasBloom: Bool { stages.contains { $0.action.isBloom } }
    public var isMixedMode: Bool { hasPressure && hasFlow }

    /// Strictly monotonic previous cumulative weight exit before `index`, or `0` if none.
    public func previousWeightExitBefore(_ index: Int) -> Int {
        guard index > 0 else { return 0 }
        let upper = min(index - 1, stages.count - 1)
        guard upper >= 0 else { return 0 }
        for i in stride(from: upper, through: 0, by: -1) {
            if stages[i].exitType == .weight {
                return stages[i].exitValue
            }
        }
        return 0
    }

    /// Enforces strictly increasing cumulative weight exits across all `.weight` stages (`0.1g` step).
    public func withMonotonicWeights() -> AdvancedCurveProfile {
        var prevWeight = 0
        let normalized = stages.map { st -> Stage in
            guard st.exitType == .weight else { return st }
            let rounded = ((st.exitValue + 5) / 10) * 10
            let safe = min(
                max(rounded, prevWeight + Self.minWeightExitHundredthsGram),
                Self.maxWeightExitHundredthsGram
            )
            prevWeight = safe
            if safe != st.exitValue {
                var copy = st
                copy.exitValue = safe
                return copy
            }
            return st
        }
        return normalized == stages
            ? self
            : AdvancedCurveProfile(stages: normalized, compensationHundredthsGram: compensationHundredthsGram)
    }

    /// Deletes the stage at `index` (refusing to delete the last remaining stage), preserves strict
    /// monotonic cumulative weights across remaining stages, and returns the updated selection index.
    public func removeStageAt(_ index: Int, selectedIndex: Int) -> (profile: AdvancedCurveProfile, selectedIndex: Int) {
        guard stages.count > 1, stages.indices.contains(index) else {
            let clamped = min(max(selectedIndex, 0), max(stages.count - 1, 0))
            return (self, clamped)
        }
        var nextStages = stages
        nextStages.remove(at: index)
        let nextSelected: Int
        if index < selectedIndex {
            nextSelected = max(selectedIndex - 1, 0)
        } else {
            nextSelected = min(max(selectedIndex, 0), nextStages.count - 1)
        }
        let nextProfile = AdvancedCurveProfile(
            stages: nextStages,
            compensationHundredthsGram: compensationHundredthsGram
        ).withMonotonicWeights()
        return (nextProfile, nextSelected)
    }

    /// Duplicates the stage at `index` right after itself (respecting `maxStages`) and enforces
    /// monotonic cumulative weights on the cloned and subsequent weight stages.
    public func duplicateStageAt(_ index: Int) -> (profile: AdvancedCurveProfile, selectedIndex: Int) {
        guard stages.count < Self.maxStages, stages.indices.contains(index) else {
            let clamped = min(max(index, 0), max(stages.count - 1, 0))
            return (self, clamped)
        }
        var clone = stages[index]
        if clone.exitType == .weight {
            clone.exitValue = min(clone.exitValue + 500, Self.maxWeightExitHundredthsGram)
        }
        var nextStages = stages
        nextStages.insert(clone, at: index + 1)
        let nextProfile = AdvancedCurveProfile(
            stages: nextStages,
            compensationHundredthsGram: compensationHundredthsGram
        ).withMonotonicWeights()
        return (nextProfile, index + 1)
    }

    public func effectiveSafetyTimeoutSeconds(at index: Int) -> Int {
        let stage = stages[index]
        if let override = stage.safetyTimeoutSeconds {
            return override
        }
        switch stage.exitType {
        case .time:
            return min(max(stage.exitValue + 8, 10), Self.maxSafetyTimeoutSeconds)
        case .water:
            let ml = stage.exitValue / 10
            let estFlow = stage.action.isFlow ? max(Double(stage.targetTenths) / 10.0, 1.0) : 2.0
            let computed = Int(((Double(ml) / estFlow) * 1.8 + 10.0).rounded())
            return min(max(computed, 15), 90)
        case .weight:
            if stage.isFirstDropWeight {
                return 18
            }
            let prev = previousWeightExitBefore(index)
            let deltaG = Double(max(stage.exitValue - prev, 100)) / 100.0
            let computed = Int((deltaG * 1.3 + 12.0).rounded())
            return min(max(computed, 18), 60)
        }
    }

    public func effectiveSafetyWaterMl(at index: Int) -> Int {
        let stage = stages[index]
        if let override = stage.safetyWaterMl {
            return override
        }
        if stage.action.isBloom {
            return 15
        }
        switch stage.exitType {
        case .water:
            return min(max(stage.exitValue / 10 + 15, 20), Self.maxSafetyWaterMl)
        case .time:
            let estFlow = stage.action.isFlow ? Double(stage.targetTenths) / 10.0 : 2.5
            let computed = Int((Double(stage.exitValue) * estFlow + 15.0).rounded())
            return min(max(computed, 20), 140)
        case .weight:
            if stage.isFirstDropWeight {
                return 30
            }
            let prev = previousWeightExitBefore(index)
            let deltaG = Double(max(stage.exitValue - prev, 100)) / 100.0
            let wetBonus = (index == 0 || prev == 0) ? 28.0 : 15.0
            let computed = Int((deltaG * 1.8 + wetBonus).rounded())
            return min(max(computed, 30), 150)
        }
    }

    public var totalSafetyWaterBudgetMl: Int {
        let sum = stages.indices.reduce(0) { $0 + effectiveSafetyWaterMl(at: $1) }
        return min(max(sum, 30), HotSwitchFrameBuilder.maxSafetyWaterMl)
    }

    public func validate() throws {
        guard (1...Self.maxStages).contains(stages.count) else {
            throw CurveShareError.invalidPayload("Advanced curve stage count \(stages.count) outside 1..\(Self.maxStages)")
        }
        guard (-10000...10000).contains(compensationHundredthsGram),
              compensationHundredthsGram % 10 == 0 else {
            throw CurveShareError.invalidPayload("Compensation outside -10000..10000 (0.1g step)")
        }
        var lastWeight = 0
        for (idx, stage) in stages.enumerated() {
            try stage.validate()
            if stage.exitType == .weight {
                guard stage.exitValue > lastWeight else {
                    throw CurveShareError.invalidPayload(
                        "Stage \(idx + 1) weight exit \(stage.exitValue) must exceed previous \(lastWeight)"
                    )
                }
                lastWeight = stage.exitValue
            }
        }
        let finalWeight = finalTargetWeightHundredthsGram
        if finalWeight > 0 {
            guard compensationHundredthsGram < finalWeight else {
                throw CurveShareError.invalidPayload(
                    "Compensation \(compensationHundredthsGram) must be less than final weight \(finalWeight)"
                )
            }
        }
    }

    public func buildStageParameters(
        stageIndex index: Int,
        temperatureC: Int,
        remainingSafetyWaterMl: Int
    ) throws -> StartParameters {
        guard stages.indices.contains(index) else {
            throw ProtocolError.invalidArgument("Stage index \(index) out of bounds")
        }
        let stage = stages[index]
        let clampedBudget = min(max(remainingSafetyWaterMl, 15), HotSwitchFrameBuilder.maxSafetyWaterMl)
        return try HotSwitchFrameBuilder.build(
            mode: stage.action.toHotSwitchMode(),
            targetTenths: stage.targetTenths,
            temperatureC: temperatureC,
            remainingSafetyWaterMl: clampedBudget,
            bloomSeconds: stage.action.isBloom ? stage.exitValue : 0
        )
    }

    /// Checks whether `parameters` is a valid hot-switch wire frame for any stage in this profile.
    public func permitsHotSwitchParameters(temperatureC: Int, parameters: StartParameters) -> Bool {
        guard HotSwitchFramePolicy.permits(parameters),
              parameters.temperatureC == temperatureC,
              (1...max(totalSafetyWaterBudgetMl, 30)).contains(parameters.maximumWaterMl) else {
            return false
        }
        return stages.indices.contains { idx in
            (try? buildStageParameters(
                stageIndex: idx,
                temperatureC: temperatureC,
                remainingSafetyWaterMl: parameters.maximumWaterMl
            )) == parameters
        }
    }

    /// Produces the initial Stage-0 `CurveProfile` for library resolution, safety gate checks,
    /// and display projection.
    ///
    /// Note: When launching live extraction, the runtime bridge passes `targetHundredthsGram = 0`
    /// and `requirePreflightTareBaseline = profile.requiresScale` to base `ExtractionController.start`
    /// so `HotSwitchExecutionController` exclusively arbitrates all 1–20 stage transitions and stops.
    public func firstStageProfile(
        id: String,
        name: String,
        temperatureC: Int,
        scaleConnected: Bool,
        targetOverrideHundredthsGram: Int? = nil
    ) -> CurveProfile? {
        guard (try? validate()) != nil,
              CustomCurveDocument.temperatureRange.contains(temperatureC),
              let params = try? buildStageParameters(
                  stageIndex: 0,
                  temperatureC: temperatureC,
                  remainingSafetyWaterMl: totalSafetyWaterBudgetMl
              ),
              HotSwitchFramePolicy.permits(params) else {
            return nil
        }
        let effectiveTarget: Int
        if let override = targetOverrideHundredthsGram,
           let last = stages.last,
           last.exitType == .weight {
            let floor = max(previousWeightExitBefore(stages.count - 1) + 50, 50)
            effectiveTarget = min(max(override, floor), Self.maxWeightExitHundredthsGram)
        } else {
            effectiveTarget = finalTargetWeightHundredthsGram
        }
        let useWeight = scaleConnected && effectiveTarget > 0
        let endLabel: String
        if effectiveTarget > 0 {
            endLabel = "达到目标液重后停止"
        } else if stages.last?.exitType == .time {
            endLabel = "按阶段时长自动结束"
        } else {
            endLabel = "按阶段水量自动结束"
        }
        return CurveProfile(
            id: id,
            name: name,
            endMode: endLabel,
            targetHundredthsGram: useWeight ? effectiveTarget : 0,
            parameters: params,
            compensationHundredthsGram: useWeight ? compensationHundredthsGram : 0,
            scaleMode: scaleConnected
        )
    }

    /// Generates a 1...4 summary stage list so legacy summary readers never fail on Schema 4 docs.
    public func legacySummaryStages() -> [CustomCurveDocument.Stage] {
        stages.prefix(4).enumerated().map { index, st in
            let target: Int
            switch st.action {
            case .bloom:
                target = 10
            case .pressureConstant, .pressureFollow, .flow:
                target = min(max(st.targetTenths, 10), 120)
            }
            let water: Int
            switch st.exitType {
            case .water:
                water = st.exitValue
            case .weight, .time:
                water = effectiveSafetyWaterMl(at: index) * 10
            }
            return CustomCurveDocument.Stage(target: target, waterTenthsMl: water)
        }
    }

    internal func toJSONObject() -> [String: Any] {
        let stageObjects: [[String: Any]] = stages.map { st in
            var obj: [String: Any] = [
                "name": st.name,
                "action": st.action.wireKey,
                "targetTenths": st.targetTenths,
                "exitType": st.exitType.wireKey,
                "exitValue": st.exitValue,
            ]
            if let safetyTimeoutSeconds = st.safetyTimeoutSeconds {
                obj["safetyTimeoutSeconds"] = safetyTimeoutSeconds
            }
            if let safetyWaterMl = st.safetyWaterMl {
                obj["safetyWaterMl"] = safetyWaterMl
            }
            return obj
        }
        return [
            "stages": stageObjects,
            "compensationHundredthsGram": compensationHundredthsGram,
        ]
    }

    internal static func fromJSONObject(_ obj: [String: Any]) throws -> AdvancedCurveProfile {
        try CurveJSON.requireKeys(obj, ["stages", "compensationHundredthsGram"])
        let comp = try CurveJSON.int(obj, "compensationHundredthsGram")
        guard let stageArray = obj["stages"] as? [[String: Any]],
              (1...maxStages).contains(stageArray.count) else {
            throw CurveShareError.invalidPayload("Advanced stage count out of range")
        }
        let required: Set<String> = ["name", "action", "targetTenths", "exitType", "exitValue"]
        let allowed = required.union(["safetyTimeoutSeconds", "safetyWaterMl"])
        let stages = try stageArray.map { item -> Stage in
            let itemKeys = Set(item.keys)
            guard required.isSubset(of: itemKeys), itemKeys.isSubset(of: allowed) else {
                throw CurveShareError.invalidPayload("Unexpected advanced stage keys")
            }
            let timeout = item["safetyTimeoutSeconds"] != nil
                ? try CurveJSON.int(item, "safetyTimeoutSeconds")
                : nil
            let water = item["safetyWaterMl"] != nil
                ? try CurveJSON.int(item, "safetyWaterMl")
                : nil
            return Stage(
                name: try CurveJSON.string(item, "name"),
                action: try StageAction.fromWire(try CurveJSON.string(item, "action")),
                targetTenths: try CurveJSON.int(item, "targetTenths"),
                exitType: try ExitConditionType.fromWire(try CurveJSON.string(item, "exitType")),
                exitValue: try CurveJSON.int(item, "exitValue"),
                safetyTimeoutSeconds: timeout,
                safetyWaterMl: water
            )
        }
        let profile = AdvancedCurveProfile(stages: stages, compensationHundredthsGram: comp)
        try profile.validate()
        return profile
    }
}
