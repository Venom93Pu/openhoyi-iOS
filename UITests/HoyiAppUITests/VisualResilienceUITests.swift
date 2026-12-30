import XCTest

@MainActor
final class VisualResilienceUITests: HoyiAppUITestBase {
    func testBilingualEnglishAndLargeFontScaleVisualResilience() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        // Switch to Large (1.1x) font via Preview -> Apply (idempotent even if a prior run left Large active),
        // and switch language to English.
        tapNav("settings")
        let fontPicker = segmented("settings_font_picker")
        XCTAssertTrue(
            scrollInLeftPaneToElement(fontPicker, maxSwipes: 6) || scrollToElement(fontPicker),
            "Expected font size segmented picker"
        )
        if fontPicker.buttons.element(boundBy: 2).isSelected {
            fontPicker.buttons.element(boundBy: 0).tap()
            let resetApply = button("settings_font_apply")
            XCTAssertTrue(
                scrollInLeftPaneToElement(resetApply, maxSwipes: 4) || scrollToElement(resetApply),
                "Previewing 0.9x font must show Apply button"
            )
            resetApply.tap()
            _ = waitUntilElementGone(resetApply, timeout: 3)
        }
        XCTAssertTrue(scrollInLeftPaneToElement(fontPicker, maxSwipes: 4) || scrollToElement(fontPicker))
        fontPicker.buttons.element(boundBy: 2).tap()

        let applyFont = button("settings_font_apply")
        XCTAssertTrue(
            scrollInLeftPaneToElement(applyFont, maxSwipes: 4) || scrollToElement(applyFont),
            "Previewing 1.1x font must show Apply button before persisting"
        )
        applyFont.tap()
        _ = waitUntilElementGone(applyFont, timeout: 3)

        let langPicker = segmented("settings_language_picker")
        XCTAssertTrue(
            scrollInRightPaneToElement(langPicker, maxSwipes: 6) || scrollToElement(langPicker),
            "Expected language segmented picker"
        )
        langPicker.buttons["English"].tap()
        _ = waitUntil(timeout: 3.0) { langPicker.buttons["English"].isSelected }

        // Select 90°C curve and inspect Landscape Home + Rail Preheat in English 1.1x (triggers 164pt dial on iPhone landscape!).
        selectCurve90C()
        _ = waitUntil(timeout: 2.0) { app.keyboards.count == 0 }
        XCTAssertEqual(app.keyboards.count, 0, "Software keyboard must be dismissed when switching away from Curves search")
        let railCard = anyEl("preheat_rail_card")
        XCTAssertTrue(waitForElement(railCard, timeout: 6))
        let standbyFrame = railCard.frame
        attachScreenshot("06-home-landscape-en-large")

        let startPreheat = button("home_start_preheat_button")
        XCTAssertTrue(scrollToElement(startPreheat))
        startPreheat.tap()
        let railAction = button("preheat_rail_action")
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { railAction.exists && railAction.label.contains("Cancel") },
            "Expected English Cancel action on preheat rail card"
        )
        XCTAssertEqual(railCard.frame.height, standbyFrame.height, accuracy: 0.5, "EN 1.1x preheat rail card must maintain 0pt height delta")
        attachScreenshot("07-preheat-landscape-en-large")
        if railAction.label.contains("Cancel") || railAction.label.contains("取消") {
            railAction.tap()
            _ = waitUntil(timeout: 3.0) {
                !railAction.label.contains("Cancel") && !railAction.label.contains("取消")
            }
        }

        // Rotate to Portrait and verify bottom-bar shell, safe areas, and extraction dock in EN 1.1x.
        setOrientation(.portrait)
        let bottomBrew = button("nav_bottom_brew")
        _ = waitForElement(bottomBrew, timeout: 4)
        attachScreenshot("08-home-portrait-en-large")

        let openExt = button("home_open_extraction")
        XCTAssertTrue(scrollToElement(openExt))
        openExt.tap()
        let startBtn = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startBtn, timeout: 5))
        XCTAssertGreaterThanOrEqual(startBtn.frame.height, 55.5)
        XCTAssertLessThanOrEqual(startBtn.frame.maxY, currentWindowFrame().maxY + 0.5)
        attachScreenshot("09-extraction-portrait-en-large")

        // Restore Chinese + Medium font so simulator clone sandbox remains clean for subsequent classes.
        let backBtn = button("extraction_back_button")
        if backBtn.exists && backBtn.isHittable { backBtn.tap() }
        tapNav("settings")
        let langPickerRestore = segmented("settings_language_picker")
        if scrollToElement(langPickerRestore) {
            langPickerRestore.buttons.element(boundBy: 0).tap()
        }
        let fontPickerRestore = segmented("settings_font_picker")
        if scrollToElement(fontPickerRestore) {
            fontPickerRestore.buttons.element(boundBy: 1).tap()
            let applyRestore = button("settings_font_apply")
            if waitForElement(applyRestore, timeout: 2) {
                applyRestore.tap()
                _ = waitUntilElementGone(applyRestore, timeout: 2)
            }
        }
    }
}
