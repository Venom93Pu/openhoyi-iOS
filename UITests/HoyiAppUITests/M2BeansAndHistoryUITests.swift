import XCTest

@MainActor
final class M2BeansAndHistoryUITests: HoyiAppUITestBase {
    func testM2BeansDelayedDeductionHistoryJournalComparisonAndShotShare() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        let landscapePrefix = deviceLandscapePrefix
        let capturePortrait = !isPadDevice || isIPad11Device
        let portraitPrefix = devicePortraitPrefix

        // 1. Beans M2: add batch (250g) -> Today Menu -> prepare dose -> confirm NO immediate deduction.
        tapNav("beans")
        let todayMenuToggle = button("beans_today_menu_toggle")
        if waitForElement(todayMenuToggle, timeout: 4), todayMenuToggle.isSelected {
            todayMenuToggle.tap()
            settle(0.15)
        }

        let addBatchBtn = button("beans_add_batch_button")
        XCTAssertTrue(waitForElement(addBatchBtn, timeout: 5), "Expected Beans Add Batch button")
        addBatchBtn.tap()

        let batchNameField = textField("beans_batch_name_field")
        XCTAssertTrue(waitForElement(batchNameField, timeout: 5), "Expected Bean Name field")
        batchNameField.tap()
        batchNameField.typeText("Ethiopia QA")

        let batchWeightField = textField("beans_batch_weight_field")
        XCTAssertTrue(batchWeightField.exists, "Expected Bean Weight field")
        batchWeightField.tap()
        if let currentVal = batchWeightField.value as? String, currentVal.isEmpty {
            batchWeightField.typeText("250")
        }
        dismissKeyboardIfPresent()

        let saveBatchBtn = button("beans_batch_save_button")
        XCTAssertTrue(waitForElement(saveBatchBtn, timeout: 4), "Expected Save Bean Batch button")
        saveBatchBtn.tap()

        let beanRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'beans_row_'")).firstMatch
        XCTAssertTrue(waitForElement(beanRow, timeout: 6), "Expected newly saved bean batch row")
        beanRow.tap()

        XCTAssertTrue(waitForElement(todayMenuToggle, timeout: 4), "Expected Today Menu toggle")
        if !todayMenuToggle.isSelected {
            todayMenuToggle.tap()
            settle(0.2)
        }
        attachQAScreenshot("\(landscapePrefix)_05_beans_workbench")

        // Prepare dose (default 18g) and assert balance stays 250 g (delayed deduction!).
        let prepareDoseBtn = button("beans_prepare_dose_button")
        XCTAssertTrue(scrollInRightPaneToElement(prepareDoseBtn) || scrollToElement(prepareDoseBtn), "Expected Prepare Dose button")
        prepareDoseBtn.tap()
        let clearPreparedBtn = button("beans_clear_prepared_button")
        XCTAssertTrue(waitForElement(clearPreparedBtn, timeout: 5), "Expected prepared dose banner after Prepare Dose")
        let rowTextBeforeBrew = beanRow.label
        XCTAssertFalse(rowTextBeforeBrew.contains("232"), "Stock must NOT be deducted immediately on Prepare Dose (got \(rowTextBeforeBrew))")
        XCTAssertTrue(
            rowTextBeforeBrew.contains("250") || app.staticTexts.matching(NSPredicate(format: "label CONTAINS '250'")).firstMatch.exists,
            "Stock balance must remain 250 g before real extraction completes"
        )

        // 2. Two self-contained Mock extractions -> History + Brew Journal + DualShotComparison + ShotShare/CSV.
        tapNav("brew")
        runQuickMockExtraction(durationSeconds: 1.6)
        let backAfterFirst = button("extraction_back_button")
        if backAfterFirst.exists && backAfterFirst.isHittable { backAfterFirst.tap() }
        settle(0.2)
        runQuickMockExtraction(durationSeconds: 1.6)
        let backAfterSecond = button("extraction_back_button")
        if backAfterSecond.exists && backAfterSecond.isHittable { backAfterSecond.tap() }

        tapNav("history")
        let disclaimer = anyEl("history_scale_disclaimer_banner")
        XCTAssertTrue(scrollInRightPaneToElement(disclaimer) || scrollToElement(disclaimer), "Expected history scale disclaimer banner")
        let sampleCountText = staticText("history_sample_count_value")
        XCTAssertTrue(waitForElement(sampleCountText, timeout: 5), "Expected sample count tile")
        XCTAssertTrue(
            waitUntil(timeout: 6.0) { sampleCountText.label != "0" && sampleCountText.label != "…" },
            "Expected non-zero sample count in History detail, got: \(sampleCountText.label)"
        )
        attachQAScreenshot("\(landscapePrefix)_06_history_journal")

