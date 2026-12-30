import Foundation
import HoyiData

/// Normalized `#RRGGBB` sRGB color token with WCAG contrast calculation.
public struct HoyiColorHex: Equatable, Hashable, Sendable {
    public let rawValue: String
    public let rgb: UInt32

    public init(_ hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        precondition(stripped.count == 6, "Expected 6-digit hex color, got \(hex)")
        guard let parsed = UInt32(stripped, radix: 16) else {
            preconditionFailure("Invalid hex color: \(hex)")
        }
        self.rgb = parsed & 0xFFFFFF
        self.rawValue = String(format: "#%06X", self.rgb)
    }

    public var red: Double { Double((rgb >> 16) & 0xFF) / 255.0 }
    public var green: Double { Double((rgb >> 8) & 0xFF) / 255.0 }
    public var blue: Double { Double(rgb & 0xFF) / 255.0 }

    public var relativeLuminance: Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    public func contrastRatio(with other: HoyiColorHex) -> Double {
        let lighter = max(relativeLuminance, other.relativeLuminance)
        let darker = min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// Shared spacing/radius/target tokens mirroring upstream `TaskVisualTokens.kt` plus
/// native iOS / iPadOS concentric geometry & readable column metrics.
public enum HoyiDesignMetrics {
    public static let microGapPt: Double = 4
    public static let relatedGapPt: Double = 8
    public static let compactGroupGapPt: Double = 12
    public static let groupGapPt: Double = 16
    public static let sectionGapPt: Double = 24
    public static let cardPaddingPt: Double = 16
    public static let cardRadiusPt: Double = 16
    public static let groupedCardRadiusPt: Double = 18
    public static let innerCellRadiusPt: Double = 12
    public static let controlRadiusPt: Double = 12
    public static let studioControlRadiusPt: Double = 14
    public static let primaryActionRadiusPt: Double = 14
    public static let touchTargetPt: Double = 48
    public static let primaryTargetPt: Double = 56
    public static let readableColumnMaxWidthPt: Double = 720
    public static let masterPaneWidthPt: Double = 360
    public static let compactMasterPaneWidthPt: Double = 304
}

/// Resolved light/dark × interfaceStyle (`studio` default / `classic`) × 4-palette theme tokens.
/// Data-metric semantic colors (pressure/flow/temperature/weight/alarm/stop/stageColors) are
/// strictly immutable across all palettes and styles.
public struct HoyiThemeTokens: Equatable, Sendable {
    public let appearance: AppAppearance

    // Neutral surfaces & inks
    public let page: HoyiColorHex
    public let surface: HoyiColorHex
    public let card: HoyiColorHex
    public let ink: HoyiColorHex
    public let muted: HoyiColorHex
    public let border: HoyiColorHex
    public let disabled: HoyiColorHex
    public let onDisabled: HoyiColorHex

    // Brand / interaction roles
    public let primary: HoyiColorHex
    public let onPrimary: HoyiColorHex
    public let accent: HoyiColorHex
    public let onAccent: HoyiColorHex
    public let selected: HoyiColorHex
    public let homePage: HoyiColorHex
    public let homeAccent: HoyiColorHex
    public let homePrimary: HoyiColorHex
    public let homeSelected: HoyiColorHex
    public let homePresetText: HoyiColorHex
    public let homeDialInk: HoyiColorHex
    public let homeDialBorder: HoyiColorHex
    public let homeDialTrack: HoyiColorHex
    public let homeDialProgress: HoyiColorHex
    public let switchOn: HoyiColorHex
    public let switchOff: HoyiColorHex

    // Locked immutable semantic colors
    public let pressure: HoyiColorHex
    /// Cup/scale flow (`g/s`) semantic ink retained across palettes; see `waterFlow` for machine water flow (`mL/s`).
    public let flow: HoyiColorHex
    /// Machine physical water flow / flow-control cyan (`mL/s`), locked across all 4 brand palettes.
    public let waterFlow: HoyiColorHex
    /// Left-lever manual opening monochrome curve ink (`%`), locked across all 4 brand palettes.
    public let leverOpening: HoyiColorHex
    /// Warm-gold accent used for `<1` cup dot-matrix emphasis, locked across all 4 brand palettes.
    public let warmGold: HoyiColorHex
    public let temperature: HoyiColorHex
    public let weight: HoyiColorHex
    public let alarm: HoyiColorHex
    public let stop: HoyiColorHex
    public let water: HoyiColorHex
    public let coffee: HoyiColorHex
    public let success: HoyiColorHex
    public let warningSurface: HoyiColorHex
    public let warningBorder: HoyiColorHex
    public let preheatAmber: HoyiColorHex
    public let stageColors: [HoyiColorHex]

    public func contrastRatio(foreground: HoyiColorHex, background: HoyiColorHex) -> Double {
        foreground.contrastRatio(with: background)
    }

    public static func resolve(_ appearance: AppAppearance) -> HoyiThemeTokens {
        let dark = appearance.dark
        let studio = appearance.interfaceStyle == .studio

        func pick(_ light: String, _ night: String) -> HoyiColorHex {
            HoyiColorHex(dark ? night : light)
        }

        // Brand palette matching upstream `theme_palettes.xml` / `values-night/theme_palettes.xml`
        let brandProductAccent: HoyiColorHex
        let brandProductPrimary: HoyiColorHex
        let brandProductSelected: HoyiColorHex
        let brandHomeAccent: HoyiColorHex
        let brandHomePrimary: HoyiColorHex
        let brandHomeSelected: HoyiColorHex
        let brandHomePresetText: HoyiColorHex
        let brandHomeDialProgress: HoyiColorHex
        let brandSwitchOn: HoyiColorHex

        switch appearance.palette {
        case .classic:
            brandProductAccent = pick("#087A78", "#83D6D0")
            brandProductPrimary = pick("#087A78", "#087A78")
            brandProductSelected = pick("#E2F0ED", "#203D3B")
            brandHomeAccent = pick("#009E48", "#39D4A0")
            brandHomePrimary = pick("#009E48", "#006B34")
            brandHomeSelected = pick("#E7F7EA", "#203D3B")
            brandHomePresetText = pick("#087647", "#39D4A0")
            brandHomeDialProgress = pick("#00C853", "#39D4A0")
            brandSwitchOn = pick("#61A98A", "#438C70")
        case .seaSalt:
            brandProductAccent = pick("#215E79", "#8AD0E7")
            brandProductPrimary = pick("#215E79", "#2D637B")
            brandProductSelected = pick("#DFEFF5", "#1C3D4A")
            brandHomeAccent = brandProductAccent
            brandHomePrimary = brandProductPrimary
            brandHomeSelected = brandProductSelected
            brandHomePresetText = brandProductAccent
            brandHomeDialProgress = brandProductAccent
            brandSwitchOn = pick("#34748E", "#397C96")
        case .coffee:
            brandProductAccent = pick("#754C36", "#E0B599")
            brandProductPrimary = pick("#754C36", "#79513C")
            brandProductSelected = pick("#F2E8E0", "#483127")
            brandHomeAccent = brandProductAccent
            brandHomePrimary = brandProductPrimary
            brandHomeSelected = brandProductSelected
            brandHomePresetText = brandProductAccent
            brandHomeDialProgress = brandProductAccent
            brandSwitchOn = pick("#865942", "#90614A")
        case .graphite:
            brandProductAccent = pick("#474E5B", "#C0CBDB")
            brandProductPrimary = pick("#474E5B", "#4F5969")
            brandProductSelected = pick("#EAEDF1", "#333B47")
            brandHomeAccent = brandProductAccent
            brandHomePrimary = brandProductPrimary
            brandHomeSelected = brandProductSelected
            brandHomePresetText = brandProductAccent
            brandHomeDialProgress = brandProductAccent
            brandSwitchOn = pick("#596474", "#646E7B")
        }

        let ink = studio ? pick("#0D0D0F", "#FFFFFF") : pick("#101820", "#EDF3F2")
        let primary = studio ? pick("#111113", "#FFFFFF") : brandProductPrimary
        let onPrimary = studio ? pick("#FFFFFF", "#000000") : HoyiColorHex("#FFFFFF")
        let accent = studio ? pick("#111113", "#FFFFFF") : brandProductAccent
        let white = HoyiColorHex("#FFFFFF")
        let black = HoyiColorHex("#000000")
        let onAccent = studio ? onPrimary : (white.contrastRatio(with: accent) >= 4.5 ? white : black)
        let selected = studio ? pick("#E6E6E2", "#26262A") : brandProductSelected

        // Locked immutable semantic colors (never overridden by brand palette).
        let pressure = pick("#176BD1", "#8CB8FF")
        let flow = pick("#087A78", "#83D6D0")
        let waterFlow = studio ? pick("#00758F", "#4AC3D4") : pick("#007796", "#33C9E8")
        let leverOpening = pick("#1C1C21", "#EEEEF4")
        let warmGold = pick("#C97A10", "#F5B23E")
        let temperature = pick("#B4414C", "#FF8792")
        let weight = pick("#CC7027", "#FFBA78")
        let alarmStop = pick("#D9413C", "#CF403D")
        let stageColors: [HoyiColorHex] = [
            flow,
            pressure,
            pick("#A46500", "#F2C16D"),
            pick("#7941A5", "#C7A3EB"),
        ]

        return HoyiThemeTokens(
            appearance: appearance,
            page: studio ? pick("#F2F2EF", "#000000") : pick("#F9FAF9", "#11191A"),
            surface: studio ? pick("#FFFFFF", "#161618") : pick("#FFFFFF", "#1B2526"),
            card: studio ? pick("#FFFFFF", "#1E1E21") : pick("#FFFFFF", "#1B2631"),
            ink: ink,
            muted: studio ? pick("#66666B", "#9A9AA0") : pick("#657183", "#A9B9B8"),
            border: studio ? pick("#E4E4E0", "#2A2A2E") : pick("#DDE3E7", "#3B4B4C"),
            disabled: studio ? pick("#EAEAE6", "#1C1C1F") : pick("#ECEFF1", "#263234"),
            onDisabled: studio ? pick("#9C9CA2", "#5A5A60") : pick("#8A95A3", "#7D908F"),
            primary: primary,
            onPrimary: onPrimary,
            accent: accent,
            onAccent: onAccent,
            selected: selected,
            homePage: studio ? pick("#F2F2EF", "#000000") : pick("#FAFCFA", "#11191A"),
            homeAccent: studio ? accent : brandHomeAccent,
            homePrimary: studio ? primary : brandHomePrimary,
            homeSelected: studio ? selected : brandHomeSelected,
            homePresetText: studio ? ink : brandHomePresetText,
            homeDialInk: pick("#151A17", "#EDF3F2"),
            homeDialBorder: pick("#EDF0EE", "#3B4B4C"),
            homeDialTrack: pick("#E2E6E3", "#3B4B4C"),
            homeDialProgress: brandHomeDialProgress,
            switchOn: brandSwitchOn,
            switchOff: pick("#CDD3D1", "#485354"),
            pressure: pressure,
            flow: flow,
            waterFlow: waterFlow,
            leverOpening: leverOpening,
            warmGold: warmGold,
            temperature: temperature,
            weight: weight,
            alarm: alarmStop,
            stop: alarmStop,
            water: pick("#28916B", "#70D9AB"),
            coffee: pick("#874FB1", "#D4A3F8"),
            success: pick("#0B9D70", "#39D4A0"),
            warningSurface: pick("#FFF5E8", "#342A1D"),
            warningBorder: pick("#EDC58E", "#80643D"),
            preheatAmber: pick("#E58517", "#F5A63A"),
            stageColors: stageColors
        )
    }
}
