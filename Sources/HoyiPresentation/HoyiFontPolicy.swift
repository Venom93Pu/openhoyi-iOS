import Foundation
import HoyiData

public struct HoyiTextSpec: Equatable, Sendable {
    public let sizePt: Double
    public let weight: Int
    public let lineHeightPt: Double

    public init(sizePt: Double, weight: Int, lineHeightPt: Double) {
        self.sizePt = sizePt
        self.weight = weight
        self.lineHeightPt = lineHeightPt
    }
}

public enum HoyiTextRole: String, CaseIterable, Equatable, Sendable {
    case body
    case action
    case auxiliary
    case caption
    case section
    case title
    case settingsChapter
    case compactMetric
    case metricHero
    case shareMetric
    case largeValue
    case liveFocusValue
    case liveUnit
    case navRailLabel
    case navRailCompactLabel
    case navBottomLabel

    public var spec: HoyiTextSpec {
        switch self {
        case .body: return HoyiTextSpec(sizePt: 16, weight: 400, lineHeightPt: 24)
        case .action: return HoyiTextSpec(sizePt: 16, weight: 500, lineHeightPt: 24)
        case .auxiliary: return HoyiTextSpec(sizePt: 14, weight: 400, lineHeightPt: 22)
        case .caption: return HoyiTextSpec(sizePt: 12, weight: 400, lineHeightPt: 17)
        case .section: return HoyiTextSpec(sizePt: 20, weight: 500, lineHeightPt: 30)
        case .title: return HoyiTextSpec(sizePt: 24, weight: 500, lineHeightPt: 36)
        case .settingsChapter: return HoyiTextSpec(sizePt: 22, weight: 500, lineHeightPt: 32)
        case .compactMetric: return HoyiTextSpec(sizePt: 16, weight: 500, lineHeightPt: 24)
        case .metricHero: return HoyiTextSpec(sizePt: 28, weight: 700, lineHeightPt: 34)
        case .shareMetric: return HoyiTextSpec(sizePt: 20, weight: 400, lineHeightPt: 30)
        case .largeValue: return HoyiTextSpec(sizePt: 40, weight: 700, lineHeightPt: 60)
        case .liveFocusValue: return HoyiTextSpec(sizePt: 48, weight: 700, lineHeightPt: 72)
        case .liveUnit: return HoyiTextSpec(sizePt: 22, weight: 400, lineHeightPt: 34)
        case .navRailLabel: return HoyiTextSpec(sizePt: 16, weight: 500, lineHeightPt: 24)
        case .navRailCompactLabel: return HoyiTextSpec(sizePt: 14, weight: 500, lineHeightPt: 20)
        case .navBottomLabel: return HoyiTextSpec(sizePt: 11, weight: 500, lineHeightPt: 16)
        }
    }

    /// Roles intended for single-line labels/controls where extra trailing line spacing would
    /// shift optical vertical centering inside capsules or buttons.
    public var prefersSingleLine: Bool {
        switch self {
        case .action, .navRailLabel, .navRailCompactLabel, .navBottomLabel, .metricHero:
            return true
        default:
            return false
        }
    }

    /// Roles that default to Apple's rounded numeric/instrument typeface (`SF Pro Rounded`).
    public var prefersRoundedDesign: Bool {
        switch self {
        case .metricHero:
            return true
        default:
            return false
        }
    }
}

/// Independent 3-tier font scale and strict weight whitelist mirroring upstream
/// `TaskTypography.kt`, `PortraitTypography.kt`, and `AppFontSizePreference`.
public enum HoyiFontPolicy {
    public static let fontResourceName = "noto_sans_sc_variable"
    public static let fontResourceExtension = "ttf"
    public static let fontSha256 = "a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da"

    /// Logical weight whitelist retained across platforms and mapped cleanly to native Apple weights
    /// (`300 -> .light`, `400 -> .regular`, `500 -> .medium`, `550 -> .semibold`, `700 -> .bold`).
    public static let allowedWeights: Set<Int> = [300, 400, 500, 550, 700]
    public static let minTouchTargetPt: Double = 48
    public static let primaryTouchTargetPt: Double = 56
    public static let narrowViewportMaxWidthPt: Double = 500

    public static func isNarrowViewport(windowWidth: Double) -> Bool {
        windowWidth < narrowViewportMaxWidthPt
    }

    public static func scale(for size: AppFontSize) -> Double {
        switch size {
        case .small: return 0.9
        case .medium: return 1.0
        case .large: return 1.1
        }
    }

    public static func isAllowedWeight(_ weight: Int) -> Bool {
        allowedWeights.contains(weight)
    }

    public static func validatedWeight(_ weight: Int) -> Int? {
        allowedWeights.contains(weight) ? weight : nil
    }

    /// Computes final point size using only the in-app scale (never compounding system Dynamic Type).
    public static func scaledPointSize(base: Double, fontSize: AppFontSize) -> Double {
        base * scale(for: fontSize)
    }

    public static func scaledPointSize(base: Double, scale: Double) -> Double {
        base * scale
    }

    /// Mirrors upstream `PortraitTypography.resolve(...)`.
    public static func resolvePortraitSpec(
        _ spec: HoyiTextSpec,
        portrait: Bool,
        narrow: Bool
    ) -> HoyiTextSpec {
        guard portrait else { return spec }
        switch (Int(spec.sizePt), Int(spec.lineHeightPt)) {
        case (24, 36):
            return narrow
                ? HoyiTextSpec(sizePt: 20, weight: spec.weight, lineHeightPt: 28)
                : HoyiTextSpec(sizePt: 22, weight: spec.weight, lineHeightPt: 30)
        case (20, 30):
            if narrow {
                return HoyiTextSpec(sizePt: 18, weight: spec.weight, lineHeightPt: 26)
            }
            return HoyiTextSpec(sizePt: spec.weight >= 500 ? 19 : 20, weight: spec.weight, lineHeightPt: 28)
        case (28, 34):
            return narrow
                ? HoyiTextSpec(sizePt: 24, weight: spec.weight, lineHeightPt: 30)
                : HoyiTextSpec(sizePt: 26, weight: spec.weight, lineHeightPt: 32)
        case (40, 60):
            return narrow
                ? HoyiTextSpec(sizePt: 30, weight: spec.weight, lineHeightPt: 38)
                : HoyiTextSpec(sizePt: 32, weight: spec.weight, lineHeightPt: 42)
        case (48, 72):
            return narrow
                ? HoyiTextSpec(sizePt: 32, weight: spec.weight, lineHeightPt: 40)
                : HoyiTextSpec(sizePt: 36, weight: spec.weight, lineHeightPt: 46)
        case (64, 96):
            return narrow
                ? HoyiTextSpec(sizePt: 40, weight: spec.weight, lineHeightPt: 52)
                : HoyiTextSpec(sizePt: 44, weight: spec.weight, lineHeightPt: 58)
        case (22, 34):
            return narrow
                ? HoyiTextSpec(sizePt: 16, weight: spec.weight, lineHeightPt: 24)
                : HoyiTextSpec(sizePt: 18, weight: spec.weight, lineHeightPt: 26)
        default:
            return spec
        }
    }
}
