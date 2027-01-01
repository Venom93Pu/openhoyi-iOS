import XCTest

@MainActor
final class M5cDeviceHubLanUITests: HoyiAppUITestBase {
    func testM5cPrinterFreeDeviceHubBeanShelfOpenMcpAndProposalInbox() throws {
        setOrientation(.landscapeLeft)
        launchApp()

        // Ensure navigation shell is ready and capture landscape Rail preheat card frame (0pt invariant).
        let scaleNav = button("nav_rail_scale")
        XCTAssertTrue(
            waitForElement(scaleNav, timeout: 8) || waitForElement(button("nav_bottom_scale"), timeout: 3),
            "Expected .scale navigation button after launch"
        )
        let railCard = anyEl("preheat_rail_card")
        let initialRailFrame: CGRect? = waitForElement(railCard, timeout: 2) ? railCard.frame : nil

        // Normalize language to Chinese for deterministic copy checks.
        ensureChineseLanguageIfNeeded()

        // 1. Open .scale tab -> verify strictly 2 groups / 5 items (coffee, scale, camera; BeanShelf, Open MCP) and ZERO printer copy or buttons.
        tapNav("scale")
        let hubRoot = anyEl("device_hub_root")
        XCTAssertTrue(waitForElement(hubRoot, timeout: 6), "Expected device_hub_root in .scale tab")

        let coffeeItem = button("device_hub_item_coffee")
        let scaleItem = button("device_hub_item_scale")
        let cameraItem = button("device_hub_item_camera")
        let beanShelfItem = button("device_hub_item_beanshelf")
        let openMcpItem = button("device_hub_item_open_mcp")
        XCTAssertTrue(waitForElement(coffeeItem, timeout: 4), "Expected device_hub_item_coffee")
        XCTAssertTrue(waitForElement(scaleItem, timeout: 4), "Expected device_hub_item_scale")
        XCTAssertTrue(scrollInHubSidebarToElement(cameraItem), "Expected device_hub_item_camera")
        XCTAssertTrue(scrollInHubSidebarToElement(beanShelfItem), "Expected device_hub_item_beanshelf")
        XCTAssertTrue(scrollInHubSidebarToElement(openMcpItem), "Expected device_hub_item_open_mcp")

        let allHubItems = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'device_hub_item_'"))
        XCTAssertEqual(allHubItems.count, 5, "DeviceHub must contain strictly 5 items in 2 groups (no printer)")
        assertZeroPrinterCopyOrButtonsOnScreen()

        // Verify Mock port badge (`:19732 / :19734`) exists in Mock mode.
        let mockPortBadge = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '19732' AND label CONTAINS '19734'")
        ).firstMatch
        XCTAssertTrue(waitForElement(mockPortBadge, timeout: 4), "Expected Mock port badge (:19732 / :19734)")

        // 2. Coffee & Scale existing controls intact + preheat_rail_card keeps 0pt geometry delta.
        XCTAssertTrue(scrollInHubSidebarToElement(coffeeItem))
        tapFixedButton(coffeeItem)
        let coffeeSubTabPicker = segmented("device_hub_coffee_subtab_picker")
        XCTAssertTrue(waitForElement(coffeeSubTabPicker, timeout: 5), "Expected coffee connection / machine settings segmented picker")
        coffeeSubTabPicker.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(coffeeSubTabPicker.buttons.element(boundBy: 1).isSelected, "Machine Settings sub-tab must select")
        coffeeSubTabPicker.buttons.element(boundBy: 0).tap()

        XCTAssertTrue(scrollInHubSidebarToElement(scaleItem))
        tapFixedButton(scaleItem)
        let scaleTareBtn = button("device_scale_tare_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(scaleTareBtn, maxSwipes: 6) || scrollToElement(scaleTareBtn, maxSwipes: 6),
            "Expected device_scale_tare_button in Scale pane"
        )
        XCTAssertTrue(scaleTareBtn.isEnabled, "Mock scale hardware tare button must remain enabled")
        XCTAssertGreaterThanOrEqual(scaleTareBtn.frame.height, 47.5, "Scale tare button must be >= 48pt")
        assertRailCardZeroDelta(railCard: railCard, expected: initialRailFrame, context: "DeviceHub coffee/scale navigation")

        // 3. BeanShelf pane: toggle ON -> :19732 (or ephemeral fallback) & foreground-active capsule + 6-digit PIN + QR + alias + >=48pt targets.
        XCTAssertTrue(scrollInHubSidebarToElement(beanShelfItem))
        tapFixedButton(beanShelfItem)

