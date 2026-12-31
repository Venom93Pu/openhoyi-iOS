import Foundation
import HoyiProtocol

/// Lightweight, sanitized coffee bean context forwarded from the curve editor to HOYI.AI.
public struct CurveAiBeanContext: Equatable, Sendable {
    public let beanName: String
    public let roaster: String?
    public let roastLevel: String?
    public let origin: String?
    public let process: String?
    public let variety: String?
    public let flavorNotes: String?
    public let doseGrams: Double?
    public let daysSinceRoast: Int?

    public init(
        beanName: String,
        roaster: String? = nil,
        roastLevel: String? = nil,
        origin: String? = nil,
        process: String? = nil,
        variety: String? = nil,
        flavorNotes: String? = nil,
        doseGrams: Double? = nil,
        daysSinceRoast: Int? = nil
    ) {
        self.beanName = beanName
        self.roaster = roaster
        self.roastLevel = roastLevel
        self.origin = origin
        self.process = process
        self.variety = variety
        self.flavorNotes = flavorNotes
        self.doseGrams = doseGrams
        self.daysSinceRoast = daysSinceRoast
    }
}

/// Pure, natural-language bilingual prompt builder for the three-way Curve Editor <-> HOYI.AI handoff.
/// Strictly excludes internal tool identifiers, protocol byte codes, and raw filesystem paths.
public enum CurveAiHandoffPromptBuilder {
    private static let maxFieldLength = 80

    /// Builds a natural prompt requesting a bean-tailored curve recommendation and editable draft.
    public static func buildBeanRecommendationPrompt(
        bean: CurveAiBeanContext?,
        currentCurveName: String? = nil,
        localeIsZh: Bool = true
    ) -> String {
        let beanSummary = bean.flatMap { formatBeanSummary($0, localeIsZh: localeIsZh) }
        let safeCurveName = currentCurveName.flatMap { sanitize($0, limit: 48) }

        if localeIsZh {
            var lines: [String] = []
            if let beanSummary {
                lines.append("请根据我当前的默认咖啡豆，帮我推荐合适的萃取思路，并起草一条可直接进编辑器确认保存的自定义曲线草稿。")
                lines.append("当前豆子：\(beanSummary)")
            } else {
                lines.append("请查看我当前豆仓里的常用咖啡豆，帮我推荐合适的萃取思路，并起草一条可直接进编辑器确认保存的自定义曲线草稿。")
            }
            if let safeCurveName {
                lines.append("当前参考曲线名：\(safeCurveName)")
            }
            lines.append("请简要说明水温、预浸泡与各段压力或流速的设计理由，只生成草稿供我确认，不直接改动现有数据。")
            return lines.joined(separator: "\n")
        } else {
            var lines: [String] = []
            if let beanSummary {
                lines.append("Please recommend an extraction approach for my current default coffee bean and prepare an editable custom curve draft for me to review and save.")
                lines.append("Current bean: \(beanSummary)")
            } else {
                lines.append("Please check my active coffee beans, recommend an extraction approach, and prepare an editable custom curve draft for me to review and save.")
            }
            if let safeCurveName {
                lines.append("Reference curve name: \(safeCurveName)")
            }
            lines.append("Briefly explain your choices for temperature, preinfusion, and stage targets. Stage a draft for manual confirmation only without modifying saved records.")
            return lines.joined(separator: "\n")
        }
    }

