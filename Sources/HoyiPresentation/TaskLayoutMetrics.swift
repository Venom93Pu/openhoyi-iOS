import Foundation
import HoyiData
import HoyiSession

public enum TaskNavigationMode: String, Equatable, Hashable, Sendable {
    case rail
    case bottomBar
}

public enum TaskChartAxisMode: String, Equatable, Hashable, Sendable {
    case allScales
    case focusedScale
}

public struct TaskLayoutDecision: Equatable, Sendable {
    public let navigation: TaskNavigationMode
    public let railWidthPt: Double
    public let twoPaneAllowed: Bool
    public let toolsInTopBar: Bool
    public let chartAxisMode: TaskChartAxisMode
    public let fullWidthChartAxisMode: TaskChartAxisMode
    public let compactHome: Bool
    public let compactLandscapeExtraction: Bool
    public let isPhoneLandscape: Bool

    public init(
        navigation: TaskNavigationMode,
        railWidthPt: Double,
        twoPaneAllowed: Bool,
        toolsInTopBar: Bool,
        chartAxisMode: TaskChartAxisMode,
        fullWidthChartAxisMode: TaskChartAxisMode? = nil,
        compactHome: Bool,
        compactLandscapeExtraction: Bool,
        isPhoneLandscape: Bool
    ) {
        self.navigation = navigation
        self.railWidthPt = railWidthPt
        self.twoPaneAllowed = twoPaneAllowed
        self.toolsInTopBar = toolsInTopBar
        self.chartAxisMode = chartAxisMode
        self.fullWidthChartAxisMode = fullWidthChartAxisMode ?? chartAxisMode
        self.compactHome = compactHome
        self.compactLandscapeExtraction = compactLandscapeExtraction
        self.isPhoneLandscape = isPhoneLandscape
    }
}

/// Pure layout calculator mirroring upstream `TaskLayoutPolicy.kt`, adapted for Universal iPad + iPhone
/// (including iPhone 18 Pro Max `440×956pt` / `956×440pt` and narrow Split View `360×800pt`).
public enum TaskLayoutMetrics {
    public static let minRailWidthPt: Double = 80
    public static let maxRailWidthPt: Double = 104
    /// Full rail width within `80...104pt` so `1.1×` Chinese/English controlled labels stay untruncated without shrinking.
    public static let defaultRailWidthPt: Double = 104
    public static let tabletSmallestWidthPt: Double = 600
    public static let railNavigationWidthPt: Double = 600
    public static let twoPaneWindowWidthPt: Double = 840
    public static let twoPaneMinimumHeightPt: Double = 360
    public static let twoPaneMinimumContentWidthPt: Double = 320
    public static let contentHorizontalPaddingPt: Double = 32
    public static let paneGapPt: Double = 24
    /// Default chart horizontal chrome & axis gutter deduction so `360pt` Split View enters
    /// `.focusedScale` (`312 < 320`) while `390pt` / `440pt` iPhone portraits retain `.allScales`.
    public static let defaultChartAxisGuttersPt: Double = 48

    public static func clampRailWidth(_ width: Double) -> Double {
        min(max(width, minRailWidthPt), maxRailWidthPt)
    }

    public static func isPhone(smallestScreenWidth: Double) -> Bool {
        smallestScreenWidth > 0 && smallestScreenWidth < tabletSmallestWidthPt
    }

    public static func isPhoneLandscape(
        portrait: Bool,
        smallestScreenWidth: Double,
        availableHeight: Double
    ) -> Bool {
        !portrait && isPhone(smallestScreenWidth: smallestScreenWidth) && availableHeight > 0 && availableHeight <= 520
    }

    public static func compactHome(availableHeight: Double, portrait: Bool) -> Bool {
        !portrait && availableHeight <= 520
    }

    public static func compactLandscapeExtraction(availableHeight: Double, portrait: Bool) -> Bool {
        !portrait && availableHeight <= 500
    }

    public static func phoneLandscapeRailNavGap(
        availableRailHeight: Double,
        statusHeight: Double,
        visibleItemCount: Int
    ) -> Double {
        guard visibleItemCount > 0 else { return 0 }
        let navBudget = max(availableRailHeight - statusHeight, 0)
        let raw = (navBudget - Double(visibleItemCount) * 48.0) / Double(visibleItemCount + 1)
        return min(max(raw, 0), 8)
    }

    public static func chartAxes(
        availableWidth: Double,
        measuredAxisGutters: Double = defaultChartAxisGuttersPt
    ) -> TaskChartAxisMode {
        let safeWidth = max(availableWidth, 0)
        let safeGutters = max(measuredAxisGutters, 0)
        if safeWidth - safeGutters >= twoPaneMinimumContentWidthPt {
            return .allScales
        }
        return .focusedScale
    }

    /// Canonical layout resolver accepting the full logical window dimensions (matching Android
    /// `windowWidthDp`), while subtracting horizontal safe-area insets and rail width before
    /// computing two-pane availability and chart axis scale mode.
    public static func resolve(
        windowWidth: Double,
        availableHeight: Double,
        portrait: Bool,
        primaryMinimumWidth: Double = 320,
        secondaryMinimumWidth: Double = 280,
        twoPaneMinimumHeight: Double = twoPaneMinimumHeightPt,
        preferredRailWidth: Double = defaultRailWidthPt,
        measuredAxisGutters: Double = defaultChartAxisGuttersPt,
        smallestScreenWidth: Double? = nil,
        horizontalSafeAreaInsets: Double = 0
    ) -> TaskLayoutDecision {
        decide(
            windowWidth: windowWidth,
            availableHeight: availableHeight,
            portrait: portrait,
            primaryMinimumWidth: primaryMinimumWidth,
            secondaryMinimumWidth: secondaryMinimumWidth,
            twoPaneMinimumHeight: twoPaneMinimumHeight,
            preferredRailWidth: preferredRailWidth,
            measuredAxisGutters: measuredAxisGutters,
            smallestScreenWidth: smallestScreenWidth,
            horizontalSafeAreaInsets: horizontalSafeAreaInsets
        )
    }