        let beanShelfToggle = resolveSwitch("beanshelf_enable_toggle")
        XCTAssertTrue(
            scrollInRightPaneToElement(beanShelfToggle, maxSwipes: 6) || scrollToElement(beanShelfToggle, maxSwipes: 6),
            "Expected beanshelf_enable_toggle"
        )
        setSwitch(beanShelfToggle, to: true)

        let beanShelfBonjourCapsule = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '_openhoyi-sync._tcp'")
        ).firstMatch
        XCTAssertTrue(waitForElement(beanShelfBonjourCapsule, timeout: 4), "Expected foreground-active Bonjour _openhoyi-sync._tcp capsule")

        let beanShelfRunningText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '前台运行中' OR label CONTAINS 'Active in Foreground'")
        ).firstMatch
        XCTAssertTrue(waitForElement(beanShelfRunningText, timeout: 6), "Expected BeanShelf server to reach foreground running state")

        let beanShelfPin = staticText("beanshelf_pin_code")
        XCTAssertTrue(
            scrollInRightPaneToElement(beanShelfPin, maxSwipes: 8) || scrollToElement(beanShelfPin, maxSwipes: 8),
            "Expected beanshelf_pin_code"
        )
        XCTAssertTrue(
            waitForSixDigitPin(beanShelfPin, timeout: 6),
            "Expected valid 6-digit BeanShelf PIN, got: \(beanShelfPin.label)"
        )

        let beanShelfQr = anyEl("beanshelf_qr_card")
        XCTAssertTrue(waitForElement(beanShelfQr, timeout: 4), "Expected white-padded beanshelf_qr_card")
        XCTAssertGreaterThanOrEqual(beanShelfQr.frame.width, 100, "BeanShelf QR card width must be >= 100pt")
        XCTAssertGreaterThanOrEqual(beanShelfQr.frame.height, 100, "BeanShelf QR card height must be >= 100pt")

        let beanShelfRotateBtn = button("beanshelf_rotate_pin_button")
        XCTAssertTrue(waitForElement(beanShelfRotateBtn, timeout: 3))
        XCTAssertGreaterThanOrEqual(beanShelfRotateBtn.frame.height, 47.5, "BeanShelf refresh PIN button must be >= 48pt")

        let aliasField = resolveTextField("beanshelf_alias_field")
        XCTAssertTrue(
            scrollInRightPaneToElement(aliasField, maxSwipes: 8) || scrollToElement(aliasField, maxSwipes: 8),
            "Expected beanshelf_alias_field"
        )
        let aliasSaveBtn = button("beanshelf_alias_save_button")
        XCTAssertTrue(waitForElement(aliasSaveBtn, timeout: 3), "Expected beanshelf_alias_save_button")
        XCTAssertGreaterThanOrEqual(aliasSaveBtn.frame.height, 47.5, "BeanShelf alias save button must be >= 48pt")
        tapFixedButton(aliasField)
        replaceText(in: aliasField, with: "QA Lab Bar")
        dismissKeyboardIfPresent()
        tapFixedButton(aliasSaveBtn)
        let savedAliasHint = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'QA Lab Bar'")
        ).firstMatch
        XCTAssertTrue(waitForElement(savedAliasHint, timeout: 4), "Expected saved local display alias to update Bonjour name preview")
        attachQAScreenshot("\(deviceLandscapePrefix)_m5c_01_beanshelf_active")

        // 4. Open MCP pane: toggle ON -> :19734 (or ephemeral fallback) + PIN + QR + manual read-only client (6 scopes OFF) + proposer client.
        XCTAssertTrue(scrollInHubSidebarToElement(openMcpItem))
        tapFixedButton(openMcpItem)

        let openMcpToggle = resolveSwitch("open_mcp_enable_toggle")
        XCTAssertTrue(
            scrollInRightPaneToElement(openMcpToggle, maxSwipes: 6) || scrollToElement(openMcpToggle, maxSwipes: 6),
            "Expected open_mcp_enable_toggle"
        )
        setSwitch(openMcpToggle, to: true)

        let mcpBonjourCapsule = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '_openhoyi-mcp._tcp'")
        ).firstMatch
        XCTAssertTrue(waitForElement(mcpBonjourCapsule, timeout: 4), "Expected foreground-active Bonjour _openhoyi-mcp._tcp capsule")

        let mcpRunningText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '前台运行中' OR label CONTAINS 'Active in Foreground'")
        ).firstMatch
        XCTAssertTrue(waitForElement(mcpRunningText, timeout: 6), "Expected Open MCP server to reach foreground running state")

        let mcpPin = staticText("open_mcp_pin_code")
        XCTAssertTrue(
            scrollInRightPaneToElement(mcpPin, maxSwipes: 8) || scrollToElement(mcpPin, maxSwipes: 8),
            "Expected open_mcp_pin_code"
        )
        XCTAssertTrue(
            waitForSixDigitPin(mcpPin, timeout: 6),
            "Expected valid 6-digit Open MCP PIN, got: \(mcpPin.label)"
        )
        let mcpQr = anyEl("open_mcp_qr_card")
        XCTAssertTrue(waitForElement(mcpQr, timeout: 4), "Expected white-padded open_mcp_qr_card")
        XCTAssertGreaterThanOrEqual(mcpQr.frame.width, 100)
        XCTAssertGreaterThanOrEqual(mcpQr.frame.height, 100)

        // 4a. Create read-only manual client & assert read=ON, other 6 scopes strictly default OFF.
        let manualAddBtn = button("open_mcp_manual_add_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(manualAddBtn, maxSwipes: 10) || scrollToElement(manualAddBtn, maxSwipes: 10),
            "Expected open_mcp_manual_add_button"
        )
        XCTAssertGreaterThanOrEqual(manualAddBtn.frame.height, 47.5, "Manual Add MCP client button must be >= 48pt")
        tapFixedButton(manualAddBtn)

        let manualNameField = resolveTextField("open_mcp_manual_name_field")
        XCTAssertTrue(waitForElement(manualNameField, timeout: 5), "Expected open_mcp_manual_name_field")
        tapFixedButton(manualNameField)
        manualNameField.typeText("QA ReadOnly\n")
        dismissKeyboardIfPresent()

        let readScopeSwitch = resolveSwitch("open_mcp_manual_scope_read")
        XCTAssertTrue(waitForElement(readScopeSwitch, timeout: 4), "Expected read scope switch")
        XCTAssertEqual(readScopeSwitch.value as? String, "1", "read scope must default ON and locked")

        let elevatedScopeWires = [
            "propose",
            "write:notes",
            "write:beans",
            "write:curves",
            "control:device",
            "control:power",
        ]
        for wire in elevatedScopeWires {
            let scopeSw = resolveSwitch("open_mcp_manual_scope_\(wire)")
            XCTAssertTrue(
                scopeSw.exists || scrollSheetToElement(scopeSw, maxSwipes: 4),
                "Expected manual scope switch for \(wire)"
            )
            XCTAssertEqual(
                scopeSw.value as? String,
                "0",
                "Elevated Open MCP scope '\(wire)' must strictly default OFF"
            )
        }

        let createBtn = button("open_mcp_manual_create_button")
        XCTAssertTrue(scrollSheetToElement(createBtn, maxSwipes: 8), "Expected open_mcp_manual_create_button")
        XCTAssertGreaterThanOrEqual(createBtn.frame.height, 47.5)
        tapFixedButton(createBtn)

        let createdTokenText = staticText("open_mcp_created_token_text")
        XCTAssertTrue(waitForElement(createdTokenText, timeout: 5), "Expected one-shot created Bearer token")
        let readOnlyToken = createdTokenText.label.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(readOnlyToken.hasPrefix("ohmcp_") && readOnlyToken.count == 54, "Expected valid ohmcp_<48hex> token, got: \(readOnlyToken)")

        let createdConfigJson = staticText("open_mcp_created_config_json")
        XCTAssertTrue(createdConfigJson.exists || scrollSheetToElement(createdConfigJson, maxSwipes: 6), "Expected mcpServers.openhoyi JSON")
        XCTAssertTrue(createdConfigJson.label.contains("mcpServers") && createdConfigJson.label.contains("openhoyi"))
        XCTAssertTrue(createdConfigJson.label.contains(readOnlyToken), "Config JSON must embed generated Bearer token")

        let doneManualBtn = button("open_mcp_manual_done_button")
        XCTAssertTrue(scrollSheetToElement(doneManualBtn, maxSwipes: 8), "Expected open_mcp_manual_done_button")
        XCTAssertGreaterThanOrEqual(doneManualBtn.frame.height, 47.5)
        tapFixedButton(doneManualBtn)
        XCTAssertTrue(waitUntilElementGone(doneManualBtn, timeout: 4))

        // 4b. Create a second client with `propose` scope so we can issue a real loopback HTTP `propose_custom_curve`.
        XCTAssertTrue(
            scrollInRightPaneToElement(manualAddBtn, maxSwipes: 8) || scrollToElement(manualAddBtn, maxSwipes: 8),
            "Expected open_mcp_manual_add_button for proposer client"
        )
        tapFixedButton(manualAddBtn)
        XCTAssertTrue(waitForElement(manualNameField, timeout: 5))
        tapFixedButton(manualNameField)
        manualNameField.typeText("QA Proposer\n")
        dismissKeyboardIfPresent()

        let proposeScopeSwitch = resolveSwitch("open_mcp_manual_scope_propose")
        XCTAssertTrue(scrollSheetToElement(proposeScopeSwitch, maxSwipes: 6), "Expected propose scope switch")
        setSwitch(proposeScopeSwitch, to: true)
        XCTAssertEqual(proposeScopeSwitch.value as? String, "1", "propose scope switch must turn ON")

        XCTAssertTrue(scrollSheetToElement(createBtn, maxSwipes: 8))
        tapFixedButton(createBtn)
        XCTAssertTrue(waitForElement(createdTokenText, timeout: 5))
        let proposerToken = createdTokenText.label.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(proposerToken.hasPrefix("ohmcp_") && proposerToken.count == 54)

        // Read the actual bound port from generated config JSON (never hardcode 19734 so concurrent iPad+iPhone runs never collide).
        XCTAssertTrue(createdConfigJson.exists || scrollSheetToElement(createdConfigJson, maxSwipes: 6))
        let mcpPort = try XCTUnwrap(
            parsePortFromMcpConfigJSON(createdConfigJson.label),
            "Expected bound Mock Open MCP port inside open_mcp_created_config_json: \(createdConfigJson.label)"
        )
        XCTAssertGreaterThan(mcpPort, 1024, "Expected valid bound Mock Open MCP port (19734 or ephemeral fallback under parallel dual-sim)")

        XCTAssertTrue(scrollSheetToElement(doneManualBtn, maxSwipes: 8))
        tapFixedButton(doneManualBtn)
        XCTAssertTrue(waitUntilElementGone(doneManualBtn, timeout: 4))

        // 5. Real loopback HTTP POST http://127.0.0.1:<mcpPort>/v1/mcp -> propose_custom_curve
        //    -> .scale warm-gold badge -> Proposal Inbox (left Dismiss / right Review >=48pt) -> native editor manual Save.
        let (proposalId, draftCurveId) = try invokeLoopbackProposeCustomCurve(
            port: mcpPort,
            token: proposerToken,
            curveName: "MCP Loopback 8.5bar"
        )
        XCTAssertFalse(proposalId.isEmpty)
        XCTAssertTrue(draftCurveId.hasPrefix("draft-"))

        let pendingBadge = anyEl("nav_scale_pending_badge")
        XCTAssertTrue(waitForElement(pendingBadge, timeout: 6), "Warm-gold pending badge must appear on .scale tab")
        assertRailCardZeroDelta(railCard: railCard, expected: initialRailFrame, context: "Pending badge overlay must keep preheat_rail_card at 0pt delta")

        // Scroll UP inside Open MCP right pane to the pinned Proposal Inbox.
        let inbox = anyEl("open_mcp_proposal_inbox")
        let reviewBtn = button("open_mcp_proposal_review_\(proposalId)")
        let dismissBtn = button("open_mcp_proposal_dismiss_\(proposalId)")
        XCTAssertTrue(
            scrollInRightPaneUpFirstToElement(reviewBtn, maxSwipes: 12) || scrollToElement(reviewBtn, maxSwipes: 10),
            "Expected pending curve proposal card inside open_mcp_proposal_inbox"
        )
        XCTAssertTrue(inbox.exists, "Expected open_mcp_proposal_inbox container")
        XCTAssertTrue(waitForElement(dismissBtn, timeout: 4), "Expected left Dismiss button for proposal")

        let dismissFrame = dismissBtn.frame
        let reviewFrame = reviewBtn.frame
        XCTAssertGreaterThanOrEqual(dismissFrame.width, 47.5, "Dismiss button width >= 48pt")
        XCTAssertGreaterThanOrEqual(dismissFrame.height, 47.5, "Dismiss button height >= 48pt")
        XCTAssertGreaterThanOrEqual(reviewFrame.width, 47.5, "Review & Confirm button width >= 48pt")
        XCTAssertGreaterThanOrEqual(reviewFrame.height, 47.5, "Review & Confirm button height >= 48pt")
        XCTAssertLessThanOrEqual(
            dismissFrame.maxX,
            reviewFrame.minX + 2.0,
            "Apple HIG order required: left Dismiss (\(dismissFrame)) / right Review & Confirm (\(reviewFrame))"
        )
        XCTAssertLessThanOrEqual(
            abs(dismissFrame.midY - reviewFrame.midY),
            12.0,
            "Dismiss and Review buttons must sit side by side on the same row"
        )
        attachQAScreenshot("\(deviceLandscapePrefix)_m5c_02_open_mcp_proposal_inbox")

        // Tap Review & Confirm -> opens prefilled native CustomCurveEditorView -> manual Save.
        tapFixedButton(reviewBtn)
        let draftBanner = anyEl("custom_curve_ai_draft_banner")
        XCTAssertTrue(waitForElement(draftBanner, timeout: 6), "Expected prefilled CustomCurveEditorView draft banner")
        let saveCustomBtn = button("custom_curve_save_button")
        XCTAssertTrue(scrollCenterToElement(saveCustomBtn, maxSwipes: 10), "Expected manual Save button in CustomCurveEditorView")
        tapFixedButton(saveCustomBtn)
        XCTAssertTrue(waitUntilElementGone(saveCustomBtn, timeout: 5), "CustomCurveEditorView should close after manual Save")
        XCTAssertTrue(waitUntilElementGone(reviewBtn, timeout: 5), "Proposal card should resolve after manual Save")
        XCTAssertTrue(waitUntilElementGone(pendingBadge, timeout: 5), "Pending badge should clear once proposal is resolved")

        // Verify Audit Log sheet shows recorded `propose_custom_curve` with strictly ZERO plaintext bearer tokens.
        let auditLogBtn = button("open_mcp_audit_log_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(auditLogBtn, maxSwipes: 10) || scrollToElement(auditLogBtn, maxSwipes: 10),
            "Expected open_mcp_audit_log_button"
        )
        XCTAssertGreaterThanOrEqual(auditLogBtn.frame.height, 47.5)
        tapFixedButton(auditLogBtn)

        let auditSheet = anyEl("open_mcp_audit_log_sheet")
        XCTAssertTrue(waitForElement(auditSheet, timeout: 5), "Expected open_mcp_audit_log_sheet")
        let proposeAuditEntry = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'propose_custom_curve'")
        ).firstMatch
        XCTAssertTrue(waitForElement(proposeAuditEntry, timeout: 4), "Audit log should contain propose_custom_curve record")
        let leakedProposerToken = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", proposerToken, readOnlyToken)
        ).firstMatch
        XCTAssertFalse(leakedProposerToken.exists, "Audit log MUST NEVER display raw bearer tokens")
        let auditCloseBtn = button("open_mcp_audit_log_close_button")
        XCTAssertTrue(waitForElement(auditCloseBtn, timeout: 4))
        tapFixedButton(auditCloseBtn)
        XCTAssertTrue(waitUntilElementGone(auditCloseBtn, timeout: 4))

        // Confirm saved curve persisted in Mock sandbox (`get_curve_document` over loopback MCP).
        let persistedInMock = try verifyLoopbackCurveExists(port: mcpPort, token: readOnlyToken, curveId: draftCurveId)
        XCTAssertTrue(persistedInMock, "Manually saved proposal curve \(draftCurveId) must persist inside mock-sandbox/")

        // 6. Settings left/right column 0 regression + settings_lan_shortcut_section navigates back to DeviceHub.
        tapNav("settings")
        let smoothingToggle = switchEl("settings_chart_smoothing_toggle")
        XCTAssertTrue(
            scrollInLeftPaneToElement(smoothingToggle, maxSwipes: 10) || scrollToElement(smoothingToggle, maxSwipes: 10),
            "Settings left column settings_chart_smoothing_toggle must keep 0 regression"
        )
        let backupExportBtn = button("settings_backup_export_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(backupExportBtn, maxSwipes: 10) || scrollToElement(backupExportBtn, maxSwipes: 10),
            "Settings right column settings_backup_export_button must keep 0 regression"
        )

        let lanShortcut = button("settings_lan_shortcut_section")
        XCTAssertTrue(
            scrollInLeftPaneToElement(lanShortcut, maxSwipes: 8) || scrollToElement(lanShortcut, maxSwipes: 8),
            "Expected settings_lan_shortcut_section at bottom of Settings left column"
        )
        XCTAssertGreaterThanOrEqual(lanShortcut.frame.height, 47.5, "Settings LAN shortcut row must be >= 48pt")
        tapFixedButton(lanShortcut)
        XCTAssertTrue(waitForElement(hubRoot, timeout: 5), "Tapping settings_lan_shortcut_section must navigate to DeviceHub")

        // 7. Real-device hotfix regressions (M5d History toolbar + non-lever badge & aa41e1b iPad AI Sheet width guard).
        tapNav("brew")
        runQuickMockExtraction(durationSeconds: 1.5)
        let backAfterBrew = button("extraction_back_button")
        if backAfterBrew.exists && backAfterBrew.isHittable {
            backAfterBrew.tap()
        }

        tapNav("history")
        let filterEmptyToggle = button("history_filter_empty_toggle")
        XCTAssertTrue(waitForElement(filterEmptyToggle, timeout: 5), "Expected M5d history_filter_empty_toggle in History toolbar")
        XCTAssertGreaterThanOrEqual(filterEmptyToggle.frame.width, 47.5, "history_filter_empty_toggle width >= 48pt")
        XCTAssertGreaterThanOrEqual(filterEmptyToggle.frame.height, 47.5, "history_filter_empty_toggle height >= 48pt")
        tapFixedButton(filterEmptyToggle)
        tapFixedButton(filterEmptyToggle)

        // Verify the fresh normal-curve Mock extraction is NOT falsely badged as `[拨杆]` / `Lever`.
        let histSampleCount = staticText("history_sample_count_value")
        XCTAssertTrue(
            scrollInRightPaneToElement(histSampleCount, maxSwipes: 6) || scrollToElement(histSampleCount, maxSwipes: 6),
            "Expected history_sample_count_value for normal Mock extraction"
        )
        XCTAssertTrue(
            waitUntil(timeout: 5.0) { histSampleCount.label != "0" && histSampleCount.label != "…" },
            "Normal Mock extraction must have > 0 samples, got: \(histSampleCount.label)"
        )
        let falseLeverBadge = app.staticTexts.matching(
            NSPredicate(format: "label == '拨杆' OR label == 'Lever'")
        ).firstMatch
        XCTAssertFalse(
            falseLeverBadge.exists,
            "Normal curve extraction must NOT be falsely badged as [拨杆]/Lever"
        )

        // On iPad 11" landscape, open HOYI.AI with prefilled long deep-analysis prompt from History,
        // expand right sidebar, and assert zero horizontal stretch or right-edge clipping (aa41e1b regression).
        if isPadDevice {
            let deepAnalysisBtn = button("history_ai_deep_analysis_button")
            XCTAssertTrue(
                scrollInRightPaneToElement(deepAnalysisBtn, maxSwipes: 8) || scrollToElement(deepAnalysisBtn, maxSwipes: 8),
                "Expected history_ai_deep_analysis_button on iPad History detail"
            )
            tapFixedButton(deepAnalysisBtn)

            let workbenchRoot = anyEl("ai_workbench_root")
            XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from History")
            let contextSidebar = anyEl("ai_context_sidebar")
            let sidebarToggle = button("ai_sidebar_toggle")
            if !contextSidebar.exists && waitForElement(sidebarToggle, timeout: 3) {
                tapFixedButton(sidebarToggle)
            }
            XCTAssertTrue(waitForElement(contextSidebar, timeout: 4), "Expected expanded ai_context_sidebar on iPad")

            let overflowMenu = anyEl("ai_top_overflow_menu")
            XCTAssertTrue(waitForElement(overflowMenu, timeout: 4), "Expected ai_top_overflow_menu in top bar")

            let rootFrame = workbenchRoot.frame
            let sidebarFrame = contextSidebar.frame
            let overflowFrame = overflowMenu.frame
            let sendFrame = button("ai_composer_send_button").frame

            XCTAssertLessThanOrEqual(
                sidebarFrame.maxX,
                rootFrame.maxX + 1.0,
                "ai_context_sidebar must never clip past ai_workbench_root right edge (\(sidebarFrame) vs \(rootFrame))"
            )
            XCTAssertGreaterThanOrEqual(
                sidebarFrame.minX,
                rootFrame.minX - 1.0,
                "ai_context_sidebar must stay inside ai_workbench_root (\(sidebarFrame) vs \(rootFrame))"
            )
            XCTAssertLessThanOrEqual(
                overflowFrame.maxX,
                rootFrame.maxX + 1.0,
                "Top-right overflow menu must stay fully inside Sheet bounds (\(overflowFrame) vs \(rootFrame))"
            )
            XCTAssertGreaterThanOrEqual(
                overflowFrame.minX,
                rootFrame.minX - 1.0,
                "Top-right overflow menu minX must stay inside Sheet bounds"
            )
            XCTAssertLessThanOrEqual(
                sendFrame.maxX,
                rootFrame.maxX + 1.0,
                "Composer send button must stay inside Sheet bounds with prefilled long prompt"
            )
            attachQAScreenshot("\(deviceLandscapePrefix)_m5c_03_ai_sheet_prefilled_sidebar_bounds")
            closeAiWorkbenchSheet()
        }

        // 8. iPhone 18 Pro Max portrait & landscape safe-area verification on DeviceHub.
        if !isPadDevice {
            tapNav("scale")
            XCTAssertTrue(waitForElement(hubRoot, timeout: 5))
            let landWin = currentWindowFrame()
            XCTAssertLessThanOrEqual(hubRoot.frame.maxY, landWin.maxY + 1.0, "iPhone landscape DeviceHub must fit within safe bounds")

            setOrientation(.portrait)
            settle(0.3)
            let portWin = currentWindowFrame()
            let bottomScaleNav = button("nav_bottom_scale")
            XCTAssertTrue(waitForElement(bottomScaleNav, timeout: 5), "iPhone portrait must use bottom navigation bar")
            XCTAssertLessThanOrEqual(bottomScaleNav.frame.maxY, portWin.maxY + 0.5, "Bottom bar must respect Home Indicator safe area")
            XCTAssertTrue(waitForElement(coffeeItem, timeout: 5), "iPhone portrait DeviceHub must list Coffee item")
            XCTAssertGreaterThanOrEqual(coffeeItem.frame.minY, portWin.minY + 16, "DeviceHub content must clear Dynamic Island safe area")
            XCTAssertGreaterThanOrEqual(coffeeItem.frame.height, 47.5)
            XCTAssertTrue(scrollToElement(openMcpItem, maxSwipes: 5), "iPhone portrait DeviceHub must reach Open MCP item")
            XCTAssertLessThanOrEqual(openMcpItem.frame.maxY, bottomScaleNav.frame.minY + 2.0, "Open MCP row must not overlap bottom bar")
            attachQAScreenshot("iphone_portrait_m5c_device_hub")

            tapFixedButton(openMcpItem)
            let portraitToggle = resolveSwitch("open_mcp_enable_toggle")
            XCTAssertTrue(waitForElement(portraitToggle, timeout: 5), "iPhone portrait Open MCP subpage must push cleanly")
            XCTAssertGreaterThanOrEqual(portraitToggle.frame.minY, portWin.minY + 16, "Subpage toggle must clear Dynamic Island")
            let navBack = app.navigationBars.buttons.element(boundBy: 0)
            if navBack.exists && navBack.isHittable {
                navBack.tap()
            }

            setOrientation(.landscapeLeft)
            settle(0.3)
        }

        // 9. Cleanly turn OFF LAN mock servers so simulator clone sandbox stays neutral for subsequent tests.
        tapNav("scale")
        XCTAssertTrue(waitForElement(hubRoot, timeout: 5))
        if scrollInHubSidebarToElement(beanShelfItem) {
            tapFixedButton(beanShelfItem)
            let bsToggleOff = resolveSwitch("beanshelf_enable_toggle")
            if scrollInRightPaneUpFirstToElement(bsToggleOff, maxSwipes: 6) || bsToggleOff.exists {
                setSwitch(bsToggleOff, to: false)
            }
        }
        if scrollInHubSidebarToElement(openMcpItem) {
            tapFixedButton(openMcpItem)
            let mcpToggleOff = resolveSwitch("open_mcp_enable_toggle")
            if scrollInRightPaneUpFirstToElement(mcpToggleOff, maxSwipes: 8) || mcpToggleOff.exists {
                setSwitch(mcpToggleOff, to: false)
            }
        }
    }

    // MARK: - M5c Helpers

    private func assertZeroPrinterCopyOrButtonsOnScreen() {
        let forbidden = ["标签打印", "小票", "打印机", "Label Printer", "Receipt Printer", "Printer"]
        let pred = NSCompoundPredicate(
            orPredicateWithSubpredicates: forbidden.map {
                NSPredicate(format: "label CONTAINS[c] %@", $0)
            }
        )
        let textHit = app.staticTexts.matching(pred).firstMatch
        XCTAssertFalse(
            textHit.exists,
            "DeviceHub must contain ZERO printer copy (found: \(textHit.exists ? textHit.label : ""))"
        )
        let buttonHit = app.buttons.matching(pred).firstMatch
        XCTAssertFalse(
            buttonHit.exists,
            "DeviceHub must contain ZERO printer buttons (found: \(buttonHit.exists ? buttonHit.label : ""))"
        )
    }

    private func waitForSixDigitPin(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        waitUntil(timeout: timeout, pollInterval: 0.08) {
            element.exists && element.label.filter(\.isNumber).count == 6
        }
    }

    private func parsePortFromMcpConfigJSON(_ jsonString: String) -> Int? {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any],
              let openhoyi = servers["openhoyi"] as? [String: Any],
              let urlString = openhoyi["url"] as? String,
              let url = URL(string: urlString) else {
            return nil
        }
        return url.port
    }

    private final class LoopbackResponseBox: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    private func postLoopbackMcpTool(
        port: Int,
        token: String,
        toolName: String,
        arguments: [String: Any]
    ) throws -> (httpStatus: Int, isError: Bool, toolJSON: [String: Any]) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/mcp") else {
            throw NSError(domain: "M5cUITest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid loopback URL"])
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let rpcPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": Int.random(in: 1...999_999),
            "method": "tools/call",
            "params": [
                "name": toolName,
                "arguments": arguments,
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: rpcPayload, options: [])

        let box = LoopbackResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 12) == .timedOut {
            task.cancel()
            throw NSError(domain: "M5cUITest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Loopback MCP request timed out"])
        }
        if let err = box.error {
            throw err
        }
        let data = box.data ?? Data()
        let httpStatus = (box.response as? HTTPURLResponse)?.statusCode ?? -1
        let rpcObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let result = rpcObj["result"] as? [String: Any],
           let content = result["content"] as? [[String: Any]],
           let text = content.first?["text"] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            let isError = (result["isError"] as? Bool) ?? false
            return (httpStatus, isError, parsed)
        }
        return (httpStatus, true, rpcObj)
    }

    private func invokeLoopbackProposeCustomCurve(
        port: Int,
        token: String,
        curveName: String
    ) throws -> (proposalId: String, draftCurveId: String) {
        let docResp = try postLoopbackMcpTool(
            port: port,
            token: token,
            toolName: "get_curve_document",
            arguments: ["id": "factory-v3-001"]
        )
        XCTAssertEqual(docResp.httpStatus, 200, "get_curve_document over loopback MCP must return HTTP 200")
        XCTAssertFalse(docResp.isError, "get_curve_document must succeed: \(docResp.toolJSON)")

        var curveObj = try XCTUnwrap(
            docResp.toolJSON["copyTemplate"] as? [String: Any],
            "Expected copyTemplate from get_curve_document"
        )
        curveObj["name"] = curveName

        let propResp = try postLoopbackMcpTool(
            port: port,
            token: token,
            toolName: "propose_custom_curve",
            arguments: [
                "operation": "create",
                "curve": curveObj,
            ]
        )
        XCTAssertEqual(propResp.httpStatus, 200, "propose_custom_curve over loopback MCP must return HTTP 200")
        XCTAssertFalse(propResp.isError, "propose_custom_curve must succeed: \(propResp.toolJSON)")
        XCTAssertEqual(propResp.toolJSON["saved"] as? Bool, false, "propose_custom_curve must NEVER auto-save")

        let proposalId = try XCTUnwrap(propResp.toolJSON["proposalId"] as? String)
        let draftCurveId = try XCTUnwrap(propResp.toolJSON["draftCurveId"] as? String)
        return (proposalId, draftCurveId)
    }

    private func verifyLoopbackCurveExists(port: Int, token: String, curveId: String) throws -> Bool {
        let docResp = try postLoopbackMcpTool(
            port: port,
            token: token,
            toolName: "get_curve_document",
            arguments: ["id": curveId]
        )
        guard docResp.httpStatus == 200, !docResp.isError,
              (docResp.toolJSON["origin"] as? String) == "local",
              let document = docResp.toolJSON["document"] as? [String: Any],
              (document["id"] as? String) == curveId else {
            return false
        }
        return true
    }
}
