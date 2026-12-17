import Foundation

/// What SPARC does with a charge your Tesla began by itself during the night: wait for cheaper hours, or charge now.
enum ChargingChoice: String, Codable, Sendable {
    case plan
    case chargeNow = "charge_now"
}

/// The Pi's one question about a plug-in (snapshot `chargingQuestion`). Plugged in at your usual time, SPARC asks
/// whether to wait for cheaper hours and follows the plan at `decideAt` if nobody answers. Plugged in at an unusual
/// time, it lets the car charge and offers the cheaper hours instead.
struct ChargingQuestion: Codable, Equatable, Sendable, Identifiable {
    var id: String
    /// "routine" or "unusual"; anything newer is shown as a routine question.
    var kind: String
    var pluggedInAt: Date
    var usualMinutes: Int?
    var askedAt: Date
    var decideAt: Date?

    var isUnusual: Bool { kind == "unusual" }

    func validate() throws {
        guard !id.isEmpty, id.utf8.count <= 32, usualMinutes.map({ (0..<1440).contains($0) }) ?? true,
              [pluggedInAt, askedAt].allSatisfy({ $0.timeIntervalSince1970.isFinite }) else { throw SnapshotError.invalid }
    }
}

/// When you usually plug in: your answer from setup and what the Pi learned from your plug-ins since.
struct ChargingHabits: Codable, Equatable, Sendable {
    struct Answer: Codable, Equatable, Sendable {
        var plugInMinutes: Int
        var answeredAt: Date?
    }

    struct Usual: Codable, Equatable, Sendable {
        var minutes: Int
        var toleranceMinutes: Int
        /// Plug-ins this was learned from (recent ones count more).
        var plugIns: Int
        /// "answer" (mostly your setup answer so far) or "learned".
        var source: String

        var learned: Bool { source == "learned" }
    }

    struct Usuals: Codable, Equatable, Sendable {
        var weeknight: Usual?
        var weekend: Usual?
    }

    struct PlugIn: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var at: Date
        /// False when SPARC can't say exactly when (the Pi was off), so it isn't learned from.
        var exact: Bool
        var minutes: Int
        var batteryPercent: Double?
        /// A fast charger, or the car said it wasn't home.
        var away: Bool
        /// "usual", "unusual" or "unknown" (before SPARC knew your habits).
        var kind: String
        var usualMinutes: Int?
        /// "plan" or "charge_now"; nil when nothing was asked.
        var choice: String?
        /// "user" or "auto" (nobody answered).
        var choiceBy: String?
        var keptCharging: Bool
        var unpluggedAt: Date?
    }

    var alerts: ChargingAlertSettings?
    var insights: ChargingInsights?
    var vehicleId: String? = nil
    var answer: Answer?
    var usual: Usuals
    var plugIns: [PlugIn]
    var question: ChargingQuestion?

    static let empty = ChargingHabits(answer: nil, usual: Usuals(weeknight: nil, weekend: nil), plugIns: [], question: nil)

    /// The time to show and to start setup from: what SPARC learned, else your answer.
    var plugInMinutes: Int? { usual.weeknight?.minutes ?? answer?.plugInMinutes }

    /// A Friday or Saturday time worth its own line: learned, and over half an hour from weeknights.
    var weekendMinutes: Int? {
        guard let weekend = usual.weekend, weekend.learned, let weeknight = usual.weeknight else { return nil }
        let gap = abs(weekend.minutes - weeknight.minutes) % 1440
        return min(gap, 1440 - gap) >= 30 ? weekend.minutes : nil
    }

    func validate() throws {
        let minutes = [answer?.plugInMinutes, usual.weeknight?.minutes, usual.weekend?.minutes].compactMap { $0 }
            + plugIns.map(\.minutes)
        guard minutes.allSatisfy({ (0..<1440).contains($0) }), plugIns.count <= 120 else { throw SnapshotError.invalid }
        try question?.validate()
        try insights?.validate()
    }

    /// The setup answer the Pi stores: minutes after midnight in Chicago, or nil to forget it.
    static func body(plugInMinutes: Int?) throws -> [String: WireValue] {
        if let plugInMinutes {
            guard (0..<1440).contains(plugInMinutes) else { throw ScheduleValidationError.time }
            return ["plugInMinutes": .number(Double(plugInMinutes))]
        }
        return ["plugInMinutes": .null]
    }

    static func answerBody(id: String, choice: ChargingChoice) -> [String: WireValue] {
        ["id": .string(id), "choice": .string(choice.rawValue)]
    }
}

/// `get_charging_habits` and `set_charging_habits` reply `{habits}`.
struct ChargingHabitsReply: Codable, Sendable {
    var habits: ChargingHabits
}

enum ChargingHabitsRequest {
    static func alertBody(vehicle: String, alert: ChargingAlert, enabled: Bool) -> [String: WireValue] {
        ["vehicleId": .string(vehicle), "alert": .string(alert.rawValue), "enabled": .bool(enabled)]
    }

    static let get = "get_charging_habits", set = "set_charging_habits", answer = "answer_charging_question"
    static let updateMessage = "Update your SPARC box's software so it can learn when you usually plug in."
}

enum ChargingAlert: String, CaseIterable, Sendable {
    case advice, daily, weekly
}

struct ChargingAlertSettings: Codable, Equatable, Sendable {
    var version: Int
    var advice, daily, weekly, linked: Bool

    func isEnabled(_ alert: ChargingAlert) -> Bool {
        switch alert {
        case .advice: advice
        case .daily: daily
        case .weekly: weekly
        }
    }
}

struct ChargingInsights: Codable, Equatable, Sendable {
    struct Summary: Codable, Equatable, Sendable {
        var energyKWh: Double
        var costUSD: Double?
        var savedUSD: Double?
    }

    struct Estimate: Codable, Equatable, Sendable {
        var tomorrowPercent: Int
        var dailyPercent: Double
        var budgetPercent: Int
        var weeklyKWh: Double?
    }

    struct Advice: Codable, Equatable, Sendable {
        var lowCents, usualCents: Double
        var batteryPercent, reservePercent: Int
        var canSkip: Bool
        var observedAt: Date
    }

    var asOf: Date
    var days: Int
    var learned: Estimate?
    var advice: Advice?
    var weekly: Summary?
    var daily: Summary?

    func validate() throws {
        guard (0...90).contains(days) else { throw SnapshotError.invalid }
        if let learned {
            guard days >= 14, (0...100).contains(learned.tomorrowPercent),
                  (0...100).contains(learned.dailyPercent), learned.budgetPercent >= learned.tomorrowPercent
            else { throw SnapshotError.invalid }
        }
        if let advice {
            guard let learned, (0...100).contains(advice.batteryPercent), advice.lowCents > advice.usualCents,
                  (20...100).contains(advice.reservePercent),
                  advice.canSkip == (advice.batteryPercent - advice.reservePercent >= learned.budgetPercent)
            else { throw SnapshotError.invalid }
        }
    }

    func currentAdvice(at now: Date, battery: Int?) -> Advice? {
        guard let advice, advice.batteryPercent == battery,
              (0...1800).contains(now.timeIntervalSince(advice.observedAt)),
              ComEdDeliveryClass.day(now) == ComEdDeliveryClass.day(asOf) else { return nil }
        return advice
    }
}
