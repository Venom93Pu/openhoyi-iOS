import Foundation
import Testing
@testable import HoyiAI
import HoyiData

@Suite("Task 3.2: AiPromptTemplates 1:1 CoffeeHub Lab, Roast & Freeze Key Alignment")
struct AiPromptCoffeeHubContextTests {
    @Test("systemPromptsReferenceExactCoffeeHubSerializerKeysInBothZhAndEn")
    func systemPromptsReferenceExactCoffeeHubSerializerKeysInBothZhAndEn() {
        let caps = AiProviderCapabilities(
            supportsVision: true,
            supportsReasoningEffort: true,
            supportsWebSearch: false,
            supportsCloudOcr: false,
            contextWindowTokens: 128_000
        )
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: false)

        let k = DomainReadOnlyQuery.CoffeeHubJSONKey.self
        let requiredKeys: [String] = [
            k.labMeasurement,
            k.wholeBeanAgtron,
            k.groundAgtron,
            k.deltaAgtron,
            k.moisturePct,
            k.densityGramsPerLiter,
            k.waterActivity,
            k.ambientTempC,
            k.ambientHumidityPct,
            k.altitudeMeters,
            k.deviceModel,
            k.measuredAtMs,
            k.roastRecord,
            k.roasterModel,
            k.profileName,
            k.greenWeightMg,
            k.roastedWeightMg,
            k.weightLossPct,
            k.totalDurationSec,
            k.firstCrackSec,
            k.developmentTimeSec,
            k.dtrPct,
            k.dropTempC,
            k.roastedAtMs,
            k.isFreezePaused,
            k.frozenSinceISO,
            k.accumulatedFrozenDays,
        ]

        for key in requiredKeys {
            #expect(zhPrompt.contains(key), "Chinese system prompt missing exact serializer key: \(key)")
            #expect(enPrompt.contains(key), "English system prompt missing exact serializer key: \(key)")
        }
    }
}
