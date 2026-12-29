import CoreText
import HoyiData
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private struct HoyiFontSizeKey: EnvironmentKey {
    static let defaultValue: AppFontSize = .medium
}

private struct HoyiFontScaleKey: EnvironmentKey {
    static let defaultValue: Double = HoyiFontPolicy.scale(for: .medium)
}

extension EnvironmentValues {
    var hoyiFontSize: AppFontSize {
        get { self[HoyiFontSizeKey.self] }
        set { self[HoyiFontSizeKey.self] = newValue }
    }

    var hoyiFontScale: Double {
        get { self[HoyiFontScaleKey.self] }
        set { self[HoyiFontScaleKey.self] = newValue }
    }
}

/// Resolves allowed Noto Sans SC variable weights (`300/400/500/550/700`) for Chinese UI text
/// while keeping native system sans-serif for English, mirroring upstream `TaskTypography.kt`.
enum HoyiTypography {
    private static let weightAxisRawTag: Int32 = 0x77676874 // 'wght'

    #if canImport(UIKit)
    @MainActor
    private static var cachedChinesePostScriptName: String?

    @MainActor
    private static func resolveChinesePostScriptName() -> String? {
        if let cached = cachedChinesePostScriptName {
            return cached
        }
        guard let url = Bundle.main.url(
            forResource: HoyiFontPolicy.fontResourceName,
            withExtension: HoyiFontPolicy.fontResourceExtension
        ),
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
        let first = descriptors.first,
        let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else {
            return nil
        }
        cachedChinesePostScriptName = name
        return name
    }

    @MainActor
    static func font(size: Double, weight: Int, language: AppLanguage) -> Font {
        let safeWeight = HoyiFontPolicy.validatedWeight(weight) ?? 400
        let cgSize = CGFloat(size)

        if language == .chinese, let postScriptName = resolveChinesePostScriptName() {
            let baseDescriptor = UIFontDescriptor(fontAttributes: [
                .name: postScriptName,
                UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [
                    NSNumber(value: weightAxisRawTag): Double(safeWeight),
                ],
            ])
            let uiFont = UIFont(descriptor: baseDescriptor, size: cgSize)
            return Font(uiFont)
        }

        let swiftWeight: Font.Weight
        switch safeWeight {
        case 300: swiftWeight = .light
        case 500, 550: swiftWeight = .medium
        case 700: swiftWeight = .bold
        default: swiftWeight = .regular
        }
        return .system(size: cgSize, weight: swiftWeight)
    }
    #else
    @MainActor
    static func font(size: Double, weight: Int, language: AppLanguage) -> Font {
        let safeWeight = HoyiFontPolicy.validatedWeight(weight) ?? 400
        let swiftWeight: Font.Weight
        switch safeWeight {
        case 300: swiftWeight = .light
        case 500, 550: swiftWeight = .medium
        case 700: swiftWeight = .bold
        default: swiftWeight = .regular
        }
        return .system(size: CGFloat(size), weight: swiftWeight)
    }
    #endif
}

private struct HoyiTypographyModifier: ViewModifier {
    let role: HoyiTextRole
    let weightOverride: Int?

    @Environment(\.hoyiFontScale) private var fontScale
    @Environment(\.hoyiLanguage) private var language

    func body(content: Content) -> some View {
        let spec = role.spec
        let effectiveWeight = weightOverride.flatMap { HoyiFontPolicy.validatedWeight($0) } ?? spec.weight
        let scaledSize = HoyiFontPolicy.scaledPointSize(base: spec.sizePt, scale: fontScale)
        let scaledLine = HoyiFontPolicy.scaledPointSize(base: spec.lineHeightPt, scale: fontScale)
        let extraLineSpacing = max(0, scaledLine - scaledSize)
        content
            .font(HoyiTypography.font(size: scaledSize, weight: effectiveWeight, language: language))
            .lineSpacing(CGFloat(extraLineSpacing))
    }
}

private struct HoyiFontRootModifier: ViewModifier {
    let size: AppFontSize

    func body(content: Content) -> some View {
        content
            .environment(\.hoyiFontSize, size)
            .environment(\.hoyiFontScale, HoyiFontPolicy.scale(for: size))
            // Lock system Dynamic Type so iOS accessibility scale never compounds with app scale.
            .dynamicTypeSize(.medium)
    }
}

extension View {
    func hoyiTypography(_ role: HoyiTextRole, weightOverride: Int? = nil) -> some View {
        modifier(HoyiTypographyModifier(role: role, weightOverride: weightOverride))
    }

    func hoyiFontRoot(size: AppFontSize) -> some View {
        modifier(HoyiFontRootModifier(size: size))
    }

    /// Enforces minimum 48×48pt accessible touch target.
    func hoyiTouchTarget(
        minWidth: CGFloat = CGFloat(HoyiFontPolicy.minTouchTargetPt),
        minHeight: CGFloat = CGFloat(HoyiFontPolicy.minTouchTargetPt)
    ) -> some View {
        frame(minWidth: minWidth, minHeight: minHeight)
            .contentShape(Rectangle())
    }

    /// Enforces minimum 48×56pt primary action touch target.
    func hoyiPrimaryTouchTarget() -> some View {
        hoyiTouchTarget(
            minWidth: CGFloat(HoyiFontPolicy.minTouchTargetPt),
            minHeight: CGFloat(HoyiFontPolicy.primaryTouchTargetPt)
        )
    }
}
