import Foundation

enum ChargeState: String, Codable, CaseIterable, Sendable {
    case waiting, charging, paused, complete, unplugged, offline
}

enum ChargingMode: String, Codable, CaseIterable, Sendable {
    case smart, fixed
}

enum ScheduleValidationError: LocalizedError, Equatable {
    case target, time, days, pastDeparture, distantDeparture

    var errorDescription: String? {
        switch self {
        case .target: return "Choose a battery target between 50% and 100%."
        case .time: return "Choose a valid time."
        case .days: return "Choose at least one departure day."
        case .pastDeparture: return "Choose a departure in the future."
        case .distantDeparture: return "Choose a departure within the next 48 hours."
        }
    }
}

struct WeeklySchedule: Codable, Equatable, Sendable {
    var targetPercent: Int
    var departureMinutes: Int
    /// ISO weekdays: Monday = 1, Sunday = 7. Times are in America/Chicago.
    var days: Set<Int>
    var enabled: Bool
    var mode: ChargingMode
    var fixedStartMinutes: Int
    /// When you usually plug in. SPARC manages charging only from then until you leave; outside that it leaves the
    /// car alone. nil on a routine saved before this (the night then opens at 6 PM).
    var plugInMinutes: Int? = nil
    /// Other times for Friday and Saturday nights (Saturday and Sunday mornings). nil: the same as the other days.
    var weekend: WeekendTimes? = nil

    struct WeekendTimes: Codable, Equatable, Sendable {
        var plugInMinutes: Int
        var departureMinutes: Int
    }

    static let `default` = WeeklySchedule(targetPercent: 80, departureMinutes: 420,
                                         days: [1, 2, 3, 4, 5], enabled: true,
                                         mode: .smart, fixedStartMinutes: 60)

    /// Mornings you leave: Monday to Friday, and Saturday and Sunday.
    static let weekdayMornings: Set<Int> = [1, 2, 3, 4, 5]
    static let weekendMornings: Set<Int> = [6, 7]
    /// Before you set one: 6 PM, when the night opened before you could choose.
    static let defaultPlugInMinutes = 18 * 60

    /// Weekend times only mean something when the routine has both weekday and weekend mornings.
    var offersWeekendTimes: Bool {
        !days.isDisjoint(with: Self.weekdayMornings) && !days.isDisjoint(with: Self.weekendMornings)
    }

    /// What the Pi keeps: the cheapest hours, the plug-in time you see on screen, and weekend times only when they apply.
    func readyToSave(plugInFallback: Int) -> WeeklySchedule {
        var schedule = self
        schedule.mode = .smart
        schedule.plugInMinutes = plugInMinutes ?? plugInFallback
        if !offersWeekendTimes { schedule.weekend = nil }
        return schedule
    }

    func validate() throws {
        guard (50...100).contains(targetPercent) else { throw ScheduleValidationError.target }
        guard (0..<1440).contains(departureMinutes), (0..<1440).contains(fixedStartMinutes),
              plugInMinutes.map({ (0..<1440).contains($0) }) ?? true,
              weekend.map({ (0..<1440).contains($0.plugInMinutes) && (0..<1440).contains($0.departureMinutes) }) ?? true
        else { throw ScheduleValidationError.time }
        guard days.isSubset(of: Set(1...7)), !enabled || !days.isEmpty
        else { throw ScheduleValidationError.days }
    }
}

struct TodayOverride: Codable, Equatable, Sendable {
    var targetPercent: Int
    /// An absolute instant. It expires at departure and never changes the weekly routine.
    var departure: Date

    func validate(now: Date = Date()) throws {
        guard (50...100).contains(targetPercent) else { throw ScheduleValidationError.target }
        guard departure.timeIntervalSince1970.isFinite, departure > now
        else { throw ScheduleValidationError.pastDeparture }
        guard departure.timeIntervalSince(now) <= 48 * 3600 else { throw ScheduleValidationError.distantDeparture }
    }
}

struct ControllerSettings: Codable, Equatable, Sendable {
    var weekly: WeeklySchedule
    var today: TodayOverride?
    /// Missing on older controllers; new virtual-car controllers default to enabled.
    var virtualCarEnabled: Bool? = nil
    var campaign: CampaignSchedule? = nil
    var developer: DeveloperVehicleState? = nil
    var control: ControllerControl? = nil
    var clients: ControllerClients? = nil
    var connections: ControllerConnections? = nil
    var sleepCalendar: SleepCalendarStatus? = nil
    /// The SPARC box's name, kept on the Pi. Missing on a Pi from before names.
    var profile: ControllerProfile? = nil
}

/// The SPARC box's own name ("SPARC" until the owner renames it), kept on the Pi and shown by every phone
/// and the Pi's screen. No sign-in: any phone that pairs with the Pi's pairing code is a remote for it.
struct ControllerProfile: Codable, Equatable, Sendable {
    var name: String?
}

