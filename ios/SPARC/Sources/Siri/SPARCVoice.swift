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

// MARK: - Savings and the weekly routine

/// The span Siri adds savings up over.
enum VoiceSavingsPeriod: Sendable {
    case lastNight, week, month
}

@MainActor
extension AppStore {
    /// What SPARC saved, from the same nights the Savings page shows. Works with the box out of reach: the
    /// iPhone keeps the nights and their prices.
    func savingsByVoice(_ period: VoiceSavingsPeriod) async -> String {
        let basis = UserDefaults.standard.string(forKey: SavingsComparison.storageKey).flatMap(SavingsComparison.init(rawValue:)) ?? .fixedPlan
        let window: SavingsWindow = period == .month ? .month : .week
        let range = window.bounds(now: currentDate())
        if !isDemo, profileConnectionMode == .tesla {
            if isControllerConnected { await loadSavingsHistory(through: range.lowerBound) }
            if basis.isHourly { await loadNightPrices(Array(chargingNights.prefix(10))) }
            let reply = Self.savingsSentence(completeSavingsPages, prices: nightPrices, period: period, now: currentDate(), basis: basis)
            return (teslaHistoryIsStale || selectedTeslaHistory?.needsEarlier(through: range.lowerBound) == true ? "From saved nights only. " : "") + reply
        }
        if isControllerConnected, combinedSavings == nil || combinedSavingsIsStale { await refreshCombinedSavings() }
        guard let report = combinedSavings else { return "No savings yet." }
        if period == .lastNight {
            guard let amount = report.nights.max(by: { $0.date < $1.date })?.saved(basis) else { return "No savings yet." }
            return "The last virtual charge \(Self.savedPhrase(amount, basis: basis))."
        }
        guard let totals = report.inRange(range).totals(basis) else { return "No savings yet." }
        return "The virtual car \(Self.savedPhrase(totals.savedUSD, basis: basis)) over \(totals.nightCount) priced nights."
    }

    nonisolated static func savingsSentence(_ nights: [ChargingNight], prices: [Date: Double], period: VoiceSavingsPeriod,
                                            now: Date, basis: SavingsComparison = .fixedPlan) -> String {
        let finished = nights.filter { !$0.isCharging }
        switch period {
        case .lastNight:
            guard let night = finished.first else {
                return nights.isEmpty ? "No charging nights yet." : "Tonight's charge is still going."
            }
            let when = night.end > now.addingTimeInterval(-30 * 3600) ? "Last night" : "On \(weekday(night.start))"
            var sentence = "\(when) SPARC charged \(spokenKWh(night.energyKWh))"
            if let cost = night.costUSD { sentence += " for \(SPARCFormat.money(cost))" }
            guard let comparison = night.comparison(prices: prices, basis: basis) else { return sentence + ". Savings aren't known for that night." }
            return sentence + " and \(savedPhrase(comparison.savedUSD, basis: basis))."
        case .week, .month:
            let range = (period == .week ? SavingsWindow.week : .month).bounds(now: now)
            let span = period == .week ? "in the last 7 days" : "in the last 30 days"
            let recent = finished.filter { range.contains($0.night) }
            guard !recent.isEmpty else { return "No charging nights \(span)." }
            let totals = ChargingNightTotals(recent, prices: prices, basis: basis)
            let count = recent.count == 1 ? "1 night" : "\(recent.count) nights"
            guard let saved = totals.savedUSD else {
                return "SPARC charged \(count) \(span). Savings aren't known yet."
            }
            let cost = totals.costUSD.map { ", paying \(SPARCFormat.money($0))" } ?? ""
            let compared = totals.savedNights == recent.count ? count : "\(totals.savedNights) of \(count)"
            return "SPARC \(savedPhrase(saved, basis: basis)) \(span), over \(compared)\(cost)."
        }
    }

    nonisolated static func savedPhrase(_ value: Double, basis: SavingsComparison = .fixedPlan) -> String {
        let amount = value < 0 ? "cost \(SPARCFormat.money(-value)) more" : "saved \(SPARCFormat.money(value))"
        return amount + " compared with " + basis.spokenPlan
    }

    nonisolated private static func weekday(_ date: Date) -> String {
        var format = Date.FormatStyle().weekday(.wide)
        format.timeZone = SPARCFormat.zone
        return date.formatted(format)
    }

    nonisolated private static func spokenKWh(_ value: Double?) -> String {
        value.map { "\(SPARCFormat.decimal($0)) kilowatt-hours" } ?? "your car"
    }

    /// The routine in one or two sentences.
    func scheduleByVoice() -> String {
        if !isDemo, teslaChargesManually { return "SPARC doesn't run a schedule on your Tesla yet." }
        if !isDemo, sleepCalendarStatus?.enabled == true {
            return sleepCalendarStatus?.nextWake.map { "Your sleep calendar sets your departure. Next wake-up: \(SPARCFormat.time($0))." }
                ?? "Your sleep calendar sets your departure."
        }
        var lines: [String] = []
        if let campaign = activeCampaign {
            lines.append("Your \(campaign.nights)-night plan is on: \(campaign.targetBatteryPercent)% by \(Self.clock(campaign.departureMinutes)).")
        }
        lines.append(Self.routineSentence(weekly))
        return lines.joined(separator: " ")
    }

