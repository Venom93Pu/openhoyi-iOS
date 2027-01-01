import XCTest

@MainActor
final class M9ExtractionLabUITests: HoyiAppUITestBase {

    // MARK: - Test 1: History P–Q Phase Portrait, Consistency Scorecard & Lever-to-Auto Clone -> Editor

    func testHistoryPhasePortraitConsistencyAndCloneToEditor() throws {
        launchForLabDevice()

        // Always pull a fresh >= 3.2s Mock shot so the newest History entry has ample active
        // hydraulic telemetry (>= 2.0s & >= 6 samples) for LeverToAutoCurveFitter.fit.
        runLabMockExtraction(durationSeconds: 3.2)

        openLatestHistoryDetail()

        // 1. Switch to P–Q Phase Portrait, assert canvas exists, then switch back to Timeline.
        let pqModeBtn = button("history_chart_mode_pq")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(pqModeBtn, upFirst: false),
            "Expected history_chart_mode_pq in History detail"
        )
        XCTAssertGreaterThanOrEqual(pqModeBtn.frame.height, 47.5, "history_chart_mode_pq must be >= 48pt")
        pqModeBtn.tap()

        let pqCanvasCard = anyEl("history_pq_canvas_card")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(pqCanvasCard, upFirst: false, timeout: 6),
            "Expected history_pq_canvas_card after switching to P–Q Phase Portrait"
        )
        attachQAScreenshot("\(labDevicePrefix)_m9_01_history_pq_portrait")

        let timelineModeBtn = button("history_chart_mode_timeline")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(timelineModeBtn, upFirst: true),
            "Expected history_chart_mode_timeline"
        )
        XCTAssertGreaterThanOrEqual(timelineModeBtn.frame.height, 47.5, "history_chart_mode_timeline must be >= 48pt")
        timelineModeBtn.tap()
        XCTAssertTrue(
            waitUntilElementGone(pqCanvasCard, timeout: 4),
            "Switching back to Timeline must replace history_pq_canvas_card"
        )

        // 2. Assert single-shot consistency scorecard exists (either valid 0...100 score or honest cold-start '—').
        let consistencyCard = anyEl("history_consistency_card")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(consistencyCard, upFirst: false, timeout: 8, maxSwipes: 10),
            "Expected history_consistency_card in History detail"
        )
        let scoreLabel = staticText("history_consistency_card_score")
        XCTAssertTrue(waitForElement(scoreLabel, timeout: 4), "Expected history_consistency_card_score")
        let scoreText = scoreLabel.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let validNumericScore = Int(scoreText).map { (0...100).contains($0) } ?? false
        XCTAssertTrue(
            scoreText == "—" || validNumericScore,
            "Consistency card must show honest cold-start '—' or 0...100 score, got: '\(scoreText)'"
        )

        // Verify Ghost Pin button sits beside Clone button with >= 48pt hit target.
        let pinGhostBtn = button("history_pin_ghost_button")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(pinGhostBtn, upFirst: true, maxSwipes: 8),
            "Expected history_pin_ghost_button in History detail"
        )
        XCTAssertGreaterThanOrEqual(pinGhostBtn.frame.height, 47.5, "history_pin_ghost_button must be >= 48pt")

        // 3. Tap Clone to Advanced Curve -> verify LeverToAutoCloneSheetView, toggle 3 granularities,
        //    check >= 48pt CTA, and verify handoff to AdvancedCurveEditorView.
        let cloneBtn = button("history_clone_to_advanced_button")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(cloneBtn, upFirst: true, maxSwipes: 8),
            "Expected history_clone_to_advanced_button in History detail"
        )
        XCTAssertGreaterThanOrEqual(cloneBtn.frame.height, 47.5, "history_clone_to_advanced_button must be >= 48pt")
        cloneBtn.tap()

        let cloneSheetRoot = anyEl("lever_to_auto_clone_sheet_root")
        XCTAssertTrue(waitForElement(cloneSheetRoot, timeout: 6), "Expected lever_to_auto_clone_sheet_root")
        XCTAssertTrue(waitForElement(button("clone_sheet_close_button"), timeout: 4), "Expected clone_sheet_close_button")

        for tierId in ["clone_granularity_simple", "clone_granularity_detailed", "clone_granularity_balanced"] {
            let tierBtn = button(tierId)
            XCTAssertTrue(
                waitForElement(tierBtn, timeout: 4) || scrollCloneSheetToElement(tierBtn),
                "Expected \(tierId) in LeverToAutoCloneSheetView"
            )
            XCTAssertGreaterThanOrEqual(tierBtn.frame.height, 47.5, "\(tierId) must be >= 48pt")
            tapFixedButton(tierBtn)
            settle(0.15)
        }
        attachQAScreenshot("\(labDevicePrefix)_m9_02_lever_clone_sheet")

        let openEditorBtn = button("clone_open_editor_button")
        XCTAssertTrue(waitForElement(openEditorBtn, timeout: 5), "Expected clone_open_editor_button")
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { openEditorBtn.isEnabled && openEditorBtn.isHittable },
            "clone_open_editor_button must be enabled and hittable on a >= 2s shot"
        )
        XCTAssertGreaterThanOrEqual(openEditorBtn.frame.height, 47.5, "clone_open_editor_button height must be >= 48pt")
        XCTAssertGreaterThanOrEqual(openEditorBtn.frame.width, 47.5, "clone_open_editor_button width must be >= 48pt")
        tapFixedButton(openEditorBtn)

        let advancedEditorRoot = anyEl("advanced_curve_editor_root")
        XCTAssertTrue(
            waitForElement(advancedEditorRoot, timeout: 8),
            "Tapping clone_open_editor_button must open AdvancedCurveEditorView"
        )
        XCTAssertTrue(
            waitForElement(anyEl("custom_curve_ai_draft_banner"), timeout: 4)
                || waitForElement(button("custom_curve_save_button"), timeout: 4),
            "Expected fitted draft banner or save CTA in AdvancedCurveEditorView"
        )
        attachQAScreenshot("\(labDevicePrefix)_m9_03_cloned_advanced_editor")

        closeTopModalSheet()
        XCTAssertTrue(
            waitUntilElementGone(advancedEditorRoot, timeout: 5),
            "AdvancedCurveEditorView must dismiss cleanly"
        )
    }

    // MARK: - Test 2: Blind A/B/C Cupping Lab 4-Step Anti-Spoiler & Reveal Flow

    func testBlindCuppingFourStepAntiSpoilerAndRevealFlow() throws {
        launchForLabDevice()

        // Ensure at least 2 completed History shots exist for `.historyPick`.
        ensureCompletedHistoryShots(minimumCount: 2, durationSeconds: 2.6)

        // Open Blind Cupping Lab from History toolbar (root list on iPhone portrait, left pane on iPad landscape).
        openHistoryListRoot()
        let blindLabBtn = button("history_blind_cupping_button")
        XCTAssertTrue(
            waitForElement(blindLabBtn, timeout: 5) || scrollHistoryListToElement(blindLabBtn, upFirst: true),
            "Expected history_blind_cupping_button in History toolbar"
        )
        XCTAssertGreaterThanOrEqual(blindLabBtn.frame.height, 47.5, "history_blind_cupping_button must be >= 48pt")
        tapFixedButton(blindLabBtn)

        let sheetRoot = anyEl("blind_cupping_lab_sheet_root")
        XCTAssertTrue(waitForElement(sheetRoot, timeout: 6), "Expected blind_cupping_lab_sheet_root")

        // Step 1: Verify progress step 1, pick History mode + 2 cups + unique anti-spoiler sentinel strings.
        XCTAssertTrue(waitForElement(anyEl("blind_step_1"), timeout: 4), "Expected blind_step_1")
        let historyModeBtn = button("blind_mode_history")
        XCTAssertTrue(
            scrollModalSheetExcludingBottomBar(historyModeBtn, upFirst: true) || waitForElement(historyModeBtn, timeout: 4),
            "Expected blind_mode_history"
        )
        XCTAssertGreaterThanOrEqual(historyModeBtn.frame.height, 47.5, "blind_mode_history must be >= 48pt")
        tapFixedButton(historyModeBtn)

        let grindVarBtn = button("blind_var_grind")
        if scrollModalSheetExcludingBottomBar(grindVarBtn) {
            tapFixedButton(grindVarBtn)
        }

        let cupCount2Btn = button("blind_cup_count_2")
        XCTAssertTrue(
            scrollModalSheetExcludingBottomBar(cupCount2Btn) || waitForElement(cupCount2Btn, timeout: 4),
            "Expected blind_cup_count_2"
        )
        XCTAssertGreaterThanOrEqual(cupCount2Btn.frame.height, 47.5, "blind_cup_count_2 must be >= 48pt")
        tapFixedButton(cupCount2Btn)

        let secretTokenA = "EK43-SECRET-2.4"
        let secretTokenB = "EK43-SECRET-3.2"
        enterBlindSlotText(id: "blind_slot_0_input", value: secretTokenA)
        enterBlindSlotText(id: "blind_slot_1_input", value: secretTokenB)

        let startSessionBtn = button("blind_start_session_button")
        XCTAssertTrue(waitForElement(startSessionBtn, timeout: 4), "Expected blind_start_session_button")
        XCTAssertTrue(startSessionBtn.isEnabled, "blind_start_session_button must be enabled")
        XCTAssertGreaterThanOrEqual(startSessionBtn.frame.height, 47.5, "blind_start_session_button must be >= 48pt")
        tapFixedButton(startSessionBtn)

        // Step 2: Anti-spoiler shield active; secret sentinel tokens MUST NOT appear anywhere on screen.
        let spoilerShield = anyEl("blind_spoiler_shield")
        XCTAssertTrue(waitForElement(spoilerShield, timeout: 6), "Expected blind_spoiler_shield in Step 2")
        XCTAssertTrue(waitForElement(anyEl("blind_step_2"), timeout: 4), "Expected blind_step_2")
        assertNoBlindSecretVisible(sentinelPrefix: "EK43-SECRET", stepContext: "Step 2 (before assign)")

        let quickAssignBtn = button("blind_quick_assign_history_button")
        XCTAssertTrue(
            waitForElement(quickAssignBtn, timeout: 5) || scrollModalSheetExcludingBottomBar(quickAssignBtn),
            "Expected blind_quick_assign_history_button with >= 2 completed shots"
        )
        XCTAssertGreaterThanOrEqual(quickAssignBtn.frame.height, 47.5, "blind_quick_assign_history_button must be >= 48pt")
        tapFixedButton(quickAssignBtn)

        let proceedTastingBtn = button("blind_proceed_tasting_button")
        XCTAssertTrue(
            waitUntil(timeout: 6.0) { proceedTastingBtn.exists && proceedTastingBtn.isEnabled },
            "blind_proceed_tasting_button must enable after quick assigning 2 history shots"
        )
        assertNoBlindSecretVisible(sentinelPrefix: "EK43-SECRET", stepContext: "Step 2 (after assign)")
        attachQAScreenshot("\(labDevicePrefix)_m9_04_blind_step2_masked")
        tapFixedButton(proceedTastingBtn)

        // Step 3: Anti-spoiler shield & hidden secrets still enforced during blind tasting.
        let preferCupABtn = button("blind_prefer_cup_A")
        XCTAssertTrue(
            waitForElement(preferCupABtn, timeout: 6) || scrollModalSheetExcludingBottomBar(preferCupABtn),
            "Expected blind_prefer_cup_A in Step 3"
        )
        XCTAssertTrue(anyEl("blind_step_3").exists, "Expected blind_step_3")
        XCTAssertTrue(spoilerShield.exists, "Expected blind_spoiler_shield in Step 3")
        assertNoBlindSecretVisible(sentinelPrefix: "EK43-SECRET", stepContext: "Step 3 (tasting)")

        XCTAssertGreaterThanOrEqual(preferCupABtn.frame.height, 47.5, "blind_prefer_cup_A must be >= 48pt")
        tapFixedButton(preferCupABtn)

        let revealBtn = button("blind_reveal_button")
        XCTAssertTrue(waitForElement(revealBtn, timeout: 4), "Expected blind_reveal_button")
        XCTAssertGreaterThanOrEqual(revealBtn.frame.height, 47.5, "blind_reveal_button must be >= 48pt")
        tapFixedButton(revealBtn)

        // Step 4: Revealed truth MUST now surface both sentinel tokens, save cleanly, and show >= 48pt AI CTA.
        XCTAssertTrue(waitForElement(anyEl("blind_step_4"), timeout: 6), "Expected blind_step_4")
        XCTAssertTrue(
            waitForElement(anyEl("blind_revealed_cup_A"), timeout: 6),
            "Expected blind_revealed_cup_A in Step 4"
        )
        XCTAssertTrue(
            waitUntil(timeout: 5.0) {
                self.sheetContainsVisibleText(secretTokenA) && self.sheetContainsVisibleText(secretTokenB)
            },
            "Step 4 reveal must display both previously hidden sentinel values (\(secretTokenA), \(secretTokenB))"
        )

        let saveRevealBtn = button("blind_save_reveal_button")
        XCTAssertTrue(
            scrollModalSheetExcludingBottomBar(saveRevealBtn, bottomInset: 24, maxSwipes: 10)
                || waitForElement(saveRevealBtn, timeout: 4),
            "Expected blind_save_reveal_button in Step 4"
        )
        XCTAssertGreaterThanOrEqual(saveRevealBtn.frame.height, 47.5, "blind_save_reveal_button must be >= 48pt")
        tapFixedButton(saveRevealBtn)
        XCTAssertTrue(
            waitForElement(anyEl("blind_save_feedback_banner"), timeout: 8),
            "Expected blind_save_feedback_banner after saving reveal"
        )

        let aiReviewBtn = button("blind_ai_review_button")
        XCTAssertTrue(
            scrollModalSheetExcludingBottomBar(aiReviewBtn, bottomInset: 24, maxSwipes: 10)
                || waitForElement(aiReviewBtn, timeout: 4),
            "Expected blind_ai_review_button in Step 4"
        )
        XCTAssertGreaterThanOrEqual(aiReviewBtn.frame.height, 47.5, "blind_ai_review_button height must be >= 48pt")
        XCTAssertGreaterThanOrEqual(aiReviewBtn.frame.width, 47.5, "blind_ai_review_button width must be >= 48pt")
        attachQAScreenshot("\(labDevicePrefix)_m9_05_blind_step4_revealed")

        let closeLabBtn = button("blind_lab_close_button")
        XCTAssertTrue(waitForElement(closeLabBtn, timeout: 4), "Expected blind_lab_close_button")
        tapFixedButton(closeLabBtn)
        XCTAssertTrue(
            waitUntilElementGone(sheetRoot, timeout: 5),
            "BlindCuppingLabSheetView must dismiss cleanly"
        )
    }

    // MARK: - Test 3: Dual-Shot Comparison P–Q + Consistency & Strict 5-Category Settings IA Parity

    func testDualShotComparisonPhasePortraitAndSettingsParity() throws {
        launchForLabDevice()

        // 1. Ensure >= 2 completed History shots exist, open detail, and launch DualShotComparisonView.
        ensureCompletedHistoryShots(minimumCount: 2, durationSeconds: 2.6)
        openLatestHistoryDetail()

        let compareBtn = button("history_compare_button")
        XCTAssertTrue(
            ensureVisibleInHistoryDetail(compareBtn, upFirst: false, maxSwipes: 10),
            "Expected history_compare_button in History detail"
        )
        XCTAssertGreaterThanOrEqual(compareBtn.frame.height, 47.5, "history_compare_button must be >= 48pt")
        compareBtn.tap()

        let seriesBtn = button("comparison_series_selector_button")
        XCTAssertTrue(waitForElement(seriesBtn, timeout: 6), "Expected DualShotComparisonView to open")

        // Verify A/B P–Q Phase Portrait overlay card and toggle button.
        let comparisonPqToggle = button("comparison_pq_toggle_button")
        XCTAssertTrue(
            waitForElement(comparisonPqToggle, timeout: 8)
                || scrollModalSheetExcludingBottomBar(comparisonPqToggle, bottomInset: 24),
            "Expected comparison_pq_toggle_button in DualShotComparisonView"
        )
        XCTAssertGreaterThanOrEqual(comparisonPqToggle.frame.height, 47.5, "comparison_pq_toggle_button must be >= 48pt")

        let comparisonPqCard = anyEl("comparison_pq_card")
        XCTAssertTrue(
            waitForElement(comparisonPqCard, timeout: 6)
                || scrollModalSheetExcludingBottomBar(comparisonPqCard, bottomInset: 24),
            "Expected comparison_pq_card in DualShotComparisonView"
        )

        // Verify A vs B Consistency Scorecard exists.
        let comparisonConsistencyCard = anyEl("comparison_consistency_card")
        XCTAssertTrue(
            scrollModalSheetExcludingBottomBar(comparisonConsistencyCard, bottomInset: 24, maxSwipes: 8)
                || waitForElement(comparisonConsistencyCard, timeout: 6),
            "Expected comparison_consistency_card in DualShotComparisonView"
        )
        XCTAssertTrue(
            waitForElement(staticText("comparison_consistency_card_score"), timeout: 4),
            "Expected comparison_consistency_card_score inside comparison_consistency_card"
        )
        attachQAScreenshot("\(labDevicePrefix)_m9_06_comparison_pq_consistency")

        closeTopModalSheet()
        XCTAssertTrue(
            waitUntilElementGone(seriesBtn, timeout: 5),
            "DualShotComparisonView must dismiss cleanly"
        )

        // 2. Navigate to Settings and verify strictly 5-category Settings IA (zero extra categories).
        tapNav("settings")
        let settingsRoot = anyEl("settings_root")
        XCTAssertTrue(waitForElement(settingsRoot, timeout: 6), "Expected settings_root")

        let expectedCategoryIds = [
            "settings_nav_item_appearance",
            "settings_nav_item_bar_sound",
            "settings_nav_item_ai",
            "settings_nav_item_sync_backup",
            "settings_nav_item_system",
        ]

        // On narrow portrait, ensure we are at the root overview list (not pushed into a detail).
        let sidebar = anyEl("settings_sidebar")
        if !sidebar.exists && !button(expectedCategoryIds[0]).exists {
            let backBtn = app.navigationBars.buttons.element(boundBy: 0)
            if waitForElement(backBtn, timeout: 3) && backBtn.isHittable {
                backBtn.tap()
                _ = waitForElement(anyEl("settings_narrow_overview"), timeout: 4)
            }
        }

        for id in expectedCategoryIds {
            let item = button(id)
            let found = waitForElement(item, timeout: 4)
                || (sidebar.exists
                    ? scrollInHubSidebarToElement(item, maxSwipes: 4)
                    : scrollCenterToElement(item, maxSwipes: 4))
            XCTAssertTrue(found, "Expected \(id) in 5-category Settings IA")
            XCTAssertGreaterThanOrEqual(item.frame.height, 47.5, "\(id) must be >= 48pt")
        }

        let navContainer = sidebar.exists ? sidebar : anyEl("settings_narrow_overview")
        let actualNavItems = navContainer.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'settings_nav_item_'")
        )
        XCTAssertEqual(
            actualNavItems.count,
            expectedCategoryIds.count,
            "Settings IA must contain strictly 5 categories with zero extra items, found \(actualNavItems.count)"
        )
        attachQAScreenshot("\(labDevicePrefix)_m9_07_settings_5cat_parity")
    }

    // MARK: - Device-Adaptive Helpers

    private var labDevicePrefix: String {
        isPadDevice ? deviceLandscapePrefix : devicePortraitPrefix
    }

    private func launchForLabDevice() {
        setOrientation(isPadDevice ? .landscapeLeft : .portrait)
        launchApp()
        ensureChineseLanguageIfNeeded()
    }

    private func runLabMockExtraction(durationSeconds: TimeInterval) {
        tapNav("brew")
        let openExt = button("home_open_extraction")
        XCTAssertTrue(
            waitForElement(openExt, timeout: 6) || scrollToElement(openExt, maxSwipes: 6),
            "Expected home_open_extraction on Brew home"
        )
        tapFixedButton(openExt)

        let startExt = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startExt, timeout: 6), "Expected extraction_start_button")
        XCTAssertTrue(
            waitUntil(timeout: 8.0) { startExt.isEnabled },
            "Expected extraction_start_button enabled in Mock mode"
        )
        tapFixedButton(startExt)
        confirmStartExtractionDialog()

        let stopBtn = button("extraction_emergency_stop")
        XCTAssertTrue(waitForElement(stopBtn, timeout: 6), "Expected extraction_emergency_stop during Mock shot")
        settle(durationSeconds)
        tapFixedButton(stopBtn)
        XCTAssertTrue(waitForElement(startExt, timeout: 8), "Expected extraction to return idle after stop")

        let backBtn = button("extraction_back_button")
        if waitForElement(backBtn, timeout: 2) && backBtn.isHittable {
            backBtn.tap()
            _ = waitUntilElementGone(backBtn, timeout: 4)
        }
        settle(0.25)
    }

    private func confirmStartExtractionDialog() {
        let startPredicate = NSPredicate(format: "label CONTAINS '开始' OR label CONTAINS 'Start'")
        let confirmSheetBtn = app.sheets.buttons.matching(startPredicate).firstMatch
        let confirmAlertBtn = app.alerts.buttons.matching(startPredicate).firstMatch
        let confirmPopoverBtn = app.popovers.buttons.matching(startPredicate).firstMatch
        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline {
            if confirmSheetBtn.exists {
                confirmSheetBtn.tap()
                return
            }
            if confirmAlertBtn.exists {
                confirmAlertBtn.tap()
                return
            }
            if confirmPopoverBtn.exists {
                confirmPopoverBtn.tap()
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        }
        let fallbackBtn = app.buttons.matching(startPredicate).element(boundBy: 0)
        XCTAssertTrue(waitForElement(fallbackBtn, timeout: 2), "Expected start extraction confirmation button")
        fallbackBtn.tap()
    }

    private func ensureCompletedHistoryShots(minimumCount: Int, durationSeconds: TimeInterval) {
        openHistoryListRoot()
        let endedRowsQuery = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'history_row_' AND (label CONTAINS '已结束' OR label CONTAINS 'Ended')")
        )
        let blindBtn = button("history_blind_cupping_button")
        _ = waitUntil(timeout: 4.0) { endedRowsQuery.count >= minimumCount || blindBtn.exists }
        let existingCount = endedRowsQuery.count
        let deficit = max(0, minimumCount - existingCount)
        if deficit > 0 {
            for _ in 0..<deficit {
                runLabMockExtraction(durationSeconds: durationSeconds)
            }
            openHistoryListRoot()
            XCTAssertTrue(
                waitUntil(timeout: 8.0) { endedRowsQuery.count >= minimumCount },
                "Expected at least \(minimumCount) completed History rows, got \(endedRowsQuery.count)"
            )
        }
    }

    private func openHistoryListRoot() {
        tapNav("history")
        if !isPadDevice {
            let backToList = app.buttons.matching(
                NSPredicate(format: "label CONTAINS '返回历史' OR label CONTAINS 'Back to History' OR label CONTAINS '返回列表'")
            ).firstMatch
            if backToList.exists && backToList.isHittable {
                backToList.tap()
                _ = waitUntilElementGone(backToList, timeout: 3)
            }
        }
        _ = waitUntil(timeout: 5.0) {
            self.button("history_blind_cupping_button").exists
                || self.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history_row_'")).firstMatch.exists
        }
    }

    private func openLatestHistoryDetail() {
        openHistoryListRoot()
        let firstRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history_row_'")).firstMatch
        XCTAssertTrue(
            waitForElement(firstRow, timeout: 6) || scrollHistoryListToElement(firstRow, upFirst: true),
            "Expected at least one history_row_* entry"
        )
        tapFixedButton(firstRow)

        let sampleCount = staticText("history_sample_count_value")
        XCTAssertTrue(
            waitForElement(sampleCount, timeout: 6) || scrollHistoryDetailToElement(sampleCount),
            "Expected history_sample_count_value in History detail"
        )
        XCTAssertTrue(
            waitUntil(timeout: 8.0) {
                let text = sampleCount.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return !text.isEmpty && text != "0" && text != "…"
            },
            "Expected non-zero loaded samples in History detail, got: '\(sampleCount.label)'"
        )
    }

    private func scrollHistoryListToElement(_ element: XCUIElement, upFirst: Bool = false, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: isPadDevice ? 0.24 : 0.50,
            upFirstWhenMissing: upFirst,
            maxSwipes: maxSwipes
        )
    }

    private func historyDetailSafeFrame() -> CGRect {
        let winFrame = currentWindowFrame()
        let topInset: CGFloat = isPadDevice ? 24 : 96
        let bottomInset: CGFloat = isPadDevice ? 20 : 116
        return CGRect(
            x: winFrame.minX,
            y: winFrame.minY + topInset,
            width: winFrame.width,
            height: max(160, winFrame.height - topInset - bottomInset)
        )
    }

    private func ensureVisibleInHistoryDetail(
        _ element: XCUIElement,
        upFirst: Bool = false,
        timeout: TimeInterval = 6,
        maxSwipes: Int = 8
    ) -> Bool {
        guard waitForElement(element, timeout: timeout) else { return false }
        let safeFrame = historyDetailSafeFrame()
        if viewportPosition(of: element, in: safeFrame) == .hittable {
            return true
        }
        return scrollHistoryDetailToElement(element, upFirst: upFirst, maxSwipes: maxSwipes)
    }

    private func scrollHistoryDetailToElement(_ element: XCUIElement, upFirst: Bool = false, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: historyDetailSafeFrame(),
            xNormalized: isPadDevice ? 0.72 : 0.50,
            topY: isPadDevice ? 0.24 : 0.26,
            bottomY: isPadDevice ? 0.74 : 0.68,
            upFirstWhenMissing: upFirst,
            maxSwipes: maxSwipes
        )
    }

    private func scrollCloneSheetToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        let winFrame = currentWindowFrame()
        let safeFrame = CGRect(
            x: winFrame.minX,
            y: winFrame.minY + 64,
            width: winFrame.width,
            height: max(140, winFrame.height - 156)
        )
        return scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: safeFrame,
            xNormalized: isPadDevice ? 0.36 : 0.50,
            topY: 0.28,
            bottomY: 0.68,
            maxSwipes: maxSwipes
        )
    }

    private func scrollModalSheetExcludingBottomBar(
        _ element: XCUIElement,
        bottomInset: CGFloat = 96,
        upFirst: Bool = false,
        maxSwipes: Int = 8
    ) -> Bool {
        let winFrame = currentWindowFrame()
        let topInset: CGFloat = 96
        let safeFrame = CGRect(
            x: winFrame.minX,
            y: winFrame.minY + topInset,
            width: winFrame.width,
            height: max(140, winFrame.height - topInset - bottomInset)
        )
        return scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: safeFrame,
            xNormalized: 0.50,
            topY: 0.28,
            bottomY: 0.68,
            upFirstWhenMissing: upFirst,
            maxSwipes: maxSwipes
        )
    }

    private func enterBlindSlotText(id: String, value: String) {
        let field = resolveTextField(id)
        XCTAssertTrue(
            waitForElement(field, timeout: 4),
            "Expected \(id) in Blind Cupping Step 1"
        )
        _ = scrollModalSheetExcludingBottomBar(field, maxSwipes: 8)

        let focusedPredicate = NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == 1", id)
        let focusedMatch = app.textFields.matching(focusedPredicate).firstMatch

        // Focus via standard XCTest `.tap()` (uses UIKit accessibilityActivationPoint cleanly on iPad & iPhone).
        tapFixedButton(field)
        if !waitUntil(timeout: 2.0, condition: { focusedMatch.exists }) {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
            _ = waitUntil(timeout: 2.0, condition: { focusedMatch.exists })
        }
        if !focusedMatch.exists {
            field.tap()
            _ = waitUntil(timeout: 2.0, condition: { focusedMatch.exists })
        }

        // Move caret to end if default text is present, then clear & type sentinel value.
        replaceText(in: field, with: value)
        dismissKeyboardIfPresent()

        let actual = (field.value as? String) ?? ""
        XCTAssertTrue(
            actual.contains(value),
            "Expected \(id) to contain '\(value)', got '\(actual)'"
        )
    }

    private func assertNoBlindSecretVisible(sentinelPrefix: String, stepContext: String) {
        let sheetRoot = anyEl("blind_cupping_lab_sheet_root")
        let predicate = NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@",
            sentinelPrefix,
            sentinelPrefix
        )
        let leakedInSheet = sheetRoot.descendants(matching: .any).matching(predicate).firstMatch
        XCTAssertFalse(
            leakedInSheet.exists,
            "Anti-spoiler violation at \(stepContext): found leaked token '\(leakedInSheet.exists ? leakedInSheet.label : "")'"
        )
        let leakedStaticText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", sentinelPrefix)).firstMatch
        XCTAssertFalse(
            leakedStaticText.exists,
            "Anti-spoiler violation at \(stepContext): leaked staticText '\(leakedStaticText.exists ? leakedStaticText.label : "")'"
        )
    }

    private func sheetContainsVisibleText(_ text: String) -> Bool {
        let sheetRoot = anyEl("blind_cupping_lab_sheet_root")
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return sheetRoot.staticTexts.matching(predicate).firstMatch.exists
    }
}
