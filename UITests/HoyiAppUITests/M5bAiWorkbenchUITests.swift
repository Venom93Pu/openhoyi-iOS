import XCTest

@MainActor
final class M5bAiWorkbenchUITests: HoyiAppUITestBase {
    func testM5bFourProtocolMockAiWorkbenchProposalsDualOcrAndAutoShotReview() throws {
        setOrientation(.landscapeLeft)
        launchApp()
        settle(0.15)
        let landscapePrefix = deviceLandscapePrefix

        // 0. Settings 5-Category IA: Appearance language + Bar & Sound smoothing + HOYI.AI Advisor cockpit.
        openSettingsCategory("appearance")
        let langPickerInit = segmented("settings_language_picker")
        if scrollInSettingsDetailToElement(langPickerInit, maxSwipes: 8) {
            if !langPickerInit.buttons.element(boundBy: 0).isSelected {
                langPickerInit.buttons.element(boundBy: 0).tap()
            }
        }

        // Verify existing `#378` Chart Display control keeps 0 regression in Settings → Bar & Sound.
        openSettingsCategory("bar_sound")
        let smoothingToggle = resolveSwitch("settings_chart_smoothing_toggle")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(smoothingToggle, maxSwipes: 12),
            "Existing settings_chart_smoothing_toggle must keep 0 regression"
        )

        // Verify unified 3-card `AiSettingsSectionCard` inside Settings → HOYI.AI Advisor.
        openSettingsCategory("ai")
        let aiSettingsOpenBtn = button("settings_ai_open_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(aiSettingsOpenBtn, maxSwipes: 6),
            "Expected settings_ai_open_button in Settings → HOYI.AI Advisor"
        )
        XCTAssertTrue(
            anyEl("settings_ai_section").exists,
            "Expected settings_ai_section header"
        )
        XCTAssertTrue(
            anyEl("settings_ai_vision_badge").exists,
            "Expected settings_ai_vision_badge in Settings → HOYI.AI Advisor"
        )
        XCTAssertGreaterThanOrEqual(aiSettingsOpenBtn.frame.height, 47.5, "Settings AI open button must be >= 48pt")

        // Verify persisted reasoning effort segmented control (`PreferenceGroup.aiReasoning`).
        let settingsReasoningPicker = segmented("settings_ai_reasoning_picker")
        if scrollInSettingsDetailToElement(settingsReasoningPicker, maxSwipes: 4, upFirst: true) || settingsReasoningPicker.exists {
            settingsReasoningPicker.buttons.element(boundBy: 2).tap()
            XCTAssertTrue(settingsReasoningPicker.buttons.element(boundBy: 2).isSelected, "Reasoning effort 'Max' must select")
            settingsReasoningPicker.buttons.element(boundBy: 1).tap()
            XCTAssertTrue(settingsReasoningPicker.buttons.element(boundBy: 1).isSelected, "Reasoning effort 'High' must restore")
        }

        // Open Usage directly from Settings (`initialSection == .usage`).
        let aiSettingsUsageBtn = button("settings_ai_usage_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(aiSettingsUsageBtn, maxSwipes: 4),
            "Expected settings_ai_usage_button"
        )
        tapFixedButton(aiSettingsUsageBtn)
        let workbenchRoot = anyEl("ai_workbench_root")
        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from Settings Usage")
        let usageRoot = anyEl("ai_usage_sheet_root")
        XCTAssertTrue(waitForElement(usageRoot, timeout: 5), "Expected auto-presented ai_usage_sheet_root")
        let usageClose = button("ai_usage_close_button")
        XCTAssertTrue(waitForElement(usageClose, timeout: 4))
        usageClose.tap()
        closeAiWorkbenchSheet()

        // Open Provider Manager directly from Settings (`initialSection == .providerManager`)
        // and switch through ALL 4 demo Provider Profiles (OpenAI compat + Test Connection -> Claude -> Gemini -> DeepSeek V4 Pro).
        let aiSettingsProvidersBtn = button("settings_ai_providers_button")
        XCTAssertTrue(
            scrollInSettingsDetailToElement(aiSettingsProvidersBtn, maxSwipes: 4),
            "Expected settings_ai_providers_button"
        )
        tapFixedButton(aiSettingsProvidersBtn)
        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from Settings Providers")
        let providerManagerRoot = anyEl("ai_provider_manager_root")
        XCTAssertTrue(waitForElement(providerManagerRoot, timeout: 5), "Expected auto-presented ai_provider_manager_root")

