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

private struct HoyiIsPortraitKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct HoyiIsNarrowKey: EnvironmentKey {
    static let defaultValue: Bool = false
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

    var hoyiIsPortrait: Bool {
        get { self[HoyiIsPortraitKey.self] }
        set { self[HoyiIsPortraitKey.self] = newValue }
    }

    var hoyiIsNarrow: Bool {
        get { self[HoyiIsNarrowKey.self] }
        set { self[HoyiIsNarrowKey.self] = newValue }
    }
}

/// Resolves native Apple system typography (`PingFang SC` for Simplified Chinese, `SF Pro` for
/// Latin, and `SF Pro Rounded` when `rounded: true`) using the validated logical weight whitelist
/// (`300/400/500/550/700`) mapped to standard Apple named weights.
enum HoyiTypography {
    #if canImport(UIKit)
    private static func uiFontWeight(for logicalWeight: Int) -> UIFont.Weight {
        switch logicalWeight {
        case 300: return .light
        case 400: return .regular
        case 500: return .medium
        case 550: return .semibold
        case 700: return .bold
        default: return .regular
        }
    }

    /// Backward-compatible font factory (also consumed directly by `PosterCardRenderer`).
    @MainActor
    static func uiFont(
        size: Double,
        weight: Int,
        language: AppLanguage,
        rounded: Bool = false
    ) -> UIFont {
        _ = language
        let safeWeight = HoyiFontPolicy.validatedWeight(weight) ?? 400
        let cgSize = CGFloat(size)
        let base = UIFont.systemFont(ofSize: cgSize, weight: uiFontWeight(for: safeWeight))
        guard rounded, let roundedDescriptor = base.fontDescriptor.withDesign(.rounded) else {
            return base
        }
        return UIFont(descriptor: roundedDescriptor, size: cgSize)
    }

    @MainActor
    static func font(
        size: Double,
        weight: Int,
        language: AppLanguage,
        rounded: Bool = false
    ) -> Font {
        Font(uiFont(size: size, weight: weight, language: language, rounded: rounded))
    }
    #else
    private static func swiftUIWeight(for logicalWeight: Int) -> Font.Weight {
        switch logicalWeight {
        case 300: return .light
        case 400: return .regular
        case 500: return .medium
        case 550: return .semibold
        case 700: return .bold
        default: return .regular
        }
    }

    @MainActor
    static func font(
        size: Double,
        weight: Int,
        language: AppLanguage,
        rounded: Bool = false
    ) -> Font {
        _ = language
        let safeWeight = HoyiFontPolicy.validatedWeight(weight) ?? 400
        return .system(
            size: CGFloat(size),
            weight: swiftUIWeight(for: safeWeight),
            design: rounded ? .rounded : .default
        )
    }
    #endif
}

private struct HoyiTypographyModifier: ViewModifier {
    let role: HoyiTextRole
    let weightOverride: Int?
    let rounded: Bool?
    let singleLine: Bool?

    @Environment(\.hoyiFontScale) private var fontScale
    @Environment(\.hoyiLanguage) private var language
    @Environment(\.hoyiIsPortrait) private var isPortrait
    @Environment(\.hoyiIsNarrow) private var isNarrow

    func body(content: Content) -> some View {
        let resolvedSpec = HoyiFontPolicy.resolvePortraitSpec(
            role.spec,
            portrait: isPortrait,
            narrow: isNarrow
        )
        let effectiveWeight = weightOverride.flatMap { HoyiFontPolicy.validatedWeight($0) } ?? resolvedSpec.weight
        let effectiveRounded = rounded ?? role.prefersRoundedDesign
        let isSingleLine = singleLine ?? role.prefersSingleLine
        let scaledSize = HoyiFontPolicy.scaledPointSize(base: resolvedSpec.sizePt, scale: fontScale)
        let scaledLine = HoyiFontPolicy.scaledPointSize(base: resolvedSpec.lineHeightPt, scale: fontScale)
        #if canImport(UIKit)
        let resolvedFont = HoyiTypography.uiFont(
            size: scaledSize,
            weight: effectiveWeight,
            language: language,
            rounded: effectiveRounded
        )
        let extraLineSpacing = isSingleLine ? 0 : max(0, scaledLine - Double(resolvedFont.lineHeight))
        content
            .font(Font(resolvedFont))
            .lineSpacing(CGFloat(extraLineSpacing))
        #else
        content
            .font(HoyiTypography.font(
                size: scaledSize,
                weight: effectiveWeight,
                language: language,
                rounded: effectiveRounded
            ))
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
    func hoyiTypography(
        _ role: HoyiTextRole,
        weightOverride: Int? = nil,
        rounded: Bool? = nil,
        singleLine: Bool? = nil
    ) -> some View {
        modifier(HoyiTypographyModifier(
            role: role,
            weightOverride: weightOverride,
            rounded: rounded,
            singleLine: singleLine
        ))
    }

    /// Applies rounded tabular numeric styling with native iOS 17 numeric transitions for
    /// dials, live telemetry, weights, timers, and KPI statistics.
    func hoyiNumericReadout(
        _ role: HoyiTextRole,
        weightOverride: Int? = nil,
        rounded: Bool = true
    ) -> some View {
        hoyiTypography(role, weightOverride: weightOverride, rounded: rounded, singleLine: true)
            .monospacedDigit()
            .contentTransition(.numericText())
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
