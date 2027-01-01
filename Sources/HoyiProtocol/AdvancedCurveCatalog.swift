/// Read-only catalog of the 4 curated Advanced Mode (weight-first / `0x02` hot-switch) preset templates.
/// Editing a built-in preset always forks a personal editable draft copy (`draft-*`).
public enum AdvancedCurveCatalog {
    public static let idClassic9To6 = "adv-preset-classic-9to6"
    public static let idFlowAdaptive = "adv-preset-flow-adaptive"
    public static let idBlooming = "adv-preset-blooming"
    public static let idTurbo = "adv-preset-turbo"

    public struct TemplateSpec: Equatable, Hashable, Identifiable, Sendable {
        public let id: String
        public let nameZh: String
        public let nameEn: String
        public let shortNameZh: String
        public let shortNameEn: String
        public let category: String
        public let temperatureC: Int
        public let profile: AdvancedCurveProfile
        public let stageNamesZh: [String]
        public let stageNamesEn: [String]

        public init(
            id: String,
            nameZh: String,
            nameEn: String,
            shortNameZh: String,
            shortNameEn: String,
            category: String,
            temperatureC: Int,
            profile: AdvancedCurveProfile,
            stageNamesZh: [String],
            stageNamesEn: [String]
        ) {
            self.id = id
            self.nameZh = nameZh
            self.nameEn = nameEn
            self.shortNameZh = shortNameZh
            self.shortNameEn = shortNameEn
            self.category = category
            self.temperatureC = temperatureC
            self.profile = profile
            self.stageNamesZh = stageNamesZh
            self.stageNamesEn = stageNamesEn
        }

        public func name(localeIsZh: Bool) -> String {
            localeIsZh ? nameZh : nameEn
        }

        public func shortName(localeIsZh: Bool) -> String {
            localeIsZh ? shortNameZh : shortNameEn
        }

        public func stageNames(localeIsZh: Bool) -> [String] {
            localeIsZh ? stageNamesZh : stageNamesEn
        }
    }

