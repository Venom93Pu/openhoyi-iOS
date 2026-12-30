import XCTest

@MainActor
final class HoyiAppSimulatorSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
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

    private func tapNav(_ destination: String) {
        let rail = app.buttons["nav_rail_\(destination)"]
        if rail.waitForExistence(timeout: 2) {
            if !rail.isHittable {
                let railScroll = app.scrollViews["nav_rail_scroll"]
                if railScroll.exists {
                    for _ in 0..<3 where !rail.isHittable {
                        railScroll.swipeUp()
                    }
                    for _ in 0..<3 where !rail.isHittable {
                        railScroll.swipeDown()
                    }
                }
            }
            XCTAssertTrue(rail.isHittable, "Rail nav button for \(destination) should be hittable after scrolling")
            rail.tap()
            return
        }
        let bottom = app.buttons["nav_bottom_\(destination)"]
        XCTAssertTrue(bottom.waitForExistence(timeout: 4), "Missing nav button for \(destination)")
        bottom.tap()
    }

    private func isSafelyHittableInViewport(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let winFrame = app.windows.firstMatch.frame
        let f = element.frame
        guard f.width > 1, f.height > 1 else { return false }
        guard f.minY >= winFrame.minY + 16, f.maxY <= winFrame.maxY - 16,
              f.minX >= winFrame.minX + 4, f.maxX <= winFrame.maxX - 4 else {
            return false
        }
        return element.isHittable
    }

    private func scrollToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        if isSafelyHittableInViewport(element) {
            return true
        }
        for _ in 0..<maxSwipes {
            app.swipeUp()
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        for _ in 0..<maxSwipes {
            app.swipeDown()
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        return element.exists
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
        app.launch()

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
        XCTAssertTrue(scrollToElement(toggleReadOnly))
        toggleReadOnly.tap()
        XCTAssertTrue(app.descendants(matching: .any)["extraction_readonly_tare_banner"].waitForExistence(timeout: 3))
        toggleReadOnly.tap()
        sleep(1)

        let injectC11 = app.buttons["mock_inject_c11"]
        XCTAssertTrue(scrollToElement(injectC11))
        injectC11.tap()
        XCTAssertTrue(app.descendants(matching: .any)["extraction_dynamic_island"].waitForExistence(timeout: 4), "C11 alarm must surface in Dynamic Island")
        XCTAssertFalse(startExt.isEnabled, "C11 blocking alarm must block extraction start")
        let clearAlarm = app.buttons["mock_clear_alarm"]
        XCTAssertTrue(scrollToElement(clearAlarm))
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
        XCTAssertTrue(scrollToElement(injectUnknown))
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
        app.launch()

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
        settle(0.8)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissKeyboardIfPresent() {
        if app.keyboards.count > 0 {
            let dismissKey = app.keyboards.buttons.matching(
                NSPredicate(format: "label IN {'Done', 'Return', '完成', '搜索', 'Search', 'Go', 'Hide keyboard'}")
            ).firstMatch
            if dismissKey.exists && dismissKey.isHittable {
                dismissKey.tap()
                settle(0.4)
                return
            }
            let navTitle = app.navigationBars.firstMatch
            if navTitle.exists && navTitle.isHittable {
                navTitle.tap()
                settle(0.4)
            }
        }
    }

    private func closeTopModalSheet() {
        let closeBtn = app.navigationBars.buttons.matching(
            NSPredicate(format: "label IN {'关闭', 'Close', '取消', 'Cancel'}")
        ).firstMatch
        if closeBtn.waitForExistence(timeout: 3) && closeBtn.isHittable {
            closeBtn.tap()
            settle(0.6)
            return
        }
        let firstNavBtn = app.navigationBars.buttons.element(boundBy: 0)
        if firstNavBtn.exists && firstNavBtn.isHittable {
            firstNavBtn.tap()
            settle(0.6)
            return
        }
        app.swipeDown()
        settle(0.6)
    }

    private func scrollInRightPaneToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        if isSafelyHittableInViewport(element) {
            return true
        }
        let win = app.windows.firstMatch
        let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.72))
        let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.25))
        for _ in 0..<maxSwipes {
            start.press(forDuration: 0.05, thenDragTo: end)
            settle(0.3)
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        for _ in 0..<maxSwipes {
            end.press(forDuration: 0.05, thenDragTo: start)
            settle(0.3)
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        return element.exists
    }

    private func scrollInLeftPaneToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        if isSafelyHittableInViewport(element) {
            return true
        }
        let win = app.windows.firstMatch
        let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.72))
        let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.25))
        for _ in 0..<maxSwipes {
            start.press(forDuration: 0.05, thenDragTo: end)
            settle(0.3)
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        for _ in 0..<maxSwipes {
            end.press(forDuration: 0.05, thenDragTo: start)
            settle(0.3)
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        return element.exists
    }

    private func scrollCenterToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        if isSafelyHittableInViewport(element) {
            return true
        }
        let win = app.windows.firstMatch
        let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
        let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        for _ in 0..<maxSwipes {
            start.press(forDuration: 0.05, thenDragTo: end)
            settle(0.3)
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        for _ in 0..<maxSwipes {
            end.press(forDuration: 0.05, thenDragTo: start)
            settle(0.3)
            if isSafelyHittableInViewport(element) {
                return true
            }
        }
        return element.exists
    }

    private func runQuickMockExtraction(durationSeconds: TimeInterval = 2.0) {
        let openExt = app.buttons["home_open_extraction"]
        if openExt.exists && openExt.isHittable {
            openExt.tap()
        } else if scrollToElement(openExt) {
            openExt.tap()
        }
        let startExt = app.buttons["extraction_start_button"]
        XCTAssertTrue(startExt.waitForExistence(timeout: 5), "Expected extraction start button")
        if !startExt.isEnabled {
            // Ensure clean state before starting mock extraction.
            let backBtn = app.buttons["extraction_back_button"]
            if backBtn.exists && backBtn.isHittable { backBtn.tap() }
            return
        }
        startExt.tap()
        let confirmSheetBtn = app.sheets.buttons.matching(
            NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")
        ).firstMatch
        let confirmAlertBtn = app.alerts.buttons.matching(
            NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")
        ).firstMatch
        if confirmSheetBtn.waitForExistence(timeout: 2) {
            confirmSheetBtn.tap()
        } else if confirmAlertBtn.waitForExistence(timeout: 2) {
            confirmAlertBtn.tap()
        } else {
            let popoverBtn = app.buttons.matching(
                NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")
            ).element(boundBy: 0)
            XCTAssertTrue(popoverBtn.waitForExistence(timeout: 3), "Expected start confirmation button")
            popoverBtn.tap()
        }

        let stopBtn = app.buttons["extraction_emergency_stop"]
        XCTAssertTrue(stopBtn.waitForExistence(timeout: 5), "Expected emergency stop during mock extraction")
        settle(durationSeconds)
        stopBtn.tap()
        XCTAssertTrue(startExt.waitForExistence(timeout: 6), "Expected extraction to return idle after stop")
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
        app.launch()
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
        app.launch()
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
}
