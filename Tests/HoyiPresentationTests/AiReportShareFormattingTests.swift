import Foundation
import HoyiData
import HoyiPresentation
import Testing

@Suite("M7c AI Report Share Formatting, Options & Height Safety")
struct AiReportShareFormattingTests {

    // MARK: - Markdown Parsing & Clean Stripping (Zero Raw ** / ###)

    @Test("markdownParserExtractsRichBlocksAndStripsRawSyntax")
    func markdownParserExtractsRichBlocksAndStripsRawSyntax() {
        let raw = """
        # SOE 浅烘萃取复盘 ##

        本杯使用 **9 bar 柔和变压**，中段流速 `2.1 mL/s` 非常稳定，*前段花香突出*，参考 [萃取指南](https://example.com/guide) 与 ![示例图](https://example.com/img.png)。
        保留标识符 `shot_id` 与 shot_id 不被下划线斜体误伤，同时清理 ~~过期建议~~ 与未闭合的 **异常加粗。

        ## 参数表现

        | 指标 | **实测值** | 评价 |
        | --- | --- | --- |
        | 粉液比 | `1:2.1` | **平衡** |
        | 峰值压力 | 8.8 bar | 稳定 |

        - **亮点**：前段预浸泡湿润均匀
          - 二级说明：首滴时间 6.2s
        - **调整建议**：下次研磨微调细 0.1 格

        1. 保持 93°C 水温
        2. 液重目标收在 38g

        > 总体甜感干净，尾韵轻微单宁。

        ---

        ```text
        dose=18.0g yield=38.0g
        ```
        """

        let doc = AiReportMarkdownParser.parse(raw)
        #expect(doc.truncated == false)
        #expect(doc.blocks.count >= 8)

        // Heading 1 stripped trailing ##
        guard case .heading(let h1Level, let h1Spans) = doc.blocks[0] else {
            Issue.record("Expected heading as first block")
            return
        }
        #expect(h1Level == 1)
        #expect(AiReportMarkdownParser.plainText(of: h1Spans) == "SOE 浅烘萃取复盘")

        // Paragraph preserves rich spans and shot_id identifier
        guard case .paragraph(let pSpans) = doc.blocks[1] else {
            Issue.record("Expected paragraph as second block")
            return
        }
        #expect(pSpans.contains(.strong("9 bar 柔和变压")))
        #expect(pSpans.contains(.code("2.1 mL/s")))
        #expect(pSpans.contains(.emphasis("前段花香突出")))
        #expect(pSpans.contains(.link(label: "萃取指南", url: "https://example.com/guide")))
        #expect(pSpans.contains(.strikethrough("过期建议")))

        let paragraphPlain = AiReportMarkdownParser.plainText(of: pSpans)
        #expect(paragraphPlain.contains("shot_id"))
        #expect(paragraphPlain.contains("示例图"))
        #expect(!paragraphPlain.contains("**"))
        #expect(!paragraphPlain.contains("~~"))
        #expect(!paragraphPlain.contains("!["))
        #expect(!paragraphPlain.contains("https://example.com/img.png"))

        // Table parses inline markdown inside headers and cells
        let tableBlock = doc.blocks.first {
            if case .table = $0 { return true }
            return false
        }
        guard case .table(let table) = tableBlock else {
            Issue.record("Expected parsed Markdown table")
            return
        }
        #expect(table.columnCount == 3)
        #expect(table.headerSpans[1] == [.strong("实测值")])
        #expect(table.rowSpans.count == 2)
        #expect(table.rowSpans[0][1] == [.code("1:2.1")])
        #expect(table.rowSpans[0][2] == [.strong("平衡")])

        // Plain text export has zero ugly Markdown punctuation remnants
        let cleaned = AiReportMarkdownParser.plainText(from: raw)
        #expect(!cleaned.contains("**"))
        #expect(!cleaned.contains("###"))
        #expect(!cleaned.contains("## "))
        #expect(!cleaned.contains("~~"))
        #expect(!cleaned.contains("!["))
        #expect(!cleaned.contains("](https://"))
        #expect(cleaned.contains("【SOE 浅烘萃取复盘】"))
        #expect(cleaned.contains("• 亮点：前段预浸泡湿润均匀"))
        #expect(cleaned.contains("  • 二级说明：首滴时间 6.2s"))
        #expect(cleaned.contains("1. 保持 93°C 水温"))
        #expect(cleaned.contains("粉液比"))
    }

