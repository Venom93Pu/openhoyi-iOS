import XCTest

@MainActor
final class M5aUpstreamSyncUITests: HoyiAppUITestBase {
    func testM5aUpstreamSyncSmoothingLeftLeverBentoDefaultBeanAndSixCurves() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        let landscapePrefix = deviceLandscapePrefix

        // Ensure Chinese + Medium baseline for deterministic assertions.
        tapNav("settings")
        let langPickerInit = segmented("settings_language_picker")
        if scrollInRightPaneToElement(langPickerInit, maxSwipes: 5) || scrollToElement(langPickerInit, maxSwipes: 5) {
            if !langPickerInit.buttons.element(boundBy: 0).isSelected {
                langPickerInit.buttons.element(boundBy: 0).tap()
                _ = waitUntil(timeout: 2.0) { langPickerInit.buttons.element(boundBy: 0).isSelected }
            }
        }

        // 1. Settings left-column bottom `#378` Chart Display smoothing toggle.
        let chartDisplaySection = anyEl("settings_chart_display_section")
        let smoothingToggle = resolveSwitch("settings_chart_smoothing_toggle")
        XCTAssertTrue(
            scrollInLeftPaneToElement(smoothingToggle, maxSwipes: 12) || scrollToElement(smoothingToggle, maxSwipes: 12),
            "Expected settings_chart_smoothing_toggle at bottom of Settings left column"
        )
        XCTAssertTrue(chartDisplaySection.exists, "Expected settings_chart_display_section header")
        let initialSmoothing = (smoothingToggle.value as? String) ?? "1"
        XCTAssertEqual(initialSmoothing, "1", "Adaptive curve smoothing (#378) must default to ON")
        setSwitch(smoothingToggle, to: false)
        XCTAssertEqual(smoothingToggle.value as? String, "0", "Adaptive curve smoothing toggle must switch OFF")
        setSwitch(smoothingToggle, to: true)
        XCTAssertEqual(smoothingToggle.value as? String, "1", "Adaptive curve smoothing toggle must switch back ON")
        attachQAScreenshot("\(landscapePrefix)_m5a_01_settings_chart_smoothing")

        // 2. Beans 3-layer Bento (zero print placeholder), <1 cup highlight, and Default Bean flow.
        tapNav("beans")
        // Ensure inventory list mode (exit Today Menu if previously active).
        let todayToggle = button("beans_today_menu_toggle")
        if waitForElement(todayToggle, timeout: 4), todayToggle.isSelected {
            todayToggle.tap()
            settle(0.15)
        }

        // 2a. Add a low-stock (<1 cup: 12g vs 18g default dose) batch to verify `<1` warm-gold Bento card.
        let addBatchBtn = button("beans_add_batch_button")
        XCTAssertTrue(waitForElement(addBatchBtn, timeout: 5), "Expected Beans Add Batch button")
        addBatchBtn.tap()

        let batchNameField = textField("beans_batch_name_field")
        XCTAssertTrue(waitForElement(batchNameField, timeout: 5), "Expected Bean Name field")
        batchNameField.tap()
        batchNameField.typeText("Kenya M5a Low")

