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

    private func scrollToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        if element.exists && element.isHittable {
            return true
        }
        for _ in 0..<maxSwipes {
            app.swipeUp()
            if element.exists && element.isHittable {
                return true
            }
        }
        for _ in 0..<maxSwipes {
            app.swipeDown()
            if element.exists && element.isHittable {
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
        let row = app.buttons["curve_row_factory-v3-014"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Expected factory-v3-014 curve row")
        if !row.isHittable {
            // Dismiss landscape software keyboard if Return did not close it.
            let doneBtn = app.keyboards.buttons["Search"]
            if doneBtn.exists { doneBtn.tap() }
        }
        row.tap()
        let selectBtn = app.buttons["curve_select_active_button"]
        XCTAssertTrue(scrollToElement(selectBtn), "Expected curve select button")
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
        mockToggle.tap()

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
        let confirmStart = app.sheets.buttons.firstMatch
        let dialogStart = confirmStart.exists ? confirmStart : app.alerts.buttons.firstMatch
        if dialogStart.waitForExistence(timeout: 3) {
            dialogStart.tap()
        } else {
            // iPad confirmationDialog renders as popover button collection
            let anyStart = app.buttons.matching(NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")).element(boundBy: 0)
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
        XCTAssertTrue(scrollToElement(disclaimer), "Expected saved mock shot and scale disclaimer in History")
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
}