    @Test("wideMarkdownTableProjectsCleanKeyValueCards")
    func wideMarkdownTableProjectsCleanKeyValueCards() {
        let md = """
        | 阶段 | 模式 | 目标 | 均压 | 均流 |
        | --- | --- | --- | --- | --- |
        | 1 | 限流 | `2.0 mL/s` | **3.2 bar** | 1.9 mL/s |
        | 2 | 限压 | `8.5 bar` | **8.4 bar** | 2.2 mL/s |
        """
        let doc = AiReportMarkdownParser.parse(md)
        guard case .table(let table) = doc.blocks.first else {
            Issue.record("Expected wide table block")
            return
        }
        #expect(table.columnCount == 5)
        let cards = table.keyValueCards
        #expect(cards.count == 2)
        #expect(cards[0].count == 5)
        #expect(AiReportMarkdownParser.plainText(of: cards[0][0].keySpans) == "阶段")
        #expect(AiReportMarkdownParser.plainText(of: cards[0][3].valueSpans) == "3.2 bar")
        #expect(cards[0][3].valueSpans == [.strong("3.2 bar")])
    }

    @Test("suggestReportTitleAndAutoShotReviewMarkdownFormatting")
    func suggestReportTitleAndAutoShotReviewMarkdownFormatting() {
        let titleFromHeading = AiReportMarkdownParser.suggestReportTitle(
            from: "## **耶加雪菲** 萃取复盘\n\n正文内容",
            fallback: "默认标题"
        )
        #expect(titleFromHeading == "耶加雪菲 萃取复盘")

        let fallbackTitle = AiReportMarkdownParser.suggestReportTitle(
            from: "没有标题的一段话。",
            fallback: "HOYI.AI 分析报告"
        )
        #expect(fallbackTitle == "HOYI.AI 分析报告")

        let longHeading = "## " + String(repeating: "咖啡风味分析", count: 12)
        let clipped = AiReportMarkdownParser.suggestReportTitle(from: longHeading, fallback: "默认", maxLength: 20)
        #expect(clipped.count == 20)
        #expect(clipped.hasSuffix("…"))

        let autoRaw = "前段建压平稳甜感清晰\n尾段流速略快出现轻微稀释\n建议研磨细 0.1 格并将液重收至 36g"
        let formattedZh = AiReportMarkdownParser.formatAutoShotReviewMarkdown(rawText: autoRaw, language: .chinese)
        #expect(formattedZh.contains("- **亮点**：前段建压平稳甜感清晰"))
        #expect(formattedZh.contains("- **偏差**：尾段流速略快出现轻微稀释"))
        #expect(formattedZh.contains("- **下一杯建议**：建议研磨细 0.1 格并将液重收至 36g"))

        let formattedEn = AiReportMarkdownParser.formatAutoShotReviewMarkdown(rawText: autoRaw, language: .english)
        #expect(formattedEn.contains("- **Highlight**："))
        #expect(formattedEn.contains("- **Deviation**："))
        #expect(formattedEn.contains("- **Next Cup**："))
    }

    @Test("markdownParserBoundsOversizedInputSafely")
    func markdownParserBoundsOversizedInputSafely() {
        let hugeLine = String(repeating: "A", count: 100) + "\n\n"
        let hugeInput = String(repeating: hugeLine, count: 800) // > 64,000 chars and > 600 blocks
        let doc = AiReportMarkdownParser.parse(hugeInput)
        #expect(doc.truncated == true)
        #expect(doc.blocks.count <= AiReportMarkdownParser.maxBlocks)
    }

    // MARK: - Options Combinations, Physics Digest & Plain-Text Export