enum BoxName {
    static let defaultName = "SPARC"
    /// The Pi counts characters the way Swift counts Unicode scalars.
    static let maxLength = 30

    /// Spaces collapsed, ends trimmed; nil when nothing is left.
    static func clean(_ raw: String) -> String? {
        let value = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return value.isEmpty ? nil : value
    }
    static func isTooLong(_ name: String) -> Bool { name.unicodeScalars.count > maxLength }
    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }
}

enum ControllerConnectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case virtual, tesla
    case smartPlug = "smart_plug"
    var id: String { rawValue }
    var title: String { switch self { case .virtual: return "Virtual Car"; case .tesla: return "Tesla Car"; case .smartPlug: return "Smart Plug" } }
}

enum VirtualVehicleModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case cybertruck
    case modelX = "model_x"
    case model3 = "model_3"
    var id: String { rawValue }
    var title: String { switch self { case .cybertruck: return "Cybertruck"; case .modelX: return "Model X"; case .model3: return "Model 3" } }
}

enum VehicleDataSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case virtual, tesla
    var id: String { rawValue }
    var title: String { self == .virtual ? "Virtual Car" : "Tesla Car" }
}

enum TeslaChargeCommand: String, Sendable {
    case start = "charge_start", stop = "charge_stop", setLimit = "set_charge_limit"

    var title: String {
        switch self {
        case .start: return "Start charging"
        case .stop: return "Stop charging"
        case .setLimit: return "Set charge limit"
        }
    }

    func validate(value: Int?) throws {
        if self == .setLimit {
            guard let value, (50...100).contains(value) else { throw ScheduleValidationError.target }
        } else if value != nil { throw ControllerConnectionError.invalidMessage }
    }
}

/// A Tesla command that can't work yet, said before anything is sent.
struct TeslaCommandProblem: Identifiable, Equatable, Sendable {
    enum Fix: Equatable, Sendable {
        case chargeWithTesla, approveInTeslaApp, allowMoreAccess
        var title: String {
            switch self {
            case .chargeWithTesla: return "Charge with this Tesla"
            case .approveInTeslaApp: return "Open the Tesla app"
            case .allowMoreAccess: return "Sign in with Tesla"
            }
        }
    }
    var title: String
    var message: String
    var fix: Fix? = nil
    var id: String { title + "\n" + message }
}

/// Tesla requests that are not charging commands. Each one is billed by Tesla, so the app sends them only on a tap.
enum TeslaAction: String, Sendable {
    case wake = "tesla_wake", setHome = "tesla_set_home", clearHome = "tesla_clear_home"
}

struct TeslaScheduleReview: Decodable, Sendable {
    struct Schedule: Decodable, Identifiable, Sendable {
        let id: String
        let confirmation: String
        let startMinutes, endMinutes, days: Int?
        let backupStartMinutes: Int?
        let enabled, oneTime: Bool
        let place: String

        var dayLabel: String {
            if oneTime { return "Once" }
            guard let days else { return "Days unknown" }
            if days == 127 { return "Every day" }
            let labels = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            return labels.indices.filter { days & (1 << $0) != 0 }.map { labels[$0] }.joined(separator: ", ")
        }
    }

    let vehicleId: String
    let schedules: [Schedule]

    func validate(for vehicle: String) throws {
        guard vehicleId == vehicle, !vehicle.isEmpty,
              Set(schedules.map(\.id)).count == schedules.count,
              Set(schedules.map(\.confirmation)).count == schedules.count,
              schedules.allSatisfy({ item in
                  let times = [item.startMinutes, item.endMinutes].compactMap { $0 }
                  if let start = item.backupStartMinutes {
                      guard item.enabled, !item.oneTime, item.place == "home", item.days == 127,
                            let old = item.startMinutes, let end = item.endMinutes, old < end,
                            start >= 0, start < end else { return false }
                  }
                  return !times.isEmpty && times.allSatisfy { (0..<1440).contains($0) }
                      && !item.id.isEmpty && !item.confirmation.isEmpty
                      && ["home", "away", "unknown"].contains(item.place)
                      && (item.days.map { (1...127).contains($0) } ?? true)
              }) else { throw ControllerConnectionError.invalidMessage }
    }
}

struct TeslaChargeBackup: Codable, Equatable, Sendable {
    let id: String
    let startMinutes: Int
    let paused: Bool
}

enum TeslaBackupChange: Sendable {
    case link(TeslaScheduleReview.Schedule)
    case unlink(String)

    var operation: String {
        switch self {
        case .link: return "tesla_link_backup"
        case .unlink: return "tesla_unlink_backup"
        }
    }

    func body(vehicle: String) throws -> [String: WireValue] {
        switch self {
        case .link(let item):
            guard let start = item.backupStartMinutes else { throw ControllerConnectionError.invalidMessage }
            return ["vehicleId": .string(vehicle), "confirmation": .string(item.confirmation), "startMinutes": .number(Double(start))]
        case .unlink(let id):
            return ["vehicleId": .string(vehicle), "scheduleId": .string(id)]
        }
    }

