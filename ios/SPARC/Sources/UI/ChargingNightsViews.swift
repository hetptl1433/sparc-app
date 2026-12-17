import SwiftUI
import Charts

// Savings for a Tesla, night by night, like SPARC Admin: the total saved, each night's charging, and one night's
// prices, charging hours and what happened.

@MainActor
private enum NightText {
    private static var formatters: [String: DateFormatter] = [:]
    static func date(_ date: Date, _ pattern: String) -> String {
        let formatter = formatters[pattern] ?? {
            let value = DateFormatter()
            value.locale = Locale(identifier: "en_US")
            value.timeZone = SPARCFormat.zone
            value.dateFormat = pattern
            formatters[pattern] = value
            return value
        }()
        return formatter.string(from: date)
    }
    static func night(_ night: ChargingNight, _ pattern: String = "EEE, MMM d") -> String {
        CampaignUpdate.date(night.night).map { date($0, pattern) } ?? night.night
    }
    static func span(_ night: ChargingNight) -> String {
        night.isCharging ? "Since \(SPARCFormat.time(night.start))" : SPARCFormat.window(night.start, night.end)
    }
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min")
    }
    static func kWh(_ value: Double?) -> String { value.map { "\(SPARCFormat.decimal($0)) kWh" } ?? "—" }
    static func money(_ value: Double?) -> String { value.map(SPARCFormat.money) ?? "—" }
    /// "$0.40" saved, or "−$0.10" when SPARC's charging cost more.
    static func saved(_ value: Double) -> String { (value < 0 ? "−" : "") + SPARCFormat.money(abs(value)) }
}

// MARK: - Savings page

/// Dates are interpreted in the utility's time zone, including when the phone is travelling.
struct SavingsSelection: Equatable {
    var window: SavingsWindow = .week
    var from: Date?
    var to: Date?

    func dates(_ now: Date) -> ClosedRange<Date> {
        let calendar = ComEdDeliveryClass.calendar
        let today = calendar.startOfDay(for: now)
        let end = min(to ?? today, today)
        return min(from ?? calendar.date(byAdding: .day, value: -6, to: end) ?? end, end)...end
    }

    func bounds(_ now: Date) -> ClosedRange<String> {
        window.bounds(now: now, custom: dates(now))
    }

    @MainActor func label(_ now: Date, earliest: String?) -> String {
        let span = bounds(now)
        let first = window == .all ? earliest ?? span.upperBound : span.lowerBound
        guard let start = CampaignUpdate.date(first), let end = CampaignUpdate.date(span.upperBound) else { return window.rawValue }
        if start == end { return NightText.date(end, "MMM d, yyyy") }
        let sameYear = first.prefix(4) == span.upperBound.prefix(4)
        return NightText.date(start, sameYear ? "MMM d" : "MMM d, yyyy") + " – " + NightText.date(end, "MMM d, yyyy")
    }
}

struct SavingsDates: View {
    @Binding var selection: SavingsSelection
    let now: Date
    let earliest: String?
    @State private var showTotals = false

    var body: some View {
        let dates = selection.dates(now)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(SavingsWindow.allCases) { window in
                        Button {
                            selection.window = window
                        } label: {
                            if selection.window == window { Label(window.rawValue, systemImage: "checkmark") }
                            else { Text(window.rawValue) }
                        }
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "calendar").foregroundStyle(SPARCTheme.spark)
                        Text(selection.window.rawValue).sparcFont(16, weight: .semibold)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
                    }
                    .padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
                }
                .foregroundStyle(.white).sparcSurface(radius: 16)
                .accessibilityIdentifier("savings.period")
                Button { showTotals = true } label: {
                    Label("Totals", systemImage: "list.bullet")
                        .sparcFont(15, weight: .semibold)
                        .padding(.horizontal, 14).frame(minHeight: 48).contentShape(Rectangle())
                }
                .foregroundStyle(SPARCTheme.spark).sparcSurface(radius: 16)
                .accessibilityIdentifier("savings.totals")
            }
            .sheet(isPresented: $showTotals) { SavingsOverview(selection: $selection, now: now) }
            if selection.window == .custom {
                DatePicker("From", selection: Binding(get: { dates.lowerBound }, set: { selection.from = $0 }),
                           in: ...dates.upperBound, displayedComponents: .date)
                    .accessibilityIdentifier("savings.from")
                DatePicker("Through", selection: Binding(get: { dates.upperBound }, set: { selection.to = $0 }),
                           in: dates.lowerBound...now, displayedComponents: .date)
                    .accessibilityIdentifier("savings.through")
            }
            Text(selection.label(now, earliest: earliest) + " · Chicago time")
                .sparcFont(13, weight: .medium).foregroundStyle(SPARCTheme.muted)
                .accessibilityIdentifier("savings.dates")
        }
        .environment(\.calendar, ComEdDeliveryClass.calendar)
        .environment(\.timeZone, SPARCFormat.zone)
    }
}

