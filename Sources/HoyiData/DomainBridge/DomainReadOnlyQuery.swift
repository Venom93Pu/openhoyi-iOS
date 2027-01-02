import Foundation
import HoyiProtocol
import HoyiSession

// MARK: - Sequence & Factory Extensions Shared by M5b HoyiAI & M5c HoyiNetwork

public extension CurveSequenceDocument {
    static var highPressureWarningTenthsBar: Int { 20 }

    var initialTemperatureC: Int {
        buildRuns().first?.desiredTemperatureC ?? 93
    }

    var finalTemperatureC: Int {
        buildRuns().last?.desiredTemperatureC ?? 93
    }

    var minTemperatureC: Int {
        buildRuns().map(\.desiredTemperatureC).min() ?? 93
    }

    var maxTemperatureC: Int {
        buildRuns().map(\.desiredTemperatureC).max() ?? 93
    }

    var estimatedTotalSeconds: Int {
        let runs = buildRuns()
        var seconds = 0
        for (index, run) in runs.enumerated() {
            if index < runs.count - 1 {
                seconds += run.cyclePeriodSeconds ?? (run.estimatedPourSeconds + run.minRestAfterSeconds)
            } else {
                seconds += run.estimatedPourSeconds
            }
        }
        return max(1, seconds)
    }

    /// Highest pressure target in tenths of a bar across all runs (0 for pure flow pour-over).
    var maxPressureTenthsBar: Int {
        buildRuns().map(\.maxPressureTenthsBar).max() ?? 0
    }

    /// HOYI opens the 3-way solenoid valve after every sub-curve; any step > 2.0 bar risks channeling.
    var hasHighPressureChannelingRisk: Bool {
        maxPressureTenthsBar > Self.highPressureWarningTenthsBar
    }
}

public extension CustomCurveDocument {
    /// Materializes a schema-3 editable copy of a bundled factory curve with all 4 slots preserved.
    static func fromFactory(
        _ factory: FactoryCurve,
        id: String = CustomCurveDocument.newId()
    ) throws -> CustomCurveDocument {
        let count = min(max(factory.segmentCount, 1), 4)
        let waterTenths = factory.segmentFlowMl.map { $0 * 10 }
        let activeStages = (0..<count).map { idx in
            Stage(target: factory.targets[idx], waterTenthsMl: waterTenths[idx])
        }
        let inactiveStages = (count..<4).map { idx in
            Stage(target: factory.targets[idx], waterTenthsMl: waterTenths[idx])
        }
        let mappedCategory = CurveLibrary.categoryName(for: factory.category)
        let category = CustomCurveDocument.allowedCategories.contains(mappedCategory) ? mappedCategory : nil
        let doc = CustomCurveDocument(
            id: id,
            name: factory.name,
            temperatureC: factory.temperatureC,
            targetHundredthsGram: factory.weightTenthsGram * 10,
            controlMode: factory.variableFlowLogic ? .flow : .pressure,
            stages: activeStages,
            totalWaterLimitMl: factory.flowMl,
            configuration: Configuration(
                pressureLogic: factory.pressureLogic,
                variableFlowLogic: factory.variableFlowLogic,
                firstSegmentFlowMode: false,
                preinfusionSeconds: factory.preinfusionSeconds,
                firstDurationSeconds: factory.firstDurationSeconds,
                compensationHundredthsGram: factory.weightCompensationTenthsGram * 10,
                inactiveStages: inactiveStages
            ),
            category: category
        )
        try doc.validate()
        return doc
    }

    /// Materializes a mutable Schema 4 `draft-*` copy of a built-in `adv-preset-*` template.
    static func fromAdvancedPreset(
        _ preset: CustomCurveDocument,
        id: String = CustomCurveDocument.newId()
    ) throws -> CustomCurveDocument {
        guard preset.isBuiltInPreset, preset.isAdvancedMode, let adv = preset.advancedProfile else {
            throw CurveShareError.invalidPayload("Expected built-in advanced preset curve")
        }
        let doc = CustomCurveDocument(
            id: id,
            name: preset.name,
            temperatureC: preset.temperatureC,
            targetHundredthsGram: adv.finalTargetWeightHundredthsGram,
            controlMode: preset.controlMode,
            stages: adv.legacySummaryStages(),
            totalWaterLimitMl: adv.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: preset.category,
            advancedProfile: adv
        )
        try doc.validate()
        return doc
    }
}

// MARK: - Shared Read-Only JSON Projections (Single Source of Truth for HoyiAI & HoyiNetwork)

public enum DomainReadOnlyQuery {
    public static let maxOutputChars = 6_000
    public static let maxCurvesOutputChars = 16_000
    public static let extractionHistoryDefaultLimit = 50
    public static let extractionHistoryMaxLimit = 200
    public static let maxExtractionHistoryOutputChars = 256_000
    public static let maxBeanDetailChars = 12_000
    public static let maxSequenceDocumentChars = 24_000
    public static let maxCurveDocumentBytes = 32_768
    public static let listBrewNotesMaxChars = 120
    public static let listRemarkMaxChars = 100
    public static let blindCuppingResultTagName = "blind_cupping_result"
    public static let blindCuppingResultOpeningTag = #"<blind_cupping_result untrusted="true" dataOnly="true">"#
    public static let blindCuppingResultClosingTag = "</blind_cupping_result>"
    public static let maxBlindCuppingPromptBodyChars = 4_000

    private static let validStorageStatuses: Set<String> = [
        BeanMetadataStore.statusStock,
        BeanMetadataStore.statusChilled,
        BeanMetadataStore.statusFrozen,
        BeanMetadataStore.statusTransit,
        BeanMetadataStore.statusDone,
    ]

    public struct RecipeStage: Equatable, Sendable {
        public let controlMode: String
        public let target: Double?
        public let waterMl: Double

        public init(controlMode: String, target: Double?, waterMl: Double) {
            self.controlMode = controlMode
            self.target = target
            self.waterMl = waterMl
        }
    }

    public struct RecipeSummary: Equatable, Sendable {
        public let stages: [RecipeStage]
        public let totalWaterLimitMl: Double
        public let waterLimitSource: String
        public let pressureLogic: Bool?
        public let variableFlowLogic: Bool?
        public let firstSegmentFlowMode: Bool?
        public let preinfusionSeconds: Int?
        public let firstDurationSeconds: Int?
        public let weightCompensationGrams: Double?

        public init(
            stages: [RecipeStage],
            totalWaterLimitMl: Double,
            waterLimitSource: String,
            pressureLogic: Bool?,
            variableFlowLogic: Bool?,
            firstSegmentFlowMode: Bool?,
            preinfusionSeconds: Int?,
            firstDurationSeconds: Int?,
            weightCompensationGrams: Double?
        ) {
            self.stages = stages
            self.totalWaterLimitMl = totalWaterLimitMl
            self.waterLimitSource = waterLimitSource
            self.pressureLogic = pressureLogic
            self.variableFlowLogic = variableFlowLogic
            self.firstSegmentFlowMode = firstSegmentFlowMode
            self.preinfusionSeconds = preinfusionSeconds
            self.firstDurationSeconds = firstDurationSeconds
            self.weightCompensationGrams = weightCompensationGrams
        }
    }

    public struct AdvancedRecipeStage: Equatable, Hashable, Sendable {
        public let index: Int
        public let name: String
        public let action: String
        public let targetBar: Double?
        public let targetMlPerSecond: Double?
        public let exitType: String
        public let exitWeightGrams: Double?
        public let exitTimeSeconds: Int?
        public let exitWaterMl: Double?
        public let safetyTimeoutSeconds: Int?
        public let safetyWaterMl: Int?
        public let effectiveSafetyTimeoutSeconds: Int
        public let effectiveSafetyWaterMl: Int

        public init(
            index: Int,
            name: String,
            action: String,
            targetBar: Double? = nil,
            targetMlPerSecond: Double? = nil,
            exitType: String,
            exitWeightGrams: Double? = nil,
            exitTimeSeconds: Int? = nil,
            exitWaterMl: Double? = nil,
            safetyTimeoutSeconds: Int? = nil,
            safetyWaterMl: Int? = nil,
            effectiveSafetyTimeoutSeconds: Int,
            effectiveSafetyWaterMl: Int
        ) {
            self.index = index
            self.name = name
            self.action = action
            self.targetBar = targetBar
            self.targetMlPerSecond = targetMlPerSecond
            self.exitType = exitType
            self.exitWeightGrams = exitWeightGrams
            self.exitTimeSeconds = exitTimeSeconds
            self.exitWaterMl = exitWaterMl
            self.safetyTimeoutSeconds = safetyTimeoutSeconds
            self.safetyWaterMl = safetyWaterMl
            self.effectiveSafetyTimeoutSeconds = effectiveSafetyTimeoutSeconds
            self.effectiveSafetyWaterMl = effectiveSafetyWaterMl
        }
    }

    public struct AdvancedRecipeSummary: Equatable, Hashable, Sendable {
        public let schema: Int
        public let controlMode: String
        public let requiresScale: Bool
        public let weightCompensationGrams: Double
        public let totalSafetyWaterBudgetMl: Int
        public let stages: [AdvancedRecipeStage]

        public init(
            schema: Int = 4,
            controlMode: String,
            requiresScale: Bool,
            weightCompensationGrams: Double,
            totalSafetyWaterBudgetMl: Int,
            stages: [AdvancedRecipeStage]
        ) {
            self.schema = schema
            self.controlMode = controlMode
            self.requiresScale = requiresScale
            self.weightCompensationGrams = weightCompensationGrams
            self.totalSafetyWaterBudgetMl = totalSafetyWaterBudgetMl
            self.stages = stages
        }
    }

    public struct CurveSummary: Equatable, Sendable {
        public let id: String
        public let name: String
        public let origin: String
        public let temperatureC: Int
        public let targetWeightGrams: Double?
        public let stageCount: Int
        public let recipe: RecipeSummary?
        public let isAdvanced: Bool
        public let advancedRecipe: AdvancedRecipeSummary?

        public var mode: String? {
            isAdvanced ? "advanced" : nil
        }

        public init(
            id: String,
            name: String,
            origin: String,
            temperatureC: Int,
            targetWeightGrams: Double?,
            stageCount: Int,
            recipe: RecipeSummary? = nil,
            isAdvanced: Bool = false,
            advancedRecipe: AdvancedRecipeSummary? = nil
        ) {
            self.id = id
            self.name = name
            self.origin = origin
            self.temperatureC = temperatureC
            self.targetWeightGrams = targetWeightGrams
            self.stageCount = stageCount
            self.recipe = recipe
            self.isAdvanced = isAdvanced
            self.advancedRecipe = advancedRecipe
        }
    }

    public struct PresetSlotSummary: Equatable, Sendable {
        public let slot: Int
        public let label: String
        public let curveId: String?
        public let name: String?
        public let kind: String

        public init(slot: Int, label: String, curveId: String?, name: String?, kind: String) {
            self.slot = slot
            self.label = label
            self.curveId = curveId
            self.name = name
            self.kind = kind
        }
    }

    public struct MachineStatusSnapshot: Equatable, Sendable {
        public let connectionStatus: String
        public let connectionState: String
        public let telemetryAgeMs: Int64?
        public let telemetryFresh: Bool
        public let observedMode: String
        public let brewing: Bool
        public let sleepState: String
        public let asleep: Bool?
        public let brewTemperatureC: Double?
        public let brewPressureBar: Double?
        public let steamTemperatureC: Double?
        public let steamPressureBar: Double?
        public let machineFlowMlPerSecond: Double?
        public let waterMl: Double?
        public let machineElapsedSeconds: Int?
        public let activeAlarmBits: UInt16?

        public init(
            connectionStatus: String,
            connectionState: String,
            telemetryAgeMs: Int64? = nil,
            telemetryFresh: Bool = false,
            observedMode: String = "unknown",
            brewing: Bool = false,
            sleepState: String = "unknown",
            asleep: Bool? = nil,
            brewTemperatureC: Double? = nil,
            brewPressureBar: Double? = nil,
            steamTemperatureC: Double? = nil,
            steamPressureBar: Double? = nil,
            machineFlowMlPerSecond: Double? = nil,
            waterMl: Double? = nil,
            machineElapsedSeconds: Int? = nil,
            activeAlarmBits: UInt16? = nil
        ) {
            self.connectionStatus = connectionStatus
            self.connectionState = connectionState
            self.telemetryAgeMs = telemetryAgeMs
            self.telemetryFresh = telemetryFresh
            self.observedMode = observedMode
            self.brewing = brewing
            self.sleepState = sleepState
            self.asleep = asleep
            self.brewTemperatureC = brewTemperatureC
            self.brewPressureBar = brewPressureBar
            self.steamTemperatureC = steamTemperatureC
            self.steamPressureBar = steamPressureBar
            self.machineFlowMlPerSecond = machineFlowMlPerSecond
            self.waterMl = waterMl
            self.machineElapsedSeconds = machineElapsedSeconds
            self.activeAlarmBits = activeAlarmBits
        }
    }

    public struct ScaleStatusSnapshot: Equatable, Sendable {
        public let connectionStatus: String
        public let connectionState: String
        public let telemetryAgeMs: Int64?
        public let telemetryFresh: Bool
        public let weightGrams: Double?
        public let flowGramsPerSecond: Double?
        public let batteryPercent: Int?

        public init(
            connectionStatus: String,
            connectionState: String,
            telemetryAgeMs: Int64? = nil,
            telemetryFresh: Bool = false,
            weightGrams: Double? = nil,
            flowGramsPerSecond: Double? = nil,
            batteryPercent: Int? = nil
        ) {
            self.connectionStatus = connectionStatus
            self.connectionState = connectionState
            self.telemetryAgeMs = telemetryAgeMs
            self.telemetryFresh = telemetryFresh
            self.weightGrams = weightGrams
            self.flowGramsPerSecond = flowGramsPerSecond
            self.batteryPercent = batteryPercent
        }
    }