    func validate(_ receipt: TeslaBackupReceipt, vehicle: String) throws {
        guard receipt.vehicleId == vehicle else { throw ControllerConnectionError.invalidMessage }
        switch self {
        case .link(let item):
            guard receipt.linked, receipt.scheduleId == item.id, receipt.startMinutes != nil,
                  receipt.startMinutes == item.backupStartMinutes, receipt.endMinutes == item.endMinutes
            else { throw ControllerConnectionError.invalidMessage }
        case .unlink(let id):
            guard !receipt.linked, receipt.scheduleId == id else { throw ControllerConnectionError.invalidMessage }
        }
    }
}

struct TeslaBackupReceipt: Decodable, Sendable {
    let vehicleId, scheduleId: String
    let linked: Bool
    let startMinutes, endMinutes: Int?
}

struct TeslaScheduleRemoval: Decodable, Sendable {
    let vehicleId, removedId: String

    func validate(vehicle: String, schedule: String) throws {
        guard vehicleId == vehicle, removedId == schedule else { throw ControllerConnectionError.invalidMessage }
    }
}

struct TeslaCommandReceipt: Decodable, Sendable {
    var accepted: Bool
    var command: String

    func validate(expected: TeslaChargeCommand) throws {
        guard accepted, command == expected.rawValue else {
            throw ControllerConnectionError.unavailable("Tesla did not confirm this charging command. Refresh before trying again.")
        }
    }
}

struct ControllerConnections: Codable, Equatable, Sendable {
    struct Virtual: Codable, Equatable, Sendable {
        var model: VirtualVehicleModel
        var batteryPercent: Double
        var pluggedIn: Bool
        var profileOnly: Bool? = nil
    }
    struct SmartPlug: Codable, Equatable, Sendable {
        var address: String?
        var vehicleSource: VehicleDataSource
        var status: String
        var lastCheckedAt: Date?
        var powerW: Double?
        var error: String?
        var verified: Bool?
        var switchOn: Bool?
        var followVirtual: Bool?
    }
    struct Tesla: Codable, Equatable, Sendable {
        struct ChargeState: Codable, Equatable, Sendable {
            var batteryPercent: Double
            var pluggedIn: Bool
            var powerKW: Double
            var state: String
            var updatedAt: Date
            var vehicleName: String
            var source: String
            var timestampSource: String
            var stale: Bool?
            /// The car's own charge limit, when Tesla reports it.
            var targetPercent: Double?
            var energyAddedKWh: Double? = nil
            var remainingMinutes: Int? = nil
            /// The car was asleep, so this is Tesla's last report of it; reading it did not wake the car.
            /// Older Pis leave it out.
            var asleep: Bool? = nil
            /// In Park (an asleep car is parked). nil when the Pi doesn't know.
            var parked: Bool? = nil
            /// At the home saved on the Pi. nil when unknown: no location permission, no home saved, or asleep.
            var atHome: Bool? = nil
            /// How far from home, rounded to 100 m, when the car is away. The position itself stays on the Pi.
            var homeDistanceMeters: Int? = nil
            /// The car's own Scheduled Charging and departure time from the Tesla app. Older Pis leave it out.
            var carSchedule: CarSchedule? = nil
            struct CarSchedule: Codable, Equatable, Sendable {
                /// "off", "startAt" or "departBy".
                var chargingMode: String
                var startMinutes: Int?
                var departureMinutes: Int?
            }
        }
        /// The saved home for the selected car: how it was set ("car" or "address") and the address picked.
        struct Home: Codable, Equatable, Sendable {
            var source: String
            var label: String?
        }
        /// What the owner allowed SPARC beyond charging when signing in with Tesla.
        struct Permissions: Codable, Equatable, Sendable {
            /// Tesla's Vehicle Location: lets SPARC tell whether the car is at home.
            var location: Bool
            /// Tesla's Vehicle Commands: lets SPARC wake a sleeping car before a command.
            var wake: Bool
        }
        struct Vehicle: Codable, Equatable, Identifiable, Sendable {
            var id: String
            var vin: String
            var displayName: String
            /// The Tesla account this car comes from. A Pi that holds a single account leaves it out.
            var accountId: String?
            /// How to draw the car (Tesla's `vehicle_config` words), once the Pi has read the car. Older Pis leave it out.
            var look: Look?
            struct Look: Codable, Equatable, Sendable {
                var carType: String
                var exteriorColor: String?
                var wheelType: String?
                var trimBadging: String?
            }
        }
        /// One Tesla sign-in on the Pi. A Pi that holds a single account doesn't send this list.
        struct Account: Codable, Equatable, Identifiable, Sendable {
            var id: String
            var label: String
            var authorized: Bool
            var vehicleCount: Int
            var error: String?
        }
        var configured: Bool
        var authorized: Bool
        var status: String
        var vehicleName: String?
        var error: String?
        var vehicleId: String?
        var vehicles: [Vehicle]?
        var keyPairingURL: URL?
        var commandsReady: Bool?
        /// Tesla's last answer about SPARC's key for the selected car. Unlike `commandsReady` it does not lapse
        /// five minutes after the check. Older Pis leave it out.
        var keyPaired: Bool?
        var chargeState: ChargeState?
        var accounts: [Account]?
        /// The account that owns the selected car; charging commands go through it.
        var accountId: String?
        /// For the selected car. Older Pis leave these out.
        var permissions: Permissions? = nil
        var homeSet: Bool? = nil
        var chargeBackup: TeslaChargeBackup? = nil
        /// Older Pis leave it out.
        var home: Home? = nil
    }
    var revision: Int
    var mode: ControllerConnectionMode
    var activeMode: ControllerConnectionMode?
    var virtual: Virtual
    var smartPlug: SmartPlug
    var tesla: Tesla
    func validate() throws {
        guard revision >= 0, virtual.batteryPercent.isFinite, (0...100).contains(virtual.batteryPercent),
              smartPlug.lastCheckedAt?.timeIntervalSince1970.isFinite != false,
              smartPlug.powerW?.isFinite != false,
              (smartPlug.address?.utf8.count ?? 0) <= 512 else { throw SnapshotError.invalid }
        if let url = tesla.keyPairingURL {
            guard url.scheme?.lowercased() == "https", ["tesla.com", "www.tesla.com"].contains(url.host?.lowercased() ?? ""),
                  url.path.hasPrefix("/_ak/"), url.user == nil, url.password == nil,
                  url.port == nil || url.port == 443 else { throw SnapshotError.invalid }
        }
        if let accounts = tesla.accounts {
            guard accounts.count <= 32, Set(accounts.map(\.id)).count == accounts.count,
                  accounts.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 64 && $0.label.utf8.count <= 256
                      && (0...1000).contains($0.vehicleCount) }) else { throw SnapshotError.invalid }
        }
        if let value = tesla.chargeState {
            guard value.batteryPercent.isFinite, (0...100).contains(value.batteryPercent), value.powerKW.isFinite,
                  value.updatedAt.timeIntervalSince1970.isFinite, value.source == "TeslaFleetAPI",
                  ["vehicle", "received"].contains(value.timestampSource) else { throw SnapshotError.invalid }
        }
    }
}