    @Test("plainTextExportRespectsAllAiReportShareOptionsCombinations")
    func plainTextExportRespectsAllAiReportShareOptionsCombinations() {
        let physics = ShotPhysicsSummary(
            firstDripSeconds: 6.4,
            machinePlusPuckRetentionMl: 19.2,
            meanPuckResistance: 4.18,
            resistanceSlopePerSec: -0.04,
            transientChannelSpikeCount: 1,
            peakChannelSpikeSeconds: 18.5,
            steadyStateTempMeanC: 92.8,
            steadyStateTempDriftC: -0.2,
            estimatedStageTransitions: [],
            hasScaleNetBeverageEvidence: true,
            effectiveSampleCount: 42
        )

        let payload = AiReportTextExportPayload(
            title: "耶加雪菲 SOE 深度分析",
            markdownBody: "### 结论\n\n整体 **萃取均匀**，建议下次把粉液比微调到 `1:2.0`。",
            dateText: "2026-06-18 09:30",
            modelName: "DeepSeek V4 Pro",
            curveName: "SOE 柔和变压",
            shotDateText: "2026-06-18 09:25",
            doseText: "18.0 g",
            yieldText: "38.0 g",
            ratioText: "1:2.1",
            durationText: "29.5 s",
            peakPressureText: "8.8 bar",
            temperatureText: "93.0 °C",
            beanName: "埃塞俄比亚 古吉",
            roaster: "Studio Roasters",
            grindSetting: "2.3",
            rating: 5,
            flavorNotes: "茉莉花、白桃、蜂蜜",
            tastingNote: "酸甜平衡，余韵干净",
            physicsSummary: physics,
            shopSignature: "阿伟的家庭吧台",
            language: .chinese
        )

        // 1. All toggles ON
        let full = AiReportShareTextFormatter.plainTextExport(
            payload: payload,
            options: AiReportShareOptions(
                theme: .porcelain,
                includeShotCurve: true,
                includeBeanAndTasting: true,
                includePhysicsSummary: true,
                includeSignature: true
            )
        )
        #expect(full.contains("☕ 耶加雪菲 SOE 深度分析"))
        #expect(full.contains("DeepSeek V4 Pro"))
        #expect(full.contains("SOE 柔和变压"))
        #expect(full.contains("18.0g → 38.0g (1:2.1)"))
        #expect(full.contains("埃塞俄比亚 古吉"))
        #expect(full.contains("★★★★★"))
        #expect(full.contains("研磨 2.3"))
        #expect(full.contains("酸甜平衡，余韵干净"))
        #expect(full.contains("粉饼状态摘要"))
        #expect(full.contains("首滴时间 6.4 s"))
        #expect(full.contains("19.2 mL"))
        #expect(full.contains("阿伟的家庭吧台"))
        #expect(full.contains("整体 萃取均匀"))
        #expect(!full.contains("###"))
        #expect(!full.contains("**"))

        // 2. Report-only mode (all optional sections OFF)
        let minimal = AiReportShareTextFormatter.plainTextExport(
            payload: payload,
            options: AiReportShareOptions(
                theme: .obsidian,
                includeShotCurve: false,
                includeBeanAndTasting: false,
                includePhysicsSummary: false,
                includeSignature: false
            )
        )
        #expect(minimal.contains("☕ 耶加雪菲 SOE 深度分析"))
        #expect(minimal.contains("整体 萃取均匀"))
        #expect(!minimal.contains("SOE 柔和变压"))
        #expect(!minimal.contains("埃塞俄比亚 古吉"))
        #expect(!minimal.contains("粉饼状态摘要"))
        #expect(!minimal.contains("阿伟的家庭吧台"))
        #expect(minimal.contains("OpenHOYI"))

        // 3. ShotShareOptions includeAiReport integration
        let shotModel = ShotNoteShareModel(
            curveTitle: "SOE 柔和变压",
            beanName: "埃塞俄比亚 古吉",
            yieldGrams: "38.0 g",
            aiReportTitle: "AI 深度复盘",
            aiReportText: "## 总结\n\n**甜感优秀**，无通道。"
        )
        let withoutAi = ShotShareTextFormatter.formatShotNoteText(
            model: shotModel,
            options: ShotShareOptions(includeAiReport: false)
        )
        #expect(!withoutAi.contains("AI 深度复盘"))
        #expect(!withoutAi.contains("甜感优秀"))

        let withAi = ShotShareTextFormatter.formatShotNoteText(
            model: shotModel,
            options: ShotShareOptions(includeAiReport: true)
        )
        #expect(withAi.contains("【AI 深度复盘】"))
        #expect(withAi.contains("甜感优秀，无通道。"))
        #expect(!withAi.contains("**"))
        #expect(!withAi.contains("## "))
    }

