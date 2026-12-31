import Foundation
import HoyiData

/// Shared visual themes for exported OpenHOYI recipe and extraction cards.
public enum ShareCardTheme: String, CaseIterable, Equatable, Hashable, Sendable {
    case porcelain
    case obsidian

    public static func fromKey(_ key: String?) -> ShareCardTheme {
        allCases.first { $0.rawValue == key } ?? .porcelain
    }
}

/// Exact upstream Porcelain (light studio) and Obsidian (dark lab) share card palettes.
/// Intentionally separate from `HoyiThemeTokens` so M1 fixed semantic colors never drift.
public struct ShareCardPalette: Equatable, Sendable {
    public let dark: Bool
    public let bgTop: HoyiColorHex
    public let bgBottom: HoyiColorHex
    public let cardFill: HoyiColorHex
    public let cardBorder: HoyiColorHex
    public let noteFill: HoyiColorHex
    public let footerFill: HoyiColorHex
    public let perfDash: HoyiColorHex
    public let rule: HoyiColorHex
    public let ink: HoyiColorHex
    public let subInk: HoyiColorHex
    public let muted: HoyiColorHex
    public let pillFill: HoyiColorHex
    public let pillBorder: HoyiColorHex
    public let pillInk: HoyiColorHex
    public let pressure: HoyiColorHex
    public let waterFlow: HoyiColorHex
    public let coffeeFlow: HoyiColorHex
    public let yieldMetric: HoyiColorHex
    public let temperature: HoyiColorHex
    public let gridLine: HoyiColorHex
    public let axisInk: HoyiColorHex
    public let qrBorder: HoyiColorHex

    public static func of(_ theme: ShareCardTheme) -> ShareCardPalette {
        switch theme {
        case .porcelain:
            return ShareCardPalette(
                dark: false,
                bgTop: HoyiColorHex("#FCFBF8"),
                bgBottom: HoyiColorHex("#F3F5F2"),
                cardFill: HoyiColorHex("#FFFFFF"),
                cardBorder: HoyiColorHex("#E4E9E6"),
                noteFill: HoyiColorHex("#F7F9F6"),
                footerFill: HoyiColorHex("#EEF1ED"),
                perfDash: HoyiColorHex("#CFD7D2"),
                rule: HoyiColorHex("#E8EDE9"),
                ink: HoyiColorHex("#13181C"),
                subInk: HoyiColorHex("#354047"),
                muted: HoyiColorHex("#65727B"),
                pillFill: HoyiColorHex("#E7F3F0"),
                pillBorder: HoyiColorHex("#C7E1DC"),
                pillInk: HoyiColorHex("#0B6A61"),
                pressure: HoyiColorHex("#1F6FD6"),
                waterFlow: HoyiColorHex("#6D5BD0"),
                coffeeFlow: HoyiColorHex("#0D9468"),
                yieldMetric: HoyiColorHex("#B83B6E"),
                temperature: HoyiColorHex("#D97706"),
                gridLine: HoyiColorHex("#E8EEF2"),
                axisInk: HoyiColorHex("#77848F"),
                qrBorder: HoyiColorHex("#D7DFE4")
            )
        case .obsidian:
            return ShareCardPalette(
                dark: true,
                bgTop: HoyiColorHex("#13191D"),
                bgBottom: HoyiColorHex("#0B0F12"),
                cardFill: HoyiColorHex("#182026"),
                cardBorder: HoyiColorHex("#26323B"),
                noteFill: HoyiColorHex("#161E24"),
                footerFill: HoyiColorHex("#0E1418"),
                perfDash: HoyiColorHex("#2C3943"),
                rule: HoyiColorHex("#222D35"),
                ink: HoyiColorHex("#F2F6F8"),
                subInk: HoyiColorHex("#CBD6DD"),
                muted: HoyiColorHex("#8A9AA6"),
                pillFill: HoyiColorHex("#16302B"),
                pillBorder: HoyiColorHex("#26594E"),
                pillInk: HoyiColorHex("#6EE7BE"),
                pressure: HoyiColorHex("#6EA8FF"),
                waterFlow: HoyiColorHex("#A89BFF"),
                coffeeFlow: HoyiColorHex("#4CD8A7"),
                yieldMetric: HoyiColorHex("#F485B1"),
                temperature: HoyiColorHex("#F6B655"),
                gridLine: HoyiColorHex("#23303A"),
                axisInk: HoyiColorHex("#7D8E9B"),
                qrBorder: HoyiColorHex("#32414D")
            )
        }
    }
}

