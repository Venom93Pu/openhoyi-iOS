import XCTest

@MainActor
final class M2SettingsAndBackupUITests: HoyiAppUITestBase {
    func testM2SettingsAppearanceWallpaperAudioBackupAndPortraitShell() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        let landscapePrefix = deviceLandscapePrefix
        let capturePortrait = !isPadDevice || isIPad11Device
        let portraitPrefix = devicePortraitPrefix

        // 0. Ensure Chinese + Medium + Studio Light + Solid baseline in Settings.
        setDarkMode(false)
        let langPickerInit = segmented("settings_language_picker")
        if scrollInRightPaneToElement(langPickerInit, maxSwipes: 5) || scrollToElement(langPickerInit, maxSwipes: 5) {
            if !langPickerInit.buttons.element(boundBy: 0).isSelected {
                langPickerInit.buttons.element(boundBy: 0).tap()
                _ = waitUntil(timeout: 2.0) { langPickerInit.buttons.element(boundBy: 0).isSelected }
            }
        }
        let fontPickerInit = segmented("settings_font_picker")
        if scrollInLeftPaneToElement(fontPickerInit, maxSwipes: 5) || scrollToElement(fontPickerInit, maxSwipes: 5) {
            if !fontPickerInit.buttons.element(boundBy: 1).isSelected {
                fontPickerInit.buttons.element(boundBy: 1).tap()
                let applyBtn = button("settings_font_apply")
                if waitForElement(applyBtn, timeout: 2) && applyBtn.isHittable {
                    applyBtn.tap()
                    _ = waitUntilElementGone(applyBtn, timeout: 2)
                }
            }
        }
        let solidInit = button("settings_wallpaper_mode_solid")
        if scrollInLeftPaneToElement(solidInit, maxSwipes: 5) && solidInit.isHittable {
            solidInit.tap()
        }

        // 1. M3 Studio OLED Dark visual QA: capture Home Dark & Beans Dark, then restore Light.
        setDarkMode(true)
        tapNav("brew")
        attachQAScreenshot("\(landscapePrefix)_00b_home_studio_dark")
        tapNav("beans")
        attachQAScreenshot("\(landscapePrefix)_05b_beans_today_menu_dark")
        setDarkMode(false)

        // 2. Settings M2 (already on Settings tab): Mist wallpaper + mask slider + 14-clip audio preview + backup controls.
        let mistBtn = button("settings_wallpaper_mode_mist")
        XCTAssertTrue(scrollInLeftPaneToElement(mistBtn) || scrollToElement(mistBtn), "Expected Mist wallpaper button")
        mistBtn.tap()

        let maskSlider = slider("settings_wallpaper_mask_slider")
        XCTAssertTrue(scrollInLeftPaneToElement(maskSlider) || scrollToElement(maskSlider), "Expected wallpaper mask slider")
        maskSlider.adjust(toNormalizedSliderPosition: 0.5)

        let feedbackToggle = resolveSwitch("settings_brew_feedback_toggle")
        XCTAssertTrue(scrollInRightPaneToElement(feedbackToggle) || scrollToElement(feedbackToggle), "Expected brew feedback toggle")
        setSwitch(feedbackToggle, to: true)
        let previewBravoBtn = button("settings_brew_feedback_preview_button")
        XCTAssertTrue(scrollInRightPaneToElement(previewBravoBtn) || scrollToElement(previewBravoBtn), "Expected Preview Bravo button")
        previewBravoBtn.tap()

        XCTAssertTrue(
            scrollInRightPaneToElement(button("settings_backup_export_button")) || scrollToElement(button("settings_backup_export_button")),
            "Expected Backup Export button"
        )
        XCTAssertTrue(
            scrollInRightPaneToElement(button("settings_backup_restore_button")) || scrollToElement(button("settings_backup_restore_button")),
            "Expected Backup Restore button"
        )
        XCTAssertTrue(
            scrollInRightPaneToElement(button("settings_backup_select_folder_button")) || scrollToElement(button("settings_backup_select_folder_button")),
            "Expected Backup Folder button"
        )
        attachQAScreenshot("\(landscapePrefix)_09_settings_wallpaper_audio_backup")

        // 3. Home with Mist wallpaper active (seamless cross-pane backdrop).
        tapNav("brew")
        attachQAScreenshot("\(landscapePrefix)_01_home_mist_wallpaper")

        // 4. Portrait bottom-bar shell & Settings QA on iPhone 18 Pro Max and iPad Pro 11"
        // (verifying iPad 11" portrait 834pt < 840pt threshold transitions cleanly to bottom bar + single pane).
        if capturePortrait {
            setOrientation(.portrait)
            XCTAssertTrue(waitForElement(button("nav_bottom_brew"), timeout: 4), "Portrait layout (<840pt / portrait) must use bottom bar shell")
            attachQAScreenshot("\(portraitPrefix)_01_home_mist_wallpaper")

            tapNav("settings")
            _ = scrollToElement(button("settings_wallpaper_mode_mist"), maxSwipes: 5)
            attachQAScreenshot("\(portraitPrefix)_09_settings_wallpaper_audio_backup")
        } else {
            tapNav("settings")
        }

        // 5. Restore Wallpaper back to Solid and capture clean Portrait Studio Light Home.
        let solidRestore = button("settings_wallpaper_mode_solid")
        let foundSolid = capturePortrait
            ? scrollToElement(solidRestore, maxSwipes: 6)
            : (scrollInLeftPaneToElement(solidRestore, maxSwipes: 6) || scrollToElement(solidRestore, maxSwipes: 6))
        if foundSolid && solidRestore.isHittable {
            solidRestore.tap()
            settle(0.15)
        }
        if capturePortrait {
            tapNav("brew")
            attachQAScreenshot("\(portraitPrefix)_00_home_studio_light")
        }
    }
}
