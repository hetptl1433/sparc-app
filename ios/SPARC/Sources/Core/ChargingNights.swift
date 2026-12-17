import Foundation

/// SPARC-started Tesla charges grouped by Chicago evening. Fixed supply uses each session's
/// dated controller comparison. The two optional hourly scenarios use saved hourly prices.
struct ChargingNight: Identifiable, Equatable, Sendable {
    /// The evening's Chicago date, "2026-12-13".
    let night: String
    /// Oldest first; never empty.
    let sessions: [HistorySession]
    /// The plug-in SPARC saw before the first charge that evening, if the phone knows it.
    let plugIn: ChargingHabits.PlugIn?
    var id: String { night }

    private static let hour: TimeInterval = 3600

    /// "2026-12-13" for a charge that started on the evening of Dec 13 or the morning after.
    static func key(_ date: Date) -> String {
        let calendar = ComEdDeliveryClass.calendar
        // A Chicago night runs noon to noon, including the 23- and 25-hour days.
        let day = calendar.component(.hour, from: date) < 12 ? calendar.date(byAdding: .day, value: -1, to: date) : date
        return ComEdDeliveryClass.day(day ?? date)
    }

    /// Charges grouped into nights, newest first, each with the plug-in that came before it.
    static func build(_ sessions: [HistorySession], plugIns: [ChargingHabits.PlugIn]) -> [ChargingNight] {
        let groups = Dictionary(grouping: sessions) { key($0.start) }
        return groups.map { night, list in
            let sorted = list.sorted { $0.start < $1.start }
            let first = sorted[0].start
            // The last plug-in before SPARC first charged, the same evening.
            let plugIn = plugIns.filter { $0.at <= first.addingTimeInterval(60) && first.timeIntervalSince($0.at) < 16 * hour }
                .max { $0.at < $1.at }
            return ChargingNight(night: night, sessions: sorted, plugIn: plugIn)
        }
        .sorted { $0.night > $1.night }
    }

    var first: HistorySession { sessions[0] }
    var last: HistorySession { sessions[sessions.count - 1] }
    var isCharging: Bool { sessions.contains { $0.status == "active" } }
    var start: Date { first.start }
    /// When the last charge ended (its last reading while one is still going).
    var end: Date { sessions.map { $0.end ?? $0.lastObservedAt ?? $0.start }.max() ?? start }
    var vehicleName: String? { sessions.lazy.compactMap(\.vehicleName).last }

    /// Energy the car added; nil when a charge didn't report it.
    var energyKWh: Double? {
        sessions.allSatisfy { $0.energyKWh != nil } ? sessions.reduce(0) { $0 + ($1.energyKWh ?? 0) } : nil
    }
    var energyPartial: Bool { sessions.contains { $0.energyPartial == true } }
    /// What SPARC's charging cost (ComEd supply only); nil until every hour is priced.
    var costUSD: Double? {
        sessions.allSatisfy { $0.costUSD != nil } ? sessions.reduce(0) { $0 + ($1.costUSD ?? 0) } : nil
    }
    var costFinal: Bool { sessions.allSatisfy(\.costFinal) }
    var batteryFrom: Double { first.initialBatteryPercent }
    var batteryTo: Double { last.batteryPercent }
    var target: Double? { last.targetBatteryPercent }

    /// Time spent charging, summed over the charges.
    var chargingSeconds: TimeInterval {
        sessions.reduce(0) { $0 + max(0, ($1.end ?? $1.lastObservedAt ?? $1.start).timeIntervalSince($1.start)) }
    }
    /// Average charging power; nil when it can't be told or isn't a home charger's.
    var powerKW: Double? {
        guard let energy = energyKWh, energy > 0, chargingSeconds >= 600 else { return nil }
        let kw = energy / (chargingSeconds / Self.hour)
        return (1...19.2).contains(kw) ? kw : nil
    }
    var averageCents: Double? {
        guard let cost = costUSD, let energy = energyKWh, energy > 0 else { return nil }
        return cost / energy * 100
    }

    // MARK: Same-energy supply comparisons

