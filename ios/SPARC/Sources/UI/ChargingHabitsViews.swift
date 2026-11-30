import SwiftUI

// The weekly routine's shared pieces (setup and the Plan), and the one question SPARC asks about a charge your
// Tesla began by itself during the night.

private enum HabitText {
    static func clock(_ minutes: Int) -> String { SPARCFormat.time(SPARCFormat.clockDate(minutes)) }
}

/// A time picker in Chicago time, holding minutes after midnight.
struct HabitTimePicker: View {
    let title: String
    @Binding var minutes: Int
    var identifier: String

    var body: some View {
        DatePicker(title, selection: Binding(get: { SPARCFormat.clockDate(minutes) },
                                             set: { minutes = SPARCFormat.minutes($0) }),
                   displayedComponents: .hourAndMinute)
            .datePickerStyle(.compact)
            .tint(SPARCTheme.spark)
            .environment(\.timeZone, SPARCFormat.zone)
            .sparcFont(16, weight: .semibold)
            .frame(minHeight: 44)
            .accessibilityIdentifier(identifier)
    }
}

// MARK: - Home: SPARC's question about this plug-in

struct ChargingQuestionCard: View {
    @EnvironmentObject private var store: AppStore
    let question: ChargingQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: question.isUnusual ? "clock.badge.exclamationmark" : "powerplug")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
                    .accessibilityHidden(true)
                Text(question.isUnusual ? "Plugged in at an unusual time" : "Plugged in at your usual time")
                    .sparcFont(15.5, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(detail).sparcFont(13.5).foregroundStyle(SPARCTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            VStack(spacing: 8) {
                if question.isUnusual {
                    SPARCActionButton(title: "Keep charging", kind: .primary, height: 50, busy: store.busy) { answer(.chargeNow) }
                        .accessibilityIdentifier("habits.keepCharging")
                    SPARCActionButton(title: "Wait for cheaper hours", kind: .secondary, height: 46) { answer(.plan) }
                        .accessibilityIdentifier("habits.useCheaperHours")
                } else {
                    SPARCActionButton(title: "Wait for cheaper hours", kind: .primary, height: 50, busy: store.busy) { answer(.plan) }
                        .accessibilityIdentifier("habits.wait")
                    SPARCActionButton(title: "Charge now", kind: .secondary, height: 46) { answer(.chargeNow) }
                        .accessibilityIdentifier("habits.chargeNow")
                }
            }
            .disabled(store.busy)
            .padding(.top, 14)
            if let decide = question.decideAt {
                Text("No answer by \(SPARCFormat.time(decide)) and SPARC waits for cheaper hours.")
                    .sparcFont(12).foregroundStyle(SPARCTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 24, tinted: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.chargingQuestion")
    }

    private var detail: String {
        if question.isUnusual {
            let usual = question.usualMinutes.map { " You usually plug in around \(HabitText.clock($0))." } ?? ""
            return "SPARC is letting your Tesla charge now in case you need it.\(usual) Rather have it charge in the cheapest hours tonight?"
        }
        return "SPARC can pause the charge and finish it in tonight's cheapest hours, ready by \(store.displayedReadyTime). Need it charged now instead?"
    }

    private func answer(_ choice: ChargingChoice) {
        Task { await store.answerChargingQuestion(question, choice: choice) }
    }
}

// MARK: - Days: every day, weekdays or weekends

/// Quick choices above the day chips. Days are the mornings you leave.
struct RoutineDayPresets: View {
    @Binding var days: Set<Int>
    var identifier = "routine.days"

    private static let presets: [(title: String, days: Set<Int>, id: String)] = [
        ("Every day", Set(1...7), "everyDay"),
        ("Weekdays", WeeklySchedule.weekdayMornings, "weekdays"),
        ("Weekends", WeeklySchedule.weekendMornings, "weekends"),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.presets, id: \.id) { preset in
                let on = days == preset.days
                Button { days = preset.days } label: {
                    Text(preset.title).sparcFont(13, weight: .semibold)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(on ? SPARCTheme.spark : SPARCTheme.muted)
                        .background(on ? SPARCTheme.spark.opacity(0.14) : SPARCTheme.control, in: Capsule())
                        .overlay(Capsule().stroke(on ? SPARCTheme.spark.opacity(0.6) : Color(white: 0.149), lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(SPARCPressStyle())
                .accessibilityValue(on ? "Selected" : "Not selected")
                .accessibilityIdentifier("\(identifier).\(preset.id)")
            }
        }
    }
}

/// "Different on weekends": a switch that adds Friday and Saturday nights' own plug-in and leave times.
struct WeekendTimesToggle: View {
    @Binding var weekend: WeeklySchedule.WeekendTimes?
    /// The weekday times the weekend starts from when it is first switched on.
    var plugInMinutes: Int
    var departureMinutes: Int
    var identifier = "routine.weekend"

    var body: some View {
        Toggle(isOn: Binding(get: { weekend != nil },
                             set: { weekend = $0 ? .init(plugInMinutes: plugInMinutes, departureMinutes: departureMinutes) : nil })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Different on weekends").sparcFont(15, weight: .semibold)
                Text("Friday and Saturday nights").sparcFont(12.5).foregroundStyle(SPARCTheme.tertiary)
            }
        }
        .tint(SPARCTheme.spark)
        .frame(minHeight: 44)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Setup: your charging routine

/// The questions setup asks: when you plug in, when you leave, which days (and weekends if they differ), and how full.
struct RoutineSetupForm: View {
    @Binding var plugInMinutes: Int
    @Binding var departureMinutes: Int
    @Binding var days: Set<Int>
    @Binding var weekend: WeeklySchedule.WeekendTimes?
    @Binding var targetPercent: Int

    private static let dayLetters = ["M", "T", "W", "T", "F", "S", "S"]
    private static let dayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    private static let targets = [80, 90, 100]

    private var offersWeekend: Bool {
        !days.isDisjoint(with: WeeklySchedule.weekdayMornings) && !days.isDisjoint(with: WeeklySchedule.weekendMornings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("I leave on").sparcFont(12.5, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                .padding(.top, 4)
            RoutineDayPresets(days: $days, identifier: "onboarding.days").padding(.top, 8)
            HStack(spacing: 6) {
                ForEach(1...7, id: \.self) { day in dayChip(day) }
            }
            .padding(.top, 8)
            divider.padding(.top, 14)
            row(offersWeekend && weekend != nil ? "Weeknights I plug in around" : "I usually plug in around") {
                HabitTimePicker(title: "Plug-in time", minutes: $plugInMinutes, identifier: "onboarding.plugIn")
            }
            divider
            row(offersWeekend && weekend != nil ? "Weekdays I leave at" : "I leave in the morning at") {
                HabitTimePicker(title: "Leave time", minutes: $departureMinutes, identifier: "onboarding.leave")
            }
            if offersWeekend {
                divider
                WeekendTimesToggle(weekend: $weekend, plugInMinutes: plugInMinutes, departureMinutes: departureMinutes,
                                   identifier: "onboarding.weekend")
                    .padding(.vertical, 8)
                if weekend != nil {
                    divider
                    row("Weekends I plug in around") {
                        HabitTimePicker(title: "Weekend plug-in time",
                                        minutes: weekendBinding(\.plugInMinutes), identifier: "onboarding.weekend.plugIn")
                    }
                    divider
                    row("Weekends I leave at") {
                        HabitTimePicker(title: "Weekend leave time",
                                        minutes: weekendBinding(\.departureMinutes), identifier: "onboarding.weekend.leave")
                    }
                }
            }
            divider
            Text("Charge to").sparcFont(12.5, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                .padding(.top, 14)
            Picker("Charge to", selection: $targetPercent) {
                ForEach(Self.targets, id: \.self) { Text("\($0)%").tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.top, 8)
            .accessibilityIdentifier("onboarding.target")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 24)
        .animation(.snappy, value: offersWeekend)
        .animation(.snappy, value: weekend != nil)
    }

    private func weekendBinding(_ key: WritableKeyPath<WeeklySchedule.WeekendTimes, Int>) -> Binding<Int> {
        Binding(get: { weekend?[keyPath: key] ?? 0 }, set: { weekend?[keyPath: key] = $0 })
    }

    private var divider: some View { Rectangle().fill(Color(white: 0.118)).frame(height: 1) }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).sparcFont(12.5, weight: .semibold).foregroundStyle(SPARCTheme.muted)
            content()
        }
        .padding(.vertical, 10)
    }

    private func dayChip(_ day: Int) -> some View {
        let on = days.contains(day)
        return Button {
            if on { if days.count > 1 { days.remove(day) } } else { days.insert(day) }
        } label: {
            Text(Self.dayLetters[day - 1]).sparcFont(14, weight: .bold)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(on ? SPARCTheme.onSpark : SPARCTheme.tertiary)
                .background(on ? SPARCTheme.spark : SPARCTheme.control, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityLabel(Self.dayNames[day - 1])
        .accessibilityValue(on ? "Selected" : "Not selected")
        .accessibilityIdentifier("onboarding.day.\(day)")
    }
}
