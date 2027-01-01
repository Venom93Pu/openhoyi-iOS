import XCTest

@MainActor
final class M2SettingsAndBackupUITests: HoyiAppUITestBase {
    func testM2SettingsAppearanceWallpaperAudioBackupAndPortraitShell() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        let landscapePrefix = deviceLandscapePrefix
        let capturePortrait = !isPadDevice || isIPad11Device
        let portraitPrefix = devicePortraitPrefix

        // 0. Ensure Chinese + Medium + Studio Light + Solid baseline in Settings → Appearance & Display.
        setDarkMode(false)
        openSettingsCategory("appearance")
        let langPickerInit = segmented("settings_language_picker")
        if scrollInSettingsDetailToElement(langPickerInit, maxSwipes: 8) {
            if !langPickerInit.buttons.element(boundBy: 0).isSelected {
                langPickerInit.buttons.element(boundBy: 0).tap()
                _ = waitUntil(timeout: 2.0) { langPickerInit.buttons.element(boundBy: 0).isSelected }
            }
        }
        let fontPickerInit = segmented("settings_font_picker")
        if scrollInSettingsDetailToElement(fontPickerInit, maxSwipes: 6, upFirst: true) {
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
        if scrollInSettingsDetailToElement(solidInit, maxSwipes: 6, upFirst: true) && solidInit.isHittable {
            solidInit.tap()
        }

        // 1. M3 Studio OLED Dark visual QA: capture Home Dark & Beans Dark, then restore Light.
        setDarkMode(true)
        tapNav("brew")
        attachQAScreenshot("\(landscapePrefix)_00b_home_studio_dark")
        tapNav("beans")
        attachQAScreenshot("\(landscapePrefix)_05b_beans_today_menu_dark")
        setDarkMode(false)

        // 2. Settings 5-Category IA: Appearance (Mist wallpaper + mask slider), Bar & Sound (audio previews), Sync & Backup.
        openSettingsCategory("appearance")
        let mistBtn = button("settings_wallpaper_mode_mist")
        XCTAssertTrue(scrollInSettingsDetailToElement(mistBtn, maxSwipes: 6), "Expected Mist wallpaper button")
        mistBtn.tap()

        let maskSlider = slider("settings_wallpaper_mask_slider")
        XCTAssertTrue(scrollInSettingsDetailToElement(maskSlider, maxSwipes: 6), "Expected wallpaper mask slider")
        maskSlider.adjust(toNormalizedSliderPosition: 0.5)

        openSettingsCategory("bar_sound")
        let feedbackToggle = resolveSwitch("settings_brew_feedback_toggle")
        XCTAssertTrue(scrollInSettingsDetailToElement(feedbackToggle, maxSwipes: 8), "Expected brew feedback toggle")
        setSwitch(feedbackToggle, to: true)
        let previewBravoBtn = button("settings_brew_feedback_preview_button")
        XCTAssertTrue(scrollInSettingsDetailToElement(previewBravoBtn, maxSwipes: 6), "Expected Preview Encouragement button")
        XCTAssertGreaterThanOrEqual(previewBravoBtn.frame.height, 47.5)
        previewBravoBtn.tap()
        let stopBravoBtn = button("settings_brew_feedback_stop_button")
        if stopBravoBtn.exists && stopBravoBtn.isHittable {
            stopBravoBtn.tap()
        }

        openSettingsCategory("sync_backup")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(button("settings_backup_export_button"), maxSwipes: 10),
            "Expected Backup Export button"
        )
        XCTAssertTrue(
            scrollInSettingsDetailToElement(button("settings_backup_restore_button"), maxSwipes: 6),
            "Expected Backup Restore button"
        )
        XCTAssertTrue(
            scrollInSettingsDetailToElement(button("settings_backup_select_folder_button"), maxSwipes: 6),
            "Expected Backup Folder button"
        )
        attachQAScreenshot("\(landscapePrefix)_09_settings_wallpaper_audio_backup")