/// Fetch older controller pages only when a long range or the overview is requested.
private struct SavingsOverview: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SavingsComparison.storageKey) private var basis: SavingsComparison = .fixedPlan
    @Binding var selection: SavingsSelection
    let now: Date

    var body: some View {
        let tesla = store.profileConnectionMode == .tesla
        let nights = tesla ? store.completeSavingsPages : []
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("vs. " + basis.baselineTitle).sparcFont(20, weight: .bold)
                    Text(tesla ? "ComEd supply only · Chicago time" : "Virtual car replay · Supply and delivery")
                        .sparcFont(14).foregroundStyle(SPARCTheme.muted)
                    VStack(spacing: 0) {
                        ForEach([SavingsWindow.week, .month, .year, .all]) { window in
                            let range = window.bounds(now: now)
                            let pending = tesla && store.selectedTeslaHistory?.needsEarlier(through: range.lowerBound) == true
                            let rows = nights.filter { range.contains($0.id) }
                            let real = ChargingNightTotals(rows, prices: store.nightPrices, basis: basis)
                            let replay = tesla ? nil : store.combinedSavings?.inRange(range)
                            let simulation = replay?.totals(basis)
                            let amount = tesla ? real.savedUSD : simulation?.savedUSD
                            let percent = tesla ? real.savedPercent : simulation?.savedPercent
                            let counted = tesla ? real.savedNights : simulation?.nightCount ?? 0
                            let total = tesla ? real.nights : replay?.nights.count ?? 0
                            Button {
                                selection.window = window
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(window.rawValue).sparcFont(16, weight: .semibold)
                                        Text(pending ? (store.loadingTeslaHistory ? "Loading…" : "Partial history") :
                                                "\(counted) of \(total) nights")
                                            .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 5) {
                                        Text(amount.map { SPARCFormat.money(abs($0)) } ?? "—")
                                            .sparcFont(18, weight: .bold)
                                            .foregroundStyle(amount == nil ? SPARCTheme.muted : (amount ?? 0) < 0 ? SPARCTheme.warning : SPARCTheme.spark)
                                        if let amount {
                                            Text((percent.map { SPARCFormat.decimal(abs($0)) + "% " } ?? "") + (amount < 0 ? "extra" : "saved"))
                                                .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                                        }
                                    }
                                    .monospacedDigit()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(SPARCTheme.muted)
                                }
                                .padding(16).contentShape(Rectangle())
                            }
                            .buttonStyle(SPARCPressStyle()).foregroundStyle(.white)
                            .accessibilityIdentifier("savings.overview." + window.rawValue)
                            if window != .all { Divider().overlay(SPARCTheme.line).padding(.leading, 16) }
                        }
                    }
                    .sparcSurface(radius: 22)
                    Text("Each period includes today. Only nights with complete prices and energy count toward savings.")
                        .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                    if tesla ? store.teslaHistoryIsStale : store.combinedSavingsIsStale {
                        Text("Showing saved history. Pull down to retry.").foregroundStyle(SPARCTheme.warning)
                    }
                }
                .padding(16)
            }
            .background(SPARCTheme.background)
            .navigationTitle("Savings totals").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable {
                if tesla { await store.loadSavingsHistory(through: "", refresh: true) }
                else { await store.refreshCombinedSavings() }
            }
            .task { if tesla { await store.loadSavingsHistory(through: "") } }
        }
        .preferredColorScheme(.dark).tint(.white)
    }
}

