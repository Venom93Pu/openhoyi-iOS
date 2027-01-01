import XCTest

@MainActor
final class M2CurvesAndSequencesUITests: HoyiAppUITestBase {
    func testM2HomePresetsCustomCurvesShareImportUndoAndSequences() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        let landscapePrefix = deviceLandscapePrefix
        let capturePortrait = !isPadDevice || isIPad11Device
        let portraitPrefix = devicePortraitPrefix

        // 0. M3 Home Studio Light: verify [A-D] preset strip & capture clean Studio Light Home.
        bindHomePresetSlotsIfEmpty()
        for letter in ["A", "B", "C", "D"] {
            let slotBtn = button("home_preset_slot_\(letter)")
            XCTAssertTrue(
                scrollCenterToElement(slotBtn, maxSwipes: 4) && slotBtn.exists,
                "Expected Home [A-D] preset slot \(letter)"
            )
        }
        let slotB = button("home_preset_slot_B")
        if slotB.isHittable {
            slotB.tap()
            settle(0.15)
        }
        let slotA = button("home_preset_slot_A")
        if scrollCenterToElement(slotA, maxSwipes: 3) && slotA.isHittable {
            slotA.tap()
            settle(0.15)
        }
        attachQAScreenshot("\(landscapePrefix)_00_home_studio_light")

        // 1. Curves M2: create custom curve -> capture editor & library -> share poster -> import UI -> sequence editor -> 6s undo delete.
        tapNav("curves")
        let newCustomBtn = button("curves_new_custom_button")
        XCTAssertTrue(waitForElement(newCustomBtn, timeout: 5), "Expected New Custom Curve button")
        let curvesToolbarAnchorFrame = newCustomBtn.frame
        newCustomBtn.tap()

        let saveCustomBtn = button("custom_curve_save_button")
        XCTAssertTrue(waitForElement(saveCustomBtn, timeout: 5), "Expected Custom Curve editor save button")
        attachQAScreenshot("\(landscapePrefix)_03_custom_curve_editor")

        XCTAssertTrue(scrollCenterToElement(saveCustomBtn, maxSwipes: 10), "Expected Save button reachable in Custom Curve editor")
        tapFixedButton(saveCustomBtn)
        XCTAssertTrue(waitUntilElementGone(saveCustomBtn, timeout: 6), "Expected Custom Curve editor sheet to dismiss after Save")
        settle(0.35)

        // Filter to user-authored custom curves so the newly saved draft-* row is at index 0 (not below 100 lazy factory rows).
        let customScopeBtn = button("curves_custom_only_toggle")
        XCTAssertTrue(waitForElement(customScopeBtn, timeout: 5), "Expected Custom scope filter button")
        customScopeBtn.tap()

        let customRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'curve_row_draft-'")).firstMatch
        if !waitForElement(customRow, timeout: 4) {
            // Retry scope tap in case the dismissing modal sheet absorbed the first tap on compact iPhone.
            customScopeBtn.tap()
        }
        XCTAssertTrue(waitForElement(customRow, timeout: 6), "Saved custom curve must appear in library")
        customRow.tap()
        attachQAScreenshot("\(landscapePrefix)_02_curves_library")

        // Open CurveShare poster workbench on the custom curve.
        let curveShareBtn = button("curves_share_button")
        if scrollInRightPaneToElement(curveShareBtn) {
            curveShareBtn.tap()
            let themePicker = segmented("curve_share_theme_picker")
            XCTAssertTrue(waitForElement(themePicker, timeout: 5), "Expected CurveShare theme picker")
            settle(0.35)
            attachQAScreenshot("\(landscapePrefix)_04_curve_share_poster")
            if isIPad11Device {
                let win = app.windows.firstMatch
                let dragStart = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                let dragEnd = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                fastDrag(from: dragStart, to: dragEnd)
                settle(0.2)
                attachQAScreenshot("ipad11_04b_curve_share_poster_qr")
            }
            closeTopModalSheet()
        }

