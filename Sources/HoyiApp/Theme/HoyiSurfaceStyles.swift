import HoyiData
import HoyiPresentation
import SwiftUI

// MARK: - Motion & Haptics Policy

/// Frequency-gated motion tokens aligned with Apple HIG:
/// - High-frequency switches (root tabs, toggles): zero spring/slide animation.
/// - Mid-frequency press/selection: crisp ease-out (`<= 150ms`, never ease-in).
/// - Low-frequency sheets/disclosures: damped spring.
enum HoyiMotion {
    static let isDisabledForUITests: Bool =
        ProcessInfo.processInfo.arguments.contains("-UITEST_DISABLE_ANIMATIONS")

    static var microPress: Animation? {
        isDisabledForUITests ? nil : .timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.12)
    }

    static var quickFade: Animation? {
        isDisabledForUITests ? nil : .easeOut(duration: 0.14)
    }

    static var sheetSpring: Animation? {
        isDisabledForUITests ? nil : .spring(duration: 0.32, bounce: 0.15)
    }
}

/// Graded tactile feedback roles. Bind ONLY to explicit user-action triggers
/// (never to 10Hz telemetry streams or continuous scroll offsets).
enum HoyiHapticKind: Equatable, Sendable {
    case selection
    case softImpact
    case mediumImpact
    case heavyImpact
    case success
    case warning
    case error

    var sensoryFeedback: SensoryFeedback {
        switch self {
        case .selection:
            return .selection
        case .softImpact:
            return .impact(flexibility: .soft, intensity: 0.7)
        case .mediumImpact:
            return .impact(weight: .medium, intensity: 0.85)
        case .heavyImpact:
            return .impact(weight: .heavy, intensity: 1.0)
        case .success:
            return .success
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }
}

/// Device-local global haptics preference (strictly non-backup; excluded from 23-group `AppBackupSpec`).
enum HoyiHapticsPreference {
    static let storageKey = "openhoyi_haptics_enabled"

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: storageKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: storageKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: storageKey)
        }
    }
}

private struct HoyiHapticModifier<Trigger: Equatable>: ViewModifier {
    let kind: HoyiHapticKind
    let trigger: Trigger

    @AppStorage(HoyiHapticsPreference.storageKey)
    private var hapticsEnabled: Bool = true

    func body(content: Content) -> some View {
        let enabled = hapticsEnabled
        content.sensoryFeedback(kind.sensoryFeedback, trigger: trigger) { _, _ in
            enabled
        }
    }
}

// MARK: - Hairline Divider

/// Display-pixel hairline separator (`1 / displayScale`) replacing harsh `1pt` bars.
struct HoyiHairlineDivider: View {
    var axis: Axis = .horizontal
    var insetLeading: CGFloat = 0
    var insetTrailing: CGFloat = 0
    var colorOverride: Color? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    private var thickness: CGFloat {
        1.0 / max(displayScale, 1.0)
    }

    var body: some View {
        let color = colorOverride ?? theme.hairlineColor
        switch axis {
        case .horizontal:
            Rectangle()
                .fill(color)
                .frame(height: thickness)
                .padding(.leading, insetLeading)
                .padding(.trailing, insetTrailing)
        case .vertical:
            Rectangle()
                .fill(color)
                .frame(width: thickness)
                .padding(.top, insetLeading)
                .padding(.bottom, insetTrailing)
        }
    }
}

// MARK: - 3-Tier Tonal Surfaces & Continuous Concentric Corners

enum HoyiSurfaceLevel: Equatable, Sendable {
    /// Level 1 standard elevated card (`16pt` continuous, soft light shadow / subtle dark rim).
    case card
    /// Level 1 inset-grouped section container (`18pt` continuous).
    case groupedSection
    /// Level 2 nested tile / metric cell (`12pt` continuous, strictly zero border).
    case innerCell
    /// Level 2 editable text input well (`12pt` continuous, ultra-subtle `0.5pt` focus-aiding rim).
    case inputField
    /// Highlighted selectable row or card (`16pt` continuous, tinted fill + crisp primary rim).
    case selectedCard
    /// High-contrast opaque warning card (`16pt` continuous, `1.25pt` semantic warning border).
    case semanticWarning
    /// High-contrast opaque blocking alarm card (`16pt` continuous, `1.25pt` semantic alarm border).
    case semanticAlarm
}