/// A Shelly device the SPARC box found on its own Wi-Fi (`find_smart_plugs`). Finding one changes nothing on it.
struct FoundSmartPlug: Codable, Equatable, Identifiable, Sendable {
    let address: String
    let deviceId: String
    let model: String?
    let deviceName: String
    let name: String?
    let authRequired: Bool
    let supported: Bool
    var id: String { deviceId }
    /// The owner's own name for the plug when it has one, else its model's name.
    var title: String { name ?? deviceName }
}

struct ConnectionSettingsUpdate: Encodable, Sendable {
    struct Virtual: Encodable, Sendable {
        var model: VirtualVehicleModel?
        var batteryPercent: Double?
        var pluggedIn: Bool?
    }
    struct SmartPlug: Encodable, Sendable {
        var address: String
        var vehicleSource: VehicleDataSource
        var followVirtual: Bool? = nil
    }
    var mode: ControllerConnectionMode
    var virtual: Virtual? = nil
    var smartPlug: SmartPlug? = nil
    var expectedRevision: Int
    func validate() throws {
        guard expectedRevision >= 0 else { throw SnapshotError.invalid }
        if let battery = virtual?.batteryPercent {
            guard battery.isFinite, (0...100).contains(battery) else { throw SnapshotError.invalid }
        }
        if let smartPlug {
            guard !smartPlug.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  smartPlug.address.utf8.count <= 512 else {
                throw ControllerConnectionError.unavailable("Enter your Shelly plug's local address.")
            }
        }
    }
}

struct TeslaAuthorization: Decodable, Sendable {
    var authorizationURL: URL
    var expiresAt: Date?
    var stateExpiresAt: Date?
    func validate() throws {
        let host = authorizationURL.host?.lowercased() ?? ""
        guard authorizationURL.scheme?.lowercased() == "https", host == "auth.tesla.com",
              authorizationURL.user == nil, authorizationURL.password == nil,
              authorizationURL.port == nil || authorizationURL.port == 443,
              expiresAt?.timeIntervalSince1970.isFinite != false,
              stateExpiresAt?.timeIntervalSince1970.isFinite != false else { throw ControllerConnectionError.invalidMessage }
    }
}