        // 3. Home with Mist wallpaper active (seamless cross-pane backdrop).
        tapNav("brew")
        attachQAScreenshot("\(landscapePrefix)_01_home_mist_wallpaper")

        // 4. Portrait bottom-bar shell & 5-category Settings NavigationStack QA on iPhone 18 Pro Max and iPad Pro 11"
        // (verifying iPad 11" portrait 834pt < 840pt threshold transitions cleanly to bottom bar + NavigationStack).
        if capturePortrait {
            setOrientation(.portrait)
            XCTAssertTrue(waitForElement(button("nav_bottom_brew"), timeout: 4), "Portrait layout (<840pt / portrait) must use bottom bar shell")
            attachQAScreenshot("\(portraitPrefix)_01_home_mist_wallpaper")

            tapNav("settings")
            XCTAssertTrue(waitForElement(anyEl("settings_narrow_overview"), timeout: 5), "Portrait Settings must show 5-category NavigationStack overview")
            for catId in ["appearance", "bar_sound", "ai", "sync_backup", "system"] {
                XCTAssertTrue(
                    button("settings_nav_item_\(catId)").exists,
                    "Expected settings_nav_item_\(catId) in narrow Settings overview"
                )
            }
            openSettingsCategory("appearance")
            _ = scrollInSettingsDetailToElement(button("settings_wallpaper_mode_mist"), maxSwipes: 6)
            attachQAScreenshot("\(portraitPrefix)_09_settings_wallpaper_audio_backup")
        } else {
            openSettingsCategory("appearance")
        }