    struct Comparison: Equatable, Sendable {
        var baselineUSD: Double
        var systemUSD: Double
        var energyKWh: Double
        var basis: SavingsComparison
        var savedUSD: Double { baselineUSD - systemUSD }
        var percent: Double? { abs(baselineUSD) > 1e-9 ? 100 * savedUSD / abs(baselineUSD) : nil }
        var baselineCents: Double { energyKWh > 0 ? baselineUSD / energyKWh * 100 : 0 }
    }

    /// The controller prices the fixed plan against each session's actual energy buckets.
    /// Never substitute an hourly comparison when any fixed price is missing.
    func comparison(prices: [Date: Double], basis: SavingsComparison = .fixedPlan) -> Comparison? {
        guard !isCharging, !energyPartial, costFinal, let energy = energyKWh, energy > 0,
              let cost = costUSD, sessions.allSatisfy({ !$0.isProvisional && ($0.unpricedEnergyKWh ?? 0) == 0 })
        else { return nil }
        let baseline: Double
        if basis == .fixedPlan {
            var fixed = 0.0
            for session in sessions {
                guard let kWh = session.energyKWh else { return nil }
                if kWh == 0, session.costUSD == 0 { continue }
                guard let comparison = session.costComparison, abs(comparison.energyKWh - kWh) < 0.000_001,
                      let amount = comparison.fixedPriceCostUSD, amount.isFinite, amount >= 0 else { return nil }
                fixed += amount
            }
            baseline = fixed
        } else {
            guard let kw = powerKW else { return nil }
            let from: Date
            if basis == .hourlyAtPlugIn {
                guard let plugIn, plugIn.exact, !plugIn.away, plugIn.unpluggedAt.map({ $0 >= end }) ?? true else { return nil }
                from = plugIn.at
            } else {
                guard let day = CampaignUpdate.date(night),
                      let six = ComEdDeliveryClass.calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day)
                else { return nil }
                from = six
            }
            guard let price = Self.priced(Self.immediate(from: from, energyKWh: energy, powerKW: kw), prices) else { return nil }
            baseline = price
        }
        guard baseline.isFinite, cost.isFinite, (baseline - cost).isFinite else { return nil }
        return Comparison(baselineUSD: baseline, systemUSD: cost, energyKWh: energy, basis: basis)
    }

    /// kWh by hour start, charging `energyKWh` at `powerKW` from `start` until done.
    static func immediate(from start: Date, energyKWh: Double, powerKW: Double) -> [Date: Double] {
        var buckets: [Date: Double] = [:]
        guard powerKW > 0.5, energyKWh > 0, energyKWh / powerKW <= 30 else { return buckets }
        var at = start, left = energyKWh
        while left > 1e-9 {
            let hourStart = floorHour(at)
            let take = min(left, hourStart.addingTimeInterval(hour).timeIntervalSince(at) / hour * powerKW)
            buckets[hourStart, default: 0] += take
            left -= take
            at = hourStart.addingTimeInterval(hour)
        }
        return buckets
    }

    static func priced(_ buckets: [Date: Double], _ prices: [Date: Double]) -> Double? {
        guard !buckets.isEmpty else { return nil }
        var cost = 0.0
        for (hourStart, kwh) in buckets {
            guard let cents = prices[hourStart] else { return nil }
            cost += kwh * cents / 100
        }
        return cost
    }

    static func floorHour(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / hour).rounded(.down) * hour)
    }

    // MARK: Hour by hour

    struct Hour: Identifiable, Equatable, Sendable {
        let start: Date
        let cents: Double?
        /// The part of this hour SPARC was charging, 0...1.
        let charging: Double
        var id: Date { start }
    }

    /// From the evening (6 PM, or plug-in if earlier) to the morning (8 AM, or the last charge if later).
    var window: DateInterval {
        let calendar = ComEdDeliveryClass.calendar
        let evening = CampaignUpdate.date(night).flatMap { calendar.date(bySettingHour: 18, minute: 0, second: 0, of: $0) } ?? start
        let morning = calendar.date(byAdding: .hour, value: 14, to: evening) ?? end
        let from = Self.floorHour(min(evening, plugIn?.at ?? evening, start))
        var to = Self.floorHour(max(morning, end).addingTimeInterval(Self.hour - 1))
        to = min(to, from.addingTimeInterval(36 * Self.hour))
        return DateInterval(start: from, end: max(to, from.addingTimeInterval(Self.hour)))
    }

    /// The ComEd days the window covers, for asking the Pi for their prices.
    var priceDays: [String] {
        let window = window
        var days: [String] = []
        var at = window.start
        while at < window.end {
            let day = ComEdDeliveryClass.day(at)
            if days.last != day { days.append(day) }
            at = at.addingTimeInterval(Self.hour)
        }
        return days
    }

    func hours(prices: [Date: Double]) -> [Hour] {
        let window = window
        var result: [Hour] = []
        var at = window.start
        while at < window.end {
            let next = at.addingTimeInterval(Self.hour)
            let charged = sessions.reduce(0.0) { total, session in
                let stop = session.end ?? session.lastObservedAt ?? session.start
                let overlap = min(stop, next).timeIntervalSince(max(session.start, at))
                return total + max(0, overlap)
            }
            result.append(Hour(start: at, cents: prices[at], charging: min(1, charged / Self.hour)))
            at = next
        }
        return result
    }

    // MARK: What happened

    struct Event: Identifiable, Equatable, Sendable {
        enum Tone: Sendable { case good, info, warn, muted }
        let at: Date?
        let symbol: String
        let title: String
        let detail: String?
        let tone: Tone
        var id: String { "\(at?.timeIntervalSince1970 ?? 0)|\(title)" }
    }

    var events: [Event] {
        var list: [Event] = []
        if let plugIn {
            let usual = plugIn.kind == "usual" ? "Usual time" : plugIn.kind == "unusual" ? "Unusual time" : nil
            list.append(Event(at: plugIn.at, symbol: "powerplug", title: "Plugged in",
                              detail: [plugIn.batteryPercent.map { "\(Int($0.rounded()))%" }, usual].compactMap { $0 }.joined(separator: " · "),
                              tone: .info))
            if let choice = plugIn.choice {
                let wait = choice == ChargingChoice.plan.rawValue
                let title = plugIn.choiceBy == "user" ? (wait ? "You chose cheaper hours" : "You chose Charge now")
                    : (wait ? "No answer · waited for cheaper hours" : "Kept charging")
                list.append(Event(at: nil, symbol: "bubble.left", title: title, detail: nil, tone: plugIn.choiceBy == "user" ? .good : .muted))
            } else if plugIn.keptCharging {
                list.append(Event(at: nil, symbol: "bolt", title: "Left charging", detail: "Unusual time", tone: .muted))
            }
        }
        for (index, session) in sessions.enumerated() {
            list.append(Event(at: session.start, symbol: "bolt.fill", title: "Started charging",
                              detail: "\(Int(session.initialBatteryPercent.rounded()))%", tone: .good))
            guard let end = session.end else { continue }
            let more = index < sessions.count - 1
            let title: String = switch session.endReason {
            case "limit_reached": "Reached its limit"
            case "stopped": more ? "Paused" : "Stopped"
            case "unplugged": "Unplugged"
            case "no_power": "No power from the charger"
            case "not_observed": "Readings stopped"
            default: "Ended"
            }
            let energy = session.energyKWh.map { "\(SPARCFormat.decimal($0)) kWh" }
            list.append(Event(at: end, symbol: session.endReason == "limit_reached" ? "checkmark.circle" : "pause.circle",
                              title: title, detail: ["\(Int(session.batteryPercent.rounded()))%", energy].compactMap { $0 }.joined(separator: " · "),
                              tone: ["no_power", "not_observed"].contains(session.endReason ?? "") ? .warn : .info))
        }
        if let unplugged = plugIn?.unpluggedAt, unplugged >= end {
            list.append(Event(at: unplugged, symbol: "powerplug.portrait", title: "Unplugged", detail: nil, tone: .muted))
        }
        return list
    }
}