        // Scroll horizontally within the Curves action toolbar when v0.10.0's New Advanced button shifts later items off-screen.
        @discardableResult
        func revealInCurvesToolbar(_ target: XCUIElement) -> Bool {
            guard waitForElement(target, timeout: 5) else { return false }
            if target.isHittable { return true }
            let win = app.windows.firstMatch
            let winFrame = currentWindowFrame()
            guard winFrame.width > 1, winFrame.height > 1, curvesToolbarAnchorFrame.width > 1 else {
                return target.isHittable
            }
            let paneLeftX = curvesToolbarAnchorFrame.minX
            let yNorm = max(0.05, min(0.95, (curvesToolbarAnchorFrame.midY - winFrame.minY) / winFrame.height))
            let leftXNorm = max(0.05, min(0.90, (paneLeftX + 16 - winFrame.minX) / winFrame.width))
            let rightXNorm = max(
                leftXNorm + 0.08,
                min(0.95, (min(winFrame.maxX - 16, paneLeftX + 240) - winFrame.minX) / winFrame.width)
            )
            let leftPt = win.coordinate(withNormalizedOffset: CGVector(dx: leftXNorm, dy: yNorm))
            let rightPt = win.coordinate(withNormalizedOffset: CGVector(dx: rightXNorm, dy: yNorm))
            for _ in 0..<3 {
                if target.isHittable { return true }
                let targetFrame = target.frame
                if targetFrame.width > 1, targetFrame.minX < paneLeftX {
                    fastDrag(from: leftPt, to: rightPt)
                } else {
                    fastDrag(from: rightPt, to: leftPt)
                }
                settle(0.15)
            }
            return target.isHittable
        }

        // Verify Curve Import UI opens cleanly with paste/decode controls.
        let importBtn = button("curves_import_button")
        XCTAssertTrue(revealInCurvesToolbar(importBtn), "Expected Curve Import button")
        importBtn.tap()
        XCTAssertTrue(waitForElement(anyEl("curve_import_text_field"), timeout: 5), "Expected Curve Import paste field")
        XCTAssertTrue(waitForElement(button("curve_import_decode_button"), timeout: 3), "Expected Curve Import decode button")
        closeTopModalSheet()

        // Verify Curve Sequence editor opens cleanly from Curves toolbar with reachable Save control.
        let newSequenceBtn = button("curves_new_sequence_button")
        if revealInCurvesToolbar(newSequenceBtn) {
            newSequenceBtn.tap()
            let seqSaveBtn = button("sequence_save_button")
            XCTAssertTrue(
                waitForElement(seqSaveBtn, timeout: 5) || scrollCenterToElement(seqSaveBtn, maxSwipes: 6),
                "Expected Curve Sequence editor save button"
            )
            closeTopModalSheet()
        }

        // Verify 6s undo delete flow restores soft-deleted custom curve.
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
        if waitForElement(confirmDelete, timeout: 2) {
            confirmDelete.tap()
        } else if waitForElement(popoverDelete, timeout: 2) {
            popoverDelete.tap()
        }
        let undoBtn = button("curves_undo_delete_button")
        XCTAssertTrue(waitForElement(undoBtn, timeout: 4), "Expected 6s persistent undo delete banner")
        undoBtn.tap()
        XCTAssertTrue(waitForElement(customRow, timeout: 5), "Undo must restore the soft-deleted custom curve")