    nonisolated static func routineSentence(_ weekly: WeeklySchedule) -> String {
        guard weekly.enabled, !weekly.days.isEmpty else { return "Your weekly routine is off." }
        let start = "\(dayNames(weekly.days)): \(weekly.targetPercent)% by \(clock(weekly.departureMinutes))"
        guard weekly.offersWeekendTimes, let weekend = weekly.weekend, weekend.departureMinutes != weekly.departureMinutes else {
            return start + "."
        }
        return start + " on weekdays and \(clock(weekend.departureMinutes)) on weekends."
    }

    /// Changes the weekly routine: when you leave (weekday mornings, or weekend mornings) and how full.
    func changeScheduleByVoice(time: Date?, percent: Int?, weekends: Bool, calendar: Calendar = .current) async throws -> String {
        try routineVoiceCheck(changingTime: time != nil)
        var next = weekly
        if let percent {
            guard (50...100).contains(percent) else { throw SPARCVoiceError("Choose a battery level from 50% to 100%.") }
            next.targetPercent = percent
        }
        if let time {
            let parts = calendar.dateComponents([.hour, .minute], from: time)
            let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            if weekends {
                guard next.offersWeekendTimes else {
                    throw SPARCVoiceError("Your routine has no separate weekend mornings. Change your days in SPARC first.")
                }
                let plugIn = next.weekend?.plugInMinutes ?? next.plugInMinutes ?? WeeklySchedule.defaultPlugInMinutes
                next.weekend = .init(plugInMinutes: plugIn, departureMinutes: minutes)
            } else {
                next.departureMinutes = minutes
            }
        }
        next.enabled = true
        if next.days.isEmpty { next.days = WeeklySchedule.weekdayMornings }
        next = next.readyToSave(plugInFallback: chargingHabits?.plugInMinutes ?? WeeklySchedule.defaultPlugInMinutes)
        try await saveRoutineByVoice(next)
        let note = activeCampaign == nil ? "" : " Your \(activeCampaign?.nights ?? 0)-night plan still comes first."
        return "Done. " + Self.routineSentence(weekly) + note
    }

    /// Turns the weekly routine on or off. Off: SPARC leaves the car alone unless you start charging.
    func setScheduleByVoice(on: Bool) async throws -> String {
        try routineVoiceCheck(changingTime: false)
        guard weekly.enabled != on || (on && weekly.days.isEmpty) else {
            return on ? "Your weekly routine is already on. " + Self.routineSentence(weekly) : "Your weekly routine is already off."
        }
        var next = weekly
        next.enabled = on
        if on, next.days.isEmpty { next.days = WeeklySchedule.weekdayMornings }
        if on { next = next.readyToSave(plugInFallback: chargingHabits?.plugInMinutes ?? WeeklySchedule.defaultPlugInMinutes) }
        try await saveRoutineByVoice(next)
        return on ? "Your weekly routine is on. " + Self.routineSentence(weekly)
                  : "Your weekly routine is off. SPARC won't charge on a schedule until you turn it back on."
    }

    private func routineVoiceCheck(changingTime: Bool) throws {
        if !isDemo, teslaChargesManually {
            throw SPARCVoiceError("SPARC doesn't run a schedule on your Tesla yet. Update your SPARC box, then try again.")
        }
        if changingTime, !isDemo, sleepCalendarStatus?.enabled == true {
            throw SPARCVoiceError("Your sleep calendar sets your departure. Change the sleep event in Calendar instead.")
        }
    }

    private func saveRoutineByVoice(_ next: WeeklySchedule) async throws {
        guard next != weekly else { return }
        try await voiceResult { await self.saveWeekly(next) }
        guard weekly == next else { throw SPARCVoiceError("SPARC couldn't save your routine. Try again in the app.") }
    }

    nonisolated static func clock(_ minutes: Int) -> String {
        let hour = minutes / 60, minute = minutes % 60
        let shown = hour % 12 == 0 ? 12 : hour % 12
        return (minute == 0 ? "\(shown)" : String(format: "%d:%02d", shown, minute)) + (hour < 12 ? " AM" : " PM")
    }

    nonisolated static func dayNames(_ days: Set<Int>) -> String {
        switch days {
        case WeeklySchedule.weekdayMornings: return "Weekdays"
        case WeeklySchedule.weekendMornings: return "Weekends"
        case Set(1...7): return "Every day"
        default:
            let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
            let list = days.sorted().compactMap { names.indices.contains($0 - 1) ? names[$0 - 1] : nil }
            return list.count <= 1 ? (list.first ?? "No days") : list.dropLast().joined(separator: ", ") + " and " + list.last!
        }
    }
}