        let batchWeightField = textField("beans_batch_weight_field")
        XCTAssertTrue(batchWeightField.exists, "Expected Bean Weight field")
        batchWeightField.tap()
        batchWeightField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "12")
        dismissKeyboardIfPresent()

        let entryPreview = anyEl("beans_entry_cups_preview")
        XCTAssertTrue(
            waitForElement(entryPreview, timeout: 4),
            "Expected live cup estimate preview in Add Bean sheet"
        )
        let saveBatchBtn = button("beans_batch_save_button")
        XCTAssertTrue(waitForElement(saveBatchBtn, timeout: 4), "Expected Save Bean Batch button")
        saveBatchBtn.tap()
        _ = waitUntilElementGone(saveBatchBtn, timeout: 4)

        // Verify 3-layer Bento cards, `<1` badge, edit-only header, and ZERO print button/placeholder.
        let cupMatrixCard = anyEl("beans_bento_cup_matrix_card")
        XCTAssertTrue(
            scrollInRightPaneToElement(cupMatrixCard, maxSwipes: 5) || scrollToElement(cupMatrixCard, maxSwipes: 5),
            "Expected Bento Card 1 (dual dot-matrix cup card)"
        )
        XCTAssertTrue(
            anyEl("beans_bento_cups_value").exists,
            "Expected dot-matrix cups value inside Bento Card 1"
        )
        let lowCupBadge = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '不足 1 杯' OR label CONTAINS '<1 cup' OR label CONTAINS '<1'")
        ).firstMatch
        XCTAssertTrue(lowCupBadge.exists, "Expected <1 cup highlight for 12g batch")

        let editBtn = button("beans_detail_edit_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(editBtn, maxSwipes: 4) || editBtn.exists,
            "Expected edit-only pencil button in Bento header"
        )
        let forbiddenPrintButtons = app.buttons.matching(
            NSPredicate(format: "identifier CONTAINS[c] 'print' OR label CONTAINS[c] '打印' OR label CONTAINS[c] 'Print'")
        )
        XCTAssertEqual(forbiddenPrintButtons.count, 0, "Bean detail must have strictly zero print button / printer placeholder")

        let freshnessCard = anyEl("beans_bento_freshness_card")
        XCTAssertTrue(
            scrollInRightPaneToElement(freshnessCard, maxSwipes: 6) || scrollToElement(freshnessCard, maxSwipes: 6),
            "Expected Bento Card 2 (freshness progress + 3-col dates)"
        )
        let defaultLedgerCard = anyEl("beans_bento_default_ledger_card")
        XCTAssertTrue(
            scrollInRightPaneToElement(defaultLedgerCard, maxSwipes: 6) || scrollToElement(defaultLedgerCard, maxSwipes: 6),
            "Expected Bento Card 3 (default bean + ledger)"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_02_beans_bento_low_cup")

        // 2b. Add a full 250g batch and set it as Default Extraction Bean.
        XCTAssertTrue(waitForElement(addBatchBtn, timeout: 5))
        addBatchBtn.tap()
        XCTAssertTrue(waitForElement(batchNameField, timeout: 5))
        batchNameField.tap()
        batchNameField.typeText("Colombia M5a Default")
        dismissKeyboardIfPresent()
        XCTAssertTrue(waitForElement(saveBatchBtn, timeout: 4))
        saveBatchBtn.tap()
        _ = waitUntilElementGone(saveBatchBtn, timeout: 4)

        // Clear any leftover explicit prepared dose so Default Bean resolves directly to `.defaultReady`.
        let clearPreparedBtn = button("beans_clear_prepared_button")
        if clearPreparedBtn.exists && clearPreparedBtn.isHittable {
            clearPreparedBtn.tap()
            _ = waitUntilElementGone(clearPreparedBtn, timeout: 2)
        }

        let defaultBeanToggle = resolveSwitch("beans_default_bean_toggle")
        XCTAssertTrue(
            scrollInRightPaneToElement(defaultBeanToggle, maxSwipes: 8) || scrollToElement(defaultBeanToggle, maxSwipes: 8),
            "Expected Studio monochrome default bean toggle in Bento Card 3"
        )
        setSwitch(defaultBeanToggle, to: true)
        XCTAssertEqual(defaultBeanToggle.value as? String, "1", "Default bean toggle must persist ON")
        XCTAssertTrue(
            waitForElement(button("beans_default_dose_chip"), timeout: 4),
            "Expected default bean dose chip when default bean is active"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_03_beans_default_active")

        // 3. Extraction: Default Bean Pill, 6+1 Curve Selector, and Mock 30s Left Lever (`observeOnly` hides red stop!).
        tapNav("brew")
        let openExt = button("home_open_extraction")
        XCTAssertTrue(scrollToElement(openExt, maxSwipes: 5), "Expected open extraction button")
        openExt.tap()

        let startExt = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startExt, timeout: 5), "Expected idle extraction start button")

        // 3a. Verify Default Bean Pill in Extraction Header & Skip action in sheet.
        let beanPill = button("extraction_header_bean_pill")
        XCTAssertTrue(waitForElement(beanPill, timeout: 4), "Expected Studio monochrome extraction header bean pill")
        tapElementCenterOrDirect(beanPill)
        let skipBeanBtn = button("extraction_bean_skip_button")
        XCTAssertTrue(
            scrollCenterToElement(skipBeanBtn, maxSwipes: 4) && skipBeanBtn.exists,
            "Expected Skip-for-next-shot action in extraction default bean sheet"
        )
        closeTopModalSheet()

        // 3b. Verify 6-curve selector renders all 6 standard curves cleanly without crash or truncation.
        let seriesSelectorBtn = button("chart_series_selector_button")
        XCTAssertTrue(
            waitForElement(seriesSelectorBtn, timeout: 4) || scrollCenterToElement(seriesSelectorBtn, maxSwipes: 4),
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
            let optionBtn = button(metricId)
            XCTAssertTrue(
                waitForElement(optionBtn, timeout: 3) || scrollCenterToElement(optionBtn, maxSwipes: 4),
                "Expected 6-curve selector option \(metricId)"
            )
        }
        // Toggle water_flow off then back on to verify live persistence without crash.
        let waterFlowOpt = button("chart_series_option_water_flow")
        tapElementCenterOrDirect(waterFlowOpt)
        settle(0.12)
        tapElementCenterOrDirect(waterFlowOpt)
        settle(0.12)
        closeTopModalSheet()

        // 3c. Trigger Mock 30s Left Lever -> verify pure left-lever `observeOnly` STRICTLY HIDES red BLE emergency stop!
        let mockLeverBtn = button("extraction_mock_manual_lever_button")
        XCTAssertTrue(
            waitForElement(mockLeverBtn, timeout: 4) || scrollToElement(mockLeverBtn, maxSwipes: 4),
            "Expected Mock 30s left lever simulation button"
        )
        tapElementCenterOrDirect(mockLeverBtn)
        let leverStartedAt = Date()

        let manualHeader = anyEl("extraction_studio_manual_header")
        XCTAssertTrue(waitForElement(manualHeader, timeout: 5), "Expected Studio monochrome manual header on left lever")
        let observeBar = anyEl("extraction_left_lever_observe_bar")
        XCTAssertTrue(waitForElement(observeBar, timeout: 5), "Expected honest monochrome observe-only bar in landscape")

        // HARDWARE SAFETY RED LINE: red BLE emergency stop MUST NOT exist during pure physical left lever.
        let emergencyStop = button("extraction_emergency_stop")
        XCTAssertFalse(
            emergencyStop.exists,
            "Red BLE emergency stop MUST be strictly hidden during pure left-lever observeOnly"
        )

        // Allow Mock 30s left lever samples (`v5`, leverOpeningPercent) to accumulate for 2.2s.
        settle(2.2)
        XCTAssertFalse(
            emergencyStop.exists,
            "Red BLE emergency stop MUST remain strictly hidden throughout left-lever shot"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_04_mock_left_lever_observe_only")

        // Verify 6+1 curve selector now exposes the 7th monochrome `lever_opening` curve.
        XCTAssertTrue(waitForElement(seriesSelectorBtn, timeout: 4))
        XCTAssertTrue(
            waitUntil(timeout: 3.0) { seriesSelectorBtn.label.contains("/7") },
            "Expected 6+1 curve fraction (/7) when leverOpening samples are present, got: \(seriesSelectorBtn.label)"
        )
        tapElementCenterOrDirect(seriesSelectorBtn)
        let leverOption = button("chart_series_option_lever_opening")
        XCTAssertTrue(
            waitForElement(leverOption, timeout: 3) || scrollCenterToElement(leverOption, maxSwipes: 5),
            "Expected 7th lever_opening option in chart series selector during left-lever shot"
        )
        closeTopModalSheet()

        // On iPhone, also verify portrait pure-left-lever collapses bottom dock while keeping red stop strictly hidden.
        if !isPadDevice {
            setOrientation(.portrait)
            _ = waitUntilElementGone(observeBar, timeout: 3)
            XCTAssertFalse(
                emergencyStop.exists,
                "iPhone portrait pure left-lever must strictly hide red BLE emergency stop"
            )
            XCTAssertFalse(
                observeBar.exists,
                "iPhone portrait pure left-lever must collapse bottom dock to give vertical height to chart"
            )
            attachQAScreenshot("iphone_portrait_m5a_04_mock_left_lever_collapsed_dock")
            setOrientation(.landscapeLeft)
            _ = waitForElement(mockLeverBtn, timeout: 4)
        }

        // Ensure >=13.0s elapsed (> PassiveShotDetector.minManualCupSeconds == 12s) so M5d's
        // short-rinse filter treats this left-lever shot as a real cup in History detail.
        let leverElapsed = Date().timeIntervalSince(leverStartedAt)
        if leverElapsed < 13.0 {
            settle(13.0 - leverElapsed)
        }

        // Stop Mock 30s Left Lever and verify clean return to idle + v5 history entry.
        XCTAssertTrue(waitForElement(mockLeverBtn, timeout: 4))
        tapElementCenterOrDirect(mockLeverBtn)
        XCTAssertTrue(waitForElement(startExt, timeout: 6), "Expected clean return to idle after stopping Mock left lever")

        let backBtn = button("extraction_back_button")
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
        }

        // 4. Verify saved v5 left-lever shot renders 6+1 curves cleanly in History Detail.
        tapNav("history")
        let histSampleCount = staticText("history_sample_count_value")
        XCTAssertTrue(
            scrollInRightPaneToElement(histSampleCount, maxSwipes: 5) || waitForElement(histSampleCount, timeout: 5),
            "Expected sample count tile in History detail"
        )
        XCTAssertTrue(
            waitUntil(timeout: 6.0) { histSampleCount.label != "0" && histSampleCount.label != "…" },
            "Expected non-zero sample count in History detail, got: \(histSampleCount.label)"
        )

        let histSeriesBtn = button("chart_series_selector_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(histSeriesBtn, maxSwipes: 6) || scrollToElement(histSeriesBtn, maxSwipes: 6),
            "Expected 6+1 chart series selector in History detail"
        )
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { histSeriesBtn.label.contains("/7") },
            "Expected 6+1 curve fraction (/7) in History detail, got: \(histSeriesBtn.label)"
        )
        attachQAScreenshot("\(landscapePrefix)_m5a_05_history_v5_lever_curve")

        // Cleanup: turn off default bean toggle so simulator clone sandbox stays neutral.
        tapNav("beans")
        let defaultCleanupToggle = resolveSwitch("beans_default_bean_toggle")
        if (scrollInRightPaneToElement(defaultCleanupToggle, maxSwipes: 8) || scrollToElement(defaultCleanupToggle, maxSwipes: 8)),
           (defaultCleanupToggle.value as? String) == "1"
        {
            setSwitch(defaultCleanupToggle, to: false)
        }
    }
}
