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
    private static var cachedChineseBaseDescriptor: CTFontDescriptor?

    @MainActor
    private static func resolveChineseBaseDescriptor() -> CTFontDescriptor? {
        if let cached = cachedChineseBaseDescriptor {
            return cached
        }
        guard let url = Bundle.main.url(
            forResource: HoyiFontPolicy.fontResourceName,
            withExtension: HoyiFontPolicy.fontResourceExtension
        ),
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
        let first = descriptors.first else {
            return nil
        }
        // Build a clean base descriptor from PostScript name to avoid carrying over
        // the first named instance's variation metadata.
        let clean: CTFontDescriptor
        if let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String {
            clean = CTFontDescriptorCreateWithNameAndSize(name as CFString, 0)
        } else {
            clean = first
        }
        cachedChineseBaseDescriptor = clean
        return clean
    }

    @MainActor
    static func uiFont(size: Double, weight: Int, language: AppLanguage) -> UIFont {
        let safeWeight = HoyiFontPolicy.validatedWeight(weight) ?? 400
        let cgSize = CGFloat(size)

        if language == .chinese, let baseDescriptor = resolveChineseBaseDescriptor() {
            let variedDescriptor = CTFontDescriptorCreateCopyWithVariation(
                baseDescriptor,
                NSNumber(value: weightAxisRawTag) as CFNumber,
                CGFloat(safeWeight)
            )
            let ctFont = CTFontCreateWithFontDescriptor(variedDescriptor, cgSize, nil)
            return ctFont as UIFont
        }

        let uiWeight: UIFont.Weight
        switch safeWeight {
        case 300: uiWeight = .light
        case 500, 550: uiWeight = .medium
        case 700: uiWeight = .bold
        default: uiWeight = .regular
        }
        return UIFont.systemFont(ofSize: cgSize, weight: uiWeight)
    }

    @MainActor
    static func font(size: Double, weight: Int, language: AppLanguage) -> Font {
        Font(uiFont(size: size, weight: weight, language: language))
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
        #if canImport(UIKit)
        let resolvedFont = HoyiTypography.uiFont(size: scaledSize, weight: effectiveWeight, language: language)
        let extraLineSpacing = max(0, scaledLine - Double(resolvedFont.lineHeight))
        content
            .font(Font(resolvedFont))
            .lineSpacing(CGFloat(extraLineSpacing))
        #else
        content
            .font(HoyiTypography.font(size: scaledSize, weight: effectiveWeight, language: language))
            .lineSpacing(0)
        #endif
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
