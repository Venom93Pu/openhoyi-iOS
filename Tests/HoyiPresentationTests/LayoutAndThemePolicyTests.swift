import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("HoyiPresentation Layout, Theme, Font, Preheat & Localization Policies")
struct LayoutAndThemePolicyTests {
    // MARK: - Review Focus #5: Layout Breakpoints

    @Test("layoutBreakpointsCoverSplitViewAndLandscapeIpad")
    func layoutBreakpointsCoverSplitViewAndLandscapeIpad() {
        // 360×800 narrow Split View -> bottomBar, single pane, focusedScale
        let narrowSplit = TaskLayoutMetrics.decide(windowWidth: 360, availableHeight: 800, portrait: true)
        #expect(narrowSplit.navigation == .bottomBar)
        #expect(narrowSplit.twoPaneAllowed == false)
        #expect(narrowSplit.toolsInTopBar == true)
        #expect(narrowSplit.chartAxisMode == .focusedScale)
        #expect(narrowSplit.fullWidthChartAxisMode == .focusedScale)

        // 390×844 standard iPhone portrait -> bottomBar, single pane, allScales
        let iphonePortrait = TaskLayoutMetrics.decide(windowWidth: 390, availableHeight: 844, portrait: true)
        #expect(iphonePortrait.navigation == .bottomBar)
        #expect(iphonePortrait.twoPaneAllowed == false)
        #expect(iphonePortrait.chartAxisMode == .allScales)

        // 440×956 iPhone 18 Pro Max portrait -> bottomBar, single pane, allScales
        let proMaxPortrait = TaskLayoutMetrics.decide(windowWidth: 440, availableHeight: 956, portrait: true)
        #expect(proMaxPortrait.navigation == .bottomBar)
        #expect(proMaxPortrait.twoPaneAllowed == false)
        #expect(proMaxPortrait.chartAxisMode == .allScales)

        // 956×440 iPhone 18 Pro Max landscape -> rail (104pt within 80..104), two-pane (>=840×360), allScales
        #expect(TaskLayoutMetrics.defaultRailWidthPt == 104)
        let proMaxLandscape = TaskLayoutMetrics.decide(windowWidth: 956, availableHeight: 440, portrait: false)
        #expect(proMaxLandscape.navigation == .rail)
        #expect(proMaxLandscape.railWidthPt == 104)
        #expect((80...104).contains(proMaxLandscape.railWidthPt))
        #expect(proMaxLandscape.twoPaneAllowed == true)
        #expect(proMaxLandscape.toolsInTopBar == false)
        #expect(proMaxLandscape.chartAxisMode == .allScales)
        #expect(proMaxLandscape.compactHome == true)
        #expect(proMaxLandscape.compactLandscapeExtraction == true)
        #expect(proMaxLandscape.isPhoneLandscape == true)

        // 956×440 with horizontal Dynamic Island safe-area insets (62 + 62 = 124pt):
        // full window still resolves rail + two-pane, while chart drops to focusedScale after rail + insets.
        let proMaxLandscapeSafeArea = TaskLayoutMetrics.resolve(
            windowWidth: 956,
            availableHeight: 440,
            portrait: false,
            horizontalSafeAreaInsets: 124
        )
        #expect(proMaxLandscapeSafeArea.navigation == .rail)
        #expect(proMaxLandscapeSafeArea.railWidthPt == 104)
        #expect(proMaxLandscapeSafeArea.twoPaneAllowed == true)
        #expect(proMaxLandscapeSafeArea.chartAxisMode == .focusedScale)
        #expect(proMaxLandscapeSafeArea.fullWidthChartAxisMode == .allScales)

        // Extreme horizontal safe-area insets (200pt) narrow content below 656pt -> single pane, full-width allScales.
        let proMaxNarrowSafe = TaskLayoutMetrics.resolve(
            windowWidth: 956,
            availableHeight: 440,
            portrait: false,
            horizontalSafeAreaInsets: 200
        )
        #expect(proMaxNarrowSafe.twoPaneAllowed == false)
        #expect(proMaxNarrowSafe.chartAxisMode == .allScales)

        // 1024×768 iPad landscape -> rail (80..104), two-pane, allScales
        let ipadLandscape = TaskLayoutMetrics.decide(
            windowWidth: 1024,
            availableHeight: 768,
            portrait: false,
            smallestScreenWidth: 768
        )
        #expect(ipadLandscape.navigation == .rail)
        #expect((80...104).contains(ipadLandscape.railWidthPt))
        #expect(ipadLandscape.twoPaneAllowed == true)
        #expect(ipadLandscape.toolsInTopBar == false)
        #expect(ipadLandscape.chartAxisMode == .allScales)
        #expect(ipadLandscape.compactHome == false)
        #expect(ipadLandscape.isPhoneLandscape == false)

        // 768×1024 iPad portrait -> bottomBar, single pane, allScales
        let ipadPortrait = TaskLayoutMetrics.decide(
            windowWidth: 768,
            availableHeight: 1024,
            portrait: true,
            smallestScreenWidth: 768
        )
        #expect(ipadPortrait.navigation == .bottomBar)
        #expect(ipadPortrait.twoPaneAllowed == false)
        #expect(ipadPortrait.chartAxisMode == .allScales)

        // Exact threshold boundaries
        #expect(TaskLayoutMetrics.decide(windowWidth: 599, availableHeight: 440, portrait: false).navigation == .bottomBar)
        #expect(TaskLayoutMetrics.decide(windowWidth: 600, availableHeight: 440, portrait: false).navigation == .rail)
        #expect(TaskLayoutMetrics.decide(windowWidth: 839, availableHeight: 440, portrait: false).twoPaneAllowed == false)
        #expect(TaskLayoutMetrics.decide(windowWidth: 840, availableHeight: 359, portrait: false).twoPaneAllowed == false)
        #expect(TaskLayoutMetrics.decide(windowWidth: 840, availableHeight: 360, portrait: false).twoPaneAllowed == true)
        #expect(TaskLayoutMetrics.chartAxes(availableWidth: 320, measuredAxisGutters: 0) == .allScales)
        #expect(TaskLayoutMetrics.chartAxes(availableWidth: 319, measuredAxisGutters: 0) == .focusedScale)

        // Zero-size transient SwiftUI GeometryReader pass must never trap
        let zeroPass = TaskLayoutMetrics.decide(windowWidth: 0, availableHeight: 0, portrait: true)
        #expect(zeroPass.navigation == .bottomBar)
        #expect(zeroPass.twoPaneAllowed == false)

        // Rail width clamping stays strictly within 80...104pt
        #expect(TaskLayoutMetrics.clampRailWidth(48) == 80)
        #expect(TaskLayoutMetrics.clampRailWidth(92) == 92)
        #expect(TaskLayoutMetrics.clampRailWidth(160) == 104)
    }