struct SavingsAmount: View {
    let saved: Double?
    let percent: Double?
    var body: some View {
        let extra = (saved ?? 0) < 0
        VStack(alignment: .leading, spacing: 3) {
            Text(saved.map { SPARCFormat.money(abs($0)) } ?? "—")
                .sparcFont(50, weight: .bold).tracking(-1.6).monospacedDigit()
                .foregroundStyle(saved == nil ? SPARCTheme.muted : extra ? SPARCTheme.warning : SPARCTheme.spark)
                .lineLimit(1).minimumScaleFactor(0.5)
                .accessibilityIdentifier("savings.total")
            if saved != nil {
                Text((percent.map { SPARCFormat.decimal(abs($0)) + "% " } ?? "") + (extra ? "extra cost" : "saved"))
                    .sparcFont(19, weight: .semibold).monospacedDigit()
                    .accessibilityIdentifier("savings.percent")
            } else {
                Text("Savings unavailable").sparcFont(16, weight: .semibold).foregroundStyle(SPARCTheme.muted)
            }
        }
    }
}

struct TeslaNightsContent: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage(SavingsComparison.storageKey) private var basis: SavingsComparison = .fixedPlan
    @State private var opened: ChargingNight?
    @State private var firstRead = true
    @Binding var selection: SavingsSelection

    var body: some View {
        let now = store.currentDate()
        let bounds = selection.bounds(now)
        let nights = store.completeSavingsPages.filter { bounds.contains($0.id) }
        let more = store.selectedTeslaHistory?.needsEarlier(through: bounds.lowerBound) == true
        VStack(alignment: .leading, spacing: 14) {
            SavingsDates(selection: $selection, now: now, earliest: nights.last?.id)
            TeslaHistoryFreshness()
            if more || store.teslaHistoryMessage != nil {
                Text(store.loadingTeslaHistory ? "Loading earlier nights…" : "Showing saved nights only. Pull down to retry.")
                    .sparcFont(13).foregroundStyle(SPARCTheme.warning)
            }
            if nights.isEmpty {
                if !store.loadingTeslaHistory && !more && store.teslaHistoryMessage == nil {
                    Text("No charging nights in this range.").foregroundStyle(SPARCTheme.muted)
                        .accessibilityIdentifier("savings.empty")
                }
            } else {
                NightsHero(nights: nights, prices: store.nightPrices, basis: basis)
                Text("Charging nights").sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(nights) { night in
                        Button { opened = night } label: {
                            NightRow(night: night, comparison: night.comparison(prices: store.nightPrices, basis: basis))
                        }
                        .buttonStyle(SPARCPressStyle()).foregroundStyle(.white)
                        .accessibilityIdentifier("savings.night.\(night.id)")
                        if night.id != nights.last?.id { Divider().overlay(SPARCTheme.line).padding(.leading, 16) }
                    }
                }
                .sparcSurface(radius: 22)
            }
        }
        .task(id: bounds.lowerBound) {
            await store.loadSavingsHistory(through: bounds.lowerBound, refresh: firstRead)
            if !Task.isCancelled { firstRead = false }
        }
        .task(id: nights.prefix(10).map(\.id)) { await store.loadNightPrices(Array(nights.prefix(10))) }
        .task { if store.chargingHabits == nil { await store.refreshChargingHabits() } }
        .sheet(item: $opened) { night in
            NightDetailView(nights: nights, selected: night.id).preferredColorScheme(.dark)
        }
    }
}

private struct NightsHero: View {
    let nights: [ChargingNight]
    let prices: [Date: Double]
    let basis: SavingsComparison