    public struct MachineContextSnapshot: Equatable, Sendable {
        public let serviceBound: Bool
        public let connectionStatus: String
        public let connectionState: String
        public let settings: CoffeeSettings?
        public let settingsAgeMs: Int64?
        public let weeklySleep: WeeklySleepSchedule?
        public let sleepUnconfigured: Bool
        public let alarmBits: UInt16?
        public let presetSlots: [PresetSlotSummary]

        public init(
            serviceBound: Bool = true,
            connectionStatus: String,
            connectionState: String,
            settings: CoffeeSettings? = nil,
            settingsAgeMs: Int64? = nil,
            weeklySleep: WeeklySleepSchedule? = nil,
            sleepUnconfigured: Bool = false,
            alarmBits: UInt16? = nil,
            presetSlots: [PresetSlotSummary] = []
        ) {
            self.serviceBound = serviceBound
            self.connectionStatus = connectionStatus
            self.connectionState = connectionState
            self.settings = settings
            self.settingsAgeMs = settingsAgeMs
            self.weeklySleep = weeklySleep
            self.sleepUnconfigured = sleepUnconfigured
            self.alarmBits = alarmBits
            self.presetSlots = presetSlots
        }
    }

    // MARK: - Argument Validators

    public static func validQuery(_ query: String) -> Bool { query.utf16.count <= 100 }
    public static func validCurveId(_ curveId: String?) -> Bool { curveId == nil || curveId!.utf16.count <= 80 }
    public static func validBeanId(_ beanId: String?) -> Bool { beanId == nil || beanId!.utf16.count <= 80 }
    public static func validSequenceMode(_ mode: String?) -> Bool {
        mode == nil || mode == "auto-pour" || mode == "custom-group"
    }
    public static func validStorageStatus(_ status: String?) -> Bool {
        guard let status else { return true }
        return validStorageStatuses.contains(status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    public static func invalidArgumentsJSON() -> String {
        serializeObject(["status": "invalid_arguments", "dataOnly": true])
    }

    public static func invalidArgumentsJSON(detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return invalidArgumentsJSON() }
        return serializeObject([
            "status": "invalid_arguments",
            "error": prefixUTF16(trimmed, 220),
            "dataOnly": true,
        ])
    }

    public static func unavailableJSON() -> String {
        serializeObject(["status": "unavailable", "dataOnly": true])
    }

    // MARK: - Curve Summaries & Documents

    /// Canonical read-only curve list ordering: `custom + advancedPresets + factory`.
    public static func curveSummaries(
        custom: [CustomCurveDocument],
        advancedPresets: [CustomCurveDocument] = AdvancedCurveCatalog.builtInDocuments(),
        factory: [FactoryCurve]
    ) -> [CurveSummary] {
        let customRows = custom
            .filter { !$0.isBuiltInPreset }
            .map(fromDocument)
        let presetRows = advancedPresets
            .filter { $0.isBuiltInPreset && $0.isAdvancedMode }
            .map(fromDocument)
        let factoryRows = factory.map(fromFactory)
        return customRows + presetRows + factoryRows
    }

    /// Canonical `PresetSlotSummary.kind` for any curve or sequence ID (`"empty"`, `"sequence"`,
    /// `"advanced_preset"`, `"local"`, or `"factory"`).
    public static func presetSlotKind(for curveId: String?) -> String {
        guard let curveId, !curveId.isEmpty, curveId != PresetSlots.empty else {
            return "empty"
        }
        if CurveSequenceDocument.isSequenceId(curveId) {
            return "sequence"
        }
        if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(curveId) {
            return "advanced_preset"
        }
        if curveId.hasPrefix("draft-") {
            return "local"
        }
        return "factory"
    }

    public static func fromDocument(_ document: CustomCurveDocument) -> CurveSummary {
        if let adv = document.advancedProfile {
            let controlMode: String
            if adv.hasPressure && adv.hasFlow {
                controlMode = "mixed"
            } else if adv.hasFlow {
                controlMode = "flow"
            } else if adv.hasPressure {
                controlMode = "pressure"
            } else {
                controlMode = "bloom"
            }

            let advancedStages: [AdvancedRecipeStage] = adv.stages.enumerated().map { idx, stage in
                AdvancedRecipeStage(
                    index: idx + 1,
                    name: stage.name,
                    action: stage.action.wireKey,
                    targetBar: stage.action.isPressure ? Double(stage.targetTenths) / 10.0 : nil,
                    targetMlPerSecond: stage.action.isFlow ? Double(stage.targetTenths) / 10.0 : nil,
                    exitType: stage.exitType.wireKey,
                    exitWeightGrams: stage.exitType == .weight ? Double(stage.exitValue) / 100.0 : nil,
                    exitTimeSeconds: stage.exitType == .time ? stage.exitValue : nil,
                    exitWaterMl: stage.exitType == .water ? Double(stage.exitValue) / 10.0 : nil,
                    safetyTimeoutSeconds: stage.safetyTimeoutSeconds,
                    safetyWaterMl: stage.safetyWaterMl,
                    effectiveSafetyTimeoutSeconds: adv.effectiveSafetyTimeoutSeconds(at: idx),
                    effectiveSafetyWaterMl: adv.effectiveSafetyWaterMl(at: idx)
                )
            }

            let advancedRecipe = AdvancedRecipeSummary(
                schema: 4,
                controlMode: controlMode,
                requiresScale: adv.requiresScale,
                weightCompensationGrams: Double(adv.compensationHundredthsGram) / 100.0,
                totalSafetyWaterBudgetMl: adv.totalSafetyWaterBudgetMl,
                stages: advancedStages
            )

            // Carry full 1..20 display stages for card/sparkline consumers (bloom strictly target == nil).
            let displayStages: [RecipeStage] = adv.stages.enumerated().map { idx, stage in
                let stageMode: String
                if stage.action.isFlow {
                    stageMode = "flow"
                } else if stage.action.isBloom {
                    stageMode = "bloom"
                } else {
                    stageMode = "pressure"
                }
                let target: Double? = stage.action.isBloom ? nil : Double(stage.targetTenths) / 10.0
                let waterMl: Double = stage.exitType == .water
                    ? Double(stage.exitValue) / 10.0
                    : Double(adv.effectiveSafetyWaterMl(at: idx))
                return RecipeStage(controlMode: stageMode, target: target, waterMl: waterMl)
            }

            let targetWeightGrams: Double? = adv.finalTargetWeightHundredthsGram > 0
                ? Double(adv.finalTargetWeightHundredthsGram) / 100.0
                : nil

            return CurveSummary(
                id: document.id,
                name: document.name,
                origin: document.isBuiltInPreset ? "advanced_preset" : "local",
                temperatureC: document.temperatureC,
                targetWeightGrams: targetWeightGrams,
                stageCount: adv.stages.count,
                recipe: RecipeSummary(
                    stages: displayStages,
                    totalWaterLimitMl: Double(adv.totalSafetyWaterBudgetMl),
                    waterLimitSource: "configured",
                    pressureLogic: nil,
                    variableFlowLogic: nil,
                    firstSegmentFlowMode: nil,
                    preinfusionSeconds: nil,
                    firstDurationSeconds: nil,
                    weightCompensationGrams: Double(adv.compensationHundredthsGram) / 100.0
                ),
                isAdvanced: true,
                advancedRecipe: advancedRecipe
            )
        }

        let config = document.configuration
        let unknown = document.controlMode == .flowRaw
        let stages = document.stages.prefix(4).enumerated().map { index, stage -> RecipeStage in
            let mode: String
            if unknown {
                mode = "unknown"
            } else if document.isFlowStage(index: index) {
                mode = "flow"
            } else {
                mode = "pressure"
            }
            return RecipeStage(
                controlMode: mode,
                target: mode == "unknown" ? nil : Double(stage.target) / 10.0,
                waterMl: Double(stage.waterTenthsMl) / 10.0
            )
        }
        let waterLimit = document.totalWaterLimitMl.map(Double.init) ?? stages.reduce(0.0) { $0 + $1.waterMl }
        return CurveSummary(
            id: document.id,
            name: document.name,
            origin: "local",
            temperatureC: document.temperatureC,
            targetWeightGrams: document.targetHundredthsGram > 0 ? Double(document.targetHundredthsGram) / 100.0 : nil,
            stageCount: stages.count,
            recipe: RecipeSummary(
                stages: stages,
                totalWaterLimitMl: waterLimit,
                waterLimitSource: document.totalWaterLimitMl == nil ? "stage_sum" : "configured",
                pressureLogic: unknown ? nil : (config?.pressureLogic ?? false),
                variableFlowLogic: unknown ? nil : (config?.variableFlowLogic ?? false),
                firstSegmentFlowMode: unknown ? nil : (config?.firstSegmentFlowMode ?? false),
                preinfusionSeconds: unknown ? nil : (config?.preinfusionSeconds ?? 0),
                firstDurationSeconds: unknown ? nil : (config?.firstDurationSeconds ?? 0),
                weightCompensationGrams: unknown ? nil : Double(config?.compensationHundredthsGram ?? 0) / 100.0
            )
        )
    }

    public static func fromFactory(_ curve: FactoryCurve) -> CurveSummary {
        let count = min(max(curve.segmentCount, 0), 4)
        let stages = (0..<count).map { index in
            RecipeStage(
                controlMode: (curve.variableFlowLogic && index > 0) ? "flow" : "pressure",
                target: Double(curve.targets[index]) / 10.0,
                waterMl: Double(curve.segmentFlowMl[index])
            )
        }
        return CurveSummary(
            id: curve.id,
            name: curve.name,
            origin: "factory",
            temperatureC: curve.temperatureC,
            targetWeightGrams: curve.weightTenthsGram > 0 ? Double(curve.weightTenthsGram) / 10.0 : nil,
            stageCount: stages.count,
            recipe: RecipeSummary(
                stages: stages,
                totalWaterLimitMl: Double(curve.flowMl),
                waterLimitSource: "configured",
                pressureLogic: curve.pressureLogic,
                variableFlowLogic: curve.variableFlowLogic,
                firstSegmentFlowMode: false,
                preinfusionSeconds: curve.preinfusionSeconds,
                firstDurationSeconds: curve.firstDurationSeconds,
                weightCompensationGrams: Double(curve.weightCompensationTenthsGram) / 10.0
            )
        )
    }

    public static func curves(
        rows: [CurveSummary],
        query: String,
        offset: Int,
        limit: Int,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs()
    ) -> String {
        guard validQuery(query) else { return invalidArgumentsJSON() }
        let matching = rows.filter { row in
            query.isEmpty
                || row.name.localizedCaseInsensitiveContains(query)
                || row.id.localizedCaseInsensitiveContains(query)
        }
        return pagedJSON(
            rows: matching,
            requestedOffset: offset,
            requestedLimit: limit,
            maxLimit: 10,
            maxChars: maxCurvesOutputChars,
            capturedAtEpochMs: capturedAtEpochMs
        ) { curve in
            var obj: [String: Any] = [
                "id": prefixUTF16(curve.id, 80),
                "name": prefixUTF16(curve.name, 100),
                "origin": curve.origin,
                "temperatureC": curve.temperatureC,
                "targetWeightGrams": curve.targetWeightGrams ?? NSNull(),
                "stageCount": curve.stageCount,
            ]
            if curve.isAdvanced, let adv = curve.advancedRecipe {
                obj["isAdvanced"] = true
                obj["mode"] = "advanced"
                obj["recipe"] = advancedRecipeObject(adv)
            } else if let recipe = curve.recipe {
                obj["recipe"] = recipeObject(recipe)
            }
            return obj
        }
    }

    public static func customCurveDocument(
        id: String,
        document: CustomCurveDocument?
    ) -> String {
        guard DomainProposalTextPolicy.isValidDraftCurveId(id) else {
            return invalidArgumentsJSON()
        }
        guard let document, document.id == id, !document.isBuiltInPreset, document.isEditable,
              let encoded = try? document.encode(),
              encoded.utf8.count <= maxCurveDocumentBytes,
              let docObj = try? JSONSerialization.jsonObject(with: Data(encoded.utf8), options: []) as? [String: Any] else {
            return unavailableJSON()
        }
        var payload: [String: Any] = [
            "status": "available",
            "origin": "local",
            "document": docObj,
            "dataOnly": true,
        ]
        if document.isAdvancedMode {
            payload["isAdvanced"] = true
        }
        return serializeObject(payload)
    }

    public static func advancedPresetCurveDocument(
        id: String,
        document: CustomCurveDocument?
    ) -> String {
        guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id) else {
            return invalidArgumentsJSON()
        }
        guard let document,
              document.id == id,
              document.isBuiltInPreset,
              document.isAdvancedMode,
              (try? document.validate()) != nil,
              let fingerprint = try? CustomCurveFingerprint.of(document),
              let encoded = try? document.encode(),
              encoded.utf8.count <= maxCurveDocumentBytes,
              var template = try? JSONSerialization.jsonObject(with: Data(encoded.utf8), options: []) as? [String: Any] else {
            return unavailableJSON()
        }
        template.removeValue(forKey: "id")
        return serializeObject([
            "status": "available",
            "origin": "advanced_preset",
            "readOnly": true,
            "isAdvanced": true,
            "sourceId": id,
            "sourceFingerprint": fingerprint,
            "copyTemplate": template,
            "dataOnly": true,
        ])
    }

