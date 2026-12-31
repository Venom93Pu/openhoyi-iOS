import Foundation
import HoyiAI
import HoyiProtocol
import Testing

@Suite("CurveAiHandoffPromptBuilder Tests")
struct CurveAiHandoffPromptTests {
    private static let forbiddenDebugTokens: [String] = [
        "OBSERVE",
        "TARGET",
        "FLOW_RAW",
        "propose_custom_curve",
        "bean_inventory",
        "0x80",
        "0x02",
        "0xBFFF",
        "待验证",
    ]

    private func assertCleanCopy(_ text: String) {
        #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        for token in Self.forbiddenDebugTokens {
            #expect(!text.contains(token), "Prompt must not leak debug/internal token: \(token)")
        }
    }

    @Test("Bean recommendation prompt includes sanitized bean metadata in Chinese and English")
    func beanRecommendationPromptIncludesBeanContext() {
        let bean = CurveAiBeanContext(
            beanName: "埃塞俄比亚 耶加雪菲\n水洗",
            roaster: "OpenHOYI Roasters",
            roastLevel: "浅烘",
            origin: "埃塞俄比亚 耶加雪菲",
            process: "水洗",
            variety: "原生种",
            flavorNotes: "茉莉花 · 佛手柑 · 白桃",
            doseGrams: 18.5,
            daysSinceRoast: 11
        )

        let zh = CurveAiHandoffPromptBuilder.buildBeanRecommendationPrompt(
            bean: bean,
            currentCurveName: "浅烘长焖高流",
            localeIsZh: true
        )
        #expect(zh.contains("埃塞俄比亚 耶加雪菲 水洗"))
        #expect(zh.contains("浅烘"))
        #expect(zh.contains("18.5 g"))
        #expect(zh.contains("烘焙后 11 天"))
        #expect(zh.contains("茉莉花"))
        #expect(zh.contains("曲线"))
        #expect(zh.contains("确认"))
        assertCleanCopy(zh)

        let en = CurveAiHandoffPromptBuilder.buildBeanRecommendationPrompt(
            bean: bean,
            currentCurveName: "Light Roast Flow",
            localeIsZh: false
        )
        #expect(en.contains("18.5 g"))
        #expect(en.contains("11d post-roast"))
        #expect(en.contains("custom curve draft"))
        #expect(en.contains("manual confirmation"))
        assertCleanCopy(en)
    }

    @Test("Bean recommendation prompt falls back gracefully when no default bean is configured")
    func beanRecommendationPromptWithoutDefaultBean() {
        let zh = CurveAiHandoffPromptBuilder.buildBeanRecommendationPrompt(bean: nil, localeIsZh: true)
        #expect(zh.contains("豆仓"))
        #expect(zh.contains("自定义曲线草稿"))
        assertCleanCopy(zh)

        let en = CurveAiHandoffPromptBuilder.buildBeanRecommendationPrompt(bean: nil, localeIsZh: false)
        #expect(en.contains("active coffee beans"))
        #expect(en.contains("custom curve draft"))
        assertCleanCopy(en)
    }

    @Test("Draft review prompt serializes structured curve stages, units, and bean context")
    func draftReviewPromptIncludesCurveStagesAndBean() {
        let flowDoc = CurveSemanticProfile.compile(
            CurveSemanticStyle.lightRoastBloomFlow.defaultParameters,
            name: "花魁高流测试",
            category: "浅烘"
        )
        let bean = CurveAiBeanContext(
            beanName: "巴拿马 瑰夏",
            roastLevel: "浅烘",
            doseGrams: 18.0
        )

        let zh = CurveAiHandoffPromptBuilder.buildDraftReviewPrompt(
            document: flowDoc,
            bean: bean,
            localeIsZh: true
        )
        #expect(zh.contains("花魁高流测试"))
        #expect(zh.contains("变流控制"))
        #expect(zh.contains("95°C"))
        #expect(zh.contains("95 mL"))
        #expect(zh.contains("目标液重 45.0 g"))
        #expect(zh.contains("预浸泡 12s"))
        #expect(zh.contains("mL/s"))
        #expect(zh.contains("巴拿马 瑰夏"))
        #expect(zh.contains("确认保存"))
        assertCleanCopy(zh)

        let en = CurveAiHandoffPromptBuilder.buildDraftReviewPrompt(
            document: flowDoc,
            bean: bean,
            localeIsZh: false
        )
        #expect(en.contains("Flow Control"))
        #expect(en.contains("95°C"))
        #expect(en.contains("target 45.0 g"))
        #expect(en.contains("S1 "))
        #expect(en.contains("S2 "))
        #expect(en.contains("S3 "))
        #expect(!en.contains("；"))
        assertCleanCopy(en)
    }

    @Test("Draft review prompt handles water-stop classic pressure curve cleanly")
    func draftReviewPromptHandlesWaterStopClassicPressure() {
        let classic = CustomCurveDocument(
            id: CurveSemanticProfile.newDraftId(),
            name: "老派 9 bar",
            temperatureC: 92,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: [
                .init(target: 30, waterTenthsMl: 200),
                .init(target: 90, waterTenthsMl: 500),
            ]
        )

        let zh = CurveAiHandoffPromptBuilder.buildDraftReviewPrompt(document: classic, localeIsZh: true)
        #expect(zh.contains("经典压力"))
        #expect(zh.contains("按水量停机"))
        #expect(zh.contains("9.0 bar"))
        assertCleanCopy(zh)
    }
}
