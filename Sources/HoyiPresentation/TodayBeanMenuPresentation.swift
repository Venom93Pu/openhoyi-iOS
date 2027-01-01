import Foundation
import HoyiData

/// Three-state visibility for the front-card grind recommendation row inside Today's Bean Menu.
/// - `.visible`: show the grind row normally and expose it to VoiceOver.
/// - `.invisiblePlaceholder`: reserve the exact row height (opacity 0, accessibility hidden) ONLY on
///   wide horizontal/carousel layouts when at least one visible card has a grind recommendation,
///   keeping all horizontal cards aligned 0pt along their bottom edge.
/// - `.gone`: collapse the row completely (`0pt` height) when `showCardGrind == false`, when on
///   phone portrait vertical lists, or when no visible cards have a grind recommendation.
public enum CardGrindRowVisibility: String, Equatable, Hashable, Sendable {
    case visible
    case invisiblePlaceholder
    case gone

    /// True when the row occupies layout height (either rendered or as an invisible baseline spacer).
    public var reservesLayoutHeight: Bool {
        self != .gone
    }

    /// True when VoiceOver and assistive technologies must ignore this row.
    public var isAccessibilityHidden: Bool {
        self != .visible
    }
}

/// Pure presentation policy for Today's Bean Menu grind rows, source attribution copy,
/// detail Reference Grind card visibility, and frameless Home entry layout metrics (PR #385).
public enum TodayBeanMenuPresentation: Sendable {
    // MARK: - Frameless Home Entry Geometry Constants (PR #385)

    public static let homeEntryVisualHeightPt: Double = 30
    public static let homeEntryMinHitTargetPt: Double = 48
    public static let homeEntryIconSizePt: Double = 17
    public static let homeEntryIconLabelSpacingPt: Double = 5
    public static let homeEntryFontSizePt: Double = 12
    public static let homeEntryFontWeight: Int = 500
    public static let homeEntryHorizontalPaddingPt: Double = 9
    public static let compactLandscapeBadgeTrailingInsetPt: Double = 78
    public static let phonePortraitBadgeTrailingInsetPt: Double = 96

    // MARK: - 3-State Card Grind Row Resolution

    /// Computes whether horizontal/carousel cards should reserve baseline space for the grind row.
    public static func shouldReserveBaselineSpace(
        isWideHorizontalLayout: Bool,
        showCardGrind: Bool,
        anyVisibleCardHasGrind: Bool
    ) -> Bool {
        isWideHorizontalLayout && showCardGrind && anyVisibleCardHasGrind
    }

    /// Low-level 3-state visibility resolver matching upstream `cardGrindRowVisibility`.
    public static func cardGrindRowVisibility(
        showCardGrind: Bool,
        hasGrind: Bool,
        reserveBaselineSpace: Bool
    ) -> CardGrindRowVisibility {
        guard showCardGrind else { return .gone }
        if hasGrind {
            return .visible
        }
        return reserveBaselineSpace ? .invisiblePlaceholder : .gone
    }

    /// Layout-aware 3-state visibility resolver for a single card in the visible Today's Bean Menu set.
    public static func cardGrindRowVisibility(
        showCardGrind: Bool,
        hasGrind: Bool,
        isWideHorizontalLayout: Bool,
        anyVisibleCardHasGrind: Bool
    ) -> CardGrindRowVisibility {
        let reserve = shouldReserveBaselineSpace(
            isWideHorizontalLayout: isWideHorizontalLayout,
            showCardGrind: showCardGrind,
            anyVisibleCardHasGrind: anyVisibleCardHasGrind
        )
        return cardGrindRowVisibility(
            showCardGrind: showCardGrind,
            hasGrind: hasGrind,
            reserveBaselineSpace: reserve
        )
    }

    // MARK: - Detail Reference Grind Card Visibility

    /// The bean detail sheet's Reference Grind card always follows data availability and is never
    /// hidden by the front-card `showCardGrind` display toggle.
    public static func shouldShowDetailReferenceGrindCard(
        recommendation: BeanGrindRecommendation?,
        latestNextAdjustment: String?
    ) -> Bool {
        if recommendation != nil {
            return true
        }
        guard let latestNextAdjustment else { return false }
        return !latestNextAdjustment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Bilingual Attribution & Copy Helpers

    /// Human-friendly bilingual source attribution for `BeanGrindRecommendation.Source`:
    /// - `.frequent(n)` -> `近期常用 · N次` / `Often used · Nx`
    /// - `.satisfied` -> `近期满意` / `Liked recently`
    /// - `.recent` -> `上次记录` / `Last shot`
    /// - `.initialReference` -> `参考刻度` / `Reference`
    public static func sourceAttribution(
        for source: BeanGrindRecommendation.Source,
        language: AppLanguage
    ) -> String {
        switch source {
        case .frequent(let count):
            return HoyiV010Strings.format("grind_source_frequent", language: language, count)
        case .satisfied:
            return HoyiV010Strings.string("grind_source_satisfied", language: language)
        case .recent:
            return HoyiV010Strings.string("grind_source_recent", language: language)
        case .initialReference:
            return HoyiV010Strings.string("grind_source_initial_reference", language: language)
        }
    }

    public static func cardGrindLabel(language: AppLanguage) -> String {
        HoyiV010Strings.string("today_menu_card_grind_label", language: language)
    }

    public static func detailReferenceGrindTitle(language: AppLanguage) -> String {
        HoyiV010Strings.string("today_menu_detail_reference_grind", language: language)
    }

    public static func formattedNextCupAdjustment(
        _ rawAdjustment: String?,
        language: AppLanguage
    ) -> String? {
        guard let rawAdjustment else { return nil }
        let clean = rawAdjustment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return HoyiV010Strings.format("today_menu_detail_next_cup", language: language, clean)
    }

    /// Optional VoiceOver phrase appended to front card descriptions only when the grind row is visible.
    public static func cardAccessibilityGrindFragment(
        showCardGrind: Bool,
        recommendation: BeanGrindRecommendation?,
        language: AppLanguage
    ) -> String? {
        guard showCardGrind, let recommendation else { return nil }
        let clean = recommendation.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let label = cardGrindLabel(language: language)
        return language == .chinese ? "\(label) \(clean)" : "\(label) \(clean)"
    }
}