    public static func factoryCurveDocument(
        id: String,
        factoryCurve: FactoryCurve?
    ) -> String {
        guard DomainProposalTextPolicy.isValidFactoryCurveId(id) else {
            return invalidArgumentsJSON()
        }
        guard let factoryCurve, factoryCurve.id == id,
              let doc = try? CustomCurveDocument.fromFactory(factoryCurve),
              let fingerprint = try? CustomCurveFingerprint.of(doc),
              let encoded = try? doc.encode(),
              var template = try? JSONSerialization.jsonObject(with: Data(encoded.utf8), options: []) as? [String: Any] else {
            return unavailableJSON()
        }
        template.removeValue(forKey: "id")
        return serializeObject([
            "status": "available",
            "origin": "factory",
            "readOnly": true,
            "sourceId": id,
            "sourceFingerprint": fingerprint,
            "copyTemplate": template,
            "dataOnly": true,
        ])
    }

    // MARK: - Canonical CoffeeHub v1 Read-Only JSON Keys (1:1 with AiPromptTemplates)

    public enum CoffeeHubJSONKey {
        public static let labMeasurement = "labMeasurement"
        public static let wholeBeanAgtron = "wholeBeanAgtron"
        public static let groundAgtron = "groundAgtron"
        public static let deltaAgtron = "deltaAgtron"
        public static let moisturePct = "moisturePct"
        public static let densityGramsPerLiter = "densityGramsPerLiter"
        public static let waterActivity = "waterActivity"
        public static let ambientTempC = "ambientTempC"
        public static let ambientHumidityPct = "ambientHumidityPct"
        public static let altitudeMeters = "altitudeMeters"
        public static let deviceModel = "deviceModel"
        public static let measuredAtMs = "measuredAtMs"

        public static let roastRecord = "roastRecord"
        public static let roasterModel = "roasterModel"
        public static let profileName = "profileName"
        public static let greenWeightMg = "greenWeightMg"
        public static let roastedWeightMg = "roastedWeightMg"
        public static let weightLossPct = "weightLossPct"
        public static let totalDurationSec = "totalDurationSec"
        public static let firstCrackSec = "firstCrackSec"
        public static let developmentTimeSec = "developmentTimeSec"
        public static let dtrPct = "dtrPct"
        public static let dropTempC = "dropTempC"
        public static let roastedAtMs = "roastedAtMs"

        public static let isFreezePaused = "isFreezePaused"
        public static let frozenSinceISO = "frozenSinceISO"
        public static let accumulatedFrozenDays = "accumulatedFrozenDays"
    }

    // MARK: - Beans & Bean Detail (v3 Specialty Archive + CoffeeHub v1 Lab/Roast Enrichment)

