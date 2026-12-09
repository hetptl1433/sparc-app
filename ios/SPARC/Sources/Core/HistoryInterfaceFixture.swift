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
    private var teslaHomeLabel: String?
    private var teslaLimit = 80.0
    /// `--unpriced-energy`: part of the session was charged while the Pi had no electricity prices.
    private let unpricedEnergy: Bool
    /// `--tesla-routine`: the Pi runs the nightly schedule on the active Tesla, as current Pi software does.
    private let teslaRoutine: Bool
    /// `--charging-question routine|unusual`: the Pi asks about the Tesla's latest plug-in (with `--tesla-routine`).
    private var chargingQuestion: String?
    private var habits = HistoryInterfaceFixture.fixtureHabits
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
    }
    private func pauseForInterfaceTest() async throws {
        if requestDelay > .zero { try await Task.sleep(for: requestDelay) }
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
                             vehicleId: "1", vehicles: [vehicle], keyPairingURL: nil, commandsReady: true, keyPaired: true,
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
        return ChargingHabits(answer: .init(plugInMinutes: 1110, answeredAt: now.addingTimeInterval(-14 * 86400)),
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
        try await fetchHistory(cursor: cursor)
    }
    func saveProfile(name: String) async throws {
        try await pauseForInterfaceTest()
        profileName = BoxName.clean(name).flatMap { $0 == BoxName.defaultName ? nil : $0 }
    }
    func forgetThisPhone() async throws { forgets += 1 }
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
}
#endif