        // Portrait visual capture for Curves Library on iPhone 18 Pro Max and iPad Pro 11".
        if capturePortrait {
            setOrientation(.portrait)
            XCTAssertTrue(waitForElement(button("nav_bottom_curves"), timeout: 4), "Portrait layout (<840pt / portrait) must use bottom bar shell")
            attachQAScreenshot("\(portraitPrefix)_02_curves_library")
        }
    }

    func testM7bSemanticWizardSparklineTapAndAiCurveHandoff() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        tapNav("curves")
        let newCustomBtn = button("curves_new_custom_button")
        XCTAssertTrue(waitForElement(newCustomBtn, timeout: 5), "Expected New Custom Curve button")
        newCustomBtn.tap()

        // 1. Verify dual-mode picker defaults to Semantic Wizard on brand-new curve & >= 48pt style cards.
        let modePicker = segmented("custom_curve_editor_experience_picker")
        XCTAssertTrue(waitForElement(modePicker, timeout: 5), "Expected dual-mode picker")
        XCTAssertTrue(modePicker.buttons.element(boundBy: 0).isSelected, "Brand-new curve should open in Semantic Wizard")

        let leverStyleBtn = button("custom_curve_semantic_style_lever_decline")
        XCTAssertTrue(scrollCenterToElement(leverStyleBtn, maxSwipes: 4), "Expected lever_decline style card")
        XCTAssertGreaterThanOrEqual(leverStyleBtn.frame.height, 47.5, "Semantic style card must be >= 48pt")
        tapFixedButton(leverStyleBtn)

        // 2. Tap interactive sparkline to jump/highlight a stage without breaking outer vertical scroll.
        let sparkline = anyEl("curve_sparkline_interactive")
        XCTAssertTrue(scrollCenterUpFirstToElement(sparkline, maxSwipes: 4), "Expected interactive curve sparkline")
        let tapCoord = sparkline.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5))
        tapCoord.tap()
        settle(0.2)

        // Switch to Pro Stages and verify stage controls exist, then verify vertical scroll reaches Save button.
        XCTAssertTrue(scrollCenterUpFirstToElement(modePicker, maxSwipes: 4), "Expected mode picker reachable")
        modePicker.buttons.element(boundBy: 1).tap()
        settle(0.15)
        let saveBtn = button("custom_curve_save_button")
        XCTAssertTrue(scrollCenterToElement(saveBtn, maxSwipes: 10), "Vertical scrolling must remain fluid after sparkline tap")

        // 3. Handoff (a): Request AI bean recommendation -> dismisses editor -> opens HOYI.AI with prefilled prompt.
        let recommendBtn = button("custom_curve_ai_recommend_button")
        XCTAssertTrue(scrollCenterUpFirstToElement(recommendBtn, maxSwipes: 10), "Expected AI recommend button")
        XCTAssertGreaterThanOrEqual(recommendBtn.frame.height, 47.5, "AI recommend button must be >= 48pt")
        tapFixedButton(recommendBtn)

        let workbenchRoot = anyEl("ai_workbench_root")
        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected HOYI.AI workbench after editor handoff")
        let sendBtn = button("ai_composer_send_button")
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4) && sendBtn.isEnabled, "Expected prefilled bean prompt to enable Send")
        tapFixedButton(sendBtn)
        settle(0.2)

        // 4. Handoff (b) + (c): Open AI curve proposal -> switch to Semantic Wizard (shows approximate notice) -> request AI draft review.
        let curveOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_curve_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(waitForElement(curveOpenBtn, timeout: 6), "Expected Mock AI custom curve proposal card")
        tapFixedButton(curveOpenBtn)

        XCTAssertTrue(waitForElement(anyEl("custom_curve_ai_draft_banner"), timeout: 5), "Expected AI draft banner in editor")
        XCTAssertTrue(waitForElement(modePicker, timeout: 4), "Expected mode picker in AI proposal editor")
        XCTAssertTrue(modePicker.buttons.element(boundBy: 1).isSelected, "AI draft should open in Pro Stages preserving exact values")
        modePicker.buttons.element(boundBy: 0).tap()
        settle(0.15)
        let approxNotice = anyEl("custom_curve_semantic_approx_notice")
        XCTAssertTrue(scrollCenterToElement(approxNotice, maxSwipes: 4), "Expected honest approximate notice for non-semantic AI draft")

        let reviewBtn = button("custom_curve_ai_review_button")
        if isPadDevice {
            // Pull back down inside the iPad page sheet so reviewBtn clears the sheet's translucent navigation bar.
            let win = app.windows.firstMatch
            fastDrag(
                from: win.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.36)),
                to: win.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.72))
            )
            settle(0.15)
        }
        XCTAssertTrue(scrollCenterUpFirstToElement(reviewBtn, maxSwipes: 5), "Expected AI review draft button")
        XCTAssertGreaterThanOrEqual(reviewBtn.frame.height, 47.5, "AI review button must be >= 48pt")
        tapFixedButton(reviewBtn)

        XCTAssertTrue(waitUntilElementGone(reviewBtn, timeout: 5), "Editor sheet should dismiss back to HOYI.AI workbench")
        XCTAssertTrue(waitForElement(sendBtn, timeout: 5) && sendBtn.isEnabled, "Expected draft review prompt prefilled in HOYI.AI composer")
        closeAiWorkbenchSheet()
    }
}