    // MARK: - Immutable Semantic Colors

    @Test("semanticColorsImmutableAcrossAllFourPalettes")
    func semanticColorsImmutableAcrossAllFourPalettes() {
        let expectedLightStages = ["#087A78", "#176BD1", "#A46500", "#7941A5"]
        let expectedDarkStages = ["#83D6D0", "#8CB8FF", "#F2C16D", "#C7A3EB"]

        for style in AppInterfaceStyle.allCases {
            for palette in AppThemePalette.allCases {
                let light = HoyiThemeTokens.resolve(AppAppearance(dark: false, palette: palette, interfaceStyle: style))
                #expect(light.pressure.rawValue == "#176BD1")
                #expect(light.flow.rawValue == "#087A78")
                #expect(light.temperature.rawValue == "#B4414C")
                #expect(light.weight.rawValue == "#CC7027")
                #expect(light.alarm.rawValue == "#D9413C")
                #expect(light.stop.rawValue == "#D9413C")
                #expect(light.stageColors.map(\.rawValue) == expectedLightStages)

                let dark = HoyiThemeTokens.resolve(AppAppearance(dark: true, palette: palette, interfaceStyle: style))
                #expect(dark.pressure.rawValue == "#8CB8FF")
                #expect(dark.flow.rawValue == "#83D6D0")
                #expect(dark.temperature.rawValue == "#FF8792")
                #expect(dark.weight.rawValue == "#FFBA78")
                #expect(dark.alarm.rawValue == "#CF403D")
                #expect(dark.stop.rawValue == "#CF403D")
                #expect(dark.stageColors.map(\.rawValue) == expectedDarkStages)
            }
        }

        // Studio default neutrals match upstream TaskProductVisualStyle.
        let studioLight = HoyiThemeTokens.resolve(AppAppearance(dark: false, palette: .classic, interfaceStyle: .studio))
        let studioDark = HoyiThemeTokens.resolve(AppAppearance(dark: true, palette: .classic, interfaceStyle: .studio))
        #expect(studioLight.page.rawValue == "#F2F2EF")
        #expect(studioLight.surface.rawValue == "#FFFFFF")
        #expect(studioLight.primary.rawValue == "#111113")
        #expect(studioDark.page.rawValue == "#000000")
        #expect(studioDark.surface.rawValue == "#161618")
        #expect(studioDark.primary.rawValue == "#FFFFFF")

        // Classic brand accents remain distinct across all 4 palettes.
        let classicAccents = Set(AppThemePalette.allCases.map {
            HoyiThemeTokens.resolve(AppAppearance(dark: false, palette: $0, interfaceStyle: .classic)).accent.rawValue
        })
        #expect(classicAccents.count == 4)
        #expect(studioLight.contrastRatio(foreground: studioLight.onPrimary, background: studioLight.primary) >= 4.5)
        #expect(studioDark.contrastRatio(foreground: studioDark.onPrimary, background: studioDark.primary) >= 4.5)
    }

