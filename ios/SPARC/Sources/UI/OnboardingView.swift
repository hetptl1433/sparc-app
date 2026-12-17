import SwiftUI
import UIKit

/// Whether this iPhone has finished first-time setup.
enum OnboardingState {
    static let doneKey = "sparc.onboarding.done.v1"
    static let startedKey = "sparc.onboarding.started.v1"
    /// Set once this iPhone has been asked the owner's name and home, by first-time setup or by the catch-up.
    static let aboutYouKey = "sparc.onboarding.aboutYou.v1"

    /// An iPhone that was paired before setup existed has nothing left to set up.
    static func migrate(hasController: Bool, defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: doneKey) == nil else { return }
        if hasController && !defaults.bool(forKey: startedKey) { defaults.set(true, forKey: doneKey) }
    }

    /// Forgetting the SPARC box starts setup over the next time Home would show.
    static func reset(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: doneKey)
        defaults.set(false, forKey: startedKey)
    }

    /// The SPARC box was reset for a new owner and this iPhone has no other box: setup from Welcome, your name too.
    static func startOver(defaults: UserDefaults = .standard) {
        reset(defaults: defaults)
        defaults.set(false, forKey: aboutYouKey)
        defaults.removeObject(forKey: OwnerName.key)
    }

    /// Setup shows until it is finished. UI tests open straight to Home unless they ask for setup with `--onboarding`.
    static func shows(done: Bool, demo: Bool, arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        #if DEBUG
        if arguments.contains("--uitesting") { return arguments.contains("--onboarding") }
        #endif
        return !done && !demo
    }

    /// An iPhone set up before setup asked for a name and home gets just those two questions, once.
    static func showsCatchUp(done: Bool, aboutYou: Bool, demo: Bool, paired: Bool,
                             arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        #if DEBUG
        if arguments.contains("--uitesting") { return arguments.contains("--catch-up") }
        #endif
        return done && !aboutYou && !demo && paired
    }
}