/// Inclusive Chicago evening dates. Presets use calendar days, never a count of charges.
enum SavingsWindow: String, CaseIterable, Identifiable, Sendable {
    case week = "Last 7 days", month = "Last 30 days", year = "Last 365 days", all = "All history", custom = "Custom dates"
    var id: String { rawValue }
    func bounds(now: Date, custom: ClosedRange<Date>? = nil) -> ClosedRange<String> {
        let calendar = ComEdDeliveryClass.calendar
        let today = calendar.startOfDay(for: now)
        if self == .custom, let custom {
            return ComEdDeliveryClass.day(min(custom.lowerBound, today))...ComEdDeliveryClass.day(min(custom.upperBound, today))
        }
        let days = self == .week ? 7 : self == .month ? 30 : 365
        let start = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
        return (self == .all ? "" : ComEdDeliveryClass.day(start))...ComEdDeliveryClass.day(today)
    }
}

/// Exclude unknowns from both sides. The percent is based on total cost, never a mean of percentages.
struct ChargingNightTotals: Equatable, Sendable {
    let nights: Int
    let energyKWh: Double?
    let costUSD: Double?
    let baselineUSD: Double?
    let savedNights: Int
    var savedUSD: Double? {
        guard let baselineUSD, let costUSD else { return nil }
        return baselineUSD - costUSD
    }
    var savedPercent: Double? {
        guard let savedUSD, let baselineUSD, abs(baselineUSD) > 1e-9 else { return nil }
        let value = 100 * savedUSD / abs(baselineUSD)
        return value.isFinite ? value : nil
    }

