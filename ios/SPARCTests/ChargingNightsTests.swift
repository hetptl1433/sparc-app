import XCTest
@testable import SPARC

/// Savings night by night (like SPARC Admin), and the alerts that turn the Pi's notes into one-tap fixes.
final class ChargingNightsTests: XCTestCase {
    private func at(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func session(_ start: String, _ end: String?, energy: Double? = 7.2, cost: Double? = 0.2,
                         from: Double = 50, to: Double = 60, reason: String? = "limit_reached") -> HistorySession {
        var value = HistorySession(id: UUID(), date: at(start), start: at(start), departure: nil, nightDate: "2026-11-05",
                                   status: end == nil ? "active" : "complete", initialBatteryPercent: from,
                                   targetBatteryPercent: 80, batteryPercent: to, energyKWh: energy, costUSD: cost,
                                   baselineCostUSD: nil, savingsUSD: nil, savingsPercent: nil, costFinal: true,
                                   simulated: false, source: "ComEd", targetReachedByDeadline: nil)
        value.car = .tesla("1"); value.end = end.map(at); value.endReason = end == nil ? nil : reason
        value.lastObservedAt = end.map(at) ?? at(start); value.energySource = "vehicle_reported"
        return value
    }

    private func plugIn(_ time: String, exact: Bool = true) -> ChargingHabits.PlugIn {
        ChargingHabits.PlugIn(id: time, at: at(time), exact: exact, minutes: 0, batteryPercent: 50, away: false,
                              kind: "usual", usualMinutes: nil, choice: "plan", choiceBy: "auto", keptCharging: false,
                              unpluggedAt: nil)
    }

    /// Hourly prices: 10¢ in the evening, 2¢ after midnight (Chicago, CST is UTC−6).
    private var prices: [Date: Double] {
        var result: [Date: Double] = [:]
        var hour = at("2026-11-06T00:00:00Z")  // 6 PM Nov 5
        while hour < at("2026-11-06T15:00:00Z") {
            result[hour] = hour < at("2026-11-06T06:00:00Z") ? 10 : 2
            hour = hour.addingTimeInterval(3600)
        }
        return result
    }

    func testChargesBeforeNoonBelongToTheEveningBefore() {
        let nights = ChargingNight.build([session("2026-11-06T05:00:00Z", "2026-11-06T06:00:00Z"),   // 11 PM Nov 5
                                          session("2026-11-06T08:00:00Z", "2026-11-06T09:00:00Z"),   // 2 AM Nov 6
                                          session("2026-11-06T20:00:00Z", "2026-11-06T21:00:00Z")],  // 2 PM Nov 6
                                         plugIns: [])
        XCTAssertEqual(nights.map(\.night), ["2026-11-06", "2026-11-05"])
        XCTAssertEqual(nights[1].sessions.count, 2)
        XCTAssertEqual(nights[1].energyKWh ?? 0, 14.4, accuracy: 1e-9)
        XCTAssertEqual(nights[1].events.map(\.title), ["Started charging", "Reached its limit", "Started charging", "Reached its limit"])
    }

    func testSavedComparesWithChargingRightAwayAtPlugIn() throws {
        // Plugged in at 6 PM, SPARC charged 7.2 kWh at 7.2 kW from 1 AM for $0.144 (2¢).
        let charge = session("2026-11-06T07:00:00Z", "2026-11-06T08:00:00Z", energy: 7.2, cost: 0.144)
        let night = try XCTUnwrap(ChargingNight.build([charge], plugIns: [plugIn("2026-11-06T00:00:00Z")]).first)
        XCTAssertEqual(night.powerKW ?? 0, 7.2, accuracy: 1e-9)
        let comparison = try XCTUnwrap(night.comparison(prices: prices, basis: .hourlyAtPlugIn))
        XCTAssertEqual(comparison.baselineUSD, 0.72, accuracy: 1e-9)   // the same hour at 10¢
        XCTAssertEqual(comparison.savedUSD, 0.576, accuracy: 1e-9)
        XCTAssertEqual(comparison.percent ?? 0, 80, accuracy: 1e-9)
        XCTAssertEqual(night.events.first?.title, "Plugged in")
    }

    func testFixedPriceUsesAllSessionsAndOnlyMatchingFinalEnergy() throws {
        var one = session("2026-11-06T02:00:00Z", "2026-11-06T03:00:00Z", energy: 4, cost: 0.2)
        var two = session("2026-11-06T08:00:00Z", "2026-11-06T09:00:00Z", energy: 6, cost: 0.3)
        one.costComparison = .init(energyKWh: 4, fixedPriceCostUSD: 0.4)
        func compare() -> ChargingNight.Comparison? {
            ChargingNight.build([two, one], plugIns: []).first?.comparison(prices: [:])
        }
        XCTAssertNil(compare())
        two.costComparison = .init(energyKWh: 6, fixedPriceCostUSD: 0.6)
        XCTAssertEqual(try XCTUnwrap(compare()?.savedUSD), 0.5, accuracy: 1e-8)
        XCTAssertEqual(compare()?.percent, 50)
        two.costComparison?.energyKWh = 4
        XCTAssertNil(compare())
        two.costComparison?.energyKWh = 6
        two.energyPartial = true
        XCTAssertNil(compare())
        two.energyPartial = false
        two.costFinal = false
        XCTAssertNil(compare())
    }

    func testWeightedSavingsExcludesMissingCostsAndKeepsExtraCostAndCredits() throws {
        var one = session("2026-11-06T02:00:00Z", "2026-11-06T03:00:00Z", energy: 10, cost: 2)
        var two = session("2026-11-07T02:00:00Z", "2026-11-07T03:00:00Z", energy: 30, cost: -0.2)
        let missing = session("2026-11-08T02:00:00Z", "2026-11-08T03:00:00Z", energy: 90, cost: 20)
        one.costComparison = .init(energyKWh: 10, fixedPriceCostUSD: 1)
        two.costComparison = .init(energyKWh: 30, fixedPriceCostUSD: 3)
        func totals(_ sessions: [HistorySession]) -> ChargingNightTotals {
            ChargingNightTotals(ChargingNight.build(sessions, plugIns: []), prices: [:])
        }
        let all = totals([one, missing, two])
        XCTAssertEqual(all.savedNights, 2)
        XCTAssertEqual(all.energyKWh, 40)
        XCTAssertEqual(all.costUSD, 1.8)
        XCTAssertEqual(all.savedUSD, 2.2)
        XCTAssertEqual(try XCTUnwrap(all.savedPercent), 55, accuracy: 1e-8)
        XCTAssertEqual(totals([one]).savedPercent, -100)
        XCTAssertNil(totals([missing]).savedUSD)
        XCTAssertNil(totals([]).savedPercent)
        one.costComparison?.fixedPriceCostUSD = 0
        XCTAssertNil(totals([one]).savedPercent)
    }

    func testInclusiveChicagoRangesAndClockChanges() {
        let now = at("2026-03-10T02:00:00Z")
        XCTAssertEqual(SavingsWindow.week.bounds(now: now), "2026-03-03"..."2026-03-09")
        XCTAssertEqual(SavingsWindow.month.bounds(now: now).lowerBound, "2026-02-08")
        XCTAssertEqual(SavingsWindow.year.bounds(now: now).lowerBound, "2025-03-10")
        XCTAssertTrue(SavingsWindow.all.bounds(now: now).contains("2020-01-01"))
        XCTAssertEqual(SavingsWindow.custom.bounds(now: now, custom: now...now), "2026-03-09"..."2026-03-09")
        XCTAssertEqual(ChargingNight.key(at("2026-03-08T17:00:00Z")), "2026-03-08")
        XCTAssertEqual(ChargingNight.key(at("2026-11-01T17:59:59Z")), "2026-10-31")
    }

    // MARK: Siri

    func testSiriSaysWhatLastNightSavedAndTheWeekTotal() throws {
        let charge = session("2026-11-06T07:00:00Z", "2026-11-06T08:00:00Z", energy: 7.2, cost: 0.144)
        let nights = ChargingNight.build([charge], plugIns: [plugIn("2026-11-06T00:00:00Z")])
        let morning = at("2026-11-06T14:00:00Z")
        XCTAssertEqual(AppStore.savingsSentence(nights, prices: prices, period: .lastNight, now: morning, basis: .hourlyAtPlugIn),
                       "Last night SPARC charged 7.2 kilowatt-hours for $0.14 and saved $0.58 compared with hourly charging starting at plug-in.")
        XCTAssertEqual(AppStore.savingsSentence(nights, prices: prices, period: .week, now: morning, basis: .hourlyAtPlugIn),
                       "SPARC saved $0.58 compared with hourly charging starting at plug-in in the last 7 days, over 1 night, paying $0.14.")
        XCTAssertEqual(AppStore.savingsSentence(nights, prices: [:], period: .lastNight, now: morning, basis: .hourlyAtPlugIn),
                       "Last night SPARC charged 7.2 kilowatt-hours for $0.14. Savings aren't known for that night.")
        XCTAssertEqual(AppStore.savingsSentence(nights, prices: prices, period: .week, now: morning.addingTimeInterval(10 * 86_400)),
                       "No charging nights in the last 7 days.")
        XCTAssertEqual(AppStore.savingsSentence([], prices: prices, period: .lastNight, now: morning, basis: .hourlyAtPlugIn), "No charging nights yet.")
        let active = ChargingNight.build([session("2026-11-06T07:00:00Z", nil)], plugIns: [])
        XCTAssertEqual(AppStore.savingsSentence(active, prices: prices, period: .lastNight, now: morning, basis: .hourlyAtPlugIn), "Tonight's charge is still going.")
        XCTAssertEqual(AppStore.savedPhrase(-0.1), "cost $0.10 more compared with the fixed-price plan")
    }

    func testSiriDescribesTheRoutine() {
        var weekly = WeeklySchedule.default
        XCTAssertEqual(AppStore.routineSentence(weekly), "Weekdays: 80% by 7 AM.")
        weekly.days = Set(1...7)
        weekly.departureMinutes = 7 * 60 + 30
        weekly.weekend = .init(plugInMinutes: 18 * 60, departureMinutes: 10 * 60)
        XCTAssertEqual(AppStore.routineSentence(weekly), "Every day: 80% by 7:30 AM on weekdays and 10 AM on weekends.")
        weekly.days = [1, 3, 5]
        XCTAssertEqual(AppStore.routineSentence(weekly), "Monday, Wednesday and Friday: 80% by 7:30 AM.")
        weekly.enabled = false
        XCTAssertEqual(AppStore.routineSentence(weekly), "Your weekly routine is off.")
        XCTAssertEqual(AppStore.clock(0), "12 AM")
        XCTAssertEqual(AppStore.clock(12 * 60 + 5), "12:05 PM")
        XCTAssertEqual(AppStore.clock(23 * 60 + 45), "11:45 PM")
    }

    func testNoSavedFigureWithoutATimedPlugInOrAPrice() throws {
        let charge = session("2026-11-06T07:00:00Z", "2026-11-06T08:00:00Z")
        XCTAssertNil(ChargingNight.build([charge], plugIns: []).first?.comparison(prices: prices, basis: .hourlyAtPlugIn))
        XCTAssertNil(ChargingNight.build([charge], plugIns: [plugIn("2026-11-06T00:00:00Z", exact: false)]).first?.comparison(prices: prices, basis: .hourlyAtPlugIn))
        XCTAssertNil(ChargingNight.build([charge], plugIns: [plugIn("2026-11-06T00:00:00Z")]).first?.comparison(prices: [:], basis: .hourlyAtPlugIn))
        // A plug-in after SPARC started charging isn't this charge's plug-in.
        XCTAssertNil(ChargingNight.build([charge], plugIns: [plugIn("2026-11-06T07:30:00Z")]).first?.plugIn)
        // Still charging: nothing to compare yet.
        let active = session("2026-11-06T07:00:00Z", nil)
        XCTAssertNil(ChargingNight.build([active], plugIns: [plugIn("2026-11-06T00:00:00Z")]).first?.comparison(prices: prices, basis: .hourlyAtPlugIn))
    }

    func testHoursMarkWhenSPARCCharged() throws {
        let charge = session("2026-11-06T07:30:00Z", "2026-11-06T08:00:00Z")
        let night = try XCTUnwrap(ChargingNight.build([charge], plugIns: []).first)
        let hours = night.hours(prices: prices)
        XCTAssertEqual(hours.first?.start, at("2026-11-06T00:00:00Z"))  // 6 PM
        XCTAssertEqual(hours.count, 14)                                 // to 8 AM
        XCTAssertEqual(hours.first { $0.start == at("2026-11-06T07:00:00Z") }?.charging ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(hours.filter { $0.charging > 0 }.count, 1)
        XCTAssertEqual(night.priceDays, ["2026-11-05", "2026-11-06"])
    }

    func testNotesKeepPricesAndPlugInsAfterThePiForgetsThem() throws {
        var notes = ChargingNightNotes()
        notes.add([plugIn("2026-11-06T00:00:00Z")])
        notes.add([plugIn("2026-11-06T00:00:00Z"), plugIn("2026-11-07T00:00:00Z")])
        XCTAssertEqual(notes.plugIns.count, 2)
        notes.prices[Int(at("2026-11-06T00:00:00Z").timeIntervalSince1970)] = 4.2
        let data = try JSONEncoder().encode(notes)
        let back = try JSONDecoder().decode(ChargingNightNotes.self, from: data)
        XCTAssertEqual(back.priceMap[at("2026-11-06T00:00:00Z")], 4.2)
        var old = back
        old.trim(now: at("2027-06-01T00:00:00Z"))
        XCTAssertTrue(old.prices.isEmpty)
        XCTAssertTrue(old.plugIns.isEmpty)
    }

    // MARK: Alerts from the Pi's notes

    func testTheCarLimitNoteOffersToRaiseTheLimit() {
        let alert = BoxAlerts.routine("Your Tesla stopped at its own charge limit (70%). To charge to 80%, raise the limit in the Tesla app.",
                                      wakeAllowed: true)
        XCTAssertEqual(alert?.id, "routine.limit")
        XCTAssertEqual(alert?.action, .setLimit(80))
        XCTAssertEqual(alert?.detail, "Your Tesla stopped at 70%")
    }

    func testTheWakeNoteSaysItOnceAndAwayHasNoButton() {
        let wake = "SPARC isn't allowed to wake your Tesla, so it keeps charging instead of pausing for cheaper hours."
        XCTAssertNil(BoxAlerts.routine(wake, wakeAllowed: false))  // the permission alert already says it
        XCTAssertEqual(BoxAlerts.routine(wake, wakeAllowed: nil)?.action, .allowTeslaAccess)
        let away = BoxAlerts.routine("Your Tesla is away from home, so SPARC leaves its charging to you.", wakeAllowed: true)
        XCTAssertNil(away?.action)
        XCTAssertEqual(away?.dismissible, true)
        XCTAssertEqual(BoxAlerts.routine("Tesla did not answer.", wakeAllowed: true)?.action, .checkTesla)
    }

    func testHiddenAlertsComeBackAfterAWeek() {
        let alert = BoxAlert(id: "tesla.wake", symbol: "moon", title: "Allow waking", dismissible: true)
        let now = at("2026-11-06T00:00:00Z")
        let raw = HiddenAlerts.encode([alert.id: now], now: now)
        XCTAssertTrue(HiddenAlerts.isHidden(alert, in: raw, now: now.addingTimeInterval(86_400)))
        XCTAssertFalse(HiddenAlerts.isHidden(alert, in: raw, now: now.addingTimeInterval(8 * 86_400)))
        let required = BoxAlert(id: "tesla.key", symbol: "key", title: "Approve")
        XCTAssertFalse(HiddenAlerts.isHidden(required, in: HiddenAlerts.encode([required.id: now], now: now), now: now))
    }
}
