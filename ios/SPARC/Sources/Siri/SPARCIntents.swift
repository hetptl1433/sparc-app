import AppIntents
import Foundation

// Siri and Shortcuts. Every intent runs without opening SPARC: it reaches the SPARC box over home Wi-Fi,
// Bluetooth when the iPhone is near it, or the SPARC relay when remote access is on, exactly like the app's
// own buttons. Savings and the schedule are answered from what the iPhone keeps when the box is out of reach.

struct StartChargingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Charging"
    static let description = IntentDescription("Starts charging your car now through your SPARC box.")
    static let openAppWhenRun = false
    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice()
        let reply = try await store.startChargingByVoice()
        return .result(dialog: "\(reply)")
    }
}

struct StopChargingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Charging"
    static let description = IntentDescription("Stops charging now. Your saved plan stays as it is.")
    static let openAppWhenRun = false
    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice()
        let reply = try await store.stopChargingByVoice()
        return .result(dialog: "\(reply)")
    }
}

struct ReadyByIntent: AppIntent {
    static let title: LocalizedStringResource = "Have My Car Ready"
    static let description = IntentDescription(
        "Sets when you leave next and how full the battery should be. SPARC charges when power is cheapest before then. Your weekly routine stays as it is.")
    static let openAppWhenRun = false

    @Parameter(title: "Time", description: "When you leave.", kind: .time,
               requestValueDialog: IntentDialog("What time do you need your car?"))
    var time: Date

    @Parameter(title: "Battery", description: "How full, from 50% to 100%. Leave empty to use your usual target.",
               inclusiveRange: (50, 100))
    var percent: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Have my car ready by \(\.$time)") { \.$percent }
    }

    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice()
        let reply = try await store.readyByVoice(at: time, percent: percent)
        return .result(dialog: "\(reply)")
    }
}

struct ChargeStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Charging Status"
    static let description = IntentDescription("Tells you your car's battery level and what SPARC is doing.")
    static let openAppWhenRun = false
    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice(requireConnection: false)
        return .result(dialog: "\(store.chargeStatusByVoice())")
    }
}

// MARK: Savings and schedule

enum SavingsPeriod: String, AppEnum {
    case lastNight, thisWeek, thisMonth

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Period"
    static let caseDisplayRepresentations: [SavingsPeriod: DisplayRepresentation] = [
        .lastNight: "last night",
        .thisWeek: "this week",
        .thisMonth: "this month",
    ]

    var voice: VoiceSavingsPeriod {
        switch self {
        case .lastNight: .lastNight
        case .thisWeek: .week
        case .thisMonth: .month
        }
    }
}

struct SavingsIntent: AppIntent {
    static let title: LocalizedStringResource = "SPARC Savings"
    static let description = IntentDescription(
        "Tells you how much SPARC saved by charging in the cheapest hours, last night, this week or this month.")
    static let openAppWhenRun = false

    @Parameter(title: "Period", default: .thisMonth)
    var period: SavingsPeriod

    static var parameterSummary: some ParameterSummary {
        Summary("SPARC savings \(\.$period)")
    }

    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice(requireConnection: false)
        let reply = await store.savingsByVoice(period.voice)
        return .result(dialog: "\(reply)")
    }
}

struct ScheduleStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "My Charging Schedule"
    static let description = IntentDescription("Tells you your weekly charging routine: which mornings, when you leave and how full.")
    static let openAppWhenRun = false
    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice(requireConnection: false)
        return .result(dialog: "\(store.scheduleByVoice())")
    }
}

enum ScheduleMornings: String, AppEnum {
    case weekdays, weekends

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mornings"
    static let caseDisplayRepresentations: [ScheduleMornings: DisplayRepresentation] = [
        .weekdays: "weekdays",
        .weekends: "weekends",
    ]
}

struct ChangeScheduleIntent: AppIntent {
    static let title: LocalizedStringResource = "Change My Charging Schedule"
    static let description = IntentDescription(
        "Changes your weekly routine: when you leave and how full the battery should be. SPARC charges in the cheapest hours before then.")
    static let openAppWhenRun = false

    @Parameter(title: "Leave at", description: "When you usually leave.", kind: .time,
               requestValueDialog: IntentDialog("What time do you usually leave?"))
    var time: Date?

    @Parameter(title: "Battery", description: "How full, from 50% to 100%.", inclusiveRange: (50, 100))
    var percent: Int?