        // OpenAI Compatible + offline Test Connection.
        let selectOpenAI = button("ai_provider_select_mock-openai-compat")
        XCTAssertTrue(scrollCenterToElement(selectOpenAI, maxSwipes: 8), "Expected OpenAI Compatible demo profile")
        selectOpenAI.tap()
        let testOpenAI = button("ai_provider_test_mock-openai-compat")
        XCTAssertTrue(scrollCenterToElement(testOpenAI, maxSwipes: 4), "Expected Test Connection button on OpenAI demo")
        testOpenAI.tap()
        XCTAssertTrue(
            waitForElement(anyEl("ai_provider_test_result_mock-openai-compat"), timeout: 4),
            "Expected instant offline test-connection result for OpenAI Compatible demo"
        )

        // Claude Native.
        let selectClaude = button("ai_provider_select_mock-claude-native")
        XCTAssertTrue(scrollCenterToElement(selectClaude, maxSwipes: 8), "Expected Claude Native demo profile")
        selectClaude.tap()

        // Gemini Native.
        let selectGemini = button("ai_provider_select_mock-gemini-native")
        XCTAssertTrue(scrollCenterToElement(selectGemini, maxSwipes: 8), "Expected Gemini Native demo profile")
        selectGemini.tap()

        // Scroll UP back to DeepSeek Official and switch to DeepSeek V4 Pro (non-vision, cloud OCR track).
        let selectDeepSeek = button("ai_provider_select_mock-deepseek-flash")
        XCTAssertTrue(scrollCenterUpFirstToElement(selectDeepSeek, maxSwipes: 10), "Expected DeepSeek Official demo profile")
        selectDeepSeek.tap()
        let v4ProModelBtn = button("ai_deepseek_model_deepseek-v4-pro")
        XCTAssertTrue(scrollCenterUpFirstToElement(v4ProModelBtn, maxSwipes: 4), "Expected DeepSeek V4 Pro model toggle")
        v4ProModelBtn.tap()
        attachQAScreenshot("\(landscapePrefix)_m5b_01_provider_manager_four_protocols")

        let providerManagerClose = button("ai_provider_manager_close")
        XCTAssertTrue(waitForElement(providerManagerClose, timeout: 4))
        providerManagerClose.tap()
        closeAiWorkbenchSheet()

        // 1. Run a quick Mock extraction to persist a fresh confirmed ENDED shot + automatic 3-line review.
        tapNav("brew")
        runQuickMockExtraction(durationSeconds: 1.5)
        let backFromExt = button("extraction_back_button")
        if backFromExt.exists && backFromExt.isHittable {
            backFromExt.tap()
        }