struct DeveloperVehicleState: Codable, Equatable, Sendable {
    var enabled: Bool
    var simulated: Bool
    var batteryPercent: Double
    var pluggedIn: Bool
    var revision: Int
    var updatedAt: Date?
    func validate() throws {
        guard simulated, batteryPercent.isFinite, (0...100).contains(batteryPercent), revision >= 0,
              updatedAt?.timeIntervalSince1970.isFinite != false else { throw SnapshotError.invalid }
    }
}

struct ControllerControl: Codable, Equatable, Sendable {
    var sequence: Int
    var operation: String?
    var updatedAt: Date?
    var clientId: String?
    var clientName: String?
    func validate() throws {
        guard sequence >= 0, updatedAt?.timeIntervalSince1970.isFinite != false,
              clientId == nil || UUID(uuidString: clientId!) != nil else { throw SnapshotError.invalid }
    }
}

struct ControllerClients: Codable, Equatable, Sendable {
    var pairedCount: Int
    var currentClientId: String?
}

struct ScheduleGoal: Equatable, Sendable {
    var targetPercent: Int
    var departure: Date
    var readyBy: Date
    var isOverride: Bool
}

struct ControllerChargeForecast: Decodable, Sendable {
    struct Hour: Decodable, Identifiable, Sendable {
        var start: Date
        var priceCents: Double?
        var id: Date { start }
        var end: Date { start.addingTimeInterval(3600) }
    }

    struct Interval: Decodable, Identifiable, Sendable {
        var start: Date
        var end: Date
        var id: Date { start }
    }

    struct Comparison: Decodable, Sendable {
        var energyKWh: Double
        var deadline: Date
        var plannedCostUSD: Double?
        var fixedPriceCostUSD: Double?
        var fixedStartCostUSD: Double?
        var fixedStartStatus: String
        var fixedStartAt: Date?
    }

    var generatedAt: Date
    var dayEnd: Date
    var includesDelivery: Bool
    var hours: [Hour]
    var planUpdatedAt: Date?
    var reason: String?
    var manualState: String?
    var plannedCostUSD: Double?
    var intervals: [Interval]
    var comparison: Comparison?
    var lastDecision: Decision? = nil
    var measuredPower: Measurement? = nil

    struct Measurement: Decodable, Sendable {
        var at: Date
        var powerKW: Double
    }

    struct Decision: Decodable, Sendable {
        var at: Date
        var code: String

        var explanation: String? {
            switch code {
            case "start_while_awake":
                return "SPARC started charging while the car was awake because it lacked permission to wake it for cheaper hours."
            case "kept_charging":
                return "SPARC kept charging because it lacked permission to wake the car later."
            case "unusual_time":
                return "The car started charging outside your usual plug-in time, so SPARC let it continue."
            case "charge_start": return "SPARC sent a start command."
            case "charge_stop": return "SPARC sent a stop command."
            case "charge_start_failed": return "SPARC could not start charging."
            case "charge_stop_failed": return "SPARC could not stop charging."
            case "car_limit": return "The Tesla reached its own charge limit before the SPARC target."
            case "away": return "The car was away from home, so SPARC left charging to the car."
            case "no_answer": return "No one answered the charging prompt, so SPARC followed the price plan."
            default: return nil
            }
        }
    }

    func validate() throws {
        if let lastDecision, lastDecision.at > generatedAt { throw SnapshotError.invalid }
        if let power = measuredPower {
            guard (0...900).contains(generatedAt.timeIntervalSince(power.at)),
                  power.powerKW > 0, power.powerKW <= 250 else { throw SnapshotError.invalid }
        }
        guard (1...25).contains(hours.count), let first = hours.first, let last = hours.last,
              first.start <= generatedAt, generatedAt < first.end, last.end == dayEnd,
              plannedCostUSD?.isFinite != false,
              hours.allSatisfy({ $0.priceCents?.isFinite != false }),
              zip(hours, hours.dropFirst()).allSatisfy({ $0.0.end == $0.1.start }),
              intervals.allSatisfy({ generatedAt <= $0.start && $0.start < $0.end && $0.end <= dayEnd }),
              zip(intervals, intervals.dropFirst()).allSatisfy({ $0.0.end < $0.1.start }) else {
            throw SnapshotError.invalid
        }
        if let comparison {
            guard comparison.energyKWh.isFinite, comparison.energyKWh > 0, comparison.deadline > generatedAt,
                  [comparison.plannedCostUSD, comparison.fixedPriceCostUSD, comparison.fixedStartCostUSD]
                    .compactMap({ $0 }).allSatisfy(\.isFinite) else { throw SnapshotError.invalid }
        }
    }
}

