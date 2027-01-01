import CoreGraphics
import CoreImage
import Foundation
import HoyiData
import HoyiPresentation
import UIKit

/// Single KPI tile rendered on extraction or recipe share posters.
public struct PosterKpiItem: Equatable, Sendable {
    public let label: String
    public let value: String
    public let unit: String

    public init(label: String, value: String, unit: String = "") {
        self.label = label
        self.value = value
        self.unit = unit
    }
}

/// Visual accent category for curve or sequence summary rows.
public enum PosterSeriesAccent: Equatable, Sendable {
    case pressure
    case waterFlow
    case coffeeFlow
    case yieldMetric
    case temperature
    case stage(Int)
}

/// Single summary row rendered inside the curve/sequence breakdown card.
public struct CurveSummaryLine: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let accent: PosterSeriesAccent

    public init(title: String, detail: String, accent: PosterSeriesAccent = .stage(0)) {
        self.title = title
        self.detail = detail
        self.accent = accent
    }
}

/// Single plotted stage/pour datum for recipe and sequence posters.
public struct CurvePlotPoint: Equatable, Sendable {
    public let label: String
    public let value: Double
    public let volumeRatio: Double
    public let valueText: String
    public let subLabel: String?
    public let accent: PosterSeriesAccent

    public init(
        label: String,
        value: Double,
        volumeRatio: Double = 1.0,
        valueText: String,
        subLabel: String? = nil,
        accent: PosterSeriesAccent = .pressure
    ) {
        self.label = label
        self.value = value
        self.volumeRatio = volumeRatio
        self.valueText = valueText
        self.subLabel = subLabel
        self.accent = accent
    }
}

/// Sendable input payload for full-color extraction share posters.
public struct ShotShareRenderInput: Equatable, Sendable {
    public static let maxShopSignatureLength = 32

    public let curveName: String
    public let dateText: String
    public let status: String?
    public let doseText: String?
    public let yieldText: String?
    public let ratioText: String?
    public let durationText: String?
    public let peakPressureText: String?
    public let waterText: String?
    public let temperatureText: String?
    public let samples: [ShotPoint]
    public let stageMarkers: [ShotStageMarker]
    public let beanName: String?
    public let roaster: String?
    public let flavorNotes: String?
    public let tastingNote: String?
    public let grindSetting: String?
    public let rating: Int?
    public let shopSignature: String?
    public let qrPayload: String?
    public let language: AppLanguage
    public let aiReportTitle: String?
    public let aiReportMarkdown: String?
    public let aiReportModelLabel: String?

    public init(
        curveName: String,
        dateText: String,
        status: String? = nil,
        doseText: String? = nil,
        yieldText: String? = nil,
        ratioText: String? = nil,
        durationText: String? = nil,
        peakPressureText: String? = nil,
        waterText: String? = nil,
        temperatureText: String? = nil,
        samples: [ShotPoint] = [],
        stageMarkers: [ShotStageMarker] = [],
        beanName: String? = nil,
        roaster: String? = nil,
        flavorNotes: String? = nil,
        tastingNote: String? = nil,
        grindSetting: String? = nil,
        rating: Int? = nil,
        shopSignature: String? = nil,
        qrPayload: String? = nil,
        language: AppLanguage = .chinese,
        aiReportTitle: String? = nil,
        aiReportMarkdown: String? = nil,
        aiReportModelLabel: String? = nil
    ) {
        self.curveName = curveName
        self.dateText = dateText
        self.status = status
        self.doseText = doseText
        self.yieldText = yieldText
        self.ratioText = ratioText
        self.durationText = durationText
        self.peakPressureText = peakPressureText
        self.waterText = waterText
        self.temperatureText = temperatureText
        self.samples = samples
        self.stageMarkers = stageMarkers
        self.beanName = beanName
        self.roaster = roaster
        self.flavorNotes = flavorNotes
        self.tastingNote = tastingNote
        self.grindSetting = grindSetting
        self.rating = rating
        self.shopSignature = shopSignature
        self.qrPayload = qrPayload
        self.language = language
        self.aiReportTitle = aiReportTitle
        self.aiReportMarkdown = aiReportMarkdown
        self.aiReportModelLabel = aiReportModelLabel
    }

    public func withStageMarkers(_ stageMarkers: [ShotStageMarker]) -> ShotShareRenderInput {
        ShotShareRenderInput(
            curveName: curveName,
            dateText: dateText,
            status: status,
            doseText: doseText,
            yieldText: yieldText,
            ratioText: ratioText,
            durationText: durationText,
            peakPressureText: peakPressureText,
            waterText: waterText,
            temperatureText: temperatureText,
            samples: samples,
            stageMarkers: stageMarkers,
            beanName: beanName,
            roaster: roaster,
            flavorNotes: flavorNotes,
            tastingNote: tastingNote,
            grindSetting: grindSetting,
            rating: rating,
            shopSignature: shopSignature,
            qrPayload: qrPayload,
            language: language,
            aiReportTitle: aiReportTitle,
            aiReportMarkdown: aiReportMarkdown,
            aiReportModelLabel: aiReportModelLabel
        )
    }
}

/// Sendable input payload for full-color single-curve or multi-stage sequence share posters.
public struct CurveShareRenderInput: Equatable, Sendable {
    public static let maxBrewNoteLength = 160

    public let title: String
    public let subtitle: String?
    public let kindLabel: String
    public let eyebrow: String
    public let kpis: [PosterKpiItem]
    public let summaryLines: [CurveSummaryLine]
    public let plottedPoints: [CurvePlotPoint]
    public let brewNote: String?
    public let qrPayload: String?
    public let shopSignature: String?
    public let language: AppLanguage

    public init(
        title: String,
        subtitle: String? = nil,
        kindLabel: String,
        eyebrow: String = "OpenHOYI Recipe",
        kpis: [PosterKpiItem] = [],
        summaryLines: [CurveSummaryLine] = [],
        plottedPoints: [CurvePlotPoint] = [],
        brewNote: String? = nil,
        qrPayload: String? = nil,
        shopSignature: String? = nil,
        language: AppLanguage = .chinese
    ) {
        self.title = title
        self.subtitle = subtitle
        self.kindLabel = kindLabel
        self.eyebrow = eyebrow
        self.kpis = kpis
        self.summaryLines = summaryLines
        self.plottedPoints = plottedPoints
        self.brewNote = brewNote
        self.qrPayload = qrPayload
        self.shopSignature = shopSignature
        self.language = language
    }
}

/// Off-screen 1080px CoreGraphics/UIKit renderer for Porcelain/Obsidian full-color share posters.
/// Completely decoupled from thermal receipt printing canvases and app brand palettes.
enum PosterCardRenderer {
    static let canvasWidth: CGFloat = 1080
    static let padX: CGFloat = 56
    static let topPad: CGFloat = 56
    static let cardGap: CGFloat = 28
    static let innerWidth: CGFloat = canvasWidth - padX * 2
    private static let maxSegmentGapMs: Int64 = 4_000
    private static let validTempRangeC: ClosedRange<Double> = 40.0...120.0
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let qrContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let qrFooterHeight: CGFloat = 256
    private static let qrBoxSide: CGFloat = 216
    private static let qrBoxPadding: CGFloat = 10
    private static let qrInnerSide: Int = Int(qrBoxSide - qrBoxPadding * 2) // 196px

    private struct PlotPoint {
        let sec: Double
        let value: Double
    }

    private struct ShotChartData {
        let pressureSegments: [[PlotPoint]]
        let waterFlowSegments: [[PlotPoint]]
        let scaleSegments: [[PlotPoint]]
        let scaleUsesFlowRate: Bool
        let tempSegments: [[PlotPoint]]
        let leverSegments: [[PlotPoint]]
        let maxTimeSec: Double
        let timeTickStepSec: Int
        let leftAxisMax: Double
        let tempLow: Double
        let tempHigh: Double
        let peakPressure: PlotPoint?

        var hasAnySamples: Bool {
            !pressureSegments.isEmpty || !waterFlowSegments.isEmpty
                || !scaleSegments.isEmpty || !tempSegments.isEmpty
                || !leverSegments.isEmpty
        }
    }

    // MARK: - Public Rendering API