    // MARK: - Font Scale & Weight Whitelist

    @Test("fontScaleIndependentAndWeightWhitelist")
    func fontScaleIndependentAndWeightWhitelist() {
        #expect(HoyiFontPolicy.scale(for: .small) == 0.9)
        #expect(HoyiFontPolicy.scale(for: .medium) == 1.0)
        #expect(HoyiFontPolicy.scale(for: .large) == 1.1)

        #expect(HoyiFontPolicy.allowedWeights == Set([300, 400, 500, 550, 700]))
        for allowed in [300, 400, 500, 550, 700] {
            #expect(HoyiFontPolicy.isAllowedWeight(allowed))
            #expect(HoyiFontPolicy.validatedWeight(allowed) == allowed)
        }
        for disallowed in [100, 200, 450, 600, 650, 800, 900] {
            #expect(!HoyiFontPolicy.isAllowedWeight(disallowed))
            #expect(HoyiFontPolicy.validatedWeight(disallowed) == nil)
        }

        // App text roles only use allowed weights.
        for role in HoyiTextRole.allCases {
            #expect(HoyiFontPolicy.isAllowedWeight(role.spec.weight))
        }

        #expect(HoyiFontPolicy.scaledPointSize(base: 16, fontSize: .small) == 14.4)
        #expect(HoyiFontPolicy.scaledPointSize(base: 16, fontSize: .medium) == 16.0)
        #expect(HoyiFontPolicy.scaledPointSize(base: 16, fontSize: .large) == 17.6)
        #expect(HoyiFontPolicy.minTouchTargetPt == 48)
        #expect(HoyiFontPolicy.primaryTouchTargetPt == 56)

        let narrowTitle = HoyiFontPolicy.resolvePortraitSpec(HoyiTextRole.title.spec, portrait: true, narrow: true)
        #expect(narrowTitle.sizePt == 20 && narrowTitle.lineHeightPt == 28)
        let landscapeTitle = HoyiFontPolicy.resolvePortraitSpec(HoyiTextRole.title.spec, portrait: false, narrow: true)
        #expect(landscapeTitle.sizePt == 24 && landscapeTitle.lineHeightPt == 36)

        // M3 UI Polish roles: caption (12/17) and metricHero (28/34 -> portrait 26/32, narrow 24/30)
        #expect(HoyiTextRole.caption.spec == HoyiTextSpec(sizePt: 12, weight: 400, lineHeightPt: 17))
        #expect(HoyiTextRole.metricHero.spec == HoyiTextSpec(sizePt: 28, weight: 700, lineHeightPt: 34))
        #expect(HoyiTextRole.metricHero.prefersRoundedDesign == true)
        #expect(HoyiTextRole.action.prefersSingleLine == true)
        #expect(HoyiTextRole.body.prefersSingleLine == false)

        let narrowMetricHero = HoyiFontPolicy.resolvePortraitSpec(
            HoyiTextRole.metricHero.spec,
            portrait: true,
            narrow: true
        )
        #expect(narrowMetricHero == HoyiTextSpec(sizePt: 24, weight: 700, lineHeightPt: 30))
        let portraitMetricHero = HoyiFontPolicy.resolvePortraitSpec(
            HoyiTextRole.metricHero.spec,
            portrait: true,
            narrow: false
        )
        #expect(portraitMetricHero == HoyiTextSpec(sizePt: 26, weight: 700, lineHeightPt: 32))
        let landscapeMetricHero = HoyiFontPolicy.resolvePortraitSpec(
            HoyiTextRole.metricHero.spec,
            portrait: false,
            narrow: true
        )
        #expect(landscapeMetricHero == HoyiTextSpec(sizePt: 28, weight: 700, lineHeightPt: 34))

        // Deterministic narrow viewport threshold (`fullWindowWidth < 500`)
        #expect(HoyiFontPolicy.isNarrowViewport(windowWidth: 440) == true)
        #expect(HoyiFontPolicy.isNarrowViewport(windowWidth: 499) == true)
        #expect(HoyiFontPolicy.isNarrowViewport(windowWidth: 500) == false)
        #expect(HoyiFontPolicy.isNarrowViewport(windowWidth: 834) == false)

        // Upstream font asset resource constants remain intact for asset sync script compatibility.
        #expect(HoyiFontPolicy.fontResourceName == "noto_sans_sc_variable")
        #expect(HoyiFontPolicy.fontResourceExtension == "ttf")
        #expect(HoyiFontPolicy.fontSha256 == "a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da")

        // M3 additive design metrics preserve legacy constants while exposing native iOS geometry tokens.
        #expect(HoyiDesignMetrics.cardRadiusPt == 16)
        #expect(HoyiDesignMetrics.groupedCardRadiusPt == 18)
        #expect(HoyiDesignMetrics.innerCellRadiusPt == 12)
        #expect(HoyiDesignMetrics.readableColumnMaxWidthPt == 720)
        #expect(HoyiDesignMetrics.masterPaneWidthPt == 360)
    }

