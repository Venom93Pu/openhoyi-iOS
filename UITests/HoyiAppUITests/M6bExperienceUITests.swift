import XCTest

@MainActor
final class M6bExperienceUITests: HoyiAppUITestBase {
    func testM6bBarStandbyHistoryFilterAndHapticsToggle() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        let landscapePrefix = deviceLandscapePrefix
        let capturePortrait = !isPadDevice || isIPad11Device
        let portraitPrefix = devicePortraitPrefix

        // 1. Open & close Bar Standby Studio Dashboard in landscape, verifying >= 48×48pt targets.
        let openStandbyBtn = button("home_open_standby_button")
        XCTAssertTrue(waitForElement(openStandbyBtn, timeout: 5), "Expected home_open_standby_button on HomeView")
        let openFrame = openStandbyBtn.frame
        XCTAssertGreaterThanOrEqual(openFrame.width, 47.5, "home_open_standby_button width must be >= 48pt")
        XCTAssertGreaterThanOrEqual(openFrame.height, 47.5, "home_open_standby_button height must be >= 48pt")
        tapElementCenterOrDirect(openStandbyBtn)

        let standbyRoot = anyEl("bar_standby_dashboard")
        XCTAssertTrue(waitForElement(standbyRoot, timeout: 5), "Expected bar_standby_dashboard overlay")
        let exitStandbyBtn = button("bar_standby_exit_button")
        XCTAssertTrue(waitForElement(exitStandbyBtn, timeout: 4), "Expected bar_standby_exit_button")
        let exitFrame = exitStandbyBtn.frame
        XCTAssertGreaterThanOrEqual(exitFrame.width, 47.5, "bar_standby_exit_button width must be >= 48pt")
        XCTAssertGreaterThanOrEqual(exitFrame.height, 47.5, "bar_standby_exit_button height must be >= 48pt")
        attachQAScreenshot("\(landscapePrefix)_m6b_bar_standby")

        tapFixedButton(exitStandbyBtn)
        XCTAssertTrue(waitUntilElementGone(standbyRoot, timeout: 4), "Expected bar_standby_dashboard to dismiss on exit")

        // 2. Portrait Bar Standby check (iPhone 18 Pro Max & iPad 11") respecting Dynamic Island / Home Indicator.
        if capturePortrait {
            setOrientation(.portrait)
            XCTAssertTrue(waitForElement(button("nav_bottom_brew"), timeout: 4), "Portrait layout must use bottom bar shell")
            let portraitOpenBtn = button("home_open_standby_button")
            XCTAssertTrue(waitForElement(portraitOpenBtn, timeout: 5), "Expected home_open_standby_button in portrait")
            tapElementCenterOrDirect(portraitOpenBtn)

            XCTAssertTrue(waitForElement(standbyRoot, timeout: 5), "Expected bar_standby_dashboard in portrait")
            XCTAssertTrue(waitForElement(exitStandbyBtn, timeout: 4), "Expected bar_standby_exit_button in portrait")
            XCTAssertGreaterThanOrEqual(exitStandbyBtn.frame.height, 47.5, "Portrait exit button must be >= 48pt")
            attachQAScreenshot("\(portraitPrefix)_m6b_bar_standby")

            tapFixedButton(exitStandbyBtn)
            XCTAssertTrue(waitUntilElementGone(standbyRoot, timeout: 4), "Expected portrait bar_standby_dashboard to dismiss")

            setOrientation(.landscapeLeft)
            XCTAssertTrue(waitForElement(button("nav_rail_brew"), timeout: 4), "Expected landscape rail shell after rotation")
        }

        // 3. Seed at least one Mock shot so History search/filter & single-shot chart are exercised deterministically.
        runQuickMockExtraction(durationSeconds: 1.5)
        let backBtn = button("extraction_back_button")
        if waitForElement(backBtn, timeout: 3) && backBtn.isHittable {
            backBtn.tap()
            settle(0.15)
        }

        tapNav("history")
        let searchField = resolveTextField("history_search_field")
        let foundSearch = waitForElement(searchField, timeout: 5)
            || scrollInLeftPaneToElement(searchField, maxSwipes: 4)
            || scrollToElement(searchField, maxSwipes: 4)
        XCTAssertTrue(foundSearch && searchField.exists, "Expected history_search_field in History tab")

        tapElementCenterOrDirect(searchField)
        searchField.typeText("ZZZ_M6B_NOMATCH\n")
        dismissKeyboardIfPresent()

        let clearEmptyBtn = button("history_clear_filters_empty_button")
        let resetFilterBtn = button("history_filter_reset_button")
        let filterControlsVisible = waitUntil(timeout: 4.0) {
            clearEmptyBtn.exists || resetFilterBtn.exists
        }
        XCTAssertTrue(filterControlsVisible, "Expected active filter reset or empty-filter clear button after search")
        if clearEmptyBtn.exists {
            tapElementCenterOrDirect(clearEmptyBtn)
        } else if resetFilterBtn.exists {
            tapElementCenterOrDirect(resetFilterBtn)
        }
        settle(0.15)

        // 4. Settings global haptics toggle (`settings_haptics_toggle`): toggle off and restore on cleanly.
        tapNav("settings")
        let hapticsToggle = resolveSwitch("settings_haptics_toggle")
        let foundHaptics = scrollInRightPaneToElement(hapticsToggle, maxSwipes: 6)
            || scrollToElement(hapticsToggle, maxSwipes: 6)
        XCTAssertTrue(foundHaptics && hapticsToggle.exists, "Expected settings_haptics_toggle in Settings")
        setSwitch(hapticsToggle, to: false)
        setSwitch(hapticsToggle, to: true)
    }
}