public struct ShotShareOptions: Equatable, Sendable {
    public var theme: ShareCardTheme
    public var showBeanFlavor: Bool
    public var showNotes: Bool
    public var showSignature: Bool
    public var includeRecipeQr: Bool
    public var includeAiReport: Bool
    public var showPressure: Bool
    public var showWaterFlow: Bool
    public var showScaleFlow: Bool
    public var showTemperature: Bool

    public init(
        theme: ShareCardTheme = .porcelain,
        showBeanFlavor: Bool = true,
        showNotes: Bool = true,
        showSignature: Bool = true,
        includeRecipeQr: Bool = true,
        includeAiReport: Bool = false,
        showPressure: Bool = true,
        showWaterFlow: Bool = true,
        showScaleFlow: Bool = true,
        showTemperature: Bool = true
    ) {
        self.theme = theme
        self.showBeanFlavor = showBeanFlavor
        self.showNotes = showNotes
        self.showSignature = showSignature
        self.includeRecipeQr = includeRecipeQr
        self.includeAiReport = includeAiReport
        self.showPressure = showPressure
        self.showWaterFlow = showWaterFlow
        self.showScaleFlow = showScaleFlow
        self.showTemperature = showTemperature
    }
}

public struct CurveShareOptions: Equatable, Sendable {
    public var theme: ShareCardTheme
    public var includeQr: Bool
    public var brewNote: String

    public init(
        theme: ShareCardTheme = .porcelain,
        includeQr: Bool = true,
        brewNote: String = ""
    ) {
        self.theme = theme
        self.includeQr = includeQr
        self.brewNote = brewNote
    }
}

public struct ShotNoteShareModel: Equatable, Sendable {
    public let curveTitle: String
    public let beanName: String?
    public let temperatureSummary: String?
    public let shopSignature: String?
    public let doseGrams: String?
    public let yieldGrams: String?
    public let ratioText: String?
    public let durationSeconds: String?
    public let grindSetting: String?
    public let beanFlavor: String?
    public let tastingNote: String?
    public let aiReportTitle: String?
    public let aiReportText: String?

    public init(
        curveTitle: String,
        beanName: String? = nil,
        temperatureSummary: String? = nil,
        shopSignature: String? = nil,
        doseGrams: String? = nil,
        yieldGrams: String? = nil,
        ratioText: String? = nil,
        durationSeconds: String? = nil,
        grindSetting: String? = nil,
        beanFlavor: String? = nil,
        tastingNote: String? = nil,
        aiReportTitle: String? = nil,
        aiReportText: String? = nil
    ) {
        self.curveTitle = curveTitle
        self.beanName = beanName
        self.temperatureSummary = temperatureSummary
        self.shopSignature = shopSignature
        self.doseGrams = doseGrams
        self.yieldGrams = yieldGrams
        self.ratioText = ratioText
        self.durationSeconds = durationSeconds
        self.grindSetting = grindSetting
        self.beanFlavor = beanFlavor
        self.tastingNote = tastingNote
        self.aiReportTitle = aiReportTitle
        self.aiReportText = aiReportText
    }
}