    // MARK: - Navigation Visibility & Extraction Lock

    @Test("navigationVisibilityNeverHidesCoreFourTabs")
    func navigationVisibilityNeverHidesCoreFourTabs() {
        var visibility = NavigationVisibility(showBeans: true, showScale: true)

        for core: TaskDestination in [.brew, .curves, .history, .settings] {
            let result = TaskNavigationModel.setVisible(false, for: core, in: visibility)
            #expect(result.accepted == false)
            #expect(result.visibility.isVisible(core) == true)
            visibility = result.visibility
        }

        let hideBeans = TaskNavigationModel.setVisible(false, for: .beans, in: visibility)
        #expect(hideBeans.accepted == true)
        #expect(hideBeans.visibility.isVisible(.beans) == false)
        #expect(TaskNavigationModel.visiblePrimary(in: hideBeans.visibility) == [.brew, .curves, .history])
        #expect(TaskNavigationModel.fallbackDestination(from: .beans, visibility: hideBeans.visibility) == .brew)

        let hideScale = TaskNavigationModel.setVisible(false, for: .scale, in: hideBeans.visibility)
        #expect(hideScale.accepted == true)
        #expect(hideScale.visibility.isVisible(.scale) == false)
        #expect(TaskNavigationModel.visibleTools(in: hideScale.visibility) == [.settings])
        #expect(TaskNavigationModel.fallbackDestination(from: .scale, visibility: hideScale.visibility) == .brew)
        #expect(TaskNavigationModel.fallbackDestination(from: .history, visibility: hideScale.visibility) == .history)

        let restoreBeans = TaskNavigationModel.setVisible(true, for: .beans, in: hideScale.visibility)
        #expect(restoreBeans.accepted == true)
        #expect(restoreBeans.visibility.isVisible(.beans) == true)
    }

