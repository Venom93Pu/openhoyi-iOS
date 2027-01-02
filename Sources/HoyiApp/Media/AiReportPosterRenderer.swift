import CoreGraphics
import CoreText
import Foundation
import HoyiData
import HoyiPresentation
import UIKit

/// Single upright-oriented bottomless extraction video frame embedded into the
/// 1080px AI report long poster alongside its calibrated/relative badge caption.
public struct AiReportPosterKeyframeImage: Equatable, Sendable {
    public let cgImage: CGImage
    public let badgeText: String
    public let isAnomaly: Bool

    public init(
        cgImage: CGImage,
        badgeText: String,
        isAnomaly: Bool = false
    ) {
        self.cgImage = cgImage
        self.badgeText = badgeText
        self.isAnomaly = isAnomaly
    }

    public static func == (lhs: AiReportPosterKeyframeImage, rhs: AiReportPosterKeyframeImage) -> Bool {
        lhs.badgeText == rhs.badgeText
            && lhs.isAnomaly == rhs.isAnomaly
            && lhs.cgImage === rhs.cgImage
    }
}

/// Sendable input payload for rendering an AI coffee analysis report as a 1080px HD long poster
/// or clean plain-text export, optionally combined with extraction curve, bottomless video keyframes,
/// bean/tasting notes, puck physics summary, and bar signature.
public struct AiReportShareInput: Equatable, Sendable {
    public let title: String
    public let markdownBody: String
    public let dateText: String
    public let modelName: String?
    public let shotInput: ShotShareRenderInput?
    public let physicsSummary: ShotPhysicsSummary?
    public let shopSignature: String?
    public let language: AppLanguage
    public let shotVideoKeyframes: [AiReportPosterKeyframeImage]

    public init(
        title: String,
        markdownBody: String,
        dateText: String,
        modelName: String? = nil,
        shotInput: ShotShareRenderInput? = nil,
        physicsSummary: ShotPhysicsSummary? = nil,
        shopSignature: String? = nil,
        language: AppLanguage = .chinese,
        shotVideoKeyframes: [AiReportPosterKeyframeImage] = []
    ) {
        self.title = title
        self.markdownBody = markdownBody
        self.dateText = dateText
        self.modelName = modelName
        self.shotInput = shotInput
        self.physicsSummary = physicsSummary
        self.shopSignature = shopSignature
        self.language = language
        self.shotVideoKeyframes = shotVideoKeyframes
    }
}

/// Result wrapper carrying the rendered long poster alongside safe height-limit truncation metadata.
struct AiReportRenderedPoster {
    let image: UIImage
    let wasTruncated: Bool
    let omittedBlockCount: Int
}

/// Off-screen 1080px dynamic-height CoreGraphics/CoreText renderer for AI analysis long screenshots.
/// Reuses `PosterCardRenderer`'s Porcelain/Obsidian Studio visual system and 6+1 extraction curve renderer,
/// safely clamped to `<= 16,000px` total height to prevent extreme bitmap OOM.
enum AiReportPosterRenderer {
    static let canvasWidth: CGFloat = CGFloat(AiReportPosterLayoutLimits.canvasWidthPx)
    private static let padX: CGFloat = PosterCardRenderer.padX
    private static let topPad: CGFloat = 58
    private static let cardGap: CGFloat = PosterCardRenderer.cardGap
    private static let innerWidth: CGFloat = PosterCardRenderer.innerWidth
    private static let reportPadX: CGFloat = 44
    private static let reportPadY: CGFloat = 38
    private static let blockGap: CGFloat = 22
    private static let footerHeight: CGFloat = 156

    // MARK: - Prepared Report Body Layout Primitives (Shared with PosterCardRenderer)

    struct PreparedReportSection {
        let headerTitle: String?
        let modelLabel: String?
        let headerHeight: CGFloat
        let cardWidth: CGFloat
        let cardHeight: CGFloat
        let blocks: [MeasuredBlock]
        let truncated: Bool
        let omittedBlockCount: Int
        let overflowNoticeText: String?
        let overflowNoticeHeight: CGFloat
    }

    enum MeasuredBlock {
        case heading(level: Int, attributed: NSAttributedString, textHeight: CGFloat, totalHeight: CGFloat)
        case paragraph(attributed: NSAttributedString, height: CGFloat)
        case bulletList(items: [MeasuredListItem], totalHeight: CGFloat)
        case orderedList(items: [MeasuredListItem], totalHeight: CGFloat)
        case blockquote(attributed: NSAttributedString, textHeight: CGFloat, boxHeight: CGFloat)
        case gridTable(headers: [NSAttributedString], rows: [[NSAttributedString]], colWidths: [CGFloat], headerHeight: CGFloat, rowHeights: [CGFloat], totalHeight: CGFloat)
        case keyValueTable(cards: [MeasuredKeyValueCard], totalHeight: CGFloat)
        case codeBlock(language: String?, attributed: NSAttributedString, codeHeight: CGFloat, boxHeight: CGFloat)
        case thematicBreak(totalHeight: CGFloat)

        var height: CGFloat {
            switch self {
            case .heading(_, _, _, let h): return h
            case .paragraph(_, let h): return h
            case .bulletList(_, let h): return h
            case .orderedList(_, let h): return h
            case .blockquote(_, _, let h): return h
            case .gridTable(_, _, _, _, _, let h): return h
            case .keyValueTable(_, let h): return h
            case .codeBlock(_, _, _, let h): return h
            case .thematicBreak(let h): return h
            }
        }
    }

    struct MeasuredListItem {
        let indentLevel: Int
        let marker: String
        let attributed: NSAttributedString
        let height: CGFloat
    }

    struct MeasuredKeyValueRow {
        let keyAttributed: NSAttributedString
        let valueAttributed: NSAttributedString
        let height: CGFloat
    }

    struct MeasuredKeyValueCard {
        let rows: [MeasuredKeyValueRow]
        let height: CGFloat
    }

    // MARK: - Public Rendering & Export API

    @MainActor
    static func renderLongImage(
        input: AiReportShareInput,
        options: AiReportShareOptions = AiReportShareOptions()
    ) -> UIImage {
        renderLongImageWithMetadata(input: input, options: options).image
    }