    @Test("physicsDigestBuildsHumanCopyAndReturnsNilWhenEmpty")
    func physicsDigestBuildsHumanCopyAndReturnsNilWhenEmpty() {
        let emptyPhysics = ShotPhysicsSummary(
            firstDripSeconds: nil,
            machinePlusPuckRetentionMl: nil,
            meanPuckResistance: nil,
            resistanceSlopePerSec: nil,
            transientChannelSpikeCount: 0,
            peakChannelSpikeSeconds: nil,
            steadyStateTempMeanC: nil,
            steadyStateTempDriftC: nil,
            estimatedStageTransitions: [],
            hasScaleNetBeverageEvidence: false,
            effectiveSampleCount: 0
        )
        #expect(AiReportPhysicsDigest.build(from: emptyPhysics, language: .chinese) == nil)

        let steadyPhysics = ShotPhysicsSummary(
            firstDripSeconds: 5.8,
            machinePlusPuckRetentionMl: 17.5,
            meanPuckResistance: 3.9,
            resistanceSlopePerSec: -0.02,
            transientChannelSpikeCount: 0,
            peakChannelSpikeSeconds: nil,
            steadyStateTempMeanC: 93.1,
            steadyStateTempDriftC: 0.1,
            estimatedStageTransitions: [],
            hasScaleNetBeverageEvidence: true,
            effectiveSampleCount: 35
        )
        let digestEn = AiReportPhysicsDigest.build(from: steadyPhysics, language: .english)
        #expect(digestEn != nil)
        #expect(digestEn?.statusIsPositive == true)
        #expect(digestEn?.statusIsWarning == false)
        #expect(digestEn?.items.count == 4)
        #expect(digestEn?.items[0].value == "5.8 s")
        #expect(digestEn?.items[3].value == "17.5 mL")
    }

    @Test("associatedReportBridgeItemPreservesMetadata")
    func associatedReportBridgeItemPreservesMetadata() {
        let item = AiAssociatedReportItem(
            id: "rep-1",
            shotId: "shot-42",
            title: "单杯诊断",
            markdownBody: "- **亮点**：建压顺滑",
            modelLabel: "DeepSeek V4 Pro",
            createdAtMs: 1_750_000_000_000,
            source: .analysisReport
        )
        #expect(item.id == "rep-1")
        #expect(item.shotId == "shot-42")
        #expect(item.source == .analysisReport)
        #expect(item.modelLabel == "DeepSeek V4 Pro")
    }

    // MARK: - Long-Image Dimension Safety Bounds (<= 16,000px)