private struct HoyiSurfaceModifier: ViewModifier {
    let level: HoyiSurfaceLevel
    let cornerRadiusOverride: CGFloat?
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme

    private var effectiveRadius: CGFloat {
        if let cornerRadiusOverride {
            return cornerRadiusOverride
        }
        switch level {
        case .card, .selectedCard, .semanticWarning, .semanticAlarm:
            return theme.cardRadius
        case .groupedSection:
            return theme.groupedCardRadius
        case .innerCell, .inputField:
            return theme.innerCellRadius
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
        switch level {
        case .card, .groupedSection:
            let fill = photoWallpaper ? theme.surface.opacity(0.95) : theme.surface
            let border = photoWallpaper ? theme.border.opacity(0.55) : theme.cardBorderStroke
            content
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(border, lineWidth: 0.5))
                .shadow(
                    color: photoWallpaper ? .clear : theme.cardShadowColor,
                    radius: 8,
                    x: 0,
                    y: 2
                )
        case .innerCell:
            let fill = photoWallpaper ? theme.page.opacity(0.92) : theme.innerCellFill
            content
                .background(shape.fill(fill))
        case .inputField:
            let fill = photoWallpaper ? theme.surface.opacity(0.94) : theme.innerCellFill
            content
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(theme.inputBorderStroke, lineWidth: 0.5))
        case .selectedCard:
            let fill = photoWallpaper ? theme.selected.opacity(0.96) : theme.selected
            content
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(theme.primary.opacity(0.75), lineWidth: 1.25))
        case .semanticWarning:
            content
                .background(shape.fill(theme.warningSurface))
                .overlay(shape.strokeBorder(theme.warningBorder, lineWidth: 1.25))
        case .semanticAlarm:
            content
                .background(
                    ZStack {
                        shape.fill(theme.surface)
                        shape.fill(theme.alarm.opacity(theme.isDark ? 0.20 : 0.10))
                    }
                )
                .overlay(shape.strokeBorder(theme.alarm, lineWidth: 1.25))
        }
    }
}

// MARK: - Translucent Chrome Material (with Reduce Transparency Fallback)

enum HoyiChromeBackdropMode: Equatable, Sendable {
    case solid
    case subtleBackdrop
    case photoWallpaper
}

private struct HoyiChromeMaterialModifier: ViewModifier {
    let mode: HoyiChromeBackdropMode
    let edges: Edge.Set

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            backdropLayer
                .ignoresSafeArea(edges: edges)
        }
    }

    @ViewBuilder
    private var backdropLayer: some View {
        if reduceTransparency {
            theme.surface
        } else {
            switch mode {
            case .photoWallpaper:
                ZStack {
                    theme.page.opacity(PageBackgroundConfig.photoScrimAlpha)
                    Rectangle().fill(.ultraThinMaterial)
                    theme.surface.opacity(0.84)
                }
            case .subtleBackdrop:
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    theme.surface.opacity(theme.isDark ? 0.48 : 0.50)
                }
            case .solid:
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    theme.surface.opacity(theme.isDark ? 0.55 : 0.62)
                }
            }
        }
    }
}

// MARK: - Readable Centered Column (iPad Portrait Single-Column Guard)

private struct HoyiReadableContentWidthModifier: ViewModifier {
    let maxWidth: CGFloat
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .frame(maxWidth: maxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
        } else {
            content
        }
    }
}

// MARK: - Semantic Button Styles

enum HoyiButtonShape: Equatable, Sendable {
    case rounded(CGFloat? = nil)
    case capsule
    case circle
}