    @Parameter(title: "Mornings", description: "Weekday mornings, or weekend mornings when they have their own time.",
               default: .weekdays)
    var mornings: ScheduleMornings

    static var parameterSummary: some ParameterSummary {
        Summary("Leave at \(\.$time) on \(\.$mornings)") { \.$percent }
    }

    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if time == nil && percent == nil { throw $time.needsValueError("What time do you usually leave?") }
        try await store.prepareForVoice()
        let reply = try await store.changeScheduleByVoice(time: time, percent: percent, weekends: mornings == .weekends)
        return .result(dialog: "\(reply)")
    }
}

struct TurnOffScheduleIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off Charging Schedule"
    static let description = IntentDescription("Turns off your weekly routine. SPARC leaves your car alone until you turn it back on.")
    static let openAppWhenRun = false
    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice()
        return .result(dialog: "\(try await store.setScheduleByVoice(on: false))")
    }
}

struct TurnOnScheduleIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn On Charging Schedule"
    static let description = IntentDescription("Turns your weekly routine back on.")
    static let openAppWhenRun = false
    @Dependency private var store: AppStore

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await store.prepareForVoice()
        return .result(dialog: "\(try await store.setScheduleByVoice(on: true))")
    }
}

/// The phrases Siri knows without any setup. Each must say the app's name; "Hey Siri, SPARC start charging"
/// and "Hey Siri, start charging with SPARC" both work.
struct SPARCShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartChargingIntent(), phrases: [
            "\(.applicationName) start charging",
            "Start charging with \(.applicationName)",
            "Start charging in \(.applicationName)",
            "Charge my car with \(.applicationName)",
            "Charge my car now with \(.applicationName)",
        ], shortTitle: "Start Charging", systemImageName: "bolt.fill")
        AppShortcut(intent: StopChargingIntent(), phrases: [
            "\(.applicationName) stop charging",
            "Stop charging with \(.applicationName)",
            "Stop charging in \(.applicationName)",
            "Stop charging my car with \(.applicationName)",
        ], shortTitle: "Stop Charging", systemImageName: "stop.fill")
        AppShortcut(intent: ReadyByIntent(), phrases: [
            "\(.applicationName) have my car ready",
            "Have my car ready with \(.applicationName)",
            "Get my car ready with \(.applicationName)",
            "Get my car ready in the morning with \(.applicationName)",
            "Set my departure time in \(.applicationName)",
        ], shortTitle: "Have My Car Ready", systemImageName: "alarm")
        AppShortcut(intent: ChargeStatusIntent(), phrases: [
            "\(.applicationName) charging status",
            "How is my car charging in \(.applicationName)",
            "How much battery does my car have in \(.applicationName)",
            "Check my car with \(.applicationName)",
        ], shortTitle: "Charging Status", systemImageName: "battery.75percent")
        AppShortcut(intent: SavingsIntent(), phrases: [
            "How much did \(.applicationName) save",
            "How much did \(.applicationName) save \(\.$period)",
            "\(.applicationName) savings",
            "\(.applicationName) savings \(\.$period)",
            "How much did I save with \(.applicationName)",
            "How much did I save with \(.applicationName) \(\.$period)",
            "How did \(.applicationName) charge \(\.$period)",
        ], shortTitle: "Savings", systemImageName: "dollarsign.circle")
        AppShortcut(intent: ScheduleStatusIntent(), phrases: [
            "What's my \(.applicationName) schedule",
            "\(.applicationName) schedule",
            "When is \(.applicationName) charging my car",
        ], shortTitle: "My Schedule", systemImageName: "calendar")
        AppShortcut(intent: ChangeScheduleIntent(), phrases: [
            "Change my \(.applicationName) schedule",
            "Change my charging schedule in \(.applicationName)",
            "Change my \(.applicationName) schedule for \(\.$mornings)",
            "Change when I leave in \(.applicationName)",
        ], shortTitle: "Change Schedule", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: TurnOffScheduleIntent(), phrases: [
            "Turn off my \(.applicationName) schedule",
            "Pause my \(.applicationName) schedule",
            "Turn off \(.applicationName) schedule",
        ], shortTitle: "Schedule Off", systemImageName: "calendar.badge.minus")
        AppShortcut(intent: TurnOnScheduleIntent(), phrases: [
            "Turn on my \(.applicationName) schedule",
            "Resume my \(.applicationName) schedule",
            "Turn on \(.applicationName) schedule",
        ], shortTitle: "Schedule On", systemImageName: "calendar.badge.plus")
    }
}