    @Test("extractionNavigationLockFollowsUpstreamSafety")
    func extractionNavigationLockFollowsUpstreamSafety() {
        #expect(ExtractionNavigationLock.isLocked(shotState: .starting, manualShotActive: false) == true)
        #expect(ExtractionNavigationLock.isLocked(shotState: .running, manualShotActive: false) == true)
        #expect(ExtractionNavigationLock.isLocked(shotState: .stopRequested, manualShotActive: false) == true)
        #expect(ExtractionNavigationLock.isLocked(shotState: .idle, manualShotActive: true) == true)
        #expect(ExtractionNavigationLock.isLocked(shotState: .idle, manualShotActive: false, scalePreflight: true) == true)

        #expect(ExtractionNavigationLock.isLocked(shotState: .idle, manualShotActive: false) == false)
        #expect(ExtractionNavigationLock.isLocked(shotState: .endedObserved, manualShotActive: false) == false)
        #expect(ExtractionNavigationLock.isLocked(shotState: .outcomeUnknown, manualShotActive: false) == false)
    }

    // MARK: - Preheat Shell Policy & Idle Timer

    @Test("preheatShellPolicyZeroGeometryAndSleepChaining")
    func preheatShellPolicyZeroGeometryAndSleepChaining() {
        #expect(PreheatShellPolicy.cardHeightDeltaPt == 0)
        #expect(PreheatShellPolicy.cardBorderWidthDeltaPt == 0)
        #expect(PreheatShellPolicy.cardPaddingDeltaPt == 0)
        #expect(PreheatShellPolicy.amberDotColor(dark: false).rawValue == "#E58517")
        #expect(PreheatShellPolicy.amberDotColor(dark: true).rawValue == "#F5A63A")

        let warming = PreheatShellPolicy.resolve(
            running: true,
            coffeeState: .ready,
            preparationState: .waitingTemp,
            effectiveTargetC: 93,
            correctedHundredthsC: 8_940,
            curveName: "Light Roast",
            canCancel: true,
            shotActive: false,
            sleepRaw: 0
        )
        #expect(warming.mode == .warming)
        #expect(warming.isWarming == true)
        #expect(warming.holdingReady == false)
        #expect(warming.showsSecondaryChip == true)
        #expect(warming.requiresSerialCancelBeforeSleep == true)
        #expect(warming.formattedTemp() == "89.4")
        #expect(PreheatShellPolicy.sleepActionPlan(for: warming) == .chainCancelPreheatThenSleep)

        let holdingReady = PreheatShellPolicy.resolve(
            running: true,
            coffeeState: .ready,
            preparationState: .ready,
            effectiveTargetC: 93,
            correctedHundredthsC: 9_300,
            curveName: "Light Roast",
            canCancel: true,
            shotActive: false,
            sleepRaw: 0
        )
        #expect(holdingReady.mode == .standby)
        #expect(holdingReady.isWarming == false)
        #expect(holdingReady.holdingReady == true)
        #expect(holdingReady.showsSecondaryChip == false)
        #expect(holdingReady.requiresSerialCancelBeforeSleep == true)
        #expect(PreheatShellPolicy.sleepActionPlan(for: holdingReady) == .chainCancelPreheatThenSleep)

        let idle = PreheatShellPolicy.resolve(
            running: true,
            coffeeState: .ready,
            preparationState: .idle,
            effectiveTargetC: nil,
            correctedHundredthsC: 9_250,
            curveName: nil,
            canCancel: false,
            shotActive: false,
            sleepRaw: 0
        )
        #expect(idle.mode == .standby)
        #expect(idle.holdingReady == false)
        #expect(PreheatShellPolicy.sleepActionPlan(for: idle) == .sleepDirectly)

        let asleep = PreheatShellPolicy.resolve(
            running: true,
            coffeeState: .ready,
            preparationState: .waitingTemp,
            effectiveTargetC: 93,
            correctedHundredthsC: 8_940,
            curveName: nil,
            canCancel: true,
            shotActive: false,
            sleepRaw: 1
        )
        #expect(asleep.mode == .standby)
        #expect(asleep.holdingReady == false)

        #expect(IdleTimerPolicy.shouldDisableIdleTimer(isAwake: false, isConnected: false, isBrewing: false, isPreheating: false) == false)
        #expect(IdleTimerPolicy.shouldDisableIdleTimer(isAwake: true, isConnected: false, isBrewing: false, isPreheating: false) == true)
        #expect(IdleTimerPolicy.shouldDisableIdleTimer(isAwake: false, isConnected: true, isBrewing: false, isPreheating: false) == true)
        #expect(IdleTimerPolicy.shouldDisableIdleTimer(isAwake: false, isConnected: false, isBrewing: true, isPreheating: false) == true)
        #expect(IdleTimerPolicy.shouldDisableIdleTimer(isAwake: false, isConnected: false, isBrewing: false, isPreheating: true) == true)
    }

