import AppIntents
import Foundation

// Siri and Shortcuts. Every intent runs without opening SPARC: it reaches the SPARC box over home Wi-Fi,
// or over Bluetooth when the iPhone is near it, exactly like the app's own buttons.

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
    }
}