struct ChargeSnapshot: Codable, Equatable, Sendable {
    var state: ChargeState
    var batteryPercent: Int
    var targetPercent: Int
    var readyBy: Date
    var windowStart: Date
    var windowEnd: Date
    var powerKW: Double
    var energyKWh: Double
    var remainingMinutes: Int
    var monthlySavings: Double
    var currentRateCents: Double
    var estimatedCost: Double
    var sessionSavings: Double
    var updatedAt: Date
    var vehicleName: String
    /// Acknowledged controller state for app testing, without vehicle telemetry.
    var controlOnly: Bool? = nil
    /// Explicitly virtual values must never be treated as physical vehicle telemetry.
    var virtualCar: Bool? = nil
    var realPricing: Bool? = nil
    var rateAvailable: Bool? = nil
    var costAvailable: Bool? = nil
    var costFinal: Bool? = nil
    var unpricedEnergyKWh: Double? = nil
    var control: ControllerControl? = nil
    /// Planner metadata describes the schedule; state remains the current-state authority.
    var smartCharging: Bool? = nil
    var plannerReason: String? = nil
    var nextChargeAt: Date? = nil

    /// Tesla reports cached vehicle measurements separately from unavailable session totals.
    var manualOnly: Bool? = nil
    var source: String? = nil
    var telemetryStale: Bool? = nil
    var energyAvailable: Bool? = nil
    var savingsAvailable: Bool? = nil
    var scheduleAvailable: Bool? = nil
    var targetAvailable: Bool? = nil
    // On a Tesla routine targetPercent is the lower of the requested goal and the reported limit.
    // Older controllers, manual-only Teslas and the virtual car omit these details.
    var requestedTargetPercent: Int? = nil
    var teslaLimitPercent: Int? = nil
    var planningPowerKW: Double? = nil
    var planningPowerSource: String? = nil
    var wakeAllowed: Bool? = nil
    var planningAmps: Double? = nil
    var planningVoltage: Double? = nil
    /// The Pi's question about the Tesla's latest plug-in (wait for cheaper hours, or charge now), while it is open.
    var chargingQuestion: ChargingQuestion? = nil
    /// The Pi's one-line note about why the Tesla routine can't do what it planned (the car's own limit is lower,
    /// it may not wake the car, the car is away, a command failed). Left out when all is well, and by older Pis.
    var routineIssue: String? = nil

    /// A current Pi runs the nightly schedule on the Tesla exactly as on the virtual car; an older one leaves
    /// the Tesla to the owner's taps (manualOnly).
    var teslaRoutine: Bool { source == "TeslaFleetAPI" && manualOnly == false && scheduleAvailable == true }

    /// Values shown only in the explicitly labeled design demo.
    static func demo(now: Date = Date()) -> ChargeSnapshot {
        var car = VirtualCarState(now: now)
        car.update(weekly: .default, today: nil, now: now)
        return car.snapshot(now: now)
    }

    static func noVehicle(now: Date = Date(), target: Int = 80) -> ChargeSnapshot {
        var result = disconnected(now: now)
        result.state = .unplugged
        result.targetPercent = target
        result.vehicleName = "No vehicle connected"
        result.controlOnly = true
        result.virtualCar = false
        return result
    }

    static func disconnected(now: Date = Date()) -> ChargeSnapshot {
        ChargeSnapshot(state: .offline, batteryPercent: 0, targetPercent: 80,
                       readyBy: now, windowStart: now, windowEnd: now,
                       powerKW: 0, energyKWh: 0, remainingMinutes: 0,
                       monthlySavings: 0, currentRateCents: 0, estimatedCost: 0,
                       sessionSavings: 0, updatedAt: now, vehicleName: "Cybertruck")
    }

    func validate() throws {
        try control?.validate()
        try chargingQuestion?.validate()
        if let requested = requestedTargetPercent {
            guard (50...100).contains(requested), targetPercent == min(requested, teslaLimitPercent ?? requested)
                else { throw SnapshotError.invalid }
        }
        if let limit = teslaLimitPercent, !(50...100).contains(limit) { throw SnapshotError.invalid }
        for (number, maximum) in [(planningPowerKW, 250.0), (planningAmps, 100.0), (planningVoltage, 500.0)] {
            if let value = number, !value.isFinite || value <= 0 || value > maximum { throw SnapshotError.invalid }
        }
        guard (routineIssue?.utf8.count ?? 0) <= 1000 else { throw SnapshotError.invalid }
        guard nextChargeAt?.timeIntervalSince1970.isFinite != false else { throw SnapshotError.invalid }
        guard (0...100).contains(batteryPercent), (50...100).contains(targetPercent),
              !vehicleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              vehicleName.utf8.count <= 128, windowEnd >= windowStart,
              [readyBy, windowStart, windowEnd, updatedAt].allSatisfy({ $0.timeIntervalSince1970.isFinite }),
              powerKW.isFinite, energyKWh.isFinite, monthlySavings.isFinite,
              currentRateCents.isFinite, estimatedCost.isFinite, sessionSavings.isFinite,
              powerKW >= 0, energyKWh >= 0, remainingMinutes >= 0,
              remainingMinutes <= 10080 else { throw SnapshotError.invalid }
        if virtualCar == true, controlOnly == true { throw SnapshotError.invalid }
        if manualOnly == true {
            guard virtualCar == false, controlOnly != true, source == "TeslaFleetAPI",
                  energyAvailable == false, costAvailable == false, savingsAvailable == false,
                  scheduleAvailable == false else { throw SnapshotError.invalid }
        }
        if controlOnly == true {
            guard batteryPercent == 0, powerKW == 0, energyKWh == 0,
                  remainingMinutes == 0, monthlySavings == 0, currentRateCents == 0,
                  estimatedCost == 0, sessionSavings == 0 else { throw SnapshotError.invalid }
        }
    }
}