    // MARK: - Bilingual Runtime Lookup & Safe 64-bit Format Conversion

    @Test("localizationFormatConversionAndXcstringsSwitching")
    func localizationFormatConversionAndXcstringsSwitching() throws {
        #expect(HoyiStringFormatter.convertIntegerSpecifiers("%1$d%%") == "%1$lld%%")
        #expect(HoyiStringFormatter.convertIntegerSpecifiers("%1$02d:%2$02d") == "%1$02lld:%2$02lld")
        #expect(HoyiStringFormatter.convertIntegerSpecifiers("count=%d total=%9$d") == "count=%lld total=%9$lld")
        #expect(HoyiStringFormatter.convertIntegerSpecifiers("%%d literal %1$@ %.1f %1$lld") == "%%d literal %1$@ %.1f %1$lld")

        let formatted = HoyiStringFormatter.format("Battery %1$d%% at %2$02d:%3$02d (%4$@)", language: .english, 87, 7, 5, "OK")
        #expect(formatted == "Battery 87% at 07:05 (OK)")

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let xcstringsURL = repoRoot
            .appendingPathComponent("Sources/HoyiApp/Resources/Localizable.xcstrings")
        let catalog = try HoyiLocalizationCatalog.load(xcstringsURL: xcstringsURL)

        #expect(catalog.string(forKey: "ui_brew", language: .chinese) == "冲煮")
        #expect(catalog.string(forKey: "ui_brew", language: .english) == "Brew")
        #expect(catalog.string(forKey: "preheat_nav_status_warming", language: .chinese) == "预热")
        #expect(catalog.string(forKey: "preheat_nav_status_warming", language: .english) == "Preheat")
        #expect(
            catalog.format(key: "task_shell_scale_connected_battery_desc", language: .chinese, 85)
                == "已连接，电量 85%"
        )
        #expect(
            catalog.format(key: "task_shell_scale_connected_battery_desc", language: .english, 85)
                == "Connected, battery 85%"
        )
    }
}
