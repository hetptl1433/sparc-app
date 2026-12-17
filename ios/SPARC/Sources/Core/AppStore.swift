import Foundation
import Combine
import AuthenticationServices
import UIKit

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var snapshot: ChargeSnapshot
    @Published private(set) var weekly: WeeklySchedule
    @Published private(set) var today: TodayOverride?
    @Published private(set) var records: [ChargingRecord]
    @Published private(set) var historySessions: [HistorySession] = []
    @Published private(set) var historyWeek: HistoryWeek?
    @Published private(set) var historyUpdatedAt: Date?
    @Published private(set) var historyIsStale = true
    @Published private(set) var historyMessage: String?
    @Published private(set) var historyNextCursor: Int?
    @Published private(set) var loadingHistory = false
    /// The Tesla's charges SPARC started, kept apart from the virtual car's history above.
    @Published private(set) var teslaHistory: TeslaHistory?
    @Published private(set) var teslaHistoryIsStale = true
    @Published private(set) var teslaHistoryMessage: String?
    @Published private(set) var loadingTeslaHistory = false
    @Published private(set) var selectedCarProfile: String?
    @Published private(set) var sleepCalendarStatus: SleepCalendarStatus?
    @Published private(set) var campaign: CampaignSchedule?
    /// When you usually plug in, from the Pi (nil until read, or on a Pi too old to learn it).
    @Published private(set) var chargingHabits: ChargingHabits?
    @Published private(set) var chargingHabitsMessage: String?
    @Published private(set) var campaignIsStale = true
    @Published private(set) var developerState: DeveloperVehicleState?
    @Published private(set) var developerStateIsStale = true
    @Published private(set) var control: ControllerControl?
    @Published private(set) var registeredClients: ControllerClients?
    /// The SPARC box's name, kept on the Pi so every phone and the Pi's screen show the same one.
    @Published private(set) var profileName: String?
    /// "SPARC" until the owner renames the box.
    var boxName: String { profileName ?? BoxName.defaultName }
    /// This phone is a remote for a SPARC box (not the example data).
    var hasPairedController: Bool { !isDemo && controllerID() != nil }
    /// The profile request on its way, so only its button shows progress.
    @Published private(set) var pendingAccountAction: AccountAction?
    enum AccountAction: Sendable { case saveName, disconnect, reset, newOwner }
    /// The box in use said it was reset for a new owner (from another phone) and no longer knows this iPhone.
    /// The app then forgets it, like the phone that reset it.
    @Published private(set) var boxGivenAway: String?
    @Published private(set) var connections: ControllerConnections? {
        didSet {
            guard oldValue?.tesla.vehicleId != connections?.tesla.vehicleId else { return }
            chargingHabits = nil
            chargingHabitsMessage = nil
            restoreNightNotes()
        }
    }
    @Published private(set) var connectionsIsStale = true
    @Published private(set) var teslaAuthorizationInProgress = false
    @Published private(set) var teslaCommandMessage: String?
    /// A Tesla command the owner tapped that can't work yet, with the reason. Shown as a warning; nothing was sent.
    @Published var teslaProblem: TeslaCommandProblem?
    /// The wake or home request on its way, so only its button shows progress.
    @Published private(set) var pendingTeslaAction: TeslaAction?
    @Published private(set) var isDemo: Bool
    @Published private(set) var virtualCarEnabled: Bool
    @Published private(set) var controllerName: String?
    @Published private(set) var hasLiveTelemetry = false
    @Published private(set) var isControllerTest = false
    @Published private(set) var busy = false
    /// The work holding `busy` is a background read (the car's latest state), not something the owner tapped:
    /// screens show no "Processing" or "Done" banner for it.
    @Published private(set) var busyIsQuiet = false
    /// The control whose request is on its way, so only that button shows progress while the others wait.
    @Published private(set) var pendingAction: PendingAction?
    /// When this phone last read the Pi, by the phone's own clock. The Pi stamps its readings with its own
    /// clock (or, for a Tesla, the car's last report), so those times can't say how fresh the link is.
    /// Not published: it changes on every 4-second poll, and the screen that shows it redraws on its own timer.
    private(set) var lastSync: Date?
    /// How far the Pi's clock is from this phone's, when it is off by more than `clockTolerance`.
    /// Positive means the Pi is ahead. A Pi with no internet can't set its clock and plans at the wrong hours.
    @Published private(set) var controllerClockOffset: TimeInterval?
    static let clockTolerance: TimeInterval = 5 * 60
    @Published private(set) var userRefreshInProgress = false
    @Published private(set) var completedUserRefreshSequence = 0
    @Published private(set) var userRefreshMessage: String?
    @Published private(set) var isReconnecting = false
    /// How the box was last reached; `.remote` means through the SPARC relay.
    @Published var route: ControllerRoute?
    @Published private(set) var connectionMessage: String?
    @Published var errorMessage: String?

    @Published private(set) var combinedSavings: CombinedSavingsReport?
    @Published private(set) var combinedSavingsIsStale = true
    private var lastCombinedSavingsAttempt: Date?
    func combinedSavingsReport(kind: String) async throws -> CombinedSavingsReport {
        let owner=controllerID(), current=revision
        let report=try await client.fetchCombinedSavings(kind:kind)
        try report.validate(kind:kind)
        guard owner==controllerID(),current==revision,!isDemo else{throw ControllerConnectionError.cancelled}
        return report
    }
    func refreshCombinedSavings() async {
        guard !isDemo else{return}
        lastCombinedSavingsAttempt=now()
        do {
            let value = try await combinedSavingsReport(kind: "simulation")
            if combinedSavings != value {
                combinedSavings = value
                if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: combinedSavingsCacheKey) }
            }
            combinedSavingsIsStale = false
        }
        catch {
            guard !Task.isCancelled, !ControllerRequestCancellation.contains(error) else { return }
            combinedSavingsIsStale=true
        }
    }
    @Published var deliveryClass: ComEdDeliveryClass = .singleFamilyElectric {
        didSet { defaults.set(deliveryClass.rawValue, forKey: "sparc.deliveryClass.v1") }
    }
    var currentSupplyRate: Double? {
        showsTelemetry && snapshot.rateAvailable != false ? snapshot.currentRateCents : nil
    }
    var currentCombinedRate: Double? {
        guard let supply = currentSupplyRate, let delivery = deliveryClass.cents(at: now()) else { return nil }
        return supply + delivery
    }
    func rateHistory(day: String) async throws -> ControllerRatePage {
        let owner = controllerID(), requestRevision = revision
        let page = try await client.fetchRates(day: day)
        try page.validate(requestedDay: day)
        guard owner == controllerID(), requestRevision == revision, !isDemo else { throw ControllerConnectionError.cancelled }
        return page
    }
    var forecastFixedStartMinutes: Int? {
        get { defaults.object(forKey: "sparc.forecastFixedStart." + activeCarProfileID) as? Int }
        set { defaults.set(newValue, forKey: "sparc.forecastFixedStart." + activeCarProfileID) }
    }

    func chargeForecast() async throws -> ControllerChargeForecast {
        let profile = activeCarProfileID, requestRevision = revision
        guard hasPairedController else { throw ControllerConnectionError.notPaired }
        let forecast = try await client.fetchChargeForecast(fixedStartMinutes: forecastFixedStartMinutes)
        try forecast.validate()
        guard profile == activeCarProfileID, requestRevision == revision, !isDemo else {
            throw ControllerConnectionError.cancelled
        }
        return forecast
    }

    // MARK: Nights (Savings)

    /// ComEd prices and plug-ins kept on this iPhone for the box's nights; the Pi only keeps eight days of prices.
    @Published private(set) var nightNotes = ChargingNightNotes()
    @Published private(set) var nightPrices: [Date: Double] = [:]
    @Published private(set) var loadingNightPrices = false
    private var nightNotesKey: String {
        "sparc.nightNotes.v2." + historyOwnerID + "." + (connections?.tesla.vehicleId ?? "unselected")
    }

    /// The Tesla's charging nights, newest first.
    var chargingNights: [ChargingNight] {
        ChargingNight.build(selectedTeslaHistory?.sessions ?? [], plugIns: nightPlugIns)
    }
    /// The oldest fetched evening may span two pages. Never price a fragment as a whole night.
    var completeSavingsPages: [ChargingNight] {
        let nights = chargingNights
        return selectedTeslaHistory?.nextCursor == nil ? nights : Array(nights.dropLast())
    }
    private var nightPlugIns: [ChargingHabits.PlugIn] {
        guard let vehicle = historyTeslaID, vehicle == connections?.tesla.vehicleId else { return [] }
        var notes = nightNotes
        if chargingHabits?.vehicleId == vehicle { notes.add(chargingHabits?.plugIns ?? []) }
        return notes.plugIns
    }

    private func restoreNightNotes() {
        var notes = isDemo ? nil : defaults.data(forKey: nightNotesKey).flatMap { try? JSONDecoder().decode(ChargingNightNotes.self, from: $0) }
        notes?.trim(now: now())
        nightNotes = notes ?? ChargingNightNotes()
        nightPrices = nightNotes.priceMap
    }
    private func saveNightNotes(_ notes: ChargingNightNotes) {
        guard notes != nightNotes else { return }
        nightNotes = notes
        nightPrices = notes.priceMap
        if let data = try? JSONEncoder().encode(notes) { defaults.set(data, forKey: nightNotesKey) }
    }
    private func notePlugIns(_ plugIns: [ChargingHabits.PlugIn]) {
        var notes = nightNotes
        notes.add(plugIns)
        saveNightNotes(notes)
    }

    /// Reads the prices of these nights' days that the Pi still has (today and the seven days before) and this
    /// iPhone doesn't. Over Bluetooth only when `evenIfSlow` (a night the owner opened).
    func loadNightPrices(_ nights: [ChargingNight], evenIfSlow: Bool = false) async {
        guard !isDemo, !loadingNightPrices else { return }
        if !evenIfSlow, await client.usesSlowLink() { return }
        let today = ComEdDeliveryClass.day(now())
        let oldest = ComEdDeliveryClass.day(now().addingTimeInterval(-7 * 86_400))
        let days = Set(nights.flatMap(\.priceDays))
            .filter { $0 >= oldest && $0 <= today && !nightNotes.settledDays.contains($0) }
            .sorted(by: >)
        guard !days.isEmpty else { return }
        loadingNightPrices = true
        defer { loadingNightPrices = false }
        let owner = nightNotesKey
        var notes = nightNotes
        for day in days {
            do {
                let page = try await client.fetchRates(day: day)
                try page.validate(requestedDay: day)
                notes.add(page, today: today)
            } catch {
                // An older Pi has no rate history; anything else is tried again next time.
                break
            }
        }
        guard owner == nightNotesKey, !isDemo else { return }
        notes.add(nightNotes.plugIns)
        saveNightNotes(notes)
    }

    lazy var sleepCalendar = AppleSleepCalendar(defaults: defaults)
    var calendarControllerID: String? { controllerID() }
    func sendSleepWindows(_ value: SleepWindowUpdate) async throws {
        guard !isDemo, isVirtualCarActive, !connectionsIsStale, activeConnectionMode == .virtual else { throw ControllerConnectionError.unavailable("Connect to your SPARC box with Virtual Car selected to sync Calendar.") }
        let owner = controllerID()
        try await client.saveSleepWindows(value)
        guard owner == controllerID() else { throw ControllerConnectionError.cancelled }
    }
    /// Read back schedule ownership before presenting manual editing as active.
    func refreshScheduleState() async throws {
        let owner = controllerID(), expectedRevision = revision
        try await readCanonicalState(expectedRevision: expectedRevision)
        guard owner == controllerID(), revision == expectedRevision else { throw ControllerConnectionError.cancelled }
    }
    let client: any ControllerClient
    private let defaults: UserDefaults
    private let now: () -> Date
    private let controllerID: () -> String?
    private let controllerNameProvider: () -> String?
    private var historyOwnerID: String
    private var refreshing = false
    private var refreshTask: Task<Bool, Never>?
    private var userRefreshTask: Task<Void, Never>?
    private var userRefreshGeneration = 0
    private var mutationWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastHistoryAttempt: Date?
    private let cacheEncoder = ControllerCacheEncoder()
    private var lastPersistedCache: ControllerDataCache?
    private var lastCacheWrite: Date?
    private var cacheWriteGeneration = 0
    private let allowsInterfaceFixtures: Bool
    private var revision = 0
    /// True once the latest read reached the Pi; false from the first failed read until one succeeds again.
    private var controllerReachable = false
    /// When reads started failing. Within `connectingGrace` the app shows "Connecting…", never "Not connected".
    private var failingSince: Date?
    /// Polling reads the larger settings reply at most this often; any change made in the app reads it at once.
    private var lastSettingsRead: Date?
    private var lightReadAllowed = false
    private var lastTeslaAutoRefresh: Date?
    /// The Tesla the owner chose to charge with before Tesla approved SPARC. It takes over by itself once approved.
    private var teslaActivationWanted: String?
    /// Set when the owner leaves to approve SPARC in the Tesla app; approval is checked every 10 s until then.
    private var teslaApprovalWatchUntil: Date?
    static let connectingGrace: TimeInterval = 30
    static let settingsInterval: TimeInterval = 15
    static let slowLinkSettingsInterval: TimeInterval = 60
    private var demoCar: VirtualCarState?
    private var forcedDemoState: ChargeState?
    private let teslaAuthentication = TeslaAuthenticationCoordinator()
    private var completingTeslaStates: Set<String> = []
    private var completedTeslaStates: [String] = []
    private var teslaAuthorizationOwner: String?
    private var teslaCommandGeneration = 0
    /// How long a Tesla gets to act on a start/stop before SPARC reads it again.
    var commandSettleDelay: Duration = .seconds(4)
    /// Pauses between the extra reads that confirm a change the Pi already accepted.
    var confirmRetryDelays: [Duration] = [.seconds(1), .milliseconds(2500)]
    private let demoSettingsKey = "sparc.demo.settings.v1"
    private let demoVirtualCarKey = "sparc.demo.virtualCarEnabled.v1"

    init(defaults: UserDefaults = .standard,
         client: any ControllerClient = LocalControllerClient(),
         now: @escaping () -> Date = Date.init,
         arguments: [String] = ProcessInfo.processInfo.arguments,
         controllerID: @escaping () -> String? = { try? ControllerVault.shared.load()?.deviceID },
         controllerNameProvider: @escaping () -> String? = { try? ControllerVault.shared.load()?.deviceName }) {
        self.defaults = defaults
        self.deliveryClass = defaults.string(forKey: "sparc.deliveryClass.v1").flatMap(ComEdDeliveryClass.init(rawValue:)) ?? .singleFamilyElectric
        self.client = client
        self.now = now
        self.controllerID = controllerID
        self.controllerNameProvider = controllerNameProvider
        self.historyOwnerID = controllerID() ?? "local"
        self.selectedCarProfile = defaults.string(forKey: "sparc.carProfile.v1." + (controllerID() ?? "local"))
        self.controllerName = controllerNameProvider()
        self.virtualCarEnabled = true
        self.weekly = .default
        self.today = nil
        #if DEBUG
        if arguments.contains("--uitesting") {
            // Each demo launch starts with a fresh routine. Only setDemoMode restores saved edits.
            self.allowsInterfaceFixtures = true
            self.isDemo = true
            self.snapshot = .demo(now: now())
            self.records = ChargingRecord.demo(now: now())
            if let index = arguments.firstIndex(of: "--state"), arguments.indices.contains(index + 1) {
                forcedDemoState = ChargeState(rawValue: arguments[index + 1])
            }
            applyDemoGoal()
            return
        }
        #endif
        self.allowsInterfaceFixtures = false
        self.isDemo = false
        defaults.set(false, forKey: "sparc.demoMode")
        self.snapshot = .disconnected(now: now())
        self.records = []
        self.isReconnecting = controllerID() != nil
        restoreCachedControllerData()
    }

    /// The Tesla being viewed is the car the Pi charges, and the Pi runs the nightly schedule on it.
    var teslaRoutineSnapshot: ChargeSnapshot? {
        guard profileConnectionMode == .tesla, activeConnectionMode == .tesla,
              profileTeslaID == connections?.tesla.vehicleId, snapshot.teslaRoutine else { return nil }
        return snapshot
    }
    var activeTeslaPlan: ChargeSnapshot? {
        guard isControllerConnected, !connectionsIsStale, let plan = teslaRoutineSnapshot,
              plan.state != .offline, plan.requestedTargetPercent != nil else { return nil }
        return plan
    }

    /// The Pi charges this Tesla but doesn't run the schedule on it (older Pi software, or no Tesla reading yet):
    /// the Tesla then has no schedule screens, so the virtual car's schedule never looks like the Tesla's plan.
    var teslaChargesManually: Bool { profileConnectionMode == .tesla && activeConnectionMode == .tesla && !snapshot.teslaRoutine }
    /// The Tesla's own battery, shown where the virtual car has its starting test battery.
    var teslaBatteryNow: String { profileTeslaReading.map { "\(Int($0.batteryPercent.rounded()))%" } ?? "—" }

    var effectiveGoal: ScheduleGoal? {
        if teslaChargesManually { return nil }
        if !isDemo, let calendar = sleepCalendarStatus, calendar.enabled {
            guard let wake = calendar.nextWake, wake > now() else { return nil }
            return ScheduleGoal(targetPercent: today?.targetPercent ?? weekly.targetPercent, departure: wake,
                                readyBy: wake.addingTimeInterval(-1800), isOverride: false)
        }
        if let campaign = activeCampaign {
            if let current = campaign.current, current.finalizedAt == nil, current.departure > now() {
                return ScheduleGoal(targetPercent: current.targetBatteryPercent, departure: current.departure,
                                    readyBy: current.departure, isOverride: false)
            }
            if let start = campaign.nextStart {
                let calendar = ScheduleEngine.chicagoCalendar
                if var departure = calendar.date(bySettingHour: campaign.departureMinutes / 60,
                                                 minute: campaign.departureMinutes % 60, second: 0, of: start) {
                    if departure <= start { departure = calendar.date(byAdding: .day, value: 1, to: departure) ?? departure }
                    return ScheduleGoal(targetPercent: campaign.targetBatteryPercent, departure: departure,
                                        readyBy: departure, isOverride: false)
                }
            }
            return nil
        }
        return ScheduleEngine.effectiveGoal(weekly: weekly, today: today, now: now())
    }
    /// A nightly campaign that still sets the charging times. A paused or finished one leaves the weekly routine in charge.
    var activeCampaign: CampaignSchedule? {
        guard !isDemo, let campaign, campaign.enabled, campaign.phase != "complete" else { return nil }
        return campaign
    }
    var campaignWindow: DateInterval? {
        if !isDemo, let calendar = sleepCalendarStatus, calendar.enabled, let start = calendar.nextStart, let goal = effectiveGoal {
            return DateInterval(start: start, end: goal.departure)
        }
        guard !isDemo, let campaign, campaign.enabled, let goal = effectiveGoal else { return nil }
        if let current = campaign.current, current.finalizedAt == nil, current.departure > now() {
            return DateInterval(start: current.start, end: current.departure)
        }
        return campaign.nextStart.map { DateInterval(start: $0, end: goal.departure) }
    }
    var activeConnectionMode: ControllerConnectionMode? {
        connections?.activeMode ?? (snapshot.virtualCar == true ? .virtual : nil)
    }
    var profileConnectionMode: ControllerConnectionMode? {
        if selectedCarProfile == "virtual" { return .virtual }
        if let key = selectedCarProfile, key.hasPrefix("tesla:"),
           connections?.tesla.vehicles?.contains(where: { "tesla:" + $0.id == key }) == true { return .tesla }
        return activeConnectionMode
    }
    var profileTeslaID: String? {
        guard profileConnectionMode == .tesla else { return nil }
        if let key = selectedCarProfile, key.hasPrefix("tesla:"), connections?.tesla.vehicles?.contains(where: { "tesla:" + $0.id == key }) == true { return String(key.dropFirst(6)) }
        return connections?.tesla.vehicleId
    }
    var profileTeslaReading: ControllerConnections.Tesla.ChargeState? {
        guard let id = profileTeslaID, id == connections?.tesla.vehicleId else { return nil }
        return connections?.tesla.chargeState
    }
    /// Viewing a profile never requires Tesla's permission to send charging commands.
    var activeCarProfileID: String {
        let owner = controllerID() ?? "local"
        return owner + (profileConnectionMode == .tesla ? ":tesla:" + (profileTeslaID ?? "unselected") : ":virtual")
    }
    func chooseCarProfile(_ key: String) {
        guard key == "virtual" || connections?.tesla.vehicles?.contains(where: { "tesla:" + $0.id == key }) == true else { return }
        if key == "virtual" || key != "tesla:" + (teslaActivationWanted ?? "") { cancelTeslaActivation() }
        selectedCarProfile = key
        defaults.set(key, forKey: "sparc.carProfile.v1." + (controllerID() ?? "local"))
        errorMessage = nil; teslaCommandMessage = nil
    }
    /// Wait for the prior mutation, then prepare only the latest selected car. UI selection is immediate.
    func prepareCarProfile() async {
        let requested = activeCarProfileID, wanted = profileTeslaID
        for _ in 0..<100 {
            guard !Task.isCancelled, activeCarProfileID == requested else { return }
            if !busy && !refreshing { break }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        guard !Task.isCancelled, activeCarProfileID == requested, !isDemo, !busy, !connectionsIsStale else { return }
        if let wanted {
            if connections?.tesla.vehicleId != wanted {
                if activeConnectionMode == .tesla {
                    await activateConnection(.virtual)
                    guard activeCarProfileID == requested, errorMessage == nil, !Task.isCancelled else { return }
                }
                await selectTeslaVehicle(wanted)
                guard activeCarProfileID == requested, errorMessage == nil, !Task.isCancelled else { return }
            }
            await refreshTesla()
            guard activeCarProfileID == requested, !Task.isCancelled else { return }
            await refreshTeslaHistory()
        } else if activeConnectionMode == .tesla { await activateConnection(.virtual) }
    }
    func refreshProfileTesla() async {
        await prepareCarProfile()
    }
    var activeConnectionTitle: String { activeConnectionMode?.title ?? "Not confirmed" }
    /// The car SPARC is charging with, by the name the owner knows it by.
    var chargingCarName: String {
        switch profileConnectionMode {
        case .tesla?:
            let cars = connections?.tesla.vehicles ?? []
            return cars.first(where: { $0.id == profileTeslaID }).map { $0.name(among: cars) } ?? (profileTeslaID == connections?.tesla.vehicleId ? connections?.tesla.vehicleName : nil) ?? "Your Tesla"
        case .virtual?: return "Virtual \(connections?.virtual.model.title ?? "car")"
        default: return "Not confirmed"
        }
    }
    var canSendTeslaCommands: Bool {
        !isDemo && !connectionsIsStale && activeConnectionMode == .tesla
            && profileConnectionMode == .tesla && profileTeslaID == connections?.tesla.vehicleId
            && connections?.tesla.authorized == true && teslaKeyApproved
    }
    /// True once Tesla has confirmed SPARC's key for the selected car. The Pi reports `commandsReady` only for five
    /// minutes after each check, so a confirmed key keeps the controls on in between; the Pi verifies the key again
    /// before every command, and a rejected command forgets it.
    var teslaKeyApproved: Bool {
        guard let tesla = connections?.tesla, tesla.authorized, let id = tesla.vehicleId else { return false }
        if tesla.commandsReady == true || tesla.keyPaired == true { return true }
        // Tesla said no on the latest check: ask again even if this phone saw the key approved before.
        if tesla.keyPaired == false { return false }
        return confirmedTeslaKeys.contains(id)
    }
    private var teslaKeysDefaultsKey: String { "sparc.teslaKeyConfirmed.v1." + (controllerID() ?? "local") }
    private var confirmedTeslaKeys: Set<String> { Set(defaults.stringArray(forKey: teslaKeysDefaultsKey) ?? []) }
    private func noteTeslaKeyApproval() {
        guard let tesla = connections?.tesla, tesla.authorized, tesla.commandsReady == true, let id = tesla.vehicleId else { return }
        var keys = confirmedTeslaKeys
        guard keys.insert(id).inserted else { return }
        defaults.set(keys.sorted(), forKey: teslaKeysDefaultsKey)
    }
    private func forgetTeslaKeyApproval() {
        guard let id = connections?.tesla.vehicleId else { return }
        var keys = confirmedTeslaKeys
        guard keys.remove(id) != nil else { return }
        defaults.set(keys.sorted(), forKey: teslaKeysDefaultsKey)
    }
    var isVirtualCarActive: Bool { activeConnectionMode != .tesla && snapshot.virtualCar == true && snapshot.state != .offline }
    var chargingPresentation: ChargingPresentation {
        ChargingPresentation(snapshot: snapshot, mode: snapshot.smartCharging == true ? .smart : weekly.mode,
                             hasSchedule: effectiveGoal != nil || snapshot.smartCharging == true, now: now())
    }
    var chargingStatusTitle: String {
        if isReconnecting { return "Connecting…" }
        if cannotReachController { return "Can't reach your SPARC box" }
        return chargingPresentation.title
    }
    var chargingStatusDetail: String {
        if isReconnecting { return "Connecting to your SPARC box. This happens by itself." }
        if cannotReachController { return "Make sure it's plugged in and your iPhone is nearby. SPARC keeps trying." }
        return chargingPresentation.detail(startTime: chargingPresentation.plannedStart.map(SPARCFormat.time))
    }
    /// A saved Pi has not answered for longer than the connecting grace. SPARC keeps retrying in the background.
    var cannotReachController: Bool { !isDemo && controllerID() != nil && !controllerReachable && !isReconnecting }
    var hasController: Bool { controllerID() != nil }
    /// The store's clock, so Siri's "tomorrow at 7" and the plan agree in tests too.
    func currentDate() -> Date { now() }
    /// Returns once no change is on its way to the Pi, so a request from Siri never collides with a tap.
    func waitUntilIdle() async {
        while busy { await withCheckedContinuation { mutationWaiters.append($0) } }
    }
    /// True while one of these controls' requests is on its way; only that button shows progress.
    func isPending(_ actions: PendingAction...) -> Bool { pendingAction.map(actions.contains) ?? false }
    /// The latest read reached the Pi, so what the app shows is current.
    var isControllerConnected: Bool { isDemo || controllerReachable }
    var resumeChargingTitle: String { snapshot.smartCharging == true ? "Resume smart plan" : "Resume charging" }

    var canControlCharging: Bool {
        if profileConnectionMode == .tesla { return canSendTeslaCommands }
        return hasLiveTelemetry || isVirtualCarActive || (!isDemo && isControllerTest)
    }

    func setDemoMode(_ enabled: Bool) {
        guard !enabled || allowsInterfaceFixtures else { return }
        guard !busy, enabled != isDemo else { return }
        revision += 1
        isReconnecting = false
        userRefreshGeneration &+= 1
        invalidateCacheWrites()
        isDemo = enabled
        defaults.set(enabled, forKey: "sparc.demoMode")
        errorMessage = nil; connectionMessage = nil
        hasLiveTelemetry = false; isControllerTest = false
        today = nil; weekly = .default; demoCar = nil; forcedDemoState = nil
        campaign = nil; campaignIsStale = true
        developerState = nil; developerStateIsStale = true; control = nil; registeredClients = nil
        connections = nil; connectionsIsStale = true
        historySessions = []; historyWeek = nil; historyUpdatedAt = nil
        historyNextCursor = nil; historyIsStale = true; historyMessage = nil
        lastSync = nil; controllerClockOffset = nil
        if enabled {
            virtualCarEnabled = defaults.object(forKey: demoVirtualCarKey) == nil
                || defaults.bool(forKey: demoVirtualCarKey)
            if let data = defaults.data(forKey: demoSettingsKey),
               let saved = try? JSONDecoder().decode(ControllerSettings.self, from: data),
               (try? saved.weekly.validate()) != nil {
                weekly = saved.weekly
                today = saved.today.map({ (try? $0.validate(now: now())) != nil }) == true ? saved.today : nil
            }
            records = virtualCarEnabled ? ChargingRecord.demo(now: now()) : []
            applyDemoGoal()
        } else {
            virtualCarEnabled = true
            snapshot = .disconnected(now: now()); records = []
            restoreCachedControllerData()
        }
        let name = controllerNameProvider()
        if controllerName != name { controllerName = name }
    }

    func setVirtualCarEnabled(_ enabled: Bool) async {
        guard !busy, enabled != virtualCarEnabled else { return }
        guard isDemo || activeConnectionMode != .tesla else {
            errorMessage = "Choose Virtual Car as the charging provider before changing the simulated car."; return
        }
        await perform {
            if self.isDemo {
                self.virtualCarEnabled = enabled
                self.defaults.set(enabled, forKey: self.demoVirtualCarKey)
                self.demoCar = nil; self.forcedDemoState = nil
                self.records = enabled ? ChargingRecord.demo(now: self.now()) : []
                self.applyDemoGoal()
                self.persistDemoSettings()
                return
            }
            try await self.client.setVirtualCarEnabled(enabled)
            do {
                let settings = try await self.client.fetchSettings()
                try settings.weekly.validate()
                let update = try await self.client.fetchSnapshot()
                try update.validate()
                let confirmed = settings.virtualCarEnabled ?? update.virtualCar
                guard confirmed == enabled, update.virtualCar == enabled else {
                    throw ControllerConnectionError.unavailable("Your SPARC box has not confirmed the Virtual car change. Refresh and retry.")
                }
                self.weekly = settings.weekly
                self.today = (settings.today?.departure ?? .distantPast) > self.now() ? settings.today : nil
                self.virtualCarEnabled = enabled
                self.applySnapshot(update)
                self.connectionMessage = nil
            } catch {
                self.markDisconnected()
                self.connectionMessage = "The Virtual car change was sent, but its state could not be confirmed. Refresh to reconnect."
                throw error
            }
        }
    }

    func refresh() async {
        _ = await sharedRefresh()
    }

    /// The app's 4-second background loop. Between full reads (every 15 s, or when another
    /// phone or the Pi screen sends a command) it asks only for the small live snapshot, so a
    /// Bluetooth link is never kept busy re-reading every setting. Every other refresh reads all.
    func poll() async {
        lightReadAllowed = true
        defer { lightReadAllowed = false }
        _ = await sharedRefresh()
    }

    /// Explicit feedback waits for the same canonical read as automatic polling;
    /// tapping refresh during a poll never reports an update before that read ends.
    func refreshFromUser() async {
        traceUserRefresh("start", updated: nil)
        guard !Task.isCancelled else { return }
        if let userRefreshTask { await userRefreshTask.value; return }
        let owner = controllerID(), demo = isDemo, generation = userRefreshGeneration
        userRefreshInProgress = true
        userRefreshMessage = nil
        // SwiftUI may cancel its refreshable action as the native spinner ends.
        // An accepted explicit request belongs to the store through its result,
        // so navigation cannot suppress an honest global completion indication.
        let task = Task { @MainActor [self] in
            defer { userRefreshTask = nil }
            await finishUserRefresh(owner: owner, demo: demo, generation: generation)
        }
        userRefreshTask = task
        await task.value
    }

    private func finishUserRefresh(owner: String?, demo: Bool, generation: Int) async {
        defer { userRefreshInProgress = false; traceUserRefresh("end", updated: nil) }
        guard userRefreshGeneration == generation, controllerID() == owner, isDemo == demo else { return }
        while busy {
            await withCheckedContinuation { mutationWaiters.append($0) }
            guard userRefreshGeneration == generation, controllerID() == owner, isDemo == demo else { return }
        }
        var updated = await sharedRefresh()
        traceUserRefresh("shared-result", updated: updated)
        guard userRefreshGeneration == generation, controllerID() == owner, isDemo == demo else { return }
        // A mutation can supersede the poll we joined. Settle it, then make one
        // fresh read rather than report an obsolete poll as a failed refresh.
        // Real transport failures retain their message and are not retried here.
        if !updated, connectionMessage == nil {
            while busy {
                await withCheckedContinuation { mutationWaiters.append($0) }
                guard userRefreshGeneration == generation, controllerID() == owner, isDemo == demo else { return }
            }
            updated = await sharedRefresh()
            traceUserRefresh("recheck-result", updated: updated)
        }
        guard userRefreshGeneration == generation, controllerID() == owner, isDemo == demo else { return }
        if updated { completedUserRefreshSequence &+= 1 }
        else { userRefreshMessage = connectionMessage ?? "Your SPARC box's state could not be refreshed. Try again when the current request finishes." }
        traceUserRefresh("published-result", updated: updated)
    }

    private func traceUserRefresh(_ stage: String, updated: Bool?) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
        print("SPARC refresh-trace stage=\(stage) updated=\(updated.map { $0 ? "true" : "false" } ?? "nil") canceled=\(Task.isCancelled) processing=\(userRefreshInProgress) sequence=\(completedUserRefreshSequence) busy=\(busy) hasConnectionError=\(connectionMessage != nil)")
        #endif
    }

    private func sharedRefresh() async -> Bool {
        guard !Task.isCancelled else { return false }
        if isDemo {
            if let today, today.departure <= now() { self.today = nil; persistDemoSettings() }
            applyDemoGoal()
            return true
        }
        if let refreshTask { return await refreshTask.value }
        guard !busy else { return false }
        refreshing = true
        // The AppStore owns polling independently of a tab/scene's lifetime.
        // BLE also keeps its own gate through the final response/write ack.
        let task = Task { @MainActor [self] in
            defer { refreshing = false; refreshTask = nil }
            return await refreshControllerState()
        }
        refreshTask = task
        return await task.value
    }

    private func refreshControllerState() async -> Bool {
        #if DEBUG
        let started = SPARCTiming.now, light = lightReadAllowed
        defer { SPARCTiming.log("poll \(light ? "light" : "full")", since: started) }
        #endif
        let currentRevision = revision
        let owner = controllerID()
        if !controllerReachable, owner != nil, !isReconnecting, failingSince == nil { isReconnecting = true }
        defer { settleReconnecting(owner: owner) }
        let name = controllerNameProvider()
        if controllerName != name { controllerName = name }
        ensureHistoryOwner()
        do {
            do {
                try await readControllerState(expectedRevision: currentRevision)
            } catch {
                guard ControllerReadRecovery.isRecoverable(error), revision == currentRevision,
                      controllerID() == owner, !isDemo, !busy, !Task.isCancelled else { throw error }
                // Clear measured power and connection certainty during the one
                // bounded read-only reconnect. Never replay an unconfirmed command.
                markDisconnected()
                connectionMessage = nil
                if !isReconnecting { isReconnecting = true }
                try await readCanonicalState(expectedRevision: currentRevision)
            }
            guard revision == currentRevision, controllerID() == owner, !isDemo, !busy else { return false }
            failingSince = nil
            // History and the savings report are the largest replies and change at most a few times a night;
            // their own screens still load them as soon as they open. Over Bluetooth they take 4 to 9 seconds,
            // and a tap would wait behind them, so only those screens load them there.
            let slow = await client.usesSlowLink()
            if !slow, lastHistoryAttempt == nil || now().timeIntervalSince(lastHistoryAttempt!) >= 120 { await refreshHistory() }
            await sleepCalendar.refresh(store: self)
            if !slow, lastCombinedSavingsAttempt == nil || now().timeIntervalSince(lastCombinedSavingsAttempt!) >= 300 { await refreshCombinedSavings() }
            return revision == currentRevision && controllerID() == owner && !isDemo && !busy
        } catch {
            guard revision == currentRevision, controllerID() == owner, !isDemo, !busy else { return false }
            guard !Task.isCancelled, !ControllerRequestCancellation.contains(error) else { return false }
            noteNewOwnerRefusal(error)
            if owner != nil, failingSince == nil { failingSince = now() }
            markDisconnected()
            if connectionMessage != error.localizedDescription { connectionMessage = error.localizedDescription }
            return false
        }
    }

    /// "Connecting…" covers the first `connectingGrace` seconds of failed reads, so a Pi that is rebooting or a
    /// phone that just came back into range never asks the owner to reconnect. Polling keeps retrying after that.
    private func settleReconnecting(owner: String?) {
        // The owner tapped Try again and it still failed: answer plainly, not "Connecting…" again.
        if userRefreshInProgress, !controllerReachable, let since = failingSince {
            failingSince = min(since, now().addingTimeInterval(-Self.connectingGrace))
        }
        // A replaced controller starts fresh with its own reads.
        let connecting = owner != nil && owner == controllerID() && !isDemo && !controllerReachable
            && (failingSince.map { now().timeIntervalSince($0) < Self.connectingGrace } ?? true)
        if isReconnecting != connecting { isReconnecting = connecting }
    }

    /// Polling reads the small snapshot each time and the larger settings every `settingsInterval`, or at once
    /// when the snapshot's control sequence shows another phone or the Pi's screen changed something.
    private func readControllerState(expectedRevision: Int) async throws {
        // Over Bluetooth the settings reply takes seconds; changes from another phone or the Pi's screen still
        // show at once, because the snapshot's change record then asks for a full read.
        let interval = await client.usesSlowLink() ? Self.slowLinkSettingsInterval : Self.settingsInterval
        guard lightReadAllowed, controllerReachable, !connectionsIsStale, let last = lastSettingsRead,
              now().timeIntervalSince(last) < interval else {
            try await readCanonicalState(expectedRevision: expectedRevision); return
        }
        let owner = controllerID(), known = control?.sequence
        let update = try await client.fetchSnapshot()
        try update.validate()
        guard revision == expectedRevision, controllerID() == owner, !isDemo else { return }
        if let sequence = update.control?.sequence, sequence != known {
            try await readCanonicalState(expectedRevision: expectedRevision); return
        }
        applySnapshot(update)
        if connectionMessage != nil { connectionMessage = nil }
    }

    func refreshHistory(loadMore: Bool = false) async {
        guard !isDemo, !busy, !loadingHistory else { return }
        if loadMore && historyNextCursor == nil { return }
        ensureHistoryOwner()
        let requestRevision = revision, owner = historyOwnerID
        let cursor = loadMore ? historyNextCursor : nil
        loadingHistory = true
        lastHistoryAttempt = now()
        defer { loadingHistory = false }
        do {
            let page = try await client.fetchHistory(cursor: cursor)
            try page.validate()
            guard !isDemo, revision == requestRevision, historyOwnerID == owner else { return }
            var combined = (loadMore || page.nextCursor != nil) ? historySessions : []
            for session in page.sessions {
                if let index = combined.firstIndex(where: { $0.id == session.id }) { combined[index] = session }
                else { combined.append(session) }
            }
            let sessions = Array(combined.sorted { $0.date > $1.date }.prefix(1000))
            if historySessions != sessions {
                historySessions = sessions
                records = sessions.compactMap(\.pricedRecord)
            }
            if historyWeek != page.week { historyWeek = page.week }
            if historyUpdatedAt != page.generatedAt { historyUpdatedAt = page.generatedAt }
            let cursor = page.nextCursor.map { max($0, sessions.count) }
            if historyNextCursor != cursor { historyNextCursor = cursor }
            if historyIsStale { historyIsStale = false }
            if historyMessage != nil { historyMessage = nil }
            await persistControllerData()
        } catch {
            guard !isDemo, revision == requestRevision, historyOwnerID == owner else { return }
            guard !Task.isCancelled, !ControllerRequestCancellation.contains(error) else { return }
            if !historyIsStale { historyIsStale = true }
            if historyMessage != error.localizedDescription { historyMessage = error.localizedDescription }
        }
    }

    private var historyTeslaID: String? {
        profileConnectionMode == .tesla ? profileTeslaID : connections?.tesla.vehicleId
    }
    /// A Tesla profile owns its history. Explicit background reads can also retain the Pi's selected Tesla cache.
    var selectedTeslaHistory: TeslaHistory? {
        guard let vehicleId = historyTeslaID, teslaHistory?.vehicleId == vehicleId else { return nil }
        return teslaHistory
    }

    /// Read past a split evening. A change of vehicle, cancellation or a stalled page stops the read.
    func loadSavingsHistory(through first: String, refresh: Bool = false) async {
        let profile = activeCarProfileID
        while loadingTeslaHistory || busy {
            guard !Task.isCancelled, activeCarProfileID == profile else { return }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !Task.isCancelled, activeCarProfileID == profile, profileConnectionMode == .tesla else { return }
        if refresh || selectedTeslaHistory == nil || teslaHistoryIsStale {
            await refreshTeslaHistory()
        }
        while !Task.isCancelled, profile == activeCarProfileID, !teslaHistoryIsStale,
              let history = selectedTeslaHistory, history.needsEarlier(through: first) {
            await refreshTeslaHistory(loadMore: true)
            guard selectedTeslaHistory?.nextCursor != history.nextCursor else { break }
        }
    }

    func refreshTeslaHistory(loadMore: Bool = false) async {
        guard !isDemo, !busy, !loadingTeslaHistory else { return }
        ensureHistoryOwner()
        guard let vehicleId = historyTeslaID else { return }
        if teslaHistory != nil, teslaHistory?.vehicleId != vehicleId {
            teslaHistory = nil; teslaHistoryIsStale = true; teslaHistoryMessage = nil
        }
        if loadMore && teslaHistory?.nextCursor == nil { return }
        let requestRevision = revision, owner = historyOwnerID
        let cursor = loadMore ? teslaHistory?.nextCursor : nil
        loadingTeslaHistory = true
        defer { loadingTeslaHistory = false }
        do {
            let page = try await client.fetchTeslaHistory(vehicleId: vehicleId, cursor: cursor)
            try page.validate(teslaVehicleId: vehicleId)
            guard !isDemo, revision == requestRevision, historyOwnerID == owner,
                  historyTeslaID == vehicleId else { return }
            if let next = page.nextCursor {
                guard !page.sessions.isEmpty, next == (cursor ?? 0) + page.sessions.count, next <= 100_000 else {
                    throw HistoryError.invalid
                }
            }
            // Only reuse a cached tail if the fresh first page overlaps it. Otherwise there may be
            // a gap after a long offline period. Never skip a page based on the cache's size alone.
            let old = selectedTeslaHistory?.sessions ?? []
            let ids = Set(page.sessions.map(\.id))
            var sessions = page.sessions
            var next = page.nextCursor
            if loadMore {
                sessions = old.filter { !ids.contains($0.id) } + page.sessions
                guard next == nil || sessions.count > old.count else { throw HistoryError.invalid }
            } else if next != nil, let last = page.sessions.last, let overlap = old.firstIndex(where: { $0.id == last.id }) {
                sessions += old.dropFirst(overlap + 1).filter { !ids.contains($0.id) }
                if selectedTeslaHistory?.nextCursor == nil { next = nil }
                else { next = sessions.count }
            }
            sessions.sort { $0.start == $1.start ? $0.id.uuidString > $1.id.uuidString : $0.start > $1.start }
            let value = TeslaHistory(vehicleId: vehicleId, generatedAt: page.generatedAt, week: page.week,
                                     sessions: sessions, nextCursor: next)
            if teslaHistory != value { teslaHistory = value }
            if teslaHistoryIsStale { teslaHistoryIsStale = false }
            if teslaHistoryMessage != nil { teslaHistoryMessage = nil }
            await persistControllerData()
        } catch {
            guard !isDemo, revision == requestRevision, historyOwnerID == owner, historyTeslaID == vehicleId else { return }
            guard !Task.isCancelled, !ControllerRequestCancellation.contains(error) else { return }
            if !teslaHistoryIsStale { teslaHistoryIsStale = true }
            // A Pi without Tesla history rejects the car filter as an invalid page.
            let message = error.localizedDescription == "Choose a valid history page."
                ? LocalControllerClient.teslaHistoryUpdateMessage : error.localizedDescription
            if teslaHistoryMessage != message { teslaHistoryMessage = message }
        }
    }

    func saveCampaign(_ value: CampaignUpdate) async {
        guard !isDemo, !busy else { return }
        do { try value.validate() } catch { errorMessage = error.localizedDescription; return }
        await perform {
            try await self.client.saveCampaign(value)
            do { try await self.readCanonicalState(expectedRevision: self.revision) }
            catch { self.markDisconnected(); throw error }
            guard self.campaign != nil else {
                throw ControllerConnectionError.unavailable("Your SPARC box has not confirmed the nightly schedule. Refresh before trying again.")
            }
        }
        // Re-read the canonical revision after both successful and rejected edits.
        if errorMessage != nil { await refresh() }
    }

    func setVirtualCarState(batteryPercent: Double, pluggedIn: Bool) async {
        guard !isDemo, !busy, activeConnectionMode == .virtual, !developerStateIsStale, developerState?.enabled == true,
              batteryPercent.isFinite, (0...100).contains(batteryPercent) else {
            errorMessage = "Connect to your SPARC box and choose a battery percentage from 0 to 100."
            return
        }
        await perform {
            try await self.client.setVirtualCarState(batteryPercent: batteryPercent, pluggedIn: pluggedIn)
            do { try await self.readCanonicalState(expectedRevision: self.revision) }
            catch {
                self.markDisconnected()
                self.connectionMessage = "The car-state request was sent, but the latest controller state could not be confirmed. Reconnect and refresh."
                throw error
            }
        }
    }

    func saveConnectionSettings(_ value: ConnectionSettingsUpdate) async {
        guard !isDemo, !busy, !connectionsIsStale else {
            errorMessage = "Connect to your SPARC box before changing its connections."; return
        }
        do { try value.validate() } catch { errorMessage = error.localizedDescription; return }
        await perform {
            try await self.client.saveConnectionSettings(value)
            do { try await self.readCanonicalState(expectedRevision: self.revision) }
            catch { self.markDisconnected(); throw error }
        }
        if errorMessage != nil { await refresh() }
    }

    func checkSmartPlug(password: String? = nil) async {
        guard !isDemo, !busy, !connectionsIsStale else {
            errorMessage = "Connect to your SPARC box before checking the smart plug."; return
        }
        await perform {
            try await self.client.checkSmartPlug(password: password)
            do { try await self.readCanonicalState(expectedRevision: self.revision) }
            catch { self.markDisconnected(); throw error }
        }
    }

    /// True while the SPARC box looks for plugs on its Wi-Fi.
    @Published private(set) var findingPlugs = false

    /// Shelly plugs the SPARC box can see on its Wi-Fi; nil when it couldn't look (the reason is in errorMessage).
    /// Read-only: it doesn't touch saved settings, so it never takes the busy flag.
    func findSmartPlugs() async -> [FoundSmartPlug]? {
        guard !isDemo, !findingPlugs else { return nil }
        guard !connectionsIsStale, connections != nil else {
            errorMessage = "Connect to your SPARC box before looking for plugs."; return nil
        }
        findingPlugs = true
        defer { findingPlugs = false }
        errorMessage = nil
        do { return try await client.findSmartPlugs() }
        catch { errorMessage = error.localizedDescription; return nil }
    }

    func setSmartPlugPower(on: Bool) async {
        guard !isDemo, !busy, !connectionsIsStale, connections?.smartPlug.verified == true else {
            errorMessage = "Connect to your SPARC box and verify the Shelly plug first."; return
        }
        pendingAction = on ? .plugOn : .plugOff
        defer { pendingAction = nil }
        await perform {
            try await self.client.setSmartPlugPower(on: on)
            await self.confirmAccepted("Sent to the plug. SPARC shows its new state as soon as your SPARC box answers again.")
        }
    }

    /// `freshSignIn` opens Tesla's sign-in without Safari's saved Tesla login, so the owner can choose another account.
    func authorizeTesla(freshSignIn: Bool = false) async {
        guard !isDemo, !busy, !teslaAuthorizationInProgress, !connectionsIsStale, connections?.tesla.configured == true else {
            errorMessage = "Tesla needs private configuration on your SPARC box before authorization."; return
        }
        teslaAuthorizationInProgress = true
        defer { teslaAuthorizationInProgress = false }
        var url: URL?
        await perform {
            let authorization = try await self.client.authorizeTesla()
            try authorization.validate()
            try await self.readCanonicalState(expectedRevision: self.revision)
            url = authorization.authorizationURL
        }
        guard let url else { return }
        teslaAuthorizationOwner = historyOwnerID
        defer { teslaAuthorizationOwner = nil }
        do {
            let callback = try await teslaAuthentication.authenticate(url, freshSignIn: freshSignIn)
            await completeTeslaCallback(callback)
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return }
            if let connectionError = error as? ControllerConnectionError, case .cancelled = connectionError { return }
            errorMessage = error.localizedDescription
        }
    }

    func handleTeslaCallback(_ url: URL) async {
        guard TeslaCallback.isCallback(url) else { return }
        if teslaAuthentication.receiveExternalCallback(url) { return }
        await completeTeslaCallback(url)
    }

    private func completeTeslaCallback(_ url: URL) async {
        let callback: TeslaCallback
        do { callback = try TeslaCallback(url) }
        catch {
            if let connectionError = error as? ControllerConnectionError, case .cancelled = connectionError { return }
            errorMessage = error.localizedDescription; return
        }
        guard !completingTeslaStates.contains(callback.state), !completedTeslaStates.contains(callback.state) else { return }
        guard teslaAuthorizationOwner == nil || teslaAuthorizationOwner == (controllerID() ?? "local") else {
            errorMessage = "The paired Pi changed during Tesla approval. Connect Tesla again for this Pi."; return
        }
        completingTeslaStates.insert(callback.state)
        defer { completingTeslaStates.remove(callback.state) }
        // A callback may arrive while a local save is completing. Do not lose it
        // or send the same authorization code twice through two callback routes.
        for _ in 0..<1000 {
            if !busy { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !busy else { errorMessage = "Finish the current change, then reconnect Tesla."; return }
        await perform {
            // A code is single-use. Even an uncertain response is followed by a
            // refresh or a new authorization, never an automatic second send.
            self.completedTeslaStates.append(callback.state)
            self.completedTeslaStates = Array(self.completedTeslaStates.suffix(16))
            try await self.client.completeTeslaAuthorization(code: callback.code, state: callback.state)
            do { try await self.readCanonicalState(expectedRevision: self.revision) }
            catch { self.markDisconnected(); throw error }
        }
    }

    func refreshTesla() async {
        await teslaOperation(quiet: true) {
            do { try await self.client.refreshTesla() }
            catch {
                // The Pi saves the car list and approval status before a sleeping car fails its battery read; show them.
                try? await self.readCanonicalState(expectedRevision: self.revision)
                throw error
            }
        }
    }
    func selectTeslaVehicle(_ id: String) async {
        guard !id.isEmpty, id.utf8.count <= 128 else { return }
        teslaCommandMessage = nil
        await teslaOperation { try await self.client.selectTeslaVehicle(id) }
    }
    /// Home must never point at a car SPARC can no longer reach, so the virtual car takes over before Tesla is removed.
    func disconnectTesla() async {
        teslaCommandMessage = nil
        guard await leaveTeslaForVirtualCar() else { return }
        await teslaOperation { try await self.client.disconnectTesla(accountId: nil) }
    }
    /// On a Pi that holds one Tesla account, a new sign-in replaces the car list, so charging moves to the
    /// virtual car until a car from that account is chosen. A Pi that holds several accounts adds it instead.
    func switchTeslaAccount() async {
        if teslaHoldsSeveralAccounts { await addTeslaAccount(); return }
        guard await leaveTeslaForVirtualCar() else { return }
        await authorizeTesla(freshSignIn: true)
    }
    /// True when the Pi lists its Tesla accounts, so one more can be added and each removed on its own.
    var teslaHoldsSeveralAccounts: Bool { connections?.tesla.accounts != nil }
    var teslaAccounts: [ControllerConnections.Tesla.Account] { connections?.tesla.accounts ?? [] }
    /// Signs in to one more Tesla account. The car SPARC charges with stays as it is.
    func addTeslaAccount() async {
        guard teslaHoldsSeveralAccounts else { await switchTeslaAccount(); return }
        await authorizeTesla(freshSignIn: true)
    }
    /// Forgets one Tesla account. If it owns the car in use, charging moves to the virtual car first.
    func removeTeslaAccount(_ id: String) async {
        teslaCommandMessage = nil
        guard teslaHoldsSeveralAccounts else { await disconnectTesla(); return }
        guard teslaAccounts.contains(where: { $0.id == id }) else { return }
        if connections?.tesla.accountId == id || teslaAccounts.count == 1 {
            guard await leaveTeslaForVirtualCar() else { return }
        }
        await teslaOperation { try await self.client.disconnectTesla(accountId: id) }
    }
    /// Charges with one Tesla. The Pi only changes car while the virtual car is in use, so a different
    /// Tesla goes through the virtual car first; if the new car can't take over, the virtual car stays.
    func useTeslaCar(_ id: String) async {
        teslaCommandMessage = nil
        guard connections?.tesla.vehicles?.contains(where: { $0.id == id }) == true else { return }
        if activeConnectionMode == .tesla, connections?.tesla.vehicleId == id { teslaActivationWanted = nil; return }
        if connections?.tesla.vehicleId != id {
            guard await leaveTeslaForVirtualCar() else { return }
            await selectTeslaVehicle(id)
            guard errorMessage == nil, connections?.tesla.vehicleId == id else { return }
        }
        await useTeslaForCharging()
        if activeConnectionMode == .tesla, connections?.tesla.vehicleId == id {
            teslaActivationWanted = nil; teslaApprovalWatchUntil = nil
        } else if connections?.tesla.keyPaired != true, errorMessage?.lowercased().contains("approve") == true {
            // Waiting only on Tesla's approval: remember the choice so it completes by itself, and say so.
            teslaActivationWanted = id
            watchTeslaApproval()
            errorMessage = nil
            teslaCommandMessage = "Approve SPARC in the Tesla app. Your Tesla takes over by itself as soon as you do."
        }
    }
    /// The owner is approving SPARC in the Tesla app: look for the answer every 10 seconds for 15 minutes.
    func watchTeslaApproval() {
        teslaApprovalWatchUntil = now().addingTimeInterval(15 * 60)
        lastTeslaAutoRefresh = nil
    }
    /// The owner is approving SPARC for this Tesla; it takes over charging by itself once Tesla says yes.
    func waitForTeslaApproval(of id: String) {
        guard connections?.tesla.vehicles?.contains(where: { $0.id == id }) == true else { return }
        teslaActivationWanted = id
        watchTeslaApproval()
    }
    /// The owner chose another car; forget a Tesla that was waiting for approval to take over.
    func cancelTeslaActivation() {
        teslaActivationWanted = nil; teslaApprovalWatchUntil = nil
    }
    var isWaitingForTeslaApproval: Bool { teslaActivationWanted != nil && !teslaKeyApproved }

    /// What an owner should never have to tap: choosing an account's only car, noticing that Tesla approved SPARC,
    /// switching charging to the Tesla the owner already chose once it can, and keeping its battery reading fresh.
    /// Runs after each successful poll; background reads never raise an alert.
    func autopilot() async {
        guard !isDemo, !busy, !refreshing, controllerReachable, !connectionsIsStale,
              let tesla = connections?.tesla, tesla.configured, tesla.authorized else { return }
        let now = now()
        if tesla.vehicleId == nil {
            guard let cars = tesla.vehicles, cars.count == 1 else { return }
            await quietly { await self.selectTeslaVehicle(cars[0].id) }
            return
        }
        if let wanted = teslaActivationWanted, wanted == tesla.vehicleId, activeConnectionMode != .tesla,
           tesla.commandsReady == true {
            await quietly { await self.activateConnection(.tesla) }
            if activeConnectionMode == .tesla {
                cancelTeslaActivation()
                teslaCommandMessage = "Tesla approved SPARC. SPARC now charges your Tesla."
            }
            return
        }
        let watching = teslaActivationWanted != nil || (teslaApprovalWatchUntil.map { $0 > now } ?? false)
        let viewing = profileConnectionMode == .tesla && profileTeslaID == tesla.vehicleId
        guard watching || viewing else { return }
        // Each check costs Tesla API calls: often only while an approval is awaited, otherwise every 90 seconds.
        let interval: TimeInterval = watching && !teslaKeyApproved ? 10 : 90
        if let last = lastTeslaAutoRefresh, now.timeIntervalSince(last) < interval { return }
        lastTeslaAutoRefresh = now
        let owner = controllerID(), expected = revision
        // A sleeping car fails its battery read, but the Pi still saves the car list and Tesla's approval answer.
        try? await client.refreshTesla()
        guard owner == controllerID(), expected == revision, !busy, !isDemo else { return }
        try? await readCanonicalState(expectedRevision: expected)
        noteTeslaKeyApproval()
        if teslaKeyApproved, teslaActivationWanted == nil { teslaApprovalWatchUntil = nil }
    }
    private func quietly(_ action: () async -> Void) async {
        let shown = errorMessage
        await action()
        errorMessage = shown
    }
    /// Reads the car again first, because the Pi only switches to a Tesla whose current state it has just received.
    func useTeslaForCharging() async {
        await refreshTesla()
        guard errorMessage == nil else { return }
        await activateConnection(.tesla)
    }
    private func leaveTeslaForVirtualCar() async -> Bool {
        guard activeConnectionMode == .tesla else { return true }
        await activateConnection(.virtual)
        return errorMessage == nil && activeConnectionMode == .virtual
    }
    func activateConnection(_ mode: ControllerConnectionMode) async {
        guard !isDemo, !busy, !connectionsIsStale, mode == .virtual || mode == .tesla else {
            errorMessage = "Connect to your SPARC box before selecting a charging provider."; return
        }
        if mode == .tesla, connections?.tesla.commandsReady != true {
            // Tesla approved the key but the Pi's signed link didn't answer: the Tesla app can't fix that.
            errorMessage = connections?.tesla.keyPaired == true
                ? (connections?.tesla.error ?? "Tesla approved SPARC, but the local proxy on your SPARC box isn't ready yet. Try again in a minute.")
                : "Approve SPARC in the Tesla app before charging with your Tesla."
            return
        }
        await perform {
            try await self.client.activateConnection(mode)
            do {
                try await self.readCanonicalState(expectedRevision: self.revision)
                guard self.connections?.activeMode == mode else {
                    throw ControllerConnectionError.unavailable("Your SPARC box has not confirmed the active charging provider. Refresh before using charging controls.")
                }
                self.teslaCommandMessage = nil
            } catch { if !isCancellation(error) { self.markDisconnected() }; throw error }
        }
    }
    /// `readBack` reads the car again a few seconds after Tesla accepts; Siri answers as soon as Tesla accepts.
    /// What a tap on a Tesla command does: send it, or show why it can't work yet without sending anything.
    func requestTeslaCommand(_ command: TeslaChargeCommand, value: Int? = nil) async {
        if let problem = teslaCommandProblem(command, value: value) {
            teslaProblem = problem
            return
        }
        await sendTeslaCommand(command, value: value)
    }

    /// Why `command` can't work with the Tesla as SPARC last saw it, worded for the owner; nil when it can, or when
    /// the phone doesn't know. The Pi checks the car again before sending, so an unknown never blocks here.
    func teslaCommandProblem(_ command: TeslaChargeCommand, value: Int? = nil) -> TeslaCommandProblem? {
        guard !isDemo else { return nil }
        if connectionsIsStale || !isControllerConnected {
            return .init(title: "Can't reach your SPARC box",
                         message: "Commands go to your Tesla through your SPARC box. Make sure it's on and your iPhone is nearby, then try again.")
        }
        guard let tesla = connections?.tesla, tesla.authorized, let id = tesla.vehicleId, profileTeslaID == id else {
            return .init(title: "Connect your Tesla", message: "Sign in with Tesla in Settings, then choose your car.")
        }
        if !teslaKeyApproved {
            return .init(title: "Approve SPARC in the Tesla app",
                         message: "Tesla asks you to approve SPARC once before it can start or stop charging.",
                         fix: tesla.keyPairingURL == nil ? nil : .approveInTeslaApp)
        }
        if activeConnectionMode != .tesla {
            return .init(title: "Your Tesla isn't charging with SPARC yet",
                         message: "SPARC is set to charge the virtual car. Switch to this Tesla first; nothing starts until you tap a command.",
                         fix: .chargeWithTesla)
        }
        guard let reading = tesla.chargeState else { return nil }
        let asleep = reading.asleep == true
        let state = reading.state.lowercased()
        if command != .setLimit, reading.atHome == false {
            let away = reading.homeDistanceMeters.map { "It's about \(SPARCFormat.distance(meters: $0)) from home. " } ?? ""
            return .init(title: "Your Tesla isn't at home",
                         message: away + "SPARC only starts and stops charging at home, where it knows your electricity prices. Use the Tesla app while you're away.")
        }
        // An asleep car's last report still says how it was left: it can't be plugged in without waking up.
        if reading.stale != true || asleep {
            switch command {
            case .start:
                if !reading.pluggedIn || state == "unplugged" {
                    return .init(title: "Your Tesla isn't plugged in",
                                 message: reading.parked == false ? "Park it and plug it in to start charging."
                                     : "It's parked and not charging. Plug it in to start charging.")
                }
                if state == "complete" {
                    let limit = reading.targetPercent.map { " its \(Int($0.rounded()))%" } ?? " its"
                    return .init(title: "Your Tesla is already charged",
                                 message: "It reached\(limit) charge limit, so there's nothing to start. Raise the charge limit to charge more.")
                }
                if state == "charging" { return .init(title: "Your Tesla is already charging", message: "There's nothing to start.") }
            case .stop:
                if ["complete", "paused", "stopped", "unplugged"].contains(state) {
                    return .init(title: "Your Tesla isn't charging", message: "There's nothing to stop.")
                }
            case .setLimit:
                break
            }
        }
        if asleep && tesla.permissions?.wake != true {
            return .init(title: "Your Tesla is asleep",
                         message: "SPARC isn't allowed to wake it. Open the Tesla app to wake it, or sign in with Tesla again and allow Vehicle Commands so SPARC can wake it for you.",
                         fix: .allowMoreAccess)
        }
        return nil
    }

    /// The button on a Tesla warning.
    func resolveTeslaProblem(_ fix: TeslaCommandProblem.Fix) async {
        teslaProblem = nil
        switch fix {
        case .chargeWithTesla: if let id = profileTeslaID { await useTeslaCar(id) }
        // A fresh sign-in, so the owner picks the account that has this car (several accounts may be saved).
        case .allowMoreAccess: await authorizeTesla(freshSignIn: true)
        case .approveInTeslaApp: if let id = profileTeslaID { waitForTeslaApproval(of: id) }
        }
    }

    /// Wake the Tesla, or save or forget where it lives. Sent only when the owner taps it: Tesla bills each one.
    func reviewTeslaSchedules(vehicle: String) async throws -> TeslaScheduleReview {
        guard canSendTeslaCommands, profileTeslaID == vehicle, !busy else {
            throw ControllerConnectionError.unavailable("Reconnect to the active Tesla and try again.")
        }
        let review = try await client.reviewTeslaSchedules(vehicle: vehicle)
        try review.validate(for: vehicle)
        return review
    }

    func setTeslaBackup(vehicle: String, change: TeslaBackupChange) async throws {
        guard canSendTeslaCommands, profileTeslaID == vehicle, !busy else {
            throw ControllerConnectionError.unavailable("Reconnect to the active Tesla and review the timer.")
        }
        defer { Task { await refresh() } }
        let receipt = try await client.setTeslaBackup(vehicle: vehicle, change: change)
        try change.validate(receipt, vehicle: vehicle)
    }

    func removeTeslaSchedule(vehicle: String, item: TeslaScheduleReview.Schedule) async throws {
        guard canSendTeslaCommands, profileTeslaID == vehicle, !busy else {
            throw ControllerConnectionError.unavailable("Reconnect and review the schedule again.")
        }
        var verified = false
        await perform {
            let receipt = try await self.client.removeTeslaSchedule(vehicle: vehicle, confirmation: item.confirmation)
            try receipt.validate(vehicle: vehicle, schedule: item.id)
            verified = true
        }
        guard verified else {
            throw ControllerConnectionError.unavailable(errorMessage ?? "Check Scheduled Charging in the Tesla app.")
        }
        await refresh()
    }

    func teslaAction(_ action: TeslaAction) async {
        teslaCommandMessage = nil
        pendingTeslaAction = action
        await teslaOperation { try await self.client.teslaAction(action) }
        pendingTeslaAction = nil
        guard errorMessage == nil else { return }
        teslaCommandMessage = switch action {
        case .wake: "Your Tesla is awake."
        case .setHome: "Home saved. SPARC now knows when your Tesla is home."
        case .clearHome: "Home forgotten."
        }
    }

    /// Saves the selected Tesla's home: `place`, looked up from its address, or where the car is now when nil.
    func saveTeslaHome(_ place: HomePlace?) async {
        guard let place else { await teslaAction(.setHome); return }
        do { try place.validate() } catch { errorMessage = error.localizedDescription; return }
        teslaCommandMessage = nil
        pendingTeslaAction = .setHome
        await teslaOperation { try await self.client.setTeslaHome(place) }
        pendingTeslaAction = nil
        if HomeRequest.isOlderPiRefusal(errorMessage) { errorMessage = HomeRequest.updateMessage }
        guard errorMessage == nil else { return }
        teslaCommandMessage = "Home saved. SPARC compares your Tesla with it each time it reads the car."
    }

    func sendTeslaCommand(_ command: TeslaChargeCommand, value: Int? = nil, readBack: Bool = true) async {
        guard !busy, canSendTeslaCommands else {
            errorMessage = "Use Tesla for charging and refresh verification before sending a command."; return
        }
        do { try command.validate(value: value) } catch { errorMessage = error.localizedDescription; return }
        teslaCommandMessage = nil
        teslaCommandGeneration &+= 1
        let generation = teslaCommandGeneration
        pendingAction = command == .start ? .teslaStart : command == .stop ? .teslaStop : .teslaLimit
        await perform {
            let read = try await self.sendChecked("tesla_command") { try await self.client.teslaCommand(command, value: value) }
            self.teslaCommandMessage = switch command {
            case .start: "Your Tesla is starting to charge."
            case .stop: "Your Tesla stopped charging."
            case .setLimit: "Charge limit set to \(value!)%."
            }
            if !read { await self.confirmAccepted("Tesla accepted it. SPARC shows the car's new state as soon as your SPARC box answers again.") }
        }
        pendingAction = nil
        if let error = errorMessage?.lowercased(), error.contains("virtual-key") {
            // The Pi checked the key just now and Tesla refused it: ask for approval again. A proxy problem on the
            // Pi leaves the approval alone.
            forgetTeslaKeyApproval()
            return
        }
        guard readBack, errorMessage == nil, teslaCommandMessage != nil, controllerReachable else { return }
        // Give the car a moment to act, then show its own reading instead of asking the owner to refresh.
        // A newer command reads the car itself.
        do { try await Task.sleep(for: commandSettleDelay) } catch { return }
        guard generation == teslaCommandGeneration else { return }
        await waitUntilIdle()
        guard generation == teslaCommandGeneration else { return }
        await quietly { await self.refreshTesla() }
    }
    /// A reply lost on its way back doesn't mean the request was lost. The Pi records every change it makes,
    /// so read that record before calling it a failure. The request itself is never sent twice.
    /// Returns true when it already read the Pi's state while checking.
    private func sendChecked(_ operation: String, _ send: () async throws -> Void) async throws -> Bool {
        let before = control?.sequence
        do { try await send(); return false }
        catch {
            guard ControllerReadRecovery.isRecoverable(error), !isCancellation(error), let before else { throw error }
            let expected = revision
            for delay in [Duration.zero] + confirmRetryDelays {
                if delay > .zero { try await Task.sleep(for: delay) }
                guard expected == revision else { throw error }
                if (try? await readCanonicalState(expectedRevision: expected)) != nil { break }
            }
            guard let record = control, record.sequence > before, record.operation == operation,
                  record.clientId == nil || registeredClients?.currentClientId == nil
                    || record.clientId == registeredClients?.currentClientId else { throw error }
            return true
        }
    }
    /// After the Pi accepted a change, a lost read must not look like a failed change: read twice more,
    /// then leave it to polling, which reconnects by itself. No alert; the note says what happened.
    private func confirmAccepted(_ note: String) async {
        let expected = revision
        for delay in [Duration.zero] + confirmRetryDelays {
            if delay > .zero { do { try await Task.sleep(for: delay) } catch { return } }
            guard expected == revision else { return }
            do { try await readCanonicalState(expectedRevision: expected); return }
            catch where isCancellation(error) { return }
            catch {}
        }
        markDisconnected()
        // "Connecting…" while polling reaches the box again, as after any dropped link.
        if failingSince == nil { failingSince = now() }
        if !isReconnecting { isReconnecting = true }
        connectionMessage = note
    }
    private func teslaOperation(quiet: Bool = false, _ operation: () async throws -> Void) async {
        guard !isDemo, !busy, !connectionsIsStale else { errorMessage = "Connect to your SPARC box before changing Tesla access."; return }
        await perform(quiet: quiet) {
            try await operation()
            do { try await self.readCanonicalState(expectedRevision: self.revision) }
            catch { if !isCancellation(error) { self.markDisconnected() }; throw error }
        }
    }

    func saveWeekly(_ schedule: WeeklySchedule) async {
        guard !busy else { return }
        do { try schedule.validate() } catch { errorMessage = error.localizedDescription; return }
        await perform {
            if !self.isDemo { try await self.client.saveWeekly(schedule) }
            self.weekly = schedule
            if self.isDemo { self.applyDemoGoal(); self.persistDemoSettings() }
        }
        if !isDemo && errorMessage == nil { await refresh() }
    }
    // MARK: Charging habits

    /// The Pi's question about the Tesla's latest plug-in, while it is open.
    var chargingQuestion: ChargingQuestion? {
        guard !isDemo, activeConnectionMode == .tesla, let question = snapshot.chargingQuestion else { return nil }
        if let decide = question.decideAt, decide <= now() { return nil }
        return question
    }

    var supportsChargingInsights: Bool {
        guard isControllerConnected, !isDemo, activeConnectionMode == .tesla,
              profileConnectionMode == .tesla, let vehicle = chargingHabits?.vehicleId,
              vehicle == connections?.tesla.vehicleId, vehicle == profileTeslaID,
              chargingHabitsMessage == nil else { return false }
        return chargingHabits?.alerts?.version == 1
    }

    private var habitsRequest = 0

    func saveChargingAlert(_ alert: ChargingAlert, enabled: Bool) async {
        guard !busy, supportsChargingInsights, let vehicle = chargingHabits?.vehicleId else { return }
        habitsRequest += 1
        await perform {
            let owner = self.nightNotesKey
            let result = try await self.client.saveChargingAlert(vehicle: vehicle, alert: alert, enabled: enabled)
            guard owner == self.nightNotesKey, result.vehicleId == vehicle, !self.isDemo,
                  result.alerts?.isEnabled(alert) == enabled else { throw ControllerConnectionError.cancelled }
            self.habitsRequest += 1
            self.chargingHabits = result
            self.chargingHabitsMessage = nil
        }
    }

    func refreshChargingHabits() async {
        guard !isDemo else { return }
        habitsRequest += 1
        let request = habitsRequest
        do {
            let owner = nightNotesKey
            let value = try await client.fetchChargingHabits()
            guard request == habitsRequest, owner == nightNotesKey, !isDemo else { return }
            if let vehicle = value.vehicleId, vehicle != connections?.tesla.vehicleId { return }
            if chargingHabits != value { chargingHabits = value }
            if value.vehicleId != nil { notePlugIns(value.plugIns) }
            chargingHabitsMessage = nil
        } catch where isCancellation(error) {
        } catch {
            if request == habitsRequest { chargingHabitsMessage = error.localizedDescription }
        }
    }

    /// Saves the time you usually plug in. The demo keeps it on this iPhone only.
    func saveChargingHabits(plugInMinutes: Int?) async {
        guard !busy else { return }
        if let plugInMinutes, !(0..<1440).contains(plugInMinutes) { errorMessage = ScheduleValidationError.time.localizedDescription; return }
        await perform {
            if self.isDemo {
                var local = self.chargingHabits ?? .empty
                local.answer = plugInMinutes.map { ChargingHabits.Answer(plugInMinutes: $0, answeredAt: self.now()) }
                self.chargingHabits = local
            } else {
                let owner = self.nightNotesKey
                let value = try await self.client.saveChargingHabits(plugInMinutes: plugInMinutes)
                guard owner == self.nightNotesKey, value.vehicleId == nil || value.vehicleId == self.connections?.tesla.vehicleId else { return }
                self.chargingHabits = value
                self.chargingHabitsMessage = nil
            }
        }
    }

    func answerChargingQuestion(_ question: ChargingQuestion, choice: ChargingChoice) async {
        guard !isDemo, !busy else { return }
        await perform {
            if let reply = try await self.client.answerChargingQuestion(id: question.id, choice: choice) { self.applySnapshot(reply) }
        }
        if errorMessage == nil { await refresh(); await refreshChargingHabits() }
    }

    func saveToday(target: Int, departure: Date) async {
        guard !busy else { return }
        let value = TodayOverride(targetPercent: target, departure: departure)
        do { try value.validate(now: now()) } catch { errorMessage = error.localizedDescription; return }
        await perform {
            if !self.isDemo { try await self.client.saveToday(value) }
            self.today = value
            if self.isDemo { self.applyDemoGoal(); self.persistDemoSettings() }
        }
        if !isDemo && errorMessage == nil { await refresh() }
    }
    func clearToday() async {
        await perform {
            if !self.isDemo { try await self.client.saveToday(nil) }
            self.today = nil
            if self.isDemo { self.applyDemoGoal(); self.persistDemoSettings() }
        }
        if !isDemo && errorMessage == nil { await refresh() }
    }

    func chargeNow() async { await command("charge_now") }
    func pauseCharging() async { await command("pause") }
    func resumeCharging() async { await command("resume") }
    func endCharging() async { await command("end") }

    func forgetController() {
        guard !busy else { return }
        do {
            try ControllerVault.shared.clear()
            clearControllerState()
        } catch { errorMessage = error.localizedDescription }
    }

    /// Drops everything read from the previous controller, after forgetting it or switching to another
    /// saved one, so nothing from one box is shown as the other's.
    func clearControllerState() {
        defaults.removeObject(forKey: historyCacheKey)
        defaults.removeObject(forKey: combinedSavingsCacheKey)
        defaults.removeObject(forKey: nightNotesKey)
        nightNotes = ChargingNightNotes(); nightPrices = [:]
        combinedSavings = nil; combinedSavingsIsStale = true; lastCombinedSavingsAttempt = nil
        invalidateCacheWrites()
        revision += 1; controllerName = nil; isReconnecting = false; userRefreshGeneration &+= 1
        controllerReachable = false; failingSince = nil; lastSettingsRead = nil
        lastSync = nil; controllerClockOffset = nil
        teslaActivationWanted = nil; teslaApprovalWatchUntil = nil; lastTeslaAutoRefresh = nil
        if !isDemo {
            snapshot = .disconnected(now: now()); hasLiveTelemetry = false; isControllerTest = false
            virtualCarEnabled = true; weekly = .default; today = nil; records = []
            historySessions = []; historyWeek = nil; historyUpdatedAt = nil
            historyNextCursor = nil; historyIsStale = true; historyMessage = nil
            teslaHistory = nil; teslaHistoryIsStale = true; teslaHistoryMessage = nil
            campaign = nil; campaignIsStale = true; chargingHabits = nil; chargingHabitsMessage = nil
            developerState = nil; developerStateIsStale = true; control = nil; registeredClients = nil
            connections = nil; connectionsIsStale = true; profileName = nil
        }
        errorMessage = nil; connectionMessage = nil
    }

    // MARK: Profile

    /// Renames the SPARC box on the Pi; empty goes back to "SPARC". Returns whether it was saved.
    @discardableResult
    func renameBox(_ raw: String) async -> Bool {
        let name = BoxName.clean(raw) ?? BoxName.defaultName
        if BoxName.isTooLong(name) { errorMessage = "Use a name of \(BoxName.maxLength) letters or fewer."; return false }
        guard name != boxName else { return true }
        if isDemo { profileName = name; return true }
        guard !busy else { return false }
        pendingAccountAction = .saveName
        defer { pendingAccountAction = nil }
        await perform {
            try await self.client.saveProfile(name: name == BoxName.defaultName ? "" : name)
            self.profileName = name
        }
        guard errorMessage == nil else { return false }
        await persistControllerData()
        return true
    }

    /// "Log out" for a remote: the Pi takes this phone off its list, then this phone forgets the Pi.
    /// There's no account to sign out of. The phone forgets the Pi even when the Pi can't be reached.
    func disconnectThisPhone() async {
        guard !busy, pendingAccountAction == nil else { return }
        if !isDemo {
            pendingAccountAction = .disconnect
            let attempt = Task { try await self.client.forgetThisPhone() }
            let limit = Task { try await Task.sleep(for: .seconds(8)); attempt.cancel() }
            _ = try? await attempt.value
            limit.cancel()
            pendingAccountAction = nil
        }
        forgetController()
    }

    /// Erases the owner's settings, car sign-ins and saved phones on the Pi and names it SPARC again.
    /// Wi-Fi, pairing and history stay. Returns whether the Pi confirmed it.
    @discardableResult
    func resetController() async -> Bool {
        guard !isDemo else { errorMessage = "Connect to your SPARC box to reset it."; return false }
        guard !busy else { return false }
        pendingAccountAction = .reset
        defer { pendingAccountAction = nil }
        await perform { try await self.client.resetController() }
        guard errorMessage == nil else { return false }
        profileName = nil
        forgetLocalLinks()
        await refresh()
        return true
    }

    /// Readies the SPARC box for someone else: it also erases charging history and every phone, this one included.
    /// Returns whether the Pi confirmed it. Nothing is read from the box afterwards, because any request would put this
    /// iPhone back on its list: the caller forgets the box next.
    @discardableResult
    func resetForNewOwner() async -> Bool {
        guard !isDemo else { errorMessage = "Connect to your SPARC box to reset it."; return false }
        // A change already on its way is waited for below, not a reason to drop the owner's confirmed reset.
        guard pendingAccountAction == nil else { return false }
        pendingAccountAction = .newOwner
        defer { pendingAccountAction = nil }
        // Whatever is still talking to the box (a refresh, a Tesla step) ends first. From the moment nothing is,
        // the reset holds `busy`, so nothing new starts.
        while refreshTask != nil || busy {
            if let refreshTask { _ = await refreshTask.value } else { await waitUntilIdle() }
        }
        let ran = await perform { try await self.client.resetControllerForNewOwner() }
        guard ran, errorMessage == nil else {
            if !ran { errorMessage = "SPARC is busy. Try again in a moment." }
            return false
        }
        if let id = controllerID() { forgetGivenAwayBox(id) }
        return true
    }

    /// This iPhone's own links to a box that went to a new owner: its Calendar link, the car it showed and what it
    /// kept of the box's history and savings. Nothing of the last owner shows if the box is set up here again.
    func forgetGivenAwayBox(_ deviceID: String) {
        if controllerID() == deviceID { forgetLocalLinks() }
        for prefix in ["sparc.carProfile.v1.", "sparc.teslaKeyConfirmed.v1.", "sparc.controller.history.v1.", "sparc.combinedSavings.v1."] {
            defaults.removeObject(forKey: prefix + deviceID)
        }
        defaults.removeObject(forKey: "sparc.nightNotes.v1." + deviceID)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("sparc.nightNotes.v2." + deviceID + ".") {
            defaults.removeObject(forKey: key)
        }
        if boxGivenAway == deviceID { boxGivenAway = nil }
    }

    private func noteNewOwnerRefusal(_ error: Error) {
        guard !isDemo, NewOwnerReset.isRefusal(error), let id = controllerID(), boxGivenAway != id else { return }
        boxGivenAway = id
    }

    /// After a reset, this phone's own links to the old setup go too: its Calendar link and the car it showed.
    private func forgetLocalLinks() {
        sleepCalendar.forgetLink()
        let key = "sparc.carProfile.v1." + (controllerID() ?? "local")
        if selectedCarProfile != nil { selectedCarProfile = nil; defaults.removeObject(forKey: key) }
        cancelTeslaActivation()
    }

    private func command(_ value: String) async {
        if !isDemo, activeConnectionMode == .tesla {
            await requestTeslaCommand(value == "pause" || value == "end" ? .stop : .start)
            return
        }
        guard !busy else { return }
        pendingAction = PendingAction(command: value)
        defer { pendingAction = nil }
        await perform {
            if self.isDemo {
                guard self.virtualCarEnabled, self.snapshot.state != .unplugged else { throw DemoError.unplugged }
                guard self.snapshot.state != .offline else { throw DemoError.offline }
                self.forcedDemoState = nil
                self.applyDemoGoal()
                guard var car = self.demoCar else { throw DemoError.unplugged }
                try car.command(value, now: self.now())
                self.demoCar = car
                self.applySnapshot(car.snapshot(now: self.now()))
            } else {
                let before = self.control?.sequence
                var reply: ChargeSnapshot?
                let read = try await self.sendChecked(value) { reply = try await self.client.commandReply(value) }
                if !read, !self.applyCommandReply(reply, operation: value, after: before) {
                    await self.confirmAccepted("Sent. SPARC shows the new charging state as soon as your SPARC box answers again.")
                }
            }
        }
    }

    /// The Pi answers a charging command with the state it now has, stamped with its change record. When the
    /// record shows this command, that reply is the confirmation, and no second read is needed: over
    /// Bluetooth that read cost about four seconds. Settings follow on the next full poll.
    private func applyCommandReply(_ reply: ChargeSnapshot?, operation: String, after before: Int?) -> Bool {
        guard let reply, let record = reply.control, record.operation == operation,
              before.map({ record.sequence > $0 }) ?? true else { return false }
        applySnapshot(reply)
        controllerReachable = true; failingSince = nil
        if isReconnecting { isReconnecting = false }
        if connectionMessage != nil { connectionMessage = nil }
        return true
    }
    private func applySnapshot(_ update: ChargeSnapshot) {
        let read = now()
        lastSync = read
        noteControllerClock(update, readAt: read)
        if let incoming = update.control?.sequence, let current = control?.sequence, incoming < current { return }
        if let incoming = update.control, control != incoming { control = incoming }
        if snapshot != update { snapshot = update }
        let live = update.virtualCar != true && update.controlOnly != true && update.state != .offline && update.telemetryStale != true
        let test = update.virtualCar == true || update.controlOnly == true
        if hasLiveTelemetry != live { hasLiveTelemetry = live }
        if isControllerTest != test { isControllerTest = test }
    }
    /// The Pi's own readings (virtual car, or no car) carry its clock at the moment it answered; a Tesla
    /// reading carries the car's last report, which says nothing about the Pi's clock.
    private func noteControllerClock(_ update: ChargeSnapshot, readAt: Date) {
        var offset: TimeInterval?
        if !isDemo, update.virtualCar == true || update.controlOnly == true {
            let raw = update.updatedAt.timeIntervalSince(readAt)
            if raw.isFinite, abs(raw) > Self.clockTolerance { offset = (raw / 60).rounded() * 60 }
        }
        // A few seconds of Bluetooth delay must never redraw the screen: only a real change is published.
        if let old = controllerClockOffset, let offset, abs(offset - old) < 120 { return }
        if controllerClockOffset != offset { controllerClockOffset = offset }
    }
    private func markDisconnected() {
        controllerReachable = false; lastSettingsRead = nil
        combinedSavingsIsStale=true
        if snapshot.state != .offline { snapshot.state = .offline }
        if snapshot.powerKW != 0 { snapshot.powerKW = 0 }
        if hasLiveTelemetry { hasLiveTelemetry = false }
        if isControllerTest { isControllerTest = false }
        if !historyIsStale { historyIsStale = true }
        if !teslaHistoryIsStale { teslaHistoryIsStale = true }
        if !campaignIsStale { campaignIsStale = true }
        if !developerStateIsStale { developerStateIsStale = true }
        if !connectionsIsStale { connectionsIsStale = true }
    }
    private func readCanonicalState(expectedRevision: Int) async throws {
        let expectedOwner = controllerID()
        let settings = try await client.fetchSettings()
        try settings.weekly.validate(); try settings.campaign?.validate()
        try settings.developer?.validate(); try settings.control?.validate()
        try settings.connections?.validate()
        try settings.sleepCalendar?.validate()
        if let override = settings.today, override.departure > now() { try override.validate(now: now()) }
        guard revision == expectedRevision, controllerID() == expectedOwner, !isDemo else { return }
        let override = (settings.today?.departure ?? .distantPast) > now() ? settings.today : nil
        let previousProfile = activeCarProfileID
        let previousSequence = control?.sequence ?? 0
        let configurationChanged = weekly != settings.weekly || today != override || campaign != settings.campaign
            || control?.sequence != settings.control?.sequence || connections?.revision != settings.connections?.revision
        // Settings are independently authenticated and useful even if vehicle
        // telemetry is temporarily unavailable. Keep their confirmed values.
        if (settings.control?.sequence ?? Int.max) >= (control?.sequence ?? 0) {
            if weekly != settings.weekly { weekly = settings.weekly }
            if campaign != settings.campaign { campaign = settings.campaign }
            if campaignIsStale { campaignIsStale = false }
            if today != override { today = override }
            if developerState != settings.developer { developerState = settings.developer }
            if developerStateIsStale != (settings.developer == nil) { developerStateIsStale = settings.developer == nil }
            if let value = settings.control, control != value { control = value }
            if registeredClients != settings.clients { registeredClients = settings.clients }
            // A Pi from before names sends none; keep what this phone last saw.
            if let value = settings.profile, profileName != value.name { profileName = value.name }
            if settings.control?.operation == "reset_controller", let after = settings.control?.sequence,
               after > previousSequence { forgetLocalLinks() }
            if connections != settings.connections { connections = settings.connections }
            noteTeslaKeyApproval()
            if sleepCalendarStatus != settings.sleepCalendar { sleepCalendarStatus = settings.sleepCalendar }
            if activeCarProfileID != previousProfile {
                snapshot = .disconnected(now: now()); hasLiveTelemetry = false; isControllerTest = false
                teslaHistory = nil; teslaHistoryIsStale = true
                errorMessage = nil
            }
            if connectionsIsStale != (settings.connections == nil) { connectionsIsStale = settings.connections == nil }
            if let value = settings.virtualCarEnabled, virtualCarEnabled != value { virtualCarEnabled = value }
            lastSettingsRead = now()
        }
        let update: ChargeSnapshot
        do {
            update = try await client.fetchSnapshot()
            try update.validate()
        } catch {
            await persistControllerData(force: busy || configurationChanged)
            throw error
        }
        guard revision == expectedRevision, controllerID() == expectedOwner, !isDemo else { return }
        if settings.virtualCarEnabled == nil, let value = update.virtualCar, virtualCarEnabled != value { virtualCarEnabled = value }
        applySnapshot(update)
        controllerReachable = true; failingSince = nil
        if isReconnecting { isReconnecting = false }
        if connectionMessage != nil { connectionMessage = nil }
        let reached = await client.currentRoute()
        if route != reached { route = reached }
        await persistControllerData(force: busy || configurationChanged)
    }
    /// Runs one change on the Pi; false when another was already running, so nothing was sent.
    @discardableResult
    private func perform(quiet: Bool = false, _ operation: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busyIsQuiet = quiet
        busy = true; revision += 1; errorMessage = nil
        #if DEBUG
        let started = SPARCTiming.now
        #endif
        defer {
            #if DEBUG
            SPARCTiming.log("action \(pendingAction.map { "\($0)" } ?? "save")", since: started)
            #endif
            busy = false
            let waiting = mutationWaiters; mutationWaiters.removeAll()
            for waiter in waiting { waiter.resume() }
        }
        do { try await operation() }
        // A screen closing mid-request cancels its task; that is not a failure to show the owner.
        catch where isCancellation(error) { }
        catch { errorMessage = error.localizedDescription; noteNewOwnerRefusal(error) }
        return true
    }
    private func applyDemoGoal() {
        guard isDemo else { return }
        guard virtualCarEnabled else {
            demoCar = nil
            applySnapshot(.noVehicle(now: now(), target: effectiveGoal?.targetPercent ?? weekly.targetPercent))
            return
        }
        var car = demoCar ?? VirtualCarState(now: now())
        car.update(weekly: weekly, today: today, now: now())
        demoCar = car
        var update = car.snapshot(now: now())
        if let forcedDemoState {
            update.state = forcedDemoState
            update.powerKW = forcedDemoState == .charging ? VirtualCarState.powerKW : 0
            if forcedDemoState == .complete { update.batteryPercent = update.targetPercent }
        }
        applySnapshot(update)
    }
    private func persistDemoSettings() {
        if let data = try? JSONEncoder().encode(ControllerSettings(weekly: weekly, today: today, virtualCarEnabled: virtualCarEnabled)) {
            defaults.set(data, forKey: demoSettingsKey)
        }
    }

    private var historyCacheKey: String { "sparc.controller.history.v1." + historyOwnerID }
    private func ensureHistoryOwner() {
        let owner = controllerID() ?? "local"
        guard owner != historyOwnerID else { return }
        invalidateCacheWrites()
        historyOwnerID = owner
        selectedCarProfile = defaults.string(forKey: "sparc.carProfile.v1." + owner)
        combinedSavings=nil;combinedSavingsIsStale=true;lastCombinedSavingsAttempt=nil
        sleepCalendarStatus=nil
        records = []; historySessions = []; historyWeek = nil; historyUpdatedAt = nil
        historyNextCursor = nil; campaign = nil; historyIsStale = true; campaignIsStale = true
        developerState = nil; developerStateIsStale = true; control = nil; registeredClients = nil; lastHistoryAttempt = nil
        connections = nil; connectionsIsStale = true; profileName = nil
        historyMessage = nil
        teslaHistory = nil; teslaHistoryIsStale = true; teslaHistoryMessage = nil
        restoreCachedControllerData()
    }
    private var combinedSavingsCacheKey: String { "sparc.combinedSavings.v1." + historyOwnerID }
    private func restoreCachedControllerData() {
        restoreNightNotes()
        if !isDemo, let data = defaults.data(forKey: combinedSavingsCacheKey), data.count <= 65536,
           let report = try? JSONDecoder().decode(CombinedSavingsReport.self, from: data),
           (try? report.validate(kind: "simulation")) != nil {
            combinedSavings = report; combinedSavingsIsStale = true
        }
        guard !isDemo, let data = defaults.data(forKey: historyCacheKey),
              data.count <= 2 * 1024 * 1024,
              let cache = try? JSONDecoder().decode(ControllerDataCache.self, from: data),
              cache.sessions.count <= 1000,
              (try? cache.week?.validate()) != nil || cache.week == nil,
              cache.sessions.allSatisfy({ (try? $0.validate()) != nil }),
              (try? cache.campaign?.validate()) != nil || cache.campaign == nil else { return }
        historySessions = cache.sessions; historyWeek = cache.week; historyUpdatedAt = cache.generatedAt
        historyNextCursor = cache.nextCursor; campaign = cache.campaign
        if (try? cache.developer?.validate()) != nil { developerState = cache.developer }
        if (try? cache.control?.validate()) != nil { control = cache.control }
        registeredClients = cache.clients
        profileName = cache.profile?.name.flatMap(BoxName.clean)
        if let value = cache.connections, (try? value.validate()) != nil { connections = value }
        if let value = cache.tesla, (try? value.validate()) != nil { teslaHistory = value; teslaHistoryIsStale = true }
        records = cache.sessions.compactMap(\.pricedRecord)
        historyIsStale = true; campaignIsStale = true
        developerStateIsStale = true
        connectionsIsStale = true
        lastPersistedCache = cache; lastCacheWrite = now()
    }
    private func invalidateCacheWrites() {
        cacheWriteGeneration += 1; lastPersistedCache = nil; lastCacheWrite = nil
    }
    private func persistControllerData(force: Bool = true) async {
        guard !isDemo else { return }
        let cache = ControllerDataCache(generatedAt: historyUpdatedAt, week: historyWeek,
                                        sessions: historySessions, nextCursor: historyNextCursor, campaign: campaign,
                                        developer: developerState, control: control, clients: registeredClients, connections: connections,
                                        tesla: teslaHistory?.cached, profile: profileName.map { ControllerProfile(name: $0) })
        guard cache != lastPersistedCache else { return }
        if !force, let lastCacheWrite, now().timeIntervalSince(lastCacheWrite) < 30 { return }
        cacheWriteGeneration += 1
        let generation = cacheWriteGeneration, key = historyCacheKey, owner = historyOwnerID
        guard let data = await cacheEncoder.encode(cache), data.count <= 2 * 1024 * 1024,
              generation == cacheWriteGeneration, owner == historyOwnerID, !isDemo else { return }
        defaults.set(data, forKey: key)
        lastPersistedCache = cache; lastCacheWrite = now()
    }
}

private struct ControllerDataCache: Codable, Equatable, Sendable {
    var generatedAt: Date?
    var week: HistoryWeek?
    var sessions: [HistorySession]
    var nextCursor: Int?
    var campaign: CampaignSchedule?
    var developer: DeveloperVehicleState? = nil
    var control: ControllerControl? = nil
    var clients: ControllerClients? = nil
    var connections: ControllerConnections? = nil
    var tesla: TeslaHistory? = nil
    var profile: ControllerProfile? = nil
}

private actor ControllerCacheEncoder {
    func encode(_ cache: ControllerDataCache) -> Data? { try? JSONEncoder().encode(cache) }
}

private enum DemoError: LocalizedError {
    case unplugged, offline
    var errorDescription: String? {
        switch self {
        case .unplugged: return "Connect the charging cable or turn on Virtual car before starting a charge."
        case .offline: return "Your SPARC box is unavailable. Check its connection and try again."
        }
    }
}

private struct TeslaCallback {
    let code: String
    let state: String
    static func isCallback(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "sparc" && url.host?.lowercased() == "tesla" && url.path == "/callback"
    }
    init(_ url: URL) throws {
        guard Self.isCallback(url), url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              Set(items.map(\.name)).count == items.count,
              Set(items.map(\.name)).isSubset(of: ["code", "state", "error"]) else { throw ControllerConnectionError.invalidMessage }
        if let failure = items.first(where: { $0.name == "error" })?.value {
            if failure == "authorization_cancelled" || failure == "access_denied" { throw ControllerConnectionError.cancelled }
            throw ControllerConnectionError.unavailable("Tesla did not authorize this connection. Try connecting again.")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              let state = items.first(where: { $0.name == "state" })?.value,
              !code.isEmpty, code.utf8.count <= 4096,
              !code.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              state.utf8.count == 64,
              state.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { throw ControllerConnectionError.invalidMessage }
        self.code = code; self.state = state
    }
}

@MainActor
private final class TeslaAuthenticationCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    func authenticate(_ url: URL, freshSignIn: Bool) async throws -> URL {
        guard session == nil else { throw ControllerConnectionError.unavailable("Finish the current Tesla sign-in first.") }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "sparc") { [weak self] callback, error in
                    Task { @MainActor in
                        if let callback { self?.finish(.success(callback)) }
                        else { self?.finish(.failure(error ?? ControllerConnectionError.cancelled)) }
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = freshSignIn
                self.session = session
                if !session.start() { finish(.failure(ControllerConnectionError.unavailable("Tesla sign-in could not open. Try again while the app is active."))) }
            }
        }, onCancel: { [weak self] in Task { @MainActor in self?.finish(.failure(ControllerConnectionError.cancelled)) } })
    }
    func receiveExternalCallback(_ url: URL) -> Bool {
        guard session != nil, continuation != nil else { return false }
        finish(.success(url)); return true
    }
    private func finish(_ result: Result<URL, Error>) {
        let continuation = self.continuation; self.continuation = nil
        let session = self.session; self.session = nil
        session?.cancel()
        continuation?.resume(with: result)
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

/// True for a task that was cancelled (for example, its screen closed), not a request that failed.
func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if let connectionError = error as? ControllerConnectionError, case .cancelled = connectionError { return true }
    if let urlError = error as? URLError, urlError.code == .cancelled { return true }
    return false
}

/// A control whose request is on its way to the SPARC box or the car.
enum PendingAction: Equatable, Sendable {
    case chargeNow, pause, resume, end, teslaStart, teslaStop, teslaLimit, plugOn, plugOff
    init?(command: String) {
        switch command {
        case "charge_now": self = .chargeNow
        case "pause": self = .pause
        case "resume": self = .resume
        case "end": self = .end
        default: return nil
        }
    }
}
