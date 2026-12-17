import SwiftUI
import UIKit

// MARK: - Shared page scaffold

/// Space the floating tab bar covers at the bottom of a tab page.
private let insightsTabBarClearance: CGFloat = 16

private enum InsightsPageGlow { case none, topLeading, topTrailing }

/// Black page with the soft corner glow from the approved designs. The glow is still.
private struct InsightsSettingsPage<Content: View>: View {
    var glow: InsightsPageGlow = .none
    var bottomInset: CGFloat = insightsTabBarClearance
    @ViewBuilder var content: Content
    @Environment(\.sparcTabBarTop) private var tabBarTop
    @State private var pageBottom: CGFloat = 0

    private var tabBarOverlap: CGFloat {
        guard let tabBarTop, pageBottom > 0 else { return 0 }
        return max(0, pageBottom - tabBarTop)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, bottomInset + tabBarOverlap)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { pageBottom = $0 }
        .background { backdrop }
    }

    @ViewBuilder private var backdrop: some View {
        switch glow {
        case .none:
            Color.black.ignoresSafeArea()
        case .topLeading:
            ZStack(alignment: .topLeading) {
                Color.black
                glowDisc(SPARCTheme.spark.opacity(0.13)).offset(x: -110, y: -150)
            }.ignoresSafeArea()
        case .topTrailing:
            ZStack(alignment: .topTrailing) {
                Color.black
                glowDisc(SPARCTheme.green.opacity(0.15)).offset(x: 130, y: -150)
            }.ignoresSafeArea()
        }
    }

    private func glowDisc(_ color: Color) -> some View {
        RadialGradient(colors: [color, .clear], center: .center, startRadius: 0, endRadius: 200)
            .frame(width: 440, height: 440)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private func insightsPageTitle(_ text: String) -> some View {
    Text(text)
        .sparcFont(30, weight: .bold).tracking(-0.9)
        .lineSpacing(0)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
}

private enum InsightsFormat {
    private static func make(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = SPARCFormat.zone
        formatter.dateFormat = pattern
        return formatter
    }
    private static let nightFormat = make("EEEEE d")
    private static let weekdayDateFormat = make("EEE, MMM d")
    private static let fullDateFormat = make("EEEE, MMM d")
    private static let monthNameFormat = make("LLLL")
    private static let monthYearFormat = make("LLLL yyyy")

    static func night(_ date: Date) -> String { nightFormat.string(from: date) }
    static func weekdayDate(_ date: Date) -> String { weekdayDateFormat.string(from: date) }
    static func fullDate(_ date: Date) -> String { fullDateFormat.string(from: date) }
    static func month(_ date: Date) -> String {
        let calendar = ScheduleEngine.chicagoCalendar
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: .now)
        return (sameYear ? monthNameFormat : monthYearFormat).string(from: date)
    }
    static func kWh(_ value: Double) -> String { SPARCFormat.decimal(value) }

    /// Share of the "charge right away" price that was saved, 0...1.
    static func savedShare(_ record: ChargingRecord) -> Double {
        let immediate = record.cost + record.savings
        guard immediate > 0 else { return 0 }
        return min(1, max(0, record.savings / immediate))
    }
    static func percentLess(_ share: Double) -> Int { Int((share * 100).rounded()) }
}

// MARK: - Insights

private enum InsightPeriod: String, CaseIterable, Identifiable {
    case week = "Week", month = "Month", year = "Year"
    var id: String { rawValue }
    var start: Date {
        let component: Calendar.Component = self == .week ? .weekOfYear : self == .month ? .month : .year
        return ScheduleEngine.chicagoCalendar.dateInterval(of: component, for: .now)?.start ?? .distantPast
    }
    var word: String {
        switch self {
        case .week: return "this week"
        case .month: return "this month"
        case .year: return "in \(ScheduleEngine.chicagoCalendar.component(.year, from: .now))"
        }
    }
}

private enum InsightMetric: String, CaseIterable, Identifiable {
    case savings = "Savings", cost = "Cost", energy = "Energy"
    var id: String { rawValue }
    var heading: String {
        switch self {
        case .savings: return "Saved"
        case .cost: return "Charging cost"
        case .energy: return "Energy at the meter"
        }
    }
    func value(of record: ChargingRecord) -> Double {
        switch self {
        case .savings: return record.savings
        case .cost: return record.cost
        case .energy: return record.energyKWh
        }
    }
    func text(_ value: Double) -> String {
        self == .energy ? "\(SPARCFormat.decimal(value)) kWh" : SPARCFormat.money(value)
    }
    func barText(_ value: Double) -> String {
        self == .energy ? SPARCFormat.decimal(value, digits: 0) : SPARCFormat.money(value)
    }
}

private struct InsightBar: Identifiable, Equatable {
    let id: Int
    let label: String
    let value: Double
}

/// Everything the Insights page shows for one period and measure.
private struct InsightData {
    let records: [ChargingRecord]
    let cost: Double
    let savings: Double
    let energy: Double
    let total: Double
    let bars: [InsightBar]

    init(all: [ChargingRecord], period: InsightPeriod, metric: InsightMetric) {
        let start = period.start
        let records = all.filter { $0.date >= start }.sorted { $0.date < $1.date }
        self.records = records
        cost = records.reduce(0) { $0 + $1.cost }
        savings = records.reduce(0) { $0 + $1.savings }
        energy = records.reduce(0) { $0 + $1.energyKWh }
        total = records.reduce(0) { $0 + metric.value(of: $1) }

        let calendar = ScheduleEngine.chicagoCalendar
        if period == .year {
            let thisMonth = calendar.component(.month, from: .now)
            var months = Array(repeating: 0.0, count: thisMonth)
            for record in records {
                let month = calendar.component(.month, from: record.date)
                if (1...thisMonth).contains(month) { months[month - 1] += metric.value(of: record) }
            }
            let letters = calendar.veryShortMonthSymbols
            bars = months.enumerated().map { index, value in
                InsightBar(id: index, label: letters.indices.contains(index) ? letters[index] : "", value: value)
            }
        } else {
            var nights: [Date: Double] = [:]
            for record in records { nights[calendar.startOfDay(for: record.date), default: 0] += metric.value(of: record) }
            bars = nights.keys.sorted().enumerated().map { index, night in
                InsightBar(id: index, label: InsightsFormat.night(night), value: nights[night] ?? 0)
            }
        }
    }
}

