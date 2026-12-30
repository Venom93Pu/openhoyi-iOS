import XCTest

@MainActor
final class HoyiAppSimulatorSmokeTests: XCTestCase {
    private var app: XCUIApplication!
    private var cachedWindowFrame: CGRect?

    override func setUp() async throws {
        continueAfterFailure = false
        cachedWindowFrame = nil
        app = XCUIApplication()
        ensureDisableAnimationsLaunchArg(on: app)
    }

    private func ensureDisableAnimationsLaunchArg(on application: XCUIApplication) {
        if !application.launchArguments.contains("-UITEST_DISABLE_ANIMATIONS") {
            application.launchArguments.append("-UITEST_DISABLE_ANIMATIONS")
        }
    }

    private func launchApp() {
        cachedWindowFrame = nil
        ensureDisableAnimationsLaunchArg(on: app)
        app.launch()
    }

    private func setOrientation(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        cachedWindowFrame = nil
    }

    private func currentWindowFrame() -> CGRect {
        if let cached = cachedWindowFrame, cached.width > 1, cached.height > 1 {
            return cached
        }
        let frame = app.windows.firstMatch.frame
        if frame.width > 1, frame.height > 1 {
            cachedWindowFrame = frame
        }
        return frame
    }

    // Short-circuiting `.firstMatch` lookup helpers avoid scanning all 6 keep-alive tabs
    // and 100 factory curve rows on every query (~4x–8x faster AX snapshots).
    private func button(_ id: String) -> XCUIElement {
        app.buttons.matching(identifier: id).firstMatch
    }

    private func anyEl(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func switchEl(_ id: String) -> XCUIElement {
        app.switches.matching(identifier: id).firstMatch
    }

    private func segmented(_ id: String) -> XCUIElement {
        app.segmentedControls.matching(identifier: id).firstMatch
    }

    private func textView(_ id: String) -> XCUIElement {
        app.textViews.matching(identifier: id).firstMatch
    }

    private func staticText(_ id: String) -> XCUIElement {
        app.staticTexts.matching(identifier: id).firstMatch
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum ViewportPosition {
        case hittable
        case above
        case below
        case offscreenOrNotHittable
        case missing
    }

    /// Immediate-first existence check that avoids XCTest's built-in 1.0s initial poll delay
    /// inside `XCUIElement.waitForExistence(timeout:)`, cutting ~1s per already-present control.
    @discardableResult
    private func waitForElement(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        if element.exists {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            if element.exists {
                return true
            }
        }
        return element.exists
    }

    @discardableResult
    private func waitUntilElementGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        if !element.exists {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            if !element.exists {
                return true
            }
        }
        return !element.exists
    }

    /// Fast zero-momentum drag: `withVelocity: .fast` + `thenHoldForDuration` keeps drags
    /// snappy while stopping scroll momentum before touch-up (extra hold on downward drags
    /// prevents triggering iOS sheet interactive pull-to-dismiss).
    private func fastDrag(from start: XCUICoordinate, to end: XCUICoordinate, hold: TimeInterval = 0.03) {
        start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: hold)
    }

    private func viewportPosition(of element: XCUIElement, in winFrame: CGRect) -> ViewportPosition {
        guard element.exists else { return .missing }
        let f = element.frame
        guard f.width > 1, f.height > 1 else { return .offscreenOrNotHittable }
        if f.minY < winFrame.minY + 16 { return .above }
        if f.maxY > winFrame.maxY - 16 { return .below }
        if f.minX < winFrame.minX + 4 || f.maxX > winFrame.maxX - 4 {
            return .offscreenOrNotHittable
        }
        // Only query `isHittable` once frame is verified inside viewport so XCTest never aborts
        // with "Activation point invalid" on off-screen ScrollView children.
        return element.isHittable ? .hittable : .offscreenOrNotHittable
    }

    private func tapNav(_ destination: String) {
        let rail = button("nav_rail_\(destination)")
        if waitForElement(rail, timeout: 1.5) {
            var hittable = rail.isHittable
            if !hittable {
                let railScroll = app.scrollViews.matching(identifier: "nav_rail_scroll").firstMatch
                if railScroll.exists {
                    for _ in 0..<3 where !hittable {
                        railScroll.swipeUp()
                        hittable = rail.isHittable
                    }
                    for _ in 0..<3 where !hittable {
                        railScroll.swipeDown()
                        hittable = rail.isHittable
                    }
                }
            }
            XCTAssertTrue(hittable, "Rail nav button for \(destination) should be hittable after scrolling")
            rail.tap()
            return
        }
        let bottom = button("nav_bottom_\(destination)")
        XCTAssertTrue(waitForElement(bottom, timeout: 4), "Missing nav button for \(destination)")
        bottom.tap()
    }

    private func isSafelyHittableInViewport(_ element: XCUIElement, windowFrame: CGRect? = nil) -> Bool {
        let winFrame = windowFrame ?? currentWindowFrame()
        return viewportPosition(of: element, in: winFrame) == .hittable
    }