/// One interpretation of the controller state for Home and Charge.
/// A future smart window never changes an acknowledged manual charge to waiting.
struct ChargingPresentation: Equatable, Sendable {
    let snapshot: ChargeSnapshot
    let mode: ChargingMode
    let hasSchedule: Bool
    let now: Date

    var canChargeNow: Bool { snapshot.state == .waiting || snapshot.state == .paused }
    var canResumeSmartPlan: Bool {
        snapshot.state == .charging && snapshot.smartCharging == true
    }
    var plannedStart: Date? {
        guard hasSchedule else { return nil }
        if let next = snapshot.nextChargeAt, next > now { return next }
        return snapshot.windowEnd > snapshot.windowStart && snapshot.windowStart > now ? snapshot.windowStart : nil
    }
    var title: String {
        switch snapshot.state {
        case .waiting:
            guard hasSchedule else { return "Ready to charge" }
            return mode == .smart ? "Waiting for a better time" : "Waiting for scheduled start"
        case .charging: return "Charging now"
        case .paused: return "Paused"
        case .complete: return "Target reached"
        case .unplugged: return "Not plugged in"
        case .offline: return "Can't reach your SPARC box"
        }
    }
    func detail(startTime: String?) -> String {
        switch snapshot.state {
        case .waiting:
            guard hasSchedule else { return "No charging window is scheduled. Choose Charge now to start." }
            let reason = mode == .smart ? "Waiting for better charging hours." : "Waiting for your scheduled charging time."
            return reason + (startTime.map { " Starts at \($0). Charge now to start sooner." }
                ?? " Your plan will start automatically. Charge now to start sooner.")
        case .charging:
            if canResumeSmartPlan { return "Charging now. Use the smart plan to follow the planned charging hours." }
            return "\(snapshot.powerKW.formatted(.number.precision(.fractionLength(1)))) kW · charging to \(snapshot.targetPercent)%"
        case .paused: return "Charging is paused. Resume the plan or choose Charge now."
        case .complete: return "\(snapshot.batteryPercent)% · your charging target has been reached."
        case .unplugged: return "Connect your charging cable before starting a charge."
        case .offline: return "Make sure it's plugged in and your iPhone is nearby. SPARC keeps trying."
        }
    }
}

enum SnapshotError: LocalizedError {
    case invalid
    var errorDescription: String? { "Your SPARC box sent an invalid charging update. Try refreshing." }
}

struct ChargingRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var date: Date
    var energyKWh: Double
    var cost: Double
    var savings: Double

    static func demo(now: Date = Date()) -> [ChargingRecord] {
        (1...6).map { offset in
            ChargingRecord(id: UUID(), date: now.addingTimeInterval(Double(-offset) * 86400),
                           energyKWh: 24.6 + Double(offset), cost: 2.07 + Double(offset) * 0.11,
                           savings: 3.1 - Double(offset) * 0.12)
        }
    }
}


/// A local virtual vehicle for the design demo. No device or Tesla API is called.
/// The Pi uses the same battery, AC power, efficiency and example price model.
struct VirtualCarState {
    static let capacityKWh = 100.0
    static let powerKW = 11.5
    static let efficiency = 0.9
    private var battery = 40.0
    private var energy = 0.0
    private var cost = 0.0
    private var lastUpdate: Date
    private var state: ChargeState = .waiting
    private var manualState: ChargeState?
    private var manualUntil: Date?
    private var target = 80
    private var weekly: WeeklySchedule?
    private var today: TodayOverride?
    private var goal: ScheduleGoal?
    private var window: DateInterval?

    init(now: Date) { lastUpdate = now }

    mutating func update(weekly: WeeklySchedule, today: TodayOverride?, now: Date) {
        advance(to: now)
        let changed = self.weekly != weekly || self.today != today
        self.weekly = weekly; self.today = today
        if changed { manualState = nil; manualUntil = nil }
        updatePlan(at: now)
        // A fresh demo launch is visibly waiting; elapsed time or an explicit
        // command activates the model instead of restoring a previous session.
        if changed { state = battery >= Double(target) ? .complete : .waiting }
    }