struct InsightsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.sparcToast) private var toast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var period: InsightPeriod = .month
    @State private var metric: InsightMetric = .savings

    var body: some View {
        if store.isDemo { demoBody } else { ControllerSavingsView() }
    }

    @ViewBuilder private var demoBody: some View {
        let data = InsightData(all: store.records, period: period, metric: metric)
        InsightsSettingsPage(glow: .topLeading) {
            insightsPageTitle("Your good-energy story.")
            SPARCSegmented(segments: InsightPeriod.allCases.map { SPARCSegment(value: $0, title: $0.rawValue) },
                           selection: $period, height: 38)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Period")
                .accessibilityIdentifier("insights.period")
                .padding(.top, 16)
            if store.records.isEmpty {
                totalSection(data, empty: true)
                metricChips
                emptyCard(symbol: "chart.xyaxis.line", title: "No data yet")
                    .padding(.top, 8)
            } else {
                totalSection(data, empty: false)
                metricChips
                if data.records.isEmpty {
                    emptyCard(symbol: "moon.stars", title: "No data \(period.word) yet")
                        .padding(.top, 8)
                } else {
                    chartCard(data)
                    perspectiveCard(data)
                }
                milestonesSection
                if !data.records.isEmpty { tiles(data) }
            }
        }
    }

    // MARK: Total and measure

    private func totalSection(_ data: InsightData, empty: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(metric.heading + " " + period.word)
                    .sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                if metric == .savings {
                    SPARCInfoButton("How savings are calculated") {
                        Text("Compared with charging right away. Taxes and fixed charges are not included.")
                    }
                }
            }
            Text(empty ? "—" : metric.text(data.total))
                .sparcFont(60, weight: .bold).tracking(-3.3).monospacedDigit()
                .foregroundStyle(metric == .savings && !empty ? SPARCTheme.spark : .white)
                .lineLimit(1).minimumScaleFactor(0.5)
                .padding(.top, 4)
            Text(empty ? "No charges yet" : "\(data.records.count) smart \(data.records.count == 1 ? "charge" : "charges")")
                .sparcFont(13.5).monospacedDigit().foregroundStyle(SPARCTheme.muted)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .padding(.top, 18)
    }

    private var metricChips: some View {
        HStack(spacing: 8) {
            ForEach(InsightMetric.allCases) { value in
                let on = value == metric
                Button {
                    withAnimation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion)) { metric = value }
                } label: {
                    Text(value.rawValue).sparcFont(13.5, weight: .semibold)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 36)
                        .foregroundStyle(on ? SPARCTheme.spark : Color(white: 0.79))
                        .background(on ? SPARCTheme.spark.opacity(0.14) : Color(white: 0.067), in: Capsule())
                        .overlay(Capsule().stroke(on ? SPARCTheme.spark.opacity(0.5) : Color(white: 0.141), lineWidth: 1))
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SPARCPressStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("insights.metric.\(value.rawValue.lowercased())")
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Measure")
        .accessibilityIdentifier("insights.metric")
        .padding(.top, 12)
    }

    // MARK: Chart

    private func chartCard(_ data: InsightData) -> some View {
        let bars = data.bars
        let count = bars.count
        let top = bars.map(\.value).max() ?? 0
        let gap: CGFloat = period == .year ? 6 : (count <= 8 ? 10 : 4)
        let labelStep = period == .year || count <= 8 ? 1 : Int((Double(count) / 5).rounded(.up))
        return VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(bars) { bar in
                    barColumn(bar, last: bar.id == count - 1, top: top,
                              showsValue: period == .year ? bar.id == count - 1 : count <= 8)
                }
            }
            .frame(height: 150)
            .animation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion), value: bars)
            HStack(spacing: gap) {
                ForEach(bars) { bar in
                    Color.clear.frame(maxWidth: .infinity).frame(height: 14)
                        .overlay {
                            if (count - 1 - bar.id) % labelStep == 0 {
                                Text(bar.label).sparcFont(11, weight: .semibold)
                                    .foregroundStyle(SPARCTheme.tertiary).fixedSize()
                            }
                        }
                }
            }
        }
        .padding(.top, 18).padding(.horizontal, 16).padding(.bottom, 14)
        .sparcSurface(radius: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.heading) \(period == .year ? "by month" : "by night")")
        .accessibilityValue(bars.filter { $0.value > 0 }.map { "\($0.label), \(metric.barText($0.value))" }.joined(separator: ". "))
        .padding(.top, 8)
    }

    private func barColumn(_ bar: InsightBar, last: Bool, top: Double, showsValue: Bool) -> some View {
        let positive = bar.value > 0
        let height: CGFloat = positive ? max(6, (bar.value / max(top, 0.0001) * 118).rounded()) : 4
        let fill: Color = !positive ? Color(white: 0.11)
            : metric == .savings ? (last ? SPARCTheme.spark : SPARCTheme.spark.opacity(0.45))
            : (last ? .white : Color(white: 0.29))
        let glow = last && positive && metric == .savings
        return VStack(spacing: 6) {
            Color.clear.frame(maxWidth: .infinity).frame(height: 14)
                .overlay {
                    if positive && showsValue {
                        Text(metric.barText(bar.value)).sparcFont(10.5, weight: .semibold).monospacedDigit()
                            .foregroundStyle(last ? .white : SPARCTheme.tertiary).fixedSize()
                    }
                }
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(fill)
                .frame(maxWidth: 80)
                .frame(height: height)
                .shadow(color: glow ? SPARCTheme.spark.opacity(0.5) : .clear, radius: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    // MARK: Perspective

    private func perspectiveCard(_ data: InsightData) -> some View {
        let immediate = data.cost + data.savings
        let fraction = immediate > 0 ? min(1, max(0, data.cost / immediate)) : 1
        let share = immediate > 0 ? max(0, data.savings / immediate) : 0
        return VStack(alignment: .leading, spacing: 0) {
            Text("A little perspective.").sparcFont(17, weight: .semibold).tracking(-0.2)
                .accessibilityAddTraits(.isHeader)
            comparisonRow("Charging right away", SPARCFormat.money(immediate), valueColor: .white)
                .padding(.top, 14)
            comparisonBar(fraction: 1, fill: AnyShapeStyle(Color(white: 0.29)), glows: false)
            comparisonRow("With SPARC", SPARCFormat.money(data.cost), valueColor: SPARCTheme.spark)
                .padding(.top, 14)
            comparisonBar(fraction: fraction, fill: AnyShapeStyle(SPARCTheme.fillGradient), glows: true)
            keptLine(data.savings, share: share)
                .padding(.top, 16)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 26)
        .padding(.top, 12)
    }

    private func comparisonRow(_ title: String, _ value: String, valueColor: Color) -> some View {
        HStack {
            Text(title).foregroundStyle(SPARCTheme.muted)
            Spacer(minLength: 8)
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(valueColor)
        }
        .sparcFont(13)
        .accessibilityElement(children: .combine)
    }

    private func comparisonBar(fraction: Double, fill: AnyShapeStyle, glows: Bool) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.086))
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill)
                    .frame(width: max(0, proxy.size.width * fraction))
                    .shadow(color: glows ? SPARCTheme.spark.opacity(0.45) : .clear, radius: 6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .frame(height: 12)
        .animation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion), value: fraction)
        .padding(.top, 7)
        .accessibilityHidden(true)
    }

    private func keptLine(_ savings: Double, share: Double) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "leaf").font(.system(size: 18, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark).accessibilityHidden(true)
            Group {
                if savings > 0 {
                    Text("You saved \(SPARCFormat.money(savings)) · ")
                        + Text("\(InsightsFormat.percentLess(share))% less").foregroundColor(SPARCTheme.spark)
                } else {
                    Text("About the same as charging right away.")
                }
            }
            .sparcFont(14, weight: .semibold).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SPARCTheme.spark.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SPARCTheme.spark.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Milestones

    private var milestonesSection: some View {
        let items = store.milestones
        let unlocked = items.filter(\.unlocked).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Milestones").sparcFont(17, weight: .semibold).tracking(-0.2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text("\(unlocked) of \(items.count) unlocked").sparcFont(12.5).foregroundStyle(SPARCTheme.tertiary)
            }
            .padding(.horizontal, 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(items) { milestoneTile($0) }
            }
        }
        .padding(.top, 12)
    }

    private func milestoneTile(_ item: SPARCMilestone) -> some View {
        let done = item.unlocked
        return Button {
            toast(done ? "\(item.title) · unlocked \(item.detail)" : "\(item.title) · \(item.detail)")
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(done ? SPARCTheme.spark : Color(white: 0.078))
                    Image(systemName: item.symbol).font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(done ? SPARCTheme.onSpark : SPARCTheme.tertiary)
                    if !done {
                        Circle().stroke(Color(white: 0.165), lineWidth: 3).frame(width: 45, height: 45)
                        Circle().trim(from: 0, to: item.progress)
                            .stroke(SPARCTheme.spark, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 45, height: 45)
                    }
                }
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
                Text(item.title).sparcFont(12.5, weight: .semibold)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text(item.detail).sparcFont(11).monospacedDigit()
                    .foregroundStyle(done ? SPARCTheme.mint : SPARCTheme.muted)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sparcSurface(radius: 22, tinted: done)
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityLabel(done ? "\(item.title), unlocked \(item.detail)" : "\(item.title), \(item.detail)")
        .accessibilityIdentifier("insights.milestone.\(item.id)")
    }

    // MARK: Tiles

    private func tiles(_ data: InsightData) -> some View {
        HStack(spacing: 10) {
            tile("Effective rate", data.energy > 0 ? SPARCFormat.decimal(data.cost / data.energy * 100) : "—", unit: "¢/kWh")
            tile("Energy", SPARCFormat.decimal(data.energy), unit: "kWh")
        }
        .padding(.top, 12)
    }

    private func tile(_ title: String, _ value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).sparcFont(12, weight: .semibold).foregroundStyle(SPARCTheme.muted)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(value).sparcFont(24, weight: .bold).tracking(-0.7).monospacedDigit()
                Text(" \(unit)").sparcFont(13).foregroundStyle(SPARCTheme.muted)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
        .accessibilityElement(children: .combine)
    }

    private func emptyCard(symbol: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 28, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark).accessibilityHidden(true)
            Text(title).sparcFont(20, weight: .semibold).tracking(-0.3)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 26)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Records

private struct RecordMonth: Identifiable {
    let key: DateComponents
    let title: String
    var items: [(index: Int, record: ChargingRecord)]
    var id: String { "\(key.year ?? 0)-\(key.month ?? 0)" }
}

struct RecordsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedRecord: ChargingRecord?

    private var records: [ChargingRecord] { store.records.sorted { $0.date > $1.date } }

    private var months: [RecordMonth] {
        let calendar = ScheduleEngine.chicagoCalendar
        var result: [RecordMonth] = []
        for (index, record) in records.enumerated() {
            let key = calendar.dateComponents([.year, .month], from: record.date)
            if let last = result.last, last.key == key {
                result[result.count - 1].items.append((index, record))
            } else {
                result.append(RecordMonth(key: key, title: InsightsFormat.month(record.date), items: [(index, record)]))
            }
        }
        return result
    }

    var body: some View {
        Group {
            if store.isDemo { demoBody } else { ControllerRecordsView() }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var demoBody: some View {
        let list = records
        InsightsSettingsPage(glow: .topTrailing) {
            insightsPageTitle("Every charge,\naccounted for.")
            if list.isEmpty {
                emptyCard.padding(.top, 16)
            } else {
                totals(list).padding(.top, 16)
                if list.count > 1, let best = list.max(by: { $0.savings < $1.savings }) { bestNight(best).padding(.top, 12) }
                ForEach(months) { month in
                    Text(month.title).sparcFont(17, weight: .semibold).tracking(-0.2)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 20).padding(.horizontal, 2)
                    monthCard(month).padding(.top, 10)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedRecord) { record in
            SessionDetailView(record: record)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(38)
                .presentationBackground(Color(white: 0.071))
                .preferredColorScheme(.dark)
        }
    }

    private func totals(_ list: [ChargingRecord]) -> some View {
        HStack(spacing: 8) {
            SPARCStatTile(title: "Energy", value: SPARCFormat.decimal(list.reduce(0) { $0 + $1.energyKWh }), unit: "kWh")
            SPARCStatTile(title: "Cost", value: SPARCFormat.money(list.reduce(0) { $0 + $1.cost }))
            SPARCStatTile(title: "Saved", value: SPARCFormat.money(list.reduce(0) { $0 + $1.savings }), tinted: true)
        }
    }

    private func bestNight(_ record: ChargingRecord) -> some View {
        let less = InsightsFormat.percentLess(InsightsFormat.savedShare(record))
        let gradient = LinearGradient(stops: [
            .init(color: Color(red: 0x13 / 255, green: 0x26 / 255, blue: 0x1C / 255), location: 0),
            .init(color: Color(red: 0x0A / 255, green: 0x12 / 255, blue: 0x0E / 255), location: 0.6),
            .init(color: Color(red: 0x06 / 255, green: 0x08 / 255, blue: 0x07 / 255), location: 1)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
        return Button { selectedRecord = record } label: {
            HStack(spacing: 14) {
                Image(systemName: "trophy").font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(SPARCTheme.onSpark)
                    .frame(width: 48, height: 48)
                    .background(SPARCTheme.spark, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Best night yet").sparcFont(12, weight: .semibold).tracking(0.7)
                        .textCase(.uppercase).foregroundStyle(SPARCTheme.mint)
                    Text(InsightsFormat.weekdayDate(record.date)).sparcFont(17, weight: .bold).tracking(-0.2)
                        .foregroundStyle(.white)
                    Text("\(SPARCFormat.money(record.savings)) saved · \(less)% less")
                        .sparcFont(13).monospacedDigit()
                        .foregroundStyle(Color(red: 0xC9 / 255, green: 0xF2 / 255, blue: 0xDC / 255))
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(gradient, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(SPARCTheme.spark.opacity(0.32), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "sparkle").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(SPARCTheme.spark).padding(.top, 14).padding(.trailing, 22)
                    Image(systemName: "sparkle").font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(red: 0xBD / 255, green: 0xF5 / 255, blue: 0xD7 / 255))
                        .padding(.top, 34).padding(.trailing, 46)
                }
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityLabel("Best night yet, \(InsightsFormat.weekdayDate(record.date)), \(SPARCFormat.money(record.savings)) saved, \(less) percent less")
        .accessibilityIdentifier("records.bestNight")
    }

    private func monthCard(_ month: RecordMonth) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(month.items.enumerated()), id: \.element.record.id) { position, item in
                if position > 0 { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }
                row(item.record, index: item.index)
            }
        }
        .sparcSurface(radius: 24)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func row(_ record: ChargingRecord, index: Int) -> some View {
        let share = InsightsFormat.savedShare(record)
        return Button { selectedRecord = record } label: {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "moon").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SPARCTheme.spark)
                        .frame(width: 38, height: 38)
                        .background(SPARCTheme.control, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(InsightsFormat.weekdayDate(record.date)).sparcFont(15, weight: .semibold)
                        Text("\(InsightsFormat.kWh(record.energyKWh)) kWh").sparcFont(12).monospacedDigit()
                            .foregroundStyle(SPARCTheme.muted)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(SPARCFormat.money(record.cost)).sparcFont(15, weight: .semibold).monospacedDigit()
                        Text("\(SPARCFormat.money(record.savings)) saved")
                            .sparcFont(11.5, weight: .bold).monospacedDigit()
                            .foregroundStyle(SPARCTheme.spark)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(SPARCTheme.spark.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(white: 0.43)).accessibilityHidden(true)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(white: 0.106))
                        Capsule().fill(SPARCTheme.fillGradient).frame(width: proxy.size.width * share)
                    }
                }
                .frame(height: 4)
                .padding(.top, 12).padding(.leading, 50)
                .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityLabel("\(InsightsFormat.weekdayDate(record.date)), \(InsightsFormat.kWh(record.energyKWh)) kilowatt hours, cost \(SPARCFormat.money(record.cost)), saved \(SPARCFormat.money(record.savings))")
        .accessibilityIdentifier("records.session.\(index)")
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 28, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark).accessibilityHidden(true)
            Text("Good things take a first charge.").sparcFont(20, weight: .semibold).tracking(-0.3)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 26)
        .accessibilityElement(children: .combine)
    }
}