    @MainActor
    static func renderLongImageWithMetadata(
        input: AiReportShareInput,
        options: AiReportShareOptions = AiReportShareOptions()
    ) -> AiReportRenderedPoster {
        let palette = ShareCardPalette.of(options.theme)
        let isZh = (input.language == .chinese)

        // 1. Header measurements
        let eyebrowFont = PosterCardRenderer.posterFont(size: 22, weight: 700, language: input.language, monospacedDigits: true)
        let titleFont = PosterCardRenderer.posterFont(size: 46, weight: 700, language: input.language)
        let subFont = PosterCardRenderer.posterFont(size: 25, weight: 400, language: input.language, monospacedDigits: true)
        let modelPillFont = PosterCardRenderer.posterFont(size: 22, weight: 700, language: input.language)

        let modelPillText = PosterCardRenderer.nonBlank(input.modelName)
        let modelPillWidth = modelPillText.map { min(320, PosterCardRenderer.textWidth($0, font: modelPillFont) + 38) } ?? 0
        let modelPillHeight: CGFloat = 46

        let resolvedTitle = PosterCardRenderer.nonBlank(input.title)
            ?? AiReportMarkdownParser.suggestReportTitle(
                from: input.markdownBody,
                fallback: isZh ? "AI 咖啡分析报告" : "AI Coffee Analysis Report"
            )
        let titleMaxWidth = max(360, innerWidth - (modelPillWidth > 0 ? modelPillWidth + 24 : 0))
        let titleHeight = PosterCardRenderer.measuredTextHeight(
            resolvedTitle,
            font: titleFont,
            maxWidth: titleMaxWidth,
            lineSpacing: 8,
            maxLines: 3
        )

        var headerMetaParts: [String] = []
        if let dt = PosterCardRenderer.nonBlank(input.dateText) {
            headerMetaParts.append(dt)
        }
        if options.includeSignature, let sig = PosterCardRenderer.trimmedSignature(input.shopSignature ?? input.shotInput?.shopSignature) {
            headerMetaParts.append(sig)
        }
        let headerMetaLine = headerMetaParts.joined(separator: " · ")
        let headerHeight: CGFloat = 38 + titleHeight + (headerMetaLine.isEmpty ? 8 : 40)

        // 2. Optional Shot Curve + KPI section
        let showShotSection = options.includeShotCurve && input.shotInput != nil
        let shotKpis: [PosterKpiItem] = showShotSection ? PosterCardRenderer.buildShotKpiItems(input: input.shotInput!) : []
        let shotSectionHeaderH: CGFloat = showShotSection ? 38 : 0
        let shotKpiHeight: CGFloat = showShotSection ? 136 : 0
        let shotChartHeight: CGFloat = showShotSection ? 448 : 0
        let shotTotalBlockH: CGFloat = showShotSection
            ? (shotSectionHeaderH + 12 + shotKpiHeight + 18 + shotChartHeight)
            : 0

        // 3. Optional Bottomless Video Keyframes Gallery card
        let activeVideoKeyframes: [AiReportPosterKeyframeImage] = options.includeShotVideoKeyframes
            ? Array(input.shotVideoKeyframes.prefix(4))
            : []
        let keyframesLayout = measureKeyframesGalleryCard(frames: activeVideoKeyframes, cardWidth: innerWidth)

        // 4. Optional Bean & Tasting card
        let beanLayout = (options.includeBeanAndTasting && input.shotInput != nil)
            ? measureBeanAndTastingCard(shotInput: input.shotInput!, language: input.language)
            : nil

        // 5. Optional Physics Summary card
        let physicsDigest: AiReportPhysicsDigest? = {
            guard options.includePhysicsSummary, let summary = input.physicsSummary else { return nil }
            return AiReportPhysicsDigest.build(from: summary, language: input.language)
        }()
        let physicsCardHeight: CGFloat = physicsDigest != nil ? 332 : 0

        var prefixHeight = topPad + headerHeight + cardGap
        if showShotSection { prefixHeight += shotTotalBlockH + cardGap }
        if let keyframesLayout { prefixHeight += keyframesLayout.cardHeight + cardGap }
        if let beanLayout { prefixHeight += beanLayout.cardHeight + cardGap }
        if physicsCardHeight > 0 { prefixHeight += physicsCardHeight + cardGap }

        let maxReportCardHeight = max(
            260,
            CGFloat(AiReportPosterLayoutLimits.maxCanvasHeightPx) - prefixHeight - cardGap - 12 - footerHeight
        )

        let preparedBody = prepareReportSection(
            title: isZh ? "分析正文" : "Analysis Report",
            modelLabel: nil,
            markdownBody: input.markdownBody,
            cardWidth: innerWidth,
            maxCardHeight: maxReportCardHeight,
            palette: palette,
            language: input.language
        )

        let rawTotalHeight = prefixHeight + preparedBody.cardHeight + cardGap + 12 + footerHeight
        let totalHeight = CGFloat(AiReportPosterLayoutLimits.clampCanvasHeight(Double(rawTotalHeight)))

        let renderer = PosterCardRenderer.makeRenderer(width: canvasWidth, height: totalHeight)
        let image = renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            PosterCardRenderer.drawCardFrame(ctx: ctx, width: canvasWidth, height: totalHeight, palette: palette)
            PosterCardRenderer.drawTopAccentStrip(ctx: ctx, width: canvasWidth, palette: palette)

            var y = topPad

            // Header
            let eyebrowText = isZh ? "OpenHOYI · AI 分析报告" : "OpenHOYI · AI Coffee Analysis"
            let maxEyebrowW = max(260, innerWidth - (modelPillWidth > 0 ? modelPillWidth + 24 : 0))
            PosterCardRenderer.drawSingleLineText(
                eyebrowText,
                at: CGPoint(x: padX, y: y),
                maxWidth: maxEyebrowW,
                font: eyebrowFont,
                color: PosterCardRenderer.uiColor(palette.muted)
            )
            if let modelPillText {
                PosterCardRenderer.drawPill(
                    ctx: ctx,
                    text: modelPillText,
                    rightX: padX + innerWidth,
                    topY: y - 2,
                    height: modelPillHeight,
                    width: modelPillWidth,
                    font: modelPillFont,
                    palette: palette
                )
            }
            PosterCardRenderer.drawWrappedText(
                resolvedTitle,
                in: CGRect(x: padX, y: y + 36, width: titleMaxWidth, height: titleHeight + 8),
                font: titleFont,
                color: PosterCardRenderer.uiColor(palette.ink),
                lineSpacing: 8,
                maxLines: 3
            )
            if !headerMetaLine.isEmpty {
                PosterCardRenderer.drawSingleLineText(
                    headerMetaLine,
                    at: CGPoint(x: padX, y: y + 36 + titleHeight + 10),
                    maxWidth: innerWidth,
                    font: subFont,
                    color: PosterCardRenderer.uiColor(palette.muted)
                )
            }
            y += headerHeight + cardGap

            // Optional Shot Curve & Core KPIs
            if showShotSection, let shot = input.shotInput {
                let secHeadFont = PosterCardRenderer.posterFont(size: 24, weight: 700, language: input.language)
                let secSubFont = PosterCardRenderer.posterFont(size: 22, weight: 400, language: input.language, monospacedDigits: true)
                let curveLabel = PosterCardRenderer.nonBlank(shot.curveName) ?? (isZh ? "关联萃取曲线" : "Attached Extraction")
                PosterCardRenderer.drawSingleLineText(
                    isZh ? "萃取曲线 · \(curveLabel)" : "Extraction · \(curveLabel)",
                    at: CGPoint(x: padX, y: y + 4),
                    maxWidth: innerWidth - 260,
                    font: secHeadFont,
                    color: PosterCardRenderer.uiColor(palette.ink)
                )
                if let shotDt = PosterCardRenderer.nonBlank(shot.dateText) {
                    let dtW = min(250, PosterCardRenderer.textWidth(shotDt, font: secSubFont))
                    PosterCardRenderer.drawSingleLineText(
                        shotDt,
                        at: CGPoint(x: padX + innerWidth - dtW, y: y + 6),
                        maxWidth: dtW + 4,
                        font: secSubFont,
                        color: PosterCardRenderer.uiColor(palette.muted)
                    )
                }
                y += shotSectionHeaderH + 12

                PosterCardRenderer.drawKpiRow(
                    ctx: ctx,
                    left: padX,
                    top: y,
                    width: innerWidth,
                    height: shotKpiHeight,
                    items: shotKpis,
                    palette: palette,
                    language: input.language
                )
                y += shotKpiHeight + 18

                let chartRect = CGRect(x: padX, y: y, width: innerWidth, height: shotChartHeight)
                PosterCardRenderer.drawEmbeddedShotChartCard(
                    ctx: ctx,
                    card: chartRect,
                    samples: shot.samples,
                    options: ShotShareOptions(theme: options.theme),
                    palette: palette,
                    language: input.language
                )
                y += shotChartHeight + cardGap
            }

            // Optional Bottomless Video Keyframes Gallery Card
            if let keyframesLayout {
                drawKeyframesGalleryCard(
                    ctx: ctx,
                    rect: CGRect(x: padX, y: y, width: innerWidth, height: keyframesLayout.cardHeight),
                    frames: activeVideoKeyframes,
                    layout: keyframesLayout,
                    palette: palette,
                    language: input.language
                )
                y += keyframesLayout.cardHeight + cardGap
            }

            // Optional Bean & Tasting Card
            if let beanLayout {
                drawBeanAndTastingCard(
                    ctx: ctx,
                    rect: CGRect(x: padX, y: y, width: innerWidth, height: beanLayout.cardHeight),
                    layout: beanLayout,
                    palette: palette,
                    language: input.language
                )
                y += beanLayout.cardHeight + cardGap
            }

            // Optional Puck Physics Summary Card
            if let physicsDigest {
                drawPhysicsSummaryCard(
                    ctx: ctx,
                    rect: CGRect(x: padX, y: y, width: innerWidth, height: physicsCardHeight),
                    digest: physicsDigest,
                    palette: palette,
                    language: input.language
                )
                y += physicsCardHeight + cardGap
            }

            // Main Markdown Report Body Card
            drawReportSection(
                ctx: ctx,
                origin: CGPoint(x: padX, y: y),
                section: preparedBody,
                palette: palette,
                language: input.language
            )

            // Brand Footer
            let footerRect = CGRect(x: 0, y: totalHeight - footerHeight, width: canvasWidth, height: footerHeight)
            let effectiveSig = options.includeSignature
                ? PosterCardRenderer.trimmedSignature(input.shopSignature ?? input.shotInput?.shopSignature)
                : nil
            let footerTitle = effectiveSig ?? "OpenHOYI"
            let footerLine1 = isZh
                ? "OpenHOYI · AI 分析报告长图"
                : "OpenHOYI · AI Analysis Long Poster"
            let footerLine2 = isZh
                ? "本机离线排版生成 · 仅作冲煮参考"
                : "Rendered locally · Advisory brew notes"
            PosterCardRenderer.drawBrandFooter(
                ctx: ctx,
                rect: footerRect,
                palette: palette,
                title: footerTitle,
                subtitleLine1: footerLine1,
                subtitleLine2: footerLine2,
                qrImage: nil,
                language: input.language
            )
        }