enum HoyiButtonVariant: Equatable, Sendable {
    /// Solid `theme.primary` fill with `theme.onPrimary` label.
    case primary
    /// Soft `theme.selected` tonal fill with `theme.ink` label (zero wireframe border).
    case tinted
    /// Level 2 tonal fill (`theme.innerCellFill`) with `theme.ink` label (zero wireframe border).
    case subtle
    /// Semantic danger action (`prominent: true` = filled `theme.stop` for emergency stop;
    /// `prominent: false` = soft red-tinted surface for delete/revert/clear).
    case destructive(prominent: Bool = false)
    /// List row selection style: background highlight only, NEVER scales (avoids Squish Reflex).
    case row(cornerRadius: CGFloat? = nil)
    /// Transparent press wrapper for custom-faced buttons (tab chrome, pills, circular dial steppers).
    case chrome(scaleOnPress: Bool = true)
}

/// Role-based SwiftUI button style replacing unstyled `.buttonStyle(.plain)` across the app.
/// Uses an inner `View` struct so `@Environment(\.accessibilityReduceMotion)`, `@Environment(\.hoyiTheme)`,
/// and `@Environment(\.isEnabled)` resolve reactively.
struct HoyiButtonStyle: ButtonStyle {
    let variant: HoyiButtonVariant
    let shape: HoyiButtonShape

    init(_ variant: HoyiButtonVariant, shape: HoyiButtonShape = .rounded()) {
        self.variant = variant
        self.shape = shape
    }

    func makeBody(configuration: Configuration) -> some View {
        HoyiStyledButtonBody(
            configuration: configuration,
            variant: variant,
            shape: shape
        )
    }

    private struct HoyiStyledButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let variant: HoyiButtonVariant
        let shape: HoyiButtonShape

        @Environment(\.hoyiTheme) private var theme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        private var pressed: Bool {
            configuration.isPressed && isEnabled
        }

        private var cornerRadius: CGFloat {
            switch shape {
            case .rounded(let explicit):
                return explicit ?? theme.controlRadius
            case .capsule, .circle:
                return theme.controlRadius
            }
        }

        private var pressScale: CGFloat {
            guard pressed, !reduceMotion else { return 1.0 }
            switch variant {
            case .row:
                return 1.0
            case .chrome(let scaleOnPress):
                return scaleOnPress ? 0.965 : 1.0
            case .primary, .tinted, .subtle, .destructive:
                return 0.975
            }
        }

        var body: some View {
            switch variant {
            case .primary:
                let fill = isEnabled ? theme.primary : theme.disabled
                let foreground = isEnabled ? theme.onPrimary : theme.onDisabled
                styledSurface(fill: fill, foreground: foreground)
                    .opacity(pressed ? 0.88 : 1.0)
                    .scaleEffect(pressScale)
                    .animation(HoyiMotion.microPress, value: pressed)

            case .tinted:
                let fill = isEnabled ? theme.selected : theme.disabled
                let foreground = isEnabled ? theme.ink : theme.onDisabled
                styledSurface(fill: fill, foreground: foreground)
                    .opacity(pressed ? 0.82 : 1.0)
                    .scaleEffect(pressScale)
                    .animation(HoyiMotion.microPress, value: pressed)

            case .subtle:
                let fill = isEnabled ? theme.innerCellFill : theme.disabled
                let foreground = isEnabled ? theme.ink : theme.onDisabled
                styledSurface(fill: fill, foreground: foreground)
                    .opacity(pressed ? 0.80 : 1.0)
                    .scaleEffect(pressScale)
                    .animation(HoyiMotion.microPress, value: pressed)

            case .destructive(let prominent):
                let fill: Color = {
                    if !isEnabled { return theme.disabled }
                    return prominent ? theme.stop : theme.destructiveTintedFill
                }()
                let foreground: Color = {
                    if !isEnabled { return theme.onDisabled }
                    return prominent ? .white : theme.alarm
                }()
                styledSurface(fill: fill, foreground: foreground)
                    .opacity(pressed ? 0.86 : 1.0)
                    .scaleEffect(pressScale)
                    .animation(HoyiMotion.microPress, value: pressed)

            case .row(let rowCornerRadius):
                let radius = rowCornerRadius ?? theme.cardRadius
                configuration.label
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(pressed ? theme.rowPressHighlight : .clear)
                            .allowsHitTesting(false)
                    )
                    .animation(HoyiMotion.microPress, value: pressed)

            case .chrome:
                configuration.label
                    .opacity(pressed ? 0.78 : 1.0)
                    .scaleEffect(pressScale)
                    .animation(HoyiMotion.microPress, value: pressed)
            }
        }

        @ViewBuilder
        private func styledSurface(fill: Color, foreground: Color) -> some View {
            switch shape {
            case .rounded:
                let rect = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                configuration.label
                    .foregroundStyle(foreground)
                    .background(rect.fill(fill))
                    .contentShape(rect)
            case .capsule:
                let capsule = Capsule(style: .continuous)
                configuration.label
                    .foregroundStyle(foreground)
                    .background(capsule.fill(fill))
                    .contentShape(capsule)
            case .circle:
                configuration.label
                    .foregroundStyle(foreground)
                    .background(Circle().fill(fill))
                    .contentShape(Circle())
            }
        }
    }
}