    var body: some View {
        let totals = ChargingNightTotals(nights, prices: prices, basis: basis)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("vs. " + basis.baselineTitle).sparcFont(15, weight: .semibold)
                    .accessibilityIdentifier("savings.basis")
                Spacer()
                SPARCInfoButton("How it's calculated") { NightsMath(totals: totals, basis: basis) }
                    .padding(.trailing, -10).accessibilityIdentifier("savings.info")
            }
            SavingsAmount(saved: totals.savedUSD, percent: totals.savedPercent)
            if totals.savedNights > 0 {
                HStack(spacing: 6) {
                    figure(basis.isHourly ? "Hourly" : "Fixed price", NightText.money(totals.baselineUSD))
                    figure("SPARC", NightText.money(totals.costUSD))
                    figure("Energy", NightText.kWh(totals.energyKWh))
                }
                .padding(.vertical, 10)
                NightBarsChart(nights: nights, prices: prices, basis: basis)
            }
            Text("\(totals.savedNights) of \(totals.nights) nights compared · Supply only")
                .sparcFont(13).foregroundStyle(SPARCTheme.muted).padding(.top, 8)
            if totals.savedNights < totals.nights {
                Text("Ongoing charges and nights with incomplete energy or prices are excluded.")
                    .sparcFont(13).foregroundStyle(SPARCTheme.muted)
            }
        }
        .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 18)
        .sparcSurface(radius: 24)
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).sparcFont(16, weight: .bold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(title).sparcFont(12, weight: .semibold).foregroundStyle(SPARCTheme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct NightsMath: View {
    let totals: ChargingNightTotals
    let basis: SavingsComparison
    var body: some View {
        VStack(spacing: 0) {
            SPARCInfoRow(basis.baselineTitle, NightText.money(totals.baselineUSD))
            Divider().overlay(SPARCTheme.controlLine)
            SPARCInfoRow("With SPARC", NightText.money(totals.costUSD))
            Divider().overlay(SPARCTheme.controlLine)
            SPARCInfoRow("Saved", totals.savedUSD.map(NightText.saved) ?? "—", emphasized: true)
        }
        .padding(.horizontal, 16).sparcSurface(radius: 18)
        Text("For the same energy, we subtract SPARC’s hourly supply cost from the cost of \(basis.spokenPlan). The percentage divides that difference by the total comparison cost. Delivery, taxes and fees are excluded. Charges before noon count toward the previous evening in Chicago.")
            .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private struct NightBarsChart: View {
    let nights: [ChargingNight]
    let prices: [Date: Double]
    let basis: SavingsComparison
    var body: some View {
        Chart(nights.reversed()) { night in
            if let saved = night.comparison(prices: prices, basis: basis)?.savedUSD {
                BarMark(x: .value("Night", night.id), y: .value("Saved", saved))
                    .foregroundStyle(saved < 0 ? SPARCTheme.warning : SPARCTheme.spark)
                    .cornerRadius(3)
            }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 52).accessibilityHidden(true)
    }
}

private struct NightRow: View {
    let night: ChargingNight
    let comparison: ChargingNight.Comparison?
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NightText.night(night, "MMM d, yyyy")).sparcFont(16, weight: .semibold)
                Text("\(NightText.span(night)) · \(NightText.kWh(night.energyKWh))")
                    .sparcFont(13).monospacedDigit().foregroundStyle(SPARCTheme.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if night.isCharging {
                    Label("Charging", systemImage: "bolt.fill").labelStyle(.titleAndIcon)
                        .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                } else if let comparison {
                    Text(NightText.saved(comparison.savedUSD))
                        .sparcFont(17, weight: .bold).monospacedDigit()
                        .foregroundStyle(comparison.savedUSD < 0 ? SPARCTheme.warning : SPARCTheme.spark)
                } else {
                    Text(NightText.money(night.costUSD)).sparcFont(17, weight: .bold).monospacedDigit()
                }
                Text(secondLine).sparcFont(13).monospacedDigit().foregroundStyle(SPARCTheme.muted)
            }
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SPARCTheme.tertiary).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
    private var secondLine: String {
        if let comparison {
            return comparison.percent.map { "\(SPARCFormat.decimal(abs($0)))% \($0 < 0 ? "extra" : "saved")" } ?? "vs. plan"
        }
        return night.isCharging ? NightText.kWh(night.energyKWh) : "Paid"
    }
}

// MARK: - One night

struct NightDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    /// Newest first.
    let nights: [ChargingNight]
    @State var selected: String

    private var index: Int { nights.firstIndex { $0.id == selected } ?? 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                if nights.indices.contains(index) {
                    NightDetailContent(night: nights[index], prices: store.nightPrices, loadingPrices: store.loadingNightPrices)
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                        .frame(maxWidth: 640).frame(maxWidth: .infinity)
                }
            }
            // Each night opens at its top.
            .id(selected)
            .background(SPARCTheme.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button { step(1) } label: { Image(systemName: "chevron.left") }
                        .disabled(index >= nights.count - 1)
                        .accessibilityLabel("Earlier night")
                        .accessibilityIdentifier("night.older")
                    Button { step(-1) } label: { Image(systemName: "chevron.right") }
                        .disabled(index <= 0)
                        .accessibilityLabel("Later night")
                        .accessibilityIdentifier("night.newer")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .task(id: selected) {
                guard nights.indices.contains(index) else { return }
                await store.loadNightPrices([nights[index]], evenIfSlow: true)
            }
        }
        .tint(.white)
    }

    private func step(_ by: Int) {
        let next = index + by
        guard nights.indices.contains(next) else { return }
        selected = nights[next].id
    }
}