        // 5. Restore Wallpaper back to Solid and capture clean Portrait Studio Light Home.
        let solidRestore = button("settings_wallpaper_mode_solid")
        let foundSolid = scrollInSettingsDetailToElement(solidRestore, maxSwipes: 6, upFirst: true)
            || scrollInSettingsDetailToElement(solidRestore, maxSwipes: 6)
        if foundSolid && solidRestore.isHittable {
            solidRestore.tap()
            settle(0.15)
        }
        if capturePortrait {
            tapNav("brew")
            attachQAScreenshot("\(portraitPrefix)_00_home_studio_light")
        }
    }

    func testM2BackupFolderPickerPresentsNativeSystemDocumentPickerAndRecovers() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        let landscapePrefix = deviceLandscapePrefix
        openSettingsCategory("sync_backup")

        let selectFolderBtn = button("settings_backup_select_folder_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(selectFolderBtn, maxSwipes: 12),
            "Expected Auto-Backup Select Folder button in Settings → Sync & Backup"
        )
        XCTAssertTrue(selectFolderBtn.isEnabled, "Select Folder button must be enabled")
        selectFolderBtn.tap()

        // Verify the native UIKit UIDocumentPickerViewController actually presented.
        let cancelBtn = app.buttons.matching(
            NSPredicate(format: "label IN {'Cancel', '取消'} OR identifier IN {'Cancel', 'DOC.cancel'}")
        ).firstMatch
        let openBtn = app.buttons.matching(
            NSPredicate(format: "label IN {'Open', '打开'} OR identifier == 'DOC.open'")
        ).firstMatch
        let pickerChrome = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "label IN {'Cancel', '取消', 'Open', '打开', 'Browse', '浏览', 'Recents', '最近项目', 'On My iPad', '我的 iPad', 'On My iPhone', '我的 iPhone', 'iCloud Drive', 'iCloud 云盘'}"
            )
        ).firstMatch

        let pickerPresented = waitUntil(timeout: 10.0) {
            cancelBtn.exists || openBtn.exists || pickerChrome.exists
        }
        XCTAssertTrue(
            pickerPresented,
            "Tapping settings_backup_select_folder_button must present the native iOS system folder picker"
        )
        attachQAScreenshot("\(landscapePrefix)_09b_backup_system_folder_picker")

        // Dismiss the system folder picker via Cancel / close button (works for both .fullScreen and sheet).
        let dismissCandidates = app.buttons.matching(
            NSPredicate(format: "label IN {'Cancel', '取消', 'Close', '关闭'} OR identifier IN {'Cancel', 'DOC.cancel', 'Close'}")
        )
        let closeBtn = dismissCandidates.firstMatch
        if closeBtn.exists && closeBtn.isHittable {
            closeBtn.tap()
        } else if cancelBtn.exists && cancelBtn.isHittable {
            cancelBtn.tap()
        } else {
            let navCancel = app.navigationBars.buttons.matching(
                NSPredicate(format: "label IN {'Cancel', '取消', 'Close', '关闭'}")
            ).firstMatch
            if navCancel.exists && navCancel.isHittable {
                navCancel.tap()
            } else {
                let win = app.windows.firstMatch
                let top = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20))
                let bottom = win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
                top.press(forDuration: 0.05, thenDragTo: bottom)
            }
        }

        // Settings must recover cleanly and receive the UIKit delegate callback with zero error.
        let recovered = waitUntil(timeout: 8.0) {
            !openBtn.exists && selectFolderBtn.exists && selectFolderBtn.isHittable
        }
        XCTAssertTrue(recovered, "Settings view must become interactive again after closing the folder picker")
        XCTAssertTrue(selectFolderBtn.isEnabled, "Select Folder button must remain enabled after dismissal")

        let cancelNotice = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '已取消选择目录' OR label CONTAINS 'Folder selection cancelled'")
        ).firstMatch
        XCTAssertTrue(
            waitForElement(cancelNotice, timeout: 4.0),
            "UIKit folder picker delegate must deliver cancellation feedback back to Settings"
        )

        let errorBanner = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '暂时无法打开' OR label CONTAINS 'Could not open' OR label CONTAINS '未获取到'")
        ).firstMatch
        XCTAssertFalse(errorBanner.exists, "Dismissing the system folder picker must not trigger an error banner")
    }

    func testM2AutoBackupAppDocumentsOneTapAndRealPickerOpen() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        openSettingsCategory("sync_backup")

        // 1. One-tap App Documents auto-backup folder works without needing the system folder picker.
        let useAppFolderBtn = button("settings_backup_use_app_folder_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(useAppFolderBtn, maxSwipes: 12),
            "Expected one-tap Use App Folder button in Auto-Backup settings"
        )
        XCTAssertTrue(useAppFolderBtn.isEnabled)
        useAppFolderBtn.tap()

        let runAutoNowBtn = button("settings_backup_run_auto_now_button")
        XCTAssertTrue(
            waitUntil(timeout: 6.0) { runAutoNowBtn.exists && runAutoNowBtn.isEnabled },
            "One-tap app folder authorization must immediately enable Run Auto-Backup Now"
        )

        let clearBtn = button("settings_backup_clear_folder_button")
        XCTAssertTrue(waitForElement(clearBtn, timeout: 4.0), "Clear button must appear after authorizing app folder")

        // Run an actual auto-backup into the mock-isolated app folder and verify completion without error.
        if !runAutoNowBtn.isHittable {
            _ = scrollInSettingsDetailToElement(runAutoNowBtn, maxSwipes: 4)
        }
        runAutoNowBtn.tap()
        let backupSuccessOrIdle = waitUntil(timeout: 12.0) {
            runAutoNowBtn.exists && runAutoNowBtn.isEnabled
        }
        XCTAssertTrue(backupSuccessOrIdle, "Auto-backup run into app-documents folder must finish cleanly")

        // Clear and verify clean reset.
        if !clearBtn.isHittable {
            _ = scrollInSettingsDetailToElement(clearBtn, maxSwipes: 4, upFirst: true)
        }
        clearBtn.tap()
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { useAppFolderBtn.exists && !runAutoNowBtn.isEnabled },
            "Clearing auto-backup folder must disable Run Auto-Backup Now and restore Use App Folder"
        )

        // 2. Real folder picker selection when a local simulator directory is present (e.g. HoyiTestSync).
        let selectFolderBtn = button("settings_backup_select_folder_button")
        XCTAssertTrue(scrollInSettingsDetailToElement(selectFolderBtn, maxSwipes: 4))
        selectFolderBtn.tap()

        let openBtn = app.buttons.matching(
            NSPredicate(format: "label IN {'Open', '打开'} OR identifier == 'DOCPicker.actionButton'")
        ).firstMatch
        XCTAssertTrue(waitUntil(timeout: 10.0) { openBtn.exists }, "Full-screen folder picker Open button must appear")

        let localLocation = app.cells.matching(
            NSPredicate(
                format: "identifier IN {'DOC.sidebar.item.我的iPad', 'DOC.sidebar.item.On My iPad', 'DOC.sidebar.item.我的iPhone', 'DOC.sidebar.item.On My iPhone'} OR label CONTAINS '我的iPad' OR label CONTAINS 'On My iPad' OR label CONTAINS '我的iPhone' OR label CONTAINS 'On My iPhone'"
            )
        ).firstMatch
        if localLocation.waitForExistence(timeout: 3.0) && localLocation.isHittable {
            localLocation.tap()
            settle(1.0)
        }

        let targetFolder = app.cells.matching(
            NSPredicate(format: "label CONTAINS 'HoyiTestSync' OR label CONTAINS 'OpenHOYI'")
        ).firstMatch
        if targetFolder.waitForExistence(timeout: 3.0) && targetFolder.isHittable {
            targetFolder.tap()
            settle(1.0)
            if waitUntil(timeout: 4.0, condition: { openBtn.exists && openBtn.isEnabled }) {
                openBtn.tap()
                XCTAssertTrue(
                    waitUntil(timeout: 8.0) { !openBtn.exists && runAutoNowBtn.exists && runAutoNowBtn.isEnabled },
                    "Tapping enabled Open inside a real folder must deliver didPickDocumentsAt and authorize auto-backup"
                )
                return
            }
        }

        // Clean fallback dismissal on fresh simulators without pre-seeded local folders.
        let dismissBtn = app.buttons.matching(
            NSPredicate(format: "label IN {'Cancel', '取消', 'Close', '关闭'} OR identifier IN {'Cancel', 'DOC.cancel', 'Close'}")
        ).firstMatch
        if dismissBtn.exists && dismissBtn.isHittable {
            dismissBtn.tap()
        }
        XCTAssertTrue(
            waitUntil(timeout: 6.0) { !openBtn.exists && selectFolderBtn.exists && selectFolderBtn.isHittable },
            "Picker must dismiss cleanly back to Settings"
        )
    }

    func testM2LanFullSyncSettingsCardRendersAboveCloudSyncWithMockGuard() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        openSettingsCategory("sync_backup")

        let lanSection = anyEl("settings_lan_full_sync_section")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(lanSection, maxSwipes: 6),
            "Expected LAN Full Sync section in Settings → Sync & Backup"
        )

        let pairBtn = button("settings_lan_full_sync_pair_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(pairBtn, maxSwipes: 6),
            "Expected Connect to LAN Host button in LAN Full Sync section"
        )
        XCTAssertGreaterThanOrEqual(pairBtn.frame.height, 47.5, "Connect to LAN Host button must be >= 48pt")
        XCTAssertFalse(pairBtn.isEnabled, "LAN Full Sync pairing must stay disabled in Demo Sandbox mode")

        let hostToggle = resolveSwitch("settings_lan_full_sync_host_toggle")
        XCTAssertTrue(hostToggle.exists, "Expected LAN Full Sync host toggle")
        XCTAssertFalse(hostToggle.isEnabled, "LAN Full Sync host toggle must stay disabled in Demo Sandbox mode")

        let cloudSection = anyEl("settings_cloud_sync_section")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(cloudSection, maxSwipes: 6),
            "Expected iCloud Drive Sync section preserved below LAN Full Sync"
        )
        attachQAScreenshot("\(deviceLandscapePrefix)_09c_settings_lan_full_sync")
    }
}
