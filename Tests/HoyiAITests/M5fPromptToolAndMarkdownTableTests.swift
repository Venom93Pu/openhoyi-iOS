import Foundation
import Testing
@testable import HoyiAI

@Suite("M5f AI Single-Shot Cross-Tool Prompt, Tool Description & Markdown Table Inlines")
struct M5fPromptToolAndMarkdownTableTests {

    // MARK: - 1. System Prompt Cross-Tool Guidance & Beverage Weight Semantics

    @Test("systemPromptGuidesProactiveCrossToolSingleShotReviewInZhAndEn")
    func systemPromptGuidesProactiveCrossToolSingleShotReviewInZhAndEn() throws {
        let deepSeekCaps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let openAICaps = AiProviderCapabilities(
            supportsVision: true,
            supportsReasoningEffort: true,
            supportsWebSearch: false,
            supportsCloudOcr: false,
            contextWindowTokens: 128_000
        )

        let zhScoped = AiPromptTemplates.buildSystemPrompt(
            capabilities: deepSeekCaps,
            selectedHistoryId: "shot-2026-01",
            localeIsZh: true
        )
        #expect(zhScoped.contains("extraction_history"))
        #expect(zhScoped.contains("extraction_samples"))
        #expect(zhScoped.contains("custom_curve_document"))
        #expect(zhScoped.contains("factory-v3-*"))
        #expect(zhScoped.contains("draft-*"))
        #expect(zhScoped.contains("bean_detail"))
        #expect(zhScoped.contains("bean_inventory"))
        #expect(zhScoped.contains("machine_context"))
        #expect(zhScoped.contains("beverageWeightGrams"))
        #expect(zhScoped.contains("CONFIRMED"))
        #expect(zhScoped.contains("ESTIMATED"))
        #expect(zhScoped.contains("beverageSegmentId"))
        #expect(zhScoped.contains("scaleWeightGrams"))
        #expect(zhScoped.contains("shot-2026-01"))

        let enScoped = AiPromptTemplates.buildSystemPrompt(
            capabilities: openAICaps,
            selectedHistoryId: "shot-2026-02",
            localeIsZh: false
        )
        #expect(enScoped.contains("extraction_history"))
        #expect(enScoped.contains("extraction_samples"))
        #expect(enScoped.contains("custom_curve_document"))
        #expect(enScoped.contains("factory-v3-*"))
        #expect(enScoped.contains("draft-*"))
        #expect(enScoped.contains("bean_detail"))
        #expect(enScoped.contains("bean_inventory"))
        #expect(enScoped.contains("machine_context"))
        #expect(enScoped.contains("beverageWeightGrams"))
        #expect(enScoped.contains("CONFIRMED"))
        #expect(enScoped.contains("ESTIMATED"))
        #expect(enScoped.contains("beverageSegmentId"))
        #expect(enScoped.contains("scaleWeightGrams"))
        #expect(enScoped.contains("shot-2026-02"))

        // General unscoped sessions still retain the full cross-tool review guidance.
        let zhGeneral = AiPromptTemplates.buildSystemPrompt(
            capabilities: openAICaps,
            selectedHistoryId: nil,
            localeIsZh: true
        )
        #expect(zhGeneral.contains("custom_curve_document"))
        #expect(zhGeneral.contains("factory-v3-*"))
        #expect(zhGeneral.contains("beverageWeightGrams"))

        // M5g: exact extraction_history JSON keys + authoritative slot/end-of-shot semantics.
        for prompt in [zhScoped, enScoped] {
            #expect(prompt.contains("curveId"))
            #expect(prompt.contains("curveName"))
            #expect(prompt.contains("slotLabel"))
            #expect(prompt.contains("stopReason"))
            #expect(prompt.contains("observedDurationSeconds"))
            #expect(prompt.contains("0x80"))
        }

        let histDecl = try #require(
            AiToolRegistry.toolDeclarations(for: openAICaps)
                .first(where: { $0.name == AiToolName.extractionHistory.rawValue })
        )
        #expect(histDecl.description.contains("stopReason"))
        #expect(histDecl.description.contains("curveName"))
        #expect(histDecl.description.contains("slotLabel"))