/// A past night on the Plan tab: its prices, the hours SPARC charged, and what happened.
struct PastNightPage: View {
    @EnvironmentObject private var store: AppStore
    let night: ChargingNight

    var body: some View {
        ScrollView {
            NightDetailContent(night: night, prices: store.nightPrices, loadingPrices: store.loadingNightPrices)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        // Each night opens at its top.
        .id(night.id)
        .scrollIndicators(.hidden)
        .background(SPARCTheme.background)
        .task(id: night.id) { await store.loadNightPrices([night], evenIfSlow: true) }
    }
}

struct NightDetailContent: View {
    @AppStorage(SavingsComparison.storageKey) private var basis: SavingsComparison = .fixedPlan
    let night: ChargingNight
    let prices: [Date: Double]
    let loadingPrices: Bool

    var body: some View {
        let comparison = night.comparison(prices: prices, basis: basis)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NightText.night(night, "EEE, MMM d, yyyy")).sparcFont(30, weight: .bold).tracking(-0.9)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("night.title")
                Text(subtitle).sparcFont(13.5).foregroundStyle(SPARCTheme.muted)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                NightTile(symbol: "leaf", title: "Saved",
                          value: comparison.map { NightText.saved($0.savedUSD) } ?? "—",
                          detail: savedDetail(comparison),
                          tint: comparison.map { $0.savedUSD < 0 ? SPARCTheme.warning : SPARCTheme.spark } ?? SPARCTheme.muted)
                    .accessibilityIdentifier("night.saved")
                NightTile(symbol: "dollarsign.circle", title: "Paid", value: NightText.money(night.costUSD),
                          detail: night.averageCents.map { "\(SPARCFormat.decimal($0))¢/kWh" + (night.costFinal ? "" : " · est.") } ?? "Prices not in yet")
                NightTile(symbol: "bolt", title: "Energy",
                          value: (night.energyPartial ? "≥ " : "") + NightText.kWh(night.energyKWh),
                          detail: NightText.duration(night.chargingSeconds))
                NightTile(symbol: "battery.75percent", title: "Battery",
                          value: "\(Int(night.batteryFrom.rounded()))% → \(Int(night.batteryTo.rounded()))%",
                          detail: night.target.map { "Target \(Int($0.rounded()))%" } ?? "—")
            }
            NightPriceCard(night: night, hours: night.hours(prices: prices), loading: loadingPrices)
            if let comparison { NightCostCard(comparison: comparison) }
            NightEventsCard(events: night.events)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let plugIn = night.plugIn { parts.append("Plugged in \(SPARCFormat.time(plugIn.at))") }
        parts.append(night.isCharging ? "Charging since \(SPARCFormat.time(night.start))" : "Charged \(NightText.span(night))")
        return parts.joined(separator: " · ")
    }

    private func savedDetail(_ comparison: ChargingNight.Comparison?) -> String {
        if let comparison {
            let value = comparison.percent.map { SPARCFormat.decimal(abs($0)) + ($0 < 0 ? "% more" : "% less") }
            return [value, basis.baselineTitle].compactMap { $0 }.joined(separator: " · ")
        }
        if night.isCharging { return "Still charging" }
        if basis == .hourlyAtPlugIn && night.plugIn == nil { return "Plug-in time unknown" }
        if night.costUSD == nil || night.energyKWh == nil { return "Not priced yet" }
        return "Comparison unavailable"
    }
}

private struct NightTile: View {
    let symbol: String
    let title: String
    let value: String
    let detail: String
    var tint: Color = .white
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon)
                .sparcFont(12.5, weight: .semibold).foregroundStyle(SPARCTheme.muted)
            Text(value).sparcFont(22, weight: .bold).monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).sparcFont(12).foregroundStyle(SPARCTheme.tertiary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .padding(14)
        .sparcSurface(radius: 20)
        .accessibilityElement(children: .combine)
    }
}

/// ComEd's hourly price through the night, green where SPARC charged.
private struct NightPriceCard: View {
    let night: ChargingNight
    let hours: [ChargingNight.Hour]
    let loading: Bool

