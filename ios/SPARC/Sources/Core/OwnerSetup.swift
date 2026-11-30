import Foundation

/// The name this iPhone's owner gave at setup. It stays on this iPhone; Home greets them with it.
enum OwnerName {
    static let key = "sparc.owner.name.v1"
    static let maxLength = 40

    /// Spaces collapsed, ends trimmed, at most `maxLength` characters; nil when nothing is left.
    static func clean(_ raw: String) -> String? {
        let value = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return value.isEmpty ? nil : String(value.prefix(maxLength))
    }

    /// The first name, for "Good morning, Het."
    static func first(_ raw: String) -> String? {
        clean(raw)?.split(separator: " ").first.map(String.init)
    }
}

/// A home the owner looked up from its address on this iPhone. The Pi keeps it (`tesla_set_home` with a body) and
/// compares the car with it; the app only ever hears back "at home", a rounded distance and this label.
struct HomePlace: Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    /// The address as the owner picked it.
    var label: String?

    static let labelMax = 120

    func validate() throws {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { throw HomeRequest.Problem.place }
    }

    /// One line of at most `labelMax` characters, as the Pi keeps it; nil when empty.
    var cleanLabel: String? {
        guard let label else { return nil }
        let value = label.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return value.isEmpty ? nil : String(value.prefix(Self.labelMax))
    }

    var body: [String: WireValue] {
        var body: [String: WireValue] = ["latitude": .number(latitude), "longitude": .number(longitude)]
        if let label = cleanLabel { body["label"] = .string(label) }
        return body
    }
}

enum HomeRequest {
    static let updateMessage = "Update your SPARC box's software to save your home from its address."

    enum Problem: LocalizedError {
        case place
        var errorDescription: String? { "Choose your home address from the list." }
    }

    /// An older Pi takes `tesla_set_home` only without a body, and says so.
    static func isOlderPiRefusal(_ message: String?) -> Bool {
        message?.contains("without extra fields") == true
    }
}

/// What setup can fill in from the Tesla account instead of asking: the car's own charge limit and departure time,
/// and whether the car's own Scheduled Charging is on (it would start the car while SPARC's plan waits).
struct TeslaSetupFacts: Equatable, Sendable {
    var carName: String?
    var limitPercent: Int?
    var departureMinutes: Int?
    /// "startAt" or "departBy" when the car's own schedule is on.
    var ownSchedule: String?
    var ownStartMinutes: Int?

    init(_ tesla: ControllerConnections.Tesla?) {
        let reading = tesla?.chargeState
        carName = tesla?.vehicleName ?? reading?.vehicleName
        if let limit = reading?.targetPercent, limit.isFinite, (50...100).contains(limit) { limitPercent = Int(limit.rounded()) }
        let schedule = reading?.carSchedule
        if let minutes = schedule?.departureMinutes, (0..<1440).contains(minutes) { departureMinutes = minutes }
        if let mode = schedule?.chargingMode, mode != "off" {
            ownSchedule = mode
            ownStartMinutes = schedule?.startMinutes.flatMap { (0..<1440).contains($0) ? $0 : nil }
        }
    }

    /// Anything worth saying "from your Tesla" about.
    var isEmpty: Bool { limitPercent == nil && departureMinutes == nil }

    /// The routine's charge-to choice closest to the car's own limit.
    var targetChoice: Int? {
        limitPercent.map { limit in [80, 90, 100].min(by: { abs($0 - limit) < abs($1 - limit) }) ?? 80 }
    }
}