        let samplesDecl = try #require(
            AiToolRegistry.toolDeclarations(for: openAICaps)
                .first(where: { $0.name == AiToolName.extractionSamples.rawValue })
        )
        #expect(samplesDecl.description.contains("0x80"))
        #expect(samplesDecl.description.contains("extraction_history"))
    }

    // MARK: - 2. custom_curve_document Tool Description Clarity & Schema Compatibility

    @Test("customCurveDocumentDescriptionCoversFactoryAndCustomRecipesWithoutBreakingSchema")
    func customCurveDocumentDescriptionCoversFactoryAndCustomRecipesWithoutBreakingSchema() throws {
        let deepSeekDecls = AiToolRegistry.toolDeclarations(
            for: AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        )
        let localDecls = AiToolRegistry.toolDeclarations(
            for: AiProviderCapabilities(
                supportsVision: false,
                supportsReasoningEffort: false,
                supportsWebSearch: false,
                supportsCloudOcr: false,
                contextWindowTokens: 128_000
            )
        )
        #expect(deepSeekDecls.count == 25)
        #expect(localDecls.count == 24)
        #expect(localDecls.contains(where: { $0.name == AiToolName.shotReviewDossier.rawValue }))

        let decl = try #require(localDecls.first(where: { $0.name == AiToolName.customCurveDocument.rawValue }))
        #expect(decl.description.contains("factory-v3-001"))
        #expect(decl.description.contains("draft-*"))
        #expect(decl.description.localizedCaseInsensitiveContains("temperature"))
        #expect(decl.description.localizedCaseInsensitiveContains("weight") || decl.description.localizedCaseInsensitiveContains("yield"))
        #expect(decl.description.localizedCaseInsensitiveContains("stage"))

        let schemaObj = try #require(
            JSONSerialization.jsonObject(with: Data(decl.parametersJSONSchema.utf8)) as? [String: Any]
        )
        #expect(schemaObj["type"] as? String == "object")
        #expect((schemaObj["required"] as? [String]) == ["id"])
        let props = try #require(schemaObj["properties"] as? [String: Any])
        #expect(props["id"] != nil)
    }

    // MARK: - 3. Bounded Markdown Table Cell Inline Parsing & Security Invariants

    @Test("markdownTableCellInlinesRenderFormattingSafeLinksAndPreserveInertImages")
    func markdownTableCellInlinesRenderFormattingSafeLinksAndPreserveInertImages() throws {
        let md = """
        | **指标** | *说明*与`字段` | 参考 |
        | --- | --- | --- |
        | **净液重** | `beverageWeightGrams` (*确认*) | [SCA 指南](https://sca.coffee/research) |
        | 安全降级 | [JS](javascript:alert(1)) / [内网](http://192.168.1.10/a) | ![曲线图](https://example.com/curve.png) |
        """

        let doc = AiMarkdown.parse(md)
        #expect(doc.truncated == false)
        let table = try #require(doc.blocks.compactMap { block -> AiMarkdownTable? in
            if case .table(let t) = block { return t }
            return nil
        }.first)

        // Existing raw properties remain 100% backward-compatible.
        #expect(table.headers == ["**指标**", "*说明*与`字段`", "参考"])
        #expect(table.rows.count == 2)
        #expect(table.keyValueCards.count == 2)

        // Header inline spans.
        let headerSpans = table.parsedHeaderInlines()
        #expect(headerSpans[0] == [.strong("指标")])
        #expect(headerSpans[1] == [.emphasis("说明"), .text("与"), .code("字段")])
        #expect(headerSpans[2] == [.text("参考")])

        // Row 0: bold, inline code, italic, and safe public HTTPS link.
        let rowSpans = table.parsedRowInlines()
        #expect(rowSpans[0][0] == [.strong("净液重")])
        #expect(rowSpans[0][1] == [.code("beverageWeightGrams"), .text(" ("), .emphasis("确认"), .text(")")])
        #expect(
            rowSpans[0][2]
                == [.link(label: "SCA 指南", url: try #require(URL(string: "https://sca.coffee/research")))]
        )

        // Row 1: unsafe links degrade cleanly to plain text; image syntax stays verbatim plain text.
        #expect(rowSpans[1][1] == [.text("JS / 内网")])
        #expect(rowSpans[1][2] == [.text("![曲线图](https://example.com/curve.png)")])

        // Narrow key-value card helpers parse identically.
        let firstCard = table.keyValueCards[0]
        #expect(firstCard[0].parsedKeyInlines() == [.strong("指标")])
        #expect(firstCard[0].parsedValueInlines() == [.strong("净液重")])
        #expect(
            firstCard[2].parsedValueInlines()
                == [.link(label: "SCA 指南", url: try #require(URL(string: "https://sca.coffee/research")))]
        )

        // Direct public parseInlineSpans enforces bounded token and character caps linearly.
        let repeatedBold = String(repeating: "**a** ", count: 300)
        let capped = AiMarkdown.parseInlineSpans(repeatedBold, maxTokens: 16)
        #expect(capped.count <= 16)

        let hugeCell = String(repeating: "x", count: AiMarkdown.maxInlineSpanChars + 500)
        let boundedCell = AiMarkdown.parseInlineSpans(hugeCell)
        if case .text(let s) = boundedCell.first {
            #expect(s.utf16.count <= AiMarkdown.maxInlineSpanChars)
        } else {
            Issue.record("Expected bounded plain text node for oversized cell")
        }
    }
}