    var body: some View {
        let priced = hours.contains { $0.cents != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("When it charged", systemImage: "chart.bar.xaxis").sparcFont(15, weight: .semibold)
                Spacer()
                if loading && !priced { ProgressView().controlSize(.small).tint(SPARCTheme.spark) }
            }
            Chart {
                ForEach(hours) { hour in
                    BarMark(x: .value("Hour", hour.start, unit: .hour),
                            y: .value("¢/kWh", priced ? (hour.cents ?? 0) : (hour.charging > 0.02 ? 1 : 0.05)))
                        .foregroundStyle(hour.charging > 0.02 ? SPARCTheme.spark : Color(white: 0.26))
                        .cornerRadius(2)
                }
                if let plugIn = night.plugIn?.at, night.window.contains(plugIn) {
                    RuleMark(x: .value("Plugged in", plugIn))
                        .foregroundStyle(SPARCTheme.muted)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .center, spacing: 2) {
                            Image(systemName: "powerplug").font(.system(size: 10, weight: .semibold)).foregroundStyle(SPARCTheme.muted)
                        }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 3)) { value in
                    AxisGridLine().foregroundStyle(SPARCTheme.line)
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text(NightText.date(date, "h a")) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(SPARCTheme.line)
                    AxisValueLabel { if let cents = value.as(Double.self) { Text("\(SPARCFormat.cents(cents))¢") } }
                }
            }
            .chartYAxis(priced ? .visible : .hidden)
            .environment(\.calendar, ComEdDeliveryClass.calendar)
            .environment(\.timeZone, SPARCFormat.zone)
            .frame(height: 170)
            .accessibilityLabel("Hourly price and charging hours")
            .accessibilityIdentifier("night.priceChart")
            HStack(spacing: 14) {
                legend(SPARCTheme.spark, "Charging")
                legend(Color(white: 0.26), priced ? "Not charging" : "Prices not in yet")
            }
            .sparcFont(12).foregroundStyle(SPARCTheme.muted)
        }
        .padding(16).sparcSurface(radius: 22)
    }

    private func legend(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(title)
        }
    }
}

/// Costs for the same energy under the selected plan.
private struct NightCostCard: View {
    let comparison: ChargingNight.Comparison
    var body: some View {
        let top = max(comparison.baselineUSD, comparison.systemUSD, 0.01)
        VStack(alignment: .leading, spacing: 12) {
            Label("Cost", systemImage: "dollarsign.circle").sparcFont(15, weight: .semibold)
            row(comparison.basis.baselineTitle, comparison.baselineUSD, cents: comparison.baselineCents, share: comparison.baselineUSD / top, color: Color(white: 0.4))
            row("SPARC", comparison.systemUSD, cents: comparison.energyKWh > 0 ? comparison.systemUSD / comparison.energyKWh * 100 : 0,
                share: comparison.systemUSD / top, color: SPARCTheme.spark)
        }
        .padding(16).sparcSurface(radius: 22)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("night.cost")
    }

    private func row(_ title: String, _ amount: Double, cents: Double, share: Double, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(title).sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.muted).frame(width: 74, alignment: .leading)
            GeometryReader { geometry in
                Capsule().fill(color).frame(width: max(4, geometry.size.width * min(1, max(0, share))))
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 10)
            VStack(alignment: .trailing, spacing: 0) {
                Text(SPARCFormat.money(amount)).sparcFont(15, weight: .bold).monospacedDigit()
                Text("\(SPARCFormat.decimal(cents))¢/kWh").sparcFont(11).monospacedDigit().foregroundStyle(SPARCTheme.tertiary)
            }
            .frame(width: 72, alignment: .trailing)
        }
    }
}

private struct NightEventsCard: View {
    let events: [ChargingNight.Event]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("What happened", systemImage: "clock").sparcFont(15, weight: .semibold).padding(.bottom, 6)
            ForEach(events) { event in
                HStack(alignment: .top, spacing: 12) {
                    Text(event.at.map(SPARCFormat.time) ?? "")
                        .sparcFont(12.5).monospacedDigit().foregroundStyle(SPARCTheme.tertiary)
                        .frame(width: 62, alignment: .leading).padding(.top, 2)
                    Image(systemName: event.symbol).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color(event.tone)).frame(width: 18).padding(.top, 1)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title).sparcFont(14.5, weight: .semibold)
                        if let detail = event.detail, !detail.isEmpty {
                            Text(detail).sparcFont(12.5).monospacedDigit().foregroundStyle(SPARCTheme.muted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16).sparcSurface(radius: 22)
        .accessibilityIdentifier("night.events")
    }
    private func color(_ tone: ChargingNight.Event.Tone) -> Color {
        switch tone {
        case .good: SPARCTheme.spark
        case .info: .white
        case .warn: SPARCTheme.warning
        case .muted: SPARCTheme.tertiary
        }
    }
}