    /// Builds a natural prompt sending the in-progress curve draft and optional bean context
    /// to HOYI.AI for review and an improved draft proposal.
    public static func buildDraftReviewPrompt(
        document: CustomCurveDocument,
        semantic: CurveSemanticExtraction? = nil,
        bean: CurveAiBeanContext? = nil,
        localeIsZh: Bool = true
    ) -> String {
        let extraction = semantic ?? CurveSemanticProfile.extract(from: document)
        let curveSummary = formatCurveSummary(document: document, extraction: extraction, localeIsZh: localeIsZh)
        let beanSummary = bean.flatMap { formatBeanSummary($0, localeIsZh: localeIsZh) }

        if localeIsZh {
            var lines: [String] = [
                "请帮我复核并优化当前编辑中的自定义曲线草稿，指出可能存在的萃取风险，并生成一版优化后的新草稿供我对比确认保存。",
                "当前草稿：\(curveSummary)",
            ]
            if let beanSummary {
                lines.append("当前豆子：\(beanSummary)")
            }
            lines.append("请列出主要调整点与风味预期，仅生成新草稿由我在编辑器中确认保存。")
            return lines.joined(separator: "\n")
        } else {
            var lines: [String] = [
                "Please review and optimize my in-progress custom curve draft, flag any extraction risks, and stage an improved draft so I can compare and save it manually.",
                "Current draft: \(curveSummary)",
            ]
            if let beanSummary {
                lines.append("Current bean: \(beanSummary)")
            }
            lines.append("Highlight the key adjustments and expected cup profile, and stage a new draft for my confirmation only.")
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - Concise Natural-Language Formatting

    public static func formatBeanSummary(_ bean: CurveAiBeanContext, localeIsZh: Bool) -> String? {
        guard let name = sanitize(bean.beanName, limit: maxFieldLength) else { return nil }
        var parts: [String] = [name]
        if let roaster = bean.roaster.flatMap({ sanitize($0, limit: 40) }) {
            parts.append(roaster)
        }
        if let roast = bean.roastLevel.flatMap({ sanitize($0, limit: 24) }) {
            parts.append(roast)
        }
        if let origin = bean.origin.flatMap({ sanitize($0, limit: 40) }) {
            parts.append(origin)
        }
        if let process = bean.process.flatMap({ sanitize($0, limit: 32) }) {
            parts.append(process)
        }
        if let variety = bean.variety.flatMap({ sanitize($0, limit: 32) }) {
            parts.append(variety)
        }
        if let dose = bean.doseGrams, dose.isFinite, dose > 0 {
            let formatted = String(format: "%.1f g", locale: Locale(identifier: "en_US_POSIX"), dose)
            parts.append(localeIsZh ? "粉重 \(formatted)" : "dose \(formatted)")
        }
        if let days = bean.daysSinceRoast, days >= 0 {
            parts.append(localeIsZh ? "烘焙后 \(days) 天" : "\(days)d post-roast")
        }
        if let notes = bean.flavorNotes.flatMap({ sanitize($0, limit: maxFieldLength) }) {
            parts.append(localeIsZh ? "风味：\(notes)" : "notes: \(notes)")
        }
        return parts.joined(separator: " · ")
    }

    public static func formatCurveSummary(
        document: CustomCurveDocument,
        extraction: CurveSemanticExtraction,
        localeIsZh: Bool
    ) -> String {
        let safeName = sanitize(document.name, limit: 60) ?? (localeIsZh ? "未命名曲线" : "Untitled Curve")
        let modeText: String = {
            if document.controlMode == .flow {
                return localeIsZh ? "变流控制" : "Flow Control"
            }
            if document.configuration != nil {
                return localeIsZh ? "进阶压力" : "Advanced Pressure"
            }
            return localeIsZh ? "经典压力" : "Classic Pressure"
        }()

        let waterMl = document.totalWaterLimitMl ?? (document.assignedWaterTenthsMl / 10)
        var headerParts: [String] = [
            safeName,
            modeText,
            "\(document.temperatureC)°C",
            "\(waterMl) mL",
        ]
        if document.targetHundredthsGram > 0 {
            let grams = String(
                format: "%.1f g",
                locale: Locale(identifier: "en_US_POSIX"),
                Double(document.targetHundredthsGram) / 100.0
            )
            headerParts.append(localeIsZh ? "目标液重 \(grams)" : "target \(grams)")
        } else {
            headerParts.append(localeIsZh ? "按水量停机" : "water stop")
        }
        if let pre = document.configuration?.preinfusionSeconds, pre > 0 {
            headerParts.append(localeIsZh ? "预浸泡 \(pre)s" : "preinfusion \(pre)s")
        }
        if !extraction.isApproximate {
            let styleName = extraction.parameters.style.defaultCurveName(zh: localeIsZh)
            headerParts.append(localeIsZh ? "风格：\(styleName)" : "style: \(styleName)")
        }

        let stageDescriptions: [String] = document.stages.enumerated().map { idx, stage in
            let isFlow = document.isFlowStage(index: idx)
            let valueText = String(
                format: "%.1f",
                locale: Locale(identifier: "en_US_POSIX"),
                Double(stage.target) / 10.0
            )
            let unit = isFlow ? "mL/s" : "bar"
            let stageMl = stage.waterTenthsMl / 10
            if localeIsZh {
                return "第\(idx + 1)段 \(valueText) \(unit) / \(stageMl) mL"
            } else {
                return "S\(idx + 1) \(valueText) \(unit) / \(stageMl) mL"
            }
        }

        let stagesJoined = stageDescriptions.joined(separator: " → ")
        let sep = localeIsZh ? "；" : "; "
        return "\(headerParts.joined(separator: " · "))\(sep)\(stagesJoined)"
    }

    private static func sanitize(_ raw: String, limit: Int) -> String? {
        let cleaned = raw
            .unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }
            .joined()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count <= limit {
            return cleaned
        }
        return String(cleaned.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