    public static func beans(
        batches: [BatchBalance],
        beanMetadata: [String: BeanMetadata],
        batchMetadata: [String: BatchMetadata] = [:],
        preparation: BeanPreparationDose? = nil,
        query: String = "",
        includeEmpty: Bool = false,
        storageStatus: String? = nil,
        offset: Int = 0,
        limit: Int = 10,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        metadataAvailable: Bool = true,
        preparationAvailable: Bool = true,
        curveNames: [String: String] = [:],
        defaultBean: DefaultBeanConfig? = nil,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs(),
        coffeeHubCache: CoffeeHubLabRoastCacheSnapshot? = nil
    ) -> String {
        guard validQuery(query), validStorageStatus(storageStatus) else {
            return invalidArgumentsJSON()
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let statusFilter = storageStatus?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let activeStatuses: Set<String> = [BeanMetadataStore.statusStock, BeanMetadataStore.statusChilled]

        // Exclude soft-deleted batches; preserve newest-first reversal then stable-sort pinned beans to front.
        let nonDeleted = batches.filter { batchMetadata[$0.batch.id]?.deleted != true }
        let reversed = Array(nonDeleted.reversed())
        let pinned = reversed.filter { beanMetadata[$0.batch.bean.id]?.pinned == true }
        let regular = reversed.filter { beanMetadata[$0.batch.bean.id]?.pinned != true }
        let ordered = pinned + regular

        let matching = ordered.filter { item in
            let meta = beanMetadata[item.batch.bean.id]
            let bMeta = batchMetadata[item.batch.id]
            let effectiveName = (meta?.displayName.isEmpty == false) ? meta!.displayName : item.batch.bean.name
            let effectiveStatus = BeanMetadataStore.effectiveStorageStatus(bMeta)
            let archived = bMeta?.archived == true
                || effectiveStatus == BeanMetadataStore.statusDone
                || effectiveStatus == BeanMetadataStore.statusFrozen

            let statusMatches: Bool
            if let statusFilter {
                statusMatches = effectiveStatus == statusFilter
                    && (includeEmpty || !activeStatuses.contains(statusFilter) || item.balanceMg > 0)
            } else if includeEmpty {
                statusMatches = true
            } else {
                statusMatches = item.balanceMg > 0 && !archived && activeStatuses.contains(effectiveStatus)
            }
            guard statusMatches else { return false }
            if trimmed.isEmpty { return true }
            let syncedMeas = latestMeasurement(forBatchId: item.batch.id, beanId: item.batch.bean.id, in: coffeeHubCache)
            let syncedRoast = latestRoast(forBatchId: item.batch.id, beanId: item.batch.bean.id, in: coffeeHubCache)
            let fields: [String?] = [
                effectiveName, item.batch.bean.name, item.batch.bean.id, item.batch.id,
                effectiveStatus, meta?.flavorNotes, meta?.roaster, meta?.country, meta?.region,
                meta?.farm, meta?.process, meta?.variety, meta?.altitude, meta?.roastLevel,
                meta?.brewStyle, meta?.brewNotes, bMeta?.lotCode, bMeta?.remark,
                syncedMeas?.deviceModel, syncedRoast?.roasterModel, syncedRoast?.profileName,
            ]
            return fields.contains { $0?.localizedCaseInsensitiveContains(trimmed) == true }
        }

        var extra: [String: Any] = [
            "currentPreparation": preparationObject(preparation, beanMetadata: beanMetadata),
            "defaultBean": defaultBeanObject(
                defaultBean,
                nonDeletedBatches: nonDeleted,
                beanMetadata: beanMetadata,
                coffeeHubCache: coffeeHubCache
            ),
            "includeEmpty": includeEmpty,
            "metadataAvailable": metadataAvailable,
            "preparationAvailable": preparationAvailable,
        ]
        if let statusFilter {
            extra["storageStatusFilter"] = statusFilter
        }

        return pagedJSON(
            rows: matching,
            requestedOffset: offset,
            requestedLimit: limit,
            maxLimit: 10,
            maxChars: maxOutputChars,
            capturedAtEpochMs: capturedAtEpochMs,
            extra: extra
        ) { item in
            projectBeanBatch(
                item: item,
                meta: beanMetadata[item.batch.bean.id],
                bMeta: batchMetadata[item.batch.id],
                todayEpochDay: todayEpochDay,
                fullText: false,
                curveNames: curveNames,
                defaultBeanId: defaultBean?.beanId,
                coffeeHubCache: coffeeHubCache
            )
        }
    }

    /// Async convenience overload loading the synced RoastSee / Kaffelogic cache snapshot from
    /// `coffeeHubLabRoastCacheStore` before projecting `beans(...)`.
    public static func beans(
        batches: [BatchBalance],
        beanMetadata: [String: BeanMetadata],
        batchMetadata: [String: BatchMetadata] = [:],
        preparation: BeanPreparationDose? = nil,
        query: String = "",
        includeEmpty: Bool = false,
        storageStatus: String? = nil,
        offset: Int = 0,
        limit: Int = 10,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        metadataAvailable: Bool = true,
        preparationAvailable: Bool = true,
        curveNames: [String: String] = [:],
        defaultBean: DefaultBeanConfig? = nil,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs(),
        coffeeHubLabRoastCacheStore: CoffeeHubLabRoastCacheStore?
    ) async -> String {
        let cache = await coffeeHubLabRoastCacheStore?.snapshot()
        return beans(
            batches: batches,
            beanMetadata: beanMetadata,
            batchMetadata: batchMetadata,
            preparation: preparation,
            query: query,
            includeEmpty: includeEmpty,
            storageStatus: storageStatus,
            offset: offset,
            limit: limit,
            todayEpochDay: todayEpochDay,
            metadataAvailable: metadataAvailable,
            preparationAvailable: preparationAvailable,
            curveNames: curveNames,
            defaultBean: defaultBean,
            capturedAtEpochMs: capturedAtEpochMs,
            coffeeHubCache: cache
        )
    }

    public static func beanDetail(
        batchId: String,
        batches: [BatchBalance],
        beanMetadata: [String: BeanMetadata],
        batchMetadata: [String: BatchMetadata] = [:],
        preparation: BeanPreparationDose? = nil,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        metadataAvailable: Bool = true,
        preparationAvailable: Bool = true,
        curveNames: [String: String] = [:],
        defaultBean: DefaultBeanConfig? = nil,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs(),
        coffeeHubCache: CoffeeHubLabRoastCacheSnapshot? = nil
    ) -> String {
        guard !batchId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, validBeanId(batchId) else {
            return invalidArgumentsJSON()
        }
        if batchMetadata[batchId]?.deleted == true {
            return serializeObject(["status": "not_found", "dataOnly": true])
        }
        let nonDeleted = batches.filter { batchMetadata[$0.batch.id]?.deleted != true }
        guard let item = nonDeleted.first(where: { $0.batch.id == batchId }) else {
            return serializeObject(["status": "not_found", "dataOnly": true])
        }
        let detail = projectBeanBatch(
            item: item,
            meta: beanMetadata[item.batch.bean.id],
            bMeta: batchMetadata[item.batch.id],
            todayEpochDay: todayEpochDay,
            fullText: true,
            curveNames: curveNames,
            defaultBeanId: defaultBean?.beanId,
            coffeeHubCache: coffeeHubCache
        )
        let text = serializeObject([
            "status": "available",
            "capturedAtEpochMs": capturedAtEpochMs,
            "bean": detail,
            "currentPreparation": preparationObject(preparation, beanMetadata: beanMetadata),
            "defaultBean": defaultBeanObject(
                defaultBean,
                nonDeletedBatches: nonDeleted,
                beanMetadata: beanMetadata,
                coffeeHubCache: coffeeHubCache
            ),
            "metadataAvailable": metadataAvailable,
            "preparationAvailable": preparationAvailable,
            "dataOnly": true,
        ])
        return text.utf16.count <= maxBeanDetailChars ? text : unavailableJSON()
    }

    /// Async convenience overload loading the synced RoastSee / Kaffelogic cache snapshot from
    /// `coffeeHubLabRoastCacheStore` before projecting `beanDetail(...)`.
    public static func beanDetail(
        batchId: String,
        batches: [BatchBalance],
        beanMetadata: [String: BeanMetadata],
        batchMetadata: [String: BatchMetadata] = [:],
        preparation: BeanPreparationDose? = nil,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        metadataAvailable: Bool = true,
        preparationAvailable: Bool = true,
        curveNames: [String: String] = [:],
        defaultBean: DefaultBeanConfig? = nil,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs(),
        coffeeHubLabRoastCacheStore: CoffeeHubLabRoastCacheStore?
    ) async -> String {
        let cache = await coffeeHubLabRoastCacheStore?.snapshot()
        return beanDetail(
            batchId: batchId,
            batches: batches,
            beanMetadata: beanMetadata,
            batchMetadata: batchMetadata,
            preparation: preparation,
            todayEpochDay: todayEpochDay,
            metadataAvailable: metadataAvailable,
            preparationAvailable: preparationAvailable,
            curveNames: curveNames,
            defaultBean: defaultBean,
            capturedAtEpochMs: capturedAtEpochMs,
            coffeeHubCache: cache
        )
    }

    public static func beanLedger(
        batches: [BatchBalance],
        events: [InventoryEvent],
        beanMetadata: [String: BeanMetadata] = [:],
        batchMetadata: [String: BatchMetadata] = [:],
        batchId: String? = nil,
        beanId: String? = nil,
        shotId: String? = nil,
        offset: Int = 0,
        limit: Int = 25,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs()
    ) -> String {
        guard validBeanId(batchId), validBeanId(beanId),
              shotId == nil || ExtractionSamplesProjection.isValidShotId(shotId!) else {
            return invalidArgumentsJSON()
        }
        if let batchId, batchMetadata[batchId]?.deleted == true {
            return serializeObject(["status": "not_found", "dataOnly": true])
        }
        var byBatch: [String: BeanBatch] = [:]
        byBatch.reserveCapacity(batches.count)
        for item in batches {
            byBatch[item.batch.id] = item.batch
        }
        let expectedConsumeId = shotId.map { BeanPreparationStore.consumeEventId(shotId: $0) }
        let expectedRevertId = shotId.map { BeanPreparationStore.revertEventId(shotId: $0) }
        let matching = events.reversed().filter { ev in
            if let batchId, ev.batchId != batchId {
                return false
            }
            if batchId == nil && batchMetadata[ev.batchId]?.deleted == true {
                return false
            }
            if let beanId, byBatch[ev.batchId]?.bean.id != beanId {
                return false
            }
            if let expectedConsumeId, let expectedRevertId,
               ev.eventId != expectedConsumeId && ev.eventId != expectedRevertId {
                return false
            }
            return true
        }
        return pagedJSON(
            rows: matching,
            requestedOffset: offset,
            requestedLimit: limit,
            maxLimit: 50,
            maxChars: maxBeanDetailChars,
            capturedAtEpochMs: capturedAtEpochMs
        ) { ev in
            let batch = byBatch[ev.batchId]
            let displayName: String? = batch.map { b in
                let display = beanMetadata[b.bean.id]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                return (display?.isEmpty == false) ? display! : b.bean.name
            }
            let kindName: String
            switch ev.kind {
            case .add: kindName = "ADD"
            case .consume: kindName = "CONSUME"
            case .adjust: kindName = "ADJUST"
            }
            let extractedShotId: String?
            if ev.eventId.hasPrefix("shot-dose:") {
                extractedShotId = String(ev.eventId.dropFirst("shot-dose:".count))
            } else if ev.eventId.hasPrefix("shot-revert:") {
                extractedShotId = String(ev.eventId.dropFirst("shot-revert:".count))
            } else {
                extractedShotId = nil
            }
            var row: [String: Any] = [
                "eventId": prefixUTF16(ev.eventId, 80),
                "batchId": prefixUTF16(ev.batchId, 80),
                "beanId": batch.map { prefixUTF16($0.bean.id, 80) } ?? NSNull(),
                "beanName": displayName.map { prefixUTF16($0, 100) } ?? NSNull(),
                "kind": kindName,
                "deltaGrams": Double(ev.deltaMg) / 1_000.0,
                "balanceGrams": Double(ev.balanceMg) / 1_000.0,
                "reason": ev.reason.map { prefixUTF16($0, 200) } ?? NSNull(),
                "occurredAtEpochMs": ev.occurredAtEpochMs ?? NSNull(),
            ]
            if let extractedShotId {
                row["shotId"] = prefixUTF16(extractedShotId, 80)
            }
            return row
        }
    }

    // MARK: - Curve Sequences & Sequence Documents

    public static func sequences(
        rows: [CurveSequenceDocument],
        query: String = "",
        mode: String? = nil,
        offset: Int = 0,
        limit: Int = 10,
        localSequencesAvailable: Bool = true,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs()
    ) -> String {
        guard validQuery(query), validSequenceMode(mode) else {
            return invalidArgumentsJSON()
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let modeFilter: CurveSequenceDocument.Mode?
        switch mode {
        case "auto-pour": modeFilter = .autoPour
        case "custom-group": modeFilter = .customGroup
        default: modeFilter = nil
        }

        let matching = rows.filter { doc in
            (modeFilter == nil || doc.mode == modeFilter)
                && (trimmed.isEmpty
                    || doc.name.localizedCaseInsensitiveContains(trimmed)
                    || doc.id.localizedCaseInsensitiveContains(trimmed)
                    || doc.brewNote?.localizedCaseInsensitiveContains(trimmed) == true)
        }

        return pagedJSON(
            rows: matching,
            requestedOffset: offset,
            requestedLimit: limit,
            maxLimit: 10,
            maxChars: maxOutputChars,
            capturedAtEpochMs: capturedAtEpochMs,
            extra: ["localSequencesAvailable": localSequencesAvailable]
        ) { doc in
            var obj: [String: Any] = [
                "id": prefixUTF16(doc.id, 80),
                "name": prefixUTF16(doc.name, 100),
                "origin": doc.isPreset ? "preset" : "local",
                "mode": doc.mode.rawValue,
                "targetWeightGrams": doc.targetHundredthsGram > 0 ? Double(doc.targetHundredthsGram) / 100.0 : NSNull(),
                "doseGrams": doc.effectiveDoseTenthsGram.map { Double($0) / 10.0 } ?? NSNull(),
                "totalRuns": doc.totalRunsCount,
                "totalPlannedWaterMl": doc.totalPlannedWaterMl,
                "initialTemperatureC": doc.initialTemperatureC,
                "minTemperatureC": doc.minTemperatureC,
                "maxTemperatureC": doc.maxTemperatureC,
                "estimatedTotalSeconds": doc.estimatedTotalSeconds,
                "maxPressureBar": Double(doc.maxPressureTenthsBar) / 10.0,
                "hasHighPressureChannelingRisk": doc.hasHighPressureChannelingRisk,
                "brewNote": doc.brewNote.map { prefixUTF16($0, 200) } ?? NSNull(),
            ]
            if let c = doc.autoPour {
                obj["autoPour"] = [
                    "pours": c.pours,
                    "waterPerPourMl": c.waterPerPourMl,
                    "firstPourMl": c.firstPourMl ?? NSNull(),
                    "flowMlPerSecond": Double(c.flowTenthsMlPerSecond) / 10.0,
                    "cycleEverySeconds": c.cycleEverySeconds,
                    "firstCycleSeconds": c.firstCycleSeconds ?? NSNull(),
                    "startTemperatureC": c.startTemperatureC,
                    "laterTemperatureC": c.laterTemperatureC ?? NSNull(),
                    "changeAtPour": c.changeAtPour,
                ] as [String: Any]
            }
            if let g = doc.customGroup {
                obj["customGroup"] = [
                    "stepCount": g.steps.count,
                    "groupRepeatCount": g.groupRepeatCount,
                    "stepNames": g.steps.map { prefixUTF16($0.stepName, 60) },
                ] as [String: Any]
            }
            return obj
        }
    }

    public static func sequenceDocument(
        id: String,
        document: CurveSequenceDocument?
    ) -> String {
        guard CurveSequenceDocument.isSequenceId(id) else {
            return invalidArgumentsJSON()
        }
        guard let document, document.id == id else {
            return serializeObject(["status": "not_found", "dataOnly": true])
        }
        guard let encoded = try? document.encode(),
              let raw = try? JSONSerialization.jsonObject(with: Data(encoded.utf8), options: []) as? [String: Any] else {
            return unavailableJSON()
        }
        let result: String
        if document.isPreset {
            guard let fingerprint = try? CurveSequenceDocument.fingerprint(document) else {
                return unavailableJSON()
            }
            var template = raw
            template.removeValue(forKey: "id")
            result = serializeObject([
                "status": "available",
                "origin": "preset",
                "readOnly": true,
                "sourceId": document.id,
                "sourceFingerprint": fingerprint,
                "copyTemplate": template,
                "hasHighPressureChannelingRisk": document.hasHighPressureChannelingRisk,
                "dataOnly": true,
            ])
        } else {
            result = serializeObject([
                "status": "available",
                "origin": "local",
                "readOnly": false,
                "document": raw,
                "hasHighPressureChannelingRisk": document.hasHighPressureChannelingRisk,
                "dataOnly": true,
            ])
        }
        return result.utf16.count <= maxSequenceDocumentChars ? result : unavailableJSON()
    }

    // MARK: - Extraction History

    /// Shared enrichment outputs (physics diagnostics + consistency reports) for a filtered extraction-history page.
    public struct ExtractionHistoryPageEnrichment: Sendable {
        public let physicsDiagnosticsByShotId: [String: ShotPhysicsSummary]
        public let consistencyByShotId: [String: ShotConsistencyReport]

        public init(
            physicsDiagnosticsByShotId: [String: ShotPhysicsSummary] = [:],
            consistencyByShotId: [String: ShotConsistencyReport] = [:]
        ) {
            self.physicsDiagnosticsByShotId = physicsDiagnosticsByShotId
            self.consistencyByShotId = consistencyByShotId
        }
    }

    private static let consistencyPeerScanLimit = 15

    public static func filterExtractionHistoryEntries(
        entries: [BrewJournalEntry],
        shotId: String? = nil,
        curveId: String? = nil,
        beanId: String? = nil,
        beanQuery: String? = nil,
        beanDisplayNames: [String: String] = [:],
        sinceMs: Int64? = nil,
        untilMs: Int64? = nil,
        updatedSinceMs: Int64? = nil,
        selectedHistoryId: String? = nil
    ) -> [BrewJournalEntry] {
        let query = beanQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedShotId = shotId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let normalizedCurveId = curveId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let normalizedBeanId = beanId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let scoped = selectedHistoryId.map { target in entries.filter { $0.observation.id == target } } ?? entries
        return scoped.filter { entry in
            let obs = entry.observation
            let notes = entry.notes
            let effectiveName: String? = {
                if let bId = notes.beanId, let display = beanDisplayNames[bId], !display.isEmpty {
                    return display
                }
                return notes.beanName
            }()
            let obsTs = obs.endedAtMs ?? obs.startedAtMs
            let effectiveUpdatedTs = max(obsTs, notes.notesUpdatedAtMs ?? 0)
            return (normalizedShotId == nil || obs.id == normalizedShotId!)
                && (normalizedCurveId == nil || obs.curveId == normalizedCurveId!)
                && (normalizedBeanId == nil || notes.beanId == normalizedBeanId!)
                && (sinceMs == nil || obs.startedAtMs >= sinceMs!)
                && (untilMs == nil || obs.startedAtMs <= untilMs!)
                && (updatedSinceMs == nil || effectiveUpdatedTs >= updatedSinceMs!)
                && (query.isEmpty
                    || effectiveName?.localizedCaseInsensitiveContains(query) == true
                    || notes.beanName?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    /// Computes smoothed `physicsDiagnostics` and same-curve `consistencyReport` maps for one filtered
    /// page of `extraction_history` / `list_extraction_history`, reusing loaded samples & analyses so
    /// each shot is decoded and analyzed at most once per call (and across calls when cached upstream).
    public static func enrichExtractionHistoryPage(
        entries: [BrewJournalEntry],
        shotId: String? = nil,
        curveId: String? = nil,
        beanId: String? = nil,
        beanQuery: String? = nil,
        beanDisplayNames: [String: String] = [:],
        sinceMs: Int64? = nil,
        untilMs: Int64? = nil,
        updatedSinceMs: Int64? = nil,
        selectedHistoryId: String? = nil,
        offset: Int = 0,
        limit: Int = extractionHistoryDefaultLimit,
        pinnedGhostShotId: String? = nil,
        loadSamples: @Sendable (String) async -> [ShotPoint],
        resolveCurveRef: @Sendable (String) async -> ShotPhysicsCurveReference?,
        analyzePhysics: (@Sendable ([ShotPoint], ShotPhysicsCurveReference?, String) async -> ShotPhysicsAnalysis)? = nil
    ) async -> ExtractionHistoryPageEnrichment {
        let matching = filterExtractionHistoryEntries(
            entries: entries,
            shotId: shotId,
            curveId: curveId,
            beanId: beanId,
            beanQuery: beanQuery,
            beanDisplayNames: beanDisplayNames,
            sinceMs: sinceMs,
            untilMs: untilMs,
            updatedSinceMs: updatedSinceMs,
            selectedHistoryId: selectedHistoryId
        )
        let clampedOffset = min(max(offset, 0), 500)
        let clampedLimit = min(max(limit, 1), extractionHistoryMaxLimit)
        let pageEntries = Array(matching.dropFirst(clampedOffset).prefix(clampedLimit))
        guard !pageEntries.isEmpty else { return ExtractionHistoryPageEnrichment() }

        var sampleCache: [String: [ShotPoint]] = [:]
        var curveCache: [String: ShotPhysicsCurveReference?] = [:]
        var analysisCache: [String: ShotPhysicsAnalysis] = [:]

        func cachedSamples(for id: String) async -> [ShotPoint] {
            if let existing = sampleCache[id] {
                return existing
            }
            let loaded = await loadSamples(id)
            sampleCache[id] = loaded
            return loaded
        }

        func cachedCurveRef(for cId: String) async -> ShotPhysicsCurveReference? {
            if let existing = curveCache[cId] {
                return existing
            }
            let resolved = await resolveCurveRef(cId)
            curveCache[cId] = resolved
            return resolved
        }

        func cachedAnalysis(for id: String, curveId cId: String, points: [ShotPoint]) async -> ShotPhysicsAnalysis {
            if let existing = analysisCache[id] {
                return existing
            }
            let curveRef = await cachedCurveRef(for: cId)
            let analysis: ShotPhysicsAnalysis
            if let analyzePhysics {
                analysis = await analyzePhysics(points, curveRef, id)
            } else {
                analysis = ShotPhysicsDiagnostics.analyze(points: points, curve: curveRef)
            }
            analysisCache[id] = analysis
            return analysis
        }

        func hasMinimumValidConsistencySamples(_ points: [ShotPoint]) -> Bool {
            guard points.count >= 2 else { return false }
            return points.contains { $0.pressureTenthsBar > 0 || $0.machineFlowTenthsMlPerSecond > 0 }
        }

        func normalizedNonEmpty(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }

        func makeConsistencyInput(for entry: BrewJournalEntry, points: [ShotPoint], analysis: ShotPhysicsAnalysis) -> ConsistencyShotInput {
            let obs = entry.observation
            return ConsistencyShotInput(
                id: obs.id,
                curveId: obs.curveId,
                beanId: normalizedNonEmpty(entry.notes.beanId),
                startedAtMs: obs.startedAtMs,
                elapsedMs: obs.elapsedMs,
                status: obs.status,
                points: points,
                analysis: analysis,
                finalWeightHundredthsGram: obs.weightHundredthsGram
            )
        }

        // Pre-group ended candidate peers by normalized curveId (newest first) across ALL entries.
        var endedPeersByCurve: [String: [BrewJournalEntry]] = [:]
        for entry in entries where entry.observation.status == .ended {
            guard let cId = normalizedNonEmpty(entry.observation.curveId) else { continue }
            endedPeersByCurve[cId, default: []].append(entry)
        }
        for (cId, list) in endedPeersByCurve {
            endedPeersByCurve[cId] = list.sorted { lhs, rhs in
                if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                    return lhs.observation.startedAtMs > rhs.observation.startedAtMs
                }
                return lhs.observation.id > rhs.observation.id
            }
        }

        let normalizedPinnedGhostId = normalizedNonEmpty(pinnedGhostShotId)
        var physicsResult: [String: ShotPhysicsSummary] = [:]
        var consistencyResult: [String: ShotConsistencyReport] = [:]

        for entry in pageEntries {
            let sId = entry.observation.id
            let points = await cachedSamples(for: sId)
            guard !points.isEmpty else { continue }
            let analysis = await cachedAnalysis(for: sId, curveId: entry.observation.curveId, points: points)
            physicsResult[sId] = analysis.summary

            guard hasMinimumValidConsistencySamples(points),
                  let targetCurveId = normalizedNonEmpty(entry.observation.curveId) else {
                continue
            }
            let sameCurvePeers = (endedPeersByCurve[targetCurveId] ?? []).filter { $0.observation.id != sId }
            guard !sameCurvePeers.isEmpty else {
                consistencyResult[sId] = .insufficientBaseline()
                continue
            }

            let targetInput = makeConsistencyInput(for: entry, points: points, analysis: analysis)
            let validPinnedId: String? = (normalizedPinnedGhostId != nil && normalizedPinnedGhostId != sId)
                ? normalizedPinnedGhostId
                : nil

            // Tier 1: Same-curve ended pinned Ghost benchmark.
            var resolvedReport: ShotConsistencyReport?
            if let validPinnedId,
               let ghostEntry = sameCurvePeers.first(where: { $0.observation.id == validPinnedId }) {
                let ghostPoints = await cachedSamples(for: ghostEntry.observation.id)
                if hasMinimumValidConsistencySamples(ghostPoints) {
                    let ghostAnalysis = await cachedAnalysis(
                        for: ghostEntry.observation.id,
                        curveId: ghostEntry.observation.curveId,
                        points: ghostPoints
                    )
                    let ghostInput = makeConsistencyInput(for: ghostEntry, points: ghostPoints, analysis: ghostAnalysis)
                    let report = ShotConsistencyScorer.scoreSingle(
                        target: targetInput,
                        historyCandidates: [ghostInput],
                        pinnedGhostShotId: validPinnedId
                    )
                    if report.baselineKind == .pinnedGhost {
                        resolvedReport = report
                    }
                }
            }

            // Tier 2: Up to 5 recent ended valid peers on the same curve (same bean preferred, cross-bean fallback).
            if resolvedReport == nil {
                let targetBeanId = normalizedNonEmpty(entry.notes.beanId)
                let nonGhostPeers = sameCurvePeers.filter { $0.observation.id != validPinnedId }

                func collectValidCandidates(from pool: [BrewJournalEntry]) async -> [ConsistencyShotInput] {
                    var collected: [ConsistencyShotInput] = []
                    collected.reserveCapacity(ShotConsistencyScorer.maxRecentBaselineCount)
                    var scanned = 0
                    for peer in pool {
                        if collected.count >= ShotConsistencyScorer.maxRecentBaselineCount || scanned >= consistencyPeerScanLimit {
                            break
                        }
                        scanned += 1
                        let peerPoints = await cachedSamples(for: peer.observation.id)
                        guard hasMinimumValidConsistencySamples(peerPoints) else { continue }
                        let peerAnalysis = await cachedAnalysis(
                            for: peer.observation.id,
                            curveId: peer.observation.curveId,
                            points: peerPoints
                        )
                        collected.append(makeConsistencyInput(for: peer, points: peerPoints, analysis: peerAnalysis))
                    }
                    return collected
                }

                var candidates: [ConsistencyShotInput] = []
                if let targetBeanId {
                    let sameBeanPeers = nonGhostPeers.filter {
                        normalizedNonEmpty($0.notes.beanId) == targetBeanId
                    }
                    candidates = await collectValidCandidates(from: sameBeanPeers)
                }
                if candidates.isEmpty {
                    candidates = await collectValidCandidates(from: nonGhostPeers)
                }
                resolvedReport = ShotConsistencyScorer.scoreSingle(
                    target: targetInput,
                    historyCandidates: candidates,
                    pinnedGhostShotId: validPinnedId
                )
            }

            consistencyResult[sId] = resolvedReport ?? .insufficientBaseline()
        }

        return ExtractionHistoryPageEnrichment(
            physicsDiagnosticsByShotId: physicsResult,
            consistencyByShotId: consistencyResult
        )
    }

    public static func extractionHistory(
        entries: [BrewJournalEntry],
        shotId: String? = nil,
        curveId: String? = nil,
        beanId: String? = nil,
        beanQuery: String? = nil,
        offset: Int = 0,
        limit: Int = extractionHistoryDefaultLimit,
        maxLimit: Int = extractionHistoryMaxLimit,
        beanDisplayNames: [String: String] = [:],
        curveDisplayNames: [String: String] = [:],
        physicsDiagnosticsByShotId: [String: ShotPhysicsSummary] = [:],
        consistencyByShotId: [String: ShotConsistencyReport] = [:],
        sinceMs: Int64? = nil,
        untilMs: Int64? = nil,
        updatedSinceMs: Int64? = nil,
        selectedHistoryId: String? = nil,
        focusedShotId: String? = nil,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs()
    ) -> String {
        let normalizedShotId = shotId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let normalizedCurveId = curveId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let normalizedBeanId = beanId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let normalizedBeanQuery = beanQuery?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let normalizedShotId, !ExtractionSamplesProjection.isValidShotId(normalizedShotId) {
            return invalidArgumentsJSON(detail: "Invalid shotId format.")
        }
        guard validCurveId(normalizedCurveId),
              validBeanId(normalizedBeanId),
              validQuery(normalizedBeanQuery ?? ""),
              (sinceMs == nil || sinceMs! >= 0),
              (untilMs == nil || untilMs! >= 0),
              (sinceMs == nil || untilMs == nil || untilMs! >= sinceMs!),
              (updatedSinceMs == nil || updatedSinceMs! >= 0) else {
            return invalidArgumentsJSON(detail: "Invalid filter value in extraction_history arguments.")
        }
        func resolvedBeanName(_ notes: BrewJournalNotes) -> String? {
            if let bId = notes.beanId, let display = beanDisplayNames[bId], !display.isEmpty {
                return display
            }
            return notes.beanName
        }
        func resolvedCurveName(_ rawCurveId: String) -> String? {
            if let display = curveDisplayNames[rawCurveId]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !display.isEmpty {
                return display
            }
            if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(rawCurveId),
               let spec = AdvancedCurveCatalog.template(for: rawCurveId) {
                return spec.name(localeIsZh: true)
            }
            switch rawCurveId {
            case ShotHistoryStore.manualCurveId:
                return "手动拉杆"
            case ShotHistoryStore.leverAutoCurveId:
                return "右拨杆自动"
            default:
                return nil
            }
        }
        func resolvedSlotLabel(_ slot: Int?) -> String? {
            guard let slot else { return nil }
            switch slot {
            case 1: return "A"
            case 2: return "B"
            case 3: return "C"
            case 4: return "D"
            case 5: return "E"
            case 6: return "left_lever_manual"
            case 7: return "app_custom"
            case 8: return "preset_8"
            case 9: return "right_lever_auto"
            default: return nil
            }
        }

        let matching = filterExtractionHistoryEntries(
            entries: entries,
            shotId: normalizedShotId,
            curveId: normalizedCurveId,
            beanId: normalizedBeanId,
            beanQuery: normalizedBeanQuery,
            beanDisplayNames: beanDisplayNames,
            sinceMs: sinceMs,
            untilMs: untilMs,
            updatedSinceMs: updatedSinceMs,
            selectedHistoryId: selectedHistoryId
        )

        let isUnfiltered = normalizedShotId == nil
            && normalizedCurveId == nil
            && normalizedBeanId == nil
            && normalizedBeanQuery == nil
            && sinceMs == nil
            && untilMs == nil
            && updatedSinceMs == nil
            && selectedHistoryId == nil

        var extra: [String: Any] = [
            "unfilteredTotal": entries.count,
        ]
        if let focused = focusedShotId?.trimmingCharacters(in: .whitespacesAndNewlines), !focused.isEmpty {
            extra["focusedShotId"] = focused
        }
        if let scopedId = selectedHistoryId?.trimmingCharacters(in: .whitespacesAndNewlines), !scopedId.isEmpty {
            extra["scopedShotId"] = scopedId
            extra["scopeLimited"] = true
        }
        if matching.isEmpty && !entries.isEmpty && !isUnfiltered {
            extra["hint"] = "0 matches for the supplied filters out of \(entries.count) total stored shots. Avoid guessing filters; call extraction_history({}) once without filters if you need all \(entries.count) shots."
        }

        return pagedJSON(
            rows: matching,
            requestedOffset: offset,
            requestedLimit: limit,
            maxLimit: max(1, min(maxLimit, extractionHistoryMaxLimit)),
            maxChars: maxExtractionHistoryOutputChars,
            capturedAtEpochMs: capturedAtEpochMs,
            extra: extra,
            flagAllRecordsReturnedWhenComplete: isUnfiltered
        ) { entry in
            let obs = entry.observation
            let notes = entry.notes
            let effectiveName = resolvedBeanName(notes)
            let hasNotes = notes.beanId != nil || notes.doseMg != nil
                || !notes.grind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !notes.curveExpectation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !notes.taste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !notes.nextAdjustment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || notes.rating != nil

            let observedDuration: Any
            if obs.machineTimingInterrupted == true {
                observedDuration = NSNull()
            } else if let seconds = obs.observedMachineElapsedSeconds {
                observedDuration = seconds
            } else {
                observedDuration = NSNull()
            }
            let preInterruption: Any
            if obs.machineTimingInterrupted == true, let seconds = obs.observedMachineElapsedSeconds {
                preInterruption = seconds
            } else {
                preInterruption = NSNull()
            }

            func optTrimmed(_ raw: String, maxChars: Int) -> Any {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? NSNull() : prefixUTF16(t, maxChars)
            }

            return [
                "shotId": obs.id,
                "startedAtEpochMs": obs.startedAtMs,
                "endedAtEpochMs": obs.endedAtMs ?? NSNull(),
                "elapsedMs": obs.elapsedMs ?? NSNull(),
                "status": obs.status.rawValue,
                "stopReason": optTrimmed(obs.reason ?? "", maxChars: 120),
                "curveId": prefixUTF16(obs.curveId, 80),
                "curveName": resolvedCurveName(obs.curveId).map { prefixUTF16($0, 100) } ?? NSNull(),
                "slot": obs.slot ?? NSNull(),
                "slotLabel": resolvedSlotLabel(obs.slot) ?? NSNull(),
                "observedDurationSeconds": observedDuration,
                "preInterruptionMachineElapsedSeconds": preInterruption,
                "machineTimingInterrupted": obs.machineTimingInterrupted ?? NSNull(),
                "finalWeightGrams": obs.weightHundredthsGram.map { Double($0) / 100.0 } ?? NSNull(),
                "beanId": notes.beanId.map { prefixUTF16($0, 80) } ?? NSNull(),
                "beanName": effectiveName.map { prefixUTF16($0, 100) } ?? NSNull(),
                "doseGrams": notes.doseMg.map { Double($0) / 1_000.0 } ?? NSNull(),
                "grind": optTrimmed(notes.grind, maxChars: 120),
                "curveExpectation": optTrimmed(notes.curveExpectation, maxChars: 160),
                "taste": optTrimmed(notes.taste, maxChars: 200),
                "nextAdjustment": optTrimmed(notes.nextAdjustment, maxChars: 200),
                "rating": notes.rating ?? NSNull(),
                "notesUpdatedAtMs": notes.notesUpdatedAtMs ?? NSNull(),
                "hasReviewNotes": hasNotes,
                ShotPhysicsSummary.JSONKey.physicsDiagnostics: physicsDiagnosticsByShotId[obs.id].map(physicsDiagnosticsObject) ?? NSNull(),
                ShotConsistencyReport.JSONKey.consistencyReport: consistencyByShotId[obs.id].map(consistencyReportObject) ?? NSNull(),
            ]
        }
    }

    /// Canonical 1:1 JSON projection for `ShotPhysicsSummary` shared across HOYI.AI (`extraction_history` /
    /// `extraction_samples`) and Open MCP (`list_extraction_history` / `get_extraction_samples`).
    public static func physicsDiagnosticsObject(_ summary: ShotPhysicsSummary) -> [String: Any] {
        func rounded(_ value: Double?, decimals: Int) -> Any {
            guard let value, value.isFinite else { return NSNull() }
            let scale = pow(10.0, Double(decimals))
            let roundedValue = (value * scale).rounded() / scale
            return NSNumber(value: roundedValue == -0.0 ? 0.0 : roundedValue)
        }

        let transitions: [[String: Any]] = summary.estimatedStageTransitions.map { item in
            [
                "stageIndex": item.stageIndex,
                "controlMode": item.controlMode,
                "targetValue": rounded(item.targetValue, decimals: 1),
                "thresholdWaterMl": rounded(item.thresholdWaterMl, decimals: 1),
                "startSeconds": rounded(item.startSeconds, decimals: 2),
                "endSeconds": rounded(item.endSeconds, decimals: 2),
                "meanPressureBar": rounded(item.meanPressureBar, decimals: 2),
                "meanWaterFlowMlPerSec": rounded(item.meanWaterFlowMlPerSec, decimals: 2),
                "meanTemperatureC": rounded(item.meanTemperatureC, decimals: 2),
                "sampleCount": item.sampleCount,
                "estimationBasis": item.estimationBasis,
            ]
        }

        return [
            ShotPhysicsSummary.JSONKey.firstDripSeconds: rounded(summary.firstDripSeconds, decimals: 2),
            ShotPhysicsSummary.JSONKey.machinePlusPuckRetentionMl: rounded(summary.machinePlusPuckRetentionMl, decimals: 1),
            ShotPhysicsSummary.JSONKey.meanPuckResistance: rounded(summary.meanPuckResistance, decimals: 2),
            ShotPhysicsSummary.JSONKey.resistanceSlopePerSec: rounded(summary.resistanceSlopePerSec, decimals: 4),
            ShotPhysicsSummary.JSONKey.transientChannelSpikeCount: summary.transientChannelSpikeCount,
            ShotPhysicsSummary.JSONKey.peakChannelSpikeSeconds: rounded(summary.peakChannelSpikeSeconds, decimals: 2),
            ShotPhysicsSummary.JSONKey.steadyStateTempMeanC: rounded(summary.steadyStateTempMeanC, decimals: 2),
            ShotPhysicsSummary.JSONKey.steadyStateTempDriftC: rounded(summary.steadyStateTempDriftC, decimals: 2),
            ShotPhysicsSummary.JSONKey.estimatedStageTransitions: transitions,
            ShotPhysicsSummary.JSONKey.hasScaleNetBeverageEvidence: summary.hasScaleNetBeverageEvidence,
            ShotPhysicsSummary.JSONKey.effectiveSampleCount: summary.effectiveSampleCount,
            ShotPhysicsSummary.JSONKey.caveat: summary.caveat,
        ]
    }

    /// Canonical 1:1 JSON projection for `ShotConsistencyReport` shared across HOYI.AI
    /// (`extraction_history`) and Open MCP (`list_extraction_history`).
    public static func consistencyReportObject(_ report: ShotConsistencyReport) -> [String: Any] {
        func rounded(_ value: Double?, decimals: Int) -> Any {
            guard let value, value.isFinite else { return NSNull() }
            let scale = pow(10.0, Double(decimals))
            let roundedValue = (value * scale).rounded() / scale
            return NSNumber(value: roundedValue == -0.0 ? 0.0 : roundedValue)
        }

        let isInsufficient = report.baselineKind == .insufficientBaseline
        let scoreValue: Any = isInsufficient
            ? NSNull()
            : (report.score.map { min(100, max(0, $0)) } ?? NSNull())
        let baselineShotIds: [String] = isInsufficient
            ? []
            : report.baselineShotIds.map { prefixUTF16($0, 80) }
        let baselineSampleCount: Int = isInsufficient ? 0 : max(0, report.baselineSampleCount)
        let factorsJSON: [[String: Any]] = isInsufficient
            ? []
            : report.factors.map { factor in
                [
                    ShotConsistencyReport.JSONKey.factorId: prefixUTF16(factor.id, 64),
                    ShotConsistencyReport.JSONKey.factorScore: min(100, max(0, factor.score)),
                    ShotConsistencyReport.JSONKey.factorDeltaValue: rounded(factor.deltaValue, decimals: 3),
                    ShotConsistencyReport.JSONKey.factorUnit: prefixUTF16(factor.unit, 32),
                    ShotConsistencyReport.JSONKey.factorSummaryZh: prefixUTF16(factor.summaryZh, 160),
                    ShotConsistencyReport.JSONKey.factorSummaryEn: prefixUTF16(factor.summaryEn, 160),
                ]
            }

        return [
            ShotConsistencyReport.JSONKey.score: scoreValue,
            ShotConsistencyReport.JSONKey.baselineKind: report.baselineKind.rawValue,
            ShotConsistencyReport.JSONKey.baselineShotIds: baselineShotIds,
            ShotConsistencyReport.JSONKey.baselineSampleCount: baselineSampleCount,
            ShotConsistencyReport.JSONKey.baselineLabelZh: prefixUTF16(report.baselineLabelZh, 120),
            ShotConsistencyReport.JSONKey.baselineLabelEn: prefixUTF16(report.baselineLabelEn, 120),
            ShotConsistencyReport.JSONKey.factors: factorsJSON,
        ]
    }

    /// Formats a revealed `BlindCuppingSession` into a concise, untrusted-data-bounded prompt
    /// context suitable for `openAiWorkbench(initialPrompt:)`.
    /// Hard anti-spoiler guard: returns `nil` whenever `session.phase != .revealed`.
    public static func blindCuppingSummaryPromptContext(
        session: BlindCuppingSession,
        localeIsZh: Bool
    ) -> String? {
        guard session.phase == .revealed else {
            return nil
        }

        let posixLocale = Locale(identifier: "en_US_POSIX")
        let visibleCups = BlindCuppingPresentationModel.visibleCups(for: session)

        let shortId = sanitizeUntrustedBlockField(session.shortId, maxUnits: 32) ?? "unknown"
        let sourceModeText: String
        switch session.sourceMode {
        case .liveBrew:
            sourceModeText = localeIsZh ? "现场顺序盲测" : "Live sequential blind brew"
        case .historyPick:
            sourceModeText = localeIsZh ? "历史挑杯盲评" : "History blind cupping"
        }
        let variableTitle = session.controlVariable.displayTitle(localeIsZh: localeIsZh)

        let safeBeanName = sanitizeUntrustedBlockField(session.beanName, maxUnits: 100)
        let safeBeanId = sanitizeUntrustedBlockField(session.beanId, maxUnits: 80)
        let beanLineValue: String
        if let safeBeanName, let safeBeanId {
            beanLineValue = localeIsZh ? "\(safeBeanName)（beanId: \(safeBeanId)）" : "\(safeBeanName) (beanId: \(safeBeanId))"
        } else if let safeBeanName {
            beanLineValue = safeBeanName
        } else if let safeBeanId {
            beanLineValue = "beanId: \(safeBeanId)"
        } else {
            beanLineValue = localeIsZh ? "未关联" : "Unspecified"
        }

        let preferredLineValue: String = {
            if let preferredCup = visibleCups.first(where: \.isPreferred) {
                let code = sanitizeUntrustedBlockField(preferredCup.blindCode, maxUnits: 16) ?? preferredCup.blindCode
                if let label = sanitizeUntrustedBlockField(preferredCup.revealedVariableLabel, maxUnits: 120) {
                    return localeIsZh ? "杯 \(code)（\(label)）" : "Cup \(code) (\(label))"
                }
                return localeIsZh ? "杯 \(code)" : "Cup \(code)"
            }
            if let code = sanitizeUntrustedBlockField(session.preferredCupCode, maxUnits: 16) {
                return localeIsZh ? "杯 \(code)" : "Cup \(code)"
            }
            return localeIsZh ? "未选择" : "None selected"
        }()

        var bodyLines: [String] = []
        if localeIsZh {
            bodyLines.append("实验编号：\(shortId)")
            bodyLines.append("来源模式：\(sourceModeText)")
            bodyLines.append("控制变量：\(variableTitle)")
            bodyLines.append("咖啡豆：\(beanLineValue)")
            if let baseline = sanitizeUntrustedBlockField(session.baselineSummary, maxUnits: 200) {
                bodyLines.append("固定基准：\(baseline)")
            }
            bodyLines.append("随机杯序：\(session.shuffled ? "是" : "否")")
            bodyLines.append("偏好杯：\(preferredLineValue)")
            if let conclusion = sanitizeUntrustedBlockField(session.conclusionSummary, maxUnits: 240) {
                bodyLines.append("实验结论：\(conclusion)")
            }
            bodyLines.append("各杯揭晓明细：")
        } else {
            bodyLines.append("Session: \(shortId)")
            bodyLines.append("Source mode: \(sourceModeText)")
            bodyLines.append("Controlled variable: \(variableTitle)")
            bodyLines.append("Bean: \(beanLineValue)")
            if let baseline = sanitizeUntrustedBlockField(session.baselineSummary, maxUnits: 200) {
                bodyLines.append("Fixed baseline: \(baseline)")
            }
            bodyLines.append("Shuffled order: \(session.shuffled ? "Yes" : "No")")
            bodyLines.append("Preferred cup: \(preferredLineValue)")
            if let conclusion = sanitizeUntrustedBlockField(session.conclusionSummary, maxUnits: 240) {
                bodyLines.append("Conclusion: \(conclusion)")
            }
            bodyLines.append("Revealed cups:")
        }

        if visibleCups.isEmpty {
            bodyLines.append(localeIsZh ? "- 暂无杯位记录" : "- None")
        } else {
            for cup in visibleCups {
                let code = sanitizeUntrustedBlockField(cup.blindCode, maxUnits: 16) ?? "?"
                var segments: [String] = []

                if let variableLabel = sanitizeUntrustedBlockField(cup.revealedVariableLabel, maxUnits: 120) {
                    segments.append(localeIsZh ? "变量=\(variableLabel)" : "variable=\(variableLabel)")
                }
                if let curveId = sanitizeUntrustedBlockField(cup.revealedCurveId, maxUnits: 80) {
                    segments.append(localeIsZh ? "曲线=\(curveId)" : "curve=\(curveId)")
                }
                if let tempC = cup.revealedTemperatureC {
                    segments.append(localeIsZh ? "水温=\(tempC)°C" : "temp=\(tempC)°C")
                }
                if let shotId = sanitizeUntrustedBlockField(cup.shotId ?? cup.snapshot?.shotId, maxUnits: 80) {
                    segments.append(localeIsZh ? "萃取记录=\(shotId)" : "shotId=\(shotId)")
                }
                if let snapshot = cup.snapshot {
                    if let elapsedMs = snapshot.elapsedMs, elapsedMs >= 0 {
                        let secs = String(format: "%.1fs", locale: posixLocale, Double(elapsedMs) / 1_000.0)
                        segments.append(localeIsZh ? "时长=\(secs)" : "duration=\(secs)")
                    }
                    if let weight = snapshot.finalWeightHundredthsGram, weight >= 0 {
                        let grams = String(format: "%.1f g", locale: posixLocale, Double(weight) / 100.0)
                        segments.append(localeIsZh ? "液重=\(grams)" : "yield=\(grams)")
                    }
                    if let peak = snapshot.peakPressureBar, peak.isFinite {
                        let bar = String(format: "%.1f bar", locale: posixLocale, peak)
                        segments.append(localeIsZh ? "峰值压力=\(bar)" : "peakPressure=\(bar)")
                    }
                    if let resistance = snapshot.meanResistance, resistance.isFinite {
                        let res = String(format: "%.2f bar/(mL/s)", locale: posixLocale, resistance)
                        segments.append(localeIsZh ? "平均阻力=\(res)" : "meanResistance=\(res)")
                    }
                    if let consistency = snapshot.consistencyScore {
                        let clamped = min(100, max(0, consistency))
                        segments.append(localeIsZh ? "复现度=\(clamped)/100" : "consistency=\(clamped)/100")
                    }
                }
                if let rating = cup.rating {
                    segments.append(localeIsZh ? "评分=\(rating)/5" : "rating=\(rating)/5")
                }
                let safeTags = cup.flavorTags
                    .prefix(12)
                    .compactMap { sanitizeUntrustedBlockField($0, maxUnits: 40) }
                if !safeTags.isEmpty {
                    let joined = safeTags.joined(separator: localeIsZh ? "、" : ", ")
                    segments.append(localeIsZh ? "风味=\(joined)" : "tags=\(joined)")
                }
                if let note = sanitizeUntrustedBlockField(cup.tastingNote, maxUnits: 240) {
                    segments.append(localeIsZh ? "品鉴笔记=\(note)" : "note=\(note)")
                }

                let details = segments.isEmpty
                    ? (localeIsZh ? "暂无明细" : "no details")
                    : segments.joined(separator: " | ")
                if localeIsZh {
                    let preferredMarker = cup.isPreferred ? " [偏好]" : ""
                    bodyLines.append("- 杯 \(code)\(preferredMarker)：\(details)")
                } else {
                    let preferredMarker = cup.isPreferred ? " [Preferred]" : ""
                    bodyLines.append("- Cup \(code)\(preferredMarker): \(details)")
                }
            }
        }

        let boundedBody = joinBoundedLines(bodyLines, maxUnits: maxBlindCuppingPromptBodyChars)
        let leadIn = localeIsZh
            ? "请结合以下已揭晓的控变量盲测记录，分析被测变量对萃取参数与杯测风味的影响，并给出下一杯的具体调参方向。"
            : "Please analyze the revealed controlled-variable blind cupping result below, correlate the tested variable with extraction metrics and cup flavor, and recommend concrete next-cup dial-in adjustments."

        return """
        \(leadIn)

        \(blindCuppingResultOpeningTag)
        \(boundedBody)
        \(blindCuppingResultClosingTag)
        """
    }

    // MARK: - Current Status & Machine Context

    public static func currentStatus(
        machine: MachineStatusSnapshot,
        scale: ScaleStatusSnapshot,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs()
    ) -> String {
        var machineObj: [String: Any] = [
            "connectionStatus": machine.connectionStatus,
            "connectionState": machine.connectionState,
            "ageMs": machine.telemetryAgeMs ?? NSNull(),
            "telemetryAgeMs": machine.telemetryAgeMs ?? NSNull(),
            "fresh": machine.telemetryFresh,
            "telemetryFresh": machine.telemetryFresh,
            "observedMode": machine.observedMode,
            "brewing": machine.brewing,
            "sleepState": machine.sleepState,
            "asleep": machine.asleep ?? NSNull(),
        ]
        if machine.telemetryFresh {
            if let v = machine.brewTemperatureC { machineObj["brewTemperatureC"] = v }
            if let v = machine.brewPressureBar { machineObj["brewPressureBar"] = v }
            if let v = machine.steamTemperatureC { machineObj["steamTemperatureC"] = v }
            if let v = machine.steamPressureBar { machineObj["steamPressureBar"] = v }
            if let v = machine.machineFlowMlPerSecond { machineObj["machineFlowMlPerSecond"] = v }
            if let v = machine.waterMl { machineObj["waterMl"] = v }
            if let v = machine.machineElapsedSeconds { machineObj["machineElapsedSeconds"] = v }
        }
        writeAlarmFields(into: &machineObj, alarmBits: machine.activeAlarmBits)

        let scaleObj: [String: Any] = [
            "connectionStatus": scale.connectionStatus,
            "connectionState": scale.connectionState,
            "ageMs": scale.telemetryAgeMs ?? NSNull(),
            "telemetryAgeMs": scale.telemetryAgeMs ?? NSNull(),
            "fresh": scale.telemetryFresh,
            "telemetryFresh": scale.telemetryFresh,
            "weightGrams": (scale.telemetryFresh ? scale.weightGrams : nil) ?? NSNull(),
            "flowGramsPerSecond": (scale.telemetryFresh ? scale.flowGramsPerSecond : nil) ?? NSNull(),
            "batteryPercent": (scale.telemetryFresh ? scale.batteryPercent : nil) ?? NSNull(),
        ]
        return serializeObject([
            "status": "available",
            "capturedAtEpochMs": capturedAtEpochMs,
            "machine": machineObj,
            "scale": scaleObj,
            "dataOnly": true,
        ])
    }

    public static func machineContext(
        _ context: MachineContextSnapshot,
        capturedAtEpochMs: Int64 = BeanClock.defaultEpochMs()
    ) -> String {
        let settingsObj: [String: Any]
        if let s = context.settings {
            let pressureBit = (s.flags & 0x80) != 0
            let flowBit = (s.flags & 0x40) != 0
            let leverMode: String
            if pressureBit && flowBit { leverMode = "pressure_and_flow" }
            else if pressureBit { leverMode = "pressure" }
            else if flowBit { leverMode = "flow" }
            else { leverMode = "off" }

            settingsObj = [
                "fresh": true,
                "ageMs": context.settingsAgeMs ?? NSNull(),
                "firmware": "\(s.firmwareMajor).\(s.firmwareMinor).\(s.firmwarePatch)",
                "brewTargetC": s.brewTemperatureC,
                "brewHeating": s.brewHeating,
                "brewCompensationC": Double(s.brewCompensationTenthsC) / 10.0,
                "steamTargetC": s.steamTemperatureC,
                "steamHeating": s.steamHeating,
                "runMode": s.studioMode ? "studio" : "cafe",
                "waterSupply": s.pipedWaterSupply ? "piped" : "tank",
                "leverMode": leverMode,
                "lightOn": s.lightEnabled,
                "sleepScheduleEnabled": s.sleepScheduleEnabled,
                "standbyMinutes": s.standbyMinutes,
                "standbyTemperatureC": s.standbyTemperatureC,
                "cupCount": s.cupCount,
                "filterInstalled": s.filterInstalled ?? NSNull(),
                "activeAlarmBits": context.alarmBits.map { Int($0) } ?? NSNull(),
            ]
        } else {
            settingsObj = [
                "fresh": false,
                "ageMs": context.settingsAgeMs ?? NSNull(),
            ]
        }

        let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        let sleepObj: [String: Any]
        if let weekly = context.weeklySleep {
            let days = weekly.days.enumerated().map { index, day -> [String: Any] in
                [
                    "day": index < dayNames.count ? dayNames[index] : "d\(index)",
                    "enabled": day.enabled,
                    "sleep": String(format: "%02d:%02d", day.time.sleepHour, day.time.sleepMinute),
                    "wake": String(format: "%02d:%02d", day.time.wakeHour, day.time.wakeMinute),
                ]
            }
            sleepObj = [
                "fresh": true,
                "configured": true,
                "days": days,
            ]
        } else if context.sleepUnconfigured {
            sleepObj = ["fresh": true, "configured": false]
        } else {
            sleepObj = ["fresh": false]
        }

        let slots = context.presetSlots.map { slot -> [String: Any] in
            let effectiveKind: String
            let effectiveName: String?
            if let curveId = slot.curveId, DomainProposalTextPolicy.isValidAdvancedPresetCurveId(curveId) {
                effectiveKind = "advanced_preset"
                if let existing = slot.name?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
                    effectiveName = slot.name
                } else {
                    effectiveName = AdvancedCurveCatalog.template(for: curveId)?.name(localeIsZh: true)
                }
            } else {
                effectiveKind = slot.kind
                effectiveName = slot.name
            }
            return [
                "slot": slot.slot,
                "label": slot.label,
                "kind": effectiveKind,
                "curveId": slot.curveId.map { prefixUTF16($0, 80) } ?? NSNull(),
                "name": effectiveName.map { prefixUTF16($0, 100) } ?? NSNull(),
            ]
        }

        var root: [String: Any] = [
            "status": "available",
            "capturedAtEpochMs": capturedAtEpochMs,
            "serviceBound": context.serviceBound,
            "connectionStatus": context.connectionStatus,
            "connectionState": context.connectionState,
            "settings": settingsObj,
            "weeklySleepSchedule": sleepObj,
            "presetSlots": slots,
            "dataOnly": true,
        ]
        writeAlarmFields(into: &root, alarmBits: context.alarmBits)
        return serializeObject(root)
    }

    // MARK: - Internal Helpers

    private static func writeAlarmFields(into dict: inout [String: Any], alarmBits: UInt16?) {
        guard let alarmBits else {
            dict["activeAlarmBits"] = NSNull()
            dict["activeAlarms"] = []
            dict["hasBlockingAlarm"] = false
            return
        }
        let decoded = CoffeeAlarmCatalog.decode(alarmBits)
        dict["activeAlarmBits"] = Int(alarmBits)
        dict["hasBlockingAlarm"] = CoffeeAlarmPolicy.isBlocking(alarmBits)
        dict["activeAlarms"] = decoded.map { alarm -> [String: Any] in
            [
                "bit": alarm.bit,
                "code": alarm.code,
                "key": alarm.key,
                "blocking": alarm.blocking,
                "severity": alarm.severity.rawValue,
                "message": alarm.message,
            ]
        }
    }

    private static func advancedRecipeObject(_ recipe: AdvancedRecipeSummary) -> [String: Any] {
        let stagesJSON: [[String: Any]] = recipe.stages.map { stage in
            var row: [String: Any] = [
                "index": stage.index,
                "name": stage.name,
                "action": stage.action,
                "exitType": stage.exitType,
                "effectiveSafetyTimeoutSeconds": stage.effectiveSafetyTimeoutSeconds,
                "effectiveSafetyWaterMl": stage.effectiveSafetyWaterMl,
            ]
            // Bloom stages MUST NOT emit targetBar or targetMlPerSecond.
            if stage.action != AdvancedCurveProfile.StageAction.bloom.wireKey {
                if let targetBar = stage.targetBar {
                    row["targetBar"] = targetBar
                }
                if let targetMlPerSecond = stage.targetMlPerSecond {
                    row["targetMlPerSecond"] = targetMlPerSecond
                }
            }
            if let exitWeightGrams = stage.exitWeightGrams {
                row["exitWeightGrams"] = exitWeightGrams
            }
            if let exitTimeSeconds = stage.exitTimeSeconds {
                row["exitTimeSeconds"] = exitTimeSeconds
            }
            if let exitWaterMl = stage.exitWaterMl {
                row["exitWaterMl"] = exitWaterMl
            }
            if let safetyTimeoutSeconds = stage.safetyTimeoutSeconds {
                row["safetyTimeoutSeconds"] = safetyTimeoutSeconds
            }
            if let safetyWaterMl = stage.safetyWaterMl {
                row["safetyWaterMl"] = safetyWaterMl
            }
            return row
        }

        return [
            "valueKind": "recipe_settings_not_live_readings",
            "mode": "advanced",
            "schema": recipe.schema,
            "controlMode": recipe.controlMode,
            "requiresScale": recipe.requiresScale,
            "weightCompensationGrams": recipe.weightCompensationGrams,
            "totalSafetyWaterBudgetMl": recipe.totalSafetyWaterBudgetMl,
            "stages": stagesJSON,
        ]
    }

    private static func recipeObject(_ recipe: RecipeSummary) -> [String: Any] {
        let stages = Array(recipe.stages.prefix(4))
        let uniqueModes = Set(stages.map(\.controlMode))
        let controlMode: String
        if uniqueModes.isEmpty || uniqueModes.contains("unknown") {
            controlMode = "unknown"
        } else if uniqueModes.count > 1 {
            controlMode = "mixed"
        } else {
            controlMode = uniqueModes.first ?? "unknown"
        }

        let stagesJSON = stages.enumerated().map { index, stage -> [String: Any] in
            var row: [String: Any] = [
                "index": index + 1,
                "controlMode": stage.controlMode,
                "waterMl": stage.waterMl,
            ]
            if stage.controlMode == "pressure" {
                row["targetBar"] = stage.target ?? NSNull()
            } else if stage.controlMode == "flow" {
                row["targetMlPerSecond"] = stage.target ?? NSNull()
            }
            return row
        }

        return [
            "valueKind": "recipe_settings_not_live_readings",
            "controlMode": controlMode,
            "totalWaterLimitMl": recipe.totalWaterLimitMl,
            "waterLimitSource": recipe.waterLimitSource,
            "configuration": [
                "pressureLogic": recipe.pressureLogic ?? NSNull(),
                "variableFlowLogic": recipe.variableFlowLogic ?? NSNull(),
                "firstSegmentFlowMode": recipe.firstSegmentFlowMode ?? NSNull(),
                "preinfusionSeconds": recipe.preinfusionSeconds ?? NSNull(),
                "firstDurationSeconds": recipe.firstDurationSeconds ?? NSNull(),
                "weightCompensationGrams": recipe.weightCompensationGrams ?? NSNull(),
            ] as [String: Any],
            "stages": stagesJSON,
        ]
    }

    private static func preparationObject(
        _ preparation: BeanPreparationDose?,
        beanMetadata: [String: BeanMetadata]
    ) -> Any {
        guard let dose = preparation else { return NSNull() }
        let display = beanMetadata[dose.beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let prepName = (display?.isEmpty == false) ? display! : dose.beanName
        return [
            "batchId": prefixUTF16(dose.batchId, 80),
            "beanId": prefixUTF16(dose.beanId, 80),
            "beanName": prefixUTF16(prepName, 100),
            "doseGrams": Double(dose.amountMg) / 1_000.0,
            "confirmed": dose.confirmed,
            "attempted": dose.attempted,
            "deductOnBrew": dose.deductOnBrew,
            "stockDeducted": dose.stockDeducted,
            "shotId": dose.shotId.map { prefixUTF16($0, 64) } ?? NSNull(),
            "associated": dose.associated,
        ] as [String: Any]
    }

    private static func defaultBeanObject(
        _ defaultBean: DefaultBeanConfig?,
        nonDeletedBatches: [BatchBalance],
        beanMetadata: [String: BeanMetadata],
        coffeeHubCache: CoffeeHubLabRoastCacheSnapshot? = nil
    ) -> Any {
        guard let defaultBean,
              let match = nonDeletedBatches.first(where: { $0.batch.bean.id == defaultBean.beanId }) else {
            return NSNull()
        }
        let display = beanMetadata[defaultBean.beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (display?.isEmpty == false) ? display! : match.batch.bean.name
        var obj: [String: Any] = [
            "beanId": prefixUTF16(defaultBean.beanId, 80),
            "beanName": prefixUTF16(name, 100),
            "preferredBatchId": defaultBean.preferredBatchId.map { prefixUTF16($0, 80) } ?? NSNull(),
            "doseGrams": defaultBean.doseMg.map { Double($0) / 1_000.0 } ?? NSNull(),
        ]
        let targetBatchId = defaultBean.preferredBatchId ?? match.batch.id
        if let meas = latestMeasurement(forBatchId: targetBatchId, beanId: defaultBean.beanId, in: coffeeHubCache) {
            obj[CoffeeHubJSONKey.labMeasurement] = projectLabMeasurement(meas)
        }
        if let roast = latestRoast(forBatchId: targetBatchId, beanId: defaultBean.beanId, in: coffeeHubCache) {
            obj[CoffeeHubJSONKey.roastRecord] = projectRoastRecord(roast)
        }
        return obj
    }

    private static func projectBeanBatch(
        item: BatchBalance,
        meta: BeanMetadata?,
        bMeta: BatchMetadata?,
        todayEpochDay: Int64,
        fullText: Bool,
        curveNames: [String: String],
        defaultBeanId: String? = nil,
        coffeeHubCache: CoffeeHubLabRoastCacheSnapshot? = nil
    ) -> [String: Any] {
        let batch = item.batch
        let effectiveName = (meta?.displayName.isEmpty == false) ? meta!.displayName : batch.bean.name
        let flavor = (meta?.flavorNotes.isEmpty == false) ? prefixUTF16(meta!.flavorNotes, BeanMetadataStore.maxFlavorChars) : nil
        let effectiveRoastedOn = BeanMetadataStore.effectiveRoastedOn(batch: batch, batchMeta: bMeta)
            .map { BeanCalendarDay.formatISO(epochDay: $0) }
        let effectiveOpenedOn = BeanMetadataStore.effectiveOpenedOn(batch: batch, batchMeta: bMeta)
            .map { BeanCalendarDay.formatISO(epochDay: $0) }
        let effectiveStatus = BeanMetadataStore.effectiveStorageStatus(bMeta)
        let archived = bMeta?.archived == true
            || effectiveStatus == BeanMetadataStore.statusDone
            || effectiveStatus == BeanMetadataStore.statusFrozen
        let defaultCurveId = (meta?.defaultCurveId.isEmpty == false) ? prefixUTF16(meta!.defaultCurveId, 80) : nil

        var obj: [String: Any] = [
            "batchId": prefixUTF16(batch.id, 80),
            "beanId": prefixUTF16(batch.bean.id, 80),
            "beanName": prefixUTF16(effectiveName, 100),
            "balanceGrams": Double(item.balanceMg) / 1_000.0,
            "initialGrams": Double(batch.initialMg) / 1_000.0,
            "archived": archived,
            "isDefaultBean": defaultBeanId != nil && batch.bean.id == defaultBeanId,
            "storageStatus": effectiveStatus,
            "flavorNotes": flavor ?? NSNull(),
            "purchasedOn": batch.purchasedOnEpochDay.map { BeanCalendarDay.formatISO(epochDay: $0) } ?? NSNull(),
            "roastedOn": effectiveRoastedOn ?? NSNull(),
            "openedOn": effectiveOpenedOn ?? NSNull(),
            "defaultCurveId": defaultCurveId ?? NSNull(),
            "defaultDoseGrams": meta?.defaultDoseMg.map { Double($0) / 1_000.0 } ?? NSNull(),
            "lastGrind": (meta?.lastGrind.isEmpty == false) ? prefixUTF16(meta!.lastGrind, 80) : NSNull(),
        ]
        if let defaultCurveId {
            let resolvedCurveName = curveNames[defaultCurveId]
                ?? (DomainProposalTextPolicy.isValidAdvancedPresetCurveId(defaultCurveId)
                    ? AdvancedCurveCatalog.template(for: defaultCurveId)?.name(localeIsZh: true)
                    : nil)
            if let resolvedCurveName, !resolvedCurveName.isEmpty {
                obj["defaultCurveName"] = prefixUTF16(resolvedCurveName, 100)
            }
        }

        if let meta {
            if !meta.roaster.isEmpty { obj["roaster"] = prefixUTF16(meta.roaster, BeanMetadataStore.maxRoasterChars) }
            if !meta.country.isEmpty { obj["country"] = prefixUTF16(meta.country, BeanMetadataStore.maxCountryChars) }
            if !meta.region.isEmpty { obj["region"] = prefixUTF16(meta.region, BeanMetadataStore.maxRegionChars) }
            if !meta.farm.isEmpty { obj["farm"] = prefixUTF16(meta.farm, BeanMetadataStore.maxFarmChars) }
            if !meta.process.isEmpty { obj["process"] = prefixUTF16(meta.process, BeanMetadataStore.maxProcessChars) }
            if !meta.variety.isEmpty { obj["variety"] = prefixUTF16(meta.variety, BeanMetadataStore.maxVarietyChars) }
            if !meta.altitude.isEmpty { obj["altitude"] = prefixUTF16(meta.altitude, BeanMetadataStore.maxAltitudeChars) }
            if !meta.roastLevel.isEmpty { obj["roastLevel"] = prefixUTF16(meta.roastLevel, BeanMetadataStore.maxRoastLevelChars) }
            if let agtron = meta.agtron { obj["agtron"] = agtron }
            if let restDays = meta.restDays { obj["restDays"] = restDays }
            if let peakDays = meta.peakDays { obj["peakDays"] = peakDays }
            if !meta.brewStyle.isEmpty { obj["brewStyle"] = meta.brewStyle }
            if let rating = meta.rating { obj["rating"] = rating }
            if meta.pinned { obj["pinned"] = true }
            if !meta.brewNotes.isEmpty {
                let notes = prefixUTF16(meta.brewNotes, BeanMetadataStore.maxBrewNotesChars)
                if fullText || notes.utf16.count <= listBrewNotesMaxChars {
                    obj["brewNotes"] = notes
                } else {
                    obj["brewNotes"] = prefixUTF16(notes, listBrewNotesMaxChars - 1) + "…"
                    obj["brewNotesTruncated"] = true
                }
            }
        }

        if let bMeta {
            if !bMeta.lotCode.isEmpty { obj["lotCode"] = prefixUTF16(bMeta.lotCode, BeanMetadataStore.maxLotCodeChars) }
            if let cents = bMeta.priceCents, cents > 0 {
                obj["priceCents"] = cents
                obj["currency"] = bMeta.currency.isEmpty ? BeanMetadataStore.defaultCurrency : bMeta.currency
            }
            if !bMeta.remark.isEmpty {
                let remark = prefixUTF16(bMeta.remark, BeanMetadataStore.maxRemarkChars)
                if fullText || remark.utf16.count <= listRemarkMaxChars {
                    obj["remark"] = remark
                } else {
                    obj["remark"] = prefixUTF16(remark, listRemarkMaxChars - 1) + "…"
                    obj["remarkTruncated"] = true
                }
            }
        }

        let phaseInfo = BeanMetadataStore.beanPhase(
            batch: batch,
            beanMeta: meta,
            batchMeta: bMeta,
            todayEpochDay: todayEpochDay
        )
        let hasFreezeAgingInfo = phaseInfo.isFreezePaused
            || phaseInfo.frozenSinceISO != nil
            || phaseInfo.accumulatedFrozenDays > 0
        if phaseInfo.phase != .unknown || phaseInfo.daysSinceRoast != nil || hasFreezeAgingInfo {
            var phaseObj: [String: Any] = ["state": phaseInfo.phase.rawValue]
            if let d = phaseInfo.daysSinceRoast { phaseObj["daysSinceRoast"] = d }
            if let d = phaseInfo.daysRemainingInPhase { phaseObj["daysRemainingInPhase"] = d }
            if let d = phaseInfo.daysPastPeak { phaseObj["daysPastPeak"] = d }
            if phaseInfo.isFreezePaused {
                phaseObj[CoffeeHubJSONKey.isFreezePaused] = true
            }
            if let frozenSince = phaseInfo.frozenSinceISO {
                phaseObj[CoffeeHubJSONKey.frozenSinceISO] = frozenSince
            }
            if phaseInfo.accumulatedFrozenDays > 0 {
                phaseObj[CoffeeHubJSONKey.accumulatedFrozenDays] = phaseInfo.accumulatedFrozenDays
            }
            obj["phase"] = phaseObj
        }

        if let meas = latestMeasurement(forBatchId: batch.id, beanId: batch.bean.id, in: coffeeHubCache) {
            obj[CoffeeHubJSONKey.labMeasurement] = projectLabMeasurement(meas)
            if obj["agtron"] == nil, let compatAgtron = meas.openHoyiCompatAgtron {
                obj["agtron"] = compatAgtron
            }
        }

        if let roast = latestRoast(forBatchId: batch.id, beanId: batch.bean.id, in: coffeeHubCache) {
            obj[CoffeeHubJSONKey.roastRecord] = projectRoastRecord(roast)
        }

        if let costInfo = BeanMetadataStore.beanCost(batch: batch, beanMeta: meta, batchMeta: bMeta) {
            var costObj: [String: Any] = [
                "currency": costInfo.currency,
                "pricePerGram": (costInfo.pricePerGramYuan * 100.0).rounded() / 100.0,
            ]
            if let cup = costInfo.costPerCupYuan {
                costObj["costPerCup"] = (cup * 100.0).rounded() / 100.0
                if let dose = costInfo.doseMg {
                    costObj["doseGrams"] = Double(dose) / 1_000.0
                }
            }
            obj["cost"] = costObj
        }

        return obj
    }

    private static func latestMeasurement(
        forBatchId batchId: String,
        beanId: String,
        in cache: CoffeeHubLabRoastCacheSnapshot?
    ) -> CoffeeHubBeanLabMeasurement? {
        guard let cache, !cache.measurementsById.isEmpty else { return nil }
        var targetLots = Set<String>()
        if !batchId.isEmpty { targetLots.insert(batchId) }
        if !beanId.isEmpty {
            targetLots.insert(beanId)
            for (lotId, lotMeta) in cache.lotsByBatchId where lotMeta.openHoyiBeanId == beanId {
                targetLots.insert(lotId)
            }
        }
        let direct = cache.measurementsById.values.filter { $0.deletedAtMs == nil && $0.beanLotId == batchId }
        let candidates = direct.isEmpty
            ? cache.measurementsById.values.filter { $0.deletedAtMs == nil && targetLots.contains($0.beanLotId) }
            : direct
        return candidates.sorted { lhs, rhs in
            if lhs.measuredAtMs != rhs.measuredAtMs { return lhs.measuredAtMs > rhs.measuredAtMs }
            if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
            return lhs.id < rhs.id
        }.first
    }

    private static func latestRoast(
        forBatchId batchId: String,
        beanId: String,
        in cache: CoffeeHubLabRoastCacheSnapshot?
    ) -> CoffeeHubRoastRecord? {
        guard let cache, !cache.roastsById.isEmpty else { return nil }
        var targetLots = Set<String>()
        if !batchId.isEmpty { targetLots.insert(batchId) }
        if !beanId.isEmpty {
            targetLots.insert(beanId)
            for (lotId, lotMeta) in cache.lotsByBatchId where lotMeta.openHoyiBeanId == beanId {
                targetLots.insert(lotId)
            }
        }
        let direct = cache.roastsById.values.filter { $0.deletedAtMs == nil && $0.beanLotId == batchId }
        let candidates = direct.isEmpty
            ? cache.roastsById.values.filter { $0.deletedAtMs == nil && targetLots.contains($0.beanLotId) }
            : direct
        return candidates.sorted { lhs, rhs in
            if lhs.roastedAtMs != rhs.roastedAtMs { return lhs.roastedAtMs > rhs.roastedAtMs }
            if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
            return lhs.id < rhs.id
        }.first
    }

    private static func projectLabMeasurement(_ m: CoffeeHubBeanLabMeasurement) -> [String: Any] {
        let k = CoffeeHubJSONKey.self
        var obj: [String: Any] = [
            k.deviceModel: prefixUTF16(m.deviceModel, 80),
            k.measuredAtMs: m.measuredAtMs,
        ]
        if let v = m.wholeBeanAgtron, v.isFinite { obj[k.wholeBeanAgtron] = roundDecimals(v, places: 1) }
        if let v = m.groundAgtron, v.isFinite { obj[k.groundAgtron] = roundDecimals(v, places: 1) }
        if let v = m.deltaAgtron, v.isFinite { obj[k.deltaAgtron] = roundDecimals(v, places: 1) }
        if let v = m.moisturePct, v.isFinite { obj[k.moisturePct] = roundDecimals(v, places: 2) }
        if let v = m.densityGramsPerLiter, v.isFinite { obj[k.densityGramsPerLiter] = roundDecimals(v, places: 1) }
        if let v = m.waterActivity, v.isFinite { obj[k.waterActivity] = roundDecimals(v, places: 3) }
        if let v = m.ambientTempC, v.isFinite { obj[k.ambientTempC] = roundDecimals(v, places: 1) }
        if let v = m.ambientHumidityPct, v.isFinite { obj[k.ambientHumidityPct] = roundDecimals(v, places: 1) }
        if let v = m.altitudeMeters, v.isFinite { obj[k.altitudeMeters] = roundDecimals(v, places: 1) }
        return obj
    }

    private static func projectRoastRecord(_ r: CoffeeHubRoastRecord) -> [String: Any] {
        let k = CoffeeHubJSONKey.self
        var obj: [String: Any] = [
            k.roasterModel: prefixUTF16(r.roasterModel, 80),
            k.roastedAtMs: r.roastedAtMs,
        ]
        if !r.profileName.isEmpty { obj[k.profileName] = prefixUTF16(r.profileName, 120) }
        if let v = r.greenWeightMg { obj[k.greenWeightMg] = v }
        if let v = r.roastedWeightMg { obj[k.roastedWeightMg] = v }
        if let v = r.weightLossPct, v.isFinite { obj[k.weightLossPct] = roundDecimals(v, places: 2) }
        if let v = r.totalDurationSec { obj[k.totalDurationSec] = v }
        if let v = r.firstCrackSec { obj[k.firstCrackSec] = v }
        if let v = r.developmentTimeSec { obj[k.developmentTimeSec] = v }
        if let v = r.dtrPct, v.isFinite { obj[k.dtrPct] = roundDecimals(v, places: 2) }
        if let v = r.dropTempC, v.isFinite { obj[k.dropTempC] = roundDecimals(v, places: 1) }
        return obj
    }

    private static func roundDecimals(_ value: Double, places: Int) -> Double {
        let scale = pow(10.0, Double(places))
        return (value * scale).rounded() / scale
    }

    private static func pagedJSON<T>(
        rows: [T],
        requestedOffset: Int,
        requestedLimit: Int,
        maxLimit: Int,
        maxChars: Int,
        capturedAtEpochMs: Int64,
        extra: [String: Any] = [:],
        flagAllRecordsReturnedWhenComplete: Bool = false,
        project: (T) -> [String: Any]
    ) -> String {
        let offset = min(max(requestedOffset, 0), 500)
        let limit = min(max(requestedLimit, 1), maxLimit)
        var selected = rows.dropFirst(offset).prefix(limit).map(project)

        func build() -> String {
            let end = offset + selected.count
            let more = end < rows.count
            var root: [String: Any] = [
                "status": "available",
                "capturedAtEpochMs": capturedAtEpochMs,
                "items": selected,
                "offset": offset,
                "total": rows.count,
                "truncated": more,
                "nextOffset": (more && !selected.isEmpty && end <= 500) ? end : NSNull(),
                "dataOnly": true,
            ]
            if flagAllRecordsReturnedWhenComplete && offset == 0 && !more {
                root["allRecordsReturned"] = true
            }
            for (k, v) in extra {
                root[k] = v
            }
            return serializeObject(root)
        }

        let encoded = build()
        if encoded.utf16.count <= maxChars || selected.isEmpty {
            return encoded
        }

        // Binary-search the largest whole-item count fitting within maxChars.
        let allSelected = selected
        var low = 0
        var high = allSelected.count
        var best = ""
        while low < high {
            let mid = (low + high + 1) / 2
            selected = Array(allSelected.prefix(mid))
            let candidate = build()
            if candidate.utf16.count <= maxChars {
                best = candidate
                low = mid
            } else {
                high = mid - 1
            }
        }
        if !best.isEmpty {
            return best
        }
        selected = []
        return build()
    }

    static func serializeObject(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ), let text = String(data: data, encoding: .utf8) else {
            return #"{"dataOnly":true,"status":"unavailable"}"#
        }
        return text
    }

    static func prefixUTF16(_ value: String, _ maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxUnits { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }

    private static func sanitizeUntrustedBlockField(_ raw: String?, maxUnits: Int) -> String? {
        guard let raw else { return nil }
        let flattened = raw.unicodeScalars.map { scalar -> String in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return " "
            }
            return String(scalar)
        }.joined()
        let collapsed = flattened
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        let bounded = prefixUTF16(collapsed, maxUnits)
        return bounded
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func joinBoundedLines(_ lines: [String], maxUnits: Int) -> String {
        var kept: [String] = []
        var used = 0
        for line in lines {
            let sepCost = kept.isEmpty ? 0 : 1
            let cost = line.utf16.count + sepCost
            if used + cost > maxUnits {
                break
            }
            kept.append(line)
            used += cost
        }
        return kept.joined(separator: "\n")
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