    @Test("canvasHeightClampingEnforcesSafeMinAndMaxBounds")
    func canvasHeightClampingEnforcesSafeMinAndMaxBounds() {
        #expect(AiReportPosterLayoutLimits.canvasWidthPx == 1_080)
        #expect(AiReportPosterLayoutLimits.minCanvasHeightPx == 1_080)
        #expect(AiReportPosterLayoutLimits.maxCanvasHeightPx == 16_000)

        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(-500) == 1_080)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(0) == 1_080)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(640) == 1_080)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(.nan) == 1_080)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(.infinity) == 1_080)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(3_420.2) == 3_421)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(25_000) == 16_000)
        #expect(AiReportPosterLayoutLimits.clampCanvasHeight(999_999) == 16_000)
    }

    @Test("verticalBudgetPlannerFitsNormalReportsAndSafelyTruncatesHugeReports")
    func verticalBudgetPlannerFitsNormalReportsAndSafelyTruncatesHugeReports() {
        // 1. Short report fits without truncation and respects min height 1080
        let shortPlan = AiReportPosterLayoutLimits.planVerticalBudget(
            prefixHeight: 220,
            blockHeights: [60, 80, 70],
            blockSpacing: 22,
            bodyChromeHeight: 120,
            footerHeight: 156,
            overflowNoticeHeight: 72
        )
        #expect(shortPlan.truncated == false)
        #expect(shortPlan.visibleBlockCount == 3)
        #expect(shortPlan.omittedBlockCount == 0)
        #expect(shortPlan.totalCanvasHeight == 1_080)

        // 2. Medium long report (~4,500px) renders in full with zero truncation
        let mediumBlocks = Array(repeating: 120.0, count: 25)
        let mediumPlan = AiReportPosterLayoutLimits.planVerticalBudget(
            prefixHeight: 900,
            blockHeights: mediumBlocks,
            blockSpacing: 22,
            bodyChromeHeight: 140,
            footerHeight: 156,
            overflowNoticeHeight: 72
        )
        #expect(mediumPlan.truncated == false)
        #expect(mediumPlan.visibleBlockCount == 25)
        #expect(mediumPlan.omittedBlockCount == 0)
        #expect(mediumPlan.totalCanvasHeight > 4_000)
        #expect(mediumPlan.totalCanvasHeight <= AiReportPosterLayoutLimits.maxCanvasHeightPx)

        // 3. Extreme report (400 blocks × 100px = 40,000px+) truncates safely under 16,000px
        let hugeBlocks = Array(repeating: 100.0, count: 400)
        let hugePlan = AiReportPosterLayoutLimits.planVerticalBudget(
            prefixHeight: 1_200,
            blockHeights: hugeBlocks,
            blockSpacing: 22,
            bodyChromeHeight: 140,
            footerHeight: 156,
            overflowNoticeHeight: 72
        )
        #expect(hugePlan.truncated == true)
        #expect(hugePlan.visibleBlockCount > 0)
        #expect(hugePlan.visibleBlockCount < 400)
        #expect(hugePlan.visibleBlockCount + hugePlan.omittedBlockCount == 400)
        #expect(hugePlan.totalCanvasHeight <= AiReportPosterLayoutLimits.maxCanvasHeightPx)
        #expect(hugePlan.totalCanvasHeight >= AiReportPosterLayoutLimits.minCanvasHeightPx)

        // 4. Single oversized block (> 20,000px) yields 0 visible blocks and triggers truncation fallback cleanly
        let giantSingleBlock = AiReportPosterLayoutLimits.planVerticalBudget(
            prefixHeight: 800,
            blockHeights: [22_000],
            blockSpacing: 22,
            bodyChromeHeight: 140,
            footerHeight: 156,
            overflowNoticeHeight: 72
        )
        #expect(giantSingleBlock.truncated == true)
        #expect(giantSingleBlock.visibleBlockCount == 0)
        #expect(giantSingleBlock.omittedBlockCount == 1)
        #expect(giantSingleBlock.totalCanvasHeight <= AiReportPosterLayoutLimits.maxCanvasHeightPx)
    }

    // MARK: - Shot Video Keyframes Option & Poster Keyframe Selection

    @Test("includeShotVideoKeyframesDefaultsTrueAndSelectPosterKeyframesPrioritizesDeviationsHighlightsAndSpread")
    func includeShotVideoKeyframesDefaultsTrueAndSelectPosterKeyframesPrioritizesDeviationsHighlightsAndSpread() {
        // 1. Default option is true and existing 5-argument initializer preserves default true.
        let defaultOptions = AiReportShareOptions()
        #expect(defaultOptions.includeShotVideoKeyframes == true)

        let legacyCallOptions = AiReportShareOptions(
            theme: .obsidian,
            includeShotCurve: true,
            includeBeanAndTasting: true,
            includePhysicsSummary: true,
            includeSignature: false
        )
        #expect(legacyCallOptions.includeShotVideoKeyframes == true)

        let disabledOptions = AiReportShareOptions(includeShotVideoKeyframes: false)
        #expect(disabledOptions.includeShotVideoKeyframes == false)

        // 2. Empty input and non-positive maxCount return empty list.
        #expect(AiReportPosterKeyframeSpec.selectPosterKeyframes(from: []).isEmpty)

        func makeMoment(
            elapsedMs: Int64,
            videoMs: Int64? = nil,
            title: String,
            tone: ShotReviewMomentTone,
            isFromAiText: Bool = true
        ) -> ShotReviewVideoMoment {
            ShotReviewVideoMoment(
                id: "m-\(elapsedMs)",
                shotElapsedMs: elapsedMs,
                videoTimeMs: videoMs ?? elapsedMs,
                title: title,
                excerpt: "测试片段 \(elapsedMs)",
                tone: tone,
                isFromAiText: isFromAiText
            )
        }

        let mixedMoments: [ShotReviewVideoMoment] = [
            makeMoment(elapsedMs: 5_000, videoMs: 4_600, title: "预浸泡", tone: .neutral),
            makeMoment(elapsedMs: 7_400, videoMs: 7_000, title: "首滴落杯", tone: .highlight),
            makeMoment(elapsedMs: 10_500, videoMs: 10_100, title: "中心汇合", tone: .highlight),
            makeMoment(elapsedMs: 14_200, videoMs: 13_800, title: "通道刺穿", tone: .deviation),
            makeMoment(elapsedMs: 19_000, videoMs: 18_600, title: "19.0s", tone: .neutral),
            makeMoment(elapsedMs: 25_000, videoMs: 24_600, title: "收尾液色", tone: .neutral),
        ]

        #expect(AiReportPosterKeyframeSpec.selectPosterKeyframes(from: mixedMoments, maxCount: 0).isEmpty)

        // Prioritizes .deviation (14.2s) + .highlight (7.4s, 10.5s) + widest chronological .neutral (25.0s), sorted chronologically.
        let selected = AiReportPosterKeyframeSpec.selectPosterKeyframes(from: mixedMoments, maxCount: 4)
        #expect(selected.count == 4)
        #expect(selected.map(\.shotElapsedMs) == [7_400, 10_500, 14_200, 25_000])
        #expect(selected.map(\.videoTimeMs) == [7_000, 10_100, 13_800, 24_600])
        #expect(selected.map(\.isAnomaly) == [false, false, true, false])
        #expect(selected[0].badgeText == "7.4s · 首滴落杯")
        #expect(selected[2].badgeText == "14.2s · 通道刺穿")

        // When title already equals formatted seconds, badgeText avoids duplicating `"19.0s · 19.0s"`.
        let smallPool = [
            makeMoment(elapsedMs: 19_000, title: "19.0s", tone: .neutral),
            makeMoment(elapsedMs: 7_400, title: "首滴落杯", tone: .highlight),
        ]
        let smallSelected = AiReportPosterKeyframeSpec.selectPosterKeyframes(from: smallPool, maxCount: 4)
        #expect(smallSelected.map(\.shotElapsedMs) == [7_400, 19_000])
        #expect(smallSelected[1].badgeText == "19.0s")

        // When > 4 deviations exist, selects 4 maximizing chronological spread (including earliest & latest).
        let manyDeviations = [6_000, 9_000, 12_000, 16_000, 20_000, 25_000].map {
            makeMoment(elapsedMs: Int64($0), title: "通道异常", tone: .deviation)
        }
        let spreadDevs = AiReportPosterKeyframeSpec.selectPosterKeyframes(from: manyDeviations, maxCount: 4)
        #expect(spreadDevs.count == 4)
        #expect(spreadDevs.first?.shotElapsedMs == 6_000)
        #expect(spreadDevs.last?.shotElapsedMs == 25_000)
        #expect(spreadDevs.allSatisfy { $0.isAnomaly })
        #expect(spreadDevs.map(\.shotElapsedMs) == spreadDevs.map(\.shotElapsedMs).sorted())
    }
}
