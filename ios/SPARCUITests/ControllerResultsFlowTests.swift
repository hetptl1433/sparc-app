import XCTest

final class ControllerResultsFlowTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--history-interface-test", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        XCTAssertTrue(app.buttons["tab.insights"].waitForExistence(timeout: 10))
        // Wait for the first controller refresh before navigating away from Home.
        // A SwiftUI launch layout can expose the tab before it accepts its first tap.
        XCTAssertTrue(app.buttons["home.savings"].waitForExistence(timeout: 10))
    }
    override func tearDownWithError() throws { app.terminate() }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func openTab(_ name: String) {
        let button = app.buttons["tab.\(name)"]
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 5), .completed)
        button.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
    }
    /// Taps a button once it sits clear of the floating tab bar, as a person would scroll it into view first.
    /// XCUITest counts a button under the bar as hittable, and its tap then lands on the bar (the Plan tab).
    private func tapClearOfTabBar(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), "Missing \(element)", file: file, line: line)
        let window = app.windows.firstMatch
        let bar = app.buttons["tab.home"]
        let barTop = (bar.exists ? bar.frame.minY : window.frame.maxY) - 12
        for _ in 0..<8 where element.frame.maxY > barTop || !element.isHittable {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)))
        }
        XCTAssertLessThanOrEqual(element.frame.maxY, barTop, "\(element) is still under the tab bar", file: file, line: line)
        element.tap()
    }

    func testTeslaSavingsWindowsAndNightDetail() {
        app.terminate()
        app.launchArguments += ["--tesla-car", "7SAYGDEE5PF000000,modely,UltraRed,Induction20", "--tesla-routine"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["vehicle.teslaRender"].waitForExistence(timeout: 10))
        openTab("insights")
        let value = app.staticTexts["savings.total"]
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["savings.basis"].label.contains("Fixed-price"))
        XCTAssertTrue(app.staticTexts["savings.percent"].label.contains("%"))
        XCTAssertTrue(value.label.contains("$"))
        let weekAmount = value.label
        capture("fixed-savings-week")
        app.buttons["savings.totals"].tap()
        let all = app.buttons["savings.overview.All history"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        XCTAssertTrue(all.label.contains("%"))
        let periods = ["Last 7 days", "Last 30 days", "Last 365 days", "All history"]
        let amounts = periods.map { app.buttons["savings.overview." + $0].label.components(separatedBy: "$").last }
        XCTAssertEqual(Set(amounts).count, 4)
        capture("fixed-savings-totals")
        all.tap()
        XCTAssertTrue(app.buttons["savings.period"].waitForExistence(timeout: 5))
        for window in ["Last 30 days", "Last 365 days", "All history", "Custom dates"] {
            let menu = app.buttons["savings.period"]
            menu.tap()
            let choice = app.buttons[window]
            XCTAssertTrue(choice.waitForExistence(timeout: 4))
            choice.tap()
            XCTAssertTrue(menu.label.contains(window))
            if window == "Custom dates" { XCTAssertEqual(value.label, weekAmount) }
            else { XCTAssertNotEqual(value.label, weekAmount) }
        }
        XCTAssertTrue(app.datePickers["savings.from"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.datePickers["savings.through"].exists)
        capture("fixed-savings-custom")
        let night = app.buttons["savings.night.2026-11-05"]
        for _ in 0..<4 where !night.exists { app.swipeUp() }
        tapClearOfTabBar(night)
        XCTAssertTrue(app.staticTexts["night.title"].waitForExistence(timeout: 5))
        capture("fixed-savings-detail")
        XCTAssertTrue(app.buttons["night.older"].isEnabled)
    }

    func testRecordsKeepExtraCostAndUnavailableAmountsVisible() {
        openTab("home")
        app.buttons["home.settings"].tap()
        XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 5))
        let history = app.buttons["settings.history"]
        for _ in 0..<8 {
            if history.exists && history.isHittable && app.frame.contains(history.frame) { break }
            app.swipeUp()
        }
        XCTAssertTrue(history.isHittable)
        history.tap()
        XCTAssertTrue(app.staticTexts["Price unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["$0.30 extra"].exists, "A night that cost more says so, in dollars")
        capture("controller-records-missing-price")
        let row = app.buttons["history.session.00000000-0000-4000-8000-000000000002"]
        row.tap()
        XCTAssertTrue(app.staticTexts["Charging session"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Unavailable"].firstMatch.exists)
        capture("controller-session-unavailable")
    }

    func testFiniteScheduleCanBeReviewedAndSavedOnSmallScreens() {
        openTab("plan")
        XCTAssertTrue(app.staticTexts["Your nightly schedule."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["7 nights · Day-ahead + live prices"].exists)
        capture("controller-seven-night-plan")
        let save = app.buttons["campaign.save"]
        for _ in 0..<8 {
            if save.exists && save.isHittable && save.frame.maxY < app.buttons["tab.home"].frame.minY { break }
            app.swipeUp()
        }
        if !save.exists { print(app.debugDescription) }
        capture("controller-nightly-editor-before-save")
        XCTAssertTrue(save.isHittable)
        capture("controller-nightly-editor-save")
        save.tap()
        XCTAssertTrue(app.buttons["Schedule saved"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["campaign.error"].exists)
    }
    func testAConnectedTeslaShowsAPictureOfItsOwnModel() {
        app.terminate()
        app.launchArguments += ["--tesla-car", "7SAYGDEE5PF000000,modely,UltraRed,Induction20"]
        app.launch()
        let picture = app.descendants(matching: .any)["vehicle.teslaRender"]
        XCTAssertTrue(picture.waitForExistence(timeout: 10))
        XCTAssertTrue(picture.label.contains("Model Y"), picture.label)
        XCTAssertTrue(picture.label.contains("charging"), picture.label)
        XCTAssertFalse(app.images["cybertruck.model"].exists, "The truck art is not shown for a Model Y")
        // Opening the app reads the car again by itself; that must not end in an error.
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3))
        capture("tesla-render")
    }

    func testTeslaAndVirtualKeepSharedChargingLayout() {
        assertSharedHomeAndChargeLayout(profile: "virtual")
        openTab("plan")
        assertLayoutElement("plan.heading")
        XCTAssertTrue(app.staticTexts["Your nightly schedule."].exists)
        capture("virtual-plan-layout")

        app.terminate()
        app.launchArguments += ["--tesla-car", "7SAYGDEE5PF000000,modely,UltraRed,Induction20", "--tesla-routine"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["vehicle.teslaRender"].waitForExistence(timeout: 10))
        assertSharedHomeAndChargeLayout(profile: "tesla")
        openTab("plan")
        assertLayoutElement("plan.heading")
        // The Tesla gets the virtual car's schedule, with its real battery in place of the test battery.
        XCTAssertTrue(app.staticTexts["Your nightly schedule."].waitForExistence(timeout: 5))
        let batteryNow = app.descendants(matching: .any)["campaign.batteryNow"]
        for _ in 0..<4 where !batteryNow.exists { app.swipeUp() }
        XCTAssertTrue(batteryNow.waitForExistence(timeout: 5))
        XCTAssertTrue(batteryNow.label.contains("64%") || app.staticTexts["64%"].exists, "Battery now shows the Tesla's own battery")
        XCTAssertFalse(app.staticTexts["Start at 20%"].exists)
        XCTAssertFalse(app.buttons["plan.teslaControls"].exists)
        capture("tesla-plan-layout")

        app.buttons["profile.currentCar"].tap()
        let virtualCar = app.buttons["Virtual Cybertruck"]
        XCTAssertTrue(virtualCar.waitForExistence(timeout: 5))
        virtualCar.tap()
        XCTAssertTrue(app.staticTexts["Your nightly schedule."].waitForExistence(timeout: 5))
        assertLayoutElement("plan.heading")
        XCTAssertFalse(app.buttons["plan.teslaControls"].exists)
        openTab("charge")
        assertReading("charge.battery", contains: "80 percent")

        app.buttons["profile.currentCar"].tap()
        let teslaCar = app.buttons["My Tesla"]
        XCTAssertTrue(teslaCar.waitForExistence(timeout: 5))
        teslaCar.tap()
        assertReading("charge.battery", contains: "64 percent")
        assertReading("charge.power", contains: "7.2 kilowatts")
        let useTesla = app.buttons["tesla.useForCharging"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: useTesla)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        // Viewing the Tesla doesn't take over charging: Stop is offered, but says why it can't act yet.
        let stop = app.buttons["tesla.stopCharging"]
        if stop.exists {
            stop.tap()
            let warning = app.alerts["Your Tesla isn't charging with SPARC yet"]
            XCTAssertTrue(warning.waitForExistence(timeout: 5))
            XCTAssertTrue(warning.buttons["Charge with this Tesla"].exists)
            warning.buttons["OK"].tap()
            XCTAssertTrue(useTesla.waitForExistence(timeout: 3), "Nothing switched")
        }
    }

    private func assertReading(_ identifier: String, contains text: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 8), .completed,
                       "Unexpected reading for \(identifier): \(String(describing: element.value))", file: file, line: line)
    }

    private func assertSharedHomeAndChargeLayout(profile: String) {
        assertLayoutElement("home.vehicleCard")
        // A Tesla gets the same Home cards as the virtual car.
        assertLayoutElement("home.savings")
        assertLayoutElement("home.rate")
        capture("\(profile)-home-layout")
        openTab("charge")
        assertLayoutElement("charge.battery")
        assertLayoutElement("charge.power")
        assertReading("charge.battery", contains: profile == "tesla" ? "64 percent" : "80 percent")
        if profile == "tesla" { assertReading("charge.power", contains: "7.2 kilowatts") }
        capture("\(profile)-charge-layout")
    }

    private func assertLayoutElement(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "Missing layout element \(identifier)", file: file, line: line)
    }

    func testCostSoFarKeepsTheKnownCostWhenSomeEnergyHasNoPrice() {
        app.terminate()
        app.launchArguments += ["--unpriced-energy"]
        app.launch()
        let tab = app.buttons["tab.charge"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let cost = app.descendants(matching: .any)["charge.costSoFar"]
        XCTAssertTrue(cost.waitForExistence(timeout: 10))
        XCTAssertTrue(cost.label.contains("$1.42+"), "The priced part still shows, marked as partial: \(cost.label)")
        let note = app.descendants(matching: .any)["charge.unpricedNote"]
        XCTAssertTrue(note.exists)
        XCTAssertTrue(note.label.contains("12.4 kWh"), note.label)
        capture("charge-unpriced-cost")
    }

    func testTeslaStopAndChargeLimitActAtOnceWithoutAskingAgain() {
        app.terminate()
        app.launchArguments += ["--tesla-car", "7SAYGDEE5PF000000,modely,UltraRed,Induction20,98"]
        app.launch()
        // Home has the same Pause as the virtual car, and for a Tesla it stops the car at once.
        let pause = app.buttons["home.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["home.chargeNow"].exists, "Nothing to start while it charges")
        pause.tap()
        XCTAssertTrue(app.buttons["home.resume"].waitForExistence(timeout: 8), "Stop acts at once and then offers Resume")
        XCTAssertFalse(app.sheets.firstMatch.exists, "No second question after Stop")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Your Tesla stopped charging."].waitForExistence(timeout: 3))
        capture("tesla-stopped")

        // The Charge tab has one button, now Start, and the charge limit.
        openTab("charge")
        XCTAssertTrue(app.buttons["tesla.startCharging"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tesla.stopCharging"].exists)

        // From an exact non-grid limit, one tap reaches 100%. There is no Send button.
        let limit = app.steppers["tesla.chargeLimit"]
        for _ in 0..<3 where !limit.isHittable { app.swipeUp() }
        XCTAssertTrue(limit.label.contains("98%") || (limit.value as? String)?.contains("98%") == true
                      || app.staticTexts["98%"].exists, "Show the actual limit reported by Tesla")
        let increase = limit.buttons["tesla.chargeLimit-Increment"]
        XCTAssertTrue(increase.isEnabled, "A partial step can reach the upper limit")
        increase.tap()
        XCTAssertTrue(app.staticTexts["Charge limit set to 100%."].waitForExistence(timeout: 10))
        XCTAssertTrue(!increase.exists || !increase.isEnabled)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send ")).firstMatch.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        capture("tesla-limit")
    }

    private func launchTesla(_ state: String, _ extra: [String] = []) {
        app.terminate()
        app.launchArguments = ["--uitesting", "--history-interface-test", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "--tesla-car", "7SAYGDEE5PF000000,modely,UltraRed,Induction20", "--tesla-state", state] + extra
        app.launch()
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
    }

    private func assertStatus(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let status = app.staticTexts["home.chargeStatus"]
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", title), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 10), .completed,
                       "Status was \(status.exists ? status.label : "missing")", file: file, line: line)
    }

    /// Every command stays on offer. One that can't work right now says why, and nothing reaches the car.
    func testTeslaCommandsThatCantWorkSayWhy() {
        let cases: [(state: String, extra: [String], status: String, button: String, warning: String)] = [
            ("unplugged", [], "Unplugged", "home.chargeNow", "Your Tesla isn't plugged in"),
            ("complete", [], "Ready", "home.chargeNow", "Your Tesla is already charged"),
            ("away", [], "Away", "home.chargeNow", "Your Tesla isn't at home"),
            ("asleep", ["--tesla-charging-only"], "Asleep", "home.resume", "Your Tesla is asleep"),
        ]
        for item in cases {
            launchTesla(item.state, item.extra)
            assertStatus(item.status)
            let button = app.buttons[item.button]
            XCTAssertTrue(button.waitForExistence(timeout: 5), item.state)
            XCTAssertTrue(button.isEnabled, "\(item.state): the command stays on offer")
            tapClearOfTabBar(button)
            let alert = app.alerts[item.warning]
            XCTAssertTrue(alert.waitForExistence(timeout: 5),
                          "\(item.state): expected \(item.warning), saw \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "no warning")")
            if item.state == "asleep" {
                XCTAssertTrue(alert.buttons["tesla.problemFix"].exists, "Offer to sign in again and allow waking")
            }
            capture("tesla-warning-\(item.state)")
            alert.buttons["OK"].tap()
            XCTAssertFalse(alert.exists)
            assertStatus(item.status)
        }
    }

    func testAnAsleepTeslaIsWokenWhenTheOwnerAllowedIt() {
        launchTesla("asleep")
        assertStatus("Asleep")
        XCTAssertTrue((app.staticTexts["home.chargeStatus"].value as? String ?? "").contains("SPARC wakes it when you tap a command."))
        app.buttons["home.resume"].tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "No warning when SPARC may wake the car")
        assertStatus("Charging")
        capture("tesla-woken-charging")
    }

    func testChargingInsightsAndIndependentNotifications() {
        launchTesla("stopped", ["--tesla-routine"])
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 8))
        app.buttons["home.settings"].tap()
        tapClearOfTabBar(app.buttons["settings.chargingInsights"])
        XCTAssertTrue(app.staticTexts["Last 7 nights"].waitForExistence(timeout: 6))
        let weekly = app.switches["insights.weekly"].firstMatch
        let daily = app.switches["insights.daily"].firstMatch
        let advice = app.switches["insights.advice"].firstMatch
        tapClearOfTabBar(weekly)
        let on = NSPredicate(format: "value == '1'")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: on, object: weekly)], timeout: 5), .completed)
        XCTAssertEqual(daily.value as? String, "0")
        XCTAssertEqual(advice.value as? String, "0")
        weekly.tap()
        let off = NSPredicate(format: "value == '0'")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: off, object: weekly)], timeout: 5), .completed)
    }

    func testTeslaSettingsShowPermissionsAndSaveHome() {
        launchTesla("stopped", ["--tesla-charging-only"])
        app.buttons["home.settings"].tap()
        tapClearOfTabBar(app.buttons["settings.teslaCar"])
        let location = app.descendants(matching: .any)["tesla.permission.location"]
        for _ in 0..<6 where !(location.exists && location.isHittable) { app.swipeUp() }
        XCTAssertTrue(location.exists)
        XCTAssertEqual(location.value as? String, "Not allowed")
        XCTAssertEqual(app.descendants(matching: .any)["tesla.permission.wake"].value as? String, "Not allowed")
        XCTAssertTrue(app.buttons["tesla.allowMore"].exists, "Offer to allow location and waking")
        XCTAssertFalse(app.buttons["tesla.setHome"].exists, "Home needs location")
        capture("tesla-settings-charging-only")

        launchTesla("stopped")
        app.buttons["home.settings"].tap()
        tapClearOfTabBar(app.buttons["settings.teslaCar"])
        let home = app.descendants(matching: .any)["tesla.home"]
        for _ in 0..<6 where !(home.exists && home.isHittable) { app.swipeUp() }
        XCTAssertTrue(home.exists)
        XCTAssertTrue(home.label.contains("Your Tesla is home now."), home.label)
        XCTAssertFalse(app.buttons["tesla.allowMore"].exists)
        capture("tesla-settings-home")
        tapClearOfTabBar(app.buttons["tesla.clearHome"])
        let setHome = app.buttons["tesla.setHome"]
        XCTAssertTrue(setHome.waitForExistence(timeout: 8))
        tapClearOfTabBar(setHome)
        XCTAssertTrue(home.waitForExistence(timeout: 8), "Home saved again")
    }

    /// The SPARC box is called SPARC until renamed; every screen shows the box's name. Reset names it SPARC
    /// again and lets the virtual car charge, while this phone stays connected.
    func testTheBoxCanBeRenamedAndReset() {
        launchTesla("stopped", ["--profile-name", "Garage"])
        app.buttons["home.settings"].tap()
        let row = app.buttons["settings.profile"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.hasPrefix("Garage"), row.label)
        row.tap()
        let field = app.textFields["profile.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Garage")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "Home Box\n")
        capture("profile-renamed")
        // Back in Settings, the row shows the new name.
        app.navigationBars.buttons.firstMatch.tap()
        let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "Home Box"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [renamed], timeout: 8), .completed, row.label)
        row.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))

        let reset = app.buttons["profile.reset"]
        for _ in 0..<4 where !(reset.exists && reset.isHittable) { app.swipeUp() }
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertTrue(reset.isEnabled)
        tapClearOfTabBar(reset)
        let confirm = app.buttons["Erase and reset"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // The Tesla sign-in is gone, so Settings shows the virtual car again, and the box is called SPARC.
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "SPARC,"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [back], timeout: 10), .completed, "Reset names the box SPARC again: \(row.label)")
        capture("profile-after-reset")
        row.tap()
        XCTAssertTrue(app.buttons["profile.disconnect"].waitForExistence(timeout: 5), "This phone stays connected after a reset")
        XCTAssertEqual(field.value as? String, "SPARC")
    }

    func testAnOfferedSoftwareUpdateCanBeScheduledFromTheBoxSettings() {
        launchTesla("stopped", ["--profile-name", "Garage", "--tesla-options", "update-available"])
        app.buttons["home.settings"].tap()
        let row = app.buttons["settings.profile"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let flagged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Update available"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [flagged], timeout: 8), .completed, "The box row shows the offer: \(String(describing: row.value))")
        XCTAssertTrue(row.label.hasPrefix("Garage"), row.label)
        row.tap()
        let open = app.buttons["profile.softwareUpdate"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        tapClearOfTabBar(open)
        let status = app.descendants(matching: .any)["update.status"]
        let offered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Update available"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [offered], timeout: 8), .completed, status.exists ? status.label : "no status")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1.1.0")).firstMatch.exists, "Shows the offered version")
        XCTAssertTrue(app.staticTexts["Faster Tesla checks"].exists || app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Faster Tesla checks")).firstMatch.exists)
        XCTAssertTrue(app.buttons["update.install"].exists)
        capture("software-update-offer")
        tapClearOfTabBar(app.buttons["update.tonight"])
        let tonight = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Installs tonight"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [tonight], timeout: 8), .completed, status.label)
        XCTAssertFalse(app.buttons["update.tonight"].exists, "Tonight is chosen once")
        XCTAssertTrue(app.buttons["update.install"].exists, "Install now stays possible")
        // Update notifications are this iPhone's own choice, apart from automatic updates.
        let notify = app.switches["update.notify"]
        for _ in 0..<4 where !(notify.exists && notify.isHittable) { app.swipeUp() }
        XCTAssertTrue(notify.waitForExistence(timeout: 5))
        XCTAssertEqual(notify.value as? String, "1")
        let automatic = app.switches["update.auto"]
        XCTAssertEqual(automatic.value as? String, "0", "Automatic updates start off")
        notify.switches.firstMatch.exists ? notify.switches.firstMatch.tap() : notify.tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: notify)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: 8), .completed)
        XCTAssertEqual(automatic.value as? String, "0", "Notifications don't change automatic updates")
        capture("software-update-tonight")
    }

    func testABoxFromBeforeSoftwareUpdatesSaysItNeedsAOneTimeUpdate() {
        launchTesla("stopped", ["--profile-name", "Garage"])
        app.buttons["home.settings"].tap()
        let row = app.buttons["settings.profile"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertEqual(row.value as? String ?? "", "", "A box from before software updates isn't flagged")
        row.tap()
        let open = app.buttons["profile.softwareUpdate"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        let legacy = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Legacy version"), object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [legacy], timeout: 8), .completed, open.label)
        tapClearOfTabBar(open)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "one-time update")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["update.install"].exists)
        XCTAssertFalse(app.buttons["update.check"].exists)
        capture("software-update-legacy")
    }

    func testTheBoxCanBeResetForANewOwner() {
        launchTesla("stopped", ["--profile-name", "Garage"])
        app.buttons["home.settings"].tap()
        let row = app.buttons["settings.profile"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let newOwner = app.buttons["profile.resetNewOwner"]
        for _ in 0..<5 where !(newOwner.exists && newOwner.isHittable) { app.swipeUp() }
        XCTAssertTrue(newOwner.waitForExistence(timeout: 5))
        XCTAssertTrue(newOwner.isEnabled)
        tapClearOfTabBar(newOwner)
        let confirm = app.buttons["Erase everything"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Reset for a new owner?"].exists)
        capture("profile-new-owner")
        confirm.tap()
        // This iPhone forgets the box, so SPARC leaves the box's profile page by itself, and the box is called SPARC.
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "SPARC,"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [back], timeout: 10), .completed, "The box is called SPARC again: \(row.label)")
    }

    private func launchSlowController() {
        app.terminate()
        app.launchArguments.append("--slow-controller-requests")
        app.launch()
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
        let ready = app.staticTexts["home.chargeStatus"]
        let confirmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Ready"), object: ready)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmed], timeout: 18), .completed,
                       "Wait for confirmed controller data before refreshing or saving")
    }

    private func pullToRefresh() {
        let page = app.scrollViews.allElementsBoundByIndex.last(where: { $0.isHittable })
        XCTAssertNotNil(page)
        guard let page else { return }
        let top = page.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.22))
        let bottom = page.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.84))
        top.press(forDuration: 0.1, thenDragTo: bottom, withVelocity: .slow, thenHoldForDuration: 0.15)
    }

    func testPullRefreshReportsCompletionAcrossTabsWithoutDisconnecting() {
        launchSlowController()
        for tab in ["home", "charge"] {
            openTab(tab)
            pullToRefresh()
            // XCTest waits for UIRefreshControl to stop animating before the drag returns.
            // Independent timed screenshots prove the in-flight Refreshing banner; here
            // verify completion and the retained canonical connection after that wait.
            let processing = app.descendants(matching: .any)["request.processing"].firstMatch
            let completed = app.descendants(matching: .any)["request.complete"].firstMatch
            XCTAssertTrue(completed.waitForExistence(timeout: 15), "Refresh completion must be visible after canonical state arrives")
            XCTAssertTrue(completed.label.contains("Updated"), completed.label)
            XCTAssertFalse(processing.exists, "Processing must finish after the real controller read")
            let connection = app.buttons[tab == "home" ? "home.connection" : "charge.connection"]
            if tab == "home" {
                XCTAssertFalse(connection.label.contains("offline") || connection.label.contains("connecting"),
                               "A completed refresh must retain a confirmed connection: \(connection.label)")
            } else {
                XCTAssertEqual(connection.label, "SPARC box connected. Open connection", "A completed refresh must retain a confirmed connection")
            }
            capture("controller-refresh-complete-\(tab)")
        }
        openTab("home")
        XCTAssertEqual(app.staticTexts["home.chargeStatus"].label, "Ready")
    }

    func testDelayedSaveShowsProcessingUntilConfirmed() {
        launchSlowController()
        openTab("plan")
        let save = app.buttons["campaign.save"]
        for _ in 0..<8 {
            if save.exists && save.isHittable && save.frame.maxY < app.buttons["tab.home"].frame.minY { break }
            app.swipeUp()
        }
        XCTAssertTrue(save.isHittable)
        save.tap()
        let processing = app.descendants(matching: .any)["request.processing"].firstMatch
        XCTAssertTrue(processing.waitForExistence(timeout: 4), "Saving must acknowledge a delayed controller request")
        XCTAssertTrue(processing.label.contains("Processing request"), processing.label)
        XCTAssertFalse(app.buttons["Schedule saved"].exists, "Do not claim success before the controller confirms the save")
        capture("controller-save-processing")
        XCTAssertTrue(app.buttons["Schedule saved"].waitForExistence(timeout: 15))
        XCTAssertFalse(processing.exists)
        XCTAssertFalse(app.staticTexts["campaign.error"].exists)
        let completed = app.descendants(matching: .any)["request.complete"].firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 3))
        XCTAssertTrue(completed.label.contains("Done"), completed.label)
        capture("controller-save-confirmed")
    }

}