extension ButtonStyle where Self == HoyiButtonStyle {
    static var hoyiPrimary: HoyiButtonStyle { HoyiButtonStyle(.primary) }
    static var hoyiTinted: HoyiButtonStyle { HoyiButtonStyle(.tinted) }
    static var hoyiSubtle: HoyiButtonStyle { HoyiButtonStyle(.subtle) }
    static var hoyiRow: HoyiButtonStyle { HoyiButtonStyle(.row()) }
    static var hoyiChrome: HoyiButtonStyle { HoyiButtonStyle(.chrome()) }

    static func hoyiPrimary(shape: HoyiButtonShape = .rounded()) -> HoyiButtonStyle {
        HoyiButtonStyle(.primary, shape: shape)
    }

    static func hoyiTinted(shape: HoyiButtonShape = .rounded()) -> HoyiButtonStyle {
        HoyiButtonStyle(.tinted, shape: shape)
    }

    static func hoyiSubtle(shape: HoyiButtonShape = .rounded()) -> HoyiButtonStyle {
        HoyiButtonStyle(.subtle, shape: shape)
    }

    static func hoyiDestructive(
        prominent: Bool = false,
        shape: HoyiButtonShape = .rounded()
    ) -> HoyiButtonStyle {
        HoyiButtonStyle(.destructive(prominent: prominent), shape: shape)
    }

    static func hoyiRow(cornerRadius: CGFloat? = nil) -> HoyiButtonStyle {
        HoyiButtonStyle(.row(cornerRadius: cornerRadius))
    }

    static func hoyiChrome(scaleOnPress: Bool = true) -> HoyiButtonStyle {
        HoyiButtonStyle(.chrome(scaleOnPress: scaleOnPress))
    }
}

// MARK: - Inset-Grouped Section, Row & Footer Helpers

/// iOS inset-grouped section container with an external muted header, continuous `18pt`
/// Level 1 surface, and optional external footer note.
/// Stores type-erased static section content to prevent nested SwiftUI generic type explosion
/// from overflowing the 1 MB main-thread stack on real iOS/iPadOS hardware.
struct HoyiGroupedSection: View {
    let title: String?
    let footer: String?
    let photoWallpaper: Bool
    let contentPadding: CGFloat
    let spacing: CGFloat
    let titleAccessibilityIdentifier: String?
    private let content: AnyView

    @Environment(\.hoyiTheme) private var theme

