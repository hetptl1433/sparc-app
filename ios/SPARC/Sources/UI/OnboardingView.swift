import SwiftUI
import UIKit

/// Whether this iPhone has finished first-time setup.
enum OnboardingState {
    static let doneKey = "sparc.onboarding.done.v1"
    static let startedKey = "sparc.onboarding.started.v1"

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

    /// Setup shows until it is finished. UI tests open straight to Home unless they ask for setup with `--onboarding`.
    static func shows(done: Bool, demo: Bool, arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        #if DEBUG
        if arguments.contains("--uitesting") { return arguments.contains("--onboarding") }
        #endif
        return !done && !demo
    }
}

/// First launch: one step per screen, one obvious button, and everything technical done by itself.
/// Welcome → plug in → find and pair the SPARC box → its Wi-Fi (only if it has none) → the car → done.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, plugIn, find, wifi, car, done }

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onFinish: () -> Void

    @State private var step: Step = .welcome
    @State private var code = ""
    @State private var searching = false
    @State private var wifiChecked = false
    @State private var network: ControllerWiFiNetwork?
    @State private var typedNetwork = ""
    @State private var wifiPassword = ""
    @State private var carLoaded = false
    @State private var choseTesla = false
    @State private var showAdvanced = false
    @FocusState private var focusedField: Field?

    private enum Field { case code, network, password }

    var body: some View {
        VStack(spacing: 0) {
            progress.padding(.top, 12)
            ScrollView {
                VStack(spacing: 0) { content }
                    .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 24)
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: 10) { actions }
                .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 16)
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background { ConnectionAmbientGlow(color: SPARCTheme.spark.opacity(step == .done ? 0.22 : 0.10), top: 90) }
        .background(SPARCTheme.background.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .tint(SPARCTheme.spark)
        .animation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion), value: step)
        .onAppear(perform: resume)
        .onChange(of: manager.stage) { _, _ in pairingAdvanced() }
        .onChange(of: manager.devices) { _, devices in connectIfOnlyOne(devices) }
        // Bluetooth off or not allowed ends the search at once, with the reason and a way to fix it.
        .onChange(of: manager.errorMessage) { _, message in if step == .find, message != nil { searching = false } }
        .onChange(of: manager.savedController?.deviceID) { _, _ in pairingAdvanced() }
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

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach([Step.plugIn, .find, .wifi, .car], id: \.self) { item in
                Capsule()
                    .fill(item.rawValue <= step.rawValue ? SPARCTheme.spark : Color(white: 0.18))
                    .frame(width: item == step ? 26 : 8, height: 8)
            }
        }
        .opacity(step == .welcome || step == .done ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel("Setup step \(max(1, min(4, step.rawValue))) of 4")
    }

    // MARK: Screens

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: welcome
        case .plugIn: plugIn
        case .find: find
        case .wifi: wifi
        case .car: car
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            icon("bolt.car.fill", size: 54)
            title("Welcome to SPARC").padding(.top, 28)
            subtitle("Pair your SPARC box to manage home charging.")
            VStack(alignment: .leading, spacing: 18) {
                bullet("dollarsign.circle", "Explore a charging plan based on ComEd hourly rates")
                bullet("alarm", "Set a weekly routine for the virtual car")
                bullet("bolt.car", "Connect a compatible Tesla for manual controls")
            }
            .padding(.top, 36)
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
            title("Plug in your SPARC box").padding(.top, 28)
            subtitle("Plug it into power near where you park, and keep your iPhone close by. It takes about a minute to start up.")
        }
    }

    @ViewBuilder private var find: some View {
        VStack(spacing: 0) {
            if manager.stage == .ready, manager.savedController != nil {
                successMark
                title("Connected").padding(.top, 24)
                subtitle(manager.savedController?.displayName ?? "Your SPARC box")
            } else if needsCode {
                icon("number", size: 44)
                title("Enter the pairing code").padding(.top, 24)
                subtitle("You'll find it on your SPARC box's screen or on its label.")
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
            } else if manager.devices.count > 1 {
                title("Which one is yours?")
                subtitle("We found more than one SPARC box nearby. The closest one is first.")
                VStack(spacing: 10) {
                    ForEach(manager.devices) { device in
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

    @ViewBuilder private var wifi: some View {
        VStack(spacing: 0) {
            if !wifiChecked {
                OnboardingPulse(symbol: "wifi", animate: !reduceMotion)
                title("Checking its internet…").padding(.top, 24)
                subtitle("SPARC uses the internet to see today's electricity prices.")
            } else {
                icon("wifi", size: 44)
                title("Connect it to Wi-Fi").padding(.top, 24)
                subtitle("Choose your home Wi-Fi so SPARC can see electricity prices. Your password goes straight to the box, encrypted.")
                if let notice = manager.wifiNotice {
                    Text(notice).sparcFont(13).foregroundStyle(SPARCTheme.muted)
                        .multilineTextAlignment(.center).padding(.top, 12)
                }
                if network == nil {
                    VStack(spacing: 0) {
                        ForEach(manager.wifiNetworks) { item in
                            Button { network = item; focusedField = .password } label: {
                                HStack {
                                    Image(systemName: "wifi").foregroundStyle(SPARCTheme.spark)
                                    Text(item.ssid).sparcFont(16, weight: .semibold)
                                    Spacer()
                                    Image(systemName: "lock.fill").font(.system(size: 12)).foregroundStyle(SPARCTheme.tertiary)
                                }
                                .padding(.vertical, 14).padding(.horizontal, 16).contentShape(Rectangle())
                            }
                            .buttonStyle(SPARCPressStyle())
                            Rectangle().fill(Color(white: 0.11)).frame(height: 1)
                        }
                        TextField("Other network name", text: $typedNetwork)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focusedField, equals: .network)
                            .padding(.vertical, 14).padding(.horizontal, 16)
                    }
                    .sparcSurface(radius: 20)
                    .padding(.top, 20)
                }
                if network != nil || !typedNetwork.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        if let network {
                            HStack {
                                Text(network.ssid).sparcFont(16, weight: .semibold)
                                Spacer()
                                Button("Change") { self.network = nil; wifiPassword = "" }.foregroundStyle(SPARCTheme.spark)
                            }
                        }
                        SecureField("Wi-Fi password", text: $wifiPassword)
                            .textContentType(.password)
                            .focused($focusedField, equals: .password)
                            .padding(14)
                            .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(16).sparcSurface(radius: 20).padding(.top, 12)
                }
            }
        }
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
                successMark
                title("Your Tesla is connected").padding(.top, 24)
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

    private var done: some View {
        VStack(spacing: 0) {
            successMark
            title("You're all set").padding(.top, 24)
            subtitle(store.activeConnectionMode == .tesla
                     ? "Start or stop charging and set a charge limit from Home."
                     : "Open Home to see your virtual car and charging plan.")
            VStack(alignment: .leading, spacing: 16) {
                bullet("checkmark.circle.fill", (manager.savedController?.displayName).map { "\($0) connected" } ?? "SPARC box connected")
                bullet(carSummary.symbol, carSummary.text)
            }
            .padding(.top, 32)
        }
    }

    private var carSummary: (symbol: String, text: String) {
        if store.activeConnectionMode == .tesla { return ("checkmark.circle.fill", "Charging your \(store.chargingCarName)") }
        if store.isWaitingForTeslaApproval { return ("clock", "Your Tesla takes over as soon as you approve SPARC in the Tesla app") }
        return ("checkmark.circle.fill", "Using the demo car. Connect your own car any time in Settings")
    }

    // MARK: Buttons

    @ViewBuilder private var actions: some View {
        switch step {
        case .welcome:
            primary("Get started") { start() }.accessibilityIdentifier("onboarding.start")
            Link("Privacy Policy", destination: SPARCPrivacyPolicy.url)
                .foregroundStyle(SPARCTheme.spark)
                .frame(minHeight: 44)
        case .plugIn:
            primary("It's plugged in") { go(.find) }.accessibilityIdentifier("onboarding.pluggedIn")
        case .find:
            if needsCode {
                primary("Connect", busy: manager.isWorking) { Task { await manager.pair(setupKey: code) } }
                    .disabled(ControllerPairingCode.setupKey(for: code) == nil && code.count != 64)
                quiet("Search again") { search() }
            } else if !(searching || manager.stage == .scanning || pairingBusy || manager.devices.count > 1) && manager.savedController == nil {
                primary("Search again") { search() }.accessibilityIdentifier("onboarding.search")
                if bluetoothBlocked { quiet("Open iPhone Settings") { openSettings() } }
                quiet("Other ways to connect") { manager.cancel(); showAdvanced = true }
            } else if searching || manager.stage == .scanning {
                quiet("Other ways to connect") { manager.cancel(); showAdvanced = true }
            }
        case .wifi:
            if wifiChecked {
                let name = network?.ssid ?? typedNetwork.trimmingCharacters(in: .whitespaces)
                primary(manager.statusWorking ? "Joining…" : "Join Wi-Fi", busy: manager.statusWorking) {
                    Task {
                        focusedField = nil
                        if await manager.configureWiFi(ssid: name, password: wifiPassword) { go(.car) }
                    }
                }
                .disabled(name.isEmpty || wifiPassword.count < 8 || manager.statusWorking)
                quiet("Skip for now") { go(.car) }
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
                    primary("Continue") { go(.done) }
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
                        go(.done)
                    }
                } else {
                    quiet("Use the demo car instead") { useDemoCar() }
                }
            }
        case .done:
            primary("Go to Home") { onFinish() }.accessibilityIdentifier("onboarding.finish")
        }
    }

    // MARK: Flow

    private var needsCode: Bool { manager.stage == .needsKey && !manager.isWorking }
    private var pairingBusy: Bool { manager.stage == .connecting || manager.isWorking || (manager.stage == .needsKey && manager.isWorking) }
    private var bluetoothBlocked: Bool { manager.errorMessage?.contains("Bluetooth") == true }

    /// Coming back mid-setup (the app was closed after pairing) continues where it stopped.
    private func resume() {
        UserDefaults.standard.set(true, forKey: OnboardingState.startedKey)
        if manager.savedController != nil, step.rawValue < Step.wifi.rawValue { go(.wifi) }
    }

    private func start() {
        go(manager.savedController != nil ? .wifi : .plugIn)
    }

    private func go(_ next: Step) {
        focusedField = nil
        step = next
        switch next {
        case .find: search()
        case .wifi: Task { await checkWiFi() }
        case .car: Task { await loadCar() }
        default: break
        }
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
    private func connectIfOnlyOne(_ devices: [DiscoveredController]) {
        guard step == .find, devices.count == 1, manager.stage == .scanning, let only = devices.first else { return }
        Task {
            // Give a second box a moment to show up before choosing for the owner.
            try? await Task.sleep(for: .seconds(1.5))
            guard step == .find, manager.stage == .scanning, manager.devices.count == 1, manager.devices.first == only else { return }
            manager.connect(only)
        }
    }

    private func pairingAdvanced() {
        guard step == .find, manager.stage == .ready, manager.savedController != nil else { return }
        searching = false
        store.setDemoMode(false)
        Task {
            await store.refresh()
            try? await Task.sleep(for: .seconds(1.2))
            if step == .find { go(.wifi) }
        }
    }

    /// Wi-Fi is asked for only when the box is offline and able to join a network now.
    private func checkWiFi() async {
        wifiChecked = false
        await manager.refreshStatus()
        guard step == .wifi else { return }
        let wifi = manager.controllerStatus?.wifi
        guard let wifi, !wifi.connected, wifi.canSetUp else { go(.car); return }
        wifiChecked = true
        await manager.scanWiFi()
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

    private func teslaAdvanced() {
        guard step == .car, choseTesla, store.activeConnectionMode == .tesla else { return }
        store.errorMessage = nil
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if step == .car { go(.done) }
        }
    }

    private func useDemoCar() {
        store.cancelTeslaActivation()
        store.chooseCarProfile("virtual")
        store.errorMessage = nil
        go(.done)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    // MARK: Pieces

    @ViewBuilder private var errorLine: some View {
        if let message = step == .car ? store.errorMessage.map(TeslaMessage.friendly) : manager.errorMessage {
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

    private func icon(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
            .frame(width: 104, height: 104)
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