        // 2. Open HOYI.AI from HomeView (`home_open_ai_button`), verify Mock pill, >=48pt targets & iPad dual-pane sidebar.
        let homeAiBtn = button("home_open_ai_button")
        XCTAssertTrue(waitForElement(homeAiBtn, timeout: 5), "Expected home_open_ai_button on HomeView")
        let homeAiFrame = homeAiBtn.frame
        XCTAssertGreaterThanOrEqual(homeAiFrame.width, 47.5)
        XCTAssertGreaterThanOrEqual(homeAiFrame.height, 47.5)
        tapFixedButton(homeAiBtn)

        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from HomeView")
        let mockPill = anyEl("ai_mock_demo_pill")
        XCTAssertTrue(waitForElement(mockPill, timeout: 4), "Expected MOCK · 离线演示 pill in Mock mode")
        let switcherBtn = button("ai_provider_model_switcher")
        let reasoningBtn = button("ai_reasoning_switcher")
        let attachBtn = button("ai_composer_attach_button")
        let sendBtn = button("ai_composer_send_button")
        XCTAssertTrue(waitForElement(switcherBtn, timeout: 4), "Expected ai_provider_model_switcher")
        XCTAssertTrue(waitForElement(reasoningBtn, timeout: 4), "Expected ai_reasoning_switcher")
        XCTAssertTrue(waitForElement(attachBtn, timeout: 4), "Expected ai_composer_attach_button")
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4), "Expected ai_composer_send_button")
        XCTAssertGreaterThanOrEqual(switcherBtn.frame.height, 47.5)
        XCTAssertGreaterThanOrEqual(attachBtn.frame.height, 47.5)
        XCTAssertGreaterThanOrEqual(sendBtn.frame.height, 47.5)
        XCTAssertTrue(
            switcherBtn.label.contains("V4 Pro"),
            "Expected switcher label to show active DeepSeek V4 Pro, got: \(switcherBtn.label)"
        )

        // On iPad wide-landscape, verify collapsible 288pt dual-pane context sidebar & capability matrix.
        if isPadDevice {
            let sidebarToggle = button("ai_sidebar_toggle")
            let contextSidebar = anyEl("ai_context_sidebar")
            if !contextSidebar.exists && waitForElement(sidebarToggle, timeout: 3) {
                sidebarToggle.tap()
            }
            XCTAssertTrue(waitForElement(contextSidebar, timeout: 4), "Expected iPad dual-pane ai_context_sidebar")
            XCTAssertTrue(
                anyEl("ai_sidebar_capabilities_card").exists,
                "Expected capability matrix card in sidebar"
            )
            XCTAssertTrue(
                anyEl("ai_sidebar_context_budget_card").exists,
                "Expected 200k compaction budget card in sidebar"
            )
            attachQAScreenshot("\(landscapePrefix)_m5b_02_ai_workbench_dual_pane_v4pro")
            if sidebarToggle.exists && sidebarToggle.isHittable {
                sidebarToggle.tap()
            }
        } else {
            attachQAScreenshot("\(landscapePrefix)_m5b_02_ai_workbench_home")
        }

        // 2a. Verify non-vision DeepSeek V4 Pro guard (no silent fallback) + DeepSeek Paid OCR strip in ONE `+` menu pass.
        let screenshotChip = button("ai_template_chip_transcribe_screenshot")
        if scrollHorizontalChipIfNeeded(screenshotChip) {
            screenshotChip.tap()
            let visionBlockNotice = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS '纯文本' OR label CONTAINS '不支持' OR label CONTAINS 'text-only'")
            ).firstMatch
            XCTAssertTrue(waitForElement(visionBlockNotice, timeout: 3), "Expected pure-text vision guard notice under V4 Pro")
            XCTAssertTrue(switcherBtn.label.contains("V4 Pro"), "Vision guard must NOT silently fall back to DeepSeek Flash")
        }

        attachBtn.tap()
        let disabledCameraItem = button("ai_attach_camera_button")
        XCTAssertTrue(waitForElement(disabledCameraItem, timeout: 4), "Expected camera item in + popover")
        XCTAssertFalse(disabledCameraItem.isEnabled, "Camera item MUST be disabled under non-vision DeepSeek V4 Pro")
        let disabledPhotoItem = button("ai_attach_photo_library_button")
        XCTAssertTrue(waitForElement(disabledPhotoItem, timeout: 3), "Expected photo library item in + popover")
        XCTAssertFalse(disabledPhotoItem.isEnabled, "Photo Library item MUST be disabled under non-vision DeepSeek V4 Pro")

        let samplePdfItem = button("ai_attach_mock_sample_pdf_button")
        XCTAssertTrue(waitForElement(samplePdfItem, timeout: 4), "Expected Mock sample PDF item in + popover")
        tapFixedButton(samplePdfItem)

        // Verify DeepSeek paid OCR confirmation strip (`待确认文字提取`) & zero internal enum strings.
        let ocrStrip = anyEl("ai_ocr_confirm_strip")
        XCTAssertTrue(waitForElement(ocrStrip, timeout: 4), "Expected ai_ocr_confirm_strip for DeepSeek paid OCR")
        let ocrConfirmBtn = button("ai_ocr_confirm_button")
        let ocrLocalFallbackBtn = button("ai_ocr_local_fallback_button")
        XCTAssertTrue(waitForElement(ocrConfirmBtn, timeout: 3), "Expected DeepSeek paid OCR confirm button")
        XCTAssertTrue(ocrLocalFallbackBtn.exists, "Expected free offline fallback button on DeepSeek OCR strip")
        assertZeroInternalAiEnumStringsOnScreen()
        attachQAScreenshot("\(landscapePrefix)_m5b_03_deepseek_ocr_confirm_strip")

        ocrConfirmBtn.tap()
        let extractedPaidText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '已提取' OR label CONTAINS 'Extracted'")
        ).firstMatch
        XCTAssertTrue(waitForElement(extractedPaidText, timeout: 4), "Expected natural-language extracted banner after OCR confirmation")
        assertZeroInternalAiEnumStringsOnScreen()
        removeAllDraftAttachmentsIfPresent()

        // 3. Switch via top bar `ai_provider_model_switcher` to Claude Native -> verify free local offline document extraction.
        switcherBtn.tap()
        let claudeMenuItem = button("ai_switcher_profile_mock-claude-native")
        XCTAssertTrue(waitForElement(claudeMenuItem, timeout: 4), "Expected Claude profile in top switcher popover")
        if !claudeMenuItem.isHittable {
            let popover = anyEl("ai_provider_switcher_popover")
            if popover.exists {
                popover.swipeUp()
            }
        }
        tapFixedButton(claudeMenuItem)
        XCTAssertTrue(
            waitUntil(timeout: 3.0) { switcherBtn.label.contains("Claude") },
            "Expected top bar switcher to reflect Claude Native, got: \(switcherBtn.label)"
        )

        attachBtn.tap()
        XCTAssertTrue(waitForElement(samplePdfItem, timeout: 4))
        tapFixedButton(samplePdfItem)
        XCTAssertTrue(waitForElement(ocrStrip, timeout: 4), "Expected local offline extraction status strip for Claude")
        let localExtractedText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '本机已提取' OR label CONTAINS 'offline on device'")
        ).firstMatch
        XCTAssertTrue(waitForElement(localExtractedText, timeout: 4), "Expected free offline extraction confirmation under non-DeepSeek provider")
        XCTAssertFalse(ocrConfirmBtn.exists, "Non-DeepSeek local offline extraction must NOT show paid DeepSeek confirm button")
        assertZeroInternalAiEnumStringsOnScreen()
        removeAllDraftAttachmentsIfPresent()

        // Switch back to DeepSeek Flash via top switcher popover before running 4-domain proposals.
        switcherBtn.tap()
        let flashMenuItem = button("ai_switcher_deepseek_deepseek-flash")
        XCTAssertTrue(waitForElement(flashMenuItem, timeout: 4), "Expected DeepSeek Flash option in top switcher popover")
        tapFixedButton(flashMenuItem)
        settle(0.1)

        // 4. Trigger & Manually Save Proposals 1-3 (Custom Curve, Bean Entry, Curve Sequence) into `mock-sandbox/`.
        // 4a. Custom Curve Proposal -> Native CustomCurveEditorView -> Manual Save.
        sendAiComposerMessage("Draft a new espresso curve")
        let curveOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_curve_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(curveOpenBtn, maxSwipes: 6), "Expected curve proposal open-in-editor CTA")
        let noDirectWriteHint = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '不直写' OR label CONTAINS 'No direct write'")
        ).firstMatch
        XCTAssertTrue(noDirectWriteHint.exists, "Proposal card must explicitly state zero direct write")
        attachQAScreenshot("\(landscapePrefix)_m5b_04_curve_proposal_card")

        tapFixedButton(curveOpenBtn)
        XCTAssertTrue(
            waitForElement(anyEl("custom_curve_ai_draft_banner"), timeout: 5),
            "Expected AI draft banner in CustomCurveEditorView"
        )
        let saveCurveBtn = button("custom_curve_save_button")
        XCTAssertTrue(scrollCenterToElement(saveCurveBtn, maxSwipes: 10), "Expected manual Save button in CustomCurveEditorView")
        saveCurveBtn.tap()
        _ = waitUntilElementGone(saveCurveBtn, timeout: 5)
        XCTAssertTrue(waitUntilElementGone(curveOpenBtn, timeout: 6), "Curve proposal open CTA should transition to Saved badge after manual Save")

        // 4b. Bean Entry Proposal -> Native AddBeanBatchSheet -> Manual Save.
        sendAiComposerMessage("Add a washed Ethiopia bean")
        let beanOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_action_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(beanOpenBtn, maxSwipes: 6), "Expected bean proposal open-in-editor CTA")
        tapFixedButton(beanOpenBtn)
        XCTAssertTrue(
            waitForElement(anyEl("beans_ai_draft_banner"), timeout: 5),
            "Expected AI draft banner in AddBeanBatchSheet"
        )
        let saveBeanBtn = button("beans_batch_save_button")
        XCTAssertTrue(waitForElement(saveBeanBtn, timeout: 4), "Expected manual Save button in AddBeanBatchSheet")
        saveBeanBtn.tap()
        _ = waitUntilElementGone(saveBeanBtn, timeout: 5)
        XCTAssertTrue(waitUntilElementGone(beanOpenBtn, timeout: 6), "Bean proposal open CTA should transition to Saved badge after manual Save")

        // 4c. Curve Sequence Proposal -> Native CurveSequenceEditorView -> Manual Save.
        sendAiComposerMessage("Design a pour over sequence")
        let seqOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_action_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(seqOpenBtn, maxSwipes: 6), "Expected sequence proposal open-in-editor CTA")
        tapFixedButton(seqOpenBtn)
        XCTAssertTrue(
            waitForElement(anyEl("sequence_ai_draft_banner"), timeout: 5),
            "Expected AI draft banner in CurveSequenceEditorView"
        )
        let saveSeqBtn = button("sequence_save_button")
        XCTAssertTrue(scrollCenterToElement(saveSeqBtn, maxSwipes: 10), "Expected manual Save button in CurveSequenceEditorView")
        saveSeqBtn.tap()
        _ = waitUntilElementGone(saveSeqBtn, timeout: 5)
        XCTAssertTrue(waitUntilElementGone(seqOpenBtn, timeout: 6), "Sequence proposal open CTA should transition to Saved badge after manual Save")

        // Verify iPhone 18 Pro Max portrait safe-area ergonomics inside HOYI.AI Sheet.
        if !isPadDevice {
            setOrientation(.portrait)
            settle(0.25)
            let winFrame = currentWindowFrame()
            XCTAssertTrue(workbenchRoot.exists, "ai_workbench_root must survive portrait rotation")
            let closeBtn = button("ai_workbench_close")
            XCTAssertTrue(waitForElement(closeBtn, timeout: 4))
            let closeFrame = closeBtn.frame
            XCTAssertGreaterThanOrEqual(closeFrame.minY, winFrame.minY + 16, "Close button must clear Dynamic Island safe area")
            XCTAssertGreaterThanOrEqual(closeFrame.height, 47.5)
            XCTAssertLessThanOrEqual(sendBtn.frame.maxY, winFrame.maxY + 0.5, "Composer send button must stay within Home Indicator safe area")
            attachQAScreenshot("iphone_portrait_m5b_workbench")
            setOrientation(.landscapeLeft)
            settle(0.25)
        }

        closeAiWorkbenchSheet()

        // 5. History 3-line automatic shot review card + exact `shotId` deep analysis + Proposal 4 (Brew Review manual save).
        tapNav("history")
        let historyReviewCard = anyEl("history_ai_review_card")
        XCTAssertTrue(
            scrollInRightPaneToElement(historyReviewCard, maxSwipes: 8) || scrollToElement(historyReviewCard, maxSwipes: 8),
            "Expected inline 3-line AiAutoShotReviewCardView in History detail"
        )
        let highlightLabel = app.staticTexts.matching(
            NSPredicate(format: "label == '亮点' OR label == 'Highlight'")
        ).firstMatch
        let deviationLabel = app.staticTexts.matching(
            NSPredicate(format: "label == '偏差' OR label == 'Deviation'")
        ).firstMatch
        let nextCupLabel = app.staticTexts.matching(
            NSPredicate(format: "label == '下一杯建议' OR label == 'Next Cup'")
        ).firstMatch
        XCTAssertTrue(waitForElement(highlightLabel, timeout: 5), "Expected 3-line review Highlight badge on latest Mock shot")
        XCTAssertTrue(deviationLabel.exists, "Expected 3-line review Deviation badge")
        XCTAssertTrue(nextCupLabel.exists, "Expected 3-line review Next Cup badge")
        assertZeroInternalAiEnumStringsOnScreen()
        attachQAScreenshot("\(landscapePrefix)_m5b_05_history_three_line_review")

        // Tap "AI 深入分析本杯" -> verify workbench opens scoped to exact `shotId`.
        let deepAnalysisBtn = button("history_ai_deep_analysis_button")
        XCTAssertTrue(
            scrollInRightPaneToElement(deepAnalysisBtn, maxSwipes: 4) || scrollToElement(deepAnalysisBtn, maxSwipes: 4),
            "Expected history_ai_deep_analysis_button"
        )
        XCTAssertGreaterThanOrEqual(deepAnalysisBtn.frame.height, 47.5)
        tapFixedButton(deepAnalysisBtn)

        XCTAssertTrue(waitForElement(workbenchRoot, timeout: 6), "Expected ai_workbench_root from History deep analysis")
        let scopedBanner = anyEl("ai_scoped_shot_context_banner")
        XCTAssertTrue(waitForElement(scopedBanner, timeout: 4), "Expected exact shotId scoped context banner")
        let scopedShotId = (scopedBanner.value as? String) ?? ""
        XCTAssertFalse(scopedShotId.isEmpty, "Scoped shot context banner must carry exact non-empty shotId")

        // Send prefilled deep-analysis prompt first, then trigger Proposal 4 (Brew Review) on this exact fresh shot.
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4) && sendBtn.isEnabled, "Prefilled deep-analysis prompt should enable send button")
        sendBtn.tap()
        settle(0.15)

        sendAiComposerMessage("Write a brew review")
        let reviewOpenBtn = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ai_action_proposal_open_'")
        ).firstMatch
        XCTAssertTrue(scrollTranscriptToElement(reviewOpenBtn, maxSwipes: 6), "Expected brew review proposal open CTA")
        tapFixedButton(reviewOpenBtn)
        let saveReviewBtn = button("ai_review_draft_save_button")
        XCTAssertTrue(scrollCenterToElement(saveReviewBtn, maxSwipes: 8), "Expected manual Save button in BrewReviewDraftSheet")
        saveReviewBtn.tap()
        _ = waitUntilElementGone(saveReviewBtn, timeout: 5)
        XCTAssertTrue(waitUntilElementGone(reviewOpenBtn, timeout: 6), "Brew review proposal open CTA should transition to Saved badge after manual Save")

        closeAiWorkbenchSheet()
    }

    // MARK: - M5b Helpers

    private func sendAiComposerMessage(_ text: String) {
        let input = textView("ai_composer_input")
        XCTAssertTrue(waitForElement(input, timeout: 5), "Expected ai_composer_input text view")
        input.tap()
        input.typeText(text)
        let sendBtn = button("ai_composer_send_button")
        XCTAssertTrue(waitForElement(sendBtn, timeout: 4), "Expected ai_composer_send_button")
        if !sendBtn.isHittable {
            dismissKeyboardIfPresent()
        }
        tapFixedButton(sendBtn)
        settle(0.15)
        dismissKeyboardIfPresent()
    }

    private func scrollTranscriptToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        let winFrame = currentWindowFrame()
        if viewportPosition(of: element, in: winFrame) == .hittable {
            return true
        }
        let list = app.scrollViews.matching(identifier: "ai_transcript_list").firstMatch
        let container: XCUIElement = list.exists ? list : app.windows.firstMatch
        let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        for _ in 0..<maxSwipes {
            fastDrag(from: start, to: end)
            if viewportPosition(of: element, in: winFrame) == .hittable {
                return true
            }
        }
        // If element already exists near the bottom of the transcript, avoid swiping upward out of LazyVStack.
        if element.exists {
            return true
        }
        for _ in 0..<maxSwipes {
            fastDrag(from: end, to: start, hold: 0.06)
            if viewportPosition(of: element, in: winFrame) == .hittable {
                return true
            }
        }
        return element.exists
    }

    private func scrollHorizontalChipIfNeeded(_ element: XCUIElement) -> Bool {
        let winFrame = currentWindowFrame()
        if viewportPosition(of: element, in: winFrame) == .hittable {
            return true
        }
        let win = app.windows.firstMatch
        let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.82))
        let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.82))
        for _ in 0..<4 {
            if viewportPosition(of: element, in: winFrame) == .hittable {
                return true
            }
            fastDrag(from: start, to: end)
        }
        return viewportPosition(of: element, in: winFrame) == .hittable
    }

    private func removeAllDraftAttachmentsIfPresent() {
        for _ in 0..<3 {
            let removeBtn = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'ai_attachment_remove_'")
            ).firstMatch
            guard removeBtn.exists && removeBtn.isHittable else { break }
            removeBtn.tap()
        }
    }
}