    public static let templates: [TemplateSpec] = [
        TemplateSpec(
            id: idClassic9To6,
            nameZh: "经典 9 bar 尾段降压",
            nameEn: "Classic 9 bar Taper to 6",
            shortNameZh: "9→6 降压",
            shortNameEn: "9→6 Taper",
            category: "中烘",
            temperatureC: 93,
            profile: AdvancedCurveProfile(
                stages: [
                    AdvancedCurveProfile.Stage(
                        name: "预浸",
                        action: .pressureConstant,
                        targetTenths: 20,
                        exitType: .weight,
                        exitValue: 150
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "主萃",
                        action: .pressureConstant,
                        targetTenths: 90,
                        exitType: .weight,
                        exitValue: 2500
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "降压",
                        action: .pressureConstant,
                        targetTenths: 60,
                        exitType: .weight,
                        exitValue: 3200
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "收尾",
                        action: .flow,
                        targetTenths: 15,
                        exitType: .weight,
                        exitValue: 3600
                    ),
                ],
                compensationHundredthsGram: 0
            ),
            stageNamesZh: ["预浸", "主萃", "降压", "收尾"],
            stageNamesEn: ["Preinfuse", "Main", "Taper", "Finish"]
        ),
        TemplateSpec(
            id: idFlowAdaptive,
            nameZh: "定流建压自适应",
            nameEn: "Flow-Adaptive Ramp",
            shortNameZh: "定流建压",
            shortNameEn: "Flow Ramp",
            category: "中烘",
            temperatureC: 93,
            profile: AdvancedCurveProfile(
                stages: [
                    AdvancedCurveProfile.Stage(
                        name: "定流填粉",
                        action: .flow,
                        targetTenths: 25,
                        exitType: .time,
                        exitValue: 8
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "恒压主萃",
                        action: .pressureFollow,
                        targetTenths: 85,
                        exitType: .weight,
                        exitValue: 2800
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "定流收尾",
                        action: .flow,
                        targetTenths: 16,
                        exitType: .weight,
                        exitValue: 4000
                    ),
                ],
                compensationHundredthsGram: 0
            ),
            stageNamesZh: ["定流填粉", "恒压主萃", "定流收尾"],
            stageNamesEn: ["Flow Fill", "Main Ramp", "Flow Finish"]
        ),
        TemplateSpec(
            id: idBlooming,
            nameZh: "浅烘长闷蒸 Blooming",
            nameEn: "Light Roast Blooming",
            shortNameZh: "长闷蒸",
            shortNameEn: "Blooming",
            category: "浅烘",
            temperatureC: 94,
            profile: AdvancedCurveProfile(
                stages: [
                    AdvancedCurveProfile.Stage(
                        name: "快速润粉",
                        action: .flow,
                        targetTenths: 30,
                        exitType: .water,
                        exitValue: 200
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "停泵闷蒸",
                        action: .bloom,
                        targetTenths: 0,
                        exitType: .time,
                        exitValue: 18
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "恒流萃取",
                        action: .flow,
                        targetTenths: 22,
                        exitType: .weight,
                        exitValue: 3600
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "轻柔收尾",
                        action: .flow,
                        targetTenths: 15,
                        exitType: .weight,
                        exitValue: 4500
                    ),
                ],
                compensationHundredthsGram: 0
            ),
            stageNamesZh: ["快速润粉", "停泵闷蒸", "恒流萃取", "轻柔收尾"],
            stageNamesEn: ["Fast Wet", "Bloom Soak", "Flow Brew", "Soft Finish"]
        ),
        TemplateSpec(
            id: idTurbo,
            nameZh: "Turbo 高流快萃",
            nameEn: "Turbo High-Flow Shot",
            shortNameZh: "Turbo 快萃",
            shortNameEn: "Turbo Shot",
            category: "超萃",
            temperatureC: 92,
            profile: AdvancedCurveProfile(
                stages: [
                    AdvancedCurveProfile.Stage(
                        name: "快建压",
                        action: .pressureConstant,
                        targetTenths: 60,
                        exitType: .weight,
                        exitValue: 200
                    ),
                    AdvancedCurveProfile.Stage(
                        name: "高流主萃",
                        action: .flow,
                        targetTenths: 32,
                        exitType: .weight,
                        exitValue: 4800
                    ),
                ],
                compensationHundredthsGram: 0
            ),
            stageNamesZh: ["快建压", "高流主萃"],
            stageNamesEn: ["Fast Ramp", "High Flow"]
        ),
    ]

    public static func template(for id: String) -> TemplateSpec? {
        templates.first { $0.id == id }
    }

    public static func localizedProfile(for spec: TemplateSpec, localeIsZh: Bool) -> AdvancedCurveProfile {
        let names = spec.stageNames(localeIsZh: localeIsZh)
        guard names.count == spec.profile.stages.count else {
            return spec.profile
        }
        let localizedStages = spec.profile.stages.enumerated().map { idx, stage -> AdvancedCurveProfile.Stage in
            var copy = stage
            copy.name = names[idx]
            return copy
        }
        return AdvancedCurveProfile(
            stages: localizedStages,
            compensationHundredthsGram: spec.profile.compensationHundredthsGram
        )
    }

    public static func toDocument(
        _ spec: TemplateSpec,
        name: String? = nil,
        id: String? = nil,
        profileOverride: AdvancedCurveProfile? = nil,
        localeIsZh: Bool = true
    ) throws -> CustomCurveDocument {
        let effectiveProfile = profileOverride ?? localizedProfile(for: spec, localeIsZh: localeIsZh)
        let doc = CustomCurveDocument(
            id: id ?? spec.id,
            name: name ?? spec.name(localeIsZh: localeIsZh),
            temperatureC: spec.temperatureC,
            targetHundredthsGram: effectiveProfile.finalTargetWeightHundredthsGram,
            controlMode: (effectiveProfile.hasFlow && !effectiveProfile.hasPressure) ? .flow : .pressure,
            stages: effectiveProfile.legacySummaryStages(),
            totalWaterLimitMl: effectiveProfile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: spec.category,
            advancedProfile: effectiveProfile
        )
        try doc.validate()
        return doc
    }

    public static func builtInDocuments(localeIsZh: Bool = true) -> [CustomCurveDocument] {
        templates.compactMap { spec in
            try? toDocument(spec, localeIsZh: localeIsZh)
        }
    }
}