/// Formats clean plain-text tasting notes mirroring upstream `ShotShareCardRenderer.formatShotNoteText`.
public enum ShotShareTextFormatter {
    public static func formatShotNoteText(
        model: ShotNoteShareModel,
        options: ShotShareOptions
    ) -> String {
        func nonBlank(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return value
        }

        var lines: [String] = []
        let bean = nonBlank(model.beanName)
        let title = bean ?? model.curveTitle
        lines.append("☕ \(title)")

        var secondLine: [String] = []
        if bean != nil {
            secondLine.append(model.curveTitle)
        }
        if let temp = nonBlank(model.temperatureSummary) {
            secondLine.append(temp)
        }
        if options.showSignature, let sig = nonBlank(model.shopSignature) {
            secondLine.append(sig)
        }
        if !secondLine.isEmpty {
            lines.append(secondLine.joined(separator: " · "))
        }

        var metrics: [String] = []
        if let dose = model.doseGrams, let yield = model.yieldGrams {
            let ratioSuffix = model.ratioText.map { " (\($0))" } ?? ""
            let compactDose = dose.replacingOccurrences(of: " ", with: "")
            let compactYield = yield.replacingOccurrences(of: " ", with: "")
            metrics.append("\(compactDose) → \(compactYield)\(ratioSuffix)")
        } else {
            if let yield = model.yieldGrams {
                metrics.append("液重 \(yield)")
            }
            if let dose = model.doseGrams {
                metrics.append("粉量 \(dose)")
            }
        }
        if let duration = model.durationSeconds {
            metrics.append(duration.replacingOccurrences(of: " ", with: ""))
        }
        if let grind = nonBlank(model.grindSetting) {
            metrics.append("研磨 \(grind)")
        }
        if !metrics.isEmpty {
            lines.append(metrics.joined(separator: " · "))
        }

        if options.showBeanFlavor, let flavor = nonBlank(model.beanFlavor) {
            lines.append("风味描述：\(flavor)")
        }
        if options.showNotes, let note = nonBlank(model.tastingNote) {
            lines.append(note)
        }
        if options.includeAiReport, let rawReport = nonBlank(model.aiReportText) {
            let cleanBody = AiReportMarkdownParser.plainText(from: rawReport)
            if !cleanBody.isEmpty {
                let heading = nonBlank(model.aiReportTitle) ?? "AI 分析报告"
                lines.append("")
                lines.append("【\(heading)】")
                lines.append(cleanBody)
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Exports raw shot samples as 6-column, no-BOM, LF-terminated UTF-8 POSIX CSV.
public enum ShotCsvExporter {
    public static let header = "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c"
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let validTemperatureRangeC: ClosedRange<Double> = 40.0...120.0

    public static func formatCSV(_ points: [ShotPoint]) -> String {
        var lines: [String] = [header]
        lines.reserveCapacity(points.count + 1)

        for point in points where point.elapsedMs >= 0 {
            let sec = String(format: "%.2f", locale: posix, Double(point.elapsedMs) / 1000.0)
            let pressure: String
            if let bar = point.chartPressureBar, bar >= 0 {
                pressure = String(format: "%.2f", locale: posix, bar)
            } else {
                pressure = ""
            }
            let waterFlow = point.brewing == false
                ? ""
                : String(format: "%.2f", locale: posix, Double(point.machineFlowTenthsMlPerSecond) / 10.0)
            let weight = point.weightHundredthsGram
                .map { String(format: "%.2f", locale: posix, Double($0) / 100.0) } ?? ""
            let scaleFlow = point.scaleFlowHundredths
                .map { String(format: "%.2f", locale: posix, Double($0) / 100.0) } ?? ""
            let tempC = point.displayTemperatureC
            let temp = validTemperatureRangeC.contains(tempC)
                ? String(format: "%.1f", locale: posix, tempC)
                : ""
            lines.append("\(sec),\(pressure),\(waterFlow),\(weight),\(scaleFlow),\(temp)")
        }

        return lines.joined(separator: "\n") + "\n"
    }
}