/// First launch: one step per screen, one obvious button, and everything technical done by itself.
/// The box comes first: welcome → plug in → find and pair the SPARC box (its code, 0000, is tried by itself) → its
/// Wi-Fi → your name → the car → home (a Tesla only) → your routine → a smart plug (optional) → a SPARC account and
/// remote access (optional, when the app has a server) → done. A box already set
/// up from another iPhone stops after your name. Whatever the Tesla already knows is filled in rather than asked.
/// Setting up another box from the app runs the same steps from "plug in", without your name, with a close button.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, plugIn, find, wifi, name, car, home, routine, plug, remote, done }

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager
    @EnvironmentObject private var remote: RemoteAccess
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Already set up before this version: ask only your name and home, then finish.
    let catchUp: Bool
    /// Another SPARC box, set up from the app: no welcome or name, and the box in use is never offered as the new one.
    let newBox: Bool
    var onFinish: () -> Void

    init(catchUp: Bool = false, newBox: Bool = false, onFinish: @escaping () -> Void) {
        self.catchUp = catchUp
        self.newBox = newBox
        self.onFinish = onFinish
        _step = State(initialValue: newBox ? .plugIn : .welcome)
    }

    @State private var step: Step
    /// Pairings saved before a new-box setup opened; one saved after that is this setup's box.
    @State private var startingPairings = 0
    @State private var startingBoxRead = false
    @State private var code = ""
    @State private var searching = false
    @State private var wifiChecked = false
    @State private var carLoaded = false
    @State private var choseTesla = false
    @State private var showAdvanced = false
    // Your routine: when you plug in (the Pi learns from there), when you leave, which days, how full.
    @State private var plugInMinutes = 18 * 60 + 30
    @State private var departureMinutes = 7 * 60
    @State private var routineDays: Set<Int> = [1, 2, 3, 4, 5]
    @State private var routineWeekend: WeeklySchedule.WeekendTimes?
    @State private var routineTarget = 80
    @State private var routineSaved = false
    @State private var routineFromTesla = false
    // You: kept on this iPhone.
    @AppStorage(OwnerName.key) private var ownerName = ""
    @State private var typedName = ""
    // Home: an address looked up on this iPhone, or wherever the Tesla is parked now.
    @State private var homePlace: HomePlace?
    @State private var homeFromCar = false
    @State private var changingHome = false
    @State private var savingHome = false
    @State private var homeSummary: String?
    @State private var typingAddress = false
    // A smart plug, optional: what Find plugs saw, one that needs its password, and the one paired.
    @State private var foundPlugs: [FoundSmartPlug]?
    @State private var plugNeedingPassword: FoundSmartPlug?
    @State private var plugPassword = ""
    @State private var pairingPlug = false
    @State private var plugSummary: String?
    // Your SPARC account (optional).
    @State private var accountName = ""
    @State private var accountPhone = ""
    @FocusState private var focusedField: Field?

    private enum Field { case code, name, plugPassword }
    private static let contentEnd = "onboarding.contentEnd"

    var body: some View {
        VStack(spacing: 0) {
            progress.padding(.top, 12)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 0) {
                        content
                        Color.clear.frame(height: 1).id(Self.contentEnd)
                    }
                    .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 24)
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                // Typing keeps the field above the keyboard; with the keyboard down, the screen sits at the top.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    guard focusedField != nil else { return }
                    withAnimation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion)) {
                        scroller.scrollTo(Self.contentEnd, anchor: .bottom)
                    }
                }
            }
            VStack(spacing: 10) { actions }
                .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 16)
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .overlay(alignment: .topLeading) {
            if newBox, step != .done {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(SPARCTheme.muted)
                        .frame(width: 36, height: 36).background(Color(white: 0.1), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .padding(.leading, 12)
                .accessibilityLabel("Close setup")
                .accessibilityIdentifier("onboarding.close")
            }
        }
        .background { ConnectionAmbientGlow(color: SPARCTheme.spark.opacity(step == .done ? 0.22 : 0.10), top: 90) }
        .background(SPARCTheme.background.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .tint(SPARCTheme.spark)
        .animation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion), value: step)
        .onAppear(perform: resume)
        .onChange(of: manager.stage) { _, _ in pairingAdvanced() }
        .onChange(of: manager.devices) { _, _ in connectIfOnlyOne() }
        // Bluetooth off or not allowed ends the search at once, with the reason and a way to fix it.
        .onChange(of: manager.errorMessage) { _, message in if step == .find, message != nil { searching = false } }
        .onChange(of: manager.savedController?.deviceID) { _, _ in pairingAdvanced() }
        .onChange(of: manager.pairingsCompleted) { _, _ in pairingAdvanced() }
        .onChange(of: store.activeConnectionMode) { _, _ in teslaAdvanced() }
        .onChange(of: store.teslaKeyApproved) { _, _ in Task { await finishTeslaIfApproved() } }
        .onChange(of: scenePhase) { _, phase in
            // Back from approving SPARC in the Tesla app: check right away instead of waiting for the next poll.
            guard phase == .active, step == .car, choseTesla else { return }
            Task { await store.autopilot(); await finishTeslaIfApproved() }
        }
        .sheet(isPresented: $showAdvanced) {
            NavigationStack {
                ControllerSetupView()
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showAdvanced = false } } }
            }
            .preferredColorScheme(.dark)
            .onDisappear(perform: pairingAdvanced)
        }
    }

    // MARK: Progress

    /// Six parts: the box (plug in, pair, Wi-Fi), you, the car, home, the routine, a smart plug.
    private static func part(_ step: Step) -> Int {
        switch step {
        case .welcome, .plugIn, .find, .wifi: 0
        case .name: 1
        case .car: 2
        case .home: 3
        case .routine: 4
        case .plug, .remote, .done: 5
        }
    }

    /// The catch-up has your name, then home when there is a Tesla. A new box skips you.
    private var parts: Int { catchUp ? (asksHome ? 2 : 1) : newBox ? 5 : 6 }
    private var currentPart: Int {
        if catchUp { return step == .name ? 0 : 1 }
        let part = Self.part(step)
        return newBox && part > 0 ? part - 1 : part
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(0..<parts, id: \.self) { item in
                Capsule()
                    .fill(item <= currentPart ? SPARCTheme.spark : Color(white: 0.18))
                    .frame(width: item == currentPart ? 26 : 8, height: 8)
            }
        }
        .opacity(step == .welcome || step == .done || parts == 1 ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel("Setup step \(currentPart + 1) of \(parts)")
    }

    // MARK: Screens

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: welcome
        case .name: name
        case .plugIn: plugIn
        case .find: find
        case .wifi: wifi
        case .car: car
        case .home: home
        case .routine: routine
        case .plug: plug
        case .remote: remoteQuestion
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            icon("bolt.car.fill", size: 54)
            title("Welcome to SPARC").padding(.top, 28)
            subtitle("Smart charging at home.")
            VStack(alignment: .leading, spacing: 18) {
                bullet("dollarsign.circle", "Charges when power is cheapest")
                bullet("alarm", "Learns your routine")
                bullet("bolt.car", "Works with your Tesla")
            }
            .padding(.top, 36)
        }
    }

    private var name: some View {
        VStack(spacing: 0) {
            // Smaller, so the picture, question and field all fit above the keyboard.
            icon("hand.wave.fill", size: 32, diameter: 76)
            title("What should we call you?").padding(.top, 20)
            subtitle("SPARC greets you by name. It stays on this iPhone.")
            TextField("", text: $typedName, prompt: Text("Your first name").foregroundStyle(Color(white: 0.4)))
                .textContentType(.givenName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .multilineTextAlignment(.center)
                .sparcFont(24, weight: .bold)
                .padding(.vertical, 16)
                .padding(.horizontal, 18)
                .sparcSurface(radius: 22)
                .focused($focusedField, equals: .name)
                .onSubmit { saveName() }
                .onChange(of: typedName) { _, value in
                    if value.count > OwnerName.maxLength { typedName = String(value.prefix(OwnerName.maxLength)) }
                }
                .accessibilityLabel("Your first name")
                .accessibilityIdentifier("onboarding.nameField")
                .padding(.top, 32)
        }
        // After the Wi-Fi sheet has closed: a field focused while a sheet is leaving gets no keyboard.
        .task {
            try? await Task.sleep(for: .milliseconds(650))
            if step == .name, focusedField == nil { focusedField = .name }
        }
    }

    private var plugIn: some View {
        VStack(spacing: 0) {
            ConnectionPiBoard()
                .frame(width: 150, height: 110)
                .padding(26)
                .background(Color(white: 0.06), in: RoundedRectangle(cornerRadius: 34, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).stroke(SPARCTheme.spark.opacity(0.25)))
                .accessibilityHidden(true)
            title(newBox ? "Plug in your new SPARC box" : "Plug in your SPARC box").padding(.top, 28)
            subtitle("Plug it in near where you park. It takes a minute to start.")
        }
    }

    @ViewBuilder private var find: some View {
        VStack(spacing: 0) {
            if manager.stage == .ready, boxPaired {
                successMark
                title("Connected").padding(.top, 24)
                subtitle(manager.savedController?.displayName ?? "Your SPARC box")
            } else if needsCode {
                icon("number", size: 44)
                title("Enter the pairing code").padding(.top, 24)
                subtitle(manager.acceptsPairingCode
                         ? "You'll find your SPARC box's code on its screen or on its label."
                         : "Enter the 64-character setup key that came with your SPARC box.")
                TextField("Pairing code", text: $code)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .multilineTextAlignment(.center)
                    .sparcFont(28, weight: .bold).monospacedDigit()
                    .padding(.vertical, 14)
                    .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color(white: 0.18)))
                    .focused($focusedField, equals: .code)
                    .padding(.top, 28)
                    .onAppear { focusedField = .code }
                    .accessibilityIdentifier("onboarding.code")
                errorLine
            } else if pairingBusy {
                OnboardingPulse(symbol: "lock.fill", animate: !reduceMotion)
                title("Connecting securely…").padding(.top, 24)
                subtitle("This only takes a few seconds.")
            } else if candidates.count > 1 {
                title(newBox ? "Which one is new?" : "Which one is yours?")
                subtitle("We found more than one SPARC box nearby. The closest one is first.")
                VStack(spacing: 10) {
                    ForEach(candidates) { device in
                        Button { manager.connect(device) } label: {
                            HStack(spacing: 14) {
                                ConnectionPiBoard(mini: true).frame(width: 34, height: 25)
                                Text(device.name).sparcFont(17, weight: .semibold)
                                Spacer()
                                Text("Connect").sparcFont(15, weight: .bold).foregroundStyle(SPARCTheme.onSpark)
                                    .padding(.horizontal, 14).frame(minHeight: 38)
                                    .background(SPARCTheme.spark, in: Capsule())
                            }
                            .padding(16).sparcSurface(radius: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(SPARCPressStyle())
                    }
                }
                .padding(.top, 24)
            } else if searching || manager.stage == .scanning {
                OnboardingPulse(symbol: "dot.radiowaves.left.and.right", animate: !reduceMotion)
                title("Looking for your SPARC box…").padding(.top, 24)
                subtitle("Keep your iPhone close to it. If iPhone asks to use Bluetooth, tap Allow.")
            } else {
                icon("questionmark", size: 44)
                title("We couldn't find it").padding(.top, 24)
                VStack(alignment: .leading, spacing: 14) {
                    bullet("bolt", "Check that the SPARC box is plugged in and its screen is on")
                    bullet("iphone.radiowaves.left.and.right", "Stand next to it with Bluetooth turned on")
                    bullet("arrow.clockwise", "Unplug it, wait 10 seconds, plug it back in, then search again")
                }
                .padding(.top, 24)
                errorLine
            }
        }
    }

    /// Every setup asks for Wi-Fi, even when the box already has a network (a box set up in one place and
    /// moved to another must be able to switch). The picker is the same one Wi-Fi & Status uses.
    @ViewBuilder private var wifi: some View {
        VStack(spacing: 0) {
            if !wifiChecked {
                OnboardingPulse(symbol: "wifi", animate: !reduceMotion)
                title("Checking Wi-Fi…").padding(.top, 24)
            } else {
                icon("wifi", size: 44)
                title("Wi-Fi").padding(.top, 24)
                subtitle("Pick the network your SPARC box should use.")
                if overHomeNetwork {
                    // Reached over the home network, so it is on Wi-Fi; networks change over Bluetooth only.
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                            .foregroundStyle(SPARCTheme.spark).frame(width: 18)
                            .accessibilityHidden(true)
                        Text("Your home network").sparcFont(15.5, weight: .semibold)
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .sparcSurface(radius: 22)
                    .padding(.top, 20)
                    .accessibilityElement(children: .combine)
                } else {
                    BoxWiFiPicker { _ in joinedWiFi() }
                        .padding(.top, 20)
                }
            }
        }
    }

    private var overHomeNetwork: Bool {
        manager.savedController != nil && manager.savedController?.bluetoothPeripheralID == nil
    }

    /// The box is on a network that reaches the internet.
    private var boxOnline: Bool {
        if overHomeNetwork { return true }
        guard let wifi = manager.controllerStatus?.wifi else { return false }
        return !wifi.needsNetwork(clockOffset: store.controllerClockOffset)
    }

    @ViewBuilder private var car: some View {
        let tesla = store.connections?.tesla
        VStack(spacing: 0) {
            if !carLoaded {
                OnboardingPulse(symbol: "car.side", animate: !reduceMotion)
                title("Getting things ready…").padding(.top, 24)
            } else if !choseTesla || tesla?.authorized != true {
                icon("car.side.fill", size: 44)
                title("Which car will you charge?").padding(.top, 24)
                subtitle(tesla?.configured == true
                         ? "Connect your Tesla so SPARC can start and stop charging for you."
                         : "You can try SPARC with its demo car now, and connect your own car later in Settings.")
                errorLine
            } else if let cars = tesla?.vehicles, !cars.isEmpty, tesla?.vehicleId == nil {
                title(cars.count > 1 ? "Which Tesla?" : "Your Tesla")
                VStack(spacing: 10) {
                    ForEach(cars) { car in
                        Button { Task { await pick(car.id) } } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "bolt.car.fill").foregroundStyle(SPARCTheme.spark)
                                Text(car.name(among: cars)).sparcFont(17, weight: .semibold)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(SPARCTheme.tertiary)
                            }
                            .padding(16).sparcSurface(radius: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(SPARCPressStyle())
                        .disabled(store.busy)
                    }
                }
                .padding(.top, 24)
            } else if tesla?.vehicleId == nil {
                OnboardingPulse(symbol: "bolt.car", animate: !reduceMotion)
                title("Finding your Tesla…").padding(.top, 24)
                errorLine
            } else if store.activeConnectionMode == .tesla {
                connectedCar
            } else {
                icon("checkmark.shield", size: 44)
                title("Approve SPARC in the Tesla app").padding(.top, 24)
                subtitle("Tesla asks you once to let SPARC start and stop charging. Tap Approve in the Tesla app, then come back here. The rest happens by itself.")
                if store.isWaitingForTeslaApproval {
                    HStack(spacing: 10) {
                        ProgressView().tint(SPARCTheme.spark)
                        Text("Waiting for Tesla's approval…").sparcFont(15, weight: .semibold)
                    }
                    .padding(.top, 24)
                }
            }
        }
    }

    /// The car as Tesla describes it: its picture, name, model and paint, and what it says right now.
    @ViewBuilder private var connectedCar: some View {
        let tesla = store.connections?.tesla
        let reading = tesla?.chargeState
        let facts = TeslaSetupFacts(tesla)
        VStack(spacing: 0) {
            ControllerVehicleView(charging: false, glow: false)
                .frame(maxWidth: 380)
                .padding(.top, 4)
            Label("Connected", systemImage: "checkmark.circle.fill")
                .sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(SPARCTheme.spark.opacity(0.12), in: Capsule())
                .padding(.top, 8)
            title(facts.carName ?? "Your Tesla").padding(.top, 12)
            if let line = carLine { subtitle(line) }
            HStack(spacing: 8) {
                if let battery = reading?.batteryPercent, battery.isFinite {
                    factChip("battery.75percent", "\(Int(battery.rounded()))%")
                }
                if let limit = facts.limitPercent { factChip("gauge.with.needle", "Limit \(limit)%") }
                if let reading { factChip(reading.pluggedIn ? "powerplug.fill" : "powerplug", reading.pluggedIn ? "Plugged in" : "Unplugged") }
            }
            .padding(.top, 20)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.carFacts")
        }
    }

    /// "Model 3 · Pearl White", from Tesla's own description of the car.
    private var carLine: String? {
        let tesla = store.connections?.tesla
        let look = tesla?.vehicles?.first(where: { $0.id == tesla?.vehicleId })?.look
        let paint = look?.exteriorColor.map { color in
            color.reduce(into: "") { text, ch in
                if ch.isUppercase, let last = text.last, last.isLowercase { text.append(" ") }
                text.append(ch)
            }
        }
        let parts = [store.profileTeslaModel?.title, paint].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func factChip(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
            Text(text).sparcFont(13, weight: .semibold).monospacedDigit()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(white: 0.09), in: Capsule())
        .overlay(Capsule().stroke(Color(white: 0.16)))
    }

    @ViewBuilder private var home: some View {
        let tesla = store.connections?.tesla
        let carName = TeslaSetupFacts(tesla).carName ?? "your Tesla"
        VStack(spacing: 0) {
            // While you type, the picture and explanation make room for the address suggestions.
            if !typingAddress {
                icon("house.fill", size: 42).padding(.bottom, 24)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            title("Where's home?")
            if !typingAddress {
                subtitle("SPARC plans charging only at home. Anywhere else, \(carName) charges as usual and SPARC stays out of the way.")
            }
            VStack(alignment: .leading, spacing: 12) {
                if tesla?.homeSet == true, !changingHome {
                    savedHome(tesla?.home)
                } else {
                    if tesla?.permissions?.location == true, !typingAddress {
                        carIsHomeOption(carName)
                        Text("or").sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.tertiary)
                            .frame(maxWidth: .infinity)
                    }
                    HomeAddressPicker(place: $homePlace, searching: $typingAddress)
                        .onChange(of: homePlace) { _, value in if value != nil { homeFromCar = false } }
                }
                if tesla?.permissions?.location == false, !typingAddress { TeslaLocationNote(carName: carName) }
            }
            .padding(.top, typingAddress ? 18 : 28)
            if let message = store.errorMessage {
                Text(message).sparcFont(13).foregroundStyle(SPARCTheme.warning)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .accessibilityIdentifier("onboarding.error")
            }
        }
    }

    private func carIsHomeOption(_ carName: String) -> some View {
        Button { homeFromCar.toggle(); if homeFromCar { homePlace = nil } } label: {
            HStack(spacing: 14) {
                Image(systemName: "car.side.fill").font(.system(size: 20)).foregroundStyle(SPARCTheme.spark)
                    .frame(width: 40, height: 40).background(SPARCTheme.spark.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(carName.prefix(1).uppercased() + carName.dropFirst()) is home right now").sparcFont(16, weight: .semibold)
                    Text("Use where it's parked").sparcFont(13).foregroundStyle(SPARCTheme.muted)
                }
                Spacer(minLength: 8)
                Image(systemName: homeFromCar ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(homeFromCar ? SPARCTheme.spark : SPARCTheme.tertiary)
            }
            .padding(16)
            .sparcSurface(radius: 20)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(homeFromCar ? SPARCTheme.spark.opacity(0.7) : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityAddTraits(homeFromCar ? .isSelected : [])
        .accessibilityIdentifier("onboarding.homeFromCar")
    }

    private func savedHome(_ saved: ControllerConnections.Tesla.Home?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "house.fill").foregroundStyle(SPARCTheme.spark).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Home saved").sparcFont(16, weight: .semibold)
                Text(saved?.label ?? "Where your Tesla was parked").sparcFont(13).foregroundStyle(SPARCTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Change") { changingHome = true; store.errorMessage = nil }
                .sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.spark)
        }
        .padding(16)
        .sparcSurface(radius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.homeSaved")
    }

    private var routine: some View {
        let facts = TeslaSetupFacts(store.activeConnectionMode == .tesla ? store.connections?.tesla : nil)
        return VStack(spacing: 0) {
            icon("clock", size: 44)
            title("Your charging routine").padding(.top, 24)
            subtitle("SPARC charges in the cheapest hours and has your car ready when you leave.")
            if routineFromTesla, !facts.isEmpty {
                Label("Filled in from your Tesla", systemImage: "sparkles")
                    .sparcFont(13, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(SPARCTheme.spark.opacity(0.12), in: Capsule())
                    .padding(.top, 18)
                    .accessibilityIdentifier("onboarding.fromTesla")
            }
            if let mode = facts.ownSchedule {
                ownScheduleNote(facts, mode: mode).padding(.top, 18)
            }
            RoutineSetupForm(plugInMinutes: $plugInMinutes, departureMinutes: $departureMinutes,
                             days: $routineDays, weekend: $routineWeekend, targetPercent: $routineTarget)
                .padding(.top, 24)
            if let message = store.errorMessage {
                Text(message).sparcFont(13).foregroundStyle(SPARCTheme.warning)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .accessibilityIdentifier("onboarding.error")
            }
        }
    }

    /// The car's own Scheduled Charging would start it at its own time, even while SPARC waits for cheaper hours.
    private func ownScheduleNote(_ facts: TeslaSetupFacts, mode: String) -> some View {
        let when = mode == "startAt" ? facts.ownStartMinutes.map { "starts charging at \(clock($0))" } ?? "starts charging at a set time"
                                     : "finishes charging by its departure time"
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SPARCTheme.warning).accessibilityHidden(true)
            Text("\(facts.carName ?? "Your Tesla") has its own Scheduled Charging on: it \(when). After setup, review the timer on SPARC’s charging screen. You can link a daily Home window as a backup.")
                .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SPARCTheme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SPARCTheme.warning.opacity(0.3)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.ownSchedule")
    }

    /// The SPARC account, optional: Continue with Apple, your name and phone, then remote access for this box.
    @ViewBuilder private var remoteQuestion: some View {
        VStack(spacing: 0) {
            if !remote.signedIn {
                icon("person.crop.circle.badge.plus", size: 42)
                title("Create your SPARC account").padding(.top, 24)
                subtitle("Alerts and remote access. Optional.")
                nearbyNote("Without an account, SPARC works only near your box.")
            } else if remote.needsProfile {
                icon("person.text.rectangle", size: 40)
                title("About you").padding(.top, 24)
                subtitle("For your SPARC account.")
                AccountDetailsForm(name: $accountName, phone: $accountPhone).padding(.top, 24)
            } else if !remote.profileLoaded || remote.supported == nil {
                ProgressView().tint(.white).padding(.top, 60)
            } else {
                icon("globe", size: 42)
                title("Turn on remote access?").padding(.top, 24)
                subtitle("Reach your SPARC box from anywhere. Locked end to end.")
                nearbyNote("Without it, SPARC works only near your box.")
            }
            errorLine
        }
    }

    private func nearbyNote(_ text: String) -> some View {
        Label(text, systemImage: "location.slash")
            .sparcFont(13).foregroundStyle(SPARCTheme.warning)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
            .accessibilityIdentifier("onboarding.nearbyOnly")
    }

    private func turnOnRemote() async {
        if await remote.turnOn(), step == .remote { go(.done) }
    }

    private func createAccount() async {
        guard await remote.saveProfile(name: accountName, phone: accountPhone) else { return }
        finishAccountStepIfDone()
    }

    /// Signed in with a name: done here unless this box can still turn on remote access.
    private func finishAccountStepIfDone() {
        guard step == .remote, remote.signedIn, remote.profileLoaded, remote.profile != nil else { return }
        if remote.supported != true || remote.isOn { go(.done) }
    }

    @ViewBuilder private var plug: some View {
        VStack(spacing: 0) {
            icon("powerplug.fill", size: 42)
            title("Add a smart plug?").padding(.top, 24)
            subtitle(store.activeConnectionMode == .tesla
                     ? "Optional. SPARC already controls your Tesla."
                     : "Optional. A Shelly Plug US Gen4 on the same Wi-Fi lets SPARC switch your charger.")
            if let plugSummary {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(SPARCTheme.spark).accessibilityHidden(true)
                    Text(plugSummary).sparcFont(16, weight: .semibold)
                    Spacer(minLength: 0)
                }
                .padding(16).sparcSurface(radius: 20).padding(.top, 24)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.plugPaired")
            } else if let waiting = plugNeedingPassword {
                VStack(alignment: .leading, spacing: 8) {
                    Text(waiting.title).sparcFont(16, weight: .semibold)
                    Text("Plug password. Sent only to your SPARC box.")
                        .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                    SecureField("Plug password", text: $plugPassword)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                        .focused($focusedField, equals: .plugPassword)
                        .padding(14)
                        .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityIdentifier("onboarding.plugPassword")
                }
                .padding(16).sparcSurface(radius: 20).padding(.top, 24)
            } else if let foundPlugs {
                if foundPlugs.isEmpty {
                    Text("No plugs found. Check it's on the same Wi-Fi, then look again.")
                        .sparcFont(13).foregroundStyle(SPARCTheme.warning)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 20)
                }
                VStack(spacing: 10) { ForEach(foundPlugs) { plugRow($0) } }.padding(.top, 20)
            }
            errorLine
        }
    }

    private func plugRow(_ plug: FoundSmartPlug) -> some View {
        Button { Task { await pairPlug(plug) } } label: {
            HStack(spacing: 14) {
                Image(systemName: "powerplug").font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(plug.supported ? SPARCTheme.spark : SPARCTheme.tertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plug.title).sparcFont(17, weight: .semibold)
                    Text(plug.supported ? plug.address : "SPARC works with the Shelly Plug US Gen4")
                        .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if plug.supported {
                    Text("Pair").sparcFont(15, weight: .bold).foregroundStyle(SPARCTheme.onSpark)
                        .padding(.horizontal, 14).frame(minHeight: 38)
                        .background(SPARCTheme.spark, in: Capsule())
                }
            }
            .padding(16).sparcSurface(radius: 20).contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .disabled(!plug.supported || store.busy || pairingPlug)
        .accessibilityLabel(plug.supported ? "Pair \(plug.title)" : "\(plug.title), not supported")
        .accessibilityIdentifier("onboarding.plug.\(plug.deviceId)")
    }

    private var done: some View {
        VStack(spacing: 0) {
            successMark
            title(OwnerName.first(ownerName).map { "You're all set, \($0)" } ?? "You're all set").padding(.top, 24)
            VStack(alignment: .leading, spacing: 16) {
                bullet("checkmark.circle.fill", "SPARC box connected")
                bullet(carSummary.symbol, carSummary.text)
                if let homeSummary { bullet("house.fill", homeSummary) }
                if routineSaved {
                    bullet("checkmark.circle.fill", "Plug in \(clock(plugInMinutes)) · Leave \(clock(departureMinutes))"
                           + (routineWeekend != nil && store.weekly.weekend != nil ? " on weekdays" : ""))
                }
                if let plugSummary { bullet("powerplug.fill", plugSummary) }
            }
            .padding(.top, 32)
        }
    }

    private var carSummary: (symbol: String, text: String) {
        if store.activeConnectionMode == .tesla { return ("checkmark.circle.fill", "\(store.chargingCarName) connected") }
        if store.isWaitingForTeslaApproval { return ("clock", "Approve SPARC in the Tesla app") }
        return ("checkmark.circle.fill", "Using the demo car")
    }

    // MARK: Buttons

    @ViewBuilder private var actions: some View {
        switch step {
        case .welcome:
            primary("Get started") { connectBox() }.accessibilityIdentifier("onboarding.start")
            Link("Privacy Policy", destination: SPARCPrivacyPolicy.url)
                .foregroundStyle(SPARCTheme.spark)
                .frame(minHeight: 44)
        case .name:
            primary("Continue") { saveName() }
                .disabled(OwnerName.clean(typedName) == nil)
                .accessibilityIdentifier("onboarding.saveName")
            quiet("Skip") { focusedField = nil; afterYou() }
        case .plugIn:
            primary("It's plugged in") { go(.find) }.accessibilityIdentifier("onboarding.pluggedIn")
        case .find:
            if needsCode {
                primary("Connect", busy: manager.isWorking) { Task { await manager.pair(setupKey: code) } }
                    .disabled(ControllerPairingCode.setupKey(for: code) == nil && code.count != 64)
                quiet("Search again") { search() }
            } else if !(searching || manager.stage == .scanning || pairingBusy || candidates.count > 1) && !boxPaired {
                primary("Search again") { search() }.accessibilityIdentifier("onboarding.search")
                if bluetoothBlocked { quiet("Open iPhone Settings") { openSettings() } }
                quiet("Other ways to connect") { manager.cancel(); showAdvanced = true }
            } else if searching || manager.stage == .scanning {
                quiet("Other ways to connect") { manager.cancel(); showAdvanced = true }
            }
        case .wifi:
            if wifiChecked {
                if boxOnline {
                    primary("Continue") { afterWiFi() }.accessibilityIdentifier("onboarding.wifiContinue")
                } else {
                    quiet("Skip for now") { afterWiFi() }.accessibilityIdentifier("onboarding.skipWiFi")
                }
            }
        case .car:
            if carLoaded {
                let tesla = store.connections?.tesla
                if !choseTesla || tesla?.authorized != true {
                    if tesla?.configured == true {
                        primary(store.teslaAuthorizationInProgress ? "Finish signing in to Tesla" : "Connect my Tesla",
                                busy: store.busy || store.teslaAuthorizationInProgress) { Task { await connectTesla() } }
                            .disabled(store.teslaAuthorizationInProgress)
                            .accessibilityIdentifier("onboarding.tesla")
                        quiet("Skip, use the demo car") { useDemoCar() }
                    } else {
                        primary("Use the demo car") { useDemoCar() }
                    }
                } else if store.activeConnectionMode == .tesla {
                    primary("Looks right") { go(.home) }.accessibilityIdentifier("onboarding.carContinue")
                } else if tesla?.vehicleId != nil {
                    if let url = tesla?.keyPairingURL {
                        primary("Open the Tesla app") {
                            if let id = tesla?.vehicleId { store.waitForTeslaApproval(of: id) }
                            openURL(url)
                        }
                        .accessibilityIdentifier("onboarding.approve")
                    }
                    quiet("Finish later") {
                        if let id = tesla?.vehicleId { store.waitForTeslaApproval(of: id) }
                        go(.home)
                    }
                } else {
                    quiet("Use the demo car instead") { useDemoCar() }
                }
            }
        case .home:
            if store.connections?.tesla.homeSet == true, !changingHome {
                primary("Continue") { afterHome() }.accessibilityIdentifier("onboarding.homeContinue")
            } else {
                primary("Save home", busy: savingHome) { Task { await saveHome() } }
                    .disabled((homePlace == nil && !homeFromCar) || savingHome)
                    .accessibilityIdentifier("onboarding.saveHome")
                quiet("Skip for now") { store.errorMessage = nil; afterHome() }
            }
        case .routine:
            primary("Save my routine", busy: store.busy) { Task { await saveRoutine() } }
                .accessibilityIdentifier("onboarding.saveRoutine")
            quiet("Skip for now") { store.errorMessage = nil; go(.plug) }
        case .plug:
            if plugSummary != nil {
                primary("Continue") { go(.done) }.accessibilityIdentifier("onboarding.plugContinue")
            } else if let waiting = plugNeedingPassword {
                primary("Pair plug", busy: pairingPlug) { Task { await pairPlug(waiting, password: plugPassword) } }
                    .disabled(plugPassword.isEmpty || pairingPlug)
                    .accessibilityIdentifier("onboarding.plugPair")
                quiet("Back") { plugNeedingPassword = nil; plugPassword = ""; store.errorMessage = nil }
            } else {
                primary(foundPlugs == nil ? "Find plugs" : "Look again", busy: store.findingPlugs) { Task { await findPlugs() } }
                    .disabled(store.findingPlugs || pairingPlug)
                    .accessibilityIdentifier("onboarding.findPlugs")
                quiet("Skip, no plug") { store.errorMessage = nil; go(.done) }
                    .accessibilityIdentifier("onboarding.skipPlug")
            }
        case .remote:
            if !remote.signedIn {
                CloudSignInButton { finishAccountStepIfDone() }
            } else if remote.needsProfile {
                primary("Create account", busy: remote.working) { Task { await createAccount() } }
                    .disabled(remote.working)
                    .accessibilityIdentifier("onboarding.createAccount")
            } else if remote.profileLoaded, remote.supported == true, !remote.isOn {
                primary("Turn on", busy: remote.working) { Task { await turnOnRemote() } }
                    .disabled(remote.working)
                    .accessibilityIdentifier("onboarding.remoteOn")
            }
            quiet("Not now") { remote.errorMessage = nil; go(.done) }
                .disabled(remote.working)
                .accessibilityIdentifier("onboarding.remoteSkip")
        case .done:
            primary("Go to Home") { onFinish() }.accessibilityIdentifier("onboarding.finish")
        }
    }

    // MARK: Flow

    private var needsCode: Bool { manager.stage == .needsKey && !manager.isWorking }
    /// The box this setup is for is paired. In a new-box setup, that is a pairing made since it opened.
    private var boxPaired: Bool {
        manager.savedController != nil && (!newBox || manager.pairingsCompleted > startingPairings)
    }
    /// Boxes nearby to choose from. A new-box setup leaves out the boxes this iPhone already has, known by their
    /// Bluetooth link or, for one paired over the home network, by the name it advertises (SPARC-XXXX).
    private var candidates: [DiscoveredController] {
        guard newBox else { return manager.devices }
        let saved = [manager.savedController].compactMap { $0 } + manager.otherControllers
        let links = Set(saved.compactMap { $0.bluetoothPeripheralID?.uppercased() })
        let names = Set(saved.map { $0.bluetoothName.uppercased() })
        return manager.devices.filter { !links.contains($0.id.uuidString.uppercased()) && !names.contains($0.name.uppercased()) }
    }
    private var pairingBusy: Bool { manager.stage == .connecting || manager.isWorking || (manager.stage == .needsKey && manager.isWorking) }
    private var bluetoothBlocked: Bool { manager.errorMessage?.contains("Bluetooth") == true }

    /// Coming back mid-setup (the app was closed after pairing) continues where it stopped.
    private func resume() {
        if catchUp {
            if step == .welcome { go(.name) }
            return
        }
        if newBox {
            guard !startingBoxRead else { return }
            startingBoxRead = true
            startingPairings = manager.pairingsCompleted
            // The box in use stays saved, to switch back to.
            manager.keepsPreviousController = true
            return
        }
        UserDefaults.standard.set(true, forKey: OnboardingState.startedKey)
        #if DEBUG
        // UI tests open one step directly: `--onboarding --onboarding-step routine`.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--uitesting"), let index = arguments.firstIndex(of: "--onboarding-step"),
           arguments.indices.contains(index + 1), let named = Step.allCases.first(where: { "\($0)" == arguments[index + 1] }) {
            if step == .welcome { go(named) }
            return
        }
        #endif
        if manager.savedController != nil, step.rawValue < Step.wifi.rawValue { go(.wifi) }
    }

    /// Setup starts with the box: plug in and pair, or straight to its Wi-Fi when this iPhone already has it.
    private func connectBox() {
        go(boxPaired ? .wifi : .plugIn)
    }

    /// Joined: the network shows with its checkmark for a moment, then setup moves on by itself.
    private func joinedWiFi() {
        Task {
            await manager.refreshStatus()
            try? await Task.sleep(for: .seconds(1.2))
            if step == .wifi { afterWiFi() }
        }
    }

    /// Then your name (once per iPhone; a second box skips it).
    private func afterWiFi() {
        if newBox { afterYou() } else { go(.name) }
    }

    /// Then the car, unless another iPhone already set this box up.
    private func afterYou() {
        if catchUp {
            go(asksHome ? .home : .done)
            return
        }
        go(boxAlreadySetUp ? .done : .car)
    }

    /// Set up from another iPhone already: charging a Tesla, with its home and a charging plan (the weekly routine or a
    /// nightly plan) saved. This iPhone then only connects, joins Wi-Fi and asks your name. The demo car never counts,
    /// and a new or reset box has no Tesla signed in, so a new owner always sees every step.
    private var boxAlreadySetUp: Bool {
        guard let connections = store.connections, !store.connectionsIsStale,
              store.weekly.enabled || store.campaign?.enabled == true else { return false }
        let tesla = connections.tesla
        return connections.activeMode == .tesla && tesla.authorized && tesla.vehicleId != nil && tesla.homeSet == true
    }

    /// The catch-up asks for home only when a Tesla is chosen and has none yet.
    private var asksHome: Bool {
        guard let tesla = store.connections?.tesla else { return false }
        return tesla.authorized == true && tesla.vehicleId != nil && tesla.homeSet != true
    }

    private func afterHome() {
        go(catchUp ? .done : .routine)
    }

    private func go(_ next: Step) {
        // Before finishing, a box that can be reached from anywhere asks once. "Not now" leaves it nearby only.
        if next == .done, step != .remote, !catchUp, RemoteAccess.isAvailable, !store.isDemo,
           !remote.signedIn || remote.needsProfile || !remote.isOn {
            go(.remote)
            return
        }
        focusedField = nil
        step = next
        switch next {
        case .find: search()
        case .wifi: Task { await checkWiFi() }
        case .car: Task { await loadCar() }
        case .name: typedName = ownerName
        case .home: store.errorMessage = nil; changingHome = false
        case .routine: loadRoutine()
        case .remote:
            remote.errorMessage = nil
            Task {
                await remote.refresh(force: true)
                if remote.signedIn, !remote.profileLoaded { await remote.refreshAccount() }
                // Signed in already, on a box too old for remote access or with it on: nothing to ask.
                finishAccountStepIfDone()
            }
        case .plug:
            store.errorMessage = nil
            foundPlugs = nil; plugNeedingPassword = nil; plugPassword = ""
            if let plug = store.connections?.smartPlug, plug.verified == true, let address = plug.address {
                plugSummary = "Smart plug at \(address) paired"
            }
        default: break
        }
    }

    private func saveName() {
        guard let name = OwnerName.clean(typedName) else { return }
        ownerName = name
        focusedField = nil
        afterYou()
    }

    private func saveHome() async {
        savingHome = true
        defer { savingHome = false }
        let place = homeFromCar ? nil : homePlace
        await store.saveTeslaHome(place)
        guard store.errorMessage == nil, step == .home else { return }
        let car = TeslaSetupFacts(store.connections?.tesla).carName ?? "your Tesla"
        homeSummary = place?.cleanLabel.map { "Home: \($0)" } ?? "Home is where \(car) is parked now"
        afterHome()
    }

    private func search() {
        code = ""
        searching = true
        manager.startScan()
        Task {
            // The scan itself ends after 15 seconds; this only drives the "Looking…" screen.
            try? await Task.sleep(for: .seconds(16))
            searching = false
        }
    }

    /// One SPARC box nearby: connect to it without asking.
    private func connectIfOnlyOne() {
        guard step == .find, candidates.count == 1, manager.stage == .scanning, let only = candidates.first else { return }
        Task {
            // Give a second box a moment to show up before choosing for the owner.
            try? await Task.sleep(for: .seconds(1.5))
            guard step == .find, manager.stage == .scanning, candidates.count == 1, candidates.first == only else { return }
            manager.connect(only)
        }
    }

    private func pairingAdvanced() {
        guard step == .find, manager.stage == .ready, boxPaired else { return }
        searching = false
        store.setDemoMode(false)
        // Nothing read from the box in use is shown as the new one's.
        if newBox { store.clearControllerState() }
        Task {
            await store.refresh()
            try? await Task.sleep(for: .seconds(1.2))
            if step == .find { go(.wifi) }
        }
    }

    /// Reads the box's network first, so the step opens on what it is connected to.
    private func checkWiFi() async {
        wifiChecked = false
        await manager.refreshStatus()
        guard step == .wifi else { return }
        wifiChecked = true
    }

    private func loadCar() async {
        carLoaded = false
        for _ in 0..<6 where store.connections == nil || store.connectionsIsStale {
            await store.refresh()
            if store.connections != nil, !store.connectionsIsStale { break }
            try? await Task.sleep(for: .seconds(1))
        }
        guard step == .car else { return }
        carLoaded = true
        if store.connections?.tesla.authorized == true { choseTesla = true; await afterTeslaSignIn() }
    }

    private func connectTesla() async {
        choseTesla = true
        await store.authorizeTesla()
        await afterTeslaSignIn()
    }

    /// After sign-in: load the cars, pick the only one, and wait on Tesla's approval if it's still needed.
    private func afterTeslaSignIn() async {
        guard store.connections?.tesla.authorized == true else { return }
        if store.connections?.tesla.vehicles?.isEmpty != false { await store.refreshTesla(); store.errorMessage = nil }
        if store.connections?.tesla.vehicleId == nil, let cars = store.connections?.tesla.vehicles, cars.count == 1 {
            await pick(cars[0].id)
        } else if let id = store.connections?.tesla.vehicleId {
            store.chooseCarProfile("tesla:" + id)
            await finishTeslaIfApproved()
        }
    }

    private func pick(_ id: String) async {
        await store.selectTeslaVehicle(id)
        guard store.connections?.tesla.vehicleId == id else { return }
        store.chooseCarProfile("tesla:" + id)
        await store.refreshTesla()
        store.errorMessage = nil
        await finishTeslaIfApproved()
    }

    /// Approved: charge with the Tesla now. Not yet: remember it, so it takes over by itself once Tesla says yes.
    private func finishTeslaIfApproved() async {
        guard step == .car, choseTesla, let id = store.connections?.tesla.vehicleId else { return }
        if store.activeConnectionMode == .tesla { teslaAdvanced(); return }
        if store.teslaKeyApproved {
            await store.useTeslaCar(id)
            teslaAdvanced()
        } else {
            store.waitForTeslaApproval(of: id)
        }
    }

    /// Connected: the car step now shows the car itself, and "Looks right" goes on to home.
    private func teslaAdvanced() {
        guard step == .car, choseTesla, store.activeConnectionMode == .tesla else { return }
        store.errorMessage = nil
    }

    private func useDemoCar() {
        store.cancelTeslaActivation()
        store.chooseCarProfile("virtual")
        store.errorMessage = nil
        go(.routine)
    }

    /// Starts from what the Pi already has: its weekly routine, and your plug-in time if you gave one before. With no
    /// routine on yet, the Tesla's own departure time and charge limit fill it in.
    private func loadRoutine() {
        store.errorMessage = nil
        let weekly = store.weekly
        departureMinutes = weekly.departureMinutes
        if !weekly.days.isEmpty { routineDays = weekly.days }
        routineTarget = [80, 90, 100].min(by: { abs($0 - weekly.targetPercent) < abs($1 - weekly.targetPercent) }) ?? 80
        routineFromTesla = false
        if !weekly.enabled, store.activeConnectionMode == .tesla {
            let facts = TeslaSetupFacts(store.connections?.tesla)
            if let departure = facts.departureMinutes { departureMinutes = departure; routineFromTesla = true }
            if let target = facts.targetChoice { routineTarget = target; routineFromTesla = true }
        }
        routineWeekend = weekly.weekend
        // The routine's own plug-in time, else the one SPARC learned or you told it before.
        if let saved = weekly.plugInMinutes { plugInMinutes = saved; return }
        if let saved = store.chargingHabits?.plugInMinutes { plugInMinutes = saved }
        Task {
            await store.refreshChargingHabits()
            if step == .routine, store.weekly.plugInMinutes == nil, let saved = store.chargingHabits?.plugInMinutes {
                plugInMinutes = saved
            }
        }
    }

    private func saveRoutine() async {
        var schedule = store.weekly
        schedule.departureMinutes = departureMinutes
        schedule.days = routineDays
        schedule.targetPercent = routineTarget
        schedule.enabled = true
        schedule.plugInMinutes = plugInMinutes
        schedule.weekend = routineWeekend
        await store.saveWeekly(schedule.readyToSave(plugInFallback: plugInMinutes))
        guard store.errorMessage == nil, step == .routine else { return }
        routineSaved = true
        go(.plug)
    }

    /// The SPARC box looks for Shelly plugs on its own Wi-Fi.
    private func findPlugs() async {
        store.errorMessage = nil
        if store.connections == nil || store.connectionsIsStale { await store.refresh() }
        guard step == .plug else { return }
        if let plugs = await store.findSmartPlugs(), step == .plug { foundPlugs = plugs }
    }

    /// Saves the plug on the box and checks it, without switching its outlet. A plug with a password asks for it first.
    private func pairPlug(_ plug: FoundSmartPlug, password: String? = nil) async {
        store.errorMessage = nil
        if plug.authRequired, (password ?? "").isEmpty {
            plugNeedingPassword = plug
            focusedField = .plugPassword
            return
        }
        guard let settings = store.connections else {
            store.errorMessage = "Connect to your SPARC box before adding a plug."
            return
        }
        pairingPlug = true
        defer { pairingPlug = false }
        focusedField = nil
        let source: VehicleDataSource = store.activeConnectionMode == .tesla ? .tesla : .virtual
        await store.saveConnectionSettings(ConnectionSettingsUpdate(mode: .smartPlug,
            smartPlug: .init(address: plug.address, vehicleSource: source), expectedRevision: settings.revision))
        guard store.errorMessage == nil, step == .plug else { return }
        await store.checkSmartPlug(password: password)
        plugPassword = ""
        guard store.errorMessage == nil, step == .plug else { return }
        if store.connections?.smartPlug.verified == true {
            plugNeedingPassword = nil
            plugSummary = "\(plug.title) paired"
        } else {
            store.errorMessage = store.connections?.smartPlug.error ?? "SPARC couldn't check the plug. Check it's on, then try again."
        }
    }

    /// Leaves a new-box setup. Before the new box is paired, the box in use reconnects by itself.
    private func close() {
        focusedField = nil
        if !boxPaired { manager.cancel() }
        manager.keepsPreviousController = true
        onFinish()
    }

    private func clock(_ minutes: Int) -> String { SPARCFormat.time(SPARCFormat.clockDate(minutes)) }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    // MARK: Pieces

    @ViewBuilder private var errorLine: some View {
        let message: String? = switch step {
        case .car: store.errorMessage.map(TeslaMessage.friendly)
        case .plug: store.errorMessage
        case .remote: remote.errorMessage
        default: manager.errorMessage
        }
        if let message {
            Text(message).sparcFont(13).foregroundStyle(SPARCTheme.warning)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
                .accessibilityIdentifier("onboarding.error")
        }
    }

    private var successMark: some View {
        ZStack {
            Circle().fill(SPARCTheme.spark).shadow(color: SPARCTheme.spark.opacity(0.3), radius: 20)
            Image(systemName: "checkmark").font(.system(size: 46, weight: .bold)).foregroundStyle(SPARCTheme.onSpark)
        }
        .frame(width: 104, height: 104)
        .accessibilityHidden(true)
    }

    private func icon(_ name: String, size: CGFloat, diameter: CGFloat = 104) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
            .frame(width: diameter, height: diameter)
            .background(SPARCTheme.spark.opacity(0.10), in: Circle())
            .overlay(Circle().stroke(SPARCTheme.spark.opacity(0.25)))
            .accessibilityHidden(true)
    }

    private func title(_ text: String) -> some View {
        Text(text).sparcFont(30, weight: .bold).tracking(-0.8)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func subtitle(_ text: String) -> some View {
        Text(text).sparcFont(16).foregroundStyle(SPARCTheme.muted)
            .multilineTextAlignment(.center).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
                .frame(width: 26).accessibilityHidden(true)
            Text(text).sparcFont(16).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func primary(_ title: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
        SPARCActionButton(title: title, kind: .primary, height: 58, busy: busy, action: action)
            .shadow(color: SPARCTheme.spark.opacity(0.25), radius: 14, y: 8)
    }

    private func quiet(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
    }
}

extension View {
    /// The guided setup for another SPARC box, over the whole screen: the same steps as the first launch.
    func newBoxSetup(isPresented: Binding<Bool>, store: AppStore, manager: ProvisioningManager) -> some View {
        fullScreenCover(isPresented: isPresented) {
            NewBoxSetupContent(isPresented: isPresented, store: store, manager: manager)
        }
    }
}

/// Hands the setup cover the same remote-access state as the rest of the app.
private struct NewBoxSetupContent: View {
    let isPresented: Binding<Bool>
    let store: AppStore
    let manager: ProvisioningManager
    @EnvironmentObject private var remote: RemoteAccess

    var body: some View {
        OnboardingView(newBox: true) { isPresented.wrappedValue = false }
            .environmentObject(store)
            .environmentObject(manager)
            .environmentObject(remote)
    }
}

/// A calm "working on it" mark: a symbol with a slow ring, or a still ring with Reduce Motion.
private struct OnboardingPulse: View {
    let symbol: String
    let animate: Bool
    @State private var on = false

    var body: some View {
        ZStack {
            Circle().stroke(SPARCTheme.spark.opacity(0.18), lineWidth: 2)
                .scaleEffect(on ? 1.25 : 0.85).opacity(on ? 0 : 1)
            Circle().fill(SPARCTheme.spark.opacity(0.10))
            Image(systemName: symbol).font(.system(size: 40, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
        }
        .frame(width: 104, height: 104)
        .onAppear {
            guard animate else { return }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { on = true }
        }
        .accessibilityHidden(true)
    }
}