    init(_ nights: [ChargingNight], prices: [Date: Double], basis: SavingsComparison = .fixedPlan) {
        self.nights = nights.count
        let compared = nights.compactMap { $0.comparison(prices: prices, basis: basis) }
        savedNights = compared.count
        energyKWh = compared.isEmpty ? nil : compared.reduce(0) { $0 + $1.energyKWh }
        costUSD = compared.isEmpty ? nil : compared.reduce(0) { $0 + $1.systemUSD }
        baselineUSD = compared.isEmpty ? nil : compared.reduce(0) { $0 + $1.baselineUSD }
    }
}

/// Hourly prices and plug-ins the phone keeps for one SPARC box: the Pi only answers for the last eight days of
/// prices and its latest 12 plug-ins, and older nights should stay priced.
struct ChargingNightNotes: Codable, Equatable, Sendable {
    /// Hour start (seconds since 1970) → ComEd supply cents.
    var prices: [Int: Double] = [:]
    /// Days read after they ended, so not asked for again.
    var settledDays: Set<String> = []
    var plugIns: [ChargingHabits.PlugIn] = []

    static let keepDays: TimeInterval = 120 * 86_400

    var priceMap: [Date: Double] {
        Dictionary(uniqueKeysWithValues: prices.map { (Date(timeIntervalSince1970: TimeInterval($0.key)), $0.value) })
    }

    mutating func add(_ page: ControllerRatePage, today: String) {
        for hour in page.hours {
            guard let cents = hour.supplyCents, hour.status == "settled" else { continue }
            prices[Int(hour.start.timeIntervalSince1970)] = cents
        }
        if page.day < today && !page.hours.isEmpty && page.hours.allSatisfy({ $0.status == "settled" && $0.supplyCents != nil }) {
            settledDays.insert(page.day)
        }
    }

    mutating func add(_ plugIns: [ChargingHabits.PlugIn]) {
        var byID = Dictionary(self.plugIns.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for plugIn in plugIns { byID[plugIn.id] = plugIn }
        self.plugIns = Array(byID.values.sorted { $0.at > $1.at }.prefix(240))
    }

    /// Forgets what is too old to matter.
    mutating func trim(now: Date) {
        let oldest = now.addingTimeInterval(-Self.keepDays)
        prices = prices.filter { TimeInterval($0.key) >= oldest.timeIntervalSince1970 }
        plugIns.removeAll { $0.at < oldest }
        let oldestDay = ComEdDeliveryClass.day(oldest)
        settledDays = settledDays.filter { $0 >= oldestDay }
    }
}