    init<Content: View>(
        title: String? = nil,
        footer: String? = nil,
        photoWallpaper: Bool = false,
        contentPadding: CGFloat = CGFloat(HoyiDesignMetrics.cardPaddingPt),
        spacing: CGFloat = CGFloat(HoyiDesignMetrics.compactGroupGapPt),
        titleAccessibilityIdentifier: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.photoWallpaper = photoWallpaper
        self.contentPadding = contentPadding
        self.spacing = spacing
        self.titleAccessibilityIdentifier = titleAccessibilityIdentifier
        self.content = AnyView(content())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title, !title.isEmpty {
                let header = Text(title)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .padding(.horizontal, 12)
                if let titleAccessibilityIdentifier {
                    header.accessibilityIdentifier(titleAccessibilityIdentifier)
                } else {
                    header
                }
            }

            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .padding(contentPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.groupedSection, photoWallpaper: photoWallpaper)

            if let footer, !footer.isEmpty {
                HoyiInlineFooterNote(text: footer)
                    .padding(.horizontal, 12)
            }
        }
    }
}

/// Native iOS grouped settings/form row with optional SF Symbol badge, title/subtitle stack,
/// and trailing accessory slot while enforcing the `>= 48pt` minimum hit height.
struct HoyiGroupedRow: View {
    let title: String
    let subtitle: String?
    let systemImage: String?
    let iconTint: Color?
    private let trailing: AnyView

    @Environment(\.hoyiTheme) private var theme

    init<Trailing: View>(
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        iconTint: Color? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.trailing = AnyView(trailing())
    }

    var body: some View {
        HStack(spacing: 12) {
            if let systemImage {
                if let iconTint {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(iconTint)
                        )
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .frame(width: 24, alignment: .center)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            trailing
        }
        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
    }
}

/// Concise iOS-style inline footer or helper note replacing bordered notice boxes.
struct HoyiInlineFooterNote: View {
    let text: String
    var warning: Bool = false

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
            }
            Text(text)
                .hoyiTypography(.caption)
                .foregroundStyle(warning ? theme.ink : theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - View Extensions

extension View {
    func hoyiSurface(
        _ level: HoyiSurfaceLevel,
        cornerRadius: CGFloat? = nil,
        photoWallpaper: Bool = false
    ) -> some View {
        modifier(HoyiSurfaceModifier(
            level: level,
            cornerRadiusOverride: cornerRadius,
            photoWallpaper: photoWallpaper
        ))
    }

    func hoyiChromeMaterial(
        mode: HoyiChromeBackdropMode,
        edges: Edge.Set = []
    ) -> some View {
        modifier(HoyiChromeMaterialModifier(mode: mode, edges: edges))
    }

    func hoyiChromeMaterial(
        photoWallpaper: Bool,
        backdropActive: Bool = false,
        edges: Edge.Set = []
    ) -> some View {
        let mode: HoyiChromeBackdropMode = photoWallpaper
            ? .photoWallpaper
            : (backdropActive ? .subtleBackdrop : .solid)
        return modifier(HoyiChromeMaterialModifier(mode: mode, edges: edges))
    }

    func hoyiReadableContentWidth(
        _ maxWidth: CGFloat = CGFloat(HoyiDesignMetrics.readableColumnMaxWidthPt),
        enabled: Bool
    ) -> some View {
        modifier(HoyiReadableContentWidthModifier(maxWidth: maxWidth, enabled: enabled))
    }

    func hoyiHaptic<T: Equatable>(_ kind: HoyiHapticKind, trigger: T) -> some View {
        modifier(HoyiHapticModifier(kind: kind, trigger: trigger))
    }

    /// Breaks deep SwiftUI `ModifiedContent`/`TupleView` generic type trees at static structural
    /// boundaries (panes, sections, sheets) so `swift_getTypeByMangledName` stays safely within
    /// real-device iOS 1 MB main-thread stack budgets. Apply only to static, non-iterated containers.
    @MainActor
    func hoyiTypeBoundary() -> AnyView {
        AnyView(self)
    }
}