/// The charge detail, shown as a native bottom sheet.
private struct SessionDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let record: ChargingRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(InsightsFormat.fullDate(record.date))
                    .sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                    .accessibilityAddTraits(.isHeader)
                Text(SPARCFormat.money(record.savings))
                    .sparcFont(58, weight: .bold).tracking(-3.2).monospacedDigit()
                    .foregroundStyle(SPARCTheme.spark)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.top, 6)
                    .accessibilityLabel("\(SPARCFormat.money(record.savings)) saved on this charge")
                Text("saved on this charge").sparcFont(14).foregroundStyle(SPARCTheme.muted)
                    .padding(.top, 6)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    detailRow("Energy at the meter", "\(InsightsFormat.kWh(record.energyKWh)) kWh", divider: true)
                    detailRow("Charging cost", SPARCFormat.money(record.cost), divider: true)
                    detailRow("Charging right away", SPARCFormat.money(record.cost + record.savings), divider: false)
                }
                .background(Color(white: 0.039), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(white: 0.137), lineWidth: 1))
                .padding(.top, 18)
                SPARCActionButton(title: "Done", kind: .secondary, height: 52) { dismiss() }
                    .accessibilityIdentifier("records.sessionDone")
                    .padding(.top, 16)
            }
            .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 20)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("records.sessionDetail")
    }

    private func detailRow(_ title: String, _ value: String, divider: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(SPARCTheme.muted)
            Spacer(minLength: 8)
            Text(value).fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .sparcFont(14)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Color(white: 0.118)).frame(height: 1) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Settings

