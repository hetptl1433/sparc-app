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
    static let get = "get_charging_habits", set = "set_charging_habits", answer = "answer_charging_question"
    static let updateMessage = "Update your SPARC box's software so it can learn when you usually plug in."
}
