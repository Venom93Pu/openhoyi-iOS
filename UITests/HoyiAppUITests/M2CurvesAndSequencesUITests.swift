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
        newCustomBtn.tap()

        let saveCustomBtn = button("custom_curve_save_button")
        XCTAssertTrue(waitForElement(saveCustomBtn, timeout: 5), "Expected Custom Curve editor save button")
        attachQAScreenshot("\(landscapePrefix)_03_custom_curve_editor")

        XCTAssertTrue(scrollCenterToElement(saveCustomBtn, maxSwipes: 10), "Expected Save button reachable in Custom Curve editor")
        tapFixedButton(saveCustomBtn)
        XCTAssertTrue(waitUntilElementGone(saveCustomBtn, timeout: 6), "Expected Custom Curve editor sheet to dismiss after Save")
        settle(0.35)

        // Filter to Custom scope so the newly saved draft-* row is at index 0 (not below 100 lazy factory rows).
        let customScopeBtn = app.buttons.matching(
            NSPredicate(format: "label == '自建' OR label == 'Custom'")
        ).firstMatch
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

        // Verify Curve Import UI opens cleanly with paste/decode controls.
        let importBtn = button("curves_import_button")
        XCTAssertTrue(waitForElement(importBtn, timeout: 5), "Expected Curve Import button")
        importBtn.tap()
        XCTAssertTrue(waitForElement(anyEl("curve_import_text_field"), timeout: 5), "Expected Curve Import paste field")
        XCTAssertTrue(waitForElement(button("curve_import_decode_button"), timeout: 3), "Expected Curve Import decode button")
        closeTopModalSheet()

        // Verify Curve Sequence editor opens cleanly from Curves toolbar with reachable Save control.
        let newSequenceBtn = button("curves_new_sequence_button")
        if waitForElement(newSequenceBtn, timeout: 3) && newSequenceBtn.isHittable {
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
}