private struct BluetoothRune: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + y / 24 * rect.height)
        }
        var path = Path()
        path.move(to: point(7, 7))
        path.addLine(to: point(17, 17))
        path.addLine(to: point(12, 21))
        path.addLine(to: point(12, 3))
        path.addLine(to: point(17, 7))
        path.addLine(to: point(7, 17))
        return path
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var updates: SoftwareUpdates
    @AppStorage("sparc.settings.showsDeveloper.v1") private var showsDeveloper = false
    @State private var versionTaps = 0
    @AppStorage(SavingsComparison.storageKey) private var savingsComparison: SavingsComparison = .fixedPlan
    @EnvironmentObject private var provisioning: ProvisioningManager
    @Environment(\.sparcToast) private var toast
    @State private var showNewBox = false

    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            insightsPageTitle("Settings")
            if let message = store.errorMessage { errorNotice(message).padding(.top, 14) }
            profileRow.padding(.top, 18)
            vehicleCard.padding(.top, 12)
            sectionLabel("Connection")
            connectionRow
            sectionLabel("Your car")
            chargingConnectionsCard
            sectionLabel("Charging")
            chargingCard
            sectionLabel("Privacy")
            privacyCard
            // Demo and test controls stay out of an owner's way: tap the version five times to show them.
            if showsDeveloper || store.isDemo { developerSection }
            footer.padding(.top, 28)
        }
        .navigationBarTitleDisplayMode(.inline)
        .newBoxSetup(isPresented: $showNewBox, store: store, manager: provisioning)
        .task(id: store.activeCarProfileID) {
            if store.activeConnectionMode == .tesla, store.chargingHabits == nil || store.chargingHabitsMessage != nil {
                await store.refreshChargingHabits()
            }
        }
        .task(id: store.isControllerConnected) { if store.isControllerConnected { await updates.refreshIfNeeded() } }
    }

    // MARK: Pieces

    private func sectionLabel(_ title: String, tag: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title)
            if let tag {
                Text(tag).font(.system(size: 10.5, weight: .semibold)).tracking(0.6)
                    .foregroundStyle(SPARCTheme.spark)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(SPARCTheme.spark.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .sparcFont(12, weight: .semibold).tracking(1)
        .textCase(.uppercase)
        .foregroundStyle(SPARCTheme.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22).padding(.bottom, 8).padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func errorNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(SPARCTheme.danger).accessibilityHidden(true)
            Text(message).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SPARCTheme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SPARCTheme.danger.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Profile

    /// Like the Apple Account row in iPhone Settings: the SPARC box's name, which the box keeps.
    private var profileRow: some View {
        NavigationLink { ProfileSettingsView() } label: {
            HStack(spacing: 14) {
                BoxAvatar(name: store.boxName, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.boxName).sparcFont(18, weight: .bold).tracking(-0.2)
                    if let update = updates.status, update.needsAttention {
                        Text(SoftwareUpdateWording.title(update)).sparcFont(12.5, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                    } else {
                        Text("Name · Disconnect · Reset").sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(white: 0.43)).accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .sparcSurface(radius: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityLabel("\(store.boxName), profile")
        .accessibilityValue(updates.status.flatMap { $0.needsAttention ? SoftwareUpdateWording.title($0) : nil } ?? "")
        .accessibilityIdentifier("settings.profile")
    }

    // MARK: Vehicle

    /// Plugged in or not, only when the app is really reading the vehicle.
    private var plugState: (title: String, live: Bool)? {
        guard store.showsTelemetry else { return nil }
        switch store.snapshot.state {
        case .unplugged: return ("Unplugged", false)
        case .offline: return nil
        case .waiting, .charging, .paused, .complete: return ("Plugged in", true)
        }
    }

    private var vehicleCard: some View {
        let plug = plugState
        let name = store.displayVehicleName
        return HStack(spacing: 6) {
            ControllerVehicleView(charging: false)
                .frame(width: 138, height: 92)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).sparcFont(18, weight: .bold).tracking(-0.2)
                if let plug {
                    HStack(spacing: 6) {
                        Image(systemName: plug.live ? "powerplug" : "powerplug.portrait")
                            .font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                        Text(plug.title).sparcFont(12, weight: .bold)
                    }
                    .foregroundStyle(plug.live ? SPARCTheme.spark : Color(white: 0.82))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(plug.live ? SPARCTheme.spark.opacity(0.12) : Color.white.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 8)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4).padding(.trailing, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(stops: [
            .init(color: Color(white: 0.09), location: 0),
            .init(color: Color(white: 0.031), location: 0.6),
            .init(color: .black, location: 1)
        ], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color(white: 0.15), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), charges at home\(plug.map { ", " + $0.title.lowercased() } ?? "")")
    }

    // MARK: Connection

    private enum ControllerLinkState {
        case notPaired
        case connected(viaBluetooth: Bool)
        case offline
        case reconnecting(viaBluetooth: Bool)
        case standby
    }

    private var link: ControllerLinkState {
        guard let controller = provisioning.savedController else { return .notPaired }
        if store.isDemo { return .standby }
        if store.isReconnecting { return .reconnecting(viaBluetooth: controller.bluetoothPeripheralID != nil) }
        let reachable = store.snapshot.state != .offline && (store.hasLiveTelemetry || store.isControllerTest)
        return reachable ? .connected(viaBluetooth: controller.bluetoothPeripheralID != nil) : .offline
    }

    /// "SPARC-XXXX · " for the saved Pi, so two controllers with the same device name are told apart.
    private var controllerLabel: String {
        guard !store.isDemo, let name = provisioning.savedController?.bluetoothName else { return "" }
        return name + " · "
    }

    @ViewBuilder private var connectionRow: some View {
        switch link {
        case .notPaired:
            Button { showNewBox = true } label: {
                connectionLabel(title: "Connect your SPARC box",
                                subtitle: "Not set up",
                                subtitleColor: SPARCTheme.muted, dot: nil, bluetooth: true)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.connectController")
        case .connected(let viaBluetooth):
            NavigationLink { ConnectionView() } label: {
                connectionLabel(title: store.boxName,
                                subtitle: "\(controllerLabel)Connected",
                                subtitleColor: SPARCTheme.mint, dot: SPARCTheme.spark, bluetooth: viaBluetooth)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.connection")
        case .reconnecting(let viaBluetooth):
            NavigationLink { ConnectionView() } label: {
                connectionLabel(title: store.boxName,
                                subtitle: "\(controllerLabel)Connecting…",
                                subtitleColor: SPARCTheme.mint, dot: SPARCTheme.mint, bluetooth: viaBluetooth)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.connection")
        case .offline:
            NavigationLink { ConnectionView() } label: {
                connectionLabel(title: store.boxName,
                                subtitle: "\(controllerLabel)Not connected",
                                subtitleColor: SPARCTheme.warning, dot: SPARCTheme.warning, bluetooth: true)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.connection")
        case .standby:
            NavigationLink { ConnectionView() } label: {
                connectionLabel(title: store.boxName,
                                subtitle: "\(controllerLabel)Not in use",
                                subtitleColor: SPARCTheme.muted, dot: Color(white: 0.6), bluetooth: true)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.connection")
        }
    }

    private func connectionLabel(title: String, subtitle: String, subtitleColor: Color, dot: Color?, bluetooth: Bool) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(dot == nil ? Color(white: 0.086) : SPARCTheme.spark.opacity(0.12))
                if bluetooth {
                    BluetoothRune()
                        .stroke(SPARCTheme.spark, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: "wifi").font(.system(size: 16, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
                }
            }
            .frame(width: 36, height: 36)
            .overlay(alignment: .topTrailing) {
                if let dot {
                    Circle().fill(dot).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(SPARCTheme.card, lineWidth: 2).frame(width: 12, height: 12))
                        .offset(x: 3, y: -3)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).sparcFont(15, weight: .semibold)
                Text(subtitle).sparcFont(12.5).foregroundStyle(subtitleColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(white: 0.43)).accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .sparcSurface(radius: 22)
        .contentShape(Rectangle())
    }

    // MARK: Charging and privacy

    private var scheduleSubtitle: String {
        if store.sleepCalendarStatus?.enabled == true {
            return store.sleepCalendarStatus?.nextWake.map { "Calendar · wake at " + SPARCFormat.time($0) } ?? "Calendar · waiting for a sleep event"
        }
        if let campaign = store.activeCampaign {
            return "\(campaign.nights) nights · \(campaign.targetBatteryPercent)% by \(SPARCFormat.time(SPARCFormat.clockDate(campaign.departureMinutes)))\(campaign.enabled ? "" : " · paused")"
        }
        let weekly = store.weekly
        guard weekly.enabled, !weekly.days.isEmpty else { return "Weekly routine is off" }
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let days: String
        switch weekly.days {
        case [1, 2, 3, 4, 5]: days = "Weekdays"
        case [6, 7]: days = "Weekends"
        case Set(1...7): days = "Every day"
        default: days = weekly.days.sorted().compactMap { names.indices.contains($0 - 1) ? names[$0 - 1] : nil }.joined(separator: ", ")
        }
        return "\(days) · \(weekly.targetPercent)% by \(SPARCFormat.time(SPARCFormat.clockDate(weekly.departureMinutes)))"
    }

    private var historySubtitle: String {
        if store.profileConnectionMode == .tesla {
            guard let history = store.selectedTeslaHistory else { return "No Tesla charges yet" }
            return history.sessions.isEmpty ? "No Tesla charges yet" : "\(history.sessions.count) charges\(store.teslaHistoryIsStale ? " · offline" : "")"
        }
        if store.combinedSavings != nil { return "Past 15 days" }
        if !store.isDemo {
            return store.historySessions.isEmpty ? "No sessions yet" : "\(store.historySessions.count) sessions\(store.historyIsStale ? " · offline" : "")"
        }
        let calendar = ScheduleEngine.chicagoCalendar
        let interval = calendar.dateInterval(of: .month, for: .now)
        let thisMonth = store.records.filter { interval?.contains($0.date) == true }.count
        func charges(_ count: Int) -> String { "\(count) \(count == 1 ? "charge" : "charges")" }
        if thisMonth > 0 { return "\(charges(thisMonth)) this month" }
        if !store.records.isEmpty { return "\(charges(store.records.count))" }
        return "No charges yet"
    }

    /// The smart plug is offered as soon as a controller answers, so an owner can add one. The demo car
    /// stays out of the way unless it is the chosen car or developer settings are shown.
    private var showsSmartPlug: Bool {
        showsDeveloper || store.isDemo || store.connections != nil
    }
    private var smartPlugSubtitle: String {
        let address = store.connections?.smartPlug.address ?? ""
        return address.isEmpty ? "Not set up" : address
    }
    private var showsVirtualCar: Bool {
        showsDeveloper || store.isDemo || store.selectedCarProfile == "virtual"
    }

    private var chargingConnectionsCard: some View {
        VStack(spacing: 0) {
            NavigationLink { TeslaCarSettingsView() } label: {
                menuRow(symbol: "bolt.car", title: "Tesla", subtitle: teslaSubtitle)
            }.buttonStyle(SPARCPressStyle()).accessibilityIdentifier("settings.teslaCar")
            if showsVirtualCar {
                divider
                NavigationLink { VirtualCarSettingsView() } label: {
                    menuRow(symbol: "car.side", title: "Virtual Car", subtitle: store.connections.map { $0.virtual.model.title } ?? "Model, battery, plug")
                }.buttonStyle(SPARCPressStyle()).accessibilityIdentifier("settings.virtualCar")
            }
            if showsSmartPlug {
                divider
                NavigationLink { SmartPlugSettingsView() } label: {
                    menuRow(symbol: "powerplug", title: "Smart Plug", subtitle: smartPlugSubtitle)
                }.buttonStyle(SPARCPressStyle()).accessibilityIdentifier("settings.smartPlug")
            }
            if store.connections != nil, store.connectionsIsStale {
                divider
                Text("Last saved · connect to edit")
                    .sparcFont(12).foregroundStyle(SPARCTheme.warning)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }.sparcSurface(radius: 22).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var teslaSubtitle: String {
        guard let tesla = store.connections?.tesla else { return "Connect your Tesla" }
        let accounts = store.teslaAccounts
        guard tesla.authorized else { return accounts.isEmpty ? "Connect your Tesla" : "Sign in to Tesla again" }
        if accounts.count > 1 {
            let cars = tesla.vehicles?.count ?? 0
            return "\(accounts.count) accounts · \(cars) car\(cars == 1 ? "" : "s")"
        }
        if let name = tesla.vehicleName, !name.isEmpty { return "Connected · \(name)" }
        return "Connected · pick your car"
    }

    private var chargingCard: some View {
        VStack(spacing: 0) {
            Group {
            if store.teslaChargesManually {
                NavigationLink { ChargingView() } label: {
                    menuRow(symbol: "bolt.car", title: "Tesla charging", subtitle: store.chargingCarName)
                }
            } else {
                NavigationLink { CurrentScheduleView() } label: {
                    menuRow(symbol: "calendar", title: "Charging schedule", subtitle: scheduleSubtitle)
                }
            }
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.schedule")
            divider
            if !store.teslaChargesManually {
                NavigationLink { AppleSleepCalendarView() } label: {
                    menuRow(symbol: "moon.zzz", title: "Sleep calendar event", subtitle: "Use a Calendar event")
                }
                .buttonStyle(SPARCPressStyle())
                divider
            }
            NavigationLink { RecordsView() } label: {
                menuRow(symbol: "clock", title: "History", subtitle: historySubtitle)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.history")
            divider
            NavigationLink { SavingsComparisonView() } label: {
                menuRow(symbol: "chart.bar.xaxis", title: "Savings comparison", subtitle: savingsComparison.settingsSubtitle)
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.savingsComparison")
            if store.supportsChargingInsights {
                divider
                NavigationLink { PersonalChargingView() } label: {
                    menuRow(symbol: "bell", title: "Charging insights", subtitle: "Personalized advice and notifications")
                }
                .buttonStyle(SPARCPressStyle())
                .accessibilityIdentifier("settings.chargingInsights")
            }
        }
        .sparcSurface(radius: 22)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var privacyCard: some View {
        VStack(spacing: 0) {
            NavigationLink { PrivacyInformationView() } label: {
                menuRow(symbol: "shield", title: "Privacy & permissions", subtitle: "Local by design")
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.privacy")
            divider
            Button { openSystemSettings() } label: {
                menuRow(symbol: "iphone", title: "iPhone permissions", subtitle: "Bluetooth and local network", trailing: "arrow.up.right")
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.permissions")
        }
        .sparcSurface(radius: 22)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var divider: some View { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }

    private func menuRow(symbol: String, title: String, subtitle: String, trailing: String = "chevron.right") -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark)
                .frame(width: 36, height: 36)
                .background(Color(white: 0.086), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).sparcFont(15, weight: .semibold)
                if !subtitle.isEmpty {
                    Text(subtitle).sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: trailing).font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(white: 0.43)).accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: Developer

    private var developerSection: some View {
        VStack(spacing: 0) {
            sectionLabel("Developer")
            NavigationLink { VirtualCarSettingsView(preserveConnectionMode: true) } label: {
                menuRow(symbol: "slider.horizontal.3", title: "Developer settings", subtitle: "Virtual car and plug")
            }
            .buttonStyle(SPARCPressStyle())
            .accessibilityIdentifier("settings.developer")
            .sparcSurface(radius: 22)
        }
    }

    // MARK: Footer

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(version) (\(build))"
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Text("SPARC").sparcFont(15, weight: .bold).tracking(0.3)
            Text(versionText).sparcFont(13).foregroundStyle(SPARCTheme.tertiary)
                .padding(.horizontal, 16).frame(minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    versionTaps += 1
                    guard versionTaps >= 5 else { return }
                    versionTaps = 0
                    showsDeveloper.toggle()
                    toast(showsDeveloper ? "Developer settings shown" : "Developer settings hidden")
                }
            .accessibilityLabel(versionText.replacingOccurrences(of: " (", with: ", build ").replacingOccurrences(of: ")", with: ""))
            .accessibilityIdentifier("settings.version")
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }


}

private struct ConnectionSetupContext: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.connectionsIsStale {
                Label("Last saved · connect to edit", systemImage: "wifi.slash")
                    .sparcFont(13).foregroundStyle(SPARCTheme.warning)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 16)
    }
}

private struct ConnectionSetupError: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        if let error = store.errorMessage {
            Text(error).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
        }
    }
}

private struct VirtualCarSettingsView: View {
    @EnvironmentObject private var store: AppStore
    var preserveConnectionMode = false
    @State private var model: VirtualVehicleModel = .cybertruck
    @State private var batteryPercent: Double?
    @State private var batteryEdited = false
    @State private var plugEdited = false
    @State private var pluggedIn = false
    @State private var original: ControllerConnections.Virtual?
    @State private var edited = false
    @State private var newerData = false
    @State private var saving = false
    @State private var saved = false
    private var battery: Binding<Double> {
        Binding(get: { batteryPercent ?? 0 }, set: { batteryPercent = $0; batteryEdited = true; edited = true; saved = false })
    }
    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            insightsPageTitle("Virtual Car")
            if let current = store.connections?.virtual {
                Text("\(store.connectionsIsStale ? "Last recorded" : "SPARC box now"): \(current.model.title), \(SPARCFormat.decimal(current.batteryPercent))% · \(current.pluggedIn ? "plugged in" : "unplugged")")
                    .sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.spark).padding(.top, 16)
                VStack(alignment: .leading, spacing: 20) {
                    Picker("Vehicle model", selection: Binding(get: { model }, set: { model = $0; edited = true; saved = false })) {
                        ForEach(VirtualVehicleModel.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("virtual.model")
                    if batteryPercent != nil {
                        HStack {
                            Text("Current battery")
                            Spacer(minLength: 12)
                            TextField("Percentage", value: battery, format: .number.precision(.fractionLength(0...2)))
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 85)
                                .accessibilityIdentifier("virtual.batteryPercent")
                            Text("%")
                        }
                        Slider(value: battery, in: 0...100, step: 0.1).tint(SPARCTheme.spark)
                            .accessibilityLabel("Virtual battery percentage")
                        Toggle("Plugged in", isOn: Binding(get: { pluggedIn }, set: { pluggedIn = $0; plugEdited = true; edited = true; saved = false }))
                            .tint(SPARCTheme.spark).accessibilityIdentifier("virtual.pluggedIn")
                    }
                    if newerData {
                        Text("Car state changed. Your edits are kept.").foregroundStyle(SPARCTheme.warning)
                        Button("Reload current car state") { load() }.foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
                    }
                    SPARCActionButton(title: saved ? "Virtual setup saved" : "Save virtual setup", symbol: "checkmark", kind: .primary, height: 52, busy: store.busy) {
                        guard let settings = store.connections else { return }
                        let update = ConnectionSettingsUpdate(mode: preserveConnectionMode ? settings.mode : .virtual,
                            virtual: .init(model: model, batteryPercent: batteryEdited ? batteryPercent : nil, pluggedIn: plugEdited ? pluggedIn : nil), expectedRevision: settings.revision)
                        saving = true
                        Task {
                            await store.saveConnectionSettings(update)
                            saving = false; saved = store.errorMessage == nil
                            if saved { load() }
                        }
                    }.accessibilityIdentifier("virtual.save")
                }.sparcFont(14).padding(16).sparcSurface(radius: 22).padding(.top, 16)
                    .disabled(store.busy || store.connectionsIsStale)
            } else {
                Text("Connect to your SPARC box to edit.")
                    .sparcFont(14).foregroundStyle(SPARCTheme.muted).padding(.top, 16)
            }
            ConnectionSetupError()
        }.navigationBarTitleDisplayMode(.inline)
        .onAppear { if original == nil { load() } }
        .onChange(of: store.connections?.virtual) { _, value in
            guard !saving else { return }
            if !edited { load() } else if value != original { newerData = true }
        }
        .task { await store.refresh() }
    }
    private func load() {
        guard let state = store.connections?.virtual else { return }
        original = state; model = state.model; batteryPercent = state.batteryPercent; pluggedIn = state.pluggedIn
        edited = false; newerData = false; batteryEdited = false; plugEdited = false
    }
}

struct SmartPlugSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager
    @State private var address = ""
    @State private var password = ""
    @State private var vehicleSource: VehicleDataSource = .virtual
    @State private var originalAddress: String?
    @State private var originalSource: VehicleDataSource?
    @State private var edited = false
    @State private var newerData = false
    @State private var saving = false
    /// What the last Find plugs saw; nil until the owner looks.
    @State private var found: [FoundSmartPlug]?
    /// A found plug that has a password: the owner types it, then saves.
    @State private var needsPassword = false
    @FocusState private var passwordFocused: Bool
    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            HStack(spacing: 0) {
                insightsPageTitle("Smart Plug")
                SPARCInfoButton("About the smart plug") {
                    Text("Shelly Plug US Gen4. Enter its local IP address or .local name. Saving checks the plug without switching its outlet.")
                    Text("Follow virtual car switches the real outlet on while the virtual car charges and off when it stops.")
                    Text("If enabled, enter the plug’s local password to verify it.")
                }
                Spacer(minLength: 0)
            }
            ConnectionSetupContext()
            findCard
            VStack(alignment: .leading, spacing: 18) {
                TextField("Local IP address or .local name", text: Binding(get: { address }, set: { address = $0; edited = true }))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .sparcFieldBox()
                    .accessibilityIdentifier("smartPlug.address")
                SecureField("Local plug password (if enabled)", text: $password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                    .focused($passwordFocused)
                    .sparcFieldBox()
                    .accessibilityIdentifier("smartPlug.password")
                if needsPassword {
                    Text("This plug has a password. Enter it, then tap Save and check plug.")
                        .foregroundStyle(SPARCTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
                Picker("Vehicle data", selection: Binding(get: { vehicleSource }, set: { vehicleSource = $0; edited = true })) {
                    ForEach(VehicleDataSource.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("smartPlug.vehicleSource")
                if vehicleSource == .virtual {
                    NavigationLink("Edit virtual car") { VirtualCarSettingsView(preserveConnectionMode: true) }
                        .foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
                } else if store.connections?.tesla.authorized != true {
                    Text("Connect Tesla first (Settings › Tesla).").foregroundStyle(SPARCTheme.warning)
                }
                if newerData {
                    Text("Plug changed on your SPARC box. Your edits are kept.").foregroundStyle(SPARCTheme.warning)
                    Button("Reload current plug settings") { load() }.foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
                }
                SPARCActionButton(title: "Save and check plug", symbol: "powerplug", kind: .primary, height: 52, busy: store.busy) {
                    saveAndCheck()
                }.accessibilityIdentifier("smartPlug.connect")
            }.sparcFont(14).padding(16).sparcSurface(radius: 22).padding(.top, 16)
                .disabled(store.busy || store.connectionsIsStale)
            if let plug = store.connections?.smartPlug {
                VStack(alignment: .leading, spacing: 10) {
                    Label(plug.verified == true ? "Connected" : plug.status.replacingOccurrences(of: "_", with: " ").capitalized,
                          systemImage: plug.verified == true ? "checkmark.circle.fill" : "powerplug")
                        .sparcFont(15, weight: .semibold)
                        .foregroundStyle(plug.verified == true ? SPARCTheme.spark : SPARCTheme.muted)
                    HStack {
                        Text(plug.switchOn.map { $0 ? "Outlet on" : "Outlet off" } ?? "Outlet unavailable")
                        Spacer()
                        if let watts = plug.powerW { Text("\(SPARCFormat.decimal(watts)) W").monospacedDigit() }
                    }
                    if let date = plug.lastCheckedAt { Text("Checked \(SPARCFormat.ago(date).lowercased())").foregroundStyle(SPARCTheme.muted) }
                    if let error = plug.error { Text(error).foregroundStyle(SPARCTheme.dangerText).fixedSize(horizontal: false, vertical: true) }
                    if plug.verified == true, plug.followVirtual != nil, store.profileConnectionMode == .virtual, let settings = store.connections, let plugAddress = plug.address {
                        Toggle(isOn: Binding(get: { plug.followVirtual == true }, set: { value in
                            Task {
                                await store.saveConnectionSettings(ConnectionSettingsUpdate(mode: settings.mode,
                                    smartPlug: .init(address: plugAddress, vehicleSource: .virtual, followVirtual: value), expectedRevision: settings.revision))
                            }
                        })) {
                            Text("Follow virtual car")
                        }.tint(SPARCTheme.spark).frame(minHeight: 44)
                            .disabled(store.busy || store.connectionsIsStale)
                            .accessibilityIdentifier("smartPlug.followVirtual")
                    }
                    if plug.verified == true, plug.followVirtual == nil, store.profileConnectionMode == .virtual {
                        Text("Update your SPARC box to enable virtual-car following.").foregroundStyle(SPARCTheme.warning)
                    }
                    if plug.verified == true, store.profileConnectionMode == .virtual, plug.followVirtual == true {
                        Text("Following the virtual car").foregroundStyle(SPARCTheme.muted)
                    } else if plug.verified == true {
                        // Only a checked plug offers outlet controls, and they dim while they can't be used.
                        let unavailable = store.busy || store.connectionsIsStale
                        HStack {
                            Button("Turn outlet on") { Task { await store.setSmartPlugPower(on: true) } }
                            Spacer()
                            Button("Turn outlet off") { Task { await store.setSmartPlugPower(on: false) } }
                        }.foregroundStyle(SPARCTheme.spark).opacity(unavailable ? 0.4 : 1).frame(minHeight: 44)
                            .disabled(unavailable)
                    }
                }.sparcFont(13).frame(maxWidth: .infinity, alignment: .leading).padding(16).sparcSurface(radius: 22).padding(.top, 16)
            }
            ConnectionSetupError()
        }.navigationBarTitleDisplayMode(.inline)
        .onAppear { if originalSource == nil { load() } }
        .onChange(of: store.connections?.smartPlug) { _, value in
            guard !saving else { return }
            if !edited { load() }
            else if value?.address != originalAddress || value?.vehicleSource != originalSource { newerData = true }
        }
        .task { await store.refresh() }
    }
    /// Find plugs: the SPARC box looks on its own Wi-Fi, and the owner taps one to pair it.
    private var findCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let wifi = manager.controllerStatus?.wifi, wifi.needsNetwork(clockOffset: nil) {
                NavigationLink { ControllerStatusView() } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("Your SPARC box isn't on Wi-Fi yet, so it can't find plugs. Set up its Wi-Fi first.")
                            .sparcFont(13).foregroundStyle(SPARCTheme.warning).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(SPARCTheme.tertiary).accessibilityHidden(true)
                    }
                }
                .buttonStyle(SPARCPressStyle())
            } else {
                Text(manager.controllerStatus?.wifi?.ssid.map { "In the Shelly app, put the plug on \($0), the same Wi-Fi as your SPARC box. Then SPARC can find it." }
                     ?? "Put the plug on the same Wi-Fi as your SPARC box in the Shelly app. Then SPARC can find it.")
                    .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            SPARCActionButton(title: store.findingPlugs ? "Looking for plugs…" : "Find plugs", symbol: "magnifyingglass",
                              kind: .tinted, height: 48, busy: store.findingPlugs) {
                Task { if let plugs = await store.findSmartPlugs() { found = plugs } }
            }
            .disabled(store.findingPlugs || store.busy || store.connectionsIsStale)
            .accessibilityIdentifier("smartPlug.find")
            if let found {
                if found.isEmpty {
                    Text("No plugs found on your SPARC box's Wi-Fi. Check the plug is on and on that Wi-Fi, then try again, or type its IP address below.")
                        .sparcFont(13).foregroundStyle(SPARCTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(found) { plug in foundRow(plug) }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).sparcSurface(radius: 22).padding(.top, 16)
    }

    private func foundRow(_ plug: FoundSmartPlug) -> some View {
        let current = store.connections?.smartPlug.address == plug.address && store.connections?.smartPlug.verified == true
        return HStack(spacing: 12) {
            Image(systemName: "powerplug").foregroundStyle(plug.supported ? SPARCTheme.spark : SPARCTheme.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(plug.title).sparcFont(15, weight: .semibold)
                Text(plug.supported ? plug.address : "\(plug.address) · SPARC works with the Shelly Plug US Gen4")
                    .sparcFont(12.5).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if plug.supported {
                Button { pair(plug) } label: {
                    Text(current ? "Paired" : "Pair").sparcFont(14, weight: .bold)
                        .foregroundStyle(current ? SPARCTheme.spark : SPARCTheme.onSpark)
                        .padding(.horizontal, 16).frame(minHeight: 38)
                        .background(current ? SPARCTheme.spark.opacity(0.14) : SPARCTheme.spark, in: Capsule())
                }
                .buttonStyle(SPARCPressStyle())
                .disabled(current || store.busy)
                .accessibilityLabel(current ? "\(plug.title) is paired" : "Pair \(plug.title)")
                .accessibilityIdentifier("smartPlug.pair.\(plug.deviceId)")
            }
        }
    }

    /// Fills in the found plug and saves it, unless it has a password the owner must type first.
    private func pair(_ plug: FoundSmartPlug) {
        address = plug.address; edited = true
        if plug.authRequired && password.isEmpty {
            needsPassword = true; passwordFocused = true
            return
        }
        saveAndCheck()
    }

    private func saveAndCheck() {
        guard let settings = store.connections else { return }
        let update = ConnectionSettingsUpdate(mode: .smartPlug,
            smartPlug: .init(address: address.trimmingCharacters(in: .whitespacesAndNewlines), vehicleSource: vehicleSource), expectedRevision: settings.revision)
        saving = true
        let checkPassword = password.isEmpty ? nil : password
        password = ""
        Task {
            await store.saveConnectionSettings(update)
            if store.errorMessage == nil { await store.checkSmartPlug(password: checkPassword) }
            saving = false
            if store.errorMessage == nil { load() }
        }
        needsPassword = false
    }

    private func load() {
        guard let plug = store.connections?.smartPlug else { return }
        address = plug.address ?? ""; vehicleSource = plug.vehicleSource
        originalAddress = plug.address; originalSource = plug.vehicleSource; edited = false; newerData = false
    }
}

struct TeslaCarSettingsView: View {
    var body: some View {
        TeslaConnectionSetupView()
            .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Profile

/// The SPARC box's initials in a circle ("S" for SPARC).
struct BoxAvatar: View {
    var name: String?
    var size: CGFloat = 46

    var body: some View {
        Group {
            if let name, !BoxName.initials(name).isEmpty {
                Text(BoxName.initials(name))
                    .sparcFont(size * 0.33, weight: .bold).tracking(0.3)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.38, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(LinearGradient(colors: [Color(white: 28 / 255), Color(white: 11 / 255)], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
        .overlay(Circle().stroke(Color(white: 42 / 255)))
        .accessibilityHidden(true)
    }
}

/// Settings → Profile. The SPARC box is the main device and keeps its name (SPARC until renamed); each
/// phone is a remote. There's no account or sign-in: a phone pairs with the box's pairing code. "Log out"
/// is disconnecting this phone, and "Reset" erases the box's settings while it stays paired.
private struct ProfileSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var provisioning: ProvisioningManager
    @Environment(\.sparcToast) private var toast
    @State private var name = ""
    @AppStorage(OwnerName.key) private var ownerName = ""
    @State private var ownerDraft = ""
    @State private var loaded = false
    @State private var confirmDisconnect = false
    @State private var confirmReset = false
    @State private var confirmNewOwner = false
    @State private var showSetup = false
    @State private var actionError: String?
    @FocusState private var nameFocused: Bool

    private var paired: Bool { store.hasPairedController }
    private var cleaned: String? { BoxName.clean(name) }
    private var changed: Bool { (cleaned ?? BoxName.defaultName) != store.boxName }
    private var phones: Int? { store.registeredClients?.pairedCount }

    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            insightsPageTitle("Profile")
            if let message = actionError ?? store.errorMessage { notice(message).padding(.top, 14) }
            header.padding(.top, 18)

            label("Your name")
            ownerCard
            footnote("Home greets you with it. It stays on this iPhone.")

            label("Name of your SPARC box")
            nameCard
            footnote("Every phone paired with your box, and the box's own screen, show this name. Leave it empty to go back to SPARC. A phone pairs with your box's pairing code.")

            if paired {
                label("This iPhone")
                Button { actionError = nil; confirmDisconnect = true } label: {
                    row(symbol: "iphone.slash", title: "Disconnect this iPhone",
                        subtitle: phones.map { $0 == 1 ? "1 phone uses your SPARC box" : "\($0) phones use your SPARC box" } ?? "This iPhone forgets your SPARC box",
                        busy: store.pendingAccountAction == .disconnect)
                }
                .buttonStyle(SPARCPressStyle())
                .disabled(store.busy || store.pendingAccountAction != nil)
                .accessibilityIdentifier("profile.disconnect")
                .confirmationDialog("Disconnect this iPhone?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) { Task { await disconnect() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This iPhone forgets your SPARC box. The box keeps charging on its schedule, and other phones aren't changed. Pair again any time with the pairing code.")
                }
                footnote("Like logging out. Your SPARC box and its schedule aren't changed.")

                label("SPARC box")
                SoftwareUpdateRow().padding(.bottom, 12)
                Button { actionError = nil; confirmReset = true } label: {
                    row(symbol: "arrow.counterclockwise", title: "Reset SPARC",
                        subtitle: "Erase its settings and start fresh", busy: store.pendingAccountAction == .reset)
                }
                .buttonStyle(SPARCPressStyle())
                .disabled(store.busy || store.pendingAccountAction != nil || !store.isControllerConnected)
                .accessibilityIdentifier("profile.reset")
                .confirmationDialog("Reset SPARC?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Erase and reset", role: .destructive) { Task { await reset() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This erases charging schedules and the routine, the virtual car's progress, the smart plug and every Tesla sign-in on your SPARC box, and names it SPARC again. SPARC stops controlling your car; nothing is sent to it. Wi-Fi, pairing and charging history stay, so your phones stay connected.")
                }
                footnote(store.isControllerConnected
                         ? "Wi-Fi, pairing and charging history stay. You can also reset from the box's own screen: Settings, then its name."
                         : "Connect to your SPARC box to reset it. You can also reset from the box's own screen: Settings, then its name.")

                Button { actionError = nil; confirmNewOwner = true } label: {
                    row(symbol: "shippingbox", title: "Reset for a new owner",
                        subtitle: "Erase everything before you give it away", busy: store.pendingAccountAction == .newOwner)
                }
                .buttonStyle(SPARCPressStyle())
                .padding(.top, 12)
                .disabled(store.busy || store.pendingAccountAction != nil || !store.isControllerConnected)
                .accessibilityIdentifier("profile.resetNewOwner")
                .confirmationDialog("Reset for a new owner?", isPresented: $confirmNewOwner, titleVisibility: .visible) {
                    Button("Erase everything", role: .destructive) { Task { await resetForNewOwner() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This erases everything on \(store.boxName): schedules and the routine, the smart plug, every Tesla sign-in, charging history and every paired phone, this iPhone too. Wi-Fi and the pairing code stay, so the next owner sets it up in the SPARC app like a new box.")
                }
                footnote("For giving your box to someone else. This iPhone forgets it afterwards.")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showSetup) { ControllerSetupView() }
        .onAppear { if !loaded { name = store.boxName; loaded = true } }
        // Another phone or the box's screen renamed it while this page was open.
        .onChange(of: store.boxName) { _, value in if !nameFocused { name = value } }
    }

    private var header: some View {
        HStack(spacing: 14) {
            BoxAvatar(name: store.boxName, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.boxName).sparcFont(20, weight: .bold).tracking(-0.3)
                Text(paired ? "Your SPARC box. Your iPhone is its remote." : "Pair your SPARC box to name it")
                    .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var ownerCard: some View {
        TextField("", text: $ownerDraft, prompt: Text("Your first name").foregroundStyle(Color(white: 0.4)))
            .sparcFont(17, weight: .semibold)
            .textContentType(.givenName)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onAppear { ownerDraft = ownerName }
            .onChange(of: ownerDraft) { _, value in
                if value.count > OwnerName.maxLength { ownerDraft = String(value.prefix(OwnerName.maxLength)) }
                ownerName = OwnerName.clean(ownerDraft) ?? ""
            }
            .accessibilityLabel("Your name")
            .accessibilityIdentifier("profile.ownerName")
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: 60)
            .sparcSurface(radius: 22)
    }

    private var nameCard: some View {
        HStack(spacing: 10) {
            TextField("", text: $name, prompt: Text(BoxName.defaultName).foregroundStyle(Color(white: 0.4)))
                .sparcFont(17, weight: .semibold)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($nameFocused)
                .onSubmit { Task { await save() } }
                .onChange(of: name) { _, value in
                    if value.unicodeScalars.count > BoxName.maxLength * 2 { name = String(value.prefix(BoxName.maxLength * 2)) }
                }
                .accessibilityLabel("Name of your SPARC box")
                .accessibilityIdentifier("profile.name")
            if changed {
                SPARCActionButton(title: "Save", kind: .primary, height: 40, busy: store.pendingAccountAction == .saveName) {
                    Task { await save() }
                }
                .fixedSize()
                .disabled(store.busy)
                .accessibilityIdentifier("profile.saveName")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(minHeight: 60)
        .sparcSurface(radius: 22)
        .animation(.snappy, value: changed)
    }

    private func save() async {
        actionError = nil
        nameFocused = false
        guard changed else { return }
        if let cleaned, BoxName.isTooLong(cleaned) { actionError = "Use a name of \(BoxName.maxLength) letters or fewer."; return }
        if await store.renameBox(name) {
            name = store.boxName
            toast("Saved. Your box is now called \(store.boxName)")
        }
    }

    private func disconnect() async {
        await store.disconnectThisPhone()
        provisioning.forget()
        if provisioning.savedController == nil { showSetup = true }
        else { actionError = provisioning.errorMessage ?? store.errorMessage ?? "Couldn't disconnect this iPhone. Try again." }
    }

    /// The box no longer knows this iPhone, so this iPhone forgets it: another saved box takes over, or with none,
    /// SPARC starts over at Welcome like a new install.
    private func resetForNewOwner() async {
        let gone = provisioning.savedController
        guard await store.resetForNewOwner() else { return }
        let now = provisioning.forgetForNewOwner()
        store.clearControllerState()
        if let now, now.deviceID != gone?.deviceID {
            toast("\(gone?.bluetoothName ?? "Your box") is ready for its new owner. Now using \(now.bluetoothName)")
            Task { await provisioning.reconnectSavedController(); await store.refresh() }
        } else if now == nil {
            OnboardingState.startOver()
        } else {
            actionError = provisioning.errorMessage ?? "Your box was reset, but this iPhone couldn't forget it. Forget it under Connection."
        }
    }

    private func reset() async {
        if await store.resetController() {
            name = store.boxName
            toast("SPARC is reset. Your phones stay connected")
        }
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .sparcFont(12, weight: .semibold).tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(SPARCTheme.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 8).padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func footnote(_ text: String) -> some View {
        Text(text).sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4).padding(.top, 8)
    }

    private func notice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(SPARCTheme.danger).accessibilityHidden(true)
            Text(message).sparcFont(13).foregroundStyle(SPARCTheme.dangerText).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SPARCTheme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SPARCTheme.danger.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func row(symbol: String, title: String, subtitle: String, busy: Bool) -> some View {
        HStack(spacing: 14) {
            Group {
                if busy { ProgressView().tint(SPARCTheme.dangerText) }
                else { Image(systemName: symbol).font(.system(size: 16, weight: .semibold)) }
            }
            .foregroundStyle(SPARCTheme.dangerText)
            .frame(width: 36, height: 36)
            .background(SPARCTheme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.dangerText)
                Text(subtitle).sparcFont(12.5).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .sparcSurface(radius: 22)
        .contentShape(Rectangle())
    }
}

// MARK: - Privacy

/// Settings → Savings comparison: what "saved" is measured against.
private struct SavingsComparisonView: View {
    @AppStorage(SavingsComparison.storageKey) private var comparison: SavingsComparison = .fixedPlan
    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            insightsPageTitle("Savings comparison")
            group("Compare SPARC with", [
                ("Fixed-price plan", !comparison.isHourly, { comparison = .fixedPlan }),
                ("Hourly pricing", comparison.isHourly, { if !comparison.isHourly { comparison = .hourlyAt6PM } })])
            if comparison.isHourly {
                group("Charging starts", [
                    ("6 PM", comparison == .hourlyAt6PM, { comparison = .hourlyAt6PM }),
                    ("At plug-in", comparison == .hourlyAtPlugIn, { comparison = .hourlyAtPlugIn })])
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .animation(.snappy, value: comparison)
    }
    private func group(_ title: String, _ items: [(String, Bool, () -> Void)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).sparcFont(12, weight: .semibold).tracking(1).textCase(.uppercase)
                .foregroundStyle(SPARCTheme.tertiary)
                .padding(.top, 22).padding(.bottom, 8).padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    if index > 0 { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }
                    Button(action: items[index].2) {
                        HStack {
                            Text(items[index].0).sparcFont(15, weight: .semibold)
                            Spacer()
                            if items[index].1 {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(SPARCTheme.spark)
                            }
                        }
                        .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(SPARCPressStyle()).foregroundStyle(.white)
                    .accessibilityAddTraits(items[index].1 ? .isSelected : [])
                    .accessibilityIdentifier("savingsComparison." + items[index].0)
                }
            }
            .sparcSurface(radius: 22)
        }
    }
}

enum SPARCPrivacyPolicy {
    static let url = URL(string: "https://sparc-app-support.hetptl1433.chatgpt.site/privacy/")!
}

private struct PrivacyInformationView: View {
    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            insightsPageTitle("Your home.\nYour data.")
            VStack(alignment: .leading, spacing: 0) {
                privacyItem("Bluetooth", "Find and pair your SPARC box.")
                privacyDivider
                privacyItem("Local network", "Reach your SPARC box over home Wi-Fi.")
                privacyDivider
                privacyItem("Pairing key", "Stored in the iPhone Keychain.")
                privacyDivider
                privacyItem("Optional Tesla account", "You sign in with Tesla. Authorization tokens are stored on your SPARC box.")
            }
            .sparcSurface(radius: 22)
            .padding(.top, 12)
            Link("Privacy Policy", destination: SPARCPrivacyPolicy.url)
                .foregroundStyle(SPARCTheme.spark)
                .frame(minHeight: 44)
                .padding(.top, 8)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var privacyDivider: some View { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }

    private func privacyItem(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).sparcFont(15, weight: .semibold)
            Text(text).sparcFont(13).foregroundStyle(SPARCTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

@MainActor func openSystemSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
}

/// The one step that opens Wi-Fi setup on a box that won't take a new network now. Older boxes take one only
/// while offline or for ten minutes after they start, so a restart opens it again. This asks the box every few
/// seconds whether it is back; the picker showing it lists networks as soon as setup opens.
struct WiFiRestartSteps: View {
    @EnvironmentObject private var manager: ProvisioningManager
    var onCancel: (() -> Void)? = nil
    @State private var started = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Unplug your SPARC box for 10 seconds, then plug it back in.")
                .sparcFont(14.5, weight: .semibold)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
            HStack(spacing: 10) {
                ProgressView().tint(SPARCTheme.spark)
                Text("Waiting for your SPARC box…").sparcFont(13).foregroundStyle(SPARCTheme.muted)
                Spacer(minLength: 8)
                if let onCancel {
                    Button("Cancel", action: onCancel)
                        .sparcFont(13.5, weight: .semibold)
                        .foregroundStyle(SPARCTheme.spark)
                        .accessibilityIdentifier("status.cancelRestart")
                }
            }
            TimelineView(.periodic(from: .now, by: 15)) { context in
                if context.date.timeIntervalSince(started) > 180 {
                    Text("Still waiting? Check its light is on and Bluetooth is on.")
                        .sparcFont(12.5).foregroundStyle(SPARCTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("status.restartForWiFi")
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                await manager.refreshStatus()
            }
        }
    }
}

/// A Wi-Fi progress or result line; failures read as errors.
struct WiFiNotice: View {
    let text: String
    let isError: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if isError {
                Image(systemName: "exclamationmark.circle").foregroundStyle(SPARCTheme.dangerText).accessibilityHidden(true)
            }
            Text(text).sparcFont(12.5).foregroundStyle(isError ? SPARCTheme.dangerText : SPARCTheme.sparkText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A network the owner tapped: nil is "Other…", where they type its name.
struct WiFiJoinTarget: Identifiable, Equatable {
    let ssid: String?
    var id: String { ssid ?? "" }
}

/// The box's Wi-Fi, laid out like iPhone Settings › Wi-Fi: the network it is on, then the networks it sees.
/// Tapping one asks for its password in a sheet. Setup and Wi-Fi & Status both use it, so switching networks
/// works the same everywhere, including on a box that already has one.
struct BoxWiFiPicker: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager
    /// After the box confirms it joined a network.
    var onJoined: (String) -> Void = { _ in }
    /// The owner asked to pick a network (or the box has none): show the list, or the restart step first.
    @State private var choosing = false
    @State private var joining: WiFiJoinTarget?

    private var status: ControllerStatus? { manager.controllerStatus }
    private var wifi: ControllerStatus.WiFi? { status?.wifi }
    private var needsWiFi: Bool { wifi?.needsNetwork(clockOffset: store.controllerClockOffset) ?? false }
    private var current: String? { wifi.flatMap { $0.connected ? $0.ssid : nil } }
    private var others: [ControllerWiFiNetwork] { manager.wifiNetworks.filter { $0.ssid != current } }
    /// The box won't take a network now and the owner wants one (or it has none): show the restart step.
    private var restarting: Bool {
        guard let wifi, !wifi.canSetUp else { return false }
        return choosing || needsWiFi
    }
    /// On a network already: just that network until the owner asks for another.
    private var listsNetworks: Bool { wifi?.canSetUp == true && (current == nil || choosing) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            group { currentRow }
            if wifi != nil {
                if listsNetworks {
                    networks
                } else if restarting {
                    group { WiFiRestartSteps(onCancel: needsWiFi ? nil : { choosing = false }) }
                        .padding(.top, 12)
                } else {
                    // Always offered: a box set up on one network and moved to another must never be stuck on it.
                    group {
                        Button {
                            choosing = true
                            if wifi?.canSetUp == true, manager.wifiNetworks.isEmpty, !manager.wifiBusy {
                                Task { await manager.scanWiFi() }
                            }
                        } label: {
                            row { Text("Choose another network…").foregroundStyle(SPARCTheme.spark) }
                        }
                        .buttonStyle(SPARCPressStyle())
                        .accessibilityIdentifier("status.changeWiFi")
                    }
                    .padding(.top, 12)
                }
            }
            if joining == nil, let notice = manager.wifiNotice {
                WiFiNotice(text: notice, isError: manager.wifiNoticeIsError)
                    .padding(.horizontal, 4).padding(.top, 10)
                    .accessibilityIdentifier("status.wifiNotice")
            }
        }
        .sheet(item: $joining) { target in
            WiFiJoinSheet(network: target.ssid) { name in
                manager.clearWiFiNotice()
                choosing = false
                onJoined(name)
            } onSetupClosed: {
                choosing = true
            }
        }
        .task(id: wifi?.canSetUp) {
            // Setup is open (the box started in the last ten minutes, or is back from a restart):
            // list what it sees without another tap.
            guard wifi?.canSetUp == true else { return }
            if manager.wifiNetworks.isEmpty, !manager.wifiBusy { Task { await manager.scanWiFi() } }
        }
        .task(id: manager.wifiSetupClosesAt) {
            // Read status again just after setup closes, so the list gives way by itself.
            guard let closes = manager.wifiSetupClosesAt else { return }
            let wait = closes.timeIntervalSinceNow + 2
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await manager.refreshStatus()
        }
        .sensoryFeedback(trigger: manager.wifiJoinOutcome) { _, outcome in outcome.map { $0.joined ? .success : .error } }
    }

    // MARK: Rows

    @ViewBuilder private var currentRow: some View {
        if let status {
            if let current {
                row {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(SPARCTheme.spark).frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current).sparcFont(15.5, weight: .semibold).lineLimit(1)
                        if store.controllerClockOffset != nil {
                            Text("No internet connection").sparcFont(12.5).foregroundStyle(SPARCTheme.warning)
                        }
                    }
                    Spacer(minLength: 8)
                    signal(nil)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("status.wifi")
            } else if status.wifi == nil {
                row { Text("This box keeps its own network settings.").foregroundStyle(SPARCTheme.muted) }
            } else {
                row {
                    Image(systemName: "wifi.slash").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SPARCTheme.warning).frame(width: 18)
                        .accessibilityHidden(true)
                    Text("Not connected").foregroundStyle(SPARCTheme.muted)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("status.wifi")
            }
        } else if manager.statusWorking {
            row {
                ProgressView().tint(SPARCTheme.spark).frame(width: 18)
                Text("Checking…").foregroundStyle(SPARCTheme.muted)
                Spacer(minLength: 0)
            }
        } else {
            row {
                Text("Can't reach your SPARC box").foregroundStyle(SPARCTheme.muted)
                Spacer(minLength: 8)
                Button("Try again") { Task { await manager.refreshStatus() } }
                    .sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                    .accessibilityIdentifier("status.retry")
            }
        }
    }

    private var networks: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Networks").sparcFont(12, weight: .semibold).tracking(1).textCase(.uppercase)
                    .foregroundStyle(SPARCTheme.tertiary)
                if manager.wifiBusy, joining == nil { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                Button { Task { await manager.scanWiFi() } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(manager.wifiBusy ? SPARCTheme.tertiary : SPARCTheme.spark)
                        .frame(width: 36, height: 32)
                }
                .disabled(manager.wifiBusy)
                .accessibilityLabel("Scan again")
                .accessibilityIdentifier("status.rescan")
            }
            .padding(.leading, 4).padding(.top, 18).padding(.bottom, 4)
            group {
                ForEach(others) { network in
                    Button { joining = WiFiJoinTarget(ssid: network.ssid) } label: {
                        row {
                            Color.clear.frame(width: 18, height: 1)
                            Text(network.ssid).sparcFont(15.5).lineLimit(1)
                            Spacer(minLength: 8)
                            signal(network.strength)
                        }
                    }
                    .buttonStyle(SPARCPressStyle())
                    .accessibilityLabel(network.ssid)
                    divider
                }
                Button { joining = WiFiJoinTarget(ssid: nil) } label: {
                    row {
                        Color.clear.frame(width: 18, height: 1)
                        Text("Other…").sparcFont(15.5)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(SPARCPressStyle())
                .accessibilityIdentifier("status.otherNetwork")
            }
            .accessibilityIdentifier("status.networks")
            if let closes = manager.wifiSetupClosesAt {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    let minutes = Int((closes.timeIntervalSince(context.date) / 60).rounded(.up))
                    if minutes > 0 {
                        Text("\(minutes) min left to choose a network.")
                            .sparcFont(12).foregroundStyle(SPARCTheme.tertiary)
                            .padding(.horizontal, 4).padding(.top, 8)
                    }
                }
                .accessibilityIdentifier("status.wifiTimeLeft")
            }
        }
    }

    // MARK: Building blocks

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sparcSurface(radius: 20)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12, content: content)
            .sparcFont(15.5)
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var divider: some View {
        Rectangle().fill(Color(white: 0.11)).frame(height: 1).padding(.leading, 46)
    }

    /// Lock and signal, like the iPhone's list. Nil strength draws a full signal (the network it is on).
    private func signal(_ strength: Int?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill").font(.system(size: 11, weight: .semibold))
            Image(systemName: "wifi", variableValue: strength.map { Double($0) / 100 } ?? 1)
                .font(.system(size: 15, weight: .semibold))
        }
        .foregroundStyle(Color(white: 0.85))
        .accessibilityHidden(true)
    }
}

/// Asks for a network's password, like the iPhone does, and joins it. "Other…" also asks for the name.
struct WiFiJoinSheet: View {
    @EnvironmentObject private var manager: ProvisioningManager
    @Environment(\.dismiss) private var dismiss
    let network: String?
    var onJoined: (String) -> Void
    var onSetupClosed: () -> Void
    @State private var name = ""
    @State private var password = ""
    @State private var showPassword = false
    @FocusState private var focus: Field?
    private enum Field { case name, password }

    private var ssid: String { (network ?? name).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canJoin: Bool { !ssid.isEmpty && password.utf8.count >= 8 && !manager.wifiBusy }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if network == nil {
                    TextField("Network name", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .name)
                        .submitLabel(.next).onSubmit { focus = .password }
                        .sparcFieldBox()
                        .accessibilityIdentifier("status.ssid")
                }
                HStack(spacing: 8) {
                    Group {
                        if showPassword { TextField("Password", text: $password) }
                        else { SecureField("Password", text: $password) }
                    }
                    .textContentType(.password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                    .focused($focus, equals: .password)
                    .submitLabel(.join).onSubmit { if canJoin { join() } }
                    .accessibilityIdentifier("status.password")
                    Button { showPassword.toggle() } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye").foregroundStyle(SPARCTheme.muted)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }
                .sparcFont(15)
                .padding(.leading, 14).padding(.trailing, 6).frame(minHeight: 50)
                .background(SPARCTheme.control, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(SPARCTheme.controlLine, lineWidth: 1))
                if let notice = manager.wifiNotice {
                    WiFiNotice(text: notice, isError: manager.wifiNoticeIsError)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("status.wifiNotice")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.top, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(SPARCTheme.background)
            .navigationTitle(network ?? "Other Network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(manager.wifiBusy)
                        .accessibilityIdentifier("status.cancelWiFi")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if manager.wifiBusy {
                        ProgressView()
                    } else {
                        Button("Join") { join() }
                            .fontWeight(.semibold)
                            .disabled(!canJoin)
                            .accessibilityIdentifier("status.joinWiFi")
                    }
                }
            }
        }
        .preferredColorScheme(.dark).tint(SPARCTheme.spark)
        .presentationDetents([.medium, .large])
        .presentationBackground(SPARCTheme.background)
        .interactiveDismissDisabled(manager.wifiBusy)
        .onAppear { manager.clearWiFiNotice() }
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            focus = network == nil ? .name : .password
        }
        .onDisappear { password = ""; showPassword = false }
    }

    private func join() {
        focus = nil
        let name = ssid
        Task {
            if await manager.configureWiFi(ssid: name, password: password) {
                password = ""
                dismiss()
                onJoined(name)
            } else if manager.controllerStatus?.wifi?.canSetUp == false {
                // The box's ten minutes ran out: the picker shows the restart step instead of a dead end.
                dismiss()
                onSetupClosed()
            } else {
                // Keep the password so a typo can be fixed without retyping it.
                focus = .password
            }
        }
    }
}

/// The paired box: its Wi-Fi first, like the iPhone's Wi-Fi page, then what the box reports about itself.
struct ControllerStatusView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager

    private var status: ControllerStatus? { manager.controllerStatus }

    var body: some View {
        InsightsSettingsPage(bottomInset: 40) {
            insightsPageTitle("Wi-Fi & Status")
            if let paired = manager.savedController {
                if paired.bluetoothPeripheralID != nil {
                    BoxWiFiPicker().padding(.top, 20)
                } else {
                    statusNote("Wi-Fi setup needs a Bluetooth pairing.", symbol: "network")
                        .padding(.top, 20)
                }
                boxCard(paired).padding(.top, 8)
            } else {
                statusNote("No SPARC box connected.", symbol: "antenna.radiowaves.left.and.right")
                    .padding(.top, 20)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await manager.refreshStatus() }
        .task { await manager.refreshStatus() }
    }

    // MARK: Building blocks

    private func statusNote(_ text: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark)
                .frame(width: 20).accessibilityHidden(true)
            Text(text).sparcFont(13.5).foregroundStyle(SPARCTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 18)
        .accessibilityElement(children: .combine)
    }

    private func statusRow(_ title: String, _ value: String, dot: Color? = nil, divider: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(SPARCTheme.muted)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if let dot { SPARCStatusDot(color: dot, size: 8) }
                Text(value).fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing)
            }
        }
        .sparcFont(14)
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Box

    private var reached: Bool { status != nil && manager.statusError == nil }

    private func boxCard(_ paired: PairedController) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("SPARC box").sparcFont(12, weight: .semibold).tracking(1).textCase(.uppercase)
                    .foregroundStyle(SPARCTheme.tertiary)
                if manager.statusWorking { ProgressView().controlSize(.small) }
            }
            .padding(.leading, 4).padding(.top, 18).padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                statusRow("Name", paired.bluetoothName)
                if paired.bluetoothPeripheralID != nil {
                    statusRow("Bluetooth", reached ? "Connected" : "Not reached",
                              dot: reached ? SPARCTheme.spark : SPARCTheme.warning)
                } else {
                    statusRow("Connection", "Home network")
                }
                statusRow("Running for", status.map { SPARCFormat.duration($0.uptimeSeconds / 60) } ?? "—")
                statusRow("Temperature", status?.temperatureC.map { "\(Int($0.rounded()))°C" } ?? "—", divider: false)
            }
            .padding(.horizontal, 16)
            .sparcSurface(radius: 20)
        }
        .accessibilityIdentifier("status.controller")
    }
}