    public static func decide(
        windowWidth: Double,
        availableHeight: Double,
        portrait: Bool,
        primaryMinimumWidth: Double = 320,
        secondaryMinimumWidth: Double = 280,
        twoPaneMinimumHeight: Double = twoPaneMinimumHeightPt,
        preferredRailWidth: Double = defaultRailWidthPt,
        measuredAxisGutters: Double = defaultChartAxisGuttersPt,
        smallestScreenWidth: Double? = nil,
        horizontalSafeAreaInsets: Double = 0
    ) -> TaskLayoutDecision {
        // Guard transient zero/negative SwiftUI GeometryReader passes without trapping.
        let safeWidth = max(windowWidth, 1)
        let safeHeight = max(availableHeight, 0)
        let safeHorizontalInsets = max(horizontalSafeAreaInsets, 0)
        let safePrimary = max(primaryMinimumWidth, 0)
        let safeSecondary = max(secondaryMinimumWidth, 0)
        let safeTwoPaneMinHeight = max(twoPaneMinimumHeight, 0)
        let resolvedSmallestWidth = smallestScreenWidth ?? min(safeWidth, safeHeight)

        let navigation: TaskNavigationMode = (!portrait && safeWidth >= railNavigationWidthPt) ? .rail : .bottomBar
        let railWidth = navigation == .rail ? clampRailWidth(preferredRailWidth) : 0
        let contentWidth = max(safeWidth - safeHorizontalInsets - railWidth, 0)
        let requiredContentWidth = safePrimary + safeSecondary + paneGapPt + contentHorizontalPaddingPt
        let twoPaneAllowed = !portrait
            && safeWidth >= twoPaneWindowWidthPt
            && contentWidth >= requiredContentWidth
            && safeHeight >= safeTwoPaneMinHeight

        let primaryChartWidth: Double
        if twoPaneAllowed {
            primaryChartWidth = max((contentWidth - contentHorizontalPaddingPt - paneGapPt) / 2.0, safePrimary)
        } else {
            primaryChartWidth = contentWidth
        }

        let fullWidthChartWidth = max(contentWidth - contentHorizontalPaddingPt, 0)

        return TaskLayoutDecision(
            navigation: navigation,
            railWidthPt: navigation == .rail ? railWidth : 0,
            twoPaneAllowed: twoPaneAllowed,
            toolsInTopBar: navigation == .bottomBar || safeHeight < twoPaneMinimumHeightPt,
            chartAxisMode: chartAxes(availableWidth: primaryChartWidth, measuredAxisGutters: measuredAxisGutters),
            fullWidthChartAxisMode: chartAxes(availableWidth: fullWidthChartWidth, measuredAxisGutters: measuredAxisGutters),
            compactHome: compactHome(availableHeight: safeHeight, portrait: portrait),
            compactLandscapeExtraction: compactLandscapeExtraction(availableHeight: safeHeight, portrait: portrait),
            isPhoneLandscape: isPhoneLandscape(
                portrait: portrait,
                smallestScreenWidth: resolvedSmallestWidth,
                availableHeight: safeHeight
            )
        )
    }
}

/// Ordering and visibility policy mirroring upstream `TaskNavigationModel.kt`.
public enum TaskNavigationModel {
    public static let primary: [TaskDestination] = [.brew, .curves, .history, .beans]
    public static let tools: [TaskDestination] = [.scale, .settings]
    public static let all: [TaskDestination] = primary + tools
    public static let coreDestinations: Set<TaskDestination> = [.brew, .curves, .history, .settings]
    public static let optionalDestinations: Set<TaskDestination> = [.beans, .scale]

    public static func visiblePrimary(in visibility: NavigationVisibility) -> [TaskDestination] {
        primary.filter { visibility.isVisible($0) }
    }

    public static func visibleTools(in visibility: NavigationVisibility) -> [TaskDestination] {
        tools.filter { visibility.isVisible($0) }
    }

    public static func visibleAll(in visibility: NavigationVisibility) -> [TaskDestination] {
        all.filter { visibility.isVisible($0) }
    }

    /// Rejects attempts to hide any of the core 4 destinations (`brew`, `curves`, `history`, `settings`).
    public static func setVisible(
        _ visible: Bool,
        for destination: TaskDestination,
        in current: NavigationVisibility
    ) -> (visibility: NavigationVisibility, accepted: Bool) {
        switch destination {
        case .beans:
            var next = current
            next.showBeans = visible
            return (next, true)
        case .scale:
            var next = current
            next.showScale = visible
            return (next, true)
        case .brew, .curves, .history, .settings:
            return (current, visible)
        }
    }

    public static func fallbackDestination(
        from current: TaskDestination,
        visibility: NavigationVisibility
    ) -> TaskDestination {
        visibility.isVisible(current) ? current : .brew
    }
}

/// Pure shell navigation lock policy mirroring upstream `ExtractionNavigationLock.kt`.
/// Keeps the live extraction view anchored while water delivery is in flight and immediately
/// unlocks on `.endedObserved` or `.outcomeUnknown` so settings, devices, and logs remain reachable.
public enum ExtractionNavigationLock {
    public static func isLocked(
        shotState: ExtractionState,
        manualShotActive: Bool,
        scalePreflight: Bool = false
    ) -> Bool {
        let activeAppShot = shotState == .starting
            || shotState == .running
            || shotState == .stopRequested
        return activeAppShot || manualShotActive || scalePreflight
    }
}