        // Open DualShotComparison & verify M5a 6-metric comparison (includes WATER_FLOW, strictly excludes cup FLOW).
        let compareBtn = button("history_compare_button")
        XCTAssertTrue(scrollInRightPaneToElement(compareBtn) || scrollToElement(compareBtn), "Expected History Compare button")
        compareBtn.tap()
        let compareSeriesBtn = button("comparison_series_selector_button")
        XCTAssertTrue(waitForElement(compareSeriesBtn, timeout: 5), "Expected DualShotComparison series selector button")
        let metricsContainer = anyEl("comparison_5_metrics_container")
        XCTAssertTrue(scrollToElement(metricsContainer, maxSwipes: 6), "Expected DualShotComparison metrics container")
        let forbiddenCupFlowLabels = metricsContainer.staticTexts.matching(
            NSPredicate(format: "label == 'FLOW' OR label CONTAINS[c] '液流速' OR label CONTAINS[c] 'Cup flow' OR label CONTAINS[c] 'g/s'")
        )
        XCTAssertEqual(forbiddenCupFlowLabels.count, 0, "DualShotComparison must strictly exclude live-only cup FLOW metric")
        attachQAScreenshot("\(landscapePrefix)_07_dual_shot_comparison_5metrics")
        if isIPad11Device {
            let win = app.windows.firstMatch
            let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            for _ in 0..<3 {
                fastDrag(from: start, to: end)
            }
            attachQAScreenshot("ipad11_07b_dual_shot_comparison_yield")
        }
        closeTopModalSheet()

        // Open ShotShareWorkbench & verify copy note + CSV controls.
        let shareBtn = button("history_share_button")
        XCTAssertTrue(scrollInRightPaneToElement(shareBtn) || scrollToElement(shareBtn), "Expected History Share button")
        shareBtn.tap()
        let copyNoteBtn = button("shot_share_copy_note_button")
        XCTAssertTrue(scrollToElement(copyNoteBtn, maxSwipes: 5), "Expected ShotShare copy note button")
        let csvBtn = button("shot_share_csv_button")
        XCTAssertTrue(scrollToElement(csvBtn, maxSwipes: 5), "Expected ShotShare CSV export button")
        settle(0.4)
        attachQAScreenshot("\(landscapePrefix)_08_shot_share_poster")
        if isIPad11Device {
            let shotThemePicker = segmented("shot_share_theme_picker")
            if scrollCenterToElement(shotThemePicker, maxSwipes: 4) {
                shotThemePicker.buttons.element(boundBy: 1).tap()
                settle(0.35)
                let win = app.windows.firstMatch
                let dragTop = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
                let dragBottom = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                fastDrag(from: dragTop, to: dragBottom, hold: 0.06)
                settle(0.25)
                attachQAScreenshot("ipad11_08b_shot_share_obsidian_poster")
                // Restore Porcelain so sandbox stays clean.
                if scrollCenterToElement(shotThemePicker, maxSwipes: 4) {
                    shotThemePicker.buttons.element(boundBy: 0).tap()
                    settle(0.15)
                }
            }
        }
        closeTopModalSheet()

        // 3. Portrait visual QA set for Beans, History, Comparison & ShotShare on iPhone 18 Pro Max & iPad 11".
        if capturePortrait {
            setOrientation(.portrait)
            XCTAssertTrue(waitForElement(button("nav_bottom_history"), timeout: 4), "Portrait layout must use bottom bar shell")

            tapNav("beans")
            attachQAScreenshot("\(portraitPrefix)_05_beans_workbench")

            tapNav("history")
            if !button("history_compare_button").exists {
                let firstHistRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history_row_'")).firstMatch
                if waitForElement(firstHistRow, timeout: 3) && firstHistRow.isHittable {
                    firstHistRow.tap()
                    settle(0.15)
                }
            }
            attachQAScreenshot("\(portraitPrefix)_06_history_journal")

            let pCompareBtn = button("history_compare_button")
            if scrollToElement(pCompareBtn, maxSwipes: 5) {
                pCompareBtn.tap()
                let pMetrics = anyEl("comparison_5_metrics_container")
                _ = scrollToElement(pMetrics, maxSwipes: 5)
                attachQAScreenshot("\(portraitPrefix)_07_dual_shot_comparison_5metrics")
                closeTopModalSheet()
            }

            let pShareBtn = button("history_share_button")
            if scrollToElement(pShareBtn, maxSwipes: 5) {
                pShareBtn.tap()
                settle(0.35)
                attachQAScreenshot("\(portraitPrefix)_08_shot_share_poster")
                closeTopModalSheet()
            }
        }

        // Cleanup: clear prepared dose & exit Today Menu so clone sandbox remains neutral.
        tapNav("beans")
        let clearRestore = button("beans_clear_prepared_button")
        if clearRestore.exists && clearRestore.isHittable {
            clearRestore.tap()
            settle(0.15)
        }
        let todayRestore = button("beans_today_menu_toggle")
        if todayRestore.exists && todayRestore.isSelected && todayRestore.isHittable {
            todayRestore.tap()
            settle(0.15)
        }
    }
}