    mutating func command(_ command: String, now: Date) throws {
        advance(to: now)
        updatePlan(at: now)
        switch command {
        case "charge_now", "resume": manualState = .charging
        case "pause": manualState = .paused
        case "end": manualState = .waiting
        default: throw ControllerConnectionError.invalidMessage
        }
        if let goal {
            manualUntil = command == "end" || goal.readyBy <= now ? goal.departure : goal.readyBy
        } else { manualUntil = nil }
        state = battery >= Double(target) ? .complete : manualState ?? .waiting
    }

    private func remainingMinutes(target: Int) -> Int {
        Int(ceil(max(0, Double(target) - battery) / 100 * Self.capacityKWh
                 / (Self.powerKW * Self.efficiency) * 60))
    }

    private mutating func updatePlan(at now: Date) {
        guard let weekly else { return }
        goal = ScheduleEngine.effectiveGoal(weekly: weekly, today: today, now: now)
        target = goal?.targetPercent ?? weekly.targetPercent
        window = goal.map { ScheduleEngine.virtualWindow(for: $0, weekly: weekly,
            remainingMinutes: remainingMinutes(target: target), now: now) }
    }

    private func state(at instant: Date, goal: ScheduleGoal?, window: DateInterval?, target: Int) -> ChargeState {
        if battery >= Double(target) - 0.0000001 { return .complete }
        if let manualState, manualUntil == nil || instant < manualUntil! { return manualState }
        if let goal, let window, instant >= window.start, instant < goal.readyBy { return .charging }
        return .waiting
    }

    private mutating func advance(to now: Date) {
        guard now > lastUpdate, let weekly else { return }
        var cursor = lastUpdate
        lastUpdate = now
        // Integrate each active interval across rate, schedule, manual-expiry
        // and departure boundaries, including time spent in the background.
        while cursor < now {
            let currentGoal = ScheduleEngine.effectiveGoal(weekly: weekly, today: today, now: cursor)
            let currentTarget = currentGoal?.targetPercent ?? weekly.targetPercent
            let currentWindow = currentGoal.map { ScheduleEngine.virtualWindow(for: $0, weekly: weekly,
                remainingMinutes: remainingMinutes(target: currentTarget), now: cursor) }
            let active = state(at: cursor, goal: currentGoal, window: currentWindow, target: currentTarget)
            let calendar = ScheduleEngine.chicagoCalendar
            var boundary = min(now, calendar.dateInterval(of: .hour, for: cursor)?.end ?? now)
            if let manualUntil, manualUntil > cursor { boundary = min(boundary, manualUntil) }
            if let currentGoal {
                for instant in [currentWindow?.start, currentGoal.readyBy, currentGoal.departure].compactMap({ $0 }) where instant > cursor {
                    boundary = min(boundary, instant)
                }
            }
            guard boundary > cursor else { break }
            if active == .charging {
                let needed = max(0, Double(currentTarget) - battery) / 100 * Self.capacityKWh / Self.efficiency
                let supplied = min(needed, Self.powerKW * boundary.timeIntervalSince(cursor) / 3600)
                energy += supplied
                cost += supplied * Self.exampleRate(at: cursor) / 100
                battery = min(100, battery + supplied * Self.efficiency / Self.capacityKWh * 100)
            }
            cursor = boundary
            let maximumTarget = max(weekly.targetPercent,
                today.flatMap { $0.departure > cursor ? $0.targetPercent : nil } ?? weekly.targetPercent)
            if battery >= Double(maximumTarget) - 0.0000001 { break }
        }
        if let manualUntil, now >= manualUntil { manualState = nil; self.manualUntil = nil }
        updatePlan(at: now)
        state = state(at: now, goal: goal, window: window, target: target)
    }

    static func exampleRate(at date: Date) -> Double {
        let hour = ScheduleEngine.chicagoCalendar.component(.hour, from: date)
        return (1..<5).contains(hour) ? 7 : 21
    }

    func snapshot(now: Date) -> ChargeSnapshot {
        let minutes = remainingMinutes(target: target)
        let start = window?.start ?? now
        let end: Date
        if manualState == .charging, state == .charging {
            let forecast = now.addingTimeInterval(Double(minutes) * 60)
            end = manualUntil.map { min($0, forecast) } ?? forecast
        } else { end = window?.end ?? now }
        return ChargeSnapshot(state: state, batteryPercent: Int(floor(battery + 0.0000001)),
                              targetPercent: target, readyBy: goal?.readyBy ?? now,
                              windowStart: start, windowEnd: max(start, end),
                              powerKW: state == .charging ? Self.powerKW : 0,
                              energyKWh: energy, remainingMinutes: minutes,
                              monthlySavings: 0, currentRateCents: Self.exampleRate(at: now),
                              estimatedCost: cost, sessionSavings: max(0, energy * 0.21 - cost),
                              updatedAt: now, vehicleName: "Virtual car", controlOnly: false, virtualCar: true)
    }
}