    private func scrollAxisToElement(
        _ element: XCUIElement,
        in container: XCUIElement,
        windowFrame: CGRect,
        xNormalized: CGFloat,
        topY: CGFloat = 0.30,
        bottomY: CGFloat = 0.72,
        upFirstWhenMissing: Bool = false,
        maxSwipes: Int = 6
    ) -> Bool {
        var pos = viewportPosition(of: element, in: windowFrame)
        if pos == .hittable {
            return true
        }
        let topPt = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: topY))
        let bottomPt = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: bottomY))
        // Safe mid-sheet drag bounds for scrolling UP (finger moves downward) so we never
        // grab the modal sheet header or trigger iOS interactive pull-to-dismiss on iPhone.
        let safeDownStart = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: max(topY, 0.36)))
        let safeDownEnd = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: min(bottomY, 0.68)))

        let firstScrollUp: Bool
        switch pos {
        case .above: firstScrollUp = true
        case .below: firstScrollUp = false
        default: firstScrollUp = upFirstWhenMissing
        }

        // Phase 1: move in the known or primary direction, homing dynamically if we overshoot.
        var scrollingUp = firstScrollUp
        var flippedOnce = false
        for _ in 0..<(maxSwipes + 2) {
            if scrollingUp {
                fastDrag(from: safeDownStart, to: safeDownEnd, hold: 0.06)
            } else {
                fastDrag(from: bottomPt, to: topPt, hold: 0.03)
            }
            pos = viewportPosition(of: element, in: windowFrame)
            if pos == .hittable {
                return true
            }
            if pos == .above && !scrollingUp {
                scrollingUp = true
                flippedOnce = true
            } else if pos == .below && scrollingUp {
                scrollingUp = false
                flippedOnce = true
            }
        }
        // Phase 2: only if element was never seen (lazy off-screen) and we haven't tried the opposite direction.
        if !flippedOnce && pos == .missing {
            let oppositeUp = !firstScrollUp
            for _ in 0..<maxSwipes {
                if oppositeUp {
                    fastDrag(from: safeDownStart, to: safeDownEnd, hold: 0.06)
                } else {
                    fastDrag(from: bottomPt, to: topPt, hold: 0.03)
                }
                pos = viewportPosition(of: element, in: windowFrame)
                if pos == .hittable {
                    return true
                }
                if (oppositeUp && pos == .below) || (!oppositeUp && pos == .above) {
                    break
                }
            }
        }
        return element.exists
    }

    private func scrollToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.5,
            maxSwipes: maxSwipes
        )
    }

    private func selectCurve90C() {
        tapNav("curves")
        let searchField = app.textFields["curve_search_field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("factory-v3-014\n")
        dismissKeyboardIfPresent()
        let row = app.buttons["curve_row_factory-v3-014"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Expected factory-v3-014 curve row")
        if !row.isHittable {
            // Dismiss landscape software keyboard if Return did not close it.
            let doneBtn = app.keyboards.buttons["Search"]
            if doneBtn.exists { doneBtn.tap() }
        }
        row.tap()
        let selectBtn = app.buttons["curve_select_active_button"]
        let foundSelect = scrollInRightPaneToElement(selectBtn, maxSwipes: 6) || scrollToElement(selectBtn, maxSwipes: 4)
        XCTAssertTrue(foundSelect, "Expected curve select button")
        selectBtn.tap()
        tapNav("brew")
    }

    func testFullMockBrewPreheatExtractionHistoryAndDiagnosticsFlow() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp()

        // 1. Verify landscape Rail navigation & Boiler dial in-place readback (0pt layout shift).
        let railCard = app.otherElements["preheat_rail_card"]
        XCTAssertTrue(railCard.waitForExistence(timeout: 8), "Expected landscape rail preheat card")

        let dialFace = app.otherElements["brew_dial_face"]
        let targetText = app.staticTexts["brew_dial_target_text"]
        let plusButton = app.buttons["brew_dial_plus"]
        let minusButton = app.buttons["brew_dial_minus"]
        XCTAssertTrue(targetText.waitForExistence(timeout: 5))
        XCTAssertTrue(plusButton.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(plusButton.frame.width, 47.5)
        XCTAssertGreaterThanOrEqual(plusButton.frame.height, 47.5)

        let beforeTarget = targetText.label
        let beforeDialFrame = dialFace.exists ? dialFace.frame : targetText.frame
        plusButton.tap()
        let expectedNext = beforeTarget.contains("93") ? "94 °C" : beforeTarget
        let updated = NSPredicate(format: "label != %@", beforeTarget)
        expectation(for: updated, evaluatedWith: targetText)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(targetText.label.contains("94") || targetText.label != beforeTarget, "Expected in-place readback update, got \(targetText.label) vs \(expectedNext)")
        let afterDialFrame = dialFace.exists ? dialFace.frame : targetText.frame
        XCTAssertEqual(afterDialFrame.minY, beforeDialFrame.minY, accuracy: 0.5, "Boiler dial must not shift vertically on adjustment")
        XCTAssertEqual(afterDialFrame.height, beforeDialFrame.height, accuracy: 0.5)
        minusButton.tap()
        sleep(1)

        // 2. Verify Mock scale hardware tare button is enabled and zeroes scale reading.
        let tareButton = app.buttons["home_tare_button"]
        XCTAssertTrue(scrollToElement(tareButton), "Expected home tare button")
        XCTAssertTrue(tareButton.isEnabled, "Mock scale tare button must be enabled")
        tareButton.tap()
        sleep(1)

        // 3. Select a 90°C curve so starting preheat enters `.warming` from 93°C, then verify 0pt rail card invariant.
        selectCurve90C()
        let standbyRailFrame = railCard.frame
        let startPreheat = app.buttons["home_start_preheat_button"]
        XCTAssertTrue(scrollToElement(startPreheat), "Expected start preheat button")
        startPreheat.tap()
        let preheatStartedAt = Date()

        let railAction = app.buttons["preheat_rail_action"]
        let warmingPred = NSPredicate(format: "label CONTAINS '取消' OR label CONTAINS 'Cancel'")
        expectation(for: warmingPred, evaluatedWith: railAction)
        waitForExpectations(timeout: 5)

        let warmingRailFrame = railCard.frame
        XCTAssertEqual(warmingRailFrame.height, standbyRailFrame.height, accuracy: 0.5, "Preheat rail card must keep 0pt height delta")
        XCTAssertEqual(warmingRailFrame.width, standbyRailFrame.width, accuracy: 0.5, "Preheat rail card must keep 0pt width delta")
        XCTAssertEqual(warmingRailFrame.minY, standbyRailFrame.minY, accuracy: 0.5, "Preheat rail card must keep 0pt vertical origin delta")
        attachScreenshot("01-rail-preheat-warming-zh")

        // Cross-page navigation keeps preheat card alive with identical geometry, then cancel if still warming.
        tapNav("curves")
        XCTAssertEqual(railCard.frame.height, standbyRailFrame.height, accuracy: 0.5)
        // Mock linear ramp cools 93°C -> 90°C over 5.0s; ensure >=3.6s elapsed (<=90.84°C <= target + 1.0°C)
        // before canceling so the idle Extraction screen does not legitimately trigger Studio P4 coolingGuide.
        let preheatElapsed = Date().timeIntervalSince(preheatStartedAt)
        if preheatElapsed < 3.6 {
            settle(3.6 - preheatElapsed)
        }
        if railAction.label.contains("取消") || railAction.label.contains("Cancel") {
            railAction.tap()
            sleep(1)
        }
        tapNav("brew")

        // 4. Open Live Extraction screen: idle Dynamic Island must be hidden (0pt).
        let openExt = app.buttons["home_open_extraction"]
        XCTAssertTrue(scrollToElement(openExt), "Expected open extraction button")
        openExt.tap()

        let startExt = app.buttons["extraction_start_button"]
        XCTAssertTrue(startExt.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["extraction_dynamic_island"].exists, "Dynamic Island must stay 0pt when idle")

        // 5. Mock fault panel: read-only software tare banner & C11 blocking alarm.
        let mockToggle = app.buttons["extraction_mock_inject_toggle"]
        XCTAssertTrue(mockToggle.waitForExistence(timeout: 5))
        mockToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let toggleReadOnly = app.buttons["mock_toggle_readonly_scale"]
        XCTAssertTrue(scrollExtractionScrollViewToElement(toggleReadOnly))
        toggleReadOnly.tap()
        XCTAssertTrue(app.descendants(matching: .any)["extraction_readonly_tare_banner"].waitForExistence(timeout: 3))
        toggleReadOnly.tap()
        sleep(1)

        let injectC11 = app.buttons["mock_inject_c11"]
        XCTAssertTrue(scrollExtractionScrollViewToElement(injectC11))
        injectC11.tap()
        XCTAssertTrue(app.descendants(matching: .any)["extraction_dynamic_island"].waitForExistence(timeout: 4), "C11 alarm must surface in Dynamic Island")
        XCTAssertFalse(startExt.isEnabled, "C11 blocking alarm must block extraction start")
        let clearAlarm = app.buttons["mock_clear_alarm"]
        XCTAssertTrue(scrollExtractionScrollViewToElement(clearAlarm))
        clearAlarm.tap()
        sleep(1)
        XCTAssertTrue(startExt.isEnabled)

        // 6. Start extraction via 2-step confirmation, verify emergency stop size/safe-area & live plotting, then emergency stop.
        startExt.tap()
        let startPredicate = NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")
        let confirmSheetBtn = app.sheets.buttons.matching(startPredicate).firstMatch
        let confirmAlertBtn = app.alerts.buttons.matching(startPredicate).firstMatch
        if confirmSheetBtn.waitForExistence(timeout: 2) {
            confirmSheetBtn.tap()
        } else if confirmAlertBtn.waitForExistence(timeout: 2) {
            confirmAlertBtn.tap()
        } else {
            // iPad confirmationDialog renders as popover button collection
            let anyStart = app.buttons.matching(startPredicate).element(boundBy: 0)
            XCTAssertTrue(anyStart.waitForExistence(timeout: 3))
            anyStart.tap()
        }

        let stopBtn = app.buttons["extraction_emergency_stop"]
        XCTAssertTrue(stopBtn.waitForExistence(timeout: 5), "Emergency Stop button must appear during extraction")
        XCTAssertGreaterThanOrEqual(stopBtn.frame.width, 48.0)
        XCTAssertGreaterThanOrEqual(stopBtn.frame.height, 55.5)
        XCTAssertLessThanOrEqual(stopBtn.frame.maxY, app.windows.firstMatch.frame.maxY + 0.5)
        sleep(2)
        attachScreenshot("02-extraction-running")

        stopBtn.tap()
        XCTAssertTrue(startExt.waitForExistence(timeout: 5), "Extraction should return to idle after stop")

        // 7. Inject UNKNOWN outcome -> verify island & manual acknowledge unlocks.
        let injectUnknown = app.buttons["mock_inject_unknown"]
        XCTAssertTrue(scrollExtractionScrollViewToElement(injectUnknown))
        injectUnknown.tap()
        let ackUnknown = app.buttons["extraction_acknowledge_unknown"]
        XCTAssertTrue(ackUnknown.waitForExistence(timeout: 4), "UNKNOWN state must expose manual acknowledge")
        XCTAssertTrue(app.descendants(matching: .any)["extraction_dynamic_island"].exists)
        attachScreenshot("03-extraction-unknown")
        ackUnknown.tap()
        XCTAssertTrue(startExt.waitForExistence(timeout: 4), "Manual acknowledge should clear UNKNOWN in mock")

        // 8. Navigate to History -> verify ended shot & scale disclaimer banner.
        let backBtn = app.buttons["extraction_back_button"]
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
        }
        tapNav("history")
        let disclaimer = app.descendants(matching: .any)["history_scale_disclaimer_banner"]
        XCTAssertTrue(scrollInRightPaneToElement(disclaimer) || scrollToElement(disclaimer), "Expected saved mock shot and scale disclaimer in History")
        let sampleCountText = app.staticTexts["history_sample_count_value"]
        XCTAssertTrue(sampleCountText.waitForExistence(timeout: 4), "Expected sample count tile in History detail")
        let nonZeroSamples = NSPredicate(format: "label != '0' AND label != '…'")
        expectation(for: nonZeroSamples, evaluatedWith: sampleCountText)
        waitForExpectations(timeout: 5)
        attachScreenshot("04-history-detail")

        // 9. Navigate to Settings -> export Diagnostics ZIP.
        tapNav("settings")
        let exportBtn = app.buttons["settings_export_diagnostics"]
        XCTAssertTrue(scrollToElement(exportBtn), "Expected Export Diagnostics button")
        exportBtn.tap()
        let shareLink = app.buttons["settings_diagnostics_share_link"]
        let shareOther = app.otherElements["settings_diagnostics_share_link"]
        let exported = shareLink.waitForExistence(timeout: 6) || shareOther.waitForExistence(timeout: 2)
        XCTAssertTrue(exported, "Diagnostics ZIP export should surface ShareLink")
        attachScreenshot("05-settings-diagnostics-exported")
    }

    func testBilingualEnglishAndLargeFontScaleVisualResilience() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp()

        // Switch to Large (1.1x) font via Preview -> Apply (idempotent even if a prior run left Large active),
        // and switch language to English.
        tapNav("settings")
        let fontPicker = app.segmentedControls["settings_font_picker"]
        XCTAssertTrue(scrollToElement(fontPicker), "Expected font size segmented picker")
        if fontPicker.buttons.element(boundBy: 2).isSelected {
            fontPicker.buttons.element(boundBy: 0).tap()
            let resetApply = app.buttons["settings_font_apply"]
            XCTAssertTrue(scrollToElement(resetApply), "Previewing 0.9x font must show Apply button")
            resetApply.tap()
            sleep(1)
        }
        XCTAssertTrue(scrollToElement(fontPicker))
        fontPicker.buttons.element(boundBy: 2).tap()

        let applyFont = app.buttons["settings_font_apply"]
        XCTAssertTrue(scrollToElement(applyFont), "Previewing 1.1x font must show Apply button before persisting")
        applyFont.tap()
        sleep(1)

        let langPicker = app.segmentedControls["settings_language_picker"]
        XCTAssertTrue(scrollToElement(langPicker), "Expected language segmented picker")
        langPicker.buttons["English"].tap()
        sleep(1)

        // Select 90°C curve and inspect Landscape Home + Rail Preheat in English 1.1x (triggers 164pt dial on iPhone landscape!).
        selectCurve90C()
        sleep(1)
        XCTAssertEqual(app.keyboards.count, 0, "Software keyboard must be dismissed when switching away from Curves search")
        let railCard = app.otherElements["preheat_rail_card"]
        XCTAssertTrue(railCard.waitForExistence(timeout: 6))
        let standbyFrame = railCard.frame
        attachScreenshot("06-home-landscape-en-large")

        let startPreheat = app.buttons["home_start_preheat_button"]
        XCTAssertTrue(scrollToElement(startPreheat))
        startPreheat.tap()
        let railAction = app.buttons["preheat_rail_action"]
        let cancelPred = NSPredicate(format: "label CONTAINS 'Cancel'")
        expectation(for: cancelPred, evaluatedWith: railAction)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(railCard.frame.height, standbyFrame.height, accuracy: 0.5, "EN 1.1x preheat rail card must maintain 0pt height delta")
        attachScreenshot("07-preheat-landscape-en-large")
        if railAction.label.contains("Cancel") || railAction.label.contains("取消") {
            railAction.tap()
            sleep(1)
        }

        // Rotate to Portrait and verify bottom-bar shell, safe areas, and extraction dock in EN 1.1x.
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        attachScreenshot("08-home-portrait-en-large")

        let openExt = app.buttons["home_open_extraction"]
        XCTAssertTrue(scrollToElement(openExt))
        openExt.tap()
        let startBtn = app.buttons["extraction_start_button"]
        XCTAssertTrue(startBtn.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(startBtn.frame.height, 55.5)
        XCTAssertLessThanOrEqual(startBtn.frame.maxY, app.windows.firstMatch.frame.maxY + 0.5)
        attachScreenshot("09-extraction-portrait-en-large")

        // Restore Chinese + Medium font so simulator sandbox remains clean.
        let backBtn = app.buttons["extraction_back_button"]
        if backBtn.exists && backBtn.isHittable { backBtn.tap() }
        tapNav("settings")
        let langPickerRestore = app.segmentedControls["settings_language_picker"]
        if scrollToElement(langPickerRestore) {
            langPickerRestore.buttons.element(boundBy: 0).tap()
        }
        let fontPickerRestore = app.segmentedControls["settings_font_picker"]
        if scrollToElement(fontPickerRestore) {
            fontPickerRestore.buttons.element(boundBy: 1).tap()
            if app.buttons["settings_font_apply"].waitForExistence(timeout: 2) {
                app.buttons["settings_font_apply"].tap()
            }
        }
    }

    // MARK: - M2 Daily Driver Cross-Tab E2E & Visual QA Capture

    private var deviceLandscapePrefix: String {
        if !isPadDevice { return "iphone_landscape" }
        let frame = app.windows.firstMatch.frame
        return max(frame.width, frame.height) > 1250 ? "ipad" : "ipad11"
    }

    private var isIPad11Device: Bool {
        isPadDevice && deviceLandscapePrefix == "ipad11"
    }

    private var devicePortraitPrefix: String {
        isPadDevice ? "ipad11_portrait" : "iphone_portrait"
    }

    private var isPadDevice: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private func settle(_ seconds: TimeInterval = 0.8) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func attachQAScreenshot(_ name: String) {
        settle(0.15)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissKeyboardIfPresent() {
        if app.keyboards.count > 0 {
            let dismissKey = app.keyboards.buttons.matching(
                NSPredicate(format: "label IN {'Done', 'Return', '完成', '搜索', 'Search', 'Go', 'Hide keyboard', '换行', 'return', 'done'}")
            ).firstMatch
            if dismissKey.exists && dismissKey.isHittable {
                dismissKey.tap()
                settle(0.1)
                return
            }
            let hideKey = app.keyboards.buttons.matching(identifier: "Dismiss").firstMatch
            if hideKey.exists && hideKey.isHittable {
                hideKey.tap()
                settle(0.1)
                return
            }
            let navTitle = app.navigationBars.firstMatch
            if navTitle.exists && navTitle.isHittable {
                navTitle.tap()
                settle(0.1)
            }
        }
    }

    private func closeTopModalSheet() {
        let closeBtn = app.navigationBars.buttons.matching(
            NSPredicate(format: "label IN {'关闭', 'Close', '取消', 'Cancel'}")
        ).firstMatch
        if waitForElement(closeBtn, timeout: 3) && closeBtn.isHittable {
            closeBtn.tap()
            settle(0.15)
            return
        }
        let firstNavBtn = app.navigationBars.buttons.element(boundBy: 0)
        if firstNavBtn.exists && firstNavBtn.isHittable {
            firstNavBtn.tap()
            settle(0.15)
            return
        }
        app.swipeDown()
        settle(0.15)
    }

    private func scrollInRightPaneToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.72,
            maxSwipes: maxSwipes
        )
    }

    private func scrollInLeftPaneToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.32,
            maxSwipes: maxSwipes
        )
    }

    private func scrollCenterToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            maxSwipes: maxSwipes
        )
    }

    private func runQuickMockExtraction(durationSeconds: TimeInterval = 2.0) {
        let openExt = button("home_open_extraction")
        if scrollToElement(openExt) {
            openExt.tap()
        }
        let startExt = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startExt, timeout: 5), "Expected extraction start button")
        if !startExt.isEnabled {
            // Ensure clean state before starting mock extraction.
            let backBtn = button("extraction_back_button")
            if backBtn.exists && backBtn.isHittable { backBtn.tap() }
            return
        }
        startExt.tap()
        let startPredicate = NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")
        let confirmSheetBtn = app.sheets.buttons.matching(startPredicate).firstMatch
        let confirmAlertBtn = app.alerts.buttons.matching(startPredicate).firstMatch
        let confirmPopoverBtn = app.popovers.buttons.matching(startPredicate).firstMatch
        var confirmed = false
        let confirmDeadline = Date().addingTimeInterval(4.0)
        while Date() < confirmDeadline {
            if confirmSheetBtn.exists {
                confirmSheetBtn.tap()
                confirmed = true
                break
            }
            if confirmAlertBtn.exists {
                confirmAlertBtn.tap()
                confirmed = true
                break
            }
            if confirmPopoverBtn.exists {
                confirmPopoverBtn.tap()
                confirmed = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        }
        if !confirmed {
            let fallbackBtn = app.buttons.matching(startPredicate).element(boundBy: 0)
            XCTAssertTrue(waitForElement(fallbackBtn, timeout: 2), "Expected start confirmation button")
            fallbackBtn.tap()
        }

        let stopBtn = button("extraction_emergency_stop")
        XCTAssertTrue(waitForElement(stopBtn, timeout: 5), "Expected emergency stop during mock extraction")
        settle(durationSeconds)
        stopBtn.tap()
        XCTAssertTrue(waitForElement(startExt, timeout: 6), "Expected extraction to return idle after stop")
    }

    private func setDarkMode(_ enabled: Bool) {
        tapNav("settings")
        let darkToggle = app.switches.matching(
            NSPredicate(format: "label == '深色模式' OR label == 'Dark mode'")
        ).firstMatch
        let found = scrollInLeftPaneToElement(darkToggle, maxSwipes: 6) || scrollToElement(darkToggle, maxSwipes: 6)
        guard found, darkToggle.exists else { return }
        let isOn = (darkToggle.value as? String) == "1"
        if isOn != enabled {
            darkToggle.tap()
            settle(0.5)
        }
    }

    private func bindHomePresetSlotsIfEmpty() {
        let slots: [(letter: String, slotIndex: Int, curveId: String)] = [
            ("A", 1, "factory-v3-001"),
            ("B", 2, "factory-v3-002"),
            ("C", 3, "factory-v3-003"),
            ("D", 4, "factory-v3-004"),
        ]
        var missing: [(slotIndex: Int, curveId: String)] = []
        for entry in slots {
            let btn = app.buttons["home_preset_slot_\(entry.letter)"]
            _ = scrollCenterToElement(btn, maxSwipes: 3)
            if btn.exists && (btn.label.contains("未绑定") || btn.label.contains("Empty")) {
                missing.append((entry.slotIndex, entry.curveId))
            }
        }
        guard !missing.isEmpty else { return }

        tapNav("curves")
        let allScopeBtn = app.buttons.matching(
            NSPredicate(format: "label == '全部' OR label == 'All'")
        ).firstMatch
        if allScopeBtn.waitForExistence(timeout: 3) && allScopeBtn.isHittable {
            allScopeBtn.tap()
            settle(0.3)
        }
        for entry in missing {
            let row = app.buttons["curve_row_\(entry.curveId)"]
            if scrollInLeftPaneToElement(row, maxSwipes: 4) && row.isHittable {
                row.tap()
                settle(0.3)
                let slotPredicate = NSPredicate(
                    format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label == %@",
                    "槽位 \(entry.slotIndex)",
                    "slot \(entry.slotIndex)",
                    "S\(entry.slotIndex)"
                )
                let slotBtn = app.buttons.matching(slotPredicate).firstMatch
                if scrollInRightPaneToElement(slotBtn, maxSwipes: 4) && slotBtn.isHittable {
                    slotBtn.tap()
                    settle(0.3)
                }
            }
        }
        tapNav("brew")
        settle(0.5)
    }

    func testM2DailyDriverWorkflowsAcrossTabs() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp()
        settle(1.0)
        let landscapePrefix = deviceLandscapePrefix
        let capturePortrait = !isPadDevice || isIPad11Device
        let portraitPrefix = devicePortraitPrefix

        // Ensure Chinese + Medium + Studio Light + Solid baseline for consistent screenshots
        setDarkMode(false)
        let langPickerInit = app.segmentedControls["settings_language_picker"]
        if scrollInRightPaneToElement(langPickerInit) {
            langPickerInit.buttons.element(boundBy: 0).tap()
        }
        let fontPickerInit = app.segmentedControls["settings_font_picker"]
        if scrollInLeftPaneToElement(fontPickerInit) {
            if !fontPickerInit.buttons.element(boundBy: 1).isSelected {
                fontPickerInit.buttons.element(boundBy: 1).tap()
                let applyBtn = app.buttons["settings_font_apply"]
                if applyBtn.waitForExistence(timeout: 2) && applyBtn.isHittable {
                    applyBtn.tap()
                }
            }
        }
        let solidInit = app.buttons["settings_wallpaper_mode_solid"]
        if scrollInLeftPaneToElement(solidInit) && solidInit.isHittable {
            solidInit.tap()
        }

        // 0. M3 Home Studio Light: verify [A–D] preset strip & capture clean Solid Studio Light Home
        tapNav("brew")
        settle(0.6)
        bindHomePresetSlotsIfEmpty()
        for letter in ["A", "B", "C", "D"] {
            let slotBtn = app.buttons["home_preset_slot_\(letter)"]
            XCTAssertTrue(
                scrollCenterToElement(slotBtn, maxSwipes: 4) && slotBtn.exists,
                "Expected Home [A–D] preset slot \(letter)"
            )
        }
        let slotB = app.buttons["home_preset_slot_B"]
        if slotB.isHittable {
            slotB.tap()
            settle(0.4)
        }
        let slotA = app.buttons["home_preset_slot_A"]
        if scrollCenterToElement(slotA, maxSwipes: 3) && slotA.isHittable {
            slotA.tap()
            settle(0.4)
        }
        attachQAScreenshot("\(landscapePrefix)_00_home_studio_light")

        // 1. Curves M2: create custom curve -> capture editor & library -> share poster -> import UI -> 6s undo delete
        tapNav("curves")
        let newCustomBtn = app.buttons["curves_new_custom_button"]
        XCTAssertTrue(newCustomBtn.waitForExistence(timeout: 5), "Expected New Custom Curve button")
        newCustomBtn.tap()

        let saveCustomBtn = app.buttons["custom_curve_save_button"]
        XCTAssertTrue(saveCustomBtn.waitForExistence(timeout: 5), "Expected Custom Curve editor save button")
        attachQAScreenshot("\(landscapePrefix)_03_custom_curve_editor")

        XCTAssertTrue(scrollCenterToElement(saveCustomBtn, maxSwipes: 10), "Expected Save button reachable in Custom Curve editor")
        saveCustomBtn.tap()
        settle(0.6)

        // Filter to Custom scope so the newly saved draft-* row is at index 0 (not below 100 lazy factory rows).
        let customScopeBtn = app.buttons.matching(
            NSPredicate(format: "label == '自建' OR label == 'Custom'")
        ).firstMatch
        XCTAssertTrue(customScopeBtn.waitForExistence(timeout: 5), "Expected Custom scope filter button")
        customScopeBtn.tap()
        settle(0.5)

        let customRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'curve_row_draft-'")).firstMatch
        XCTAssertTrue(customRow.waitForExistence(timeout: 6), "Saved custom curve must appear in library")
        customRow.tap()
        settle(0.5)
        attachQAScreenshot("\(landscapePrefix)_02_curves_library")

        // Open CurveShare poster workbench on the custom curve
        let curveShareBtn = app.buttons["curves_share_button"]
        if scrollInRightPaneToElement(curveShareBtn) {
            curveShareBtn.tap()
            let themePicker = app.segmentedControls["curve_share_theme_picker"]
            XCTAssertTrue(themePicker.waitForExistence(timeout: 5), "Expected CurveShare theme picker")
            settle(1.2)
            attachQAScreenshot("\(landscapePrefix)_04_curve_share_poster")
            if isIPad11Device {
                let win = app.windows.firstMatch
                let dragStart = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                let dragEnd = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
                settle(0.6)
                attachQAScreenshot("ipad11_04b_curve_share_poster_qr")
            }
            closeTopModalSheet()
        }

        // Verify Curve Import UI opens cleanly with paste/decode controls
        let importBtn = app.buttons["curves_import_button"]
        XCTAssertTrue(importBtn.waitForExistence(timeout: 5), "Expected Curve Import button")
        importBtn.tap()
        XCTAssertTrue(app.descendants(matching: .any)["curve_import_text_field"].waitForExistence(timeout: 5), "Expected Curve Import paste field")
        XCTAssertTrue(app.buttons["curve_import_decode_button"].waitForExistence(timeout: 3), "Expected Curve Import decode button")
        closeTopModalSheet()

        // Verify 6s undo delete flow restores soft-deleted custom curve
        customRow.tap()
        let deleteCustomBtn = app.buttons.matching(
            NSPredicate(format: "label == '删除自定义曲线' OR label == 'Delete Custom Curve'")
        ).firstMatch
        XCTAssertTrue(scrollInRightPaneToElement(deleteCustomBtn), "Expected delete button for custom curve")
        deleteCustomBtn.tap()
        let confirmDelete = app.sheets.buttons.matching(
            NSPredicate(format: "label CONTAINS '删除' OR label CONTAINS 'Delete'")
        ).firstMatch
        let popoverDelete = app.buttons.matching(
            NSPredicate(format: "(label CONTAINS '6秒' OR label CONTAINS '6s' OR label == '删除' OR label == 'Delete')")
        ).firstMatch
        if confirmDelete.waitForExistence(timeout: 3) {
            confirmDelete.tap()
        } else if popoverDelete.waitForExistence(timeout: 3) {
            popoverDelete.tap()
        }
        let undoBtn = app.buttons["curves_undo_delete_button"]
        XCTAssertTrue(undoBtn.waitForExistence(timeout: 4), "Expected 6s persistent undo delete banner")
        undoBtn.tap()
        XCTAssertTrue(customRow.waitForExistence(timeout: 5), "Undo must restore the soft-deleted custom curve")

        // 2. Beans M2: add batch (250g) -> Today Menu -> prepare dose -> confirm NO immediate deduction
        tapNav("beans")
        let addBatchBtn = app.buttons["beans_add_batch_button"]
        XCTAssertTrue(addBatchBtn.waitForExistence(timeout: 5), "Expected Beans Add Batch button")
        addBatchBtn.tap()

        let batchNameField = app.textFields["beans_batch_name_field"]
        XCTAssertTrue(batchNameField.waitForExistence(timeout: 5), "Expected Bean Name field")
        batchNameField.tap()
        batchNameField.typeText("Ethiopia QA")

        let batchWeightField = app.textFields["beans_batch_weight_field"]
        XCTAssertTrue(batchWeightField.exists, "Expected Bean Weight field")
        batchWeightField.tap()
        if let currentVal = batchWeightField.value as? String, currentVal.isEmpty {
            batchWeightField.typeText("250")
        }
        dismissKeyboardIfPresent()

        let saveBatchBtn = app.buttons["beans_batch_save_button"]
        XCTAssertTrue(saveBatchBtn.waitForExistence(timeout: 4), "Expected Save Bean Batch button")
        saveBatchBtn.tap()

        let beanRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'beans_row_'")).firstMatch
        XCTAssertTrue(beanRow.waitForExistence(timeout: 6), "Expected newly saved bean batch row")
        beanRow.tap()

        let todayMenuToggle = app.buttons["beans_today_menu_toggle"]
        XCTAssertTrue(todayMenuToggle.waitForExistence(timeout: 4), "Expected Today Menu toggle")
        todayMenuToggle.tap()
        settle(0.6)
        attachQAScreenshot("\(landscapePrefix)_05_beans_workbench")

        // M3 Studio OLED Dark visual QA: capture Home Dark & Morandi Today Bean Menu Dark, then restore Light
        setDarkMode(true)
        tapNav("brew")
        settle(0.6)
        attachQAScreenshot("\(landscapePrefix)_00b_home_studio_dark")
        tapNav("beans")
        settle(0.6)
        attachQAScreenshot("\(landscapePrefix)_05b_beans_today_menu_dark")
        setDarkMode(false)
        tapNav("beans")
        settle(0.5)

        // Prepare dose (default 18g) and assert balance stays 250 g (delayed deduction!)
        let prepareDoseBtn = app.buttons["beans_prepare_dose_button"]
        XCTAssertTrue(scrollInRightPaneToElement(prepareDoseBtn), "Expected Prepare Dose button")
        prepareDoseBtn.tap()
        let clearPreparedBtn = app.buttons["beans_clear_prepared_button"]
        XCTAssertTrue(clearPreparedBtn.waitForExistence(timeout: 5), "Expected prepared dose banner after Prepare Dose")
        let rowTextBeforeBrew = beanRow.label
        XCTAssertFalse(rowTextBeforeBrew.contains("232"), "Stock must NOT be deducted immediately on Prepare Dose (got \(rowTextBeforeBrew))")
        XCTAssertTrue(
            rowTextBeforeBrew.contains("250") || app.staticTexts.matching(NSPredicate(format: "label CONTAINS '250'")).firstMatch.exists,
            "Stock balance must remain 250 g before real extraction completes"
        )

        // 3. Mock Extractions -> History + Brew Journal + 5-Metric Comparison + ShotShare/CSV
        tapNav("brew")
        runQuickMockExtraction(durationSeconds: 2.0)
        let backAfterFirst = app.buttons["extraction_back_button"]
        if backAfterFirst.exists && backAfterFirst.isHittable { backAfterFirst.tap() }
        settle(0.5)
        runQuickMockExtraction(durationSeconds: 2.0)
        let backAfterSecond = app.buttons["extraction_back_button"]
        if backAfterSecond.exists && backAfterSecond.isHittable { backAfterSecond.tap() }

        tapNav("history")
        let disclaimer = app.descendants(matching: .any)["history_scale_disclaimer_banner"]
        XCTAssertTrue(scrollInRightPaneToElement(disclaimer), "Expected history scale disclaimer banner")
        let sampleCountText = app.staticTexts["history_sample_count_value"]
        XCTAssertTrue(sampleCountText.waitForExistence(timeout: 5), "Expected sample count tile")
        let nonZeroSamples = NSPredicate(format: "label != '0' AND label != '…'")
        expectation(for: nonZeroSamples, evaluatedWith: sampleCountText)
        waitForExpectations(timeout: 6)
        attachQAScreenshot("\(landscapePrefix)_06_history_journal")

        // Open DualShotComparison & verify M5a 6-metric comparison (includes WATER_FLOW, strictly excludes cup FLOW)
        let compareBtn = app.buttons["history_compare_button"]
        XCTAssertTrue(scrollInRightPaneToElement(compareBtn), "Expected History Compare button")
        compareBtn.tap()
        let compareSeriesBtn = app.buttons["comparison_series_selector_button"]
        XCTAssertTrue(compareSeriesBtn.waitForExistence(timeout: 5), "Expected DualShotComparison series selector button")
        let metricsContainer = app.descendants(matching: .any)["comparison_5_metrics_container"]
        XCTAssertTrue(scrollToElement(metricsContainer, maxSwipes: 6), "Expected DualShotComparison metrics container")
        let forbiddenCupFlowLabels = metricsContainer.staticTexts.matching(
            NSPredicate(format: "label == 'FLOW' OR label CONTAINS[c] '液流速' OR label CONTAINS[c] 'Cup flow' OR label CONTAINS[c] 'g/s'")
        )
        XCTAssertEqual(forbiddenCupFlowLabels.count, 0, "DualShotComparison must strictly exclude live-only cup FLOW metric")
        attachQAScreenshot("\(landscapePrefix)_07_dual_shot_comparison_5metrics")
        if isIPad11Device {
            for _ in 0..<4 {
                metricsContainer.swipeUp()
                settle(0.4)
            }
            attachQAScreenshot("ipad11_07b_dual_shot_comparison_yield")
        }
        closeTopModalSheet()

        // Open ShotShareWorkbench & verify copy note + CSV controls
        let shareBtn = app.buttons["history_share_button"]
        XCTAssertTrue(scrollInRightPaneToElement(shareBtn), "Expected History Share button")
        shareBtn.tap()
        let copyNoteBtn = app.buttons["shot_share_copy_note_button"]
        XCTAssertTrue(scrollToElement(copyNoteBtn, maxSwipes: 5), "Expected ShotShare copy note button")
        let csvBtn = app.buttons["shot_share_csv_button"]
        XCTAssertTrue(scrollToElement(csvBtn, maxSwipes: 5), "Expected ShotShare CSV export button")
        settle(1.4)
        attachQAScreenshot("\(landscapePrefix)_08_shot_share_poster")
        if isIPad11Device {
            let shotThemePicker = app.segmentedControls["shot_share_theme_picker"]
            if scrollCenterToElement(shotThemePicker, maxSwipes: 4) {
                shotThemePicker.buttons.element(boundBy: 1).tap()
                settle(1.2)
                let win = app.windows.firstMatch
                let dragTop = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
                let dragBottom = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
                dragTop.press(forDuration: 0.05, thenDragTo: dragBottom)
                settle(0.8)
                attachQAScreenshot("ipad11_08b_shot_share_obsidian_poster")
                // Restore Porcelain so sandbox stays clean
                if scrollCenterToElement(shotThemePicker, maxSwipes: 4) {
                    shotThemePicker.buttons.element(boundBy: 0).tap()
                    settle(0.4)
                }
            }
        }
        closeTopModalSheet()

        // 4. Settings M2: Mist wallpaper + mask slider + 14-clip audio preview + backup controls
        tapNav("settings")
        let mistBtn = app.buttons["settings_wallpaper_mode_mist"]
        XCTAssertTrue(scrollInLeftPaneToElement(mistBtn), "Expected Mist wallpaper button")
        mistBtn.tap()
        settle(0.5)

        let maskSlider = app.sliders["settings_wallpaper_mask_slider"]
        XCTAssertTrue(scrollInLeftPaneToElement(maskSlider), "Expected wallpaper mask slider")
        maskSlider.adjust(toNormalizedSliderPosition: 0.5)
        settle(0.4)

        let feedbackToggle = app.switches["settings_brew_feedback_toggle"]
        XCTAssertTrue(scrollInRightPaneToElement(feedbackToggle), "Expected brew feedback toggle")
        if let rawVal = feedbackToggle.value as? String, rawVal == "0" {
            feedbackToggle.tap()
            settle(0.3)
        }
        let previewBravoBtn = app.buttons["settings_brew_feedback_preview_button"]
        XCTAssertTrue(scrollInRightPaneToElement(previewBravoBtn), "Expected Preview Bravo button")
        previewBravoBtn.tap()
        settle(0.4)

        XCTAssertTrue(scrollInRightPaneToElement(app.buttons["settings_backup_export_button"]), "Expected Backup Export button")
        XCTAssertTrue(scrollInRightPaneToElement(app.buttons["settings_backup_restore_button"]), "Expected Backup Restore button")
        XCTAssertTrue(scrollInRightPaneToElement(app.buttons["settings_backup_select_folder_button"]), "Expected Backup Folder button")
        attachQAScreenshot("\(landscapePrefix)_09_settings_wallpaper_audio_backup")

        // Home with Mist wallpaper active (seamless cross-pane backdrop!)
        tapNav("brew")
        settle(0.6)
        attachQAScreenshot("\(landscapePrefix)_01_home_mist_wallpaper")

        // 5. On iPhone 18 Pro Max and iPad Pro 11-inch, also capture Portrait M2 visual QA set
        // (verifying iPad 11-inch portrait 834pt < 840pt threshold transitions cleanly to bottom bar + single pane).
        if capturePortrait {
            XCUIDevice.shared.orientation = .portrait
            settle(1.0)
            XCTAssertTrue(app.buttons["nav_bottom_brew"].waitForExistence(timeout: 4), "Portrait layout (<840pt / portrait) must use bottom bar shell")
            attachQAScreenshot("\(portraitPrefix)_01_home_mist_wallpaper")

            tapNav("curves")
            attachQAScreenshot("\(portraitPrefix)_02_curves_library")

            tapNav("beans")
            attachQAScreenshot("\(portraitPrefix)_05_beans_workbench")

            tapNav("history")
            if !app.buttons["history_compare_button"].exists {
                let firstHistRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history_row_'")).firstMatch
                if firstHistRow.waitForExistence(timeout: 3) && firstHistRow.isHittable {
                    firstHistRow.tap()
                    settle(0.5)
                }
            }
            attachQAScreenshot("\(portraitPrefix)_06_history_journal")

            let pCompareBtn = app.buttons["history_compare_button"]
            if scrollToElement(pCompareBtn, maxSwipes: 5) {
                pCompareBtn.tap()
                let pMetrics = app.descendants(matching: .any)["comparison_5_metrics_container"]
                _ = scrollToElement(pMetrics, maxSwipes: 5)
                attachQAScreenshot("\(portraitPrefix)_07_dual_shot_comparison_5metrics")
                closeTopModalSheet()
            }

            let pShareBtn = app.buttons["history_share_button"]
            if scrollToElement(pShareBtn, maxSwipes: 5) {
                pShareBtn.tap()
                settle(1.4)
                attachQAScreenshot("\(portraitPrefix)_08_shot_share_poster")
                closeTopModalSheet()
            }

            tapNav("settings")
            _ = scrollToElement(app.buttons["settings_wallpaper_mode_mist"], maxSwipes: 5)
            attachQAScreenshot("\(portraitPrefix)_09_settings_wallpaper_audio_backup")
        }

        // Restore Wallpaper back to Solid, capture clean Portrait Studio Light Home, and clear prepared dose.
        tapNav("settings")
        let solidRestore = app.buttons["settings_wallpaper_mode_solid"]
        if scrollToElement(solidRestore, maxSwipes: 6) && solidRestore.isHittable {
            solidRestore.tap()
            settle(0.4)
        }
        if capturePortrait {
            tapNav("brew")
            settle(0.6)
            attachQAScreenshot("\(portraitPrefix)_00_home_studio_light")
        }
        tapNav("beans")
        let clearRestore = app.buttons["beans_clear_prepared_button"]
        if clearRestore.exists && clearRestore.isHittable {
            clearRestore.tap()
            settle(0.4)
        }
    }

    // MARK: - M5a Upstream Sync, #378 Smoothing Toggle, Mock 30s Left Lever & 3-Layer Bento E2E

    func testM5aUpstreamSyncSmoothingLeftLeverBentoDefaultBeanAndSixCurves() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp()
        settle(1.0)
        let landscapePrefix = deviceLandscapePrefix

        // Ensure Chinese + Medium baseline for deterministic assertions
        tapNav("settings")
        let langPickerInit = app.segmentedControls["settings_language_picker"]
        if scrollInRightPaneToElement(langPickerInit, maxSwipes: 5) {
            langPickerInit.buttons.element(boundBy: 0).tap()
            settle(0.3)
        }

        // 1. Settings left-column bottom `#378` Chart Display smoothing toggle
        let chartDisplaySection = app.descendants(matching: .any)["settings_chart_display_section"]
        let smoothingToggle = app.switches["settings_chart_smoothing_toggle"]
        XCTAssertTrue(
            scrollInLeftPaneToElement(smoothingToggle, maxSwipes: 12) || scrollToElement(smoothingToggle, maxSwipes: 12),
            "Expected settings_chart_smoothing_toggle at bottom of Settings left column"
        )
        XCTAssertTrue(chartDisplaySection.exists, "Expected settings_chart_display_section header")
        let initialSmoothing = (smoothingToggle.value as? String) ?? "1"
        XCTAssertEqual(initialSmoothing, "1", "Adaptive curve smoothing (#378) must default to ON")
        tapElementCenterOrDirect(smoothingToggle)
        settle(0.5)
        XCTAssertEqual(smoothingToggle.value as? String, "0", "Adaptive curve smoothing toggle must switch OFF")
        tapElementCenterOrDirect(smoothingToggle)
        settle(0.5)
        XCTAssertEqual(smoothingToggle.value as? String, "1", "Adaptive curve smoothing toggle must switch back ON")
        attachQAScreenshot("\(landscapePrefix)_m5a_01_settings_chart_smoothing")

        // 2. Beans 3-layer Bento (zero print placeholder), <1 cup highlight, and Default Bean flow
        tapNav("beans")
        settle(0.5)
        // Ensure inventory list mode (exit Today Menu if previously active)
        let todayToggle = app.buttons["beans_today_menu_toggle"]
        if todayToggle.waitForExistence(timeout: 4), todayToggle.isSelected {
            todayToggle.tap()
            settle(0.4)
        }

        // 2a. Add a low-stock (<1 cup: 12g vs 18g default dose) batch to verify `<1` warm-gold Bento card
        let addBatchBtn = app.buttons["beans_add_batch_button"]
        XCTAssertTrue(addBatchBtn.waitForExistence(timeout: 5), "Expected Beans Add Batch button")
        addBatchBtn.tap()

        let batchNameField = app.textFields["beans_batch_name_field"]
        XCTAssertTrue(batchNameField.waitForExistence(timeout: 5), "Expected Bean Name field")
        batchNameField.tap()
        batchNameField.typeText("Kenya M5a Low")

        let batchWeightField = app.textFields["beans_batch_weight_field"]
        XCTAssertTrue(batchWeightField.exists, "Expected Bean Weight field")
        batchWeightField.tap()
        batchWeightField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "12")
        dismissKeyboardIfPresent()

        let entryPreview = app.descendants(matching: .any)["beans_entry_cups_preview"]
        XCTAssertTrue(
            entryPreview.waitForExistence(timeout: 4),
            "Expected live cup estimate preview in Add Bean sheet"
        )
        let saveBatchBtn = app.buttons["beans_batch_save_button"]
        XCTAssertTrue(saveBatchBtn.waitForExistence(timeout: 4), "Expected Save Bean Batch button")
        saveBatchBtn.tap()
        settle(0.6)

        // Verify 3-layer Bento cards, `<1` badge, edit-only header, and ZERO print button/placeholder
        let cupMatrixCard = app.descendants(matching: .any)["beans_bento_cup_matrix_card"]
        XCTAssertTrue(
            scrollInRightPaneToElement(cupMatrixCard, maxSwipes: 5) || scrollToElement(cupMatrixCard, maxSwipes: 5),
            "Expected Bento Card 1 (dual dot-matrix cup card)"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["beans_bento_cups_value"].exists,
            "Expected dot-matrix cups value inside Bento Card 1"
        )
        let lowCupBadge = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '不足 1 杯' OR label CONTAINS '<1 cup' OR label CONTAINS '<1'")
        ).firstMatch
        XCTAssertTrue(lowCupBadge.exists, "Expected <1 cup highlight for 12g batch")

        let editBtn = app.buttons["beans_detail_edit_button"]
        XCTAssertTrue(
            scrollInRightPaneToElement(editBtn, maxSwipes: 4) || editBtn.exists,
            "Expected edit-only pencil button in Bento header"
        )
        let forbiddenPrintButtons = app.buttons.matching(
            NSPredicate(format: "identifier CONTAINS[c] 'print' OR label CONTAINS[c] '打印' OR label CONTAINS[c] 'Print'")
        )
        XCTAssertEqual(forbiddenPrintButtons.count, 0, "Bean detail must have strictly zero print button / printer placeholder")

        let freshnessCard = app.descendants(matching: .any)["beans_bento_freshness_card"]
        XCTAssertTrue(
            scrollInRightPaneToElement(freshnessCard, maxSwipes: 6) || scrollToElement(freshnessCard, maxSwipes: 6),
            "Expected Bento Card 2 (freshness progress + 3-col dates)"
        )
        let defaultLedgerCard = app.descendants(matching: .any)["beans_bento_default_ledger_card"]
        XCTAssertTrue(
            scrollInRightPaneToElement(defaultLedgerCard, maxSwipes: 6) || scrollToElement(defaultLedgerCard, maxSwipes: 6),
            "Expected Bento Card 3 (default bean + ledger)"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_02_beans_bento_low_cup")

        // 2b. Add a full 250g batch and set it as Default Extraction Bean
        XCTAssertTrue(addBatchBtn.waitForExistence(timeout: 5))
        addBatchBtn.tap()
        XCTAssertTrue(batchNameField.waitForExistence(timeout: 5))
        batchNameField.tap()
        batchNameField.typeText("Colombia M5a Default")
        dismissKeyboardIfPresent()
        XCTAssertTrue(saveBatchBtn.waitForExistence(timeout: 4))
        saveBatchBtn.tap()
        settle(0.6)

        // Clear any leftover explicit prepared dose so Default Bean resolves directly to `.defaultReady`
        let clearPreparedBtn = app.buttons["beans_clear_prepared_button"]
        if clearPreparedBtn.exists && clearPreparedBtn.isHittable {
            clearPreparedBtn.tap()
            settle(0.4)
        }

        let defaultBeanToggle = app.switches["beans_default_bean_toggle"]
        XCTAssertTrue(
            scrollInRightPaneToElement(defaultBeanToggle, maxSwipes: 8) || scrollToElement(defaultBeanToggle, maxSwipes: 8),
            "Expected Studio monochrome default bean toggle in Bento Card 3"
        )
        if (defaultBeanToggle.value as? String) != "1" {
            defaultBeanToggle.tap()
            settle(0.6)
        }
        XCTAssertEqual(defaultBeanToggle.value as? String, "1", "Default bean toggle must persist ON")
        XCTAssertTrue(
            app.buttons["beans_default_dose_chip"].waitForExistence(timeout: 4),
            "Expected default bean dose chip when default bean is active"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_03_beans_default_active")

        // 3. Extraction: Default Bean Pill, 6+1 Curve Selector, and Mock 30s Left Lever (`observeOnly` hides red stop!)
        tapNav("brew")
        let openExt = app.buttons["home_open_extraction"]
        XCTAssertTrue(scrollToElement(openExt, maxSwipes: 5), "Expected open extraction button")
        openExt.tap()

        let startExt = app.buttons["extraction_start_button"]
        XCTAssertTrue(startExt.waitForExistence(timeout: 5), "Expected idle extraction start button")

        // 3a. Verify Default Bean Pill in Extraction Header & Skip action in sheet
        let beanPill = app.buttons["extraction_header_bean_pill"]
        XCTAssertTrue(beanPill.waitForExistence(timeout: 4), "Expected Studio monochrome extraction header bean pill")
        tapElementCenterOrDirect(beanPill)
        let skipBeanBtn = app.buttons["extraction_bean_skip_button"]
        XCTAssertTrue(
            scrollCenterToElement(skipBeanBtn, maxSwipes: 4) && skipBeanBtn.exists,
            "Expected Skip-for-next-shot action in extraction default bean sheet"
        )
        closeTopModalSheet()

        // 3b. Verify 6-curve selector renders all 6 standard curves cleanly without crash or truncation
        let seriesSelectorBtn = app.buttons["chart_series_selector_button"]
        XCTAssertTrue(
            seriesSelectorBtn.waitForExistence(timeout: 4) || scrollCenterToElement(seriesSelectorBtn, maxSwipes: 4),
            "Expected 6-curve chart series selector button"
        )
        tapElementCenterOrDirect(seriesSelectorBtn)
        for metricId in [
            "chart_series_option_pressure",
            "chart_series_option_water",
            "chart_series_option_water_flow",
            "chart_series_option_flow",
            "chart_series_option_temperature",
            "chart_series_option_yield",
        ] {
            let optionBtn = app.buttons[metricId]
            XCTAssertTrue(
                optionBtn.waitForExistence(timeout: 3) || scrollCenterToElement(optionBtn, maxSwipes: 4),
                "Expected 6-curve selector option \(metricId)"
            )
        }
        // Toggle water_flow off then back on to verify live persistence without crash
        let waterFlowOpt = app.buttons["chart_series_option_water_flow"]
        tapElementCenterOrDirect(waterFlowOpt)
        settle(0.3)
        tapElementCenterOrDirect(waterFlowOpt)
        settle(0.3)
        closeTopModalSheet()

        // 3c. Trigger Mock 30s Left Lever -> verify pure left-lever `observeOnly` STRICTLY HIDES red BLE emergency stop!
        let mockLeverBtn = app.buttons["extraction_mock_manual_lever_button"]
        XCTAssertTrue(
            mockLeverBtn.waitForExistence(timeout: 4) || scrollToElement(mockLeverBtn, maxSwipes: 4),
            "Expected Mock 30s left lever simulation button"
        )
        tapElementCenterOrDirect(mockLeverBtn)

        let manualHeader = app.descendants(matching: .any)["extraction_studio_manual_header"]
        XCTAssertTrue(manualHeader.waitForExistence(timeout: 5), "Expected Studio monochrome manual header on left lever")
        let observeBar = app.descendants(matching: .any)["extraction_left_lever_observe_bar"]
        XCTAssertTrue(observeBar.waitForExistence(timeout: 5), "Expected honest monochrome observe-only bar in landscape")

        // HARDWARE SAFETY RED LINE: red BLE emergency stop MUST NOT exist during pure physical left lever
        XCTAssertFalse(
            app.buttons["extraction_emergency_stop"].exists,
            "Red BLE emergency stop MUST be strictly hidden during pure left-lever observeOnly"
        )

        // Allow Mock 30s left lever samples (`v5`, leverOpeningPercent) to accumulate for 2.2s
        settle(2.2)
        XCTAssertFalse(
            app.buttons["extraction_emergency_stop"].exists,
            "Red BLE emergency stop MUST remain strictly hidden throughout left-lever shot"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_04_mock_left_lever_observe_only")

        // Verify 6+1 curve selector now exposes the 7th monochrome `lever_opening` curve
        XCTAssertTrue(seriesSelectorBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(
            seriesSelectorBtn.label.contains("/7"),
            "Expected 6+1 curve fraction (/7) when leverOpening samples are present, got: \(seriesSelectorBtn.label)"
        )
        tapElementCenterOrDirect(seriesSelectorBtn)
        let leverOption = app.buttons["chart_series_option_lever_opening"]
        XCTAssertTrue(
            leverOption.waitForExistence(timeout: 3) || scrollCenterToElement(leverOption, maxSwipes: 5),
            "Expected 7th lever_opening option in chart series selector during left-lever shot"
        )
        closeTopModalSheet()

        // On iPhone, also verify portrait pure-left-lever collapses bottom dock while keeping red stop strictly hidden
        if !isPadDevice {
            XCUIDevice.shared.orientation = .portrait
            settle(1.0)
            XCTAssertFalse(
                app.buttons["extraction_emergency_stop"].exists,
                "iPhone portrait pure left-lever must strictly hide red BLE emergency stop"
            )
            XCTAssertFalse(
                app.descendants(matching: .any)["extraction_left_lever_observe_bar"].exists,
                "iPhone portrait pure left-lever must collapse bottom dock to give vertical height to chart"
            )
            attachQAScreenshot("iphone_portrait_m5a_04_mock_left_lever_collapsed_dock")
            XCUIDevice.shared.orientation = .landscapeLeft
            settle(1.0)
        }

        // Stop Mock 30s Left Lever and verify clean return to idle + v5 history entry
        XCTAssertTrue(mockLeverBtn.waitForExistence(timeout: 4))
        tapElementCenterOrDirect(mockLeverBtn)
        XCTAssertTrue(startExt.waitForExistence(timeout: 6), "Expected clean return to idle after stopping Mock left lever")

        let backBtn = app.buttons["extraction_back_button"]
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
            settle(0.4)
        }

        // 4. Verify saved v5 left-lever shot renders 6+1 curves cleanly in History Detail
        tapNav("history")
        settle(0.6)
        let histSampleCount = app.staticTexts["history_sample_count_value"]
        XCTAssertTrue(
            scrollInRightPaneToElement(histSampleCount, maxSwipes: 5) || histSampleCount.waitForExistence(timeout: 5),
            "Expected sample count tile in History detail"
        )
        let loadedSamplesPred = NSPredicate(format: "label != '0' AND label != '…'")
        expectation(for: loadedSamplesPred, evaluatedWith: histSampleCount)
        waitForExpectations(timeout: 6)

        let histSeriesBtn = app.buttons["chart_series_selector_button"]
        XCTAssertTrue(
            scrollInRightPaneToElement(histSeriesBtn, maxSwipes: 6) || scrollToElement(histSeriesBtn, maxSwipes: 6),
            "Expected 6+1 chart series selector in History detail"
        )
        let leverSelectorPred = NSPredicate(format: "label CONTAINS '/7'")
        expectation(for: leverSelectorPred, evaluatedWith: histSeriesBtn)
        waitForExpectations(timeout: 5)
        attachQAScreenshot("\(landscapePrefix)_m5a_05_history_v5_lever_curve")

        // Cleanup: turn off default bean toggle so simulator sandbox stays neutral
        tapNav("beans")
        let defaultCleanupToggle = app.switches["beans_default_bean_toggle"]
        if (scrollInRightPaneToElement(defaultCleanupToggle, maxSwipes: 8) || scrollToElement(defaultCleanupToggle, maxSwipes: 8)),
           (defaultCleanupToggle.value as? String) == "1"
        {
            defaultCleanupToggle.tap()
            settle(0.4)
        }
    }

    // MARK: - M5b Four-Protocol Offline Mock HOYI.AI Workbench, Proposals, Dual-Track OCR & Auto Shot Review E2E

    func testM5bFourProtocolMockAiWorkbenchProposalsDualOcrAndAutoShotReview() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        settle(0.15)
        let landscapePrefix = deviceLandscapePrefix

        // 0. Settings left-column 0 regression (`#378` Chart Display + `AiSettingsSectionCard` + reasoning effort + sub-sheets)
        tapNav("settings")
        let langPickerInit = segmented("settings_language_picker")
        if scrollInRightPaneToElement(langPickerInit, maxSwipes: 4) {
            langPickerInit.buttons.element(boundBy: 0).tap()
        }

        // Verify existing Settings left-column `#378` Chart Display control keeps 0 regression
        let smoothingToggle = switchEl("settings_chart_smoothing_toggle")
        XCTAssertTrue(
            scrollInLeftPaneToElement(smoothingToggle, maxSwipes: 10) || scrollToElement(smoothingToggle, maxSwipes: 10),
            "Existing settings_chart_smoothing_toggle must keep 0 regression"
        )

        // Verify new `AiSettingsSectionCard` sits cleanly below `chartDisplayCard` at bottom of Settings left column
        let aiSettingsOpenBtn = button("settings_ai_open_button")
        XCTAssertTrue(
            scrollInLeftPaneToElement(aiSettingsOpenBtn, maxSwipes: 4) || scrollToElement(aiSettingsOpenBtn, maxSwipes: 4),
            "Expected settings_ai_open_button at bottom of Settings left column"
        )
        XCTAssertTrue(
            anyEl("settings_ai_section").exists,
            "Expected settings_ai_section header"
        )
        XCTAssertGreaterThanOrEqual(aiSettingsOpenBtn.frame.height, 47.5, "Settings AI open button must be >= 48pt")

        // Verify persisted reasoning effort segmented control (`PreferenceGroup.aiReasoning`)
        let settingsReasoningPicker = segmented("settings_ai_reasoning_picker")
        if scrollInLeftPaneToElement(settingsReasoningPicker, maxSwipes: 3) || settingsReasoningPicker.exists {
            settingsReasoningPicker.buttons.element(boundBy: 2).tap()
            XCTAssertTrue(settingsReasoningPicker.buttons.element(boundBy: 2).isSelected, "Reasoning effort 'Max' must select")
            settingsReasoningPicker.buttons.element(boundBy: 1).tap()
            XCTAssertTrue(settingsReasoningPicker.buttons.element(boundBy: 1).isSelected, "Reasoning effort 'High' must restore")
        }

        // Open Usage directly from Settings (`initialSection == .usage`)
        let aiSettingsUsageBtn = button("settings_ai_usage_button")
        XCTAssertTrue(
            scrollInLeftPaneToElement(aiSettingsUsageBtn, maxSwipes: 3) || scrollToElement(aiSettingsUsageBtn, maxSwipes: 3),
            "Expected settings_ai_usage_button"
        )
        tapFixedButton(aiSettingsUsageBtn)
        let workbenchRoot = anyEl("ai_workbench_root")
        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from Settings Usage")
        let usageRoot = anyEl("ai_usage_sheet_root")
        XCTAssertTrue(waitForElement(usageRoot, timeout: 5), "Expected auto-presented ai_usage_sheet_root")
        let usageClose = button("ai_usage_close_button")
        XCTAssertTrue(waitForElement(usageClose, timeout: 4))
        usageClose.tap()
        closeAiWorkbenchSheet()

        // Open Provider Manager directly from Settings (`initialSection == .providerManager`)
        // and switch through ALL 4 demo Provider Profiles (OpenAI compat + Test Connection -> Claude -> Gemini -> DeepSeek V4 Pro)
        let aiSettingsProvidersBtn = button("settings_ai_providers_button")
        XCTAssertTrue(
            scrollInLeftPaneToElement(aiSettingsProvidersBtn, maxSwipes: 4) || scrollToElement(aiSettingsProvidersBtn, maxSwipes: 4),
            "Expected settings_ai_providers_button"
        )
        tapFixedButton(aiSettingsProvidersBtn)
        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from Settings Providers")
        let providerManagerRoot = anyEl("ai_provider_manager_root")
        XCTAssertTrue(waitForElement(providerManagerRoot, timeout: 5), "Expected auto-presented ai_provider_manager_root")

        // OpenAI Compatible + offline Test Connection
        let selectOpenAI = button("ai_provider_select_mock-openai-compat")
        XCTAssertTrue(scrollCenterToElement(selectOpenAI, maxSwipes: 8), "Expected OpenAI Compatible demo profile")
        selectOpenAI.tap()
        let testOpenAI = button("ai_provider_test_mock-openai-compat")
        XCTAssertTrue(scrollCenterToElement(testOpenAI, maxSwipes: 4), "Expected Test Connection button on OpenAI demo")
        testOpenAI.tap()
        XCTAssertTrue(
            waitForElement(anyEl("ai_provider_test_result_mock-openai-compat"), timeout: 4),
            "Expected instant offline test-connection result for OpenAI Compatible demo"
        )

        // Claude Native
        let selectClaude = button("ai_provider_select_mock-claude-native")
        XCTAssertTrue(scrollCenterToElement(selectClaude, maxSwipes: 8), "Expected Claude Native demo profile")
        selectClaude.tap()

        // Gemini Native
        let selectGemini = button("ai_provider_select_mock-gemini-native")
        XCTAssertTrue(scrollCenterToElement(selectGemini, maxSwipes: 8), "Expected Gemini Native demo profile")
        selectGemini.tap()

        // Scroll UP back to DeepSeek Official and switch to DeepSeek V4 Pro (non-vision, cloud OCR track)
        let selectDeepSeek = button("ai_provider_select_mock-deepseek-flash")
        XCTAssertTrue(scrollCenterUpFirstToElement(selectDeepSeek, maxSwipes: 10), "Expected DeepSeek Official demo profile")
        selectDeepSeek.tap()
        let v4ProModelBtn = button("ai_deepseek_model_deepseek-v4-pro")
        XCTAssertTrue(scrollCenterUpFirstToElement(v4ProModelBtn, maxSwipes: 4), "Expected DeepSeek V4 Pro model toggle")
        v4ProModelBtn.tap()
        attachQAScreenshot("\(landscapePrefix)_m5b_01_provider_manager_four_protocols")

        let providerManagerClose = button("ai_provider_manager_close")
        XCTAssertTrue(waitForElement(providerManagerClose, timeout: 4))
        providerManagerClose.tap()
        closeAiWorkbenchSheet()

        // 1. Run a quick Mock extraction to persist a fresh confirmed ENDED shot + automatic 3-line review
        tapNav("brew")
        runQuickMockExtraction(durationSeconds: 1.5)
        let backFromExt = button("extraction_back_button")
        if backFromExt.exists && backFromExt.isHittable {
            backFromExt.tap()
        }

        // 2. Open HOYI.AI from HomeView (`home_open_ai_button`), verify Mock pill, >=48pt targets & iPad dual-pane sidebar
        let homeAiBtn = button("home_open_ai_button")
        XCTAssertTrue(waitForElement(homeAiBtn, timeout: 5), "Expected home_open_ai_button on HomeView")
        let homeAiFrame = homeAiBtn.frame
        XCTAssertGreaterThanOrEqual(homeAiFrame.width, 47.5)
        XCTAssertGreaterThanOrEqual(homeAiFrame.height, 47.5)
        tapFixedButton(homeAiBtn)

        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from HomeView")
        let mockPill = anyEl("ai_mock_demo_pill")
        XCTAssertTrue(waitForElement(mockPill, timeout: 4), "Expected MOCK · 离线演示 pill in Mock mode")
        let switcherBtn = button("ai_provider_model_switcher")
        let reasoningBtn = button("ai_reasoning_switcher")
        let attachBtn = button("ai_composer_attach_button")
        let sendBtn = button("ai_composer_send_button")
        XCTAssertTrue(waitForElement(switcherBtn, timeout: 4), "Expected ai_provider_model_switcher")
        XCTAssertTrue(waitForElement(reasoningBtn, timeout: 4), "Expected ai_reasoning_switcher")
        XCTAssertTrue(waitForElement(attachBtn, timeout: 4), "Expected ai_composer_attach_button")
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4), "Expected ai_composer_send_button")
        XCTAssertGreaterThanOrEqual(switcherBtn.frame.height, 47.5)
        XCTAssertGreaterThanOrEqual(attachBtn.frame.height, 47.5)
        XCTAssertGreaterThanOrEqual(sendBtn.frame.height, 47.5)
        XCTAssertTrue(
            switcherBtn.label.contains("V4 Pro"),
            "Expected switcher label to show active DeepSeek V4 Pro, got: \(switcherBtn.label)"
        )

        // On iPad wide-landscape, verify collapsible 288pt dual-pane context sidebar & capability matrix
        if isPadDevice {
            let sidebarToggle = button("ai_sidebar_toggle")
            let contextSidebar = anyEl("ai_context_sidebar")
            if !contextSidebar.exists && waitForElement(sidebarToggle, timeout: 3) {
                sidebarToggle.tap()
            }
            XCTAssertTrue(waitForElement(contextSidebar, timeout: 4), "Expected iPad dual-pane ai_context_sidebar")
            XCTAssertTrue(
                anyEl("ai_sidebar_capabilities_card").exists,
                "Expected capability matrix card in sidebar"
            )
            XCTAssertTrue(
                anyEl("ai_sidebar_context_budget_card").exists,
                "Expected 200k compaction budget card in sidebar"
            )
            attachQAScreenshot("\(landscapePrefix)_m5b_02_ai_workbench_dual_pane_v4pro")
            if sidebarToggle.exists && sidebarToggle.isHittable {
                sidebarToggle.tap()
            }
        } else {
            attachQAScreenshot("\(landscapePrefix)_m5b_02_ai_workbench_home")
        }

        // 2a. Verify non-vision DeepSeek V4 Pro guard (no silent fallback) + DeepSeek Paid OCR strip in ONE `+` menu pass
        let screenshotChip = button("ai_template_chip_transcribe_screenshot")
        if scrollHorizontalChipIfNeeded(screenshotChip) {
            screenshotChip.tap()
            let visionBlockNotice = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS '纯文本' OR label CONTAINS '不支持' OR label CONTAINS 'text-only'")
            ).firstMatch
            XCTAssertTrue(waitForElement(visionBlockNotice, timeout: 3), "Expected pure-text vision guard notice under V4 Pro")
            XCTAssertTrue(switcherBtn.label.contains("V4 Pro"), "Vision guard must NOT silently fall back to DeepSeek Flash")
        }

        attachBtn.tap()
        let disabledCameraItem = button("ai_attach_camera_button")
        XCTAssertTrue(waitForElement(disabledCameraItem, timeout: 4), "Expected camera item in + popover")
        XCTAssertFalse(disabledCameraItem.isEnabled, "Camera item MUST be disabled under non-vision DeepSeek V4 Pro")
        let disabledPhotoItem = button("ai_attach_photo_library_button")
        XCTAssertTrue(waitForElement(disabledPhotoItem, timeout: 3), "Expected photo library item in + popover")
        XCTAssertFalse(disabledPhotoItem.isEnabled, "Photo Library item MUST be disabled under non-vision DeepSeek V4 Pro")

        let samplePdfItem = button("ai_attach_mock_sample_pdf_button")
        XCTAssertTrue(waitForElement(samplePdfItem, timeout: 4), "Expected Mock sample PDF item in + popover")
        tapFixedButton(samplePdfItem)

        // Verify DeepSeek paid OCR confirmation strip (`待确认文字提取`) & zero internal enum strings
        let ocrStrip = anyEl("ai_ocr_confirm_strip")
        XCTAssertTrue(waitForElement(ocrStrip, timeout: 4), "Expected ai_ocr_confirm_strip for DeepSeek paid OCR")
        let ocrConfirmBtn = button("ai_ocr_confirm_button")
        let ocrLocalFallbackBtn = button("ai_ocr_local_fallback_button")
        XCTAssertTrue(waitForElement(ocrConfirmBtn, timeout: 3), "Expected DeepSeek paid OCR confirm button")
        XCTAssertTrue(ocrLocalFallbackBtn.exists, "Expected free offline fallback button on DeepSeek OCR strip")
        assertZeroInternalAiEnumStringsOnScreen()
        attachQAScreenshot("\(landscapePrefix)_m5b_03_deepseek_ocr_confirm_strip")

        ocrConfirmBtn.tap()
        let extractedPaidText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '已提取' OR label CONTAINS 'Extracted'")
        ).firstMatch
        XCTAssertTrue(waitForElement(extractedPaidText, timeout: 4), "Expected natural-language extracted banner after OCR confirmation")
        assertZeroInternalAiEnumStringsOnScreen()
        removeAllDraftAttachmentsIfPresent()

        // 3. Switch via top bar `ai_provider_model_switcher` to Claude Native -> verify free local offline document extraction
        switcherBtn.tap()
        let claudeMenuItem = button("ai_switcher_profile_mock-claude-native")
        XCTAssertTrue(waitForElement(claudeMenuItem, timeout: 4), "Expected Claude profile in top switcher popover")
        if !claudeMenuItem.isHittable {
            let popover = anyEl("ai_provider_switcher_popover")
            if popover.exists {
                popover.swipeUp()
            }
        }
        tapFixedButton(claudeMenuItem)
        let switchedToClaude = NSPredicate(format: "label CONTAINS 'Claude'")
        let claudeDeadline = Date().addingTimeInterval(3.0)
        while Date() < claudeDeadline && !switchedToClaude.evaluate(with: switcherBtn) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        }
        XCTAssertTrue(
            switcherBtn.label.contains("Claude"),
            "Expected top bar switcher to reflect Claude Native, got: \(switcherBtn.label)"
        )

        attachBtn.tap()
        XCTAssertTrue(waitForElement(samplePdfItem, timeout: 4))
        tapFixedButton(samplePdfItem)
        XCTAssertTrue(waitForElement(ocrStrip, timeout: 4), "Expected local offline extraction status strip for Claude")
        let localExtractedText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '本机已提取' OR label CONTAINS 'offline on device'")
        ).firstMatch
        XCTAssertTrue(waitForElement(localExtractedText, timeout: 4), "Expected free offline extraction confirmation under non-DeepSeek provider")
        XCTAssertFalse(ocrConfirmBtn.exists, "Non-DeepSeek local offline extraction must NOT show paid DeepSeek confirm button")
        assertZeroInternalAiEnumStringsOnScreen()
        removeAllDraftAttachmentsIfPresent()

        // Switch back to DeepSeek Flash via top switcher popover before running 4-domain proposals
        switcherBtn.tap()
        let flashMenuItem = button("ai_switcher_deepseek_deepseek-flash")
        XCTAssertTrue(waitForElement(flashMenuItem, timeout: 4), "Expected DeepSeek Flash option in top switcher popover")
        tapFixedButton(flashMenuItem)
        settle(0.1)

        // 4. Trigger & Manually Save Proposals 1–3 (Custom Curve, Bean Entry, Curve Sequence) into `mock-sandbox/`
        // 4a. Custom Curve Proposal -> Native CustomCurveEditorView -> Manual Save
        sendAiComposerMessage("Draft a new espresso curve")
        let curveOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_curve_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(curveOpenBtn, maxSwipes: 6), "Expected curve proposal open-in-editor CTA")
        let noDirectWriteHint = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '不直写' OR label CONTAINS 'No direct write'")
        ).firstMatch
        XCTAssertTrue(noDirectWriteHint.exists, "Proposal card must explicitly state zero direct write")
        attachQAScreenshot("\(landscapePrefix)_m5b_04_curve_proposal_card")

        tapFixedButton(curveOpenBtn)
        XCTAssertTrue(
            waitForElement(anyEl("custom_curve_ai_draft_banner"), timeout: 5),
            "Expected AI draft banner in CustomCurveEditorView"
        )
        let saveCurveBtn = button("custom_curve_save_button")
        XCTAssertTrue(scrollCenterToElement(saveCurveBtn, maxSwipes: 10), "Expected manual Save button in CustomCurveEditorView")
        saveCurveBtn.tap()
        XCTAssertTrue(waitUntilElementGone(curveOpenBtn, timeout: 4), "Curve proposal open CTA should transition to Saved badge after manual Save")

        // 4b. Bean Entry Proposal -> Native AddBeanBatchSheet -> Manual Save
        sendAiComposerMessage("Add a washed Ethiopia bean")
        let beanOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_action_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(beanOpenBtn, maxSwipes: 6), "Expected bean proposal open-in-editor CTA")
        tapFixedButton(beanOpenBtn)
        XCTAssertTrue(
            waitForElement(anyEl("beans_ai_draft_banner"), timeout: 5),
            "Expected AI draft banner in AddBeanBatchSheet"
        )
        let saveBeanBtn = button("beans_batch_save_button")
        XCTAssertTrue(waitForElement(saveBeanBtn, timeout: 4), "Expected manual Save button in AddBeanBatchSheet")
        saveBeanBtn.tap()
        XCTAssertTrue(waitUntilElementGone(beanOpenBtn, timeout: 4), "Bean proposal open CTA should transition to Saved badge after manual Save")

        // 4c. Curve Sequence Proposal -> Native CurveSequenceEditorView -> Manual Save
        sendAiComposerMessage("Design a pour over sequence")
        let seqOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_action_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(seqOpenBtn, maxSwipes: 6), "Expected sequence proposal open-in-editor CTA")
        tapFixedButton(seqOpenBtn)
        XCTAssertTrue(
            waitForElement(anyEl("sequence_ai_draft_banner"), timeout: 5),
            "Expected AI draft banner in CurveSequenceEditorView"
        )
        let saveSeqBtn = button("sequence_save_button")
        XCTAssertTrue(scrollCenterToElement(saveSeqBtn, maxSwipes: 10), "Expected manual Save button in CurveSequenceEditorView")
        saveSeqBtn.tap()
        XCTAssertTrue(waitUntilElementGone(seqOpenBtn, timeout: 4), "Sequence proposal open CTA should transition to Saved badge after manual Save")

        // Verify iPhone 18 Pro Max portrait safe-area ergonomics inside HOYI.AI Sheet
        if !isPadDevice {
            setOrientation(.portrait)
            settle(0.25)
            let winFrame = currentWindowFrame()
            XCTAssertTrue(workbenchRoot.exists, "ai_workbench_root must survive portrait rotation")
            let closeBtn = button("ai_workbench_close")
            XCTAssertTrue(waitForElement(closeBtn, timeout: 4))
            let closeFrame = closeBtn.frame
            XCTAssertGreaterThanOrEqual(closeFrame.minY, winFrame.minY + 16, "Close button must clear Dynamic Island safe area")
            XCTAssertGreaterThanOrEqual(closeFrame.height, 47.5)
            XCTAssertLessThanOrEqual(sendBtn.frame.maxY, winFrame.maxY + 0.5, "Composer send button must stay within Home Indicator safe area")
            attachQAScreenshot("iphone_portrait_m5b_workbench")
            setOrientation(.landscapeLeft)
            settle(0.25)
        }

        closeAiWorkbenchSheet()

        // 5. History 3-line automatic shot review card + exact `shotId` deep analysis + Proposal 4 (Brew Review manual save)
        tapNav("history")
        let historyReviewCard = anyEl("history_ai_review_card")
        XCTAssertTrue(
            scrollInRightPaneToElement(historyReviewCard, maxSwipes: 8) || scrollToElement(historyReviewCard, maxSwipes: 8),
            "Expected inline 3-line AiAutoShotReviewCardView in History detail"
        )
        let highlightLabel = app.staticTexts.matching(
            NSPredicate(format: "label == '亮点' OR label == 'Highlight'")
        ).firstMatch
        let deviationLabel = app.staticTexts.matching(
            NSPredicate(format: "label == '偏差' OR label == 'Deviation'")
        ).firstMatch
        let nextCupLabel = app.staticTexts.matching(
            NSPredicate(format: "label == '下一杯建议' OR label == 'Next Cup'")
        ).firstMatch
        XCTAssertTrue(waitForElement(highlightLabel, timeout: 5), "Expected 3-line review Highlight badge on latest Mock shot")
        XCTAssertTrue(deviationLabel.exists, "Expected 3-line review Deviation badge")
        XCTAssertTrue(nextCupLabel.exists, "Expected 3-line review Next Cup badge")
        assertZeroInternalAiEnumStringsOnScreen()
        attachQAScreenshot("\(landscapePrefix)_m5b_05_history_three_line_review")

        // Tap "AI 深入分析本杯" -> verify workbench opens scoped to exact `shotId`
        let deepAnalysisBtn = button("history_ai_deep_analysis_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(deepAnalysisBtn, maxSwipes: 4) || scrollToElement(deepAnalysisBtn, maxSwipes: 4),
            "Expected history_ai_deep_analysis_button"
        )
        XCTAssertGreaterThanOrEqual(deepAnalysisBtn.frame.height, 47.5)
        tapFixedButton(deepAnalysisBtn)

        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from History deep analysis")
        let scopedBanner = anyEl("ai_scoped_shot_context_banner")
        XCTAssertTrue(waitForElement(scopedBanner, timeout: 4), "Expected exact shotId scoped context banner")
        let scopedShotId = (scopedBanner.value as? String) ?? ""
        XCTAssertFalse(scopedShotId.isEmpty, "Scoped shot context banner must carry exact non-empty shotId")

        // Send prefilled deep-analysis prompt first, then trigger Proposal 4 (Brew Review) on this exact fresh shot
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4) && sendBtn.isEnabled, "Prefilled deep-analysis prompt should enable send button")
        sendBtn.tap()
        settle(0.15)

        sendAiComposerMessage("Write a brew review")
        let reviewOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_action_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(reviewOpenBtn, maxSwipes: 6), "Expected brew review proposal open CTA")
        tapFixedButton(reviewOpenBtn)
        let saveReviewBtn = button("ai_review_draft_save_button")
        XCTAssertTrue(scrollCenterToElement(saveReviewBtn, maxSwipes: 8), "Expected manual Save button in BrewReviewDraftSheet")
        saveReviewBtn.tap()
        XCTAssertTrue(waitUntilElementGone(reviewOpenBtn, timeout: 4), "Brew review proposal open CTA should transition to Saved badge after manual Save")

        closeAiWorkbenchSheet()
    }

    // MARK: - M5b XCUITest Helpers

    private func tapFixedButton(_ element: XCUIElement) {
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func closeAiWorkbenchSheet() {
        let closeBtn = button("ai_workbench_close")
        if waitForElement(closeBtn, timeout: 4) {
            tapFixedButton(closeBtn)
            _ = waitUntilElementGone(closeBtn, timeout: 3)
        }
    }

    private func scrollCenterUpFirstToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            upFirstWhenMissing: true,
            maxSwipes: maxSwipes
        )
    }

    private func sendAiComposerMessage(_ text: String) {
        let input = textView("ai_composer_input")
        XCTAssertTrue(waitForElement(input, timeout: 5), "Expected ai_composer_input text view")
        input.tap()
        input.typeText(text)
        let sendBtn = button("ai_composer_send_button")
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4), "Expected ai_composer_send_button")
        if !sendBtn.isHittable {
            dismissKeyboardIfPresent()
        }
        tapFixedButton(sendBtn)
        settle(0.15)
        dismissKeyboardIfPresent()
    }

    private func scrollTranscriptToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        let winFrame = currentWindowFrame()
        if viewportPosition(of: element, in: winFrame) == .hittable {
            return true
        }
        let list = app.scrollViews.matching(identifier: "ai_transcript_list").firstMatch
        let container: XCUIElement = list.exists ? list : app.windows.firstMatch
        let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
        for _ in 0..<maxSwipes {
            fastDrag(from: start, to: end)
            if viewportPosition(of: element, in: winFrame) == .hittable {
                return true
            }
        }
        // If element already exists near the bottom of the transcript, avoid swiping upward out of LazyVStack.
        if element.exists {
            return true
        }
        for _ in 0..<maxSwipes {
            fastDrag(from: end, to: start)
            if viewportPosition(of: element, in: winFrame) == .hittable {
                return true
            }
        }
        return element.exists
    }

    private func scrollHorizontalChipIfNeeded(_ element: XCUIElement) -> Bool {
        let winFrame = currentWindowFrame()
        if viewportPosition(of: element, in: winFrame) == .hittable {
            return true
        }
        let win = app.windows.firstMatch
        let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.82))
        let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.82))
        for _ in 0..<4 {
            if viewportPosition(of: element, in: winFrame) == .hittable {
                return true
            }
            fastDrag(from: start, to: end)
        }
        return viewportPosition(of: element, in: winFrame) == .hittable
    }

    private func removeAllDraftAttachmentsIfPresent() {
        for _ in 0..<3 {
            let removeBtn = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'ai_attachment_remove_'")
            ).firstMatch
            guard removeBtn.exists && removeBtn.isHittable else { break }
            removeBtn.tap()
        }
    }

    private func assertZeroInternalAiEnumStringsOnScreen() {
        let forbidden = ["IN_FLIGHT", "UNKNOWN", "READY", "STAGED", "PENDING", "FAILED"]
        let predicate = NSCompoundPredicate(
            orPredicateWithSubpredicates: forbidden.map {
                NSPredicate(format: "label CONTAINS %@", $0)
            }
        )
        let match = app.staticTexts.matching(predicate).firstMatch
        XCTAssertFalse(
            match.exists,
            "User-facing AI UI must NEVER expose internal enum token (found: \(match.exists ? match.label : ""))"
        )
    }

    private func tapElementCenterOrDirect(_ element: XCUIElement) {
        if isSafelyHittableInViewport(element) {
            element.tap()
            return
        }
        _ = scrollCenterToElement(element, maxSwipes: 4)
        if isSafelyHittableInViewport(element) {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    // MARK: - M5c Printer-Free DeviceHub, BeanShelf, Open MCP, Proposal Inbox + M5d & AI Hotfix E2E

    func testM5cPrinterFreeDeviceHubBeanShelfOpenMcpAndProposalInbox() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        // Ensure navigation shell is ready and capture landscape Rail preheat card frame (0pt invariant).
        let scaleNav = button("nav_rail_scale")
        XCTAssertTrue(
            waitForElement(scaleNav, timeout: 8) || waitForElement(button("nav_bottom_scale"), timeout: 3),
            "Expected .scale navigation button after launch"
        )
        let railCard = anyEl("preheat_rail_card")
        let initialRailFrame: CGRect? = waitForElement(railCard, timeout: 2) ? railCard.frame : nil

        // Normalize language to Chinese for deterministic copy checks.
        tapNav("settings")
        let langPickerInit = segmented("settings_language_picker")
        if scrollInRightPaneToElement(langPickerInit, maxSwipes: 4) || scrollToElement(langPickerInit, maxSwipes: 4) {
            if !langPickerInit.buttons.element(boundBy: 0).isSelected {
                langPickerInit.buttons.element(boundBy: 0).tap()
            }
        }

        // 1. Open .scale tab -> verify strictly 2 groups / 4 items and ZERO printer copy or buttons.
        tapNav("scale")
        let hubRoot = anyEl("device_hub_root")
        XCTAssertTrue(waitForElement(hubRoot, timeout: 6), "Expected device_hub_root in .scale tab")

        let coffeeItem = button("device_hub_item_coffee")
        let scaleItem = button("device_hub_item_scale")
        let beanShelfItem = button("device_hub_item_beanshelf")
        let openMcpItem = button("device_hub_item_open_mcp")
        XCTAssertTrue(waitForElement(coffeeItem, timeout: 4), "Expected device_hub_item_coffee")
        XCTAssertTrue(waitForElement(scaleItem, timeout: 4), "Expected device_hub_item_scale")
        XCTAssertTrue(scrollInHubSidebarToElement(beanShelfItem), "Expected device_hub_item_beanshelf")
        XCTAssertTrue(scrollInHubSidebarToElement(openMcpItem), "Expected device_hub_item_open_mcp")

        let allHubItems = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'device_hub_item_'"))
        XCTAssertEqual(allHubItems.count, 4, "DeviceHub must contain strictly 4 items in 2 groups (no printer)")
        assertZeroPrinterCopyOrButtonsOnScreen()

        // Verify Mock port badge (`:19732 / :19734`) exists in Mock mode.
        let mockPortBadge = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '19732' AND label CONTAINS '19734'")
        ).firstMatch
        XCTAssertTrue(waitForElement(mockPortBadge, timeout: 4), "Expected Mock port badge (:19732 / :19734)")

        // 2. Coffee & Scale existing controls intact + preheat_rail_card keeps 0pt geometry delta.
        XCTAssertTrue(scrollInHubSidebarToElement(coffeeItem))
        tapFixedButton(coffeeItem)
        let coffeeSubTabPicker = segmented("device_hub_coffee_subtab_picker")
        XCTAssertTrue(waitForElement(coffeeSubTabPicker, timeout: 5), "Expected coffee connection / machine settings segmented picker")
        coffeeSubTabPicker.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(coffeeSubTabPicker.buttons.element(boundBy: 1).isSelected, "Machine Settings sub-tab must select")
        coffeeSubTabPicker.buttons.element(boundBy: 0).tap()

        XCTAssertTrue(scrollInHubSidebarToElement(scaleItem))
        tapFixedButton(scaleItem)
        let scaleTareBtn = button("device_scale_tare_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(scaleTareBtn, maxSwipes: 6) || scrollToElement(scaleTareBtn, maxSwipes: 6),
            "Expected device_scale_tare_button in Scale pane"
        )
        XCTAssertTrue(scaleTareBtn.isEnabled, "Mock scale hardware tare button must remain enabled")
        XCTAssertGreaterThanOrEqual(scaleTareBtn.frame.height, 47.5, "Scale tare button must be >= 48pt")
        assertRailCardZeroDelta(railCard: railCard, expected: initialRailFrame, context: "DeviceHub coffee/scale navigation")

        // 3. BeanShelf pane: toggle ON -> :19732 & foreground-active capsule + 6-digit PIN + QR + alias + >=48pt targets.
        XCTAssertTrue(scrollInHubSidebarToElement(beanShelfItem))
        tapFixedButton(beanShelfItem)

        let beanShelfToggle = resolveSwitch("beanshelf_enable_toggle")
        XCTAssertTrue(
            scrollInRightPaneToElement(beanShelfToggle, maxSwipes: 6) || scrollToElement(beanShelfToggle, maxSwipes: 6),
            "Expected beanshelf_enable_toggle"
        )
        setSwitch(beanShelfToggle, to: true)

        let beanShelfBonjourCapsule = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '_openhoyi-sync._tcp'")
        ).firstMatch
        XCTAssertTrue(waitForElement(beanShelfBonjourCapsule, timeout: 4), "Expected foreground-active Bonjour _openhoyi-sync._tcp capsule")

        let beanShelfRunningText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '前台运行中' OR label CONTAINS 'Active in Foreground'")
        ).firstMatch
        XCTAssertTrue(waitForElement(beanShelfRunningText, timeout: 6), "Expected BeanShelf server to reach foreground running state")

        let beanShelfPin = staticText("beanshelf_pin_code")
        XCTAssertTrue(
            scrollInRightPaneToElement(beanShelfPin, maxSwipes: 8) || scrollToElement(beanShelfPin, maxSwipes: 8),
            "Expected beanshelf_pin_code"
        )
        XCTAssertTrue(
            waitForSixDigitPin(beanShelfPin, timeout: 6),
            "Expected valid 6-digit BeanShelf PIN, got: \(beanShelfPin.label)"
        )

        let beanShelfQr = anyEl("beanshelf_qr_card")
        XCTAssertTrue(waitForElement(beanShelfQr, timeout: 4), "Expected white-padded beanshelf_qr_card")
        XCTAssertGreaterThanOrEqual(beanShelfQr.frame.width, 100, "BeanShelf QR card width must be >= 100pt")
        XCTAssertGreaterThanOrEqual(beanShelfQr.frame.height, 100, "BeanShelf QR card height must be >= 100pt")

        let beanShelfRotateBtn = button("beanshelf_rotate_pin_button")
        XCTAssertTrue(waitForElement(beanShelfRotateBtn, timeout: 3))
        XCTAssertGreaterThanOrEqual(beanShelfRotateBtn.frame.height, 47.5, "BeanShelf refresh PIN button must be >= 48pt")

        let aliasField = resolveTextField("beanshelf_alias_field")
        XCTAssertTrue(
            scrollInRightPaneToElement(aliasField, maxSwipes: 8) || scrollToElement(aliasField, maxSwipes: 8),
            "Expected beanshelf_alias_field"
        )
        let aliasSaveBtn = button("beanshelf_alias_save_button")
        XCTAssertTrue(waitForElement(aliasSaveBtn, timeout: 3), "Expected beanshelf_alias_save_button")
        XCTAssertGreaterThanOrEqual(aliasSaveBtn.frame.height, 47.5, "BeanShelf alias save button must be >= 48pt")
        tapFixedButton(aliasField)
        replaceText(in: aliasField, with: "QA Lab Bar")
        dismissKeyboardIfPresent()
        tapFixedButton(aliasSaveBtn)
        let savedAliasHint = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'QA Lab Bar'")
        ).firstMatch
        XCTAssertTrue(waitForElement(savedAliasHint, timeout: 4), "Expected saved local display alias to update Bonjour name preview")
        attachQAScreenshot("\(deviceLandscapePrefix)_m5c_01_beanshelf_active")

        // 4. Open MCP pane: toggle ON -> :19734 + PIN + QR + manual read-only client (6 scopes OFF) + proposer client.
        XCTAssertTrue(scrollInHubSidebarToElement(openMcpItem))
        tapFixedButton(openMcpItem)

        let openMcpToggle = resolveSwitch("open_mcp_enable_toggle")
        XCTAssertTrue(
            scrollInRightPaneToElement(openMcpToggle, maxSwipes: 6) || scrollToElement(openMcpToggle, maxSwipes: 6),
            "Expected open_mcp_enable_toggle"
        )
        setSwitch(openMcpToggle, to: true)

        let mcpBonjourCapsule = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '_openhoyi-mcp._tcp'")
        ).firstMatch
        XCTAssertTrue(waitForElement(mcpBonjourCapsule, timeout: 4), "Expected foreground-active Bonjour _openhoyi-mcp._tcp capsule")

        let mcpRunningText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '前台运行中' OR label CONTAINS 'Active in Foreground'")
        ).firstMatch
        XCTAssertTrue(waitForElement(mcpRunningText, timeout: 6), "Expected Open MCP server to reach foreground running state")

        let mcpPin = staticText("open_mcp_pin_code")
        XCTAssertTrue(
            scrollInRightPaneToElement(mcpPin, maxSwipes: 8) || scrollToElement(mcpPin, maxSwipes: 8),
            "Expected open_mcp_pin_code"
        )
        XCTAssertTrue(
            waitForSixDigitPin(mcpPin, timeout: 6),
            "Expected valid 6-digit Open MCP PIN, got: \(mcpPin.label)"
        )
        let mcpQr = anyEl("open_mcp_qr_card")
        XCTAssertTrue(waitForElement(mcpQr, timeout: 4), "Expected white-padded open_mcp_qr_card")
        XCTAssertGreaterThanOrEqual(mcpQr.frame.width, 100)
        XCTAssertGreaterThanOrEqual(mcpQr.frame.height, 100)

        // 4a. Create read-only manual client & assert read=ON, other 6 scopes strictly default OFF.
        let manualAddBtn = button("open_mcp_manual_add_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(manualAddBtn, maxSwipes: 10) || scrollToElement(manualAddBtn, maxSwipes: 10),
            "Expected open_mcp_manual_add_button"
        )
        XCTAssertGreaterThanOrEqual(manualAddBtn.frame.height, 47.5, "Manual Add MCP client button must be >= 48pt")
        tapFixedButton(manualAddBtn)

        let manualNameField = resolveTextField("open_mcp_manual_name_field")
        XCTAssertTrue(waitForElement(manualNameField, timeout: 5), "Expected open_mcp_manual_name_field")
        tapFixedButton(manualNameField)
        manualNameField.typeText("QA ReadOnly\n")
        dismissKeyboardIfPresent()

        let readScopeSwitch = resolveSwitch("open_mcp_manual_scope_read")
        XCTAssertTrue(waitForElement(readScopeSwitch, timeout: 4), "Expected read scope switch")
        XCTAssertEqual(readScopeSwitch.value as? String, "1", "read scope must default ON and locked")

        let elevatedScopeWires = [
            "propose",
            "write:notes",
            "write:beans",
            "write:curves",
            "control:device",
            "control:power",
        ]
        for wire in elevatedScopeWires {
            let scopeSw = resolveSwitch("open_mcp_manual_scope_\(wire)")
            XCTAssertTrue(
                scopeSw.exists || scrollSheetToElement(scopeSw, maxSwipes: 4),
                "Expected manual scope switch for \(wire)"
            )
            XCTAssertEqual(
                scopeSw.value as? String,
                "0",
                "Elevated Open MCP scope '\(wire)' must strictly default OFF"
            )
        }

        let createBtn = button("open_mcp_manual_create_button")
        XCTAssertTrue(scrollSheetToElement(createBtn, maxSwipes: 8), "Expected open_mcp_manual_create_button")
        XCTAssertGreaterThanOrEqual(createBtn.frame.height, 47.5)
        tapFixedButton(createBtn)

        let createdTokenText = staticText("open_mcp_created_token_text")
        XCTAssertTrue(waitForElement(createdTokenText, timeout: 5), "Expected one-shot created Bearer token")
        let readOnlyToken = createdTokenText.label.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(readOnlyToken.hasPrefix("ohmcp_") && readOnlyToken.count == 54, "Expected valid ohmcp_<48hex> token, got: \(readOnlyToken)")

        let createdConfigJson = staticText("open_mcp_created_config_json")
        XCTAssertTrue(createdConfigJson.exists || scrollSheetToElement(createdConfigJson, maxSwipes: 6), "Expected mcpServers.openhoyi JSON")
        XCTAssertTrue(createdConfigJson.label.contains("mcpServers") && createdConfigJson.label.contains("openhoyi"))
        XCTAssertTrue(createdConfigJson.label.contains(readOnlyToken), "Config JSON must embed generated Bearer token")

        let doneManualBtn = button("open_mcp_manual_done_button")
        XCTAssertTrue(scrollSheetToElement(doneManualBtn, maxSwipes: 8), "Expected open_mcp_manual_done_button")
        XCTAssertGreaterThanOrEqual(doneManualBtn.frame.height, 47.5)
        tapFixedButton(doneManualBtn)
        XCTAssertTrue(waitUntilElementGone(doneManualBtn, timeout: 4))

        // 4b. Create a second client with `propose` scope so we can issue a real loopback HTTP `propose_custom_curve`.
        XCTAssertTrue(
            scrollInRightPaneToElement(manualAddBtn, maxSwipes: 8) || scrollToElement(manualAddBtn, maxSwipes: 8),
            "Expected open_mcp_manual_add_button for proposer client"
        )
        tapFixedButton(manualAddBtn)
        XCTAssertTrue(waitForElement(manualNameField, timeout: 5))
        tapFixedButton(manualNameField)
        manualNameField.typeText("QA Proposer\n")
        dismissKeyboardIfPresent()

        let proposeScopeSwitch = resolveSwitch("open_mcp_manual_scope_propose")
        XCTAssertTrue(scrollSheetToElement(proposeScopeSwitch, maxSwipes: 6), "Expected propose scope switch")
        setSwitch(proposeScopeSwitch, to: true)
        XCTAssertEqual(proposeScopeSwitch.value as? String, "1", "propose scope switch must turn ON")

        XCTAssertTrue(scrollSheetToElement(createBtn, maxSwipes: 8))
        tapFixedButton(createBtn)
        XCTAssertTrue(waitForElement(createdTokenText, timeout: 5))
        let proposerToken = createdTokenText.label.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(proposerToken.hasPrefix("ohmcp_") && proposerToken.count == 54)

        XCTAssertTrue(createdConfigJson.exists || scrollSheetToElement(createdConfigJson, maxSwipes: 6))
        let mcpPort = parsePortFromMcpConfigJSON(createdConfigJson.label) ?? 19734
        XCTAssertGreaterThan(mcpPort, 1024, "Expected valid bound Mock Open MCP port (19734 or ephemeral fallback under parallel dual-sim)")

        XCTAssertTrue(scrollSheetToElement(doneManualBtn, maxSwipes: 8))
        tapFixedButton(doneManualBtn)
        XCTAssertTrue(waitUntilElementGone(doneManualBtn, timeout: 4))

        // 5. Real loopback HTTP POST http://127.0.0.1:<mcpPort>/v1/mcp -> propose_custom_curve
        //    -> .scale warm-gold badge -> Proposal Inbox (left Dismiss / right Review >=48pt) -> native editor manual Save.
        let (proposalId, draftCurveId) = try invokeLoopbackProposeCustomCurve(
            port: mcpPort,
            token: proposerToken,
            curveName: "MCP Loopback 8.5bar"
        )
        XCTAssertFalse(proposalId.isEmpty)
        XCTAssertTrue(draftCurveId.hasPrefix("draft-"))

        let pendingBadge = anyEl("nav_scale_pending_badge")
        XCTAssertTrue(waitForElement(pendingBadge, timeout: 6), "Warm-gold pending badge must appear on .scale tab")
        assertRailCardZeroDelta(railCard: railCard, expected: initialRailFrame, context: "Pending badge overlay must keep preheat_rail_card at 0pt delta")

        // Scroll UP inside Open MCP right pane to the pinned Proposal Inbox.
        let inbox = anyEl("open_mcp_proposal_inbox")
        let reviewBtn = button("open_mcp_proposal_review_\(proposalId)")
        let dismissBtn = button("open_mcp_proposal_dismiss_\(proposalId)")
        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(reviewBtn, maxSwipes: 12) || scrollToElement(reviewBtn, maxSwipes: 10),
            "Expected pending curve proposal card inside open_mcp_proposal_inbox"
        )
        XCTAssertTrue(inbox.exists, "Expected open_mcp_proposal_inbox container")
        XCTAssertTrue(waitForElement(dismissBtn, timeout: 4), "Expected left Dismiss button for proposal")

        let dismissFrame = dismissBtn.frame
        let reviewFrame = reviewBtn.frame
        XCTAssertGreaterThanOrEqual(dismissFrame.width, 47.5, "Dismiss button width >= 48pt")
        XCTAssertGreaterThanOrEqual(dismissFrame.height, 47.5, "Dismiss button height >= 48pt")
        XCTAssertGreaterThanOrEqual(reviewFrame.width, 47.5, "Review & Confirm button width >= 48pt")
        XCTAssertGreaterThanOrEqual(reviewFrame.height, 47.5, "Review & Confirm button height >= 48pt")
        XCTAssertLessThanOrEqual(
            dismissFrame.maxX,
            reviewFrame.minX + 2.0,
            "Apple HIG order required: left Dismiss (\(dismissFrame)) / right Review & Confirm (\(reviewFrame))"
        )
        XCTAssertLessThanOrEqual(
            abs(dismissFrame.midY - reviewFrame.midY),
            12.0,
            "Dismiss and Review buttons must sit side by side on the same row"
        )
        attachQAScreenshot("\(deviceLandscapePrefix)_m5c_02_open_mcp_proposal_inbox")

        // Tap Review & Confirm -> opens prefilled native CustomCurveEditorView -> manual Save.
        tapFixedButton(reviewBtn)
        let draftBanner = anyEl("custom_curve_ai_draft_banner")
        XCTAssertTrue(waitForElement(draftBanner, timeout: 6), "Expected prefilled CustomCurveEditorView draft banner")
        let saveCustomBtn = button("custom_curve_save_button")
        XCTAssertTrue(scrollCenterToElement(saveCustomBtn, maxSwipes: 10), "Expected manual Save button in CustomCurveEditorView")
        tapFixedButton(saveCustomBtn)
        XCTAssertTrue(waitUntilElementGone(saveCustomBtn, timeout: 5), "CustomCurveEditorView should close after manual Save")
        XCTAssertTrue(waitUntilElementGone(reviewBtn, timeout: 5), "Proposal card should resolve after manual Save")
        XCTAssertTrue(waitUntilElementGone(pendingBadge, timeout: 5), "Pending badge should clear once proposal is resolved")

        // Verify Audit Log sheet shows recorded `propose_custom_curve` with strictly ZERO plaintext bearer tokens.
        let auditLogBtn = button("open_mcp_audit_log_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(auditLogBtn, maxSwipes: 10) || scrollToElement(auditLogBtn, maxSwipes: 10),
            "Expected open_mcp_audit_log_button"
        )
        XCTAssertGreaterThanOrEqual(auditLogBtn.frame.height, 47.5)
        tapFixedButton(auditLogBtn)

        let auditSheet = anyEl("open_mcp_audit_log_sheet")
        XCTAssertTrue(waitForElement(auditSheet, timeout: 5), "Expected open_mcp_audit_log_sheet")
        let proposeAuditEntry = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'propose_custom_curve'")
        ).firstMatch
        XCTAssertTrue(waitForElement(proposeAuditEntry, timeout: 4), "Audit log should contain propose_custom_curve record")
        let leakedProposerToken = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", proposerToken, readOnlyToken)
        ).firstMatch
        XCTAssertFalse(leakedProposerToken.exists, "Audit log MUST NEVER display raw bearer tokens")
        let auditCloseBtn = button("open_mcp_audit_log_close_button")
        XCTAssertTrue(waitForElement(auditCloseBtn, timeout: 4))
        tapFixedButton(auditCloseBtn)
        XCTAssertTrue(waitUntilElementGone(auditCloseBtn, timeout: 4))

        // Confirm saved curve persisted in Mock sandbox (`list_curves` over loopback MCP + Curves tab UI).
        let persistedInMock = try verifyLoopbackCurveExists(port: mcpPort, token: readOnlyToken, curveId: draftCurveId)
        XCTAssertTrue(persistedInMock, "Manually saved proposal curve \(draftCurveId) must persist inside mock-sandbox/")

        // 6. Settings left/right column 0 regression + settings_lan_shortcut_section navigates back to DeviceHub.
        tapNav("settings")
        let smoothingToggle = switchEl("settings_chart_smoothing_toggle")
        XCTAssertTrue(
            scrollInLeftPaneToElement(smoothingToggle, maxSwipes: 10) || scrollToElement(smoothingToggle, maxSwipes: 10),
            "Settings left column settings_chart_smoothing_toggle must keep 0 regression"
        )
        let backupExportBtn = button("settings_backup_export_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(backupExportBtn, maxSwipes: 10) || scrollToElement(backupExportBtn, maxSwipes: 10),
            "Settings right column settings_backup_export_button must keep 0 regression"
        )

        let lanShortcut = button("settings_lan_shortcut_section")
        XCTAssertTrue(
            scrollInLeftPaneToElement(lanShortcut, maxSwipes: 8) || scrollToElement(lanShortcut, maxSwipes: 8),
            "Expected settings_lan_shortcut_section at bottom of Settings left column"
        )
        XCTAssertGreaterThanOrEqual(lanShortcut.frame.height, 47.5, "Settings LAN shortcut row must be >= 48pt")
        tapFixedButton(lanShortcut)
        XCTAssertTrue(waitForElement(hubRoot, timeout: 5), "Tapping settings_lan_shortcut_section must navigate to DeviceHub")

        // 7. Real-device hotfix regressions (M5d History toolbar + non-lever badge & aa41e1b iPad AI Sheet width guard).
        tapNav("brew")
        runQuickMockExtraction(durationSeconds: 1.5)
        let backAfterBrew = button("extraction_back_button")
        if backAfterBrew.exists && backAfterBrew.isHittable {
            backAfterBrew.tap()
        }

        tapNav("history")
        let filterEmptyToggle = button("history_filter_empty_toggle")
        XCTAssertTrue(waitForElement(filterEmptyToggle, timeout: 5), "Expected M5d history_filter_empty_toggle in History toolbar")
        XCTAssertGreaterThanOrEqual(filterEmptyToggle.frame.width, 47.5, "history_filter_empty_toggle width >= 48pt")
        XCTAssertGreaterThanOrEqual(filterEmptyToggle.frame.height, 47.5, "history_filter_empty_toggle height >= 48pt")
        tapFixedButton(filterEmptyToggle)
        tapFixedButton(filterEmptyToggle)

        // Verify the fresh normal-curve Mock extraction is NOT falsely badged as `[拨杆]` / `Lever`.
        let histSampleCount = staticText("history_sample_count_value")
        XCTAssertTrue(
            scrollInRightPaneToElement(histSampleCount, maxSwipes: 6) || scrollToElement(histSampleCount, maxSwipes: 6),
            "Expected history_sample_count_value for normal Mock extraction"
        )
        let sampleDeadline = Date().addingTimeInterval(5.0)
        while Date() < sampleDeadline && (histSampleCount.label == "0" || histSampleCount.label == "…") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        }
        XCTAssertNotEqual(histSampleCount.label, "0", "Normal Mock extraction must have > 0 samples")
        let falseLeverBadge = app.staticTexts.matching(
            NSPredicate(format: "label == '拨杆' OR label == 'Lever'")
        ).firstMatch
        XCTAssertFalse(
            falseLeverBadge.exists,
            "Normal curve extraction must NOT be falsely badged as [拨杆]/Lever"
        )

        // On iPad 11" landscape, open HOYI.AI with prefilled long deep-analysis prompt from History,
        // expand right sidebar, and assert zero horizontal stretch or right-edge clipping (aa41e1b regression).
        if isPadDevice {
            let deepAnalysisBtn = button("history_ai_deep_analysis_button")
            XCTAssertTrue(
                scrollInRightPaneToElement(deepAnalysisBtn, maxSwipes: 8) || scrollToElement(deepAnalysisBtn, maxSwipes: 8),
                "Expected history_ai_deep_analysis_button on iPad History detail"
            )
            tapFixedButton(deepAnalysisBtn)

            let workbenchRoot = anyEl("ai_workbench_root")
            XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from History")
            let contextSidebar = anyEl("ai_context_sidebar")
            let sidebarToggle = button("ai_sidebar_toggle")
            if !contextSidebar.exists && waitForElement(sidebarToggle, timeout: 3) {
                tapFixedButton(sidebarToggle)
            }
            XCTAssertTrue(waitForElement(contextSidebar, timeout: 4), "Expected expanded ai_context_sidebar on iPad")

            let overflowMenu = anyEl("ai_top_overflow_menu")
            XCTAssertTrue(waitForElement(overflowMenu, timeout: 4), "Expected ai_top_overflow_menu in top bar")

            let rootFrame = workbenchRoot.frame
            let sidebarFrame = contextSidebar.frame
            let overflowFrame = overflowMenu.frame
            let sendFrame = button("ai_composer_send_button").frame

            XCTAssertLessThanOrEqual(
                sidebarFrame.maxX,
                rootFrame.maxX + 1.0,
                "ai_context_sidebar must never clip past ai_workbench_root right edge (\(sidebarFrame) vs \(rootFrame))"
            )
            XCTAssertGreaterThanOrEqual(
                sidebarFrame.minX,
                rootFrame.minX - 1.0,
                "ai_context_sidebar must stay inside ai_workbench_root (\(sidebarFrame) vs \(rootFrame))"
            )
            XCTAssertLessThanOrEqual(
                overflowFrame.maxX,
                rootFrame.maxX + 1.0,
                "Top-right overflow menu must stay fully inside Sheet bounds (\(overflowFrame) vs \(rootFrame))"
            )
            XCTAssertGreaterThanOrEqual(
                overflowFrame.minX,
                rootFrame.minX - 1.0,
                "Top-right overflow menu minX must stay inside Sheet bounds"
            )
            XCTAssertLessThanOrEqual(
                sendFrame.maxX,
                rootFrame.maxX + 1.0,
                "Composer send button must stay inside Sheet bounds with prefilled long prompt"
            )
            attachQAScreenshot("\(deviceLandscapePrefix)_m5c_03_ai_sheet_prefilled_sidebar_bounds")
            closeAiWorkbenchSheet()
        }

        // 8. iPhone 18 Pro Max portrait & landscape safe-area verification on DeviceHub.
        if !isPadDevice {
            tapNav("scale")
            XCTAssertTrue(waitForElement(hubRoot, timeout: 5))
            let landWin = currentWindowFrame()
            XCTAssertLessThanOrEqual(hubRoot.frame.maxY, landWin.maxY + 1.0, "iPhone landscape DeviceHub must fit within safe bounds")

            setOrientation(.portrait)
            settle(0.35)
            let portWin = currentWindowFrame()
            let bottomScaleNav = button("nav_bottom_scale")
            XCTAssertTrue(waitForElement(bottomScaleNav, timeout: 5), "iPhone portrait must use bottom navigation bar")
            XCTAssertLessThanOrEqual(bottomScaleNav.frame.maxY, portWin.maxY + 0.5, "Bottom bar must respect Home Indicator safe area")
            XCTAssertTrue(waitForElement(coffeeItem, timeout: 5), "iPhone portrait DeviceHub must list Coffee item")
            XCTAssertGreaterThanOrEqual(coffeeItem.frame.minY, portWin.minY + 16, "DeviceHub content must clear Dynamic Island safe area")
            XCTAssertGreaterThanOrEqual(coffeeItem.frame.height, 47.5)
            XCTAssertTrue(scrollToElement(openMcpItem, maxSwipes: 5), "iPhone portrait DeviceHub must reach Open MCP item")
            XCTAssertLessThanOrEqual(openMcpItem.frame.maxY, bottomScaleNav.frame.minY + 2.0, "Open MCP row must not overlap bottom bar")
            attachQAScreenshot("iphone_portrait_m5c_device_hub")

            tapFixedButton(openMcpItem)
            let portraitToggle = resolveSwitch("open_mcp_enable_toggle")
            XCTAssertTrue(waitForElement(portraitToggle, timeout: 5), "iPhone portrait Open MCP subpage must push cleanly")
            XCTAssertGreaterThanOrEqual(portraitToggle.frame.minY, portWin.minY + 16, "Subpage toggle must clear Dynamic Island")
            let navBack = app.navigationBars.buttons.element(boundBy: 0)
            if navBack.exists && navBack.isHittable {
                navBack.tap()
            }

            setOrientation(.landscapeLeft)
            settle(0.35)
        }

        // 9. Cleanly turn OFF LAN mock servers so simulator sandbox stays neutral for subsequent tests.
        tapNav("scale")
        XCTAssertTrue(waitForElement(hubRoot, timeout: 5))
        if scrollInHubSidebarToElement(beanShelfItem) {
            tapFixedButton(beanShelfItem)
            let bsToggleOff = resolveSwitch("beanshelf_enable_toggle")
            if scrollInRightPaneUpFirstToElement(bsToggleOff, maxSwipes: 6) || bsToggleOff.exists {
                setSwitch(bsToggleOff, to: false)
            }
        }
        if scrollInHubSidebarToElement(openMcpItem) {
            tapFixedButton(openMcpItem)
            let mcpToggleOff = resolveSwitch("open_mcp_enable_toggle")
            if scrollInRightPaneUpFirstToElement(mcpToggleOff, maxSwipes: 8) || mcpToggleOff.exists {
                setSwitch(mcpToggleOff, to: false)
            }
        }
    }

    // MARK: - M5c XCUITest Helpers

    private func resolveSwitch(_ id: String) -> XCUIElement {
        let direct = switchEl(id)
        if direct.exists {
            return direct
        }
        let nested = anyEl(id).switches.firstMatch
        return nested.exists ? nested : direct
    }

    private func resolveTextField(_ id: String) -> XCUIElement {
        let direct = app.textFields.matching(identifier: id).firstMatch
        if direct.exists {
            return direct
        }
        let nested = anyEl(id).textFields.firstMatch
        return nested.exists ? nested : direct
    }

    private func setSwitch(_ sw: XCUIElement, to desired: Bool) {
        let targetVal = desired ? "1" : "0"
        if (sw.value as? String) == targetVal {
            return
        }
        tapFixedButton(sw)
        let firstDeadline = Date().addingTimeInterval(1.0)
        while Date() < firstDeadline {
            if (sw.value as? String) == targetVal { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        }
        // Fallback: tap the trailing UISwitch thumb directly when row width is wide.
        sw.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let secondDeadline = Date().addingTimeInterval(1.5)
        while Date() < secondDeadline {
            if (sw.value as? String) == targetVal { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        }
        XCTAssertEqual(sw.value as? String, targetVal, "Expected switch to transition to \(targetVal)")
    }

    private func replaceText(in field: XCUIElement, with text: String) {
        if let existing = field.value as? String, !existing.isEmpty {
            let deleteSeq = String(repeating: XCUIKeyboardKey.delete.rawValue, count: min(existing.count + 4, 48))
            field.typeText(deleteSeq)
        }
        field.typeText(text)
    }

    private func scrollInHubSidebarToElement(_ element: XCUIElement, maxSwipes: Int = 5) -> Bool {
        let winFrame = currentWindowFrame()
        if viewportPosition(of: element, in: winFrame) == .hittable {
            return true
        }
        // Sidebar sits immediately right of the landscape nav rail (~x=0.20..0.30).
        return scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: winFrame,
            xNormalized: 0.24,
            maxSwipes: maxSwipes
        )
    }

    private func scrollExtractionScrollViewToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        // Keep vertical drag strictly inside the middle ScrollView band (0.28...0.58) so on 440pt
        // iPhone landscape screens the gesture never starts on the bottom action dock or top Dynamic Island.
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            topY: 0.28,
            bottomY: 0.58,
            maxSwipes: maxSwipes
        )
    }

    private func scrollSheetToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            topY: 0.28,
            bottomY: 0.62,
            maxSwipes: maxSwipes
        )
    }

    private func scrollInRightPaneUpFirstToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.72,
            upFirstWhenMissing: true,
            maxSwipes: maxSwipes
        )
    }

    private func assertZeroPrinterCopyOrButtonsOnScreen() {
        let forbidden = ["标签打印", "小票", "打印机", "Label Printer", "Receipt Printer", "Printer"]
        let pred = NSCompoundPredicate(
            orPredicateWithSubpredicates: forbidden.map {
                NSPredicate(format: "label CONTAINS[c] %@", $0)
            }
        )
        let textHit = app.staticTexts.matching(pred).firstMatch
        XCTAssertFalse(
            textHit.exists,
            "DeviceHub must contain ZERO printer copy (found: \(textHit.exists ? textHit.label : ""))"
        )
        let buttonHit = app.buttons.matching(pred).firstMatch
        XCTAssertFalse(
            buttonHit.exists,
            "DeviceHub must contain ZERO printer buttons (found: \(buttonHit.exists ? buttonHit.label : ""))"
        )
    }

    private func assertRailCardZeroDelta(railCard: XCUIElement, expected: CGRect?, context: String) {
        guard let expected, railCard.exists else { return }
        let current = railCard.frame
        XCTAssertEqual(current.height, expected.height, accuracy: 0.5, "\(context): preheat_rail_card height delta")
        XCTAssertEqual(current.width, expected.width, accuracy: 0.5, "\(context): preheat_rail_card width delta")
        XCTAssertEqual(current.minY, expected.minY, accuracy: 0.5, "\(context): preheat_rail_card minY delta")
    }

    private func waitForSixDigitPin(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists {
                let digits = element.label.filter(\.isNumber)
                if digits.count == 6 {
                    return true
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        return element.exists && element.label.filter(\.isNumber).count == 6
    }

    private func parsePortFromMcpConfigJSON(_ jsonString: String) -> Int? {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any],
              let openhoyi = servers["openhoyi"] as? [String: Any],
              let urlString = openhoyi["url"] as? String,
              let url = URL(string: urlString) else {
            return nil
        }
        return url.port
    }

    private final class LoopbackResponseBox: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    private func postLoopbackMcpTool(
        port: Int,
        token: String,
        toolName: String,
        arguments: [String: Any]
    ) throws -> (httpStatus: Int, isError: Bool, toolJSON: [String: Any]) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/mcp") else {
            throw NSError(domain: "M5cUITest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid loopback URL"])
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let rpcPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": Int.random(in: 1...999_999),
            "method": "tools/call",
            "params": [
                "name": toolName,
                "arguments": arguments,
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: rpcPayload, options: [])

        let box = LoopbackResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 12) == .timedOut {
            task.cancel()
            throw NSError(domain: "M5cUITest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Loopback MCP request timed out"])
        }
        if let err = box.error {
            throw err
        }
        let data = box.data ?? Data()
        let httpStatus = (box.response as? HTTPURLResponse)?.statusCode ?? -1
        let rpcObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let result = rpcObj["result"] as? [String: Any],
           let content = result["content"] as? [[String: Any]],
           let text = content.first?["text"] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            let isError = (result["isError"] as? Bool) ?? false
            return (httpStatus, isError, parsed)
        }
        return (httpStatus, true, rpcObj)
    }

    private func invokeLoopbackProposeCustomCurve(
        port: Int,
        token: String,
        curveName: String
    ) throws -> (proposalId: String, draftCurveId: String) {
        let docResp = try postLoopbackMcpTool(
            port: port,
            token: token,
            toolName: "get_curve_document",
            arguments: ["id": "factory-v3-001"]
        )
        XCTAssertEqual(docResp.httpStatus, 200, "get_curve_document over loopback MCP must return HTTP 200")
        XCTAssertFalse(docResp.isError, "get_curve_document must succeed: \(docResp.toolJSON)")

        var curveObj = try XCTUnwrap(
            docResp.toolJSON["copyTemplate"] as? [String: Any],
            "Expected copyTemplate from get_curve_document"
        )
        curveObj["name"] = curveName

        let propResp = try postLoopbackMcpTool(
            port: port,
            token: token,
            toolName: "propose_custom_curve",
            arguments: [
                "operation": "create",
                "curve": curveObj,
            ]
        )
        XCTAssertEqual(propResp.httpStatus, 200, "propose_custom_curve over loopback MCP must return HTTP 200")
        XCTAssertFalse(propResp.isError, "propose_custom_curve must succeed: \(propResp.toolJSON)")
        XCTAssertEqual(propResp.toolJSON["saved"] as? Bool, false, "propose_custom_curve must NEVER auto-save")

        let proposalId = try XCTUnwrap(propResp.toolJSON["proposalId"] as? String)
        let draftCurveId = try XCTUnwrap(propResp.toolJSON["draftCurveId"] as? String)
        return (proposalId, draftCurveId)
    }

    private func verifyLoopbackCurveExists(port: Int, token: String, curveId: String) throws -> Bool {
        let docResp = try postLoopbackMcpTool(
            port: port,
            token: token,
            toolName: "get_curve_document",
            arguments: ["id": curveId]
        )
        guard docResp.httpStatus == 200, !docResp.isError,
              (docResp.toolJSON["origin"] as? String) == "local",
              let document = docResp.toolJSON["document"] as? [String: Any],
              (document["id"] as? String) == curveId else {
            return false
        }
        return true
    }
}
