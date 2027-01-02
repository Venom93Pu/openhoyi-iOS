import XCTest

@MainActor
final class M8ShotVideoCaptureUITests: HoyiAppUITestBase {

    // MARK: - Test 1: DeviceHub `.camera`, Manual LAN IP Validation & Companion Mode

    func test01DeviceHubCameraModeManualLanValidationAndCompanionMode() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        openDeviceHubCameraPane()

        // 1. Switch to Wireless Companion mode to verify manual open-camera private LAN IP validation.
        let remoteModeBtn = button("shot_camera_mode_remote")
        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(remoteModeBtn, maxSwipes: 6) || waitForElement(remoteModeBtn, timeout: 4),
            "Expected shot_camera_mode_remote"
        )
        XCTAssertGreaterThanOrEqual(remoteModeBtn.frame.height, 47.5, "Camera mode button must be >= 48pt")
        tapFixedButton(remoteModeBtn)
        XCTAssertTrue(waitUntil(timeout: 3.0) { remoteModeBtn.isSelected }, "Expected remote companion mode selected")

        // 2. Manual open camera: reject public IP `8.8.8.8`, accept LAN IP `192.168.1.50` with empty-token warning.
        let hostField = resolveTextField("shot_camera_manual_host_field")
        XCTAssertTrue(
            scrollInRightPaneToElement(hostField, maxSwipes: 10) || scrollToElement(hostField, maxSwipes: 8),
            "Expected shot_camera_manual_host_field"
        )
        tapFixedButton(hostField)
        replaceText(in: hostField, with: "8.8.8.8")
        dismissKeyboardIfPresent()

        let hostError = anyEl("shot_camera_manual_host_error")
        XCTAssertTrue(
            waitForElement(hostError, timeout: 4) || scrollInRightPaneToElement(hostError, maxSwipes: 3),
            "Public IP 8.8.8.8 must trigger shot_camera_manual_host_error"
        )

        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(hostField, maxSwipes: 4) || hostField.exists,
            "Expected shot_camera_manual_host_field to replace IP"
        )
        tapFixedButton(hostField)
        replaceText(in: hostField, with: "192.168.1.50")
        dismissKeyboardIfPresent()

        XCTAssertTrue(waitUntilElementGone(hostError, timeout: 4), "Private LAN IP 192.168.1.50 must clear host error")

        let missingTokenWarning = anyEl("shot_camera_missing_token_warning")
        XCTAssertTrue(
            scrollInRightPaneToElement(missingTokenWarning, maxSwipes: 4) || waitForElement(missingTokenWarning, timeout: 4),
            "Empty Bearer token must surface shot_camera_missing_token_warning"
        )

        let addManualBtn = button("shot_camera_manual_add_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(addManualBtn, maxSwipes: 4) || waitForElement(addManualBtn, timeout: 4),
            "Expected shot_camera_manual_add_button"
        )
        XCTAssertGreaterThanOrEqual(addManualBtn.frame.height, 47.5, "Manual open-camera add button must be >= 48pt")
        tapFixedButton(addManualBtn)

        let addedRow = anyEl("shot_camera_manual_endpoint_row_192.168.1.50")
        XCTAssertTrue(
            waitForElement(addedRow, timeout: 5) || scrollInRightPaneUpFirstToElement(addedRow, maxSwipes: 6),
            "Expected saved manual open-camera row for 192.168.1.50"
        )

        // 3. Switch to Local Mock Camera mode.
        let localModeBtn = button("shot_camera_mode_local")
        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(localModeBtn, maxSwipes: 10),
            "Expected shot_camera_mode_local"
        )
        XCTAssertGreaterThanOrEqual(localModeBtn.frame.height, 47.5)
        tapFixedButton(localModeBtn)
        XCTAssertTrue(waitUntil(timeout: 3.0) { localModeBtn.isSelected }, "Expected local Mock camera mode selected")

        // 4. Enter & exit Companion Mode, verifying reticle and BLE-paused badge.
        let enterCompanionBtn = button("shot_camera_enter_companion_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(enterCompanionBtn, maxSwipes: 10),
            "Expected shot_camera_enter_companion_button"
        )
        XCTAssertGreaterThanOrEqual(enterCompanionBtn.frame.height, 47.5, "Companion launch button must be >= 48pt")
        tapFixedButton(enterCompanionBtn)

        let companionRoot = anyEl("shot_camera_companion_root")
        XCTAssertTrue(waitForElement(companionRoot, timeout: 6), "Expected full-screen shot_camera_companion_root")
        let reticle = anyEl("shot_camera_companion_reticle")
        XCTAssertTrue(waitForElement(reticle, timeout: 4), "Expected shot_camera_companion_reticle")
        let blePausedBadge = anyEl("shot_camera_companion_ble_paused_badge")
        XCTAssertTrue(waitForElement(blePausedBadge, timeout: 4), "Expected shot_camera_companion_ble_paused_badge")
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_01_companion_mode")

        let exitCompanionBtn = button("shot_camera_companion_exit_button")
        XCTAssertTrue(waitForElement(exitCompanionBtn, timeout: 4), "Expected shot_camera_companion_exit_button")
        XCTAssertGreaterThanOrEqual(exitCompanionBtn.frame.height, 47.5, "Companion exit button must be >= 48pt")
        tapFixedButton(exitCompanionBtn)

        XCTAssertTrue(waitUntilElementGone(companionRoot, timeout: 5), "Companion full-screen cover must dismiss cleanly")
        XCTAssertTrue(waitForElement(anyEl("shot_camera_settings_root"), timeout: 4), "Expected return to shot_camera_settings_root")

        // 5. Verify v0.12.1 AI review guidance note replaced the duplicate auto-attach toggle on Camera,
        //    and tapping "Settings → HOYI.AI" deep-links straight into Settings → HOYI.AI Advisor.
        let guidanceNote = anyEl("shot_camera_ai_review_guidance_note")
        XCTAssertTrue(
            scrollInRightPaneToElement(guidanceNote, maxSwipes: 10) || waitForElement(guidanceNote, timeout: 4),
            "Expected shot_camera_ai_review_guidance_note in DeviceHub → Camera"
        )
        XCTAssertFalse(
            switchEl("shot_camera_auto_attach_ai_toggle").exists,
            "Duplicate shot_camera_auto_attach_ai_toggle must be removed from Camera settings"
        )
        let openAiSettingsBtn = button("shot_camera_open_ai_settings_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(openAiSettingsBtn, maxSwipes: 4) || waitForElement(openAiSettingsBtn, timeout: 4),
            "Expected shot_camera_open_ai_settings_button"
        )
        XCTAssertGreaterThanOrEqual(openAiSettingsBtn.frame.height, 47.5, "Camera -> AI Settings shortcut must be >= 48pt")
        tapFixedButton(openAiSettingsBtn)
        XCTAssertTrue(
            waitForElement(anyEl("settings_detail_ai"), timeout: 6),
            "Tapping shot_camera_open_ai_settings_button must land directly on Settings → HOYI.AI Advisor"
        )
    }

    // MARK: - Test 2: Extraction Camera Pill, Mock Capture, History Synced Playback & HOYI.AI Deep Review

    func test02ExtractionCameraPillCaptureHistorySyncedPlaybackAndAiDeepReview() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        // 1. Ensure Local Mock Camera mode is enabled.
        openDeviceHubCameraPane()
        let localModeBtn = button("shot_camera_mode_local")
        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(localModeBtn, maxSwipes: 8) || waitForElement(localModeBtn, timeout: 4),
            "Expected shot_camera_mode_local"
        )
        if !localModeBtn.isSelected {
            tapFixedButton(localModeBtn)
            XCTAssertTrue(waitUntil(timeout: 3.0) { localModeBtn.isSelected }, "Expected local camera mode active")
        }

        // 2. Open Extraction screen -> verify compact camera pill & pre-brew framing sheet.
        tapNav("brew")
        let openExt = button("home_open_extraction")
        XCTAssertTrue(scrollToElement(openExt, maxSwipes: 6), "Expected home_open_extraction")
        tapFixedButton(openExt)

        let cameraPill = button("extraction_camera_pill")
        XCTAssertTrue(waitForElement(cameraPill, timeout: 6), "Expected extraction_camera_pill when camera mode is active")
        XCTAssertGreaterThanOrEqual(cameraPill.frame.width, 47.5, "Extraction camera pill width must be >= 48pt")
        XCTAssertGreaterThanOrEqual(cameraPill.frame.height, 47.5, "Extraction camera pill height must be >= 48pt")
        tapFixedButton(cameraPill)

        let framingSheet = anyEl("extraction_camera_framing_sheet")
        XCTAssertTrue(waitForElement(framingSheet, timeout: 5), "Expected extraction_camera_framing_sheet")
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_02_extraction_framing_sheet")
        let framingClose = button("extraction_camera_framing_close")
        if waitForElement(framingClose, timeout: 3) {
            tapFixedButton(framingClose)
        } else {
            closeTopModalSheet()
        }
        XCTAssertTrue(waitUntilElementGone(framingSheet, timeout: 4), "Framing sheet must dismiss cleanly")

        // 3. Complete a Mock extraction to synthesize and attach a real playable MP4 clip.
        let startExt = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startExt, timeout: 5), "Expected extraction_start_button")
        XCTAssertTrue(
            waitUntil(timeout: 8.0) { startExt.isEnabled },
            "Expected extraction_start_button enabled in Mock mode"
        )
        tapFixedButton(startExt)
        confirmStartExtractionDialog()

        let stopBtn = button("extraction_emergency_stop")
        XCTAssertTrue(waitForElement(stopBtn, timeout: 5), "Expected extraction_emergency_stop during Mock shot")
        settle(2.2)
        tapFixedButton(stopBtn)
        XCTAssertTrue(waitForElement(startExt, timeout: 6), "Expected extraction to return idle after stop")

        let backBtn = button("extraction_back_button")
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
        }

        // 4. Open History Detail -> wait for post-stop tail + synthetic MP4 clip persistence.
        tapNav("history")
        let videoPanel = anyEl("history_shot_video_panel")
        let panelReady = waitUntil(timeout: 16.0, pollInterval: 0.2) {
            if videoPanel.exists { return true }
            return false
        } || scrollInRightPaneUpFirstToElement(videoPanel, maxSwipes: 6)
        XCTAssertTrue(panelReady && videoPanel.exists, "Expected history_shot_video_panel on newly recorded Mock shot")

        // 4a. Toggle playback speed 1× -> 0.5× -> 1×.
        let speedToggle = button("history_video_speed_toggle")
        XCTAssertTrue(
            scrollInRightPaneToElement(speedToggle, maxSwipes: 6) || waitForElement(speedToggle, timeout: 5),
            "Expected history_video_speed_toggle"
        )
        XCTAssertGreaterThanOrEqual(speedToggle.frame.height, 47.5, "Speed toggle must be >= 48pt")
        let initialSpeedLabel = speedToggle.label
        tapFixedButton(speedToggle)
        XCTAssertTrue(
            waitUntil(timeout: 3.0) { speedToggle.label != initialSpeedLabel && speedToggle.label.contains("0.5") },
            "Expected speed toggle to switch to 0.5x, got: \(speedToggle.label)"
        )
        tapFixedButton(speedToggle)
        _ = waitUntil(timeout: 3.0) { !speedToggle.label.contains("0.5") }

        // 4b. Nudge manual offset +0.5s and -0.5s.
        let offsetPlus = button("history_video_offset_plus")
        let offsetMinus = button("history_video_offset_minus")
        XCTAssertTrue(
            scrollInRightPaneToElement(offsetPlus, maxSwipes: 6) || waitForElement(offsetPlus, timeout: 4),
            "Expected history_video_offset_plus"
        )
        XCTAssertGreaterThanOrEqual(offsetPlus.frame.height, 47.5)
        XCTAssertGreaterThanOrEqual(offsetMinus.frame.height, 47.5)
        tapFixedButton(offsetPlus)
        XCTAssertTrue(waitUntil(timeout: 4.0) { offsetPlus.isEnabled }, "Expected +0.5s offset save to complete")
        tapFixedButton(offsetMinus)
        XCTAssertTrue(waitUntil(timeout: 4.0) { offsetMinus.isEnabled }, "Expected -0.5s offset save to complete")

        // 4b-2. Open Zero-Scroll Alignment Studio sheet, verify mini curve + ±0.1s fine nudge + Save without scrolling.
        let openCalibratorBtn = button("history_video_open_calibrator_button")
        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(openCalibratorBtn, maxSwipes: 6) || waitForElement(openCalibratorBtn, timeout: 4),
            "Expected history_video_open_calibrator_button"
        )
        XCTAssertGreaterThanOrEqual(openCalibratorBtn.frame.height, 47.5)
        tapFixedButton(openCalibratorBtn)

        let alignSheet = anyEl("shot_video_alignment_sheet_root")
        XCTAssertTrue(waitForElement(alignSheet, timeout: 6), "Expected shot_video_alignment_sheet_root")
        XCTAssertTrue(waitForElement(anyEl("video_align_sheet_mini_curve"), timeout: 4), "Expected synchronized mini curve in Alignment Studio")
        let finePlus = button("video_align_sheet_nudge_p100")
        XCTAssertTrue(waitForElement(finePlus, timeout: 4), "Expected ±0.1s fine nudge visible without scrolling")
        XCTAssertGreaterThanOrEqual(finePlus.frame.height, 47.5)
        tapFixedButton(finePlus)
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_03b_alignment_studio")

        let alignDoneBtn = button("video_align_sheet_done_button")
        XCTAssertTrue(waitForElement(alignDoneBtn, timeout: 4), "Expected video_align_sheet_done_button")
        tapFixedButton(alignDoneBtn)
        XCTAssertTrue(waitUntilElementGone(alignSheet, timeout: 5), "Alignment Studio sheet must dismiss cleanly after Save")

        // 4c. Pin clip and verify pinned state.
        let pinBtn = button("history_video_pin_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(pinBtn, maxSwipes: 6) || waitForElement(pinBtn, timeout: 4),
            "Expected history_video_pin_button"
        )
        XCTAssertGreaterThanOrEqual(pinBtn.frame.height, 47.5)
        tapFixedButton(pinBtn)
        XCTAssertTrue(
            waitUntil(timeout: 4.0) { pinBtn.label.contains("已收藏") || pinBtn.label.contains("Pinned") },
            "Expected history_video_pin_button to reflect pinned state, got: \(pinBtn.label)"
        )
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_03_history_video_panel")

        // 4d. Duplicate AI button on video panel MUST be removed; unified `history_ai_deep_analysis_button`
        //     launches HOYI.AI with staged visual contact sheet attachment.
        XCTAssertFalse(
            button("history_video_ai_review_button").exists,
            "Duplicate history_video_ai_review_button must be removed from ShotVideoPlaybackPanelView"
        )
        let aiReviewBtn = button("history_ai_deep_analysis_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(aiReviewBtn, maxSwipes: 10) || scrollInRightPaneUpFirstToElement(aiReviewBtn, maxSwipes: 8),
            "Expected unified history_ai_deep_analysis_button in History detail"
        )
        XCTAssertGreaterThanOrEqual(aiReviewBtn.frame.height, 47.5)
        tapFixedButton(aiReviewBtn)

        let workbenchRoot = anyEl("ai_workbench_root")
        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 8), "Expected ai_workbench_root from History video CTA")
        let scopedBanner = anyEl("ai_scoped_shot_context_banner")
        XCTAssertTrue(waitForElement(scopedBanner, timeout: 6), "Expected ai_scoped_shot_context_banner")

        let stagedAttachmentRemoveBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_attachment_remove_'")
        ).firstMatch
        XCTAssertTrue(
            waitForElement(stagedAttachmentRemoveBtn, timeout: 10),
            "Expected auto-staged shot video contact sheet attachment chip in HOYI.AI composer"
        )
        assertZeroInternalAiEnumStringsOnScreen()
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_04_ai_staged_contact_sheet")

        closeAiWorkbenchSheet()

        // Clean up camera mode back to Off so subsequent UITest classes start from default state.
        openDeviceHubCameraPane()
        let offModeBtn = button("shot_camera_mode_off")
        if scrollInRightPaneUpFirstToElement(offModeBtn, maxSwipes: 8) || waitForElement(offModeBtn, timeout: 3) {
            tapFixedButton(offModeBtn)
            _ = waitUntil(timeout: 3.0) { offModeBtn.isSelected }
        }
    }

    // MARK: - Test 3: Unified Settings AI Cockpit, Visual Auto-Review Privacy Dialog & 3 Audio Previews

    func test03AiSettingsVisualAutoReviewRequiresExplicitPrivacyConfirmation() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        ensureChineseLanguageIfNeeded()

        openSettingsCategory("ai")

        // 1. Verify vision capability badge + direct parent auto-review toggle in Settings → HOYI.AI Advisor.
        XCTAssertTrue(
            scrollInSettingsDetailToElement(anyEl("settings_ai_vision_badge"), maxSwipes: 4, upFirst: true)
                || anyEl("settings_ai_vision_badge").exists,
            "Expected settings_ai_vision_badge in Settings → HOYI.AI Advisor"
        )

        let parentAutoReviewToggle = resolveSwitch("settings_ai_auto_review_toggle")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(parentAutoReviewToggle, maxSwipes: 8),
            "Expected direct parent settings_ai_auto_review_toggle in Settings → HOYI.AI Advisor"
        )
        if (parentAutoReviewToggle.value as? String) != "1" {
            setSwitch(parentAutoReviewToggle, to: true)
        }
        XCTAssertEqual(parentAutoReviewToggle.value as? String, "1", "Parent auto-review toggle must be ON before testing visual child toggle")

        // 2. Verify visual auto-review child toggle defaults OFF and requires explicit privacy confirmation dialog.
        let visualToggle = resolveSwitch("ai_visual_auto_review_toggle")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(visualToggle, maxSwipes: 6),
            "Expected ai_visual_auto_review_toggle below parent toggle in Settings → HOYI.AI Advisor"
        )
        if (visualToggle.value as? String) == "1" {
            setSwitch(visualToggle, to: false)
        }
        XCTAssertEqual(visualToggle.value as? String, "0", "Visual auto-review toggle must start OFF")

        let confirmDialog = anyEl("ai_visual_auto_review_confirm_dialog")
        tapSwitchExpectingModal(visualToggle, modal: confirmDialog)
        XCTAssertTrue(confirmDialog.exists, "Tapping ai_visual_auto_review_toggle must present explicit privacy confirmation dialog")
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_05_visual_auto_review_privacy_dialog")

        // Cancel -> dialog closes and toggle stays OFF.
        let cancelBtn = button("ai_visual_auto_review_confirm_cancel")
        XCTAssertTrue(
            scrollSheetToElement(cancelBtn, maxSwipes: 6) || waitForElement(cancelBtn, timeout: 4),
            "Expected ai_visual_auto_review_confirm_cancel"
        )
        XCTAssertGreaterThanOrEqual(cancelBtn.frame.height, 47.5)
        tapFixedButton(cancelBtn)
        XCTAssertTrue(waitUntilElementGone(confirmDialog, timeout: 4), "Privacy confirmation dialog must dismiss on cancel")
        XCTAssertEqual(visualToggle.value as? String, "0", "Canceling privacy confirmation must keep visual auto-review OFF")

        // Re-tap toggle -> confirm enable -> toggle transitions to ON.
        tapSwitchExpectingModal(visualToggle, modal: confirmDialog)
        XCTAssertTrue(confirmDialog.exists, "Expected privacy confirmation dialog on second toggle attempt")
        let enableBtn = button("ai_visual_auto_review_confirm_enable")
        XCTAssertTrue(
            scrollSheetToElement(enableBtn, maxSwipes: 6) || waitForElement(enableBtn, timeout: 4),
            "Expected ai_visual_auto_review_confirm_enable"
        )
        XCTAssertGreaterThanOrEqual(enableBtn.frame.height, 47.5)
        tapFixedButton(enableBtn)
        XCTAssertTrue(waitUntilElementGone(confirmDialog, timeout: 5), "Privacy confirmation dialog must dismiss after enable")
        XCTAssertTrue(
            waitUntil(timeout: 4.0) { (visualToggle.value as? String) == "1" },
            "Visual auto-review toggle must turn ON only after explicit confirmation, got: \(String(describing: visualToggle.value))"
        )

        // Clean up back to OFF.
        setSwitch(visualToggle, to: false)

        // 3. Verify single-source deep-review auto-attach toggle defaults ON & camera hub shortcut exists.
        let deepAttachToggle = resolveSwitch("ai_deep_review_auto_attach_video_toggle")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(deepAttachToggle, maxSwipes: 8),
            "Expected single-source ai_deep_review_auto_attach_video_toggle in Settings → HOYI.AI Advisor"
        )
        XCTAssertEqual(deepAttachToggle.value as? String, "1", "Deep review auto-attach video toggle must default ON")

        let openCameraBtn = button("settings_ai_open_camera_hub_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(openCameraBtn, maxSwipes: 4),
            "Expected settings_ai_open_camera_hub_button in Settings → HOYI.AI Advisor"
        )
        XCTAssertGreaterThanOrEqual(openCameraBtn.frame.height, 47.5)

        // 4. Verify all 3 consolidated audio preview buttons in Settings → Bar & Sound.
        openSettingsCategory("bar_sound")

        let preheatPreviewBtn = button("settings_bar_presence_preview_chime_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(preheatPreviewBtn, maxSwipes: 8),
            "Expected settings_bar_presence_preview_chime_button in Settings → Bar & Sound"
        )
        XCTAssertGreaterThanOrEqual(preheatPreviewBtn.frame.height, 47.5)
        tapFixedButton(preheatPreviewBtn)
        settle(0.15)
        if preheatPreviewBtn.label.contains("正在试听") || preheatPreviewBtn.label.contains("Playing") {
            tapFixedButton(preheatPreviewBtn)
        }

        let radarPreviewBtn = button("settings_bar_presence_preview_radar_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(radarPreviewBtn, maxSwipes: 8),
            "Expected settings_bar_presence_preview_radar_button in Settings → Bar & Sound"
        )
        XCTAssertGreaterThanOrEqual(radarPreviewBtn.frame.height, 47.5)
        tapFixedButton(radarPreviewBtn)
        settle(0.15)
        if radarPreviewBtn.label.contains("正在试听") || radarPreviewBtn.label.contains("Playing") {
            tapFixedButton(radarPreviewBtn)
        }

        let bravoPreviewBtn = button("settings_brew_feedback_preview_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(bravoPreviewBtn, maxSwipes: 8),
            "Expected settings_brew_feedback_preview_button in Settings → Bar & Sound"
        )
        XCTAssertGreaterThanOrEqual(bravoPreviewBtn.frame.height, 47.5)
        tapFixedButton(bravoPreviewBtn)
        settle(0.15)
        let stopBravoBtn = button("settings_brew_feedback_stop_button")
        if stopBravoBtn.exists && stopBravoBtn.isHittable {
            tapFixedButton(stopBravoBtn)
        }
        attachQAScreenshot("\(deviceLandscapePrefix)_m8_06_settings_bar_sound_previews")
    }

    // MARK: - Helpers

    private func openDeviceHubCameraPane() {
        tapNav("scale")
        let hubRoot = anyEl("device_hub_root")
        XCTAssertTrue(waitForElement(hubRoot, timeout: 6), "Expected device_hub_root in Devices tab")
        let cameraItem = button("device_hub_item_camera")
        XCTAssertTrue(
            scrollInHubSidebarToElement(cameraItem, maxSwipes: 5) || waitForElement(cameraItem, timeout: 4),
            "Expected device_hub_item_camera in DeviceHub"
        )
        tapFixedButton(cameraItem)
        XCTAssertTrue(waitForElement(anyEl("shot_camera_settings_root"), timeout: 5), "Expected shot_camera_settings_root")
    }

    private func scrollInLeftPaneUpFirstToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.32,
            upFirstWhenMissing: true,
            maxSwipes: maxSwipes
        )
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

    private func tapSwitchExpectingModal(_ sw: XCUIElement, modal: XCUIElement) {
        let winFrame = currentWindowFrame()
        if !isSafelyHittableInViewport(sw) {
            _ = scrollInSettingsDetailToElement(sw, maxSwipes: 6)
        }
        if sw.exists && winFrame.height > 1 {
            let f = sw.frame
            let xNorm = f.width > 1 && winFrame.width > 1 ? min(0.80, max(0.24, f.midX / winFrame.width)) : 0.70
            let win = app.windows.firstMatch
            if f.maxY > winFrame.maxY - 36 {
                fineDrag(
                    from: win.coordinate(withNormalizedOffset: CGVector(dx: xNorm, dy: 0.65)),
                    to: win.coordinate(withNormalizedOffset: CGVector(dx: xNorm, dy: 0.35))
                )
            } else if f.minY < winFrame.minY + 24 {
                fineDrag(
                    from: win.coordinate(withNormalizedOffset: CGVector(dx: xNorm, dy: 0.35)),
                    to: win.coordinate(withNormalizedOffset: CGVector(dx: xNorm, dy: 0.65))
                )
            }
        }
        let nestedSwitch = sw.switches.firstMatch
        let target = nestedSwitch.exists ? nestedSwitch : sw
        target.tap()
        if waitForElement(modal, timeout: 2.0) {
            return
        }
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.5)).tap()
        if waitForElement(modal, timeout: 2.0) {
            return
        }
        let dragStart = target.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5))
        let dragEnd = target.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5))
        dragStart.press(forDuration: 0.16, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.05)
        _ = waitForElement(modal, timeout: 2.5)
    }
}