    @MainActor
    static func renderShotShare(
        input: ShotShareRenderInput,
        options: ShotShareOptions = ShotShareOptions()
    ) -> UIImage {
        let palette = ShareCardPalette.of(options.theme)
        let isZh = input.language == .chinese
        let chartData = buildShotChartData(samples: input.samples)

        let qrPayload = options.includeRecipeQr ? nonBlank(input.qrPayload) : nil
        let qrImage = qrPayload.flatMap { generateQRCode(payload: $0, pixelSize: qrInnerSide) }

        let beanName = nonBlank(input.beanName)
        let primaryTitle = beanName ?? (nonBlank(input.curveName) ?? "OpenHOYI")

        var subtitleParts: [String] = []
        if beanName != nil, let curve = nonBlank(input.curveName) {
            subtitleParts.append(curve)
        }
        if let roaster = nonBlank(input.roaster) {
            subtitleParts.append(roaster)
        }
        if options.showSignature, let sig = trimmedSignature(input.shopSignature) {
            subtitleParts.append(sig)
        }
        if let status = nonBlank(input.status) {
            subtitleParts.append(status)
        }
        let subtitle = subtitleParts.joined(separator: " · ")

        let pillText = nonBlank(input.temperatureText)
        let pillFont = posterFont(size: 27, weight: 700, language: input.language, monospacedDigits: true)
        let pillWidth = pillText.map { textWidth($0, font: pillFont) + 44 } ?? 0
        let pillHeight: CGFloat = 52

        let titleFont = posterFont(size: 52, weight: 700, language: input.language)
        let titleMaxW = max(360, innerWidth - (pillWidth > 0 ? pillWidth + 24 : 0))
        let titleHeight = measuredTextHeight(
            primaryTitle,
            font: titleFont,
            maxWidth: titleMaxW,
            lineSpacing: 6,
            maxLines: 2
        )

        let flavorText = options.showBeanFlavor ? nonBlank(input.flavorNotes) : nil
        let flavorFont = posterFont(size: 27, weight: 400, language: input.language)
        let flavorDisplay = flavorText.map { isZh ? "风味 · \($0)" : "Notes · \($0)" }
        let flavorHeight = flavorDisplay.map {
            measuredTextHeight($0, font: flavorFont, maxWidth: innerWidth, lineSpacing: 6, maxLines: 2)
        } ?? 0

        var metaChips: [String] = []
        if let rating = input.rating, (1...5).contains(rating) {
            metaChips.append(String(repeating: "★", count: rating) + String(repeating: "☆", count: 5 - rating))
        }
        if let grind = nonBlank(input.grindSetting) {
            metaChips.append(isZh ? "研磨 \(grind)" : "Grind \(grind)")
        }
        if let water = nonBlank(input.waterText) {
            metaChips.append(isZh ? "注水 \(water)" : "Water \(water)")
        }
        if let peak = nonBlank(input.peakPressureText) {
            metaChips.append(isZh ? "峰值 \(peak)" : "Peak \(peak)")
        } else if let peakPoint = chartData.peakPressure, peakPoint.value > 0.1 {
            let formatted = String(format: "%.1f bar", locale: posix, peakPoint.value)
            metaChips.append(isZh ? "峰值 \(formatted)" : "Peak \(formatted)")
        }

        let tastingBody = options.showNotes ? nonBlank(input.tastingNote) : nil
        let showNoteCard = options.showNotes && (!metaChips.isEmpty || tastingBody != nil)
        let noteBodyFont = posterFont(size: 28, weight: 400, language: input.language)
        let noteBodyHeight = tastingBody.map {
            measuredTextHeight($0, font: noteBodyFont, maxWidth: innerWidth - 64, lineSpacing: 8, maxLines: 4)
        } ?? 0

        let eyebrowFont = posterFont(size: 23, weight: 700, language: input.language, monospacedDigits: true)
        let subFont = posterFont(size: 28, weight: 400, language: input.language)

        let headerHeight: CGFloat = 38 + titleHeight
            + (subtitle.isEmpty ? 12 : 44)
            + (flavorHeight > 0 ? flavorHeight + 14 : 0)
        let kpiHeight: CGFloat = 142
        let chartCardHeight: CGFloat = 472
        let noteCardHeight: CGFloat = showNoteCard
            ? 28 + (metaChips.isEmpty ? 0 : 38)
                + (tastingBody != nil ? (metaChips.isEmpty ? 0 : 14) + noteBodyHeight : 0) + 30
            : 0
        let footerHeight: CGFloat = qrImage != nil ? qrFooterHeight : 152

        var cursor = topPad + headerHeight + cardGap + kpiHeight + cardGap + chartCardHeight + cardGap
        if noteCardHeight > 0 { cursor += noteCardHeight + cardGap }

        let preparedAiSection: AiReportPosterRenderer.PreparedReportSection? = {
            guard options.includeAiReport, let rawAiMarkdown = nonBlank(input.aiReportMarkdown) else {
                return nil
            }
            let remainingForReport = CGFloat(AiReportPosterLayoutLimits.maxCanvasHeightPx) - cursor - 12 - footerHeight - cardGap
            guard remainingForReport >= 200 else { return nil }
            let sectionTitle = nonBlank(input.aiReportTitle) ?? (isZh ? "AI 分析报告" : "AI Analysis Report")
            return AiReportPosterRenderer.prepareReportSection(
                title: sectionTitle,
                modelLabel: nonBlank(input.aiReportModelLabel),
                markdownBody: rawAiMarkdown,
                cardWidth: innerWidth,
                maxCardHeight: remainingForReport,
                palette: palette,
                language: input.language
            )
        }()

        if let preparedAiSection {
            cursor += preparedAiSection.cardHeight + cardGap
        }

        let totalHeight = CGFloat(AiReportPosterLayoutLimits.clampCanvasHeight(Double(cursor + 12 + footerHeight)))

        let renderer = makeRenderer(width: canvasWidth, height: totalHeight)
        return renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            drawCardFrame(ctx: ctx, width: canvasWidth, height: totalHeight, palette: palette)

            var y = topPad
            let eyebrow = isZh ? "萃取记录 · \(input.dateText)" : "Extraction Log · \(input.dateText)"
            let maxEyebrowW = max(240, innerWidth - (pillWidth > 0 ? pillWidth + 24 : 0))
            drawSingleLineText(
                eyebrow,
                at: CGPoint(x: padX, y: y),
                maxWidth: maxEyebrowW,
                font: eyebrowFont,
                color: uiColor(palette.muted)
            )
            if let pillText {
                drawPill(
                    ctx: ctx,
                    text: pillText,
                    rightX: padX + innerWidth,
                    topY: y + 2,
                    height: pillHeight,
                    width: pillWidth,
                    font: pillFont,
                    palette: palette
                )
            }

            drawWrappedText(
                primaryTitle,
                in: CGRect(x: padX, y: y + 38, width: titleMaxW, height: titleHeight + 8),
                font: titleFont,
                color: uiColor(palette.ink),
                lineSpacing: 6,
                maxLines: 2
            )

            var headerCursor = y + 38 + titleHeight
            if !subtitle.isEmpty {
                drawSingleLineText(
                    subtitle,
                    at: CGPoint(x: padX, y: headerCursor + 8),
                    maxWidth: innerWidth,
                    font: subFont,
                    color: uiColor(palette.muted)
                )
                headerCursor += 44
            } else {
                headerCursor += 12
            }
            if let flavorDisplay {
                drawWrappedText(
                    flavorDisplay,
                    in: CGRect(x: padX, y: headerCursor + 8, width: innerWidth, height: flavorHeight + 6),
                    font: flavorFont,
                    color: uiColor(palette.subInk),
                    lineSpacing: 6,
                    maxLines: 2
                )
            }
            y += headerHeight + cardGap

            let kpis = buildShotKpiCells(input: input, peakPoint: chartData.peakPressure)
            drawKpiRow(
                ctx: ctx,
                left: padX,
                top: y,
                width: innerWidth,
                height: kpiHeight,
                items: kpis,
                palette: palette,
                language: input.language
            )
            y += kpiHeight + cardGap

            let chartRect = CGRect(x: padX, y: y, width: innerWidth, height: chartCardHeight)
            drawSurfaceCard(ctx: ctx, rect: chartRect, radius: 28, palette: palette)
            drawShotChart(
                ctx: ctx,
                card: chartRect,
                data: chartData,
                stageMarkers: input.stageMarkers,
                options: options,
                palette: palette,
                language: input.language
            )
            y += chartCardHeight + cardGap

            if showNoteCard {
                let noteRect = CGRect(x: padX, y: y, width: innerWidth, height: noteCardHeight)
                drawRoundedRect(
                    ctx: ctx,
                    rect: noteRect,
                    radius: 26,
                    fill: uiColor(palette.noteFill),
                    stroke: uiColor(palette.cardBorder),
                    lineWidth: 2
                )
                var ny = noteRect.minY + 28
                if !metaChips.isEmpty {
                    let metaFont = posterFont(size: 25, weight: 400, language: input.language, monospacedDigits: true)
                    drawSingleLineText(
                        metaChips.joined(separator: "  ·  "),
                        at: CGPoint(x: noteRect.minX + 32, y: ny),
                        maxWidth: innerWidth - 64,
                        font: metaFont,
                        color: uiColor(palette.muted)
                    )
                    ny += 38 + (tastingBody != nil ? 14 : 0)
                }
                if let tastingBody {
                    drawWrappedText(
                        tastingBody,
                        in: CGRect(x: noteRect.minX + 32, y: ny, width: innerWidth - 64, height: noteBodyHeight + 8),
                        font: noteBodyFont,
                        color: uiColor(palette.subInk),
                        lineSpacing: 8,
                        maxLines: 4
                    )
                }
                y += noteCardHeight + cardGap
            }

            if let preparedAiSection {
                AiReportPosterRenderer.drawReportSection(
                    ctx: ctx,
                    origin: CGPoint(x: padX, y: y),
                    section: preparedAiSection,
                    palette: palette,
                    language: input.language
                )
                y += preparedAiSection.cardHeight + cardGap
            }

            let footerRect = CGRect(x: 0, y: totalHeight - footerHeight, width: canvasWidth, height: footerHeight)
            let footerTitle = qrImage != nil
                ? (nonBlank(input.curveName) ?? "OpenHOYI")
                : "OpenHOYI"
            let footerLine1 = qrImage != nil
                ? (isZh ? "扫码导入同款配方曲线" : "Scan to import this recipe")
                : (isZh ? "OpenHOYI 萃取记录卡片" : "OpenHOYI extraction log")
            let footerLine2 = qrImage != nil
                ? (isZh ? "OpenHOYI 本地生成 · 离线可用" : "Generated locally by OpenHOYI")
                : nil
            drawBrandFooter(
                ctx: ctx,
                rect: footerRect,
                palette: palette,
                title: footerTitle,
                subtitleLine1: footerLine1,
                subtitleLine2: footerLine2,
                qrImage: qrImage,
                language: input.language
            )
        }
    }

    @MainActor
    static func renderCurveShare(
        input: CurveShareRenderInput,
        options: CurveShareOptions = CurveShareOptions()
    ) -> UIImage {
        let palette = ShareCardPalette.of(options.theme)
        let isZh = input.language == .chinese

        let qrPayload = options.includeQr ? nonBlank(input.qrPayload) : nil
        let qrImage = qrPayload.flatMap { generateQRCode(payload: $0, pixelSize: qrInnerSide) }

        let pillText = nonBlank(input.kindLabel) ?? (isZh ? "配方" : "Recipe")
        let pillFont = posterFont(size: 27, weight: 700, language: input.language)
        let pillWidth = textWidth(pillText, font: pillFont) + 46
        let pillHeight: CGFloat = 52

        let title = nonBlank(input.title) ?? "OpenHOYI"
        let titleFont = posterFont(size: 52, weight: 700, language: input.language)
        let titleMaxW = max(360, innerWidth - pillWidth - 24)
        let titleHeight = measuredTextHeight(title, font: titleFont, maxWidth: titleMaxW, lineSpacing: 6, maxLines: 2)

        var subParts: [String] = []
        if let sub = nonBlank(input.subtitle) { subParts.append(sub) }
        if let sig = trimmedSignature(input.shopSignature) { subParts.append(sig) }
        let subtitle = subParts.joined(separator: " · ")

        let rawNote = nonBlank(options.brewNote) ?? nonBlank(input.brewNote)
        let noteText = rawNote.map { String($0.prefix(CurveShareRenderInput.maxBrewNoteLength)) }
        let noteFont = posterFont(size: 28, weight: 400, language: input.language)
        let noteBodyHeight = noteText.map {
            measuredTextHeight($0, font: noteFont, maxWidth: innerWidth - 64, lineSpacing: 8, maxLines: 3)
        } ?? 0

        let eyebrowFont = posterFont(size: 23, weight: 700, language: input.language)
        let subFont = posterFont(size: 27, weight: 400, language: input.language)

        let headerHeight: CGFloat = 38 + titleHeight + (subtitle.isEmpty ? 16 : 44)
        let kpiHeight: CGFloat = input.kpis.isEmpty ? 0 : 140
        let chartCardHeight: CGFloat = input.plottedPoints.isEmpty ? 0 : 388
        let rowHeight: CGFloat = 74
        let listCardHeight: CGFloat = input.summaryLines.isEmpty
            ? 0
            : (44 + CGFloat(input.summaryLines.count) * rowHeight + 20)
        let noteCardHeight: CGFloat = noteText != nil ? (66 + noteBodyHeight + 34) : 0
        let footerHeight: CGFloat = qrImage != nil ? qrFooterHeight : 156

        var cursor = topPad + headerHeight + cardGap
        if kpiHeight > 0 { cursor += kpiHeight + cardGap }
        if chartCardHeight > 0 { cursor += chartCardHeight + cardGap }
        if listCardHeight > 0 { cursor += listCardHeight + cardGap }
        if noteCardHeight > 0 { cursor += noteCardHeight + cardGap }
        let totalHeight = max(960, ceil(cursor + 12 + footerHeight))

        let renderer = makeRenderer(width: canvasWidth, height: totalHeight)
        return renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            drawCardFrame(ctx: ctx, width: canvasWidth, height: totalHeight, palette: palette)

            var y = topPad
            let maxEyebrowW = max(240, innerWidth - pillWidth - 24)
            drawSingleLineText(
                input.eyebrow,
                at: CGPoint(x: padX, y: y),
                maxWidth: maxEyebrowW,
                font: eyebrowFont,
                color: uiColor(palette.muted)
            )
            drawPill(
                ctx: ctx,
                text: pillText,
                rightX: padX + innerWidth,
                topY: y + 2,
                height: pillHeight,
                width: pillWidth,
                font: pillFont,
                palette: palette
            )
            drawWrappedText(
                title,
                in: CGRect(x: padX, y: y + 38, width: titleMaxW, height: titleHeight + 8),
                font: titleFont,
                color: uiColor(palette.ink),
                lineSpacing: 6,
                maxLines: 2
            )
            if !subtitle.isEmpty {
                drawSingleLineText(
                    subtitle,
                    at: CGPoint(x: padX, y: y + 38 + titleHeight + 8),
                    maxWidth: innerWidth,
                    font: subFont,
                    color: uiColor(palette.muted)
                )
            }
            y += headerHeight + cardGap

            if !input.kpis.isEmpty {
                drawKpiRow(
                    ctx: ctx,
                    left: padX,
                    top: y,
                    width: innerWidth,
                    height: kpiHeight,
                    items: Array(input.kpis.prefix(4)),
                    palette: palette,
                    language: input.language
                )
                y += kpiHeight + cardGap
            }

            if !input.plottedPoints.isEmpty {
                let chartRect = CGRect(x: padX, y: y, width: innerWidth, height: chartCardHeight)
                drawSurfaceCard(ctx: ctx, rect: chartRect, radius: 28, palette: palette)
                drawCurveStagesChart(
                    ctx: ctx,
                    card: chartRect,
                    points: input.plottedPoints,
                    palette: palette,
                    language: input.language
                )
                y += chartCardHeight + cardGap
            }

            if !input.summaryLines.isEmpty {
                let listRect = CGRect(x: padX, y: y, width: innerWidth, height: listCardHeight)
                drawSurfaceCard(ctx: ctx, rect: listRect, radius: 28, palette: palette)
                drawSummaryRows(
                    ctx: ctx,
                    card: listRect,
                    rows: input.summaryLines,
                    rowHeight: rowHeight,
                    palette: palette,
                    language: input.language
                )
                y += listCardHeight + cardGap
            }

            if let noteText {
                let noteRect = CGRect(x: padX, y: y, width: innerWidth, height: noteCardHeight)
                drawRoundedRect(
                    ctx: ctx,
                    rect: noteRect,
                    radius: 26,
                    fill: uiColor(palette.noteFill),
                    stroke: uiColor(palette.cardBorder),
                    lineWidth: 2
                )
                let headingFont = posterFont(size: 23, weight: 700, language: input.language)
                drawSingleLineText(
                    isZh ? "冲煮备注" : "Brew Note",
                    at: CGPoint(x: noteRect.minX + 32, y: noteRect.minY + 26),
                    maxWidth: innerWidth - 64,
                    font: headingFont,
                    color: uiColor(palette.muted)
                )
                drawWrappedText(
                    noteText,
                    in: CGRect(x: noteRect.minX + 32, y: noteRect.minY + 66, width: innerWidth - 64, height: noteBodyHeight + 8),
                    font: noteFont,
                    color: uiColor(palette.subInk),
                    lineSpacing: 8,
                    maxLines: 3
                )
            }

            let footerRect = CGRect(x: 0, y: totalHeight - footerHeight, width: canvasWidth, height: footerHeight)
            let line1 = qrImage != nil
                ? (isZh ? "使用 OpenHOYI 扫码导入" : "Scan in OpenHOYI to import")
                : (isZh ? "未附带二维码 · 仅作参数展示" : "Preview only · QR disabled")
            let line2 = qrImage != nil
                ? (isZh ? "扫码即可导入配方或序列" : "Scan to import curves & sequences")
                : nil
            drawBrandFooter(
                ctx: ctx,
                rect: footerRect,
                palette: palette,
                title: "OpenHOYI",
                subtitleLine1: line1,
                subtitleLine2: line2,
                qrImage: qrImage,
                language: input.language
            )
        }
    }

    nonisolated static func pngData(for image: UIImage) -> Data? {
        image.pngData()
    }

    /// Generates a razor-sharp QR code with ECC=L on an integer module grid and no interpolation.
    nonisolated static func generateQRCode(payload: String, pixelSize: Int) -> CGImage? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, pixelSize > 0 else { return nil }
        guard let payloadData = trimmed.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(payloadData, forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }

        let extent = outputImage.extent.integral
        let moduleCount = Int(extent.width)
        guard moduleCount > 0, moduleCount == Int(extent.height) else { return nil }

        var modules = [UInt8](repeating: 255, count: moduleCount * moduleCount)
        let graySpace = CGColorSpaceCreateDeviceGray()
        qrContext.render(
            outputImage,
            toBitmap: &modules,
            rowBytes: moduleCount,
            bounds: extent,
            format: .L8,
            colorSpace: graySpace
        )

        // Ensure every module occupies an identical integer pixel square with a 4-module quiet zone
        // inside a canvas <= pixelSize so callers can draw it 1:1 with zero fractional scaling.
        let minQuietModules = 4
        let idealTotalModules = moduleCount + minQuietModules * 2
        let modulePx: Int
        let canvasSide: Int
        if pixelSize >= idealTotalModules {
            modulePx = pixelSize / idealTotalModules
            canvasSide = idealTotalModules * modulePx
        } else if pixelSize >= moduleCount {
            modulePx = 1
            canvasSide = moduleCount
        } else {
            modulePx = 1
            canvasSide = moduleCount
        }

        let drawnSide = moduleCount * modulePx
        let offset = (canvasSide - drawnSide) / 2

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: canvasSide,
            height: canvasSide,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .none
        ctx.setShouldAntialias(false)
        ctx.setAllowsAntialiasing(false)

        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasSide, height: canvasSide))

        ctx.setFillColor(red: 14.0 / 255.0, green: 17.0 / 255.0, blue: 21.0 / 255.0, alpha: 1)
        for row in 0..<moduleCount {
            for col in 0..<moduleCount where modules[row * moduleCount + col] < 128 {
                let x = offset + col * modulePx
                // Flip vertically because CoreGraphics origin is bottom-left.
                let y = offset + (moduleCount - 1 - row) * modulePx
                ctx.fill(CGRect(x: x, y: y, width: modulePx, height: modulePx))
            }
        }
        return ctx.makeImage()
    }

    // MARK: - Chart Data & Drawing

    /// Shared helper allowing `AiReportPosterRenderer` to embed the exact same Porcelain/Obsidian
    /// multi-channel extraction curve card (including optional left-lever opening) without code duplication.
    @MainActor
    static func drawEmbeddedShotChartCard(
        ctx: CGContext,
        card: CGRect,
        samples: [ShotPoint],
        stageMarkers: [ShotStageMarker] = [],
        options: ShotShareOptions = ShotShareOptions(),
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        let data = buildShotChartData(samples: samples)
        drawSurfaceCard(ctx: ctx, rect: card, radius: 28, palette: palette)
        drawShotChart(
            ctx: ctx,
            card: card,
            data: data,
            stageMarkers: stageMarkers,
            options: options,
            palette: palette,
            language: language
        )
    }

    static func buildShotKpiItems(input: ShotShareRenderInput) -> [PosterKpiItem] {
        let chartData = buildShotChartData(samples: input.samples)
        return buildShotKpiCells(input: input, peakPoint: chartData.peakPressure)
    }

    private static func buildShotChartData(samples: [ShotPoint]) -> ShotChartData {
        let valid = samples.filter { $0.elapsedMs >= 0 }.sorted { $0.elapsedMs < $1.elapsedMs }
        let hasScaleFlow = valid.contains { $0.scaleFlowHundredths != nil }

        var pressureSegs: [[PlotPoint]] = []
        var waterSegs: [[PlotPoint]] = []
        var scaleSegs: [[PlotPoint]] = []
        var tempSegs: [[PlotPoint]] = []
        var leverSegs: [[PlotPoint]] = []

        func append(_ value: Double?, atMs ms: Int64, lastMs: inout Int64?, into segments: inout [[PlotPoint]]) {
            guard let value, value.isFinite else {
                lastMs = nil
                return
            }
            let pt = PlotPoint(sec: Double(ms) / 1000.0, value: value)
            if let prev = lastMs, ms - prev <= maxSegmentGapMs, !segments.isEmpty {
                segments[segments.count - 1].append(pt)
            } else {
                segments.append([pt])
            }
            lastMs = ms
        }

        var lastP: Int64?
        var lastW: Int64?
        var lastS: Int64?
        var lastT: Int64?
        var lastL: Int64?
        var peakP: PlotPoint?
        var maxSec: Double = 0
        var maxLeftVal: Double = 4
        var minTemp = Double.greatestFiniteMagnitude
        var maxTemp = -Double.greatestFiniteMagnitude

        for sample in valid {
            let sec = Double(sample.elapsedMs) / 1000.0
            maxSec = max(maxSec, sec)

            let pressure = sample.chartPressureBar.flatMap { $0 >= 0 ? $0 : nil }
            append(pressure, atMs: sample.elapsedMs, lastMs: &lastP, into: &pressureSegs)
            if let pressure {
                maxLeftVal = max(maxLeftVal, pressure)
                if peakP == nil || pressure > peakP!.value {
                    peakP = PlotPoint(sec: sec, value: pressure)
                }
            }

            let water: Double? = sample.brewing == false
                ? nil
                : Double(sample.machineFlowTenthsMlPerSecond) / 10.0
            append(water, atMs: sample.elapsedMs, lastMs: &lastW, into: &waterSegs)
            if let water { maxLeftVal = max(maxLeftVal, water) }

            let scaleVal: Double? = hasScaleFlow
                ? sample.scaleFlowHundredths.map { Double($0) / 100.0 }
                : sample.weightHundredthsGram.map { Double($0) / 100.0 }
            append(scaleVal, atMs: sample.elapsedMs, lastMs: &lastS, into: &scaleSegs)
            if let scaleVal { maxLeftVal = max(maxLeftVal, scaleVal) }

            let tempC = sample.displayTemperatureC
            let temp: Double? = validTempRangeC.contains(tempC) ? tempC : nil
            append(temp, atMs: sample.elapsedMs, lastMs: &lastT, into: &tempSegs)
            if let temp {
                minTemp = min(minTemp, temp)
                maxTemp = max(maxTemp, temp)
            }

            let leverVal: Double? = {
                guard sample.brewing != false, let pct = sample.leverOpeningPercent, (0...100).contains(pct) else {
                    return nil
                }
                return Double(pct)
            }()
            append(leverVal, atMs: sample.elapsedMs, lastMs: &lastL, into: &leverSegs)
        }

        let timeAxisMax = max(10.0, ceil(maxSec / 5.0) * 5.0)
        let tickStep: Int
        if timeAxisMax <= 30 {
            tickStep = 5
        } else if timeAxisMax <= 60 {
            tickStep = 10
        } else if timeAxisMax <= 120 {
            tickStep = 20
        } else {
            tickStep = 30
        }

        let roundedLeftMax = max(4.0, ceil(maxLeftVal / 2.0) * 2.0)
        let tempLow = minTemp.isFinite && maxTemp.isFinite ? floor((minTemp - 2.0) / 2.0) * 2.0 : 88.0
        let tempHigh = minTemp.isFinite && maxTemp.isFinite ? max(tempLow + 10.0, ceil((maxTemp + 2.0) / 2.0) * 2.0) : 98.0

        return ShotChartData(
            pressureSegments: pressureSegs,
            waterFlowSegments: waterSegs,
            scaleSegments: scaleSegs,
            scaleUsesFlowRate: hasScaleFlow,
            tempSegments: tempSegs,
            leverSegments: leverSegs,
            maxTimeSec: timeAxisMax,
            timeTickStepSec: tickStep,
            leftAxisMax: roundedLeftMax,
            tempLow: tempLow,
            tempHigh: tempHigh,
            peakPressure: peakP
        )
    }

    @MainActor
    private static func drawShotChart(
        ctx: CGContext,
        card: CGRect,
        data: ShotChartData,
        stageMarkers: [ShotStageMarker] = [],
        options: ShotShareOptions,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        let pad: CGFloat = 32
        let isZh = language == .chinese
        let legendTop = card.minY + pad

        var legendItems: [(String, HoyiColorHex)] = []
        if options.showPressure && !data.pressureSegments.isEmpty {
            legendItems.append((isZh ? "压力 bar" : "Pressure bar", palette.pressure))
        }
        if options.showWaterFlow && !data.waterFlowSegments.isEmpty {
            legendItems.append((isZh ? "泵流 ml/s" : "Water ml/s", palette.waterFlow))
        }
        if options.showScaleFlow && !data.scaleSegments.isEmpty {
            let unit = data.scaleUsesFlowRate ? "g/s" : "g"
            legendItems.append((isZh ? "萃取 \(unit)" : "Flow \(unit)", palette.coffeeFlow))
        }
        if options.showTemperature && !data.tempSegments.isEmpty {
            legendItems.append((isZh ? "温度 °C" : "Temp °C", palette.temperature))
        }
        if !data.leverSegments.isEmpty {
            legendItems.append((isZh ? "拉杆 %" : "Lever %", palette.ink))
        }

        let legendFont = posterFont(size: 23, weight: 400, language: language)
        var lx = card.minX + pad
        for (label, hex) in legendItems {
            ctx.setFillColor(cgColor(hex))
            let chip = CGRect(x: lx, y: legendTop + 8, width: 22, height: 8)
            ctx.addPath(UIBezierPath(roundedRect: chip, cornerRadius: 4).cgPath)
            ctx.fillPath()
            lx += 30
            drawSingleLineText(label, at: CGPoint(x: lx, y: legendTop), maxWidth: 260, font: legendFont, color: uiColor(palette.muted))
            lx += textWidth(label, font: legendFont) + 28
        }

        let hasTempRight = options.showTemperature && !data.tempSegments.isEmpty
        let plotLeft = card.minX + pad + 44
        let plotRight = card.maxX - pad - (hasTempRight ? 54 : 8)
        let plotTop = legendTop + 62
        let plotBottom = card.maxY - 52
        let plotW = max(1, plotRight - plotLeft)
        let plotH = max(1, plotBottom - plotTop)

        guard data.hasAnySamples else {
            let emptyFont = posterFont(size: 28, weight: 400, language: language)
            let emptyText = isZh ? "无实时曲线采样" : "No telemetry samples"
            let w = textWidth(emptyText, font: emptyFont)
            drawSingleLineText(
                emptyText,
                at: CGPoint(x: card.midX - w / 2, y: (plotTop + plotBottom) / 2 - 14),
                maxWidth: card.width - 80,
                font: emptyFont,
                color: uiColor(palette.muted)
            )
            return
        }

        func xFor(_ sec: Double) -> CGFloat {
            plotLeft + CGFloat(min(1, max(0, sec / data.maxTimeSec))) * plotW
        }
        func yLeft(_ val: Double) -> CGFloat {
            plotBottom - CGFloat(min(1, max(0, val / data.leftAxisMax))) * plotH
        }
        func yTemp(_ val: Double) -> CGFloat {
            let span = max(10.0, data.tempHigh - data.tempLow)
            return plotBottom - CGFloat(min(1, max(0, (val - data.tempLow) / span))) * plotH
        }
        func yLever(_ val: Double) -> CGFloat {
            plotBottom - CGFloat(min(1, max(0, val / 100.0))) * plotH
        }

        let axisFont = posterFont(size: 21, weight: 400, language: .english, monospacedDigits: true)
        let leftMaxInt = max(4, Int(data.leftAxisMax.rounded()))
        let tickStep: Int
        if leftMaxInt % 5 == 0 {
            tickStep = leftMaxInt / 5
        } else if leftMaxInt % 4 == 0 {
            tickStep = leftMaxInt / 4
        } else if leftMaxInt % 3 == 0 {
            tickStep = leftMaxInt / 3
        } else {
            tickStep = max(2, leftMaxInt / 4)
        }

        var tick = 0
        while tick <= leftMaxInt {
            let gy = yLeft(Double(tick))
            ctx.saveGState()
            ctx.setStrokeColor(cgColor(palette.gridLine))
            ctx.setLineWidth(2)
            if tick > 0 { ctx.setLineDash(phase: 0, lengths: [8, 8]) }
            ctx.move(to: CGPoint(x: plotLeft, y: gy))
            ctx.addLine(to: CGPoint(x: plotRight, y: gy))
            ctx.strokePath()
            ctx.restoreGState()

            let label = "\(tick)"
            let w = textWidth(label, font: axisFont)
            drawSingleLineText(
                label,
                at: CGPoint(x: plotLeft - 12 - w, y: gy - 12),
                maxWidth: 44,
                font: axisFont,
                color: uiColor(palette.axisInk)
            )
            tick += tickStep
        }

        let maxTimeInt = Int(data.maxTimeSec.rounded())
        var secTick = 0
        while secTick <= maxTimeInt {
            let tx = xFor(Double(secTick))
            let label = "\(secTick)s"
            let w = textWidth(label, font: axisFont)
            let drawX: CGFloat
            if secTick == 0 {
                drawX = tx
            } else if secTick >= maxTimeInt {
                drawX = tx - w
            } else {
                drawX = tx - w / 2
            }
            drawSingleLineText(label, at: CGPoint(x: drawX, y: plotBottom + 10), maxWidth: 80, font: axisFont, color: uiColor(palette.axisInk))
            secTick += max(5, data.timeTickStepSec)
        }

        // Cross-stage hot-switch vertical cut lines & non-overlapping `#1` / `#2` pills
        if !stageMarkers.isEmpty {
            let timeEndMs = Int64((data.maxTimeSec * 1_000.0).rounded())
            for marker in stageMarkers where marker.elapsedMs > 0 && marker.elapsedMs <= timeEndMs {
                let mx = xFor(Double(marker.elapsedMs) / 1_000.0)
                ctx.saveGState()
                ctx.setStrokeColor(uiColor(palette.muted, alpha: 0.38).cgColor)
                ctx.setLineWidth(2.0)
                ctx.setLineDash(phase: 0, lengths: [6, 6])
                ctx.move(to: CGPoint(x: mx, y: plotTop))
                ctx.addLine(to: CGPoint(x: mx, y: plotBottom))
                ctx.strokePath()
                ctx.restoreGState()
            }
            let placements = ShotStagePillLayout.place(
                markers: stageMarkers,
                plotLeft: Double(plotLeft),
                plotRight: Double(plotRight),
                timeStartMs: 0,
                timeEndMs: timeEndMs,
                pillWidthPt: 52,
                minGapPt: 10
            )
            let pillFont = posterFont(size: 19, weight: 700, language: .english, monospacedDigits: true)
            for pill in placements {
                let rect = CGRect(
                    x: CGFloat(pill.pillLeft),
                    y: plotTop + 4,
                    width: CGFloat(pill.pillRight - pill.pillLeft),
                    height: 30
                )
                drawRoundedRect(
                    ctx: ctx,
                    rect: rect,
                    radius: 15,
                    fill: uiColor(palette.pillFill),
                    stroke: uiColor(palette.pillBorder),
                    lineWidth: 1.5
                )
                drawCenteredText(pill.label, in: rect, font: pillFont, color: uiColor(palette.pillInk))
            }
        }

        // Soft pressure area fill (hugs smooth Fritsch–Carlson monotone cubic curve)
        if options.showPressure && !data.pressureSegments.isEmpty {
            let topAlpha: CGFloat = palette.dark ? 78.0 / 255.0 : 48.0 / 255.0
            let startColor = uiColor(palette.pressure, alpha: topAlpha).cgColor
            let endColor = uiColor(palette.pressure, alpha: 0).cgColor
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(colorsSpace: space, colors: [startColor, endColor] as CFArray, locations: [0, 1]) {
                for seg in data.pressureSegments where seg.count >= 2 {
                    let cubics = MonotoneCubicSpline.cubics(
                        points: seg.map { MonotoneCubicPoint(x: Double(xFor($0.sec)), y: Double(yLeft($0.value))) }
                    )
                    guard let first = cubics.first, let last = cubics.last else { continue }
                    ctx.saveGState()
                    let path = CGMutablePath()
                    path.move(to: CGPoint(x: first.start.x, y: Double(plotBottom)))
                    path.addLine(to: CGPoint(x: first.start.x, y: first.start.y))
                    for cubic in cubics {
                        path.addCurve(
                            to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                            control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                            control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                        )
                    }
                    path.addLine(to: CGPoint(x: last.end.x, y: Double(plotBottom)))
                    path.closeSubpath()
                    ctx.addPath(path)
                    ctx.clip()
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 0, y: plotTop),
                        end: CGPoint(x: 0, y: plotBottom),
                        options: []
                    )
                    ctx.restoreGState()
                }
            }
        }

        if !data.leverSegments.isEmpty {
            drawSeriesSegments(ctx: ctx, segments: data.leverSegments, color: palette.ink, lineWidth: 3.4, dashed: false, xFor: xFor, yFor: yLever)
        }
        if options.showTemperature && !data.tempSegments.isEmpty {
            drawSeriesSegments(ctx: ctx, segments: data.tempSegments, color: palette.temperature, lineWidth: 4.2, dashed: true, xFor: xFor, yFor: yTemp)
            if let lastTemp = data.tempSegments.last?.last {
                let tempFont = posterFont(size: 21, weight: 700, language: .english, monospacedDigits: true)
                let label = "\(Int(lastTemp.value.rounded()))°"
                drawSingleLineText(
                    label,
                    at: CGPoint(x: plotRight + 8, y: yTemp(lastTemp.value) - 12),
                    maxWidth: 50,
                    font: tempFont,
                    color: uiColor(palette.temperature)
                )
            }
        }
        if options.showWaterFlow && !data.waterFlowSegments.isEmpty {
            drawSeriesSegments(ctx: ctx, segments: data.waterFlowSegments, color: palette.waterFlow, lineWidth: 4.5, dashed: false, xFor: xFor, yFor: yLeft)
        }
        if options.showScaleFlow && !data.scaleSegments.isEmpty {
            drawSeriesSegments(ctx: ctx, segments: data.scaleSegments, color: palette.coffeeFlow, lineWidth: 5.0, dashed: false, xFor: xFor, yFor: yLeft)
        }
        if options.showPressure && !data.pressureSegments.isEmpty {
            drawSeriesSegments(ctx: ctx, segments: data.pressureSegments, color: palette.pressure, lineWidth: 6.2, dashed: false, xFor: xFor, yFor: yLeft)
            if let peak = data.peakPressure, peak.value >= 0.5 {
                let px = xFor(peak.sec)
                let py = yLeft(peak.value)
                ctx.setFillColor(cgColor(palette.cardFill))
                ctx.fillEllipse(in: CGRect(x: px - 12, y: py - 12, width: 24, height: 24))
                ctx.setFillColor(cgColor(palette.pressure))
                ctx.fillEllipse(in: CGRect(x: px - 8, y: py - 8, width: 16, height: 16))

                let badgeFont = posterFont(size: 22, weight: 700, language: .english, monospacedDigits: true)
                let badgeText = String(format: "%.1f bar", locale: posix, peak.value)
                let bw = textWidth(badgeText, font: badgeFont) + 28
                let bh: CGFloat = 38
                let bx = min(max(px - bw / 2, plotLeft), plotRight - bw)
                let by = max(py - bh - 16, legendTop + 26)
                let badgeRect = CGRect(x: bx, y: by, width: bw, height: bh)
                ctx.setFillColor(cgColor(palette.pressure))
                ctx.addPath(UIBezierPath(roundedRect: badgeRect, cornerRadius: bh / 2).cgPath)
                ctx.fillPath()
                drawCenteredText(badgeText, in: badgeRect, font: badgeFont, color: .white)
            }
        }
    }

    private static func drawSeriesSegments(
        ctx: CGContext,
        segments: [[PlotPoint]],
        color: HoyiColorHex,
        lineWidth: CGFloat,
        dashed: Bool,
        xFor: (Double) -> CGFloat,
        yFor: (Double) -> CGFloat
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(cgColor(color))
        ctx.setFillColor(cgColor(color))
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if dashed { ctx.setLineDash(phase: 0, lengths: [12, 9]) }

        for seg in segments {
            if seg.count == 1 {
                let cx = xFor(seg[0].sec)
                let cy = yFor(seg[0].value)
                ctx.fillEllipse(in: CGRect(x: cx - lineWidth, y: cy - lineWidth, width: lineWidth * 2, height: lineWidth * 2))
            } else if seg.count >= 2 {
                let cubics = MonotoneCubicSpline.cubics(
                    points: seg.map { MonotoneCubicPoint(x: Double(xFor($0.sec)), y: Double(yFor($0.value))) }
                )
                guard let first = cubics.first else { continue }
                ctx.beginPath()
                ctx.move(to: CGPoint(x: first.start.x, y: first.start.y))
                for cubic in cubics {
                    ctx.addCurve(
                        to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                        control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                        control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                    )
                }
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    @MainActor
    private static func drawCurveStagesChart(
        ctx: CGContext,
        card: CGRect,
        points: [CurvePlotPoint],
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        let pad: CGFloat = 32
        let isZh = language == .chinese
        let headTop = card.minY + pad
        let titleFont = posterFont(size: 24, weight: 700, language: language)
        drawSingleLineText(
            isZh ? "阶段参数分布" : "Stage Profile",
            at: CGPoint(x: card.minX + pad, y: headTop),
            maxWidth: 400,
            font: titleFont,
            color: uiColor(palette.muted)
        )

        let plotLeft = card.minX + pad + 44
        let plotRight = card.maxX - pad
        let plotTop = headTop + 66
        let plotBottom = card.maxY - 56
        let plotW = max(1, plotRight - plotLeft)
        let plotH = max(1, plotBottom - plotTop)

        let finitePoints = points.filter { $0.value.isFinite && $0.volumeRatio.isFinite }
        guard !finitePoints.isEmpty else { return }

        let peak = finitePoints.map { max(0, $0.value) }.max() ?? 0
        let maxVal = max(6.0, ceil(peak / 3.0) * 3.0)
        guard maxVal.isFinite, maxVal > 0 else { return }

        let axisFont = posterFont(size: 21, weight: 400, language: .english, monospacedDigits: true)
        for i in 0...3 {
            let frac = CGFloat(i) / 3.0
            let gy = plotBottom - frac * plotH
            ctx.saveGState()
            ctx.setStrokeColor(cgColor(palette.gridLine))
            ctx.setLineWidth(2)
            if i > 0 { ctx.setLineDash(phase: 0, lengths: [8, 8]) }
            ctx.move(to: CGPoint(x: plotLeft, y: gy))
            ctx.addLine(to: CGPoint(x: plotRight, y: gy))
            ctx.strokePath()
            ctx.restoreGState()

            let label = "\(Int((maxVal * Double(frac)).rounded()))"
            let w = textWidth(label, font: axisFont)
            drawSingleLineText(label, at: CGPoint(x: plotLeft - 12 - w, y: gy - 12), maxWidth: 44, font: axisFont, color: uiColor(palette.axisInk))
        }

        let weights = finitePoints.map { max(0.15, $0.volumeRatio) }
        let totalWeight = max(0.01, weights.reduce(0, +))
        let bandGap: CGFloat = 10
        let usableW = max(1, plotW - bandGap * CGFloat(max(0, finitePoints.count - 1)))

        let valFont = posterFont(size: 22, weight: 700, language: language, monospacedDigits: true)
        let labelFont = posterFont(size: 20, weight: 400, language: language)
        var bx = plotLeft

        for (idx, pt) in finitePoints.enumerated() {
            let bw = usableW * CGFloat(weights[idx] / totalWeight)
            let clamped = min(maxVal, max(0, pt.value))
            let bh = CGFloat(clamped / maxVal) * plotH
            let by = plotBottom - bh
            let accent = colorHex(for: pt.accent, palette: palette)
            let fillAlpha: CGFloat = palette.dark ? 54.0 / 255.0 : 34.0 / 255.0

            ctx.setFillColor(uiColor(accent, alpha: fillAlpha).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: bx, y: by, width: bw, height: bh), cornerRadius: 8).cgPath)
            ctx.fillPath()

            ctx.saveGState()
            ctx.setStrokeColor(cgColor(accent))
            ctx.setLineWidth(6)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: bx + 3, y: by))
            ctx.addLine(to: CGPoint(x: bx + bw - 3, y: by))
            ctx.strokePath()
            ctx.restoreGState()

            let vw = textWidth(pt.valueText, font: valFont)
            drawSingleLineText(
                pt.valueText,
                at: CGPoint(x: bx + (bw - vw) / 2, y: max(plotTop - 30, by - 32)),
                maxWidth: bw + 20,
                font: valFont,
                color: uiColor(accent)
            )

            let caption = pt.subLabel.map { "\(pt.label) · \($0)" } ?? pt.label
            let cw = min(bw + 16, textWidth(caption, font: labelFont))
            drawSingleLineText(
                caption,
                at: CGPoint(x: bx + (bw - cw) / 2, y: plotBottom + 10),
                maxWidth: bw + 16,
                font: labelFont,
                color: uiColor(palette.axisInk)
            )
            bx += bw + bandGap
        }
    }

    // MARK: - Shared Poster Primitives

    static func makeRenderer(width: CGFloat, height: CGFloat) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    }

    static func drawCardFrame(ctx: CGContext, width: CGFloat, height: CGFloat, palette: ShareCardPalette) {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let colors = [cgColor(palette.bgTop), cgColor(palette.bgBottom)] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        } else {
            ctx.setFillColor(cgColor(palette.bgTop))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    static func drawTopAccentStrip(ctx: CGContext, width: CGFloat, palette: ShareCardPalette) {
        let colors = [palette.pressure, palette.coffeeFlow, palette.temperature, palette.waterFlow]
        let segmentW = width / CGFloat(colors.count)
        for (idx, hex) in colors.enumerated() {
            ctx.setFillColor(cgColor(hex))
            ctx.fill(CGRect(x: CGFloat(idx) * segmentW, y: 0, width: ceil(segmentW), height: 6))
        }
    }

    static func drawSurfaceCard(ctx: CGContext, rect: CGRect, radius: CGFloat, palette: ShareCardPalette) {
        drawRoundedRect(
            ctx: ctx,
            rect: rect,
            radius: radius,
            fill: uiColor(palette.cardFill),
            stroke: uiColor(palette.cardBorder),
            lineWidth: 2
        )
    }

    static func drawRoundedRect(
        ctx: CGContext,
        rect: CGRect,
        radius: CGFloat,
        fill: UIColor,
        stroke: UIColor? = nil,
        lineWidth: CGFloat = 0
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
        ctx.addPath(path)
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        if let stroke, lineWidth > 0 {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
        }
    }

    @MainActor
    static func drawPill(
        ctx: CGContext,
        text: String,
        rightX: CGFloat,
        topY: CGFloat,
        height: CGFloat,
        width: CGFloat,
        font: UIFont,
        palette: ShareCardPalette
    ) {
        let rect = CGRect(x: rightX - width, y: topY, width: width, height: height)
        drawRoundedRect(
            ctx: ctx,
            rect: rect,
            radius: height / 2,
            fill: uiColor(palette.pillFill),
            stroke: uiColor(palette.pillBorder),
            lineWidth: 2
        )
        drawCenteredText(text, in: rect, font: font, color: uiColor(palette.pillInk))
    }

    @MainActor
    static func drawKpiRow(
        ctx: CGContext,
        left: CGFloat,
        top: CGFloat,
        width: CGFloat,
        height: CGFloat,
        items: [PosterKpiItem],
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        guard !items.isEmpty else { return }
        let gap: CGFloat = 16
        let count = CGFloat(items.count)
        let cellW = (width - gap * (count - 1)) / count
        let lblFont = posterFont(size: 23, weight: 400, language: language)
        let valFont = posterFont(size: items.count >= 4 ? 40 : 46, weight: 700, language: .english, monospacedDigits: true)
        let unitFont = posterFont(size: 23, weight: 400, language: .english)

        for (idx, item) in items.enumerated() {
            let x = left + CGFloat(idx) * (cellW + gap)
            let rect = CGRect(x: x, y: top, width: cellW, height: height)
            drawSurfaceCard(ctx: ctx, rect: rect, radius: 28, palette: palette)
            drawSingleLineText(item.label, at: CGPoint(x: x + 22, y: top + 24), maxWidth: cellW - 44, font: lblFont, color: uiColor(palette.muted))

            let unitW = item.unit.isEmpty ? 0 : textWidth(item.unit, font: unitFont) + 6
            let maxValW = max(48, cellW - 44 - unitW)
            drawSingleLineText(item.value, at: CGPoint(x: x + 22, y: top + 66), maxWidth: maxValW, font: valFont, color: uiColor(palette.ink))
            if !item.unit.isEmpty {
                let drawnValW = min(maxValW, textWidth(item.value, font: valFont))
                drawSingleLineText(item.unit, at: CGPoint(x: x + 22 + drawnValW + 6, y: top + 84), maxWidth: unitW + 8, font: unitFont, color: uiColor(palette.muted))
            }
        }
    }

    @MainActor
    private static func drawSummaryRows(
        ctx: CGContext,
        card: CGRect,
        rows: [CurveSummaryLine],
        rowHeight: CGFloat,
        palette: ShareCardPalette,
        language: AppLanguage
    ) {
        let pad: CGFloat = 32
        let leftFont = posterFont(size: 29, weight: 700, language: language)
        let rightFont = posterFont(size: 26, weight: 400, language: language, monospacedDigits: true)
        var y = card.minY + 22

        for (idx, row) in rows.enumerated() {
            let cy = y + rowHeight / 2
            let dotColor = colorHex(for: row.accent, palette: palette)
            ctx.setFillColor(cgColor(dotColor))
            ctx.fillEllipse(in: CGRect(x: card.minX + pad, y: cy - 9, width: 18, height: 18))

            let detailW = min((card.width - pad * 2) * 0.58, textWidth(row.detail, font: rightFont))
            let titleMaxW = max(120, card.width - pad * 2 - 34 - detailW - 20)
            drawSingleLineText(
                row.title,
                at: CGPoint(x: card.minX + pad + 34, y: cy - leftFont.lineHeight / 2),
                maxWidth: titleMaxW,
                font: leftFont,
                color: uiColor(palette.ink)
            )
            drawSingleLineText(
                row.detail,
                at: CGPoint(x: card.maxX - pad - detailW, y: cy - rightFont.lineHeight / 2),
                maxWidth: detailW + 8,
                font: rightFont,
                color: uiColor(palette.muted)
            )
            if idx < rows.count - 1 {
                ctx.setStrokeColor(cgColor(palette.rule))
                ctx.setLineWidth(2)
                ctx.move(to: CGPoint(x: card.minX + pad, y: y + rowHeight))
                ctx.addLine(to: CGPoint(x: card.maxX - pad, y: y + rowHeight))
                ctx.strokePath()
            }
            y += rowHeight
        }
    }

    @MainActor
    static func drawBrandFooter(
        ctx: CGContext,
        rect: CGRect,
        palette: ShareCardPalette,
        title: String,
        subtitleLine1: String,
        subtitleLine2: String?,
        qrImage: CGImage?,
        language: AppLanguage
    ) {
        ctx.setFillColor(cgColor(palette.footerFill))
        ctx.fill(rect)

        ctx.saveGState()
        ctx.setStrokeColor(cgColor(palette.perfDash))
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [12, 10])
        ctx.move(to: CGPoint(x: rect.minX + padX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX - padX, y: rect.minY))
        ctx.strokePath()
        ctx.restoreGState()

        var rightLimit = rect.maxX - padX
        if let qrImage {
            let boxSide = min(qrBoxSide, rect.height - 32)
            let qrRect = CGRect(
                x: rect.maxX - padX - boxSide,
                y: rect.midY - boxSide / 2,
                width: boxSide,
                height: boxSide
            )
            drawRoundedRect(
                ctx: ctx,
                rect: qrRect,
                radius: 22,
                fill: .white,
                stroke: uiColor(palette.qrBorder),
                lineWidth: 2
            )
            // Draw 1:1 when the generated integer-module QR fits inside the white box so modules never skew.
            let maxInner = boxSide - qrBoxPadding * 2
            let drawSide = min(maxInner, CGFloat(max(qrImage.width, qrImage.height)))
            let targetRect = CGRect(
                x: qrRect.midX - drawSide / 2,
                y: qrRect.midY - drawSide / 2,
                width: drawSide,
                height: drawSide
            )
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.setShouldAntialias(false)
            // Flip locally so CGImage row 0 renders at the top edge inside UIKit's flipped context.
            ctx.translateBy(x: targetRect.minX, y: targetRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(qrImage, in: CGRect(origin: .zero, size: targetRect.size))
            ctx.restoreGState()
            rightLimit = qrRect.minX - 28
        }

        let iconSize: CGFloat = qrImage != nil ? 96 : 76
        let iconRect = CGRect(
            x: rect.minX + padX,
            y: rect.midY - iconSize / 2,
            width: iconSize,
            height: iconSize
        )
        drawRoundedRect(
            ctx: ctx,
            rect: iconRect,
            radius: iconSize * 0.25,
            fill: UIColor(red: 17.0 / 255.0, green: 21.0 / 255.0, blue: 25.0 / 255.0, alpha: 1),
            stroke: palette.dark ? uiColor(palette.cardBorder) : nil,
            lineWidth: palette.dark ? 2 : 0
        )
        let badgeFont = posterFont(size: iconSize * 0.26, weight: 700, language: .english)
        drawCenteredText("HOYI", in: iconRect, font: badgeFont, color: .white)

        let textLeft = iconRect.maxX + 24
        let maxTextW = max(160, rightLimit - textLeft)
        let titleFont = posterFont(size: qrImage != nil ? 34 : 31, weight: 700, language: language)
        let subFont = posterFont(size: qrImage != nil ? 24 : 22, weight: 400, language: language)

        if let subtitleLine2 {
            drawSingleLineText(title, at: CGPoint(x: textLeft, y: rect.midY - 54), maxWidth: maxTextW, font: titleFont, color: uiColor(palette.ink))
            drawSingleLineText(subtitleLine1, at: CGPoint(x: textLeft, y: rect.midY - 8), maxWidth: maxTextW, font: subFont, color: uiColor(palette.muted))
            drawSingleLineText(subtitleLine2, at: CGPoint(x: textLeft, y: rect.midY + 26), maxWidth: maxTextW, font: subFont, color: uiColor(palette.muted))
        } else {
            drawSingleLineText(title, at: CGPoint(x: textLeft, y: rect.midY - 38), maxWidth: maxTextW, font: titleFont, color: uiColor(palette.ink))
            drawSingleLineText(subtitleLine1, at: CGPoint(x: textLeft, y: rect.midY + 8), maxWidth: maxTextW, font: subFont, color: uiColor(palette.muted))
        }
    }

    // MARK: - Helpers

    private static func buildShotKpiCells(input: ShotShareRenderInput, peakPoint: PlotPoint?) -> [PosterKpiItem] {
        func split(_ raw: String) -> (String, String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx = trimmed.lastIndex(of: " ") {
                return (String(trimmed[..<idx]), String(trimmed[trimmed.index(after: idx)...]))
            }
            return (trimmed, "")
        }

        let isZh = input.language == .chinese
        var cells: [PosterKpiItem] = []
        if let dose = nonBlank(input.doseText) {
            let (v, u) = split(dose)
            cells.append(PosterKpiItem(label: isZh ? "粉重" : "Dose", value: v, unit: u))
        }
        if let yield = nonBlank(input.yieldText) {
            let (v, u) = split(yield)
            cells.append(PosterKpiItem(label: isZh ? "液重" : "Yield", value: v, unit: u))
        }
        if let ratio = nonBlank(input.ratioText) {
            cells.append(PosterKpiItem(label: isZh ? "粉液比" : "Ratio", value: ratio))
        }
        if let duration = nonBlank(input.durationText) {
            let (v, u) = split(duration)
            cells.append(PosterKpiItem(label: isZh ? "时长" : "Time", value: v, unit: u))
        }
        if cells.count < 4, let water = nonBlank(input.waterText) {
            let (v, u) = split(water)
            cells.append(PosterKpiItem(label: isZh ? "注水量" : "Water", value: v, unit: u))
        }
        if cells.count < 4, let peak = nonBlank(input.peakPressureText) {
            let (v, u) = split(peak)
            cells.append(PosterKpiItem(label: isZh ? "峰值压" : "Peak", value: v, unit: u))
        } else if cells.count < 4, let peakPoint, peakPoint.value > 0.1 {
            cells.append(PosterKpiItem(
                label: isZh ? "峰值压" : "Peak",
                value: String(format: "%.1f", locale: posix, peakPoint.value),
                unit: "bar"
            ))
        }
        if cells.count < 4, let temp = nonBlank(input.temperatureText) {
            cells.append(PosterKpiItem(
                label: isZh ? "温度" : "Temp",
                value: temp.replacingOccurrences(of: "°C", with: "").trimmingCharacters(in: .whitespaces),
                unit: "°C"
            ))
        }
        if cells.isEmpty {
            return [PosterKpiItem(label: isZh ? "时长" : "Time", value: "—")]
        }
        return Array(cells.prefix(4))
    }

    private static func colorHex(for accent: PosterSeriesAccent, palette: ShareCardPalette) -> HoyiColorHex {
        switch accent {
        case .pressure: return palette.pressure
        case .waterFlow: return palette.waterFlow
        case .coffeeFlow: return palette.coffeeFlow
        case .yieldMetric: return palette.yieldMetric
        case .temperature: return palette.temperature
        case .stage(let index):
            let ring = [palette.coffeeFlow, palette.pressure, palette.waterFlow, palette.temperature]
            return ring[((index % ring.count) + ring.count) % ring.count]
        }
    }

    @MainActor
    static func posterFont(
        size: CGFloat,
        weight: Int,
        language: AppLanguage,
        monospacedDigits: Bool = false
    ) -> UIFont {
        let base = HoyiTypography.uiFont(size: Double(size), weight: weight, language: language)
        guard monospacedDigits else { return base }
        let featureSettings: [[UIFontDescriptor.FeatureKey: Int]] = [[
            .type: kNumberSpacingType,
            .selector: kMonospacedNumbersSelector,
        ]]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: featureSettings])
        return UIFont(descriptor: descriptor, size: size)
    }

    static func uiColor(_ hex: HoyiColorHex, alpha: CGFloat = 1.0) -> UIColor {
        UIColor(red: hex.red, green: hex.green, blue: hex.blue, alpha: alpha)
    }

    static func cgColor(_ hex: HoyiColorHex) -> CGColor {
        uiColor(hex).cgColor
    }

    static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func trimmedSignature(_ value: String?) -> String? {
        guard let value = nonBlank(value) else { return nil }
        return String(value.prefix(ShotShareRenderInput.maxShopSignatureLength))
    }

    static func textWidth(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    static func measuredTextHeight(
        _ text: String,
        font: UIFont,
        maxWidth: CGFloat,
        lineSpacing: CGFloat,
        maxLines: Int
    ) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph],
            context: nil
        )
        let capped = (font.lineHeight + lineSpacing) * CGFloat(max(1, maxLines))
        return min(ceil(rect.height), ceil(capped))
    }

    static func drawSingleLineText(
        _ text: String,
        at origin: CGPoint,
        maxWidth: CGFloat,
        font: UIFont,
        color: UIColor
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let rect = CGRect(x: origin.x, y: origin.y, width: max(1, maxWidth), height: ceil(font.lineHeight) + 4)
        (text as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph],
            context: nil
        )
    }

    static func drawWrappedText(
        _ text: String,
        in rect: CGRect,
        font: UIFont,
        color: UIColor,
        lineSpacing: CGFloat,
        maxLines: Int
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byTruncatingTail
        let cappedHeight = min(rect.height, (font.lineHeight + lineSpacing) * CGFloat(max(1, maxLines)) + 4)
        let drawRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cappedHeight)
        (text as NSString).draw(
            with: drawRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph],
            context: nil
        )
    }

    static func drawCenteredText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let size = (text as NSString).size(withAttributes: [.font: font])
        let origin = CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: color])
    }
}
