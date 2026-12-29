import HoyiData
import HoyiPresentation
import SwiftUI

extension HoyiColorHex {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

/// Resolved SwiftUI color system backed by pure `HoyiPresentation.HoyiThemeTokens`.
struct HoyiTheme: Equatable, Sendable {
    let appearance: AppAppearance
    let tokens: HoyiThemeTokens

    init(appearance: AppAppearance = AppAppearance()) {
        self.appearance = appearance
        self.tokens = HoyiThemeTokens.resolve(appearance)
    }

    var isStudio: Bool { appearance.interfaceStyle == .studio }
    var isDark: Bool { appearance.dark }

    // Surfaces & neutrals
    var page: Color { tokens.page.color }
    var surface: Color { tokens.surface.color }
    var card: Color { tokens.card.color }
    var ink: Color { tokens.ink.color }
    var muted: Color { tokens.muted.color }
    var border: Color { tokens.border.color }
    var disabled: Color { tokens.disabled.color }
    var onDisabled: Color { tokens.onDisabled.color }

    // Brand / interactive roles
    var primary: Color { tokens.primary.color }
    var onPrimary: Color { tokens.onPrimary.color }
    var accent: Color { tokens.accent.color }
    var onAccent: Color { tokens.onAccent.color }
    var selected: Color { tokens.selected.color }
    var homePage: Color { tokens.homePage.color }
    var homeAccent: Color { tokens.homeAccent.color }
    var homePrimary: Color { tokens.homePrimary.color }
    var homeSelected: Color { tokens.homeSelected.color }
    var homePresetText: Color { tokens.homePresetText.color }
    var homeDialInk: Color { tokens.homeDialInk.color }
    var homeDialBorder: Color { tokens.homeDialBorder.color }
    var homeDialTrack: Color { tokens.homeDialTrack.color }
    var homeDialProgress: Color { tokens.homeDialProgress.color }
    var switchOn: Color { tokens.switchOn.color }
    var switchOff: Color { tokens.switchOff.color }

    // Locked immutable semantic colors
    var pressure: Color { tokens.pressure.color }
    var flow: Color { tokens.flow.color }
    var temperature: Color { tokens.temperature.color }
    var weight: Color { tokens.weight.color }
    var alarm: Color { tokens.alarm.color }
    var stop: Color { tokens.stop.color }
    var water: Color { tokens.water.color }
    var coffee: Color { tokens.coffee.color }
    var success: Color { tokens.success.color }
    var warningSurface: Color { tokens.warningSurface.color }
    var warningBorder: Color { tokens.warningBorder.color }
    var preheatAmber: Color { tokens.preheatAmber.color }
    var stageColors: [Color] { tokens.stageColors.map(\.color) }

    var controlRadius: CGFloat {
        CGFloat(isStudio ? HoyiDesignMetrics.studioControlRadiusPt : HoyiDesignMetrics.controlRadiusPt)
    }

    var cardRadius: CGFloat { CGFloat(HoyiDesignMetrics.cardRadiusPt) }
    var groupedCardRadius: CGFloat { CGFloat(HoyiDesignMetrics.groupedCardRadiusPt) }
    var innerCellRadius: CGFloat { CGFloat(HoyiDesignMetrics.innerCellRadiusPt) }
    var primaryActionRadius: CGFloat { CGFloat(HoyiDesignMetrics.primaryActionRadiusPt) }

    // Derived native iOS / iPadOS tonal surface & separator roles
    var innerCellFill: Color {
        isDark ? Color.white.opacity(0.06) : page
    }

    var hairlineColor: Color {
        border.opacity(isDark ? 0.85 : 0.65)
    }

    var cardBorderStroke: Color {
        isDark ? Color.white.opacity(0.08) : border.opacity(0.45)
    }

    var inputBorderStroke: Color {
        isDark ? Color.white.opacity(0.12) : border.opacity(0.55)
    }

    var cardShadowColor: Color {
        isDark ? .clear : Color.black.opacity(0.045)
    }

    var rowPressHighlight: Color {
        ink.opacity(isDark ? 0.08 : 0.05)
    }

    var destructiveTintedFill: Color {
        alarm.opacity(isDark ? 0.22 : 0.11)
    }
}

/// Runtime bilingual lookup supporting instant `zh-Hans` / `en` switching independent of iOS
/// system language. Checks cached `<lang>.lproj/Localizable.strings` first, falls back to
/// compiled binary `.loctable` catalogs via `LocalizedStringResource` (Xcode 16+), and finally
/// falls back to raw `Localizable.xcstrings` JSON if bundled.
struct HoyiStrings: Sendable {
    let language: AppLanguage
    private let locale: Locale
    private let bundleURL: URL
    private let lprojBundle: Bundle?
    private let xcstringsCatalog: HoyiLocalizationCatalog?

    static func make(language: AppLanguage, bundle: Bundle = .main) -> HoyiStrings {
        let lprojPath = bundle.path(forResource: language.rawValue, ofType: "lproj")
            ?? (language == .chinese ? bundle.path(forResource: "zh-Hans", ofType: "lproj") : nil)
        let cachedLprojBundle = lprojPath.flatMap(Bundle.init(path:))
        let catalog: HoyiLocalizationCatalog?
        if cachedLprojBundle == nil,
           let xcstringsURL = bundle.url(forResource: "Localizable", withExtension: "xcstrings") {
            catalog = try? HoyiLocalizationCatalog.load(xcstringsURL: xcstringsURL)
        } else {
            catalog = nil
        }
        return HoyiStrings(
            language: language,
            locale: Locale(identifier: language.rawValue),
            bundleURL: bundle.bundleURL,
            lprojBundle: cachedLprojBundle,
            xcstringsCatalog: catalog
        )
    }

    func callAsFunction(_ key: String, fallback: String? = nil) -> String {
        let missingSentinel = "\u{001E}__MISSING__\u{001E}"
        if let lprojBundle {
            let resolved = lprojBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if resolved != missingSentinel {
                return resolved
            }
        }
        if #available(iOS 16, macOS 13, *) {
            let resource = LocalizedStringResource(
                String.LocalizationValue(key),
                table: "Localizable",
                locale: locale,
                bundle: .atURL(bundleURL)
            )
            let resolved = String(localized: resource)
            if resolved != key {
                return resolved
            }
        }
        if let catalog = xcstringsCatalog {
            return catalog.string(forKey: key, language: language, fallback: fallback)
        }
        return fallback ?? key
    }

    func format(_ key: String, _ arguments: CVarArg...) -> String {
        let pattern = self(key)
        return HoyiStringFormatter.format(pattern, language: language, arguments: arguments)
    }

    func bi(_ zh: String, _ en: String) -> String {
        language == .chinese ? zh : en
    }
}

private struct HoyiThemeKey: EnvironmentKey {
    static let defaultValue = HoyiTheme()
}

private struct HoyiStringsKey: EnvironmentKey {
    static let defaultValue = HoyiStrings.make(language: .chinese)
}

private struct HoyiLanguageKey: EnvironmentKey {
    static let defaultValue: AppLanguage = .chinese
}

extension EnvironmentValues {
    var hoyiTheme: HoyiTheme {
        get { self[HoyiThemeKey.self] }
        set { self[HoyiThemeKey.self] = newValue }
    }

    var hoyiStrings: HoyiStrings {
        get { self[HoyiStringsKey.self] }
        set { self[HoyiStringsKey.self] = newValue }
    }

    var hoyiLanguage: AppLanguage {
        get { self[HoyiLanguageKey.self] }
        set { self[HoyiLanguageKey.self] = newValue }
    }
}
