import XCTest

@MainActor
final class CoreBrewFlowUITests: HoyiAppUITestBase {
    func testFullMockBrewPreheatExtractionHistoryAndDiagnosticsFlow() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        // 1. Verify landscape Rail navigation & Boiler dial in-place readback (0pt layout shift).
        let railCard = anyEl("preheat_rail_card")
        XCTAssertTrue(waitForElement(railCard, timeout: 8), "Expected landscape rail preheat card")

        let dialFace = app.otherElements.matching(identifier: "brew_dial_face").firstMatch
        let targetText = staticText("brew_dial_target_text")
        let plusButton = button("brew_dial_plus")
        let minusButton = button("brew_dial_minus")
        XCTAssertTrue(waitForElement(targetText, timeout: 5))
        XCTAssertTrue(waitForElement(plusButton, timeout: 5))
        XCTAssertGreaterThanOrEqual(plusButton.frame.width, 47.5)
        XCTAssertGreaterThanOrEqual(plusButton.frame.height, 47.5)

        // Wait until Mock coffee machine reaches `.ready` (enabling boiler controls and clearing
        // the initial `staleTelemetryNoticeBar` above `dualBoilerSection`) before locking baseline frame.
        let staleNotice = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '设备数据超过' OR label CONTAINS '遥测已超过' OR label CONTAINS 'Machine data paused' OR label CONTAINS 'Telemetry stale'")
        ).firstMatch
        XCTAssertTrue(
            waitUntil(timeout: 8.0) { plusButton.isEnabled && !staleNotice.exists },
            "Expected Mock coffee machine ready and stale telemetry notice cleared before boiler dial check"
        )

        let beforeTarget = targetText.label
        let beforeDialFrame = dialFace.exists ? dialFace.frame : targetText.frame
        plusButton.tap()
        let expectedNext = beforeTarget.contains("93") ? "94 °C" : beforeTarget
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { targetText.label != beforeTarget },
            "Expected in-place readback update, got \(targetText.label) vs \(expectedNext)"
        )
        XCTAssertTrue(
            targetText.label.contains("94") || targetText.label != beforeTarget,
            "Expected in-place readback update, got \(targetText.label) vs \(expectedNext)"
        )
        let afterDialFrame = dialFace.exists ? dialFace.frame : targetText.frame
        XCTAssertEqual(afterDialFrame.minY, beforeDialFrame.minY, accuracy: 0.5, "Boiler dial must not shift vertically on adjustment")
        XCTAssertEqual(afterDialFrame.height, beforeDialFrame.height, accuracy: 0.5)
        minusButton.tap()
        _ = waitUntil(timeout: 3.0) { targetText.label == beforeTarget }

        // 2. Verify Mock scale hardware tare button is enabled and zeroes scale reading.
        let tareButton = button("home_tare_button")
        XCTAssertTrue(scrollToElement(tareButton), "Expected home tare button")
        XCTAssertTrue(tareButton.isEnabled, "Mock scale tare button must be enabled")
        tareButton.tap()
        settle(0.15)

        // 3. Select a 90°C curve so starting preheat enters `.warming` from 93°C, then verify 0pt rail card invariant.
        selectCurve90C()
        let standbyRailFrame = railCard.frame
        let startPreheat = button("home_start_preheat_button")
        XCTAssertTrue(scrollToElement(startPreheat), "Expected start preheat button")
        startPreheat.tap()
        let preheatStartedAt = Date()

        let railAction = button("preheat_rail_action")
        XCTAssertTrue(
            waitUntil(timeout: 5.0) {
                railAction.exists && (railAction.label.contains("取消") || railAction.label.contains("Cancel"))
            },
            "Expected preheat rail action to enter warming state"
        )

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
            _ = waitUntil(timeout: 3.0) {
                !railAction.label.contains("取消") && !railAction.label.contains("Cancel")
            }
        }
        tapNav("brew")

        // 4. Open Live Extraction screen: idle Dynamic Island must be hidden (0pt).
        let openExt = button("home_open_extraction")
        XCTAssertTrue(scrollToElement(openExt), "Expected open extraction button")
        openExt.tap()

        let startExt = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startExt, timeout: 5))
        XCTAssertFalse(anyEl("extraction_dynamic_island").exists, "Dynamic Island must stay 0pt when idle")

        // 5. Mock fault panel: read-only software tare banner & C11 blocking alarm.
        let mockToggle = button("extraction_mock_inject_toggle")
        XCTAssertTrue(waitForElement(mockToggle, timeout: 5))
        mockToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let toggleReadOnly = button("mock_toggle_readonly_scale")
        XCTAssertTrue(scrollExtractionScrollViewToElement(toggleReadOnly))
        toggleReadOnly.tap()
        let readOnlyBanner = anyEl("extraction_readonly_tare_banner")
        XCTAssertTrue(waitForElement(readOnlyBanner, timeout: 3))
        toggleReadOnly.tap()
        _ = waitUntilElementGone(readOnlyBanner, timeout: 3)

        let injectC11 = button("mock_inject_c11")
        XCTAssertTrue(scrollExtractionScrollViewToElement(injectC11))
        injectC11.tap()
        let dynamicIsland = anyEl("extraction_dynamic_island")
        XCTAssertTrue(waitForElement(dynamicIsland, timeout: 4), "C11 alarm must surface in Dynamic Island")
        XCTAssertFalse(startExt.isEnabled, "C11 blocking alarm must block extraction start")
        let clearAlarm = button("mock_clear_alarm")
        XCTAssertTrue(scrollExtractionScrollViewToElement(clearAlarm))
        clearAlarm.tap()
        XCTAssertTrue(waitUntil(timeout: 3.0) { startExt.isEnabled }, "Clearing C11 alarm must re-enable extraction start")

        // 6. Start extraction via 2-step confirmation, verify emergency stop size/safe-area & live plotting, then emergency stop.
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
            // iPad confirmationDialog renders as popover button collection
            let anyStart = app.buttons.matching(startPredicate).element(boundBy: 0)
            XCTAssertTrue(waitForElement(anyStart, timeout: 3))
            anyStart.tap()
        }

        let stopBtn = button("extraction_emergency_stop")
        XCTAssertTrue(waitForElement(stopBtn, timeout: 5), "Emergency Stop button must appear during extraction")
        XCTAssertGreaterThanOrEqual(stopBtn.frame.width, 48.0)
        XCTAssertGreaterThanOrEqual(stopBtn.frame.height, 55.5)
        XCTAssertLessThanOrEqual(stopBtn.frame.maxY, currentWindowFrame().maxY + 0.5)
        settle(1.8)
        attachScreenshot("02-extraction-running")

        stopBtn.tap()
        XCTAssertTrue(waitForElement(startExt, timeout: 5), "Extraction should return to idle after stop")

        // 7. Inject UNKNOWN outcome -> verify island & manual acknowledge unlocks.
        let injectUnknown = button("mock_inject_unknown")
        XCTAssertTrue(scrollExtractionScrollViewToElement(injectUnknown))
        injectUnknown.tap()
        let ackUnknown = button("extraction_acknowledge_unknown")
        XCTAssertTrue(waitForElement(ackUnknown, timeout: 4), "UNKNOWN state must expose manual acknowledge")
        XCTAssertTrue(dynamicIsland.exists)
        attachScreenshot("03-extraction-unknown")
        ackUnknown.tap()
        XCTAssertTrue(waitForElement(startExt, timeout: 4), "Manual acknowledge should clear UNKNOWN in mock")

        // 8. Navigate to History -> verify ended shot & scale disclaimer banner.
        let backBtn = button("extraction_back_button")
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
        }
        tapNav("history")
        let disclaimer = anyEl("history_scale_disclaimer_banner")
        XCTAssertTrue(scrollInRightPaneToElement(disclaimer) || scrollToElement(disclaimer), "Expected saved mock shot and scale disclaimer in History")
        let sampleCountText = staticText("history_sample_count_value")
        XCTAssertTrue(waitForElement(sampleCountText, timeout: 4), "Expected sample count tile in History detail")
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { sampleCountText.label != "0" && sampleCountText.label != "…" },
            "Expected non-zero sample count in History detail, got: \(sampleCountText.label)"
        )
        attachScreenshot("04-history-detail")

        // 9. Navigate to Settings → System & Diagnostics -> export Diagnostics ZIP.
        openSettingsCategory("system")
        let exportBtn = button("settings_export_diagnostics")
        XCTAssertTrue(scrollInSettingsDetailToElement(exportBtn, maxSwipes: 6), "Expected Export Diagnostics button")
        exportBtn.tap()
        let shareLink = button("settings_diagnostics_share_link")
        let shareOther = anyEl("settings_diagnostics_share_link")
        let exported = waitUntil(timeout: 6.0) { shareLink.exists || shareOther.exists }
        XCTAssertTrue(exported, "Diagnostics ZIP export should surface ShareLink")
        attachScreenshot("05-settings-diagnostics-exported")
    }
}
