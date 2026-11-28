import Foundation

/// What Siri says when SPARC can't do what was asked, worded for the owner.
struct SPARCVoiceError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Siri and Shortcuts use the same store and the same requests as the buttons, so a spoken
/// "start charging" behaves exactly like tapping Charge now. Each reply is one short sentence.
@MainActor
extension AppStore {
    /// Siri may run while SPARC is closed: read the box first unless the app is already connected.
    func prepareForVoice(requireConnection: Bool = true) async throws {
        guard isDemo || hasController else {
            throw SPARCVoiceError("Open SPARC and connect your SPARC box first.")
        }
        await waitUntilIdle()
        if !isControllerConnected { await refresh() }
        if requireConnection, !isControllerConnected {
            throw SPARCVoiceError("SPARC can't reach your SPARC box right now. Make sure your iPhone is home, then try again.")
        }
    }

    func startChargingByVoice() async throws -> String {
        if !isDemo, activeConnectionMode == .tesla {
            let car = connections?.tesla.chargeState
            if car?.state.lowercased() == "charging" { return "Your Tesla is already charging, at \(Self.percent(car?.batteryPercent))." }
            if car?.pluggedIn == false { throw SPARCVoiceError("Your Tesla isn't plugged in.") }
            try await teslaByVoice(.start)
            return "Your Tesla is starting to charge."
        }
        switch snapshot.state {
        case .charging: return "Your car is already charging, at \(snapshot.batteryPercent)%."
        case .unplugged: throw SPARCVoiceError("Your car isn't plugged in.")
        case .offline: throw SPARCVoiceError("SPARC can't reach your SPARC box right now.")
        case .complete: return "Your car already reached its target, at \(snapshot.batteryPercent)%."
        case .paused: try await voiceResult { await self.resumeCharging() }
        case .waiting: try await voiceResult { await self.chargeNow() }
        }
        return snapshot.state == .charging
            ? "Charging started. Your car is at \(snapshot.batteryPercent)%."
            : "Done. SPARC will charge your car on its plan."
    }

    /// Stops like the End session button: charging shuts off now and the saved plan stays.
    func stopChargingByVoice() async throws -> String {
        if !isDemo, activeConnectionMode == .tesla {
            let car = connections?.tesla.chargeState
            if let car, car.state.lowercased() != "charging" { return "Your Tesla isn't charging." }
            try await teslaByVoice(.stop)
            return "Your Tesla stopped charging."
        }
        switch snapshot.state {
        case .charging, .paused: try await voiceResult { await self.endCharging() }
        case .offline: throw SPARCVoiceError("SPARC can't reach your SPARC box right now.")
        case .waiting, .complete, .unplugged: return "Your car isn't charging."
        }
        return "Charging stopped. Your car is at \(snapshot.batteryPercent)%."
    }

    /// Sets the next departure only; the weekly routine stays as it is, as with "Just this departure" in the app.
    func readyByVoice(at time: Date, percent: Int?, calendar: Calendar = .current) async throws -> String {
        if !isDemo, activeConnectionMode == .tesla {
            throw SPARCVoiceError("SPARC's departure plan runs the virtual car. Set your Tesla's departure time in the Tesla app.")
        }
        if !isDemo, sleepCalendarStatus?.enabled == true {
            throw SPARCVoiceError("Your sleep calendar sets your departure. Change the sleep event in Calendar instead.")
        }
        guard let departure = Self.nextDeparture(at: time, after: currentDate(), calendar: calendar) else {
            throw SPARCVoiceError("Choose a time to have your car ready.")
        }
        let target = percent ?? today?.targetPercent ?? weekly.targetPercent
        guard (50...100).contains(target) else { throw SPARCVoiceError("Choose a battery level from 50% to 100%.") }
        try await voiceResult { await self.saveToday(target: target, departure: departure) }
        return "Done. Your car will be at \(target)% by \(Self.spokenTime(departure, now: currentDate(), calendar: calendar))."
    }

    func chargeStatusByVoice() -> String {
        if !isDemo, activeConnectionMode == .tesla, let car = connections?.tesla.chargeState {
            let doing = car.state.lowercased() == "charging" ? "charging" : car.pluggedIn ? "plugged in, not charging" : "not plugged in"
            return "Your Tesla is at \(Self.percent(car.batteryPercent)) and \(doing)."
        }
        guard isControllerConnected else {
            return "SPARC can't reach your SPARC box right now."
        }
        let battery = "Your car is at \(snapshot.batteryPercent)%"
        let goal = effectiveGoal.map { " Ready by \(Self.spokenTime($0.departure, now: currentDate())) at \($0.targetPercent)%." } ?? ""
        switch snapshot.state {
        case .charging: return "Charging now. \(battery).\(goal)"
        case .paused: return "Charging is paused. \(battery).\(goal)"
        case .waiting: return "\(battery), waiting for cheaper power.\(goal)"
        case .complete: return "\(battery). It reached its target."
        case .unplugged: return "\(battery), but it isn't plugged in."
        case .offline: return "SPARC can't reach your SPARC box right now."
        }
    }

    /// The next time the clock shows `time`'s hour and minute: "7 AM" said at 9 PM means tomorrow morning.
    nonisolated static func nextDeparture(at time: Date, after now: Date, calendar: Calendar = .current) -> Date? {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        guard let hour = parts.hour, let minute = parts.minute else { return nil }
        return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime)
    }

    nonisolated static func spokenTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        var format = Date.FormatStyle(date: .omitted, time: .shortened)
        format.timeZone = calendar.timeZone
        let time = date.formatted(format)
        if calendar.isDate(date, inSameDayAs: now) { return "\(time) today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "\(time) tomorrow"
        }
        return date.formatted(.dateTime.weekday(.wide).hour().minute())
    }

    nonisolated private static func percent(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))%" } ?? "an unknown charge"
    }

    private func teslaByVoice(_ command: TeslaChargeCommand) async throws {
        guard canSendTeslaCommands else {
            throw SPARCVoiceError("Open SPARC's Tesla page once to finish connecting your Tesla, then try again.")
        }
        if let problem = teslaCommandProblem(command) { throw SPARCVoiceError(problem.title + ". " + problem.message) }
        try await voiceResult { await self.sendTeslaCommand(command, readBack: false) }
    }

    /// Runs a store action and turns its error into Siri's answer. The app's own alert is cleared so it
    /// doesn't pop up later for something Siri already said.
    private func voiceResult(_ action: () async -> Void) async throws {
        errorMessage = nil
        await action()
        guard let message = errorMessage else { return }
        errorMessage = nil
        throw SPARCVoiceError(activeConnectionMode == .tesla ? TeslaMessage.friendly(message) : message)
    }
}