        return AiReportRenderedPoster(
            image: image,
            wasTruncated: preparedBody.truncated,
            omittedBlockCount: preparedBody.omittedBlockCount
        )
    }

    nonisolated static func pngData(for image: UIImage) -> Data? {
        image.pngData()
    }

    nonisolated static func plainTextExport(
        input: AiReportShareInput,
        options: AiReportShareOptions = AiReportShareOptions()
    ) -> String {
        let shot = input.shotInput
        let payload = AiReportTextExportPayload(
            title: input.title,
            markdownBody: input.markdownBody,
            dateText: input.dateText,
            modelName: input.modelName,
            curveName: shot?.curveName,
            shotDateText: shot?.dateText,
            doseText: shot?.doseText,
            yieldText: shot?.yieldText,
            ratioText: shot?.ratioText,
            durationText: shot?.durationText,
            peakPressureText: shot?.peakPressureText,
            temperatureText: shot?.temperatureText,
            beanName: shot?.beanName,
            roaster: shot?.roaster,
            grindSetting: shot?.grindSetting,
            rating: shot?.rating,
            flavorNotes: shot?.flavorNotes,
            tastingNote: shot?.tastingNote,
            physicsSummary: input.physicsSummary,
            shopSignature: input.shopSignature ?? shot?.shopSignature,
            language: input.language
        )
        return AiReportShareTextFormatter.plainTextExport(payload: payload, options: options)
    }

    // MARK: - Reusable Rich Markdown Section Preparation & Drawing

    @MainActor
    static func prepareReportSection(
        title: String?,
        modelLabel: String?,
        markdownBody: String,
        cardWidth: CGFloat,
        maxCardHeight: CGFloat,
        palette: ShareCardPalette,
        language: AppLanguage
    ) -> PreparedReportSection {
        let isZh = (language == .chinese)
        let contentWidth = max(240, cardWidth - reportPadX * 2)
        let hasHeader = (PosterCardRenderer.nonBlank(title) != nil || PosterCardRenderer.nonBlank(modelLabel) != nil)
        let headerHeight: CGFloat = hasHeader ? 58 : 0

        let document = AiReportMarkdownParser.parse(markdownBody)
        var measuredAll: [MeasuredBlock] = document.blocks.map { block in
            measureBlock(block, contentWidth: contentWidth, palette: palette, language: language)
        }

        if measuredAll.isEmpty {
            let emptyText = isZh ? "（暂无正文内容）" : "(No report content)"
            let attr = buildAttributedString(
                spans: [.text(emptyText)],
                fontSize: 26,
                baseWeight: 400,
                textColor: PosterCardRenderer.uiColor(palette.muted),
                lineSpacing: 11,
                palette: palette,
                language: language
            )
            let h = measureAttributedHeight(attr, maxWidth: contentWidth)
            measuredAll = [.paragraph(attributed: attr, height: h)]
        }

        let noticeFont = PosterCardRenderer.posterFont(size: 22, weight: 500, language: language)
        let noticeHeightEstimate: CGFloat = 72
        let chromeHeight = reportPadY * 2 + headerHeight

        let plan = AiReportPosterLayoutLimits.planVerticalBudget(
            prefixHeight: 0,
            blockHeights: measuredAll.map { Double($0.height) },
            blockSpacing: Double(blockGap),
            bodyChromeHeight: Double(chromeHeight),
            footerHeight: 0,
            overflowNoticeHeight: Double(noticeHeightEstimate),
            maxHeight: Double(max(240, maxCardHeight))
        )

        var finalBlocks = Array(measuredAll.prefix(plan.visibleBlockCount))
        var truncated = plan.truncated || document.truncated
        var omittedCount = plan.omittedBlockCount

        // Fallback if even the first block alone exceeds available height (e.g. single giant wall of text):
        // slice the first paragraph/codeBlock cleanly via CoreText CTFramesetter so we NEVER overflow 16,000px.
        if finalBlocks.isEmpty, let firstBlock = measuredAll.first {
            let availableForFirst = max(120, maxCardHeight - chromeHeight - noticeHeightEstimate - blockGap)
            if let sliced = sliceOversizedFirstBlock(firstBlock, contentWidth: contentWidth, maxHeight: availableForFirst) {
                finalBlocks = [sliced]
                omittedCount = max(1, measuredAll.count - 1)
                truncated = true
            }
        }

        let overflowNoticeText: String? = truncated
            ? (isZh
                ? (omittedCount > 0
                    ? "内容较长，长图已展示核心前文（余下 \(omittedCount) 段可点「复制文字」查看全文）"
                    : "内容较长，长图已按安全尺寸展示核心前文，可点「复制文字」查看完整全文")
                : (omittedCount > 0
                    ? "Long report capped at safe image height (\(omittedCount) more sections via Copy Text)"
                    : "Long report capped at safe image height; use Copy Text for full report"))
            : nil

        let overflowNoticeHeight: CGFloat = overflowNoticeText.map { text in
            PosterCardRenderer.measuredTextHeight(text, font: noticeFont, maxWidth: contentWidth - 40, lineSpacing: 6, maxLines: 2) + 32
        } ?? 0

        var blocksHeight: CGFloat = 0
        for (idx, block) in finalBlocks.enumerated() {
            if idx > 0 { blocksHeight += blockGap }
            blocksHeight += block.height
        }
        if overflowNoticeHeight > 0 {
            if !finalBlocks.isEmpty { blocksHeight += blockGap }
            blocksHeight += overflowNoticeHeight
        }

        let cardHeight = min(maxCardHeight, ceil(chromeHeight + blocksHeight))
        return PreparedReportSection(
            headerTitle: PosterCardRenderer.nonBlank(title),
            modelLabel: PosterCardRenderer.nonBlank(modelLabel),
            headerHeight: headerHeight,
            cardWidth: cardWidth,
            cardHeight: max(180, cardHeight),
            blocks: finalBlocks,
            truncated: truncated,
            omittedBlockCount: omittedCount,
            overflowNoticeText: overflowNoticeText,
            overflowNoticeHeight: overflowNoticeHeight
        )
    }

    @MainActor
    static func drawReportSection(
        ctx: CGContext,
        origin: CGPoint,
        section: PreparedReportSection,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        let cardRect = CGRect(x: origin.x, y: origin.y, width: section.cardWidth, height: section.cardHeight)
        PosterCardRenderer.drawSurfaceCard(ctx: ctx, rect: cardRect, radius: 28, palette: palette)

        let leftX = cardRect.minX + reportPadX
        let contentW = section.cardWidth - reportPadX * 2
        var y = cardRect.minY + reportPadY

        if section.headerHeight > 0 {
            let headFont = PosterCardRenderer.posterFont(size: 25, weight: 700, language: language)
            let pillFont = PosterCardRenderer.posterFont(size: 20, weight: 700, language: language)

            // Accent pill dot + section title
            ctx.setFillColor(PosterCardRenderer.cgColor(palette.pressure))
            ctx.fillEllipse(in: CGRect(x: leftX, y: y + 10, width: 12, height: 12))

            var pillWidth: CGFloat = 0
            if let modelLabel = section.modelLabel {
                pillWidth = min(280, PosterCardRenderer.textWidth(modelLabel, font: pillFont) + 32)
                PosterCardRenderer.drawPill(
                    ctx: ctx,
                    text: modelLabel,
                    rightX: leftX + contentW,
                    topY: y - 2,
                    height: 38,
                    width: pillWidth,
                    font: pillFont,
                    palette: palette
                )
            }

            if let headerTitle = section.headerTitle {
                let maxTitleW = max(180, contentW - 24 - (pillWidth > 0 ? pillWidth + 16 : 0))
                PosterCardRenderer.drawSingleLineText(
                    headerTitle,
                    at: CGPoint(x: leftX + 22, y: y),
                    maxWidth: maxTitleW,
                    font: headFont,
                    color: PosterCardRenderer.uiColor(palette.ink)
                )
            }

            let ruleY = y + section.headerHeight - 14
            ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.rule))
            ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: leftX, y: ruleY))
            ctx.addLine(to: CGPoint(x: leftX + contentW, y: ruleY))
            ctx.strokePath()

            y += section.headerHeight
        }

        for (idx, block) in section.blocks.enumerated() {
            if idx > 0 { y += blockGap }
            drawMeasuredBlock(ctx: ctx, block: block, leftX: leftX, topY: y, contentWidth: contentW, palette: palette, language: language)
            y += block.height
        }

        if let noticeText = section.overflowNoticeText, section.overflowNoticeHeight > 0 {
            if !section.blocks.isEmpty { y += blockGap }
            let noticeRect = CGRect(x: leftX, y: y, width: contentW, height: section.overflowNoticeHeight)
            PosterCardRenderer.drawRoundedRect(
                ctx: ctx,
                rect: noticeRect,
                radius: 16,
                fill: PosterCardRenderer.uiColor(palette.noteFill),
                stroke: PosterCardRenderer.uiColor(palette.cardBorder),
                lineWidth: 2
            )
            let noticeFont = PosterCardRenderer.posterFont(size: 22, weight: 500, language: language)
            PosterCardRenderer.drawWrappedText(
                noticeText,
                in: CGRect(x: noticeRect.minX + 20, y: noticeRect.minY + 14, width: contentW - 40, height: noticeRect.height - 24),
                font: noticeFont,
                color: PosterCardRenderer.uiColor(palette.muted),
                lineSpacing: 6,
                maxLines: 2
            )
        }
    }

    // MARK: - Block Measurement & Rendering

    @MainActor
    private static func measureBlock(
        _ block: AiReportMarkdownBlock,
        contentWidth: CGFloat,
        palette: ShareCardPalette,
        language: AppLanguage
    ) -> MeasuredBlock {
        switch block {
        case .heading(let level, let spans):
            let fontSize: CGFloat = level == 1 ? 34 : (level == 2 ? 30 : 26)
            let weight = level <= 2 ? 700 : 550
            let indent: CGFloat = level <= 2 ? 18 : 0
            let attr = buildAttributedString(
                spans: spans,
                fontSize: fontSize,
                baseWeight: weight,
                textColor: PosterCardRenderer.uiColor(palette.ink),
                lineSpacing: 8,
                palette: palette,
                language: language
            )
            let textH = measureAttributedHeight(attr, maxWidth: contentWidth - indent)
            let topPad: CGFloat = level <= 2 ? 10 : 4
            let bottomPad: CGFloat = level <= 2 ? 12 : 4
            return .heading(level: level, attributed: attr, textHeight: textH, totalHeight: topPad + textH + bottomPad)

        case .paragraph(let spans):
            let attr = buildAttributedString(
                spans: spans,
                fontSize: 26,
                baseWeight: 400,
                textColor: PosterCardRenderer.uiColor(palette.subInk),
                lineSpacing: 11,
                palette: palette,
                language: language
            )
            let h = measureAttributedHeight(attr, maxWidth: contentWidth)
            return .paragraph(attributed: attr, height: h)

        case .bulletList(let items):
            let itemGap: CGFloat = 12
            var measured: [MeasuredListItem] = []
            var totalH: CGFloat = 0
            for (idx, item) in items.enumerated() {
                let leftOffset = CGFloat(item.indentLevel) * 26 + 28
                let attr = buildAttributedString(
                    spans: item.spans,
                    fontSize: 25,
                    baseWeight: 400,
                    textColor: PosterCardRenderer.uiColor(palette.subInk),
                    lineSpacing: 10,
                    palette: palette,
                    language: language
                )
                let h = measureAttributedHeight(attr, maxWidth: max(140, contentWidth - leftOffset))
                measured.append(MeasuredListItem(indentLevel: item.indentLevel, marker: "•", attributed: attr, height: h))
                totalH += (idx > 0 ? itemGap : 0) + h
            }
            return .bulletList(items: measured, totalHeight: totalH)

        case .orderedList(let items):
            let itemGap: CGFloat = 12
            var measured: [MeasuredListItem] = []
            var totalH: CGFloat = 0
            for (idx, item) in items.enumerated() {
                let num = item.ordinal ?? (idx + 1)
                let leftOffset = CGFloat(item.indentLevel) * 26 + 44
                let attr = buildAttributedString(
                    spans: item.spans,
                    fontSize: 25,
                    baseWeight: 400,
                    textColor: PosterCardRenderer.uiColor(palette.subInk),
                    lineSpacing: 10,
                    palette: palette,
                    language: language
                )
                let h = measureAttributedHeight(attr, maxWidth: max(140, contentWidth - leftOffset))
                measured.append(MeasuredListItem(indentLevel: item.indentLevel, marker: "\(num).", attributed: attr, height: h))
                totalH += (idx > 0 ? itemGap : 0) + h
            }
            return .orderedList(items: measured, totalHeight: totalH)

        case .blockquote(let spans):
            let attr = buildAttributedString(
                spans: spans,
                fontSize: 24,
                baseWeight: 400,
                textColor: PosterCardRenderer.uiColor(palette.muted),
                lineSpacing: 10,
                palette: palette,
                language: language
            )
            let textH = measureAttributedHeight(attr, maxWidth: max(140, contentWidth - 48))
            return .blockquote(attributed: attr, textHeight: textH, boxHeight: textH + 34)

        case .table(let table):
            if table.columnCount > 0 && table.columnCount <= 3 {
                let cols = table.columnCount
                let cellPadX: CGFloat = 16
                let cellPadY: CGFloat = 14
                let colW = contentWidth / CGFloat(cols)
                let colWidths = Array(repeating: colW, count: cols)

                let headerAttrs = table.headerSpans.map { spans in
                    buildAttributedString(
                        spans: spans,
                        fontSize: 22,
                        baseWeight: 700,
                        textColor: PosterCardRenderer.uiColor(palette.ink),
                        lineSpacing: 6,
                        palette: palette,
                        language: language
                    )
                }
                let headerTextMaxH = headerAttrs.map { measureAttributedHeight($0, maxWidth: max(60, colW - cellPadX * 2)) }.max() ?? 28
                let headerH = headerTextMaxH + cellPadY * 2

                var rowAttrs: [[NSAttributedString]] = []
                var rowHeights: [CGFloat] = []
                var totalH = headerH

                for row in table.rowSpans {
                    let cells = (0..<cols).map { colIdx -> NSAttributedString in
                        let spans = colIdx < row.count ? row[colIdx] : []
                        return buildAttributedString(
                            spans: spans,
                            fontSize: 22,
                            baseWeight: colIdx == 0 ? 550 : 400,
                            textColor: PosterCardRenderer.uiColor(colIdx == 0 ? palette.ink : palette.subInk),
                            lineSpacing: 6,
                            palette: palette,
                            language: language
                        )
                    }
                    let rowMaxTextH = cells.map { measureAttributedHeight($0, maxWidth: max(60, colW - cellPadX * 2)) }.max() ?? 26
                    let rh = rowMaxTextH + cellPadY * 2
                    rowAttrs.append(cells)
                    rowHeights.append(rh)
                    totalH += rh
                }
                return .gridTable(
                    headers: headerAttrs,
                    rows: rowAttrs,
                    colWidths: colWidths,
                    headerHeight: headerH,
                    rowHeights: rowHeights,
                    totalHeight: totalH
                )
            } else {
                // Wide tables (> 3 columns) automatically project to clean key-value stacked cards.
                let cardGapLocal: CGFloat = 12
                let innerW = max(180, contentWidth - 44)
                let keyW = floor(innerW * 0.34)
                let valW = max(100, innerW - keyW - 18)
                var measuredCards: [MeasuredKeyValueCard] = []
                var totalH: CGFloat = 0

                for (cardIdx, pairs) in table.keyValueCards.enumerated() {
                    var measuredRows: [MeasuredKeyValueRow] = []
                    var cardH: CGFloat = 28
                    for (pairIdx, pair) in pairs.enumerated() {
                        let kAttr = buildAttributedString(
                            spans: pair.keySpans,
                            fontSize: 21,
                            baseWeight: 550,
                            textColor: PosterCardRenderer.uiColor(palette.muted),
                            lineSpacing: 5,
                            palette: palette,
                            language: language
                        )
                        let vAttr = buildAttributedString(
                            spans: pair.valueSpans,
                            fontSize: 22,
                            baseWeight: 400,
                            textColor: PosterCardRenderer.uiColor(palette.ink),
                            lineSpacing: 5,
                            palette: palette,
                            language: language
                        )
                        let kh = measureAttributedHeight(kAttr, maxWidth: keyW)
                        let vh = measureAttributedHeight(vAttr, maxWidth: valW)
                        let rh = max(kh, vh)
                        measuredRows.append(MeasuredKeyValueRow(keyAttributed: kAttr, valueAttributed: vAttr, height: rh))
                        cardH += (pairIdx > 0 ? 14 : 0) + rh
                    }
                    measuredCards.append(MeasuredKeyValueCard(rows: measuredRows, height: cardH))
                    totalH += (cardIdx > 0 ? cardGapLocal : 0) + cardH
                }
                return .keyValueTable(cards: measuredCards, totalHeight: max(40, totalH))
            }

        case .codeBlock(let lang, let code):
            let mono = UIFont.monospacedSystemFont(ofSize: 21, weight: .regular)
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 7
            para.lineBreakMode = .byWordWrapping
            let attr = NSAttributedString(
                string: code,
                attributes: [
                    .font: mono,
                    .foregroundColor: PosterCardRenderer.uiColor(palette.ink),
                    .paragraphStyle: para,
                ]
            )
            let codeH = measureAttributedHeight(attr, maxWidth: max(140, contentWidth - 44))
            let langH: CGFloat = (lang?.isEmpty == false) ? 30 : 0
            return .codeBlock(language: lang, attributed: attr, codeHeight: codeH, boxHeight: 36 + langH + codeH)

        case .thematicBreak:
            return .thematicBreak(totalHeight: 22)
        }
    }

    @MainActor
    private static func drawMeasuredBlock(
        ctx: CGContext,
        block: MeasuredBlock,
        leftX: CGFloat,
        topY: CGFloat,
        contentWidth: CGFloat,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        switch block {
        case .heading(let level, let attributed, let textH, let totalH):
            let topPad: CGFloat = level <= 2 ? 10 : 4
            let indent: CGFloat = level <= 2 ? 18 : 0
            if level <= 2 {
                let barRect = CGRect(x: leftX, y: topY + topPad + 4, width: 6, height: max(24, textH - 8))
                PosterCardRenderer.drawRoundedRect(
                    ctx: ctx,
                    rect: barRect,
                    radius: 3,
                    fill: PosterCardRenderer.uiColor(palette.pressure)
                )
            }
            drawAttributed(attributed, in: CGRect(x: leftX + indent, y: topY + topPad, width: contentWidth - indent, height: textH + 6))
            if level <= 2 {
                let ruleY = topY + totalH - 2
                ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.rule))
                ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: leftX, y: ruleY))
                ctx.addLine(to: CGPoint(x: leftX + contentWidth, y: ruleY))
                ctx.strokePath()
            }

        case .paragraph(let attributed, let height):
            drawAttributed(attributed, in: CGRect(x: leftX, y: topY, width: contentWidth, height: height + 6))

        case .bulletList(let items, _):
            let itemGap: CGFloat = 12
            var y = topY
            for (idx, item) in items.enumerated() {
                if idx > 0 { y += itemGap }
                let indentPx = CGFloat(item.indentLevel) * 26
                let dotCenterY = y + 16
                let dotRect = CGRect(x: leftX + indentPx + 6, y: dotCenterY - 4.5, width: 9, height: 9)
                if item.indentLevel == 0 {
                    ctx.setFillColor(PosterCardRenderer.cgColor(palette.pressure))
                    ctx.fillEllipse(in: dotRect)
                } else {
                    ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.muted))
                    ctx.setLineWidth(2)
                    ctx.strokeEllipse(in: dotRect)
                }
                let textLeft = leftX + indentPx + 28
                drawAttributed(item.attributed, in: CGRect(x: textLeft, y: y, width: max(140, contentWidth - indentPx - 28), height: item.height + 6))
                y += item.height
            }

        case .orderedList(let items, _):
            let itemGap: CGFloat = 12
            let numFont = PosterCardRenderer.posterFont(size: 24, weight: 700, language: .english, monospacedDigits: true)
            var y = topY
            for (idx, item) in items.enumerated() {
                if idx > 0 { y += itemGap }
                let indentPx = CGFloat(item.indentLevel) * 26
                PosterCardRenderer.drawSingleLineText(
                    item.marker,
                    at: CGPoint(x: leftX + indentPx, y: y + 1),
                    maxWidth: 40,
                    font: numFont,
                    color: PosterCardRenderer.uiColor(palette.pressure)
                )
                let textLeft = leftX + indentPx + 44
                drawAttributed(item.attributed, in: CGRect(x: textLeft, y: y, width: max(140, contentWidth - indentPx - 44), height: item.height + 6))
                y += item.height
            }

        case .blockquote(let attributed, let textH, let boxH):
            let boxRect = CGRect(x: leftX, y: topY, width: contentWidth, height: boxH)
            PosterCardRenderer.drawRoundedRect(
                ctx: ctx,
                rect: boxRect,
                radius: 16,
                fill: PosterCardRenderer.uiColor(palette.noteFill),
                stroke: PosterCardRenderer.uiColor(palette.cardBorder),
                lineWidth: 1.5
            )
            PosterCardRenderer.drawRoundedRect(
                ctx: ctx,
                rect: CGRect(x: boxRect.minX + 12, y: boxRect.minY + 14, width: 6, height: max(16, boxH - 28)),
                radius: 3,
                fill: PosterCardRenderer.uiColor(palette.pressure, alpha: 0.75)
            )
            drawAttributed(attributed, in: CGRect(x: boxRect.minX + 32, y: boxRect.minY + 17, width: max(140, contentWidth - 48), height: textH + 6))

        case .gridTable(let headers, let rows, let colWidths, let headerH, let rowHeights, let totalH):
            let tableRect = CGRect(x: leftX, y: topY, width: contentWidth, height: totalH)
            ctx.saveGState()
            let clipPath = UIBezierPath(roundedRect: tableRect, cornerRadius: 16).cgPath
            ctx.addPath(clipPath)
            ctx.clip()

            // Tinted header fill
            ctx.setFillColor(PosterCardRenderer.cgColor(palette.noteFill))
            ctx.fill(CGRect(x: leftX, y: topY, width: contentWidth, height: headerH))

            let cellPadX: CGFloat = 16
            let cellPadY: CGFloat = 14
            var cx = leftX
            for (cIdx, hAttr) in headers.enumerated() {
                let cw = colWidths[cIdx]
                drawAttributed(hAttr, in: CGRect(x: cx + cellPadX, y: topY + cellPadY, width: max(60, cw - cellPadX * 2), height: headerH - cellPadY))
                cx += cw
            }

            var ry = topY + headerH
            for (rIdx, rowCells) in rows.enumerated() {
                let rh = rowHeights[rIdx]
                ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.rule))
                ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: leftX, y: ry))
                ctx.addLine(to: CGPoint(x: leftX + contentWidth, y: ry))
                ctx.strokePath()

                var cellX = leftX
                for (cIdx, cellAttr) in rowCells.enumerated() {
                    let cw = colWidths[cIdx]
                    drawAttributed(cellAttr, in: CGRect(x: cellX + cellPadX, y: ry + cellPadY, width: max(60, cw - cellPadX * 2), height: rh - cellPadY))
                    cellX += cw
                }
                ry += rh
            }
            ctx.restoreGState()

            ctx.addPath(clipPath)
            ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.cardBorder))
            ctx.setLineWidth(2)
            ctx.strokePath()

        case .keyValueTable(let cards, _):
            let cardGapLocal: CGFloat = 12
            let innerW = max(180, contentWidth - 44)
            let keyW = floor(innerW * 0.34)
            let valW = max(100, innerW - keyW - 18)
            var cy = topY
            for (cardIdx, card) in cards.enumerated() {
                if cardIdx > 0 { cy += cardGapLocal }
                let cardRect = CGRect(x: leftX, y: cy, width: contentWidth, height: card.height)
                PosterCardRenderer.drawRoundedRect(
                    ctx: ctx,
                    rect: cardRect,
                    radius: 16,
                    fill: PosterCardRenderer.uiColor(palette.noteFill),
                    stroke: PosterCardRenderer.uiColor(palette.cardBorder),
                    lineWidth: 1.5
                )
                var ry = cardRect.minY + 14
                for (rIdx, row) in card.rows.enumerated() {
                    if rIdx > 0 {
                        ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.rule))
                        ctx.setLineWidth(1)
                        ctx.move(to: CGPoint(x: cardRect.minX + 22, y: ry - 7))
                        ctx.addLine(to: CGPoint(x: cardRect.maxX - 22, y: ry - 7))
                        ctx.strokePath()
                    }
                    drawAttributed(row.keyAttributed, in: CGRect(x: cardRect.minX + 22, y: ry, width: keyW, height: row.height + 4))
                    drawAttributed(row.valueAttributed, in: CGRect(x: cardRect.minX + 22 + keyW + 18, y: ry, width: valW, height: row.height + 4))
                    ry += row.height + 14
                }
                cy += card.height
            }

        case .codeBlock(let lang, let attributed, let codeH, let boxH):
            let boxRect = CGRect(x: leftX, y: topY, width: contentWidth, height: boxH)
            PosterCardRenderer.drawRoundedRect(
                ctx: ctx,
                rect: boxRect,
                radius: 16,
                fill: PosterCardRenderer.uiColor(palette.noteFill),
                stroke: PosterCardRenderer.uiColor(palette.cardBorder),
                lineWidth: 1.5
            )
            var codeTop = boxRect.minY + 18
            if let lang, !lang.isEmpty {
                let langFont = PosterCardRenderer.posterFont(size: 19, weight: 700, language: language)
                PosterCardRenderer.drawSingleLineText(
                    lang,
                    at: CGPoint(x: boxRect.minX + 22, y: codeTop - 2),
                    maxWidth: contentWidth - 44,
                    font: langFont,
                    color: PosterCardRenderer.uiColor(palette.muted)
                )
                codeTop += 30
            }
            drawAttributed(attributed, in: CGRect(x: boxRect.minX + 22, y: codeTop, width: max(140, contentWidth - 44), height: codeH + 6))

        case .thematicBreak(let totalH):
            let lineY = topY + totalH / 2
            ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.rule))
            ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: leftX, y: lineY))
            ctx.addLine(to: CGPoint(x: leftX + contentWidth, y: lineY))
            ctx.strokePath()
        }
    }

    // MARK: - Optional Bottomless Video Keyframes Gallery Card

    private struct KeyframesGalleryLayout {
        let columns: Int
        let rows: Int
        let tileWidth: CGFloat
        let tileHeight: CGFloat
        let gapX: CGFloat
        let gapY: CGFloat
        let padX: CGFloat
        let topPad: CGFloat
        let bottomPad: CGFloat
        let headerHeight: CGFloat
        let headerSpacing: CGFloat
        let cardHeight: CGFloat
    }

    private static func measureKeyframesGalleryCard(
        frames: [AiReportPosterKeyframeImage],
        cardWidth: CGFloat
    ) -> KeyframesGalleryLayout? {
        guard !frames.isEmpty else { return nil }
        let count = min(4, frames.count)
        let padX: CGFloat = 32
        let topPad: CGFloat = 26
        let bottomPad: CGFloat = 28
        let headerHeight: CGFloat = 42
        let headerSpacing: CGFloat = 16
        let gapX: CGFloat = 18
        let gapY: CGFloat = 18
        let usableW = max(240, cardWidth - padX * 2)

        let columns: Int
        let rows: Int
        let tileWidth: CGFloat
        let tileHeight: CGFloat

        if count == 1 {
            columns = 1
            rows = 1
            tileWidth = usableW
            tileHeight = min(480, floor(tileWidth * 0.56))
        } else if count == 2 {
            columns = 2
            rows = 1
            tileWidth = floor((usableW - gapX) / 2.0)
            tileHeight = floor(tileWidth * 0.75)
        } else {
            columns = 2
            rows = 2
            tileWidth = floor((usableW - gapX) / 2.0)
            tileHeight = floor(tileWidth * 0.75)
        }

        let gridHeight = CGFloat(rows) * tileHeight + CGFloat(max(0, rows - 1)) * gapY
        let cardHeight = ceil(topPad + headerHeight + headerSpacing + gridHeight + bottomPad)
        return KeyframesGalleryLayout(
            columns: columns,
            rows: rows,
            tileWidth: tileWidth,
            tileHeight: tileHeight,
            gapX: gapX,
            gapY: gapY,
            padX: padX,
            topPad: topPad,
            bottomPad: bottomPad,
            headerHeight: headerHeight,
            headerSpacing: headerSpacing,
            cardHeight: cardHeight
        )
    }

    @MainActor
    private static func drawKeyframesGalleryCard(
        ctx: CGContext,
        rect: CGRect,
        frames: [AiReportPosterKeyframeImage],
        layout: KeyframesGalleryLayout,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        let visibleFrames = Array(frames.prefix(4))
        guard !visibleFrames.isEmpty else { return }

        PosterCardRenderer.drawSurfaceCard(ctx: ctx, rect: rect, radius: 26, palette: palette)

        let isZh = (language == .chinese)
        let leftX = rect.minX + layout.padX
        let usableW = rect.width - layout.padX * 2
        let headerY = rect.minY + layout.topPad

        let titleFont = PosterCardRenderer.posterFont(size: 25, weight: 700, language: language)
        let countFont = PosterCardRenderer.posterFont(size: 20, weight: 700, language: language, monospacedDigits: true)
        let countText = isZh
            ? "\(visibleFrames.count) 帧"
            : (visibleFrames.count == 1 ? "1 Frame" : "\(visibleFrames.count) Frames")
        let countPillW = min(180, PosterCardRenderer.textWidth(countText, font: countFont) + 32)
        let countPillRect = CGRect(
            x: rect.maxX - layout.padX - countPillW,
            y: headerY - 2,
            width: countPillW,
            height: 36
        )
        PosterCardRenderer.drawRoundedRect(
            ctx: ctx,
            rect: countPillRect,
            radius: 18,
            fill: PosterCardRenderer.uiColor(palette.noteFill),
            stroke: PosterCardRenderer.uiColor(palette.cardBorder),
            lineWidth: 1.5
        )
        PosterCardRenderer.drawCenteredText(
            countText,
            in: countPillRect,
            font: countFont,
            color: PosterCardRenderer.uiColor(palette.muted)
        )

        // Accent dot + section title
        ctx.setFillColor(PosterCardRenderer.cgColor(palette.coffeeFlow))
        ctx.fillEllipse(in: CGRect(x: leftX, y: headerY + 10, width: 12, height: 12))
        PosterCardRenderer.drawSingleLineText(
            isZh ? "无底萃取关键帧" : "Bottomless Keyframes",
            at: CGPoint(x: leftX + 22, y: headerY),
            maxWidth: max(180, usableW - 22 - countPillW - 16),
            font: titleFont,
            color: PosterCardRenderer.uiColor(palette.ink)
        )

        let gridTopY = headerY + layout.headerHeight + layout.headerSpacing
        let tileRadius: CGFloat = 18
        let badgeFont = PosterCardRenderer.posterFont(size: 21, weight: 700, language: language, monospacedDigits: true)
        let matteFill = palette.dark
            ? UIColor(red: 0.05, green: 0.07, blue: 0.09, alpha: 1.0)
            : UIColor(red: 0.09, green: 0.11, blue: 0.13, alpha: 1.0)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let scrimColors = [
            UIColor(white: 0.0, alpha: 0.0).cgColor,
            UIColor(white: 0.0, alpha: 0.56).cgColor,
        ] as CFArray
        let scrimGradient = CGGradient(colorsSpace: colorSpace, colors: scrimColors, locations: [0.0, 1.0])

        for (idx, frame) in visibleFrames.enumerated() {
            let col = idx % layout.columns
            let row = idx / layout.columns
            let tileX = leftX + CGFloat(col) * (layout.tileWidth + layout.gapX)
            let tileY = gridTopY + CGFloat(row) * (layout.tileHeight + layout.gapY)
            let tileRect = CGRect(x: tileX, y: tileY, width: layout.tileWidth, height: layout.tileHeight)
            let tilePath = UIBezierPath(roundedRect: tileRect, cornerRadius: tileRadius).cgPath

            ctx.saveGState()
            ctx.addPath(tilePath)
            ctx.clip()

            // Dark neutral backing
            ctx.setFillColor(matteFill.cgColor)
            ctx.fill(tileRect)

            // Aspect-fill cropped upright CGImage (flipped locally for UIKit top-left CGContext)
            let imgW = CGFloat(frame.cgImage.width)
            let imgH = CGFloat(frame.cgImage.height)
            if imgW > 0, imgH > 0 {
                let scale = max(tileRect.width / imgW, tileRect.height / imgH)
                let drawW = imgW * scale
                let drawH = imgH * scale
                let drawRect = CGRect(
                    x: tileRect.midX - drawW * 0.5,
                    y: tileRect.midY - drawH * 0.5,
                    width: drawW,
                    height: drawH
                )
                ctx.saveGState()
                ctx.interpolationQuality = .high
                ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(frame.cgImage, in: CGRect(origin: .zero, size: drawRect.size))
                ctx.restoreGState()
            }

            // Subtle bottom gradient scrim so pill caption stays crisp on bright crema or steel glare
            if let scrimGradient {
                let scrimH = min(92, tileRect.height * 0.34)
                ctx.drawLinearGradient(
                    scrimGradient,
                    start: CGPoint(x: tileRect.minX, y: tileRect.maxY - scrimH),
                    end: CGPoint(x: tileRect.minX, y: tileRect.maxY),
                    options: []
                )
            }

            // High-contrast bottom-left pill badge
            if let badge = PosterCardRenderer.nonBlank(frame.badgeText) {
                let insetX: CGFloat = 14
                let insetY: CGFloat = 14
                let pillH: CGFloat = 42
                let maxPillW = max(84, tileRect.width - insetX * 2)
                let leadingDotExtra: CGFloat = frame.isAnomaly ? 18 : 0
                let measuredTextW = PosterCardRenderer.textWidth(badge, font: badgeFont)
                let pillW = min(maxPillW, ceil(measuredTextW) + 32 + leadingDotExtra)
                let pillRect = CGRect(
                    x: tileRect.minX + insetX,
                    y: tileRect.maxY - insetY - pillH,
                    width: pillW,
                    height: pillH
                )

                let pillFill: UIColor = frame.isAnomaly
                    ? UIColor(red: 0.77, green: 0.18, blue: 0.13, alpha: 0.92)
                    : UIColor(red: 0.05, green: 0.07, blue: 0.09, alpha: 0.84)
                let pillStroke: UIColor = frame.isAnomaly
                    ? UIColor(red: 1.0, green: 0.82, blue: 0.48, alpha: 0.88)
                    : UIColor(white: 1.0, alpha: 0.24)

                PosterCardRenderer.drawRoundedRect(
                    ctx: ctx,
                    rect: pillRect,
                    radius: pillH * 0.5,
                    fill: pillFill,
                    stroke: pillStroke,
                    lineWidth: 1.5
                )

                var textLeft = pillRect.minX + 16
                if frame.isAnomaly {
                    ctx.setFillColor(UIColor(red: 1.0, green: 0.88, blue: 0.46, alpha: 1.0).cgColor)
                    ctx.fillEllipse(in: CGRect(x: textLeft, y: pillRect.midY - 4.5, width: 9, height: 9))
                    textLeft += 16
                }

                let maxTextW = max(32, pillRect.maxX - 14 - textLeft)
                let textY = pillRect.minY + floor((pillRect.height - badgeFont.lineHeight) * 0.5)
                PosterCardRenderer.drawSingleLineText(
                    badge,
                    at: CGPoint(x: textLeft, y: textY),
                    maxWidth: maxTextW,
                    font: badgeFont,
                    color: .white
                )
            }

            ctx.restoreGState()

            // Crisp outer tile border (subtle accent border for anomaly highlights)
            ctx.addPath(tilePath)
            if frame.isAnomaly {
                ctx.setStrokeColor(PosterCardRenderer.uiColor(palette.temperature, alpha: palette.dark ? 0.90 : 0.82).cgColor)
                ctx.setLineWidth(2.5)
            } else {
                ctx.setStrokeColor(PosterCardRenderer.cgColor(palette.cardBorder))
                ctx.setLineWidth(2.0)
            }
            ctx.strokePath()
        }
    }

    // MARK: - Optional Bean & Tasting Card

    private struct BeanCardLayout {
        let headline: String?
        let ratingText: String?
        let metaLine: String?
        let tastingNote: String?
        let tastingHeight: CGFloat
        let cardHeight: CGFloat
    }

    @MainActor
    private static func measureBeanAndTastingCard(
        shotInput: ShotShareRenderInput,
        language: AppLanguage
    ) -> BeanCardLayout? {
        let isZh = (language == .chinese)
        let bean = PosterCardRenderer.nonBlank(shotInput.beanName)
        let roaster = PosterCardRenderer.nonBlank(shotInput.roaster)
        let headlineParts = [bean, roaster].compactMap { $0 }
        let headline = headlineParts.isEmpty ? nil : headlineParts.joined(separator: " · ")

        let ratingText: String? = {
            guard let r = shotInput.rating, (1...5).contains(r) else { return nil }
            return String(repeating: "★", count: r) + String(repeating: "☆", count: 5 - r)
        }()

        var metaParts: [String] = []
        if let grind = PosterCardRenderer.nonBlank(shotInput.grindSetting) {
            metaParts.append(isZh ? "研磨 \(grind)" : "Grind \(grind)")
        }
        if let flavor = PosterCardRenderer.nonBlank(shotInput.flavorNotes) {
            metaParts.append(isZh ? "风味 · \(flavor)" : "Notes · \(flavor)")
        }
        let metaLine = metaParts.isEmpty ? nil : metaParts.joined(separator: "  ·  ")
        let tastingNote = PosterCardRenderer.nonBlank(shotInput.tastingNote)

        guard headline != nil || ratingText != nil || metaLine != nil || tastingNote != nil else {
            return nil
        }

        let tasteFont = PosterCardRenderer.posterFont(size: 25, weight: 400, language: language)
        let tasteHeight = tastingNote.map {
            PosterCardRenderer.measuredTextHeight($0, font: tasteFont, maxWidth: innerWidth - 68, lineSpacing: 8, maxLines: 5)
        } ?? 0

        var height: CGFloat = 28 + 30
        if headline != nil || ratingText != nil { height += 40 }
        if metaLine != nil { height += 38 }
        if tastingNote != nil { height += (headline != nil || metaLine != nil ? 12 : 0) + tasteHeight }

        return BeanCardLayout(
            headline: headline,
            ratingText: ratingText,
            metaLine: metaLine,
            tastingNote: tastingNote,
            tastingHeight: tasteHeight,
            cardHeight: ceil(height)
        )
    }

    @MainActor
    private static func drawBeanAndTastingCard(
        ctx: CGContext,
        rect: CGRect,
        layout: BeanCardLayout,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        PosterCardRenderer.drawRoundedRect(
            ctx: ctx,
            rect: rect,
            radius: 26,
            fill: PosterCardRenderer.uiColor(palette.noteFill),
            stroke: PosterCardRenderer.uiColor(palette.cardBorder),
            lineWidth: 2
        )

        let leftX = rect.minX + 34
        let usableW = rect.width - 68
        var y = rect.minY + 28

        if layout.headline != nil || layout.ratingText != nil {
            let headFont = PosterCardRenderer.posterFont(size: 27, weight: 700, language: language)
            let starFont = PosterCardRenderer.posterFont(size: 24, weight: 700, language: .english)
            var ratingW: CGFloat = 0
            if let ratingText = layout.ratingText {
                ratingW = PosterCardRenderer.textWidth(ratingText, font: starFont) + 8
                PosterCardRenderer.drawSingleLineText(
                    ratingText,
                    at: CGPoint(x: rect.maxX - 34 - ratingW, y: y + 2),
                    maxWidth: ratingW + 4,
                    font: starFont,
                    color: PosterCardRenderer.uiColor(palette.temperature)
                )
            }
            if let headline = layout.headline {
                PosterCardRenderer.drawSingleLineText(
                    headline,
                    at: CGPoint(x: leftX, y: y),
                    maxWidth: max(180, usableW - (ratingW > 0 ? ratingW + 16 : 0)),
                    font: headFont,
                    color: PosterCardRenderer.uiColor(palette.ink)
                )
            }
            y += 40
        }

        if let metaLine = layout.metaLine {
            let metaFont = PosterCardRenderer.posterFont(size: 23, weight: 400, language: language)
            PosterCardRenderer.drawSingleLineText(
                metaLine,
                at: CGPoint(x: leftX, y: y),
                maxWidth: usableW,
                font: metaFont,
                color: PosterCardRenderer.uiColor(palette.muted)
            )
            y += 38
        }

        if let tastingNote = layout.tastingNote {
            if layout.headline != nil || layout.metaLine != nil { y += 6 }
            let tasteFont = PosterCardRenderer.posterFont(size: 25, weight: 400, language: language)
            PosterCardRenderer.drawWrappedText(
                tastingNote,
                in: CGRect(x: leftX, y: y, width: usableW, height: layout.tastingHeight + 8),
                font: tasteFont,
                color: PosterCardRenderer.uiColor(palette.subInk),
                lineSpacing: 8,
                maxLines: 5
            )
        }
    }

    // MARK: - Optional Puck Physics Summary Card

    @MainActor
    private static func drawPhysicsSummaryCard(
        ctx: CGContext,
        rect: CGRect,
        digest: AiReportPhysicsDigest,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        PosterCardRenderer.drawSurfaceCard(ctx: ctx, rect: rect, radius: 26, palette: palette)

        let pad: CGFloat = 32
        let leftX = rect.minX + pad
        let usableW = rect.width - pad * 2
        var y = rect.minY + 26

        let titleFont = PosterCardRenderer.posterFont(size: 25, weight: 700, language: language)
        let statusFont = PosterCardRenderer.posterFont(size: 21, weight: 700, language: language)

        let statusW = min(usableW * 0.62, PosterCardRenderer.textWidth(digest.statusHeadline, font: statusFont) + 32)
        let statusRect = CGRect(x: rect.maxX - pad - statusW, y: y - 4, width: statusW, height: 38)
        let statusBg: UIColor = digest.statusIsWarning
            ? PosterCardRenderer.uiColor(palette.temperature, alpha: palette.dark ? 0.24 : 0.14)
            : (digest.statusIsPositive
                ? PosterCardRenderer.uiColor(palette.coffeeFlow, alpha: palette.dark ? 0.22 : 0.12)
                : PosterCardRenderer.uiColor(palette.noteFill))
        let statusInk: UIColor = digest.statusIsWarning
            ? PosterCardRenderer.uiColor(palette.temperature)
            : (digest.statusIsPositive
                ? PosterCardRenderer.uiColor(palette.coffeeFlow)
                : PosterCardRenderer.uiColor(palette.muted))

        PosterCardRenderer.drawRoundedRect(ctx: ctx, rect: statusRect, radius: 19, fill: statusBg)
        PosterCardRenderer.drawCenteredText(digest.statusHeadline, in: statusRect, font: statusFont, color: statusInk)

        PosterCardRenderer.drawSingleLineText(
            digest.sectionTitle,
            at: CGPoint(x: leftX, y: y),
            maxWidth: max(160, usableW - statusW - 16),
            font: titleFont,
            color: PosterCardRenderer.uiColor(palette.ink)
        )
        y += 50

        // 2x2 clean metrics grid
        let cols = 2
        let gapX: CGFloat = 16
        let gapY: CGFloat = 14
        let tileW = (usableW - gapX) / CGFloat(cols)
        let tileH: CGFloat = 94
        let lblFont = PosterCardRenderer.posterFont(size: 21, weight: 500, language: language)
        let valFont = PosterCardRenderer.posterFont(size: 28, weight: 700, language: language, monospacedDigits: true)
        let detailFont = PosterCardRenderer.posterFont(size: 19, weight: 400, language: language)

        for (idx, item) in digest.items.prefix(4).enumerated() {
            let col = idx % cols
            let row = idx / cols
            let tx = leftX + CGFloat(col) * (tileW + gapX)
            let ty = y + CGFloat(row) * (tileH + gapY)
            let tileRect = CGRect(x: tx, y: ty, width: tileW, height: tileH)
            PosterCardRenderer.drawRoundedRect(
                ctx: ctx,
                rect: tileRect,
                radius: 18,
                fill: PosterCardRenderer.uiColor(palette.noteFill),
                stroke: PosterCardRenderer.uiColor(palette.cardBorder),
                lineWidth: 1.5
            )
            PosterCardRenderer.drawSingleLineText(
                item.label,
                at: CGPoint(x: tx + 18, y: ty + 14),
                maxWidth: tileW - 36,
                font: lblFont,
                color: PosterCardRenderer.uiColor(palette.muted)
            )
            let valueColor = item.isWarning
                ? PosterCardRenderer.uiColor(palette.temperature)
                : PosterCardRenderer.uiColor(palette.ink)
            PosterCardRenderer.drawSingleLineText(
                item.value,
                at: CGPoint(x: tx + 18, y: ty + 44),
                maxWidth: tileW - 36,
                font: valFont,
                color: valueColor
            )
            if let detail = item.detail {
                let valueW = min(tileW * 0.48, PosterCardRenderer.textWidth(item.value, font: valFont))
                let detailLeft = tx + 18 + valueW + 12
                let detailW = max(40, tileRect.maxX - 16 - detailLeft)
                if detailW >= 72 {
                    PosterCardRenderer.drawSingleLineText(
                        detail,
                        at: CGPoint(x: detailLeft, y: ty + 52),
                        maxWidth: detailW,
                        font: detailFont,
                        color: PosterCardRenderer.uiColor(palette.muted)
                    )
                }
            }
        }

        let footFont = PosterCardRenderer.posterFont(size: 19, weight: 400, language: language)
        PosterCardRenderer.drawSingleLineText(
            digest.footnote,
            at: CGPoint(x: leftX, y: rect.maxY - 38),
            maxWidth: usableW,
            font: footFont,
            color: PosterCardRenderer.uiColor(palette.muted)
        )
    }

    // MARK: - NSAttributedString & CoreText Measurement Helpers

    @MainActor
    private static func buildAttributedString(
        spans: [AiReportInlineSpan],
        fontSize: CGFloat,
        baseWeight: Int,
        textColor: UIColor,
        lineSpacing: CGFloat,
        palette: ShareCardPalette,
        language: AppLanguage
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping

        let baseFont = PosterCardRenderer.posterFont(size: fontSize, weight: baseWeight, language: language)
        let boldFont = PosterCardRenderer.posterFont(size: fontSize, weight: 700, language: language)
        let italicFont: UIFont = {
            if let desc = baseFont.fontDescriptor.withSymbolicTraits(.traitItalic) {
                return UIFont(descriptor: desc, size: fontSize)
            }
            return baseFont
        }()
        let codeFont = UIFont.monospacedSystemFont(ofSize: max(18, fontSize - 2), weight: .regular)

        let result = NSMutableAttributedString()
        for span in spans {
            switch span {
            case .text(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: baseFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraph,
                ]))
            case .strong(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: boldFont,
                    .foregroundColor: PosterCardRenderer.uiColor(palette.ink),
                    .paragraphStyle: paragraph,
                ]))
            case .emphasis(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: italicFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraph,
                ]))
            case .code(let s):
                result.append(NSAttributedString(string: " \(s) ", attributes: [
                    .font: codeFont,
                    .foregroundColor: PosterCardRenderer.uiColor(palette.pillInk),
                    .backgroundColor: PosterCardRenderer.uiColor(palette.noteFill),
                    .paragraphStyle: paragraph,
                ]))
            case .strikethrough(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: baseFont,
                    .foregroundColor: PosterCardRenderer.uiColor(palette.muted),
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .paragraphStyle: paragraph,
                ]))
            case .link(let label, _):
                result.append(NSAttributedString(string: label, attributes: [
                    .font: baseFont,
                    .foregroundColor: PosterCardRenderer.uiColor(palette.pressure),
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .paragraphStyle: paragraph,
                ]))
            }
        }
        return result
    }

    private static func measureAttributedHeight(_ attributed: NSAttributedString, maxWidth: CGFloat) -> CGFloat {
        guard attributed.length > 0, maxWidth > 1 else { return 0 }
        let rect = attributed.boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(rect.height) + 4
    }

    private static func drawAttributed(_ attributed: NSAttributedString, in rect: CGRect) {
        guard attributed.length > 0, rect.width > 1, rect.height > 1 else { return }
        attributed.draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
    }

    /// Uses CoreText `CTFramesetter` to slice a single oversized paragraph/code block cleanly at a visible glyph boundary.
    private static func sliceOversizedFirstBlock(
        _ block: MeasuredBlock,
        contentWidth: CGFloat,
        maxHeight: CGFloat
    ) -> MeasuredBlock? {
        func sliceAttr(_ attr: NSAttributedString, width: CGFloat, limitH: CGFloat) -> (NSAttributedString, CGFloat) {
            let framesetter = CTFramesetterCreateWithAttributedString(attr)
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: max(1, width), height: max(40, limitH)), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0, visible.length < attr.length else {
                return (attr, min(limitH, measureAttributedHeight(attr, maxWidth: width)))
            }
            let sub = NSMutableAttributedString(attributedString: attr.attributedSubstring(from: NSRange(location: 0, length: visible.length)))
            sub.append(NSAttributedString(string: "…"))
            return (sub, min(limitH, measureAttributedHeight(sub, maxWidth: width)))
        }

        switch block {
        case .paragraph(let attr, _):
            let (sub, h) = sliceAttr(attr, width: contentWidth, limitH: maxHeight)
            return .paragraph(attributed: sub, height: h)
        case .codeBlock(let lang, let attr, _, _):
            let overhead: CGFloat = 36 + ((lang?.isEmpty == false) ? 30 : 0)
            let (sub, h) = sliceAttr(attr, width: max(140, contentWidth - 44), limitH: max(80, maxHeight - overhead))
            return .codeBlock(language: lang, attributed: sub, codeHeight: h, boxHeight: overhead + h)
        default:
            return nil
        }
    }
}
