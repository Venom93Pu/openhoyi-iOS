import XCTest

@MainActor
class HoyiAppUITestBase: XCTestCase {
    var app: XCUIApplication!
    var cachedWindowFrame: CGRect?

    override func setUp() async throws {
        continueAfterFailure = false
        cachedWindowFrame = nil
        app = XCUIApplication()
        ensureDisableAnimationsLaunchArg(on: app)
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    func ensureDisableAnimationsLaunchArg(on application: XCUIApplication) {
        if !application.launchArguments.contains("-UITEST_DISABLE_ANIMATIONS") {
            application.launchArguments.append("-UITEST_DISABLE_ANIMATIONS")
        }
    }

    func launchApp() {
        cachedWindowFrame = nil
        ensureDisableAnimationsLaunchArg(on: app)
        app.launch()
    }

    func setOrientation(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        cachedWindowFrame = nil
    }

    func currentWindowFrame() -> CGRect {
        if let cached = cachedWindowFrame, cached.width > 1, cached.height > 1 {
            return cached
        }
        let frame = app.windows.firstMatch.frame
        if frame.width > 1, frame.height > 1 {
            cachedWindowFrame = frame
        }
        return frame
    }

    // MARK: - Short-Circuiting `.firstMatch` Element Lookups
    // Avoids scanning all 6 keep-alive tabs and 100 factory curve rows on every query (~4x-8x faster AX snapshots).

    func button(_ id: String) -> XCUIElement {
        app.buttons.matching(identifier: id).firstMatch
    }

    func anyEl(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func switchEl(_ id: String) -> XCUIElement {
        app.switches.matching(identifier: id).firstMatch
    }

    func segmented(_ id: String) -> XCUIElement {
        app.segmentedControls.matching(identifier: id).firstMatch
    }

    func textView(_ id: String) -> XCUIElement {
        app.textViews.matching(identifier: id).firstMatch
    }

    func textField(_ id: String) -> XCUIElement {
        app.textFields.matching(identifier: id).firstMatch
    }

    func staticText(_ id: String) -> XCUIElement {
        app.staticTexts.matching(identifier: id).firstMatch
    }

    func slider(_ id: String) -> XCUIElement {
        app.sliders.matching(identifier: id).firstMatch
    }

    func resolveSwitch(_ id: String) -> XCUIElement {
        let direct = switchEl(id)
        if direct.exists {
            return direct
        }
        let nested = anyEl(id).switches.firstMatch
        return nested.exists ? nested : direct
    }

    func resolveTextField(_ id: String) -> XCUIElement {
        let direct = textField(id)
        if direct.exists {
            return direct
        }
        let nested = anyEl(id).textFields.firstMatch
        return nested.exists ? nested : direct
    }

    // MARK: - Fast Reactive Waits & Screenshots

    func settle(_ seconds: TimeInterval = 0.25) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func attachQAScreenshot(_ name: String) {
        settle(0.1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Immediate-first existence check avoiding XCTest's built-in 1.0s initial poll delay
    /// inside `XCUIElement.waitForExistence(timeout:)`.
    @discardableResult
    func waitForElement(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        if element.exists {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            if element.exists {
                return true
            }
        }
        return element.exists
    }

    @discardableResult
    func waitUntilElementGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        if !element.exists {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            if !element.exists {
                return true
            }
        }
        return !element.exists
    }

    /// Fast 60ms reactive predicate wait, avoiding `waitForExpectations` 1.0s poll tick.
    @discardableResult
    func waitUntil(
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.06,
        condition: () -> Bool
    ) -> Bool {
        if condition() {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(pollInterval))
            if condition() {
                return true
            }
        }
        return condition()
    }

    // MARK: - Device Geometry & Naming

    var isPadDevice: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    var deviceLandscapePrefix: String {
        if !isPadDevice { return "iphone_landscape" }
        let frame = currentWindowFrame()
        return max(frame.width, frame.height) > 1250 ? "ipad" : "ipad11"
    }

    var isIPad11Device: Bool {
        isPadDevice && deviceLandscapePrefix == "ipad11"
    }

    var devicePortraitPrefix: String {
        isPadDevice ? "ipad11_portrait" : "iphone_portrait"
    }

    // MARK: - Directional Viewport Scrolling & Tapping

    enum ViewportPosition {
        case hittable
        case above
        case below
        case offscreenOrNotHittable
        case missing
    }

    /// Fast zero-momentum drag: `withVelocity: .fast` + `thenHoldForDuration` keeps drags
    /// snappy while stopping scroll momentum before touch-up (extra hold on downward drags
    /// prevents triggering iOS sheet interactive pull-to-dismiss).
    func fastDrag(from start: XCUICoordinate, to end: XCUICoordinate, hold: TimeInterval = 0.03) {
        start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: hold)
    }

    /// Controlled medium-velocity drag with end-hold (minimal momentum fling) used when fine-homing
    /// after an overshoot so 440pt short landscape viewports land on target without ping-ponging.
    func fineDrag(from start: XCUICoordinate, to end: XCUICoordinate, hold: TimeInterval = 0.08) {
        start.press(forDuration: 0.01, thenDragTo: end, withVelocity: XCUIGestureVelocity(360), thenHoldForDuration: hold)
    }

    func viewportPositionAndFrame(of element: XCUIElement, in winFrame: CGRect) -> (ViewportPosition, CGRect?) {
        guard element.exists else { return (.missing, nil) }
        let f = element.frame
        guard f.width > 1, f.height > 1 else { return (.offscreenOrNotHittable, f) }
        let safeRect = CGRect(
            x: winFrame.minX + 2,
            y: winFrame.minY + 4,
            width: max(1, winFrame.width - 4),
            height: max(1, winFrame.height - 8)
        )
        // Tall container/card (e.g. comparison_5_metrics_container or Bento card on 440pt iPhone landscape):
        // once a meaningful vertical slice is visible on screen, stop scrolling immediately instead of flip-flopping.
        if f.height > safeRect.height * 0.65 {
            let visible = f.intersection(safeRect)
            if !visible.isNull
                && visible.height >= min(f.height * 0.35, 120)
                && visible.width >= min(f.width * 0.5, 80)
            {
                return (.hittable, f)
            }
            return (f.midY < safeRect.midY ? .above : .below, f)
        }
        if f.maxY <= safeRect.minY + 8 || f.minY < safeRect.minY - 2 { return (.above, f) }
        if f.minY >= safeRect.maxY - 8 || f.maxY > safeRect.maxY + 2 { return (.below, f) }
        if f.minX < safeRect.minX || f.maxX > safeRect.maxX {
            return (.offscreenOrNotHittable, f)
        }
        // Only query `isHittable` once frame is verified inside viewport so XCTest never aborts
        // with "Activation point invalid" on off-screen ScrollView children.
        return (element.isHittable ? .hittable : .offscreenOrNotHittable, f)
    }

    func viewportPosition(of element: XCUIElement, in winFrame: CGRect) -> ViewportPosition {
        viewportPositionAndFrame(of: element, in: winFrame).0
    }

    func isSafelyHittableInViewport(_ element: XCUIElement, windowFrame: CGRect? = nil) -> Bool {
        let winFrame = windowFrame ?? currentWindowFrame()
        return viewportPosition(of: element, in: winFrame) == .hittable
    }

    func tapNav(_ destination: String) {
        let rail = button("nav_rail_\(destination)")
        let bottom = button("nav_bottom_\(destination)")
        // Combined poll checks both rail and bottom bar simultaneously so portrait navigation
        // never wastes 1.5s waiting for a nonexistent rail button.
        let found = waitUntil(timeout: 4.0) { rail.exists || bottom.exists }
        XCTAssertTrue(found, "Missing nav button for \(destination)")
        if rail.exists {
            var hittable = rail.isHittable
            if !hittable {
                let railScroll = app.scrollViews.matching(identifier: "nav_rail_scroll").firstMatch
                if railScroll.exists {
                    for _ in 0..<3 where !hittable {
                        railScroll.swipeUp()
                        hittable = rail.isHittable
                    }
                    for _ in 0..<3 where !hittable {
                        railScroll.swipeDown()
                        hittable = rail.isHittable
                    }
                }
            }
            XCTAssertTrue(hittable, "Rail nav button for \(destination) should be hittable after scrolling")
            rail.tap()
            return
        }
        bottom.tap()
    }

    func scrollAxisToElement(
        _ element: XCUIElement,
        in container: XCUIElement,
        windowFrame: CGRect,
        xNormalized: CGFloat,
        topY: CGFloat? = nil,
        bottomY: CGFloat? = nil,
        upFirstWhenMissing: Bool = false,
        maxSwipes: Int = 6
    ) -> Bool {
        var (pos, initialFrame) = viewportPositionAndFrame(of: element, in: windowFrame)
        if pos == .hittable {
            return true
        }
        // Short landscape screens (440pt iPhone) need a slightly wider drag band to cover >=240pt/drag,
        // while tall screens (834-956pt) use a moderate band so they never overshoot.
        let isShortViewport = windowFrame.height <= 480
        let effTopY = topY ?? (isShortViewport ? 0.22 : 0.28)
        let effBottomY = bottomY ?? (isShortViewport ? 0.78 : 0.72)

        let topPt = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: effTopY))
        let bottomPt = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: effBottomY))
        // Safe mid-sheet drag bounds for scrolling UP (finger moves downward) so we never
        // grab the modal sheet header or trigger iOS interactive pull-to-dismiss on iPhone.
        let safeDownStart = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: max(effTopY, 0.34)))
        let safeDownEnd = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: min(effBottomY, 0.70)))
        // Half-step fine-homing bounds after an overshoot flip so we never ping-pong past a target.
        let fineTopPt = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: 0.35))
        let fineBottomPt = container.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: 0.65))

        let firstScrollUp: Bool
        switch pos {
        case .above: firstScrollUp = true
        case .below: firstScrollUp = false
        default: firstScrollUp = upFirstWhenMissing
        }

        let safeRect = CGRect(
            x: windowFrame.minX + 2,
            y: windowFrame.minY + 4,
            width: max(1, windowFrame.width - 4),
            height: max(1, windowFrame.height - 8)
        )

        // Phase 1: move in the known or primary direction, homing immediately on overshoot,
        // lazy-disappear, or scroll-boundary stall (using single frame read per iteration).
        var scrollingUp = firstScrollUp
        var flippedOnce = false
        var wasSeen = (pos != .missing)
        var lastFrame: CGRect? = initialFrame

        for _ in 0..<(maxSwipes + 2) {
            if scrollingUp {
                if flippedOnce {
                    fineDrag(from: fineTopPt, to: fineBottomPt)
                } else {
                    fastDrag(from: safeDownStart, to: safeDownEnd, hold: 0.06)
                }
            } else {
                if flippedOnce {
                    fineDrag(from: fineBottomPt, to: fineTopPt)
                } else {
                    fastDrag(from: bottomPt, to: topPt, hold: 0.03)
                }
            }
            let (nextPos, curFrame) = viewportPositionAndFrame(of: element, in: windowFrame)
            pos = nextPos
            if pos == .hittable {
                return true
            }
            if let curFrame, pos != .missing {
                if let prev = lastFrame, abs(curFrame.minY - prev.minY) < 2.0 {
                    // ScrollView hit its top or bottom boundary and cannot move further this way.
                    let visible = curFrame.intersection(safeRect)
                    let nonInteractive = (element.elementType == .other || element.elementType == .staticText)
                    if !visible.isNull && visible.height >= 16 && (nonInteractive || element.isHittable) {
                        return true
                    }
                    if !flippedOnce {
                        scrollingUp.toggle()
                        flippedOnce = true
                        lastFrame = curFrame
                        continue
                    } else {
                        break
                    }
                }
                wasSeen = true
                lastFrame = curFrame
            } else if wasSeen && !flippedOnce {
                // Element existed before the drag and scrolled out of LazyVStack -> reverse immediately!
                scrollingUp.toggle()
                flippedOnce = true
                lastFrame = nil
                continue
            }
            if pos == .above && !scrollingUp {
                scrollingUp = true
                flippedOnce = true
            } else if pos == .below && scrollingUp {
                scrollingUp = false
                flippedOnce = true
            }
        }
        // Phase 2: only if element was never seen (lazy off-screen) and we haven't tried the opposite direction.
        if !flippedOnce && pos == .missing {
            let oppositeUp = !firstScrollUp
            for _ in 0..<maxSwipes {
                if oppositeUp {
                    fastDrag(from: safeDownStart, to: safeDownEnd, hold: 0.06)
                } else {
                    fastDrag(from: bottomPt, to: topPt, hold: 0.03)
                }
                pos = viewportPosition(of: element, in: windowFrame)
                if pos == .hittable {
                    return true
                }
                if (oppositeUp && pos == .below) || (!oppositeUp && pos == .above) {
                    break
                }
            }
        }
        return element.exists
    }

    func scrollToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.5,
            maxSwipes: maxSwipes
        )
    }

    func scrollCenterToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            maxSwipes: maxSwipes
        )
    }

    func scrollCenterUpFirstToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            upFirstWhenMissing: true,
            maxSwipes: maxSwipes
        )
    }

    func scrollInRightPaneToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.72,
            maxSwipes: maxSwipes
        )
    }

    func scrollInRightPaneUpFirstToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.72,
            upFirstWhenMissing: true,
            maxSwipes: maxSwipes
        )
    }

    func scrollInLeftPaneToElement(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.32,
            maxSwipes: maxSwipes
        )
    }

    func scrollInHubSidebarToElement(_ element: XCUIElement, maxSwipes: Int = 5) -> Bool {
        let winFrame = currentWindowFrame()
        if viewportPosition(of: element, in: winFrame) == .hittable {
            return true
        }
        // Sidebar sits immediately right of the landscape nav rail (~x=0.20..0.30).
        return scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: winFrame,
            xNormalized: 0.24,
            maxSwipes: maxSwipes
        )
    }

    func scrollExtractionScrollViewToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        // Keep vertical drag strictly inside the middle ScrollView band (0.26...0.60) and exclude
        // the fixed bottom ExtractionActionDockView (~112pt) from the visible rect so elements
        // clipped behind the dock are treated as `.below` instead of failing `isHittable`.
        let winFrame = currentWindowFrame()
        let dockInset: CGFloat = winFrame.height <= 480 ? 88 : 112
        let scrollSafeFrame = CGRect(
            x: winFrame.minX,
            y: winFrame.minY,
            width: winFrame.width,
            height: max(120, winFrame.height - dockInset)
        )
        return scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: scrollSafeFrame,
            xNormalized: 0.50,
            topY: 0.26,
            bottomY: 0.60,
            maxSwipes: maxSwipes
        )
    }

    func scrollSheetToElement(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.50,
            topY: 0.24,
            bottomY: 0.70,
            maxSwipes: maxSwipes
        )
    }

    func tapFixedButton(_ element: XCUIElement) {
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    func tapElementCenterOrDirect(_ element: XCUIElement) {
        if isSafelyHittableInViewport(element) {
            element.tap()
            return
        }
        _ = scrollCenterToElement(element, maxSwipes: 4)
        if isSafelyHittableInViewport(element) {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    func setSwitch(_ sw: XCUIElement, to desired: Bool) {
        let targetVal = desired ? "1" : "0"
        let winFrame = currentWindowFrame()
        if !isSafelyHittableInViewport(sw) {
            let f = sw.exists ? sw.frame : .zero
            if f.width > 1 && winFrame.width > 1 {
                let xNorm = min(0.80, max(0.24, f.midX / winFrame.width))
                _ = scrollAxisToElement(sw, in: app.windows.firstMatch, windowFrame: winFrame, xNormalized: xNorm, maxSwipes: 4)
            } else {
                _ = scrollCenterToElement(sw, maxSwipes: 4)
            }
        }
        // Keep switches away from bottom Home Indicator / top bezel safe margins on short 440pt landscape screens.
        if sw.exists && winFrame.height > 1 {
            let f = sw.frame
            let xNorm = f.width > 1 && winFrame.width > 1 ? min(0.80, max(0.24, f.midX / winFrame.width)) : 0.5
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
        if (target.value as? String) == targetVal || (sw.value as? String) == targetVal {
            return
        }
        let reachedTarget: () -> Bool = {
            (target.value as? String) == targetVal || (sw.value as? String) == targetVal
        }
        let targetFrame = target.frame
        let isCompactSwitch = targetFrame.width > 1 && targetFrame.width <= 96

        // Tier 1: Direct XCTest `.tap()` (auto-scrolls into view if clipped and works for
        // standard Toggle rows and compact `.labelsHidden()` switches).
        target.tap()
        if waitUntil(timeout: 1.8, condition: reachedTarget) {
            return
        }

        if isCompactSwitch {
            // Tier 2 (compact Liquid Glass UISwitch): tap opposite half from current thumb position.
            let oppositeX: CGFloat = desired ? 0.80 : 0.20
            target.coordinate(withNormalizedOffset: CGVector(dx: oppositeX, dy: 0.5)).tap()
            if waitUntil(timeout: 1.8, condition: reachedTarget) {
                return
            }

            // Tier 3 (compact UISwitch): slow thumb drag past UIScrollView.delaysContentTouches (150ms).
            let dragStart = target.coordinate(withNormalizedOffset: CGVector(dx: desired ? 0.14 : 0.86, dy: 0.5))
            let dragEnd = target.coordinate(withNormalizedOffset: CGVector(dx: desired ? 0.90 : 0.10, dy: 0.5))
            dragStart.press(forDuration: 0.16, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.05)
            if waitUntil(timeout: 1.8, condition: reachedTarget) {
                return
            }

            // Tier 4: tap & slow-drag outer SwiftUI Toggle container if nested switch differed.
            if nestedSwitch.exists {
                let swStart = sw.coordinate(withNormalizedOffset: CGVector(dx: desired ? 0.14 : 0.86, dy: 0.5))
                let swEnd = sw.coordinate(withNormalizedOffset: CGVector(dx: desired ? 0.90 : 0.10, dy: 0.5))
                swStart.press(forDuration: 0.16, thenDragTo: swEnd, withVelocity: .slow, thenHoldForDuration: 0.05)
                _ = waitUntil(timeout: 1.8, condition: reachedTarget)
            }
        } else {
            // Tier 2 (wide SwiftUI Toggle row): tap exact trailing UISwitch thumb center (`width - 26pt`).
            target.coordinate(withNormalizedOffset: CGVector(dx: 1.0, dy: 0.5))
                .withOffset(CGVector(dx: -26, dy: 0))
                .tap()
            if waitUntil(timeout: 1.8, condition: reachedTarget) {
                return
            }

            // Tier 3 (wide row): slow drag across trailing UISwitch track past delaysContentTouches.
            let startXOffset: CGFloat = desired ? -48 : -10
            let endXOffset: CGFloat = desired ? -10 : -48
            let dragStart = target.coordinate(withNormalizedOffset: CGVector(dx: 1.0, dy: 0.5))
                .withOffset(CGVector(dx: startXOffset, dy: 0))
            let dragEnd = target.coordinate(withNormalizedOffset: CGVector(dx: 1.0, dy: 0.5))
                .withOffset(CGVector(dx: endXOffset, dy: 0))
            dragStart.press(forDuration: 0.16, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.05)
            if waitUntil(timeout: 1.8, condition: reachedTarget) {
                return
            }

            // Tier 4: Fallback normalized trailing offset (`dx: 0.92`) for medium-width rows.
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            _ = waitUntil(timeout: 1.8, condition: reachedTarget)
        }
        XCTAssertTrue(
            reachedTarget(),
            "Expected switch to transition to \(targetVal) (got target=\(String(describing: target.value)), sw=\(String(describing: sw.value)), targetFrame=\(target.frame), swFrame=\(sw.frame), winFrame=\(winFrame))"
        )
    }

    func replaceText(in field: XCUIElement, with text: String) {
        if let existing = field.value as? String, !existing.isEmpty {
            let deleteSeq = String(repeating: XCUIKeyboardKey.delete.rawValue, count: min(existing.count + 4, 48))
            field.typeText(deleteSeq)
        }
        field.typeText(text)
    }

    func dismissKeyboardIfPresent() {
        if app.keyboards.count > 0 {
            let dismissKey = app.keyboards.buttons.matching(
                NSPredicate(format: "label IN {'Done', 'Return', '完成', '搜索', 'Search', 'Go', 'Hide keyboard', '换行', 'return', 'done'}")
            ).firstMatch
            if dismissKey.exists && dismissKey.isHittable {
                dismissKey.tap()
                settle(0.1)
                return
            }
            let hideKey = app.keyboards.buttons.matching(identifier: "Dismiss").firstMatch
            if hideKey.exists && hideKey.isHittable {
                hideKey.tap()
                settle(0.1)
                return
            }
            let navTitle = app.navigationBars.firstMatch
            if navTitle.exists && navTitle.isHittable {
                navTitle.tap()
                settle(0.1)
            }
        }
    }

    func closeTopModalSheet() {
        let closeBtn = app.navigationBars.buttons.matching(
            NSPredicate(format: "label IN {'关闭', 'Close', '取消', 'Cancel'}")
        ).firstMatch
        if waitForElement(closeBtn, timeout: 3) && closeBtn.isHittable {
            closeBtn.tap()
            settle(0.12)
            return
        }
        let firstNavBtn = app.navigationBars.buttons.element(boundBy: 0)
        if firstNavBtn.exists && firstNavBtn.isHittable {
            firstNavBtn.tap()
            settle(0.12)
            return
        }
        app.swipeDown()
        settle(0.12)
    }

    func closeAiWorkbenchSheet() {
        let closeBtn = button("ai_workbench_close")
        if waitForElement(closeBtn, timeout: 4) {
            tapFixedButton(closeBtn)
            _ = waitUntilElementGone(closeBtn, timeout: 3)
        }
    }

    // MARK: - Settings 5-Category Navigation Helpers

    func scrollInSettingsDetailToElement(
        _ element: XCUIElement,
        maxSwipes: Int = 8,
        upFirst: Bool = false
    ) -> Bool {
        scrollAxisToElement(
            element,
            in: app.windows.firstMatch,
            windowFrame: currentWindowFrame(),
            xNormalized: 0.70,
            upFirstWhenMissing: upFirst,
            maxSwipes: maxSwipes
        )
    }

    /// Opens the requested Settings category (`appearance`, `bar_sound`, `ai`, `sync_backup`, `system`)
    /// across both wide two-pane sidebar (`decision.twoPaneAllowed == true`) and narrow `NavigationStack`
    /// (`decision.twoPaneAllowed == false`).
    func openSettingsCategory(_ categoryId: String) {
        let settingsRoot = anyEl("settings_root")
        if !settingsRoot.exists || settingsRoot.frame.minX > 1000 {
            tapNav("settings")
            XCTAssertTrue(waitForElement(settingsRoot, timeout: 6), "Expected settings_root in Settings tab")
        }

        let targetDetail = anyEl("settings_detail_\(categoryId)")
        if targetDetail.exists && targetDetail.frame.minX < 1000 {
            return
        }

        let sidebar = anyEl("settings_sidebar")
        let navItem = button("settings_nav_item_\(categoryId)")

        // Narrow NavigationStack: if currently inside another category detail page, pop back to the root list.
        if !sidebar.exists && !navItem.exists {
            let backBtn = app.navigationBars.buttons.element(boundBy: 0)
            if waitForElement(backBtn, timeout: 3) && backBtn.isHittable {
                backBtn.tap()
                _ = waitUntil(timeout: 4.0) { navItem.exists || sidebar.exists }
            }
        }

        if sidebar.exists {
            XCTAssertTrue(
                scrollInHubSidebarToElement(navItem, maxSwipes: 4) || waitForElement(navItem, timeout: 4),
                "Expected settings_nav_item_\(categoryId) in Settings sidebar"
            )
        } else {
            XCTAssertTrue(
                waitForElement(navItem, timeout: 4) || scrollCenterToElement(navItem, maxSwipes: 4),
                "Expected settings_nav_item_\(categoryId) in Settings narrow overview"
            )
        }

        tapFixedButton(navItem)
        XCTAssertTrue(
            waitForElement(targetDetail, timeout: 5),
            "Expected settings_detail_\(categoryId) after selecting settings_nav_item_\(categoryId)"
        )
    }

    // MARK: - Shared Domain Workflows & Invariant Helpers

    /// Fast language check: returns immediately without visiting Settings if already Chinese.
    func ensureChineseLanguageIfNeeded() {
        let railBrew = button("nav_rail_brew")
        let bottomBrew = button("nav_bottom_brew")
        _ = waitUntil(timeout: 6.0) { railBrew.exists || bottomBrew.exists }
        let label = railBrew.exists ? railBrew.label : bottomBrew.label
        if label.contains("冲煮") {
            return
        }
        openSettingsCategory("appearance")
        let langPicker = segmented("settings_language_picker")
        if scrollInSettingsDetailToElement(langPicker, maxSwipes: 6) || scrollToElement(langPicker, maxSwipes: 4) {
            if !langPicker.buttons.element(boundBy: 0).isSelected {
                langPicker.buttons.element(boundBy: 0).tap()
                _ = waitUntil(timeout: 2.0) { langPicker.buttons.element(boundBy: 0).isSelected }
            }
        }
        tapNav("brew")
    }

    func selectCurve90C() {
        tapNav("curves")
        let searchField = textField("curve_search_field")
        XCTAssertTrue(waitForElement(searchField, timeout: 5))
        searchField.tap()
        searchField.typeText("factory-v3-014\n")
        dismissKeyboardIfPresent()
        let row = button("curve_row_factory-v3-014")
        XCTAssertTrue(waitForElement(row, timeout: 5), "Expected factory-v3-014 curve row")
        if !row.isHittable {
            let doneBtn = app.keyboards.buttons["Search"]
            if doneBtn.exists { doneBtn.tap() }
        }
        row.tap()
        let selectBtn = button("curve_select_active_button")
        let foundSelect = scrollInRightPaneToElement(selectBtn, maxSwipes: 6) || scrollToElement(selectBtn, maxSwipes: 4)
        XCTAssertTrue(foundSelect, "Expected curve select button")
        selectBtn.tap()
        tapNav("brew")
    }

    func runQuickMockExtraction(durationSeconds: TimeInterval = 1.8) {
        let openExt = button("home_open_extraction")
        if scrollToElement(openExt) {
            openExt.tap()
        }
        let startExt = button("extraction_start_button")
        XCTAssertTrue(waitForElement(startExt, timeout: 5), "Expected extraction start button")
        if !startExt.isEnabled {
            let backBtn = button("extraction_back_button")
            if backBtn.exists && backBtn.isHittable { backBtn.tap() }
            return
        }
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
            let fallbackBtn = app.buttons.matching(startPredicate).element(boundBy: 0)
            XCTAssertTrue(waitForElement(fallbackBtn, timeout: 2), "Expected start confirmation button")
            fallbackBtn.tap()
        }

        let stopBtn = button("extraction_emergency_stop")
        XCTAssertTrue(waitForElement(stopBtn, timeout: 5), "Expected emergency stop during mock extraction")
        settle(durationSeconds)
        stopBtn.tap()
        XCTAssertTrue(waitForElement(startExt, timeout: 6), "Expected extraction to return idle after stop")
    }

    func setDarkMode(_ enabled: Bool) {
        openSettingsCategory("appearance")
        let darkToggle = app.switches.matching(
            NSPredicate(format: "label == '深色模式' OR label == 'Dark mode'")
        ).firstMatch
        let found = scrollInSettingsDetailToElement(darkToggle, maxSwipes: 6, upFirst: true)
            || scrollInSettingsDetailToElement(darkToggle, maxSwipes: 6)
        guard found, darkToggle.exists else { return }
        let isOn = (darkToggle.value as? String) == "1"
        if isOn != enabled {
            setSwitch(darkToggle, to: enabled)
        }
    }

    func bindHomePresetSlotsIfEmpty() {
        let slots: [(letter: String, slotIndex: Int, curveId: String)] = [
            ("A", 1, "factory-v3-001"),
            ("B", 2, "factory-v3-002"),
            ("C", 3, "factory-v3-003"),
            ("D", 4, "factory-v3-004"),
        ]
        var missing: [(slotIndex: Int, curveId: String)] = []
        for entry in slots {
            let btn = button("home_preset_slot_\(entry.letter)")
            _ = scrollCenterToElement(btn, maxSwipes: 3)
            if btn.exists && (btn.label.contains("未绑定") || btn.label.contains("Empty")) {
                missing.append((entry.slotIndex, entry.curveId))
            }
        }
        guard !missing.isEmpty else { return }

        tapNav("curves")
        let allScopeBtn = app.buttons.matching(
            NSPredicate(format: "label == '全部' OR label == 'All'")
        ).firstMatch
        if waitForElement(allScopeBtn, timeout: 3) && allScopeBtn.isHittable {
            allScopeBtn.tap()
            settle(0.15)
        }
        for entry in missing {
            let row = button("curve_row_\(entry.curveId)")
            if (scrollInHubSidebarToElement(row, maxSwipes: 4) || scrollInLeftPaneToElement(row, maxSwipes: 4)) && row.isHittable {
                row.tap()
                settle(0.15)
                let slotPredicate = NSPredicate(
                    format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label == %@",
                    "槽位 \(entry.slotIndex)",
                    "slot \(entry.slotIndex)",
                    "S\(entry.slotIndex)"
                )
                let slotBtn = app.buttons.matching(slotPredicate).firstMatch
                if scrollInRightPaneToElement(slotBtn, maxSwipes: 4) && slotBtn.isHittable {
                    slotBtn.tap()
                    settle(0.15)
                }
            }
        }
        tapNav("brew")
        settle(0.2)
    }

    func assertRailCardZeroDelta(railCard: XCUIElement, expected: CGRect?, context: String) {
        guard let expected, railCard.exists else { return }
        let current = railCard.frame
        XCTAssertEqual(current.height, expected.height, accuracy: 0.5, "\(context): preheat_rail_card height delta")
        XCTAssertEqual(current.width, expected.width, accuracy: 0.5, "\(context): preheat_rail_card width delta")
        XCTAssertEqual(current.minY, expected.minY, accuracy: 0.5, "\(context): preheat_rail_card minY delta")
    }

    func assertZeroInternalAiEnumStringsOnScreen() {
        let forbidden = ["IN_FLIGHT", "UNKNOWN", "READY", "STAGED", "PENDING", "FAILED"]
        let predicate = NSCompoundPredicate(
            orPredicateWithSubpredicates: forbidden.map {
                NSPredicate(format: "label CONTAINS %@", $0)
            }
        )
        let match = app.staticTexts.matching(predicate).firstMatch
        XCTAssertFalse(
            match.exists,
            "User-facing AI UI must NEVER expose internal enum token (found: \(match.exists ? match.label : ""))"
        )
    }
}
