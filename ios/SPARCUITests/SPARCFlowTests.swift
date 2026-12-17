import XCTest

final class SPARCFlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            screenshot("failure-\(name)")
            let description = app.debugDescription
            print(description)
            let hierarchy = XCTAttachment(string: description)
            hierarchy.name = "failure-accessibility-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        app.terminate()
    }

    private func launch(state: String = "waiting", extra: [String] = []) {
        let textSize = extra.contains("-UIPreferredContentSizeCategoryName") ? [] :
            ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchArguments = ["--uitesting", "--state", state] + textSize + extra
        app.launch()
        // The profile control stays at the top even when Dynamic Type moves the CTA below the fold.
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 8))
    }

    private func reveal(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Offscreen SwiftUI children can be absent from the accessibility tree.
        // isHittable alone can also report true for a button below the viewport.
        for _ in 0..<10 {
            if let page = visiblePage() {
                let viewport = visibleContentFrame(of: page)
                if element.exists && element.isHittable && viewport.contains(element.frame) { return }
                let needsDownwardScroll = element.exists && element.frame.minY < viewport.minY
                dragPage(in: viewport, downward: needsDownwardScroll)
                waitForScrollToSettle(page, file: file, line: line)
            } else {
                app.swipeUp()
            }
        }
        let fullyVisible = element.exists && (visiblePage().map { visibleContentFrame(of: $0).contains(element.frame) } ?? false)
        XCTAssertTrue(element.exists && element.isHittable && fullyVisible,
                      "Element is not reachable after scrolling: \(element)", file: file, line: line)
    }

    private func visiblePage() -> XCUIElement? {
        // XCUIElementQuery predicates cannot query the computed 'hittable' property.
        app.scrollViews.allElementsBoundByIndex.last(where: { $0.isHittable })
    }

    private func visibleContentFrame(of page: XCUIElement) -> CGRect {
        let pageFrame = page.frame.intersection(app.frame)
        var top = pageFrame.minY
        var bottom = pageFrame.maxY
        if let navigation = app.navigationBars.allElementsBoundByIndex.last(where: { $0.isHittable }) {
            top = max(top, navigation.frame.maxY)
        }
        let tab = app.buttons["tab.home"]
        if tab.exists && tab.isHittable {
            // The tab bar floats over the page, so its top edge is where the visible content ends.
            bottom = min(bottom, tab.frame.minY)
        }
        return CGRect(x: pageFrame.minX, y: top, width: pageFrame.width,
                      height: max(0, bottom - top)).insetBy(dx: 1, dy: 4)
    }

    private func dragPage(in viewport: CGRect, downward: Bool) {
        // Use the padding gutter so dragging cannot press a centered navigation link or picker.
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let gutterX = viewport.minX + 3 - app.frame.minX
        let upper = origin.withOffset(CGVector(dx: gutterX,
                                              dy: viewport.minY + viewport.height * 0.25 - app.frame.minY))
        let lower = origin.withOffset(CGVector(dx: gutterX,
                                              dy: viewport.minY + viewport.height * 0.8 - app.frame.minY))
        if downward { upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2) }
        else { lower.press(forDuration: 0.1, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.2) }
    }

    private func waitForScrollToSettle(_ page: XCUIElement, file: StaticString, line: UInt) {
        // A page whose content is one container exposes it as an "other" child; a flat page falls back to its first child.
        func scrollContent() -> XCUIElement {
            let container = page.children(matching: .other).firstMatch
            return container.exists ? container : page.children(matching: .any).firstMatch
        }
        var previousFrame: CGRect?
        var stableSince = Date()
        let stable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let content = scrollContent()
            guard content.exists else { return false }
            let frame = content.frame
            if frame != previousFrame {
                previousFrame = frame
                stableSince = Date()
                return false
            }
            return Date().timeIntervalSince(stableSince) >= 0.25
        }, object: page)
        XCTAssertEqual(XCTWaiter.wait(for: [stable], timeout: 4), .completed,
                       "Scrolling must settle before interacting with a control", file: file, line: line)
    }

    private func waitForPage(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5),
                      "Expected page: \(title)", file: file, line: line)
    }

    private func waitForDismissal(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let disappeared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [disappeared], timeout: 5), .completed,
                       "Expected the presented view to finish dismissing", file: file, line: line)
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 5,
                              file: StaticString = #filePath, line: UInt = #line) {
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [matches], timeout: timeout), .completed,
                       "Expected \(element) to read \"\(label)\"", file: file, line: line)
    }

    private func waitForSelected(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                       "Expected the control to be selected: \(element)", file: file, line: line)
    }

    /// Home stays free of demo wording; only the actual car selector identifies the virtual provider.
    private func assertNoDemoWording(file: StaticString = #filePath, line: UInt = #line) {
        let demo = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'demo'"))
        XCTAssertEqual(demo.count, 0, "No visible text may mention demo: \(demo.allElementsBoundByIndex.map(\.label))",
                       file: file, line: line)
        let selector = app.buttons["profile.currentCar"]
        let selectorLabel = selector.exists ? selector.label : ""
        let providerLabel = selectorLabel.hasPrefix("Car profile: ") ? String(selectorLabel.dropFirst("Car profile: ".count)) : ""
        let allowedLabels = Set([selectorLabel, providerLabel])
        let virtual = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'virtual'"))
        let unexpected = virtual.allElementsBoundByIndex.filter { element in
            !(selector.exists && !element.frame.isEmpty && selector.frame.contains(element.frame)
                && allowedLabels.contains(element.label))
        }
        XCTAssertTrue(unexpected.isEmpty,
                       "Only the car selector may name the virtual provider: \(unexpected.map(\.label))",
                       file: file, line: line)
    }

    /// A button of the confirmation dialog. The page's own End button has the same label, so page controls are skipped.
    private func tapTab(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons["tab.\(name)"]
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 5), .completed,
                       "Tab must remain reachable: \(name)", file: file, line: line)
        button.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                       "Tab did not open: \(name)", file: file, line: line)
    }

    private func openSchedule() {
        tapTab("plan")
        let schedule = app.buttons["plan.schedule"]
        reveal(schedule)
        schedule.tap()
        waitForPage("Current schedule.")
    }

    private func openPlan() {
        tapTab("plan")
        waitForPage("Your charging rhythm.")
    }

    private func openWeeklyEditor() {
        let weekly = app.buttons["schedule.weekly"]
        reveal(weekly)
        weekly.tap()
        waitForPage("Make it your routine.")
        reveal(app.sliders["schedule.target"])
    }

    @discardableResult
    private func selectMaximumTarget(_ slider: XCUIElement,
                                     file: StaticString = #filePath, line: UInt = #line) -> String {
        reveal(slider)
        slider.adjust(toNormalizedSliderPosition: 1.0)
        let value = app.staticTexts["schedule.targetValue"]
        let maximum = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "100%"), object: value)
        XCTAssertEqual(XCTWaiter.wait(for: [maximum], timeout: 3), .completed,
                       "The maximum slider position must select 100%", file: file, line: line)
        XCTAssertEqual(value.label, "100%", file: file, line: line)
        return value.label
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testFreshLaunchKeepsDailyTabsAndSettingsHistoryReachable() {
        launch()
        let selector = app.buttons["profile.currentCar"]
        XCTAssertTrue(selector.exists)
        XCTAssertTrue(selector.isHittable, "The car selector must remain visible")
        XCTAssertTrue(selector.label.hasPrefix("Car profile: Virtual"), "The selector must identify the simulated provider")
        XCTAssertEqual(app.staticTexts["home.chargeStatus"].label, "Waiting")
        assertNoDemoWording()
        for tab in ["charge", "plan", "insights", "home"] {
            tapTab(tab)
            screenshot("tab-\(tab)")
        }
        reveal(app.buttons["home.chargeNow"])
        XCTAssertEqual(app.buttons["home.chargeNow"].label, "Charge now")
        XCTAssertFalse(app.buttons["tab.records"].exists)
        reveal(app.buttons["home.settings"])
        app.buttons["home.settings"].tap()
        waitForPage("Settings")
        let history = app.buttons["settings.history"]
        reveal(history)
        history.tap()
        waitForPage("Every charge,\naccounted for.")
        let session = app.buttons["records.session.0"]
        reveal(session)
        session.tap()
        XCTAssertTrue(app.scrollViews["records.sessionDetail"].waitForExistence(timeout: 5))
        screenshot("settings-charging-history-session")
    }

    func testHomeActionsAndHeadlightsFollowActualChargeState() {
        for state in ["waiting", "charging", "paused", "complete", "unplugged", "offline"] {
            launch(state: state)
            switch state {
            case "waiting", "paused":
                let button = app.buttons["home.chargeNow"]
                reveal(button)
                XCTAssertEqual(button.label, "Charge now")
                XCTAssertFalse(app.buttons["home.pause"].exists)
                if state == "paused" { XCTAssertTrue(app.buttons["home.resume"].exists) }
            case "charging":
                reveal(app.buttons["home.manage"])
                XCTAssertTrue(app.buttons["home.pause"].exists)
                XCTAssertEqual(app.buttons.matching(identifier: "home.manage").count, 1)
                XCTAssertFalse(app.buttons["home.chargeNow"].exists)
                XCTAssertFalse(app.buttons["home.chargeDetails"].exists)
                waitForLabel(app.staticTexts["home.chargeStatus"], "Charging")
            case "offline":
                // SPARC reconnects by itself; the only button is a plain retry.
                let button = app.buttons["home.connecting"]
                reveal(button)
                XCTAssertEqual(button.label, "Try again")
                XCTAssertFalse(app.buttons["home.chargeDetails"].exists)
                XCTAssertFalse(app.buttons["home.chargeNow"].exists)
                XCTAssertFalse(app.buttons["home.pause"].exists)
            default:
                let button = app.buttons["home.chargeDetails"]
                reveal(button)
                let labels = ["complete": "View session", "unplugged": "Connect vehicle"]
                XCTAssertEqual(button.label, labels[state])
                XCTAssertFalse(app.buttons["home.chargeNow"].exists)
                XCTAssertFalse(app.buttons["home.pause"].exists)
            }
            assertNoDemoWording()
            let car = app.descendants(matching: .any)["cybertruck.model"].firstMatch
            reveal(car)
            XCTAssertTrue(car.exists)
            XCTAssertTrue(car.label.contains(state == "charging" ? "illuminated while charging" : "off"))
            XCTAssertGreaterThan(car.frame.width, 80)
            XCTAssertGreaterThan(car.frame.height, 40)
            XCTAssertLessThanOrEqual(car.frame.maxX, app.frame.maxX)
            screenshot("home-\(state)")
            app.terminate()
        }
    }

    func testWaitingStatusAndChargeNowAgreeAcrossHomeAndChargeTabs() {
        launch(state: "waiting")
        let homeStatus = app.staticTexts["home.chargeStatus"]
        reveal(homeStatus)
        XCTAssertEqual(homeStatus.label, "Waiting")
        XCTAssertFalse((homeStatus.value as? String ?? "").isEmpty, "VoiceOver still hears the full status")
        tapTab("charge")
        let chargeStatus = app.staticTexts["charge.status"]
        // A status label is readable but has no tap action. Scroll to the actual control,
        // then verify that the status and detail above it are inside the same visible area.
        reveal(app.buttons["charge.start"])
        XCTAssertEqual(chargeStatus.label, "Waiting for a better time")
        let detail = app.staticTexts["charge.statusDetail"]
        XCTAssertTrue(detail.exists)
        guard let page = visiblePage() else { return XCTFail("Missing charge page") }
        let viewport = visibleContentFrame(of: page)
        XCTAssertTrue(viewport.contains(chargeStatus.frame))
        XCTAssertTrue(viewport.contains(detail.frame))
        XCTAssertFalse(app.buttons["charge.pause"].exists)
        XCTAssertFalse(app.buttons["charge.end"].exists)
    }

    func testHomeShortcutsOpenConnectionInsightsAndPlan() {
        launch()
        let connection = app.buttons["home.connection"]
        reveal(connection)
        connection.tap()
        let sync = app.descendants(matching: .any)["connection.links"].firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 5), "The connection pill must open the connection details")
        screenshot("home-connection")
        app.buttons["sheet.done"].tap()
        waitForDismissal(sync)

        let savings = app.buttons["home.savings"]
        reveal(savings)
        savings.tap()
        waitForSelected(app.buttons["tab.insights"])

        tapTab("home")
        let rate = app.buttons["home.rate"]
        reveal(rate)
        rate.tap()
        XCTAssertTrue(app.staticTexts["Rate details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Your delivery rate"].exists)
        app.buttons["rates.done"].tap()
        waitForDismissal(app.buttons["rates.done"])

        // Tonight's plan lives on the Plan tab, above the routine.
        tapTab("plan")
        waitForPage("Your charging rhythm.")
        XCTAssertTrue(app.descendants(matching: .any)["plan.tonight"].firstMatch.waitForExistence(timeout: 5))
        // Demo has only tonight. The strip appears when there are actual past nights.
        XCTAssertTrue(app.buttons["plan.schedule"].exists)
    }

    func testTodayEditDoesNotChangeWeeklyRoutineAndCancelDiscardsDraft() throws {
        launch()
        openSchedule()
        let today = app.buttons["schedule.today"]
        reveal(today)
        today.tap()
        waitForPage("Just this departure.")
        let slider = app.sliders["schedule.target"]
        reveal(slider)
        let todayTarget = selectMaximumTarget(slider)
        let save = app.buttons["schedule.save"]
        reveal(save)
        save.tap()
        waitForDismissal(app.navigationBars.buttons["Back"])
        let summaryPage = try XCTUnwrap(visiblePage(), "The current schedule must remain visible after saving")
        let savedTarget = summaryPage.staticTexts[todayTarget].firstMatch
        reveal(savedTarget)
        XCTAssertEqual(savedTarget.label, todayTarget)
        reveal(app.buttons["schedule.weekly"])
        screenshot("schedule-today-saved")
        openWeeklyEditor()
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, "80%")
        selectMaximumTarget(app.sliders["schedule.target"])
        let back = app.navigationBars.buttons["Back"]
        XCTAssertTrue(back.isHittable)
        back.tap()
        waitForDismissal(back)
        openWeeklyEditor()
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, "80%")
        screenshot("weekly-draft-cancelled")
    }

    func testWeeklyEditSavesAndCanBeReopened() {
        launch()
        openSchedule()
        openWeeklyEditor()
        let target = app.sliders["schedule.target"]
        let savedTarget = selectMaximumTarget(target)
        let save = app.buttons["schedule.save"]
        reveal(save)
        save.tap()
        waitForDismissal(app.navigationBars.buttons["Back"])
        openWeeklyEditor()
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, savedTarget)
    }

    func testPlanForecastShowsChargingWindowsAndSavings() {
        launch(extra: ["--history-interface-test"])
        tapTab("plan")
        let forecast = app.buttons["plan.forecast"]
        XCTAssertTrue(forecast.waitForExistence(timeout: 5))
        forecast.tap()
        XCTAssertTrue(app.staticTexts["SPARC charging plan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Estimated cost through midnight"].exists)
        screenshot("charging-forecast")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Estimated savings for the remaining plan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Fixed-price plan"].exists)
        XCTAssertTrue(app.staticTexts["Fixed start at 10:00 PM"].exists)
        screenshot("charging-savings")
    }

    func testPlanTabWeeklyRoutineSavesAndUnsavedEditsAreDropped() {
        launch()
        openPlan()
        let slider = app.sliders["schedule.target"]
        reveal(slider)
        XCTAssertTrue(app.descendants(matching: .any)["plan.edit"].firstMatch.exists,
                      "The weekly routine card edits in place on the Plan tab")
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, "80%")

        // An edit that is never saved is only a draft: leaving the tab and coming back restores the saved routine.
        selectMaximumTarget(slider)
        tapTab("charge")
        openPlan()
        reveal(app.sliders["schedule.target"])
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, "80%")
        screenshot("plan-weekly-draft-dropped")

        // A saved edit confirms in place and is still there after leaving and returning.
        let savedTarget = selectMaximumTarget(app.sliders["schedule.target"])
        let save = app.buttons["schedule.save"]
        reveal(save)
        save.tap()
        waitForLabel(save, "Saved to your SPARC box")
        screenshot("plan-weekly-saved")
        tapTab("charge")
        openPlan()
        reveal(app.sliders["schedule.target"])
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, savedTarget)
    }

    func testPlanTabJustThisDepartureLeavesTheWeeklyRoutineUntouched() {
        launch()
        openPlan()
        let open = app.buttons["plan.once.open"]
        reveal(open)

        // Cancel closes the one-time editor without saving anything.
        open.tap()
        let cancel = app.buttons["plan.once.cancel"]
        reveal(cancel)
        cancel.tap()
        waitForDismissal(cancel)
        XCTAssertFalse(app.buttons["schedule.removeToday"].exists)

        reveal(open)
        open.tap()
        let hundred = app.buttons["plan.once.target.100"]
        reveal(hundred)
        hundred.tap()
        waitForSelected(hundred)
        let save = app.buttons["plan.once.save"]
        reveal(save)
        save.tap()
        waitForDismissal(save)
        let remove = app.buttons["schedule.removeToday"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "The one-time change must be listed with a way to remove it")
        screenshot("plan-once-saved")

        // The weekly routine above keeps its own target.
        reveal(app.sliders["schedule.target"])
        XCTAssertEqual(app.staticTexts["schedule.targetValue"].label, "80%")

        reveal(remove)
        remove.tap()
        waitForDismissal(remove)
    }

    func testDemoChargeCanBeStartedPausedAndResumed() {
        launch()
        let chargeNow = app.buttons["home.chargeNow"]
        reveal(chargeNow)
        chargeNow.tap()
        // Charge now opens a bottom sheet with its own buttons, not a system confirmation dialog.
        let confirm = app.buttons["home.chargeNow.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["home.chargeNow.wait"].exists)
        screenshot("home-charge-now-sheet")
        confirm.tap()
        waitForDismissal(confirm)
        waitForLabel(app.staticTexts["home.chargeStatus"], "Charging")
        tapTab("charge")
        waitForPage("Your charge.")
        let pause = app.buttons["charge.pause"]
        reveal(pause)
        pause.tap()
        let resume = app.buttons["charge.resume"]
        reveal(resume)
        resume.tap()
        reveal(pause)
    }

    func testChargeNowSheetCanBeDismissedWithoutStartingACharge() {
        launch()
        let chargeNow = app.buttons["home.chargeNow"]
        reveal(chargeNow)
        chargeNow.tap()
        let wait = app.buttons["home.chargeNow.wait"]
        XCTAssertTrue(wait.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["home.chargeNow.confirm"].exists)
        wait.tap()
        waitForDismissal(wait)
        waitForLabel(app.staticTexts["home.chargeStatus"], "Waiting")
    }

    func testHomeControlsPauseResumeAndOpenTheChargeTab() {
        launch(state: "charging")
        let pause = app.buttons["home.pause"]
        reveal(pause)
        pause.tap()
        let resume = app.buttons["home.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5), "Pausing swaps Pause for Resume in place")
        waitForLabel(app.staticTexts["home.chargeStatus"], "Paused")
        screenshot("home-paused")
        reveal(resume)
        resume.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "Resuming swaps Resume back for Pause")
        waitForLabel(app.staticTexts["home.chargeStatus"], "Charging")
        let manage = app.buttons["home.manage"]
        reveal(manage)
        manage.tap()
        waitForSelected(app.buttons["tab.charge"])
        waitForPage("Your charge.")
    }

    func testChargeTabStartsAndEndsWithoutAskingTwice() {
        launch()
        tapTab("charge")
        waitForPage("Your charge.")
        let start = app.buttons["charge.start"]
        reveal(start)
        start.tap()
        // Starting needs no confirmation: charging controls are there straight away.
        let pause = app.buttons["charge.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "Charge now on the Charge tab must start charging at once")
        screenshot("charge-started")

        // End session ends it at once: no second question, and the page offers to start again.
        let end = app.buttons["charge.end"]
        reveal(end)
        end.tap()
        XCTAssertTrue(app.buttons["charge.start"].waitForExistence(timeout: 5), "Ending the session returns to Charge now")
        XCTAssertFalse(app.staticTexts["End this charging session?"].exists, "End session must not ask again")
        XCTAssertFalse(app.buttons["charge.end"].exists)
    }

    func testControllerSetupIsReachableWithoutPretendingToPair() {
        launch()
        app.buttons["home.settings"].tap()
        let connect = app.buttons["settings.connectController"]
        waitForPage("Settings")
        reveal(connect)
        connect.tap()
        // Setting up a box from Settings is the first launch's guided setup, from "plug in", with a way out.
        let plugged = app.buttons["onboarding.pluggedIn"]
        XCTAssertTrue(plugged.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.close"].exists)
        XCTAssertTrue(app.staticTexts["Plug in your new SPARC box"].exists)
        plugged.tap()
        XCTAssertTrue(app.buttons["onboarding.search"].waitForExistence(timeout: 20))
        app.buttons["Other ways to connect"].tap()
        waitForPage("Meet your SPARC box.")
        let host = app.textFields["setup.host"]
        reveal(host)
        XCTAssertTrue(host.exists)
        let key = app.secureTextFields["setup.lanKey"]
        reveal(key)
        XCTAssertTrue(key.exists)
        let pair = app.buttons["setup.pairLAN"]
        reveal(pair)
        XCTAssertFalse(pair.isEnabled, "A private setup key is required before first-time LAN pairing")
        screenshot("controller-setup-entry")
        XCTAssertFalse(app.staticTexts["You're connected."].exists)
        XCTAssertFalse(app.buttons["setup.finish"].exists)
        // Leaving setup goes back to Settings, with nothing paired.
        app.buttons["Done"].tap()
        let close = app.buttons["onboarding.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
    }

    func testSetupOffersAnOptionalSmartPlugAfterTheRoutine() {
        app.launchArguments = ["--uitesting", "--onboarding", "--onboarding-step", "routine"]
        app.launch()
        let skip = app.buttons["Skip for now"]
        XCTAssertTrue(skip.waitForExistence(timeout: 8))
        skip.tap()
        let find = app.buttons["onboarding.findPlugs"]
        XCTAssertTrue(find.waitForExistence(timeout: 5), "The routine is followed by the optional smart plug")
        XCTAssertTrue(app.staticTexts["Add a smart plug?"].exists)
        screenshot("onboarding-plug")
        app.buttons["onboarding.skipPlug"].tap()
        XCTAssertTrue(app.buttons["onboarding.finish"].waitForExistence(timeout: 5), "Skipping the plug finishes setup")
    }

    func testSettingsHasANewTitleAndOpensTheChargingSchedule() {
        launch()
        app.buttons["home.settings"].tap()
        waitForPage("Settings")
        XCTAssertFalse(app.staticTexts["Make Sparc yours."].exists)
        let schedule = app.buttons["settings.schedule"]
        reveal(schedule)
        schedule.tap()
        waitForPage("Current schedule.")
        screenshot("settings-schedule")
    }

    func testSettingsNeverOffersDemoModeOrForgetsFromTheMainList() {
        launch()
        app.buttons["home.settings"].tap()
        waitForPage("Settings")
        // The version line is the last thing on the page; reaching it means the whole list was scanned.
        let version = app.staticTexts["settings.version"]
        reveal(version)
        XCTAssertTrue(version.label.hasPrefix("Version "), version.label)
        // Example data is test-only, and forgetting the controller lives behind Home controller.
        for identifier in ["settings.demoMode", "settings.hideDeveloper", "settings.forgetController"] {
            XCTAssertFalse(app.descendants(matching: .any)[identifier].firstMatch.exists, "\(identifier) must not be in Settings")
        }
        screenshot("settings-default")
    }

    func testFirstLaunchWalksThroughSetupAndExplainsWhenNoBoxIsFound() {
        app.launchArguments = ["--uitesting", "--onboarding", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let start = app.buttons["onboarding.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["home.settings"].exists, "Setup comes before Home on first launch")
        screenshot("onboarding-welcome")
        start.tap()
        // Setup connects the box first; your name comes after its Wi-Fi.
        XCTAssertFalse(app.textFields["onboarding.nameField"].exists)
        let plugged = app.buttons["onboarding.pluggedIn"]
        XCTAssertTrue(plugged.waitForExistence(timeout: 5))
        plugged.tap()
        // The simulator has no Bluetooth: the search ends with plain help and a way forward, never an endless spinner.
        let again = app.buttons["onboarding.search"]
        XCTAssertTrue(again.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["We couldn't find it"].exists)
        XCTAssertTrue(app.buttons["Other ways to connect"].exists)
        screenshot("onboarding-not-found")
    }

    func testDeveloperSettingsOpenTheVirtualCarFromSettings() {
        launch()
        app.buttons["home.settings"].tap()
        waitForPage("Settings")
        let developer = app.buttons["settings.developer"]
        reveal(developer)
        developer.tap()
        waitForPage("Virtual Car")
        screenshot("settings-developer-virtual-car")
        app.navigationBars.buttons["Back"].tap()
        waitForPage("Settings")
    }

    func testAccessibilityTextKeepsTabsAndScheduleReachable() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        for tab in ["home", "charge", "plan", "insights"] {
            XCTAssertTrue(app.buttons["tab.\(tab)"].isHittable)
        }
        openPlan()
        reveal(app.sliders["schedule.target"])
        reveal(app.buttons["schedule.save"])
        reveal(app.buttons["plan.once.open"])
        screenshot("plan-accessibility-text")
        tapTab("home")
        openSchedule()
        reveal(app.buttons["schedule.today"])
        screenshot("schedule-accessibility-text")
        app.buttons["schedule.today"].tap()
        waitForPage("Just this departure.")
        reveal(app.sliders["schedule.target"])
        screenshot("schedule-editor-accessibility-text")
    }
}
