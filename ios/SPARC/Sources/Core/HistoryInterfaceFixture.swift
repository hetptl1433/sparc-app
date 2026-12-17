#if DEBUG
import Foundation

/// Deterministic interface-test data. Never used by a normal launch or a release build.
actor HistoryInterfaceFixture: ControllerClient {
    static let now = ISO8601DateFormatter().date(from: "2026-11-06T15:00:00Z")!
    private var campaign: CampaignSchedule
    private let requestDelay: Duration
    /// `--tesla-car VIN,model,paint,wheels[,charge_limit]`: a connected and approved Tesla.
    private var teslaCar: [String]?
    /// `--profile-name NAME`: the SPARC box's name (SPARC when absent).
    private var profileName: String?
    /// How many times this phone asked the Pi to reset or to forget it.
    private(set) var resets = 0, forgets = 0, newOwnerResets = 0
    private var activeMode: ControllerConnectionMode
    /// `--tesla-state charging|stopped|unplugged|complete|asleep|away`: what the fixed Tesla is doing.
    private var teslaState = "charging"
    private var teslaAsleep = false
    private var teslaAtHome: Bool? = true
    private var teslaHomeSet = true
    /// `--tesla-charging-only`: the owner allowed charging only, not location or waking.
    private let teslaExtras: Bool
    /// `--tesla-options location-off,own-schedule,no-home`: Location left out at sign-in, the car's own Scheduled
    /// Charging on, no home saved yet (as at setup).
    private let teslaLocationOff: Bool
    private let teslaOwnSchedule: Bool
    /// `--tesla-options signed-out` (no `--tesla-car`): a box as a new owner finds it, Tesla ready on the box but no
    /// account signed in; `no-tesla`: a box without the Tesla files. Without either, no car links are sent.
    private let teslaSignedOut: Bool
    private let teslaMissing: Bool
    /// `--tesla-options routine-limit,key-unpaired`: the Pi says the car stopped at its own lower limit; SPARC's key
    /// isn't approved in the Tesla app yet.
    private let routineLimit: Bool
    private let keyUnpaired: Bool
    private var teslaHomeLabel: String?
    private var teslaLimit = 80.0
    /// `--unpriced-energy`: part of the session was charged while the Pi had no electricity prices.
    private let unpricedEnergy: Bool
    /// `--tesla-routine`: the Pi runs the nightly schedule on the active Tesla, as current Pi software does.
    private let teslaRoutine: Bool
    /// `--charging-question routine|unusual`: the Pi asks about the Tesla's latest plug-in (with `--tesla-routine`).
    private var chargingQuestion: String?
    private var habits = HistoryInterfaceFixture.fixtureHabits
    /// `--tesla-options update-available`: SPARC Admin offered this box SPARC 1.1.0. Without it the box predates
    /// software updates, as the deployed boxes do.
    private var update: (status: String, decision: String?, notify: Bool, auto: Bool, minutes: Int)?
    /// The routine as last saved, so the Plan shows what was saved.
    private var savedWeekly: WeeklySchedule?
    init(requestDelay: Duration = .zero, teslaCar: String? = nil, unpricedEnergy: Bool = false,
         teslaState: String? = nil, teslaExtras: Bool = true, teslaRoutine: Bool = false, profileName: String? = nil,
         chargingQuestion: String? = nil, teslaOptions: Set<String> = []) {
        self.requestDelay = requestDelay
        teslaLocationOff = teslaOptions.contains("location-off")
        teslaOwnSchedule = teslaOptions.contains("own-schedule")
        teslaSignedOut = teslaOptions.contains("signed-out")
        teslaMissing = teslaOptions.contains("no-tesla")
        routineLimit = teslaOptions.contains("routine-limit")
        keyUnpaired = teslaOptions.contains("key-unpaired")
        self.chargingQuestion = ["routine", "unusual"].contains(chargingQuestion ?? "") ? chargingQuestion : nil
        self.teslaRoutine = teslaRoutine
        self.profileName = profileName
        self.unpricedEnergy = unpricedEnergy
        self.teslaExtras = teslaExtras
        switch teslaState {
        // A car left plugged in reports Stopped when it falls asleep.
        case "asleep": self.teslaState = "stopped"; teslaAsleep = true; teslaAtHome = nil
        case "away": self.teslaState = "unplugged"; teslaAtHome = false
        case let state? where ["charging", "stopped", "unplugged", "complete"].contains(state): self.teslaState = state
        default: break
        }
        if !teslaExtras || teslaOptions.contains("location-off") { teslaAtHome = nil }
        if !teslaExtras || teslaOptions.contains("no-home") { teslaHomeSet = false; teslaAtHome = nil }
        let car = teslaCar.map { $0.components(separatedBy: ",") }.flatMap { (4...5).contains($0.count) ? $0 : nil }
        self.teslaCar = car
        activeMode = car == nil ? .virtual : .tesla
        if let car, car.count == 5, let limit = Double(car[4]), (50...100).contains(limit) {
            teslaLimit = limit
        }
        func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        campaign = CampaignSchedule(campaignId: "interface-test", startDate: "2026-11-05", nights: 7,
                                    startMinutes: 1320, departureMinutes: 420, initialBatteryPercent: 20,
                                    targetBatteryPercent: 80, screenSleepMinutes: 5, strategy: "day_ahead_live",
                                    timezone: "America/Chicago", enabled: true, revision: 1,
                                    firstStart: date("2026-11-06T04:00:00Z"), finalDeparture: date("2026-11-12T13:00:00Z"),
                                    currentSessionId: "interface-test:2026-11-05", phase: "betweenNights",
                                    nextStart: date("2026-11-07T04:00:00Z"),
                                    current: CampaignCurrentSession(start: date("2026-11-06T04:00:00Z"),
                                                                    departure: date("2026-11-06T13:00:00Z"),
                                                                    initialBatteryPercent: 20, targetBatteryPercent: 80,
                                                                    finalizedAt: date("2026-11-06T13:06:00Z")))
        // `--tesla-options no-campaign`: no research campaign, so the Plan shows the weekly routine.
        if teslaOptions.contains("no-campaign") { campaign.enabled = false }
        if teslaOptions.contains("update-available") {
            update = (status: "available", decision: nil, notify: true, auto: false, minutes: 1380)
        }
        if teslaOptions.contains("legacy-habits") {
            habits.alerts = nil
            habits.insights = nil
        }
    }
    private func pauseForInterfaceTest() async throws {
        if requestDelay > .zero { try await Task.sleep(for: requestDelay) }
    }
    func fetchChargeForecast(fixedStartMinutes: Int?) async throws -> ControllerChargeForecast {
        let firstHour = Self.now.addingTimeInterval(13 * 3600)
        let nextHour = firstHour.addingTimeInterval(3600)
        let midnight = nextHour.addingTimeInterval(3600)
        let departure = midnight.addingTimeInterval(7 * 3600)
        return ControllerChargeForecast(
            generatedAt: firstHour, dayEnd: midnight, includesDelivery: true,
            hours: [.init(start: firstHour, priceCents: 3.2), .init(start: nextHour, priceCents: 1.3)],
            planUpdatedAt: firstHour, reason: "price_plan", manualState: nil, plannedCostUSD: 0.13,
            intervals: [.init(start: nextHour, end: midnight)],
            comparison: .init(energyKWh: 10, deadline: departure, plannedCostUSD: 0.13, fixedPriceCostUSD: 1.12,
                              fixedStartCostUSD: 0.32, fixedStartStatus: "priced", fixedStartAt: firstHour))
    }
    func fetchSettings() async throws -> ControllerSettings {
        try await pauseForInterfaceTest()
        var weekly = WeeklySchedule.default; weekly.enabled = false
        var settings = ControllerSettings(weekly: savedWeekly ?? weekly, today: nil, virtualCarEnabled: true, campaign: campaign)
        settings.profile = ControllerProfile(name: profileName ?? BoxName.defaultName)
        if let car = teslaCar {
            let vehicle = ControllerConnections.Tesla.Vehicle(
                id: "1", vin: car[0], displayName: "My Tesla",
                look: .init(carType: car[1], exteriorColor: car[2], wheelType: car[3], trimBadging: "74d"))
            let complete = teslaState == "complete"
            var reading = ControllerConnections.Tesla.ChargeState(batteryPercent: complete ? teslaLimit : 64,
                                                                  pluggedIn: teslaState != "unplugged",
                                                                  powerKW: teslaState == "charging" ? 7.2 : 0, state: teslaState,
                                                                  updatedAt: teslaAsleep ? Self.now.addingTimeInterval(-3 * 3600) : Self.now,
                                                                  vehicleName: "My Tesla", source: "TeslaFleetAPI",
                                                                  timestampSource: "vehicle", stale: teslaAsleep, targetPercent: teslaLimit)
            reading.asleep = teslaAsleep
            reading.parked = true
            reading.atHome = teslaAtHome
            if teslaAtHome == false { reading.homeDistanceMeters = 3400 }
            if teslaOwnSchedule { reading.carSchedule = .init(chargingMode: "startAt", startMinutes: 1380, departureMinutes: 450) }
            settings.connections = ControllerConnections(revision: 1, mode: .tesla, activeMode: activeMode,
                virtual: .init(model: .cybertruck, batteryPercent: 20, pluggedIn: true),
                smartPlug: .init(address: nil, vehicleSource: .tesla, status: "not_configured"),
                tesla: .init(configured: true, authorized: true, status: "connected", vehicleName: "My Tesla", error: nil,
                             vehicleId: "1", vehicles: [vehicle],
                             keyPairingURL: keyUnpaired ? URL(string: "https://www.tesla.com/_ak/sparc.example") : nil,
                             commandsReady: !keyUnpaired, keyPaired: !keyUnpaired,
                             chargeState: reading, permissions: .init(location: teslaExtras && !teslaLocationOff, wake: teslaExtras),
                             homeSet: teslaHomeSet,
                             home: teslaHomeSet ? .init(source: teslaHomeLabel == nil ? "car" : "address", label: teslaHomeLabel) : nil))
        } else if teslaSignedOut || teslaMissing {
            settings.connections = ControllerConnections(revision: 1, mode: .virtual, activeMode: .virtual,
                virtual: .init(model: .cybertruck, batteryPercent: 20, pluggedIn: true),
                smartPlug: .init(address: nil, vehicleSource: .virtual, status: "not_configured"),
                tesla: .init(configured: teslaSignedOut, authorized: false, status: teslaSignedOut ? "not_authorized" : "not_configured",
                             vehicleName: nil, error: nil, vehicleId: nil, vehicles: nil, keyPairingURL: nil,
                             commandsReady: nil, keyPaired: nil, chargeState: nil))
        }
        return settings
    }
    func fetchSnapshot() async throws -> ChargeSnapshot {
        try await pauseForInterfaceTest()
        var value = ChargeSnapshot.demo(now: Self.now)
        value.state = .complete; value.batteryPercent = 80; value.powerKW = 0
        value.energyKWh = 60 / 0.9; value.estimatedCost = 1.42; value.currentRateCents = -0.2
        value.realPricing = true; value.rateAvailable = true; value.costAvailable = true
        if unpricedEnergy { value.costAvailable = false; value.costFinal = false; value.unpricedEnergyKWh = 12.4 }
        if teslaRoutine, teslaCar != nil, activeMode == .tesla {
            // The Pi's Tesla snapshot: the car's own battery and power, the routine's target and deadline.
            let complete = teslaState == "complete"
            value.state = teslaState == "charging" ? .charging : teslaState == "unplugged" ? .unplugged : complete ? .complete : .waiting
            value.batteryPercent = complete ? Int(teslaLimit) : 64
            value.powerKW = teslaState == "charging" ? 7.2 : 0
            value.energyKWh = 0; value.estimatedCost = 0
            value.vehicleName = "My Tesla"; value.virtualCar = false; value.source = "TeslaFleetAPI"
            value.manualOnly = false; value.scheduleAvailable = true; value.targetAvailable = true
            value.telemetryStale = teslaAsleep
            if routineLimit, teslaLimit < 90 {
                value.routineIssue = "Your Tesla stopped at its own charge limit (\(Int(teslaLimit))%). To charge to 90%, raise the limit in the Tesla app."
            }
            if let kind = chargingQuestion {
                value.chargingQuestion = ChargingQuestion(id: "0123456789ab", kind: kind, pluggedInAt: Self.now.addingTimeInterval(-120),
                                                          usualMinutes: kind == "unusual" ? 1125 : 1110,
                                                          askedAt: Self.now.addingTimeInterval(-60),
                                                          decideAt: kind == "routine" ? Self.now.addingTimeInterval(540) : nil)
            }
        }
        return value
    }

    func fetchChargingHabits() async throws -> ChargingHabits {
        try await pauseForInterfaceTest()
        return habits
    }
    func saveChargingHabits(plugInMinutes: Int?) async throws -> ChargingHabits {
        try await pauseForInterfaceTest()
        habits.answer = plugInMinutes.map { ChargingHabits.Answer(plugInMinutes: $0, answeredAt: Self.now) }
        return habits
    }
    func saveChargingAlert(vehicle: String, alert: ChargingAlert, enabled: Bool) async throws -> ChargingHabits {
        switch alert {
        case .daily: habits.alerts?.daily = enabled
        case .weekly: habits.alerts?.weekly = enabled
        case .advice: habits.alerts?.advice = enabled
        }
        return habits
    }
    func answerChargingQuestion(id: String, choice: ChargingChoice) async throws -> ChargeSnapshot? {
        try await pauseForInterfaceTest()
        chargingQuestion = nil
        teslaState = choice == .chargeNow ? "charging" : "stopped"
        return nil
    }

    private static var fixtureHabits: ChargingHabits {
        func plugIn(_ id: String, _ hoursAgo: Double, minutes: Int, kind: String, choice: String?, by: String?, kept: Bool = false) -> ChargingHabits.PlugIn {
            ChargingHabits.PlugIn(id: id, at: now.addingTimeInterval(-hoursAgo * 3600), exact: true, minutes: minutes, batteryPercent: 58,
                                  away: false, kind: kind, usualMinutes: 1125, choice: choice, choiceBy: by, keptCharging: kept,
                                  unpluggedAt: now.addingTimeInterval(-hoursAgo * 3600 + 13 * 3600))
        }
        let insights = ChargingInsights(asOf: now, days: 17,
            learned: .init(tomorrowPercent: 23, dailyPercent: 21, budgetPercent: 30, weeklyKWh: 110.2),
            weekly: .init(energyKWh: 112, costUSD: 4.12, savedUSD: 5.30))
        return ChargingHabits(alerts: .init(version: 1, advice: false, daily: false, weekly: false, linked: true),
                              insights: insights, vehicleId: "1",
                              answer: .init(plugInMinutes: 1110, answeredAt: now.addingTimeInterval(-14 * 86400)),
                              usual: .init(weeknight: .init(minutes: 1125, toleranceMinutes: 60, plugIns: 9, source: "learned"),
                                           weekend: .init(minutes: 1290, toleranceMinutes: 90, plugIns: 4, source: "learned")),
                              plugIns: [plugIn("aaaaaaaaaaa1", 14.7, minutes: 1122, kind: "usual", choice: "plan", by: "auto"),
                                        plugIn("aaaaaaaaaaa2", 38.5, minutes: 1131, kind: "usual", choice: "charge_now", by: "user"),
                                        plugIn("aaaaaaaaaaa3", 57, minutes: 120, kind: "unusual", choice: nil, by: nil, kept: true)],
                              question: nil)
    }
    func fetchHistory(cursor: Int?) async throws -> ControllerHistoryPage {
        let first = HistorySession(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                                   date: campaign.firstStart, start: campaign.firstStart,
                                   departure: campaign.firstStart.addingTimeInterval(9 * 3600),
                                   nightDate: "2026-11-05", status: "complete", initialBatteryPercent: 20,
                                   targetBatteryPercent: 80, batteryPercent: 80, energyKWh: 60 / 0.9,
                                   costUSD: 1.42, baselineCostUSD: 1.12, savingsUSD: -0.30,
                                   savingsPercent: -26.7857, costFinal: true, simulated: true, source: "ComEd",
                                   targetReachedByDeadline: true)
        var missing = first
        missing.id = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        missing.date = first.date.addingTimeInterval(-86400); missing.start = missing.date
        missing.departure = first.departure?.addingTimeInterval(-86400); missing.nightDate = "2026-11-04"
        missing.status = "incomplete"; missing.costUSD = nil; missing.baselineCostUSD = nil
        missing.savingsUSD = nil; missing.savingsPercent = nil; missing.costFinal = false
        missing.targetReachedByDeadline = false; missing.provisional = true
        let days = (2...8).map { value in
            HistoryDay(date: "2026-11-0\(value)", energyKWh: value == 5 ? 60 / 0.9 : 0,
                       costUSD: value == 5 ? 1.42 : 0, baselineCostUSD: value == 5 ? 1.12 : 0,
                       savingsUSD: value == 5 ? -0.30 : 0, sessionCount: value == 5 ? 1 : 0)
        }
        return ControllerHistoryPage(schemaVersion: 1, generatedAt: Self.now, timezone: "America/Chicago",
                                     costScope: "electricity_supply", benchmark: "immediate_same_energy",
                                     week: HistoryWeek(start: "2026-11-02", end: "2026-11-09", energyKWh: 60 / 0.9,
                                                       costUSD: 1.42, baselineCostUSD: 1.12, savingsUSD: -0.30,
                                                       savingsPercent: -26.7857, pricedSessions: 1, unpricedSessions: 0,
                                                       provisional: false, days: days), sessions: [first, missing])
    }
    func saveCampaign(_ value: CampaignUpdate) async throws {
        try value.validate()
        try await pauseForInterfaceTest()
        campaign.revision += 1; campaign.targetBatteryPercent = value.targetBatteryPercent
        campaign.enabled = value.enabled; campaign.departureMinutes = value.departureMinutes
    }
    func saveWeekly(_ value: WeeklySchedule) async throws {
        try await pauseForInterfaceTest()
        savedWeekly = value
    }
    func saveToday(_ value: TodayOverride?) async throws {}
    func command(_ command: String) async throws {}
    // With `--tesla-car`, reading the car again just keeps the fixed reading above.
    func refreshTesla() async throws {
        if teslaCar == nil { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
    }
    func selectTeslaVehicle(_ vehicleId: String) async throws {}
    func activateConnection(_ mode: ControllerConnectionMode) async throws {
        activeMode = mode
    }
    /// The fixed Tesla obeys at once, so the controls can be tried without a car. Like the Pi, it wakes an
    /// asleep car first only when the owner allowed it, and refuses a charge it can't start.
    func teslaCommand(_ command: TeslaChargeCommand, value: Int?) async throws {
        guard teslaCar != nil else { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
        try command.validate(value: value)
        try await pauseForInterfaceTest()
        if teslaAsleep {
            guard teslaExtras else { throw ControllerConnectionError.unavailable("Your Tesla is asleep. Open the Tesla app to wake it.") }
            teslaAsleep = false; teslaAtHome = teslaHomeSet ? true : nil
        }
        switch command {
        case .start:
            if teslaState == "unplugged" { throw ControllerConnectionError.unavailable("Your Tesla isn't plugged in. Plug it in to start charging.") }
            teslaState = "charging"
        case .stop: teslaState = "stopped"
        case .setLimit: teslaLimit = Double(value ?? 80)
        }
    }
    func teslaAction(_ action: TeslaAction) async throws {
        guard teslaCar != nil else { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
        try await pauseForInterfaceTest()
        switch action {
        case .wake:
            guard teslaExtras else { throw ControllerConnectionError.unavailable("SPARC needs permission to wake your Tesla.") }
            teslaAsleep = false; teslaAtHome = teslaHomeSet ? true : nil
        case .setHome:
            guard teslaExtras, !teslaLocationOff else { throw ControllerConnectionError.unavailable("SPARC needs permission to see where your Tesla is.") }
            teslaHomeSet = true; teslaAtHome = true; teslaHomeLabel = nil
        case .clearHome: teslaHomeSet = false; teslaAtHome = nil
        }
    }
    func setTeslaHome(_ place: HomePlace) async throws {
        guard teslaCar != nil else { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
        try place.validate()
        try await pauseForInterfaceTest()
        teslaHomeSet = true; teslaHomeLabel = place.cleanLabel
        teslaAtHome = teslaExtras && !teslaLocationOff ? true : nil
    }
    func fetchTeslaHistory(vehicleId: String, cursor: Int?) async throws -> ControllerHistoryPage {
        guard teslaCar != nil else { return try await fetchHistory(cursor: cursor) }
        try await pauseForInterfaceTest()
        return Self.teslaPage(vehicleId: vehicleId)
    }

    /// ComEd-like supply prices: dear in the evening, cheap after midnight, below zero around 3 AM.
    static func fixtureCents(_ hour: Date) -> Double {
        let calendar = ComEdDeliveryClass.calendar
        let clock = calendar.component(.hour, from: hour), day = calendar.component(.day, from: hour)
        let base: Double = switch clock {
        case 17...20: 6.4
        case 21...23: 3.6
        case 2...3: -0.4
        case 0...5: 1.8
        case 6...9: 4.1
        default: 4.6
        }
        return ((base + Double(day % 3) * 0.3) * 10).rounded() / 10
    }

    func fetchRates(day: String) async throws -> ControllerRatePage {
        try await pauseForInterfaceTest()
        let calendar = ComEdDeliveryClass.calendar
        guard let start = CampaignUpdate.date(day), let next = calendar.date(byAdding: .day, value: 1, to: start) else {
            throw ControllerConnectionError.invalidMessage
        }
        var hours: [ControllerRatePage.Hour] = []
        var at = start
        while at < next {
            let status = at.addingTimeInterval(3600) <= Self.now ? "settled" : at <= Self.now ? "current" : "dayAhead"
            hours.append(.init(start: at, supplyCents: Self.fixtureCents(at), status: status))
            at = at.addingTimeInterval(3600)
        }
        return ControllerRatePage(schemaVersion: 1, source: "ComEd", timezone: "America/Chicago", day: day,
                                  generatedAt: Self.now, currentSupplyCents: Self.fixtureCents(ChargingNight.floorHour(Self.now)),
                                  observedAt: Self.now, hours: hours)
    }

    /// Four recent nights and three older ones so every Savings preset has a distinct total.
    private static func teslaPage(vehicleId: String) -> ControllerHistoryPage {
        func at(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        func session(_ number: Int, _ start: String, _ end: String, kw: Double, from: Double, to: Double, reason: String) -> HistorySession {
            let begin = at(start), finish = at(end)
            var energy = 0.0, cost = 0.0, hour = begin
            while hour < finish {
                let next = min(finish, ChargingNight.floorHour(hour).addingTimeInterval(3600))
                let kwh = next.timeIntervalSince(hour) / 3600 * kw
                energy += kwh; cost += kwh * fixtureCents(ChargingNight.floorHour(hour)) / 100
                hour = next
            }
            var value = HistorySession(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-1000000000%02d", number))!,
                                       date: begin, start: begin, departure: nil, nightDate: ComEdDeliveryClass.day(begin),
                                       status: "complete", initialBatteryPercent: from, targetBatteryPercent: 80, batteryPercent: to,
                                       energyKWh: (energy * 10).rounded() / 10, costUSD: (cost * 100).rounded() / 100,
                                       baselineCostUSD: nil, savingsUSD: nil, savingsPercent: nil, costFinal: true,
                                       simulated: false, source: "ComEd", targetReachedByDeadline: nil)
            value.car = .tesla(vehicleId); value.vehicleName = "My Tesla"; value.end = finish; value.endReason = reason
            value.lastObservedAt = finish; value.energySource = "vehicle_reported"
            if let kWh = value.energyKWh {
                value.costComparison = .init(energyKWh: kWh, fixedPriceCostUSD: kWh * 0.08413)
            }
            return value
        }
        let recent = [
            session(1, "2026-11-06T07:00:00Z", "2026-11-06T10:15:00Z", kw: 7.2, from: 47, to: 80, reason: "limit_reached"),
            session(2, "2026-11-05T00:31:00Z", "2026-11-05T03:40:00Z", kw: 7.2, from: 50, to: 80, reason: "limit_reached"),
            session(3, "2026-11-04T08:00:00Z", "2026-11-04T09:40:00Z", kw: 7.2, from: 66, to: 80, reason: "limit_reached"),
            session(4, "2026-11-04T05:00:00Z", "2026-11-04T06:20:00Z", kw: 7.2, from: 52, to: 66, reason: "stopped"),
            session(5, "2026-11-03T08:10:00Z", "2026-11-03T11:00:00Z", kw: 7.2, from: 42, to: 80, reason: "limit_reached"),
        ]
        let days = (2...8).map { value -> HistoryDay in
            let date = "2026-11-0\(value)"
            let list = recent.filter { $0.nightDate == date }
            return HistoryDay(date: date, energyKWh: list.reduce(0) { $0 + ($1.energyKWh ?? 0) },
                              costUSD: list.isEmpty ? nil : list.reduce(0) { $0 + ($1.costUSD ?? 0) },
                              baselineCostUSD: nil, savingsUSD: nil, sessionCount: list.count)
        }
        let week = HistoryWeek(start: "2026-11-02", end: "2026-11-09", energyKWh: recent.reduce(0) { $0 + ($1.energyKWh ?? 0) },
                               costUSD: recent.reduce(0) { $0 + ($1.costUSD ?? 0) }, baselineCostUSD: nil, savingsUSD: nil,
                               savingsPercent: nil, pricedSessions: recent.count, unpricedSessions: 0, provisional: false, days: days)
        // Synthetic older plan costs are fixture data only, never used as a tariff lookup.
        let sessions = recent + [
            session(6, "2026-10-24T08:00:00Z", "2026-10-24T11:00:00Z", kw: 7.2, from: 50, to: 80, reason: "limit_reached"),
            session(7, "2026-10-03T04:00:00Z", "2026-10-03T08:00:00Z", kw: 7.2, from: 40, to: 80, reason: "limit_reached"),
            session(8, "2025-10-08T08:00:00Z", "2025-10-08T10:00:00Z", kw: 7.2, from: 60, to: 80, reason: "limit_reached"),
        ]
        return ControllerHistoryPage(schemaVersion: 1, generatedAt: now, timezone: "America/Chicago", costScope: "electricity_supply",
                                     benchmark: "none", week: week, sessions: sessions, nextCursor: nil, car: .tesla(vehicleId))
    }
    func saveProfile(name: String) async throws {
        try await pauseForInterfaceTest()
        profileName = BoxName.clean(name).flatMap { $0 == BoxName.defaultName ? nil : $0 }
    }
    func forgetThisPhone() async throws { forgets += 1 }
    /// A box with remote access, not yet turned on.
    private var remote = RemoteLinkStatus.off
    func remoteStatus() async throws -> RemoteLinkStatus { remote }
    func remoteLink(config: CloudConfig, code: String) async throws -> RemoteLinkStatus {
        remote = RemoteLinkStatus(linked: true, boxId: "9b2f8c1e-3d4a-4f6b-8a7c-1e2d3f4a5b6c", connected: true, error: nil)
        return remote
    }
    func remoteUnlink() async throws -> RemoteLinkStatus { remote = .off; return remote }
    /// Like the Pi: the Tesla sign-in goes, the box is called SPARC again and the virtual car charges.
    func resetController() async throws {
        try await pauseForInterfaceTest()
        resets += 1
        profileName = nil; teslaCar = nil; activeMode = .virtual
    }
    /// Like the Pi: a reset that also forgets every phone and the charging history.
    func resetControllerForNewOwner() async throws {
        try await resetController()
        newOwnerResets += 1
    }

    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus {
        try await pauseForInterfaceTest()
        guard var update else { throw ControllerConnectionError.unavailable(SoftwareUpdateRequest.legacyMessage) }
        switch request {
        case .status, .check: break
        case .request: throw ControllerConnectionError.unavailable("That release isn't available for this SPARC box.")
        case let .decide(_, choice):
            switch choice {
            case .install, .tonight: update.status = "scheduled"; update.decision = choice.rawValue
            case .later: update.decision = "later"
            case .decline: update.status = "upToDate"; update.decision = nil
            }
        case let .setAuto(enabled, minutes): update.auto = enabled; update.minutes = minutes ?? update.minutes
        case let .setNotify(enabled): update.notify = enabled
        }
        self.update = update
        let offer = update.status == "upToDate" ? "null" : """
            {"offerId": "interface-offer-1", "releaseId": "sparc-pi-1.1.0-pi5", "version": "1.1.0", "channel": "stable",
             "notes": ["Faster Tesla checks", "Software updates from the app"], "size": 241664,
             "publishedAt": "2026-11-05T18:00:00Z", "expiresAt": "2027-02-05T18:00:00Z",
             "digest": "\(String(repeating: "ab", count: 32))", "restartSeconds": 60, "status": "active",
             "compatible": true, "reason": null, "minApp": "0.3.5"}
            """
        let decision = update.decision.map { #"{"decision": "\#($0)", "at": "2026-11-06T15:00:00Z", "by": "iPhone", "remindAt": null}"# } ?? "null"
        let json = """
            {"softwareUpdate": {"version": 1, "status": "\(update.status)",
             "box": {"board": "pi5", "boardName": "Raspberry Pi 5",
                     "installed": {"releaseId": "sparc-pi-1.0.0-pi5", "version": "1.0.0", "counter": 1, "channel": "stable",
                                   "publishedAt": "2026-10-20T18:00:00Z"},
                     "legacyCode": "cb901b6", "updaterReady": true, "previous": null},
             "offer": \(offer), "requestable": null, "request": null, "decision": \(decision), "job": null, "lastResult": null,
             "lastCheck": "2026-11-06T14:55:00Z", "lastCheckOk": true,
             "auto": {"enabled": \(update.auto), "preferredMinutes": \(update.minutes)}, "notify": \(update.notify)}}
            """
        return try SoftwareUpdateRequest.decode(try ControllerJSON.decoder.decode([String: WireValue].self, from: Data(json.utf8)))
    }
}
#endif
