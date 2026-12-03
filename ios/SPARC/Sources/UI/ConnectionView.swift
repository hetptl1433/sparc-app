import SwiftUI

/// Tesla for an owner: connect one or more Tesla accounts, see every car, approve SPARC once in the Tesla app,
/// and remove an account. Choosing which car SPARC charges is the "Charging with" switcher, which always asks first.
struct TeslaConnectionSetupView: View {
    private enum CheckState { case idle, checking, done, failed }

    @EnvironmentObject private var store: AppStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmRemove = false
    @State private var removingAccount: ControllerConnections.Tesla.Account?
    @State private var checkState = CheckState.idle
    @State private var awaitingApproval = false
    @State private var editingHome = false

    private var tesla: ControllerConnections.Tesla? { store.connections?.tesla }
    private var connected: Bool { tesla?.authorized == true }
    private var cars: [ControllerConnections.Tesla.Vehicle] { tesla?.vehicles ?? [] }
    private var selectedCar: ControllerConnections.Tesla.Vehicle? { cars.first { $0.id == tesla?.vehicleId } }
    private var teslaActive: Bool { store.activeConnectionMode == .tesla }
    private var unavailable: Bool { store.busy || store.connectionsIsStale || store.isDemo || checkState == .checking }

    var body: some View {
        ScrollView { pageContent }
        .background(SPARCTheme.background).scrollIndicators(.hidden)
        .navigationTitle("Tesla").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editingHome) { HomeAddressSheet() }
        .task {
            await store.refresh()
            if connected { await check() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from approving SPARC in the Tesla app: look again without another tap.
            guard phase == .active, awaitingApproval else { return }
            awaitingApproval = false
            Task { await check() }
        }
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                Text("Tesla").sparcFont(30, weight: .bold).accessibilityAddTraits(.isHeader)
                SPARCInfoButton("Tesla approval") {
                    Text("Tesla asks you to approve SPARC once in the Tesla app. Approve it there, then come back and tap “I’ve approved it”.")
                    Text("Until a car approves SPARC, the virtual car charges. Nothing starts or stops when you switch cars.")
                }
                Spacer(minLength: 0)
            }
            if store.connectionsIsStale { offlineNotice }
            if let tesla {
                if !tesla.configured {
                    notice("Tesla isn't available on this SPARC controller yet.")
                } else if !tesla.authorized && store.teslaAccounts.isEmpty {
                    connectCard
                } else {
                    if store.teslaHoldsSeveralAccounts { accountsCard } else { accountCard }
                    if tesla.authorized { carCard }
                    if selectedCar != nil {
                        approvalCard
                        homeAndWakeCard
                    }
                }
            } else if !store.connectionsIsStale {
                notice("Connect to your SPARC controller to set up Tesla.")
            }
            feedback
        }
        .padding(16).padding(.bottom, 24)
        .frame(maxWidth: 640).frame(maxWidth: .infinity)
    }

    private var offlineNotice: some View {
        card {
            Label("Can't reach your SPARC controller", systemImage: "wifi.slash")
                .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.warning)
            Button("Try again") { Task { await store.refresh(); if connected { await check() } } }
                .disabled(store.busy).foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
        }
    }

    private var connectCard: some View {
        card {
            Image(systemName: "bolt.car").font(.system(size: 28, weight: .semibold)).foregroundStyle(SPARCTheme.spark)
                .accessibilityHidden(true)
            Text("Connect your Tesla").sparcFont(20, weight: .semibold).accessibilityAddTraits(.isHeader)
            SPARCActionButton(title: store.teslaAuthorizationInProgress ? "Finish signing in to Tesla" : "Connect Tesla",
                              symbol: "arrow.up.right", kind: .primary, height: 52,
                              busy: store.busy || store.teslaAuthorizationInProgress) {
                Task { await connect() }
            }
            .disabled(unavailable || store.teslaAuthorizationInProgress)
            .accessibilityIdentifier("tesla.connect")
        }
    }

    private var accountCard: some View {
        card {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(SPARCTheme.spark)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tesla account connected").sparcFont(17, weight: .semibold)
                    Text(selectedCar.map { "Car: \(name($0))" } ?? "Pick your car below")
                        .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("tesla.account")
            HStack(spacing: 10) {
                SPARCActionButton(title: "Switch account", symbol: "arrow.left.arrow.right", kind: .tinted, height: 46) {
                    Task { await switchAccount() }
                }
                .disabled(unavailable || store.teslaAuthorizationInProgress)
                .accessibilityIdentifier("tesla.switchAccount")
                SPARCActionButton(title: "Remove", symbol: "xmark", kind: .danger, height: 46) { confirmRemove = true }
                    .disabled(unavailable)
                    .accessibilityIdentifier("tesla.remove")
                    // On the button itself, so on a large iPhone or iPad the question points at what was tapped.
                    .confirmationDialog("Remove Tesla?", isPresented: $confirmRemove, titleVisibility: .visible) {
                        Button("Remove Tesla", role: .destructive) { Task { await store.disconnectTesla(); checkState = .idle } }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(teslaActive ? "SPARC switches to the virtual car and forgets your Tesla sign-in. Nothing changes on your car."
                             : "SPARC forgets your Tesla sign-in. Nothing changes on your car.")
                    }
            }
        }
    }

    /// A Pi that holds several Tesla accounts: each with its cars, a way back in when its sign-in lapsed, and Remove.
    private var accountsCard: some View {
        card {
            Text(store.teslaAccounts.count > 1 ? "Tesla accounts" : "Tesla account")
                .sparcFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
            ForEach(store.teslaAccounts) { account in accountRow(account) }
            SPARCActionButton(title: store.teslaAuthorizationInProgress ? "Finish signing in to Tesla" : "Add another Tesla account",
                              symbol: "plus", kind: .tinted, height: 46,
                              busy: store.teslaAuthorizationInProgress) {
                Task { await addAccount() }
            }
            .disabled(unavailable || store.teslaAuthorizationInProgress)
            .accessibilityIdentifier("tesla.addAccount")
        }
    }

    private func accountRow(_ account: ControllerConnections.Tesla.Account) -> some View {
        HStack(spacing: 12) {
            Image(systemName: account.authorized ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 20)).foregroundStyle(account.authorized ? SPARCTheme.spark : SPARCTheme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.label).sparcFont(16, weight: .semibold)
                Text(accountSubtitle(account)).sparcFont(13)
                    .foregroundStyle(account.authorized ? SPARCTheme.muted : SPARCTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("tesla.account.\(account.id)")
            Spacer(minLength: 8)
            if !account.authorized {
                Button("Sign in") { Task { await addAccount() } }
                    .disabled(unavailable || store.teslaAuthorizationInProgress)
                    .foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
                    .accessibilityLabel("Sign in to \(account.label) again")
                    .accessibilityIdentifier("tesla.signInAgain.\(account.id)")
            }
            Button { removingAccount = account } label: {
                Image(systemName: "xmark.circle").font(.system(size: 20)).foregroundStyle(SPARCTheme.muted)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(SPARCPressStyle())
            .disabled(unavailable)
            .accessibilityLabel("Remove \(account.label)")
            .accessibilityIdentifier("tesla.removeAccount.\(account.id)")
            .confirmationDialog("Remove \(account.label)?",
                                isPresented: Binding(get: { removingAccount?.id == account.id }, set: { if !$0 { removingAccount = nil } }),
                                titleVisibility: .visible) {
                Button("Remove account", role: .destructive) {
                    Task { await store.removeTeslaAccount(account.id); checkState = .idle; if connected { await check() } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(teslaActive && (tesla?.accountId == account.id || store.teslaAccounts.count == 1)
                     ? "SPARC switches to the virtual car and forgets this sign-in."
                     : "SPARC forgets this sign-in and its cars.")
            }
        }
    }

    private func accountSubtitle(_ account: ControllerConnections.Tesla.Account) -> String {
        if !account.authorized { return "Sign in again to see this account's cars" }
        if account.error != nil { return "Couldn't reach Tesla for this account" }
        let names = cars.filter { $0.accountId == account.id }.map { name($0) }
        let inUse = teslaActive && tesla?.accountId == account.id ? " · Charging" : ""
        switch names.count {
        case 0: return account.vehicleCount == 0 ? "No cars on this account" : "\(account.vehicleCount) car\(account.vehicleCount == 1 ? "" : "s")"
        case 1, 2: return names.joined(separator: ", ") + inUse
        default: return "\(names[0]) and \(names.count - 1) more" + inUse
        }
    }

    private struct CarGroup: Identifiable {
        let id: String
        let title: String?
        let cars: [ControllerConnections.Tesla.Vehicle]
    }

    /// Cars grouped by account when there are several accounts, so an owner can tell where each one comes from.
    private var carGroups: [CarGroup] {
        let accounts = store.teslaAccounts
        guard accounts.count > 1 else { return [CarGroup(id: "all", title: nil, cars: cars)] }
        var groups = accounts.compactMap { account -> CarGroup? in
            let owned = cars.filter { $0.accountId == account.id }
            return owned.isEmpty ? nil : CarGroup(id: account.id, title: account.label, cars: owned)
        }
        let known = Set(accounts.map(\.id))
        let other = cars.filter { $0.accountId.map { !known.contains($0) } ?? true }
        if !other.isEmpty { groups.append(CarGroup(id: "other", title: "Other", cars: other)) }
        return groups
    }

    private var carCard: some View {
        card {
            Text(cars.count > 1 ? "Your cars" : "Your car").sparcFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
            if !cars.isEmpty {
                ForEach(carGroups) { group in
                    if let title = group.title {
                        Text(title.uppercased()).sparcFont(11, weight: .bold).tracking(0.6).foregroundStyle(SPARCTheme.tertiary)
                            .padding(.top, 4).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.cars) { car in carRow(car) }
                }
            } else if store.connectionsIsStale {
                Text("Reconnect to see your car.").sparcFont(14).foregroundStyle(SPARCTheme.muted)
            } else if checkState == .done {
                Text(store.teslaAccounts.count > 1 ? "No cars on these Tesla accounts" : "No cars on this Tesla account")
                    .sparcFont(16, weight: .semibold)
                    .accessibilityIdentifier("tesla.carsMessage")
                SPARCActionButton(title: store.teslaHoldsSeveralAccounts ? "Add another account" : "Switch account",
                                  symbol: store.teslaHoldsSeveralAccounts ? "plus" : "arrow.left.arrow.right", kind: .primary, height: 50) {
                    Task { if store.teslaHoldsSeveralAccounts { await addAccount() } else { await switchAccount() } }
                }
                .disabled(unavailable)
                .accessibilityIdentifier("tesla.noCarsSwitchAccount")
                checkAgainButton
            } else if checkState == .failed {
                Text("Couldn't load your cars from Tesla.").sparcFont(14).foregroundStyle(SPARCTheme.warning)
                    .accessibilityIdentifier("tesla.carsMessage")
                checkAgainButton
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Finding your cars…").sparcFont(14).foregroundStyle(SPARCTheme.muted)
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("tesla.carsMessage")
            }
        }
    }

    private var checkAgainButton: some View {
        Button("Check again") { Task { await check() } }
            .disabled(unavailable).foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
            .accessibilityIdentifier("tesla.loadCars")
    }

    private func carRow(_ car: ControllerConnections.Tesla.Vehicle) -> some View {
        let isSelected = car.id == tesla?.vehicleId
        return Button { Task { await choose(car) } } label: {
            HStack(spacing: 12) {
                Image(systemName: "car.side.fill").foregroundStyle(isSelected ? SPARCTheme.spark : SPARCTheme.muted)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name(car)).sparcFont(16, weight: .semibold).foregroundStyle(.white)
                    Text(isSelected ? carStatus : "Tap to use this car").sparcFont(13).foregroundStyle(SPARCTheme.muted)
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? SPARCTheme.spark : SPARCTheme.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .disabled(unavailable)
        .accessibilityIdentifier("tesla.car.\(car.id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var carStatus: String {
        guard let reading = tesla?.chargeState else { return "Selected" }
        return "\(Int(reading.batteryPercent.rounded()))% · \(reading.pluggedIn ? "Plugged in" : "Not plugged in")"
    }

    @ViewBuilder private var approvalCard: some View {
        if store.teslaKeyApproved {
            Label("SPARC can start and stop charging", systemImage: "checkmark.shield.fill")
                .sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16).sparcSurface(radius: 20)
                .accessibilityIdentifier("tesla.ready")
        } else if checkState == .done, tesla?.error == nil {
            card {
                Text("Allow charging control").sparcFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
                if let url = tesla?.keyPairingURL {
                    SPARCActionButton(title: "Approve in Tesla app", symbol: "arrow.up.right", kind: .primary, height: 50) {
                        awaitingApproval = true
                        store.watchTeslaApproval()
                        openURL(url)
                    }
                    .disabled(unavailable)
                    .accessibilityIdentifier("tesla.approveKey")
                }
                Button("I've approved it") { Task { await check() } }
                    .disabled(unavailable).foregroundStyle(SPARCTheme.spark).frame(minHeight: 44)
                    .accessibilityIdentifier("tesla.checkApproval")
            }
        }
    }

    /// Location (is the car home?) and waking are Tesla permissions the owner may have left out at sign-in.
    @ViewBuilder private var homeAndWakeCard: some View {
        if let tesla, tesla.authorized, let permissions = tesla.permissions, let car = selectedCar {
            card {
                Text("Home and waking").sparcFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
                permissionRow(permissions.location, title: "Location",
                              on: "SPARC can tell when your Tesla is home.",
                              off: "Off. SPARC can't tell whether your Tesla is home.")
                    .accessibilityIdentifier("tesla.permission.location")
                permissionRow(permissions.wake, title: "Waking",
                              on: "SPARC wakes your Tesla before a command you tap.",
                              off: "Off. Wake your car in the Tesla app before you tap a command.")
                    .accessibilityIdentifier("tesla.permission.wake")
                if !permissions.location || !permissions.wake {
                    SPARCActionButton(title: store.teslaAuthorizationInProgress ? "Finish signing in to Tesla" : "Allow in Tesla",
                                      symbol: "arrow.up.right", kind: .tinted, height: 46,
                                      busy: store.teslaAuthorizationInProgress) {
                        Task { await store.authorizeTesla(freshSignIn: true); if connected { await check() } }
                    }
                    .disabled(unavailable || store.teslaAuthorizationInProgress)
                    .accessibilityIdentifier("tesla.allowMore")
                    Text("Sign in with the Tesla account that has \(name(car)) and allow Vehicle Location and Vehicle Commands. Tesla groups waking with unlocking and remote start in Vehicle Commands; SPARC only ever uses it to wake the car.")
                        .sparcFont(12).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                homeRow(tesla, location: permissions.location)
            }
        }
    }

    private func permissionRow(_ allowed: Bool, title: String, on: String, off: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: allowed ? "checkmark.circle.fill" : "minus.circle")
                .font(.system(size: 18)).foregroundStyle(allowed ? SPARCTheme.spark : SPARCTheme.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).sparcFont(15, weight: .semibold)
                Text(allowed ? on : off).sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(allowed ? "Allowed" : "Not allowed")
    }

    @ViewBuilder private func homeRow(_ tesla: ControllerConnections.Tesla, location: Bool) -> some View {
        Rectangle().fill(SPARCTheme.line).frame(height: 1)
        if tesla.homeSet == true {
            // The address gets the full width; the two buttons sit under it.
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "house.fill").foregroundStyle(SPARCTheme.spark).frame(width: 22)
                        .padding(.top, 1).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tesla.home?.label ?? "Home saved").sparcFont(15, weight: .semibold)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(location ? homeStatus(tesla.chargeState) : "Allow Location to let SPARC tell when your Tesla is home.")
                            .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("tesla.home")
                HStack(spacing: 22) {
                    Button("Change") { editingHome = true }
                        .disabled(unavailable).frame(minHeight: 44)
                        .accessibilityIdentifier("tesla.changeHome")
                    Button(store.pendingTeslaAction == .clearHome ? "Forgetting…" : "Forget") { Task { await store.teslaAction(.clearHome) } }
                        .disabled(unavailable).frame(minHeight: 44)
                        .accessibilityIdentifier("tesla.clearHome")
                }
                .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                .padding(.leading, 34)
            }
        } else {
            if location {
                SPARCActionButton(title: store.pendingTeslaAction == .setHome ? "Saving…" : "Set home to where your Tesla is now",
                                  symbol: "house", kind: .primary, height: 48, busy: store.pendingTeslaAction == .setHome) {
                    Task { await store.teslaAction(.setHome) }
                }
                .disabled(unavailable)
                .accessibilityIdentifier("tesla.setHome")
            }
            SPARCActionButton(title: "Enter your home address", symbol: "magnifyingglass",
                              kind: location ? .tinted : .primary, height: 46) { editingHome = true }
                .disabled(unavailable)
                .accessibilityIdentifier("tesla.homeAddress")
            Text("The spot stays on your SPARC box; the app only learns whether the car is home.")
                .sparcFont(12).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func homeStatus(_ reading: ControllerConnections.Tesla.ChargeState?) -> String {
        switch reading?.atHome {
        case true?: return "Your Tesla is home now."
        case false?: return reading?.homeDistanceMeters.map { "Your Tesla is about \(SPARCFormat.distance(meters: $0)) away." } ?? "Your Tesla is away."
        case nil: return reading?.asleep == true ? "Your Tesla is asleep; SPARC checks again when it wakes." : "SPARC checks each time it reads your Tesla."
        }
    }

    @ViewBuilder private var feedback: some View {
        if let error = store.errorMessage ?? tesla?.error {
            Text(TeslaMessage.friendly(error)).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("tesla.error")
        }
    }

    private func connect() async {
        await store.authorizeTesla()
        if connected { await check() }
    }

    private func switchAccount() async {
        await store.switchTeslaAccount()
        if connected { await check() }
    }

    private func addAccount() async {
        await store.addTeslaAccount()
        if connected { await check() }
    }

    /// Asks Tesla for the account's cars and whether SPARC is approved. One car is chosen for the owner.
    private func check() async {
        guard !store.connectionsIsStale, !store.isDemo, connected else { return }
        checkState = .checking
        await store.refreshTesla()
        if store.errorMessage == nil, tesla?.vehicleId == nil, cars.count == 1 {
            await store.selectTeslaVehicle(cars[0].id)
        }
        checkState = store.errorMessage == nil ? .done : .failed
    }

    private func choose(_ car: ControllerConnections.Tesla.Vehicle) async {
        guard car.id != tesla?.vehicleId else { return }
        // While a Tesla charges, switching goes through the virtual car on the Pi; useTeslaCar does that.
        if teslaActive { await store.useTeslaCar(car.id) } else { await store.selectTeslaVehicle(car.id) }
        checkState = store.errorMessage == nil ? .done : .failed
    }

    private func name(_ car: ControllerConnections.Tesla.Vehicle) -> String { car.name(among: cars) }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).sparcSurface(radius: 20)
    }

    private func notice(_ text: String) -> some View {
        Text(text).sparcFont(14).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
    }
}

/// "Charging with": one place to move Home and charging controls between the virtual car and each of the
/// owner's Teslas. Switching never starts or stops charging, and each car keeps its own history.
struct ChargingCarSwitcher: View {
    private enum Choice: Equatable {
        case virtual
        case tesla(ControllerConnections.Tesla.Vehicle)
    }

    @EnvironmentObject private var store: AppStore
    var offersTeslaSetup = true
    /// False shows only the Tesla SPARC has chosen, for screens that list the cars themselves.
    var listsEveryTesla = true
    @State private var failure: String?

    private var tesla: ControllerConnections.Tesla? { store.connections?.tesla }
    private var allTeslas: [ControllerConnections.Tesla.Vehicle] { tesla?.authorized == true ? tesla?.vehicles ?? [] : [] }
    private var teslaCars: [ControllerConnections.Tesla.Vehicle] {
        listsEveryTesla ? allTeslas : allTeslas.filter { $0.id == tesla?.vehicleId }
    }
    private var virtualName: String { "Virtual \(store.connections?.virtual.model.title ?? "car")" }
    private var unavailable: Bool { store.busy || store.connectionsIsStale || store.isDemo || store.connections == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("CAR PROFILES").sparcFont(11, weight: .bold).tracking(0.6).foregroundStyle(SPARCTheme.muted)
                .padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            option(.virtual)
            if !teslaCars.isEmpty {
                ForEach(teslaCars) { car in
                    Rectangle().fill(SPARCTheme.line).frame(height: 1)
                    option(.tesla(car))
                }
            } else if offersTeslaSetup {
                Rectangle().fill(SPARCTheme.line).frame(height: 1)
                NavigationLink { TeslaConnectionSetupView() } label: {
                    row(title: "Tesla", subtitle: tesla?.authorized == true ? "Pick your car" : "Connect your Tesla",
                        symbol: "bolt.car", trailing: "chevron.right", active: false)
                }
                .buttonStyle(SPARCPressStyle())
                .accessibilityIdentifier("carSwitch.setupTesla")
            }
            if let failure {
                Text(failure).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                    .accessibilityIdentifier("carSwitch.error")
            }
        }
        .padding(16).sparcSurface(radius: 20)
    }

    private func title(_ choice: Choice) -> String {
        switch choice {
        case .virtual: return virtualName
        case .tesla(let car): return car.name(among: allTeslas)
        }
    }

    private func isActive(_ choice: Choice) -> Bool {
        switch choice {
        case .virtual: return store.activeConnectionMode == .virtual
        case .tesla(let car): return store.activeConnectionMode == .tesla && tesla?.vehicleId == car.id
        }
    }

    private func subtitle(_ choice: Choice) -> String {
        switch choice {
        case .virtual:
            guard let car = store.connections?.virtual else { return "Virtual car" }
            return "\(Int(car.batteryPercent.rounded()))% · \(car.pluggedIn ? "Plugged in" : "Not plugged in")"
        case .tesla(let car):
            if car.id == tesla?.vehicleId, let reading = tesla?.chargeState {
                return "\(Int(reading.batteryPercent.rounded()))% · \(reading.pluggedIn ? "Plugged in" : "Not plugged in")"
            }
            if store.teslaAccounts.count > 1, let label = store.teslaAccounts.first(where: { $0.id == car.accountId })?.label {
                return "Tesla · \(label)"
            }
            return "Your real car"
        }
    }

    private func option(_ choice: Choice) -> some View {
        let active = isActive(choice)
        let identifier: String
        switch choice {
        case .virtual: identifier = "carSwitch.virtual"
        case .tesla(let car): identifier = "carSwitch.tesla.\(car.id)"
        }
        return Button {
            guard !active else { return }
            failure = nil
            // Picking a car is the choice; nothing starts or stops charging, so there is nothing to confirm.
            Task { await switchTo(choice) }
        } label: {
            row(title: title(choice), subtitle: subtitle(choice), symbol: choice == .virtual ? "car.side" : "bolt.car",
                trailing: active ? "checkmark.circle.fill" : "circle", active: active)
        }
        .buttonStyle(SPARCPressStyle())
        .disabled(unavailable)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(active ? "SPARC is charging with this car" : "Switch charging to this car")
    }

    private func row(title: String, subtitle: String, symbol: String, trailing: String, active: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? SPARCTheme.spark : SPARCTheme.muted).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).sparcFont(16, weight: .semibold).foregroundStyle(.white)
                Text(subtitle).sparcFont(13).foregroundStyle(SPARCTheme.muted)
            }
            Spacer(minLength: 8)
            Image(systemName: trailing).foregroundStyle(active ? SPARCTheme.spark : SPARCTheme.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 12).contentShape(Rectangle())
    }

    private func switchTo(_ choice: Choice) async {
        switch choice {
        case .tesla(let car): await store.useTeslaCar(car.id)
        case .virtual: store.cancelTeslaActivation(); await store.activateConnection(.virtual)
        }
        failure = store.errorMessage.map(TeslaMessage.friendly)
    }
}

extension ControllerConnections.Tesla.Vehicle {
    /// The owner's name for the car; two cars with the same name are told apart by the end of their VIN.
    func name(among cars: [Self]) -> String {
        let base = displayName.isEmpty ? "Tesla" : displayName
        guard cars.contains(where: { $0.id != id && ($0.displayName.isEmpty ? "Tesla" : $0.displayName) == base }) else { return base }
        return "\(base) (…\(vin.suffix(4)))"
    }
}

/// Controller and Tesla errors, worded as what an owner can do next.
enum TeslaMessage {
    static func friendly(_ message: String) -> String {
        let text = message.lowercased()
        if text.contains("asleep") || text.contains("stale") || text.contains("did not accept the request") {
            return "Your Tesla didn't answer. If it's asleep, open the Tesla app to wake it, then try again."
        }
        if text.contains("proxy") {
            return "SPARC can see your Tesla, but charging control isn't ready on your controller yet. Restart the controller, then try again."
        }
        if text.contains("virtual-key") || text.contains("approve sparc") || text.contains("verification") {
            return "Approve SPARC in the Tesla app, then try again."
        }
        if text.contains("switch to virtual before selecting") {
            return "Switch to the virtual car before choosing a different Tesla."
        }
        if text.contains("authorization state expired") || text.contains("complete tesla authorization again")
            || text.contains("authorization must be completed again") || text.contains("permission must be reviewed") {
            return "Your Tesla sign-in needs to be done again. Connect Tesla to continue."
        }
        if text.contains("could not be confirmed") || text.contains("could not be reached") {
            return "Couldn't reach Tesla. Check your controller's internet connection, then try again."
        }
        return message
    }
}

/// Measurements for the Tesla profile being viewed, including before it takes over charging.
struct TeslaChargingPresentation {
    private let reading: ControllerConnections.Tesla.ChargeState?
    private let isCurrent: Bool
    /// The car is asleep: its last report still says how it was left (it can't be plugged in without waking).
    let isAsleep: Bool
    private let canWake: Bool
    private let controllerConnected: Bool
    private let controllerConnecting: Bool
    /// The Pi's routine view of this Tesla (target, deadline, waiting or paused), as for the virtual car.
    private let routine: ChargeSnapshot?
    private let now: Date

    @MainActor init(store: AppStore) {
        let reading = store.profileTeslaReading
        self.reading = reading
        routine = store.teslaRoutineSnapshot
        now = store.currentDate()
        // Check a vehicle timestamp between full settings reads. For timestamps assigned by
        // the Pi, rely on the Pi's stale flag because its clock may differ from this phone's.
        let expired = reading.map { reading in
            reading.timestampSource == "vehicle"
                && !(-5...120).contains(store.currentDate().timeIntervalSince(reading.updatedAt))
        } ?? false
        isCurrent = reading != nil && !store.connectionsIsStale && reading?.stale != true && !expired
        isAsleep = reading?.asleep == true && !store.connectionsIsStale
        canWake = store.connections?.tesla.permissions?.wake == true
        controllerConnected = store.isControllerConnected
        controllerConnecting = store.isReconnecting
    }

    var state: ChargeState {
        guard isCurrent || isAsleep, let reading else { return .offline }
        if !reading.pluggedIn { return .unplugged }
        let reportedState = reading.state.lowercased()
        // The routine tells a car waiting for its window from one the owner paused; the car says "Stopped" for both.
        if let routine, isCurrent, routine.state != .offline { return routine.state }
        if reportedState == "stopped" { return .paused }
        return ChargeState(rawValue: reportedState) ?? .offline
    }
    var batteryPercent: Int? { reading.map { Int($0.batteryPercent.rounded()) } }
    var isLastReading: Bool { reading != nil && !isCurrent }
    /// Away from the home saved on the Pi (nil when SPARC can't tell).
    var atHome: Bool? { isCurrent ? reading?.atHome : nil }
    /// Something the owner has to do before SPARC can charge: plug in, or come home. Shown with a warning sign.
    var needsAttention: Bool { state == .unplugged || atHome == false }
    var powerKW: Double? { isCurrent ? reading?.powerKW : nil }
    var energyKWh: Double? {
        guard isCurrent, let value = reading?.energyAddedKWh, (0...500).contains(value) else { return nil }
        return value
    }
    var remainingMinutes: Int? {
        guard isCurrent, let value = routine?.remainingMinutes ?? reading?.remainingMinutes, (0...10_080).contains(value) else { return nil }
        return value
    }
    var targetPercent: Int? {
        if let routine { return routine.targetPercent }
        guard let value = reading?.targetPercent, (50...100).contains(value) else { return nil }
        return Int(value.rounded())
    }
    var title: String {
        if isAsleep { return "Asleep · " + (state == .unplugged ? "not plugged in" : state == .complete ? "charge complete" : "not charging") }
        if atHome == false && state != .charging { return "Away from home" }
        switch state {
        case .charging: return "Charging now"
        case .waiting: return routine == nil ? "Waiting to charge" : routine?.smartCharging == true ? "Waiting for a better time" : "Waiting for scheduled start"
        case .paused: return routine == nil ? "Charging stopped" : "Paused"
        case .complete: return "Charge complete"
        case .unplugged: return reading?.parked == false ? "Not plugged in" : "Parked · not charging"
        case .offline:
            if controllerConnecting { return "Connecting to SPARC…" }
            return isLastReading ? "Showing last battery reading" : "Tesla reading unavailable"
        }
    }
    var detail: String {
        if isAsleep, let reading {
            let last = "Last report \(SPARCFormat.time(reading.updatedAt)). "
            if state == .unplugged { return last + "Plug it in to start charging." }
            return last + (canWake ? "SPARC wakes it when you tap a command." : "Open the Tesla app to wake it.")
        }
        if atHome == false && state != .charging {
            let away = reading?.homeDistanceMeters.map { "About \(SPARCFormat.distance(meters: $0)) away. " } ?? ""
            return away + "SPARC starts and stops charging only at home."
        }
        switch state {
        case .charging:
            return remainingMinutes.map { $0 > 0 ? "\(SPARCFormat.duration($0)) remaining" : "The Tesla is charging." }
                ?? "The Tesla is charging."
        case .waiting:
            guard let routine else { return "Start charging whenever you're ready." }
            let start = routine.nextChargeAt ?? routine.windowStart
            return start > now ? "Your schedule starts it at \(SPARCFormat.time(start)), ready by \(SPARCFormat.time(routine.readyBy)). Charge now to start sooner."
                : "Your schedule has it ready by \(SPARCFormat.time(routine.readyBy)). Charge now to start sooner."
        case .paused:
            return routine == nil ? "Start charging whenever you're ready." : "Charging is paused. Choose Charge now to continue."
        case .complete:
            if let routine { return "Already at \(routine.targetPercent)%. Your charging target has been reached." }
            return targetPercent.map { "Already at its \($0)% limit. No need to charge." } ?? "The Tesla has finished charging."
        case .unplugged: return "Plug it in to start charging."
        case .offline:
            return controllerConnected ? "Pull down to refresh. If the car is asleep, open the Tesla app first."
                : "Connect to your SPARC box to get a reading."
        }
    }
}

extension AppStore {
    func refreshTeslaChargingScreen() async {
        if connectionsIsStale { await refresh() }
        if !connectionsIsStale { await refreshProfileTesla() }
    }
}

struct TeslaActivationControl: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openURL) private var openURL

    /// Readings update by themselves (and on pull-down). The only step left to the owner is Tesla's own approval,
    /// after which the car takes over without another tap.
    var body: some View {
        let id = store.profileTeslaID ?? ""
        let selected = !id.isEmpty && id == store.connections?.tesla.vehicleId
        if store.activeConnectionMode == .tesla && selected {
            EmptyView()
        } else if store.teslaKeyApproved && selected {
            SPARCActionButton(title: "Charge with this Tesla", symbol: "bolt.car", kind: .primary, height: 52, busy: store.busy) {
                Task { await store.useTeslaCar(id) }
            }
            .disabled(store.busy || store.connectionsIsStale)
            .accessibilityIdentifier("tesla.useForCharging")
        } else if selected {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    if store.isWaitingForTeslaApproval { ProgressView().tint(SPARCTheme.spark) }
                    Text(store.isWaitingForTeslaApproval ? "Waiting for Tesla's approval…" : "One step left: approve SPARC in the Tesla app")
                        .sparcFont(16, weight: .semibold)
                }
                Text("SPARC switches to your Tesla by itself as soon as you approve it.")
                    .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                if let url = store.connections?.tesla.keyPairingURL {
                    SPARCActionButton(title: "Open the Tesla app", symbol: "arrow.up.right", kind: .tinted, height: 48) {
                        store.waitForTeslaApproval(of: id)
                        openURL(url)
                    }
                    .accessibilityIdentifier("tesla.approveKey")
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).sparcSurface(radius: 20)
        }
    }
}

struct TeslaChargeActionButton: View {
    @EnvironmentObject private var store: AppStore
    var height: CGFloat = 56

    private var isCharging: Bool { store.profileTeslaReading?.state.lowercased() == "charging" }

    /// One button that matches what the car is doing: Stop while it charges, Start otherwise. It is always there:
    /// a tap sends at once when it can work, and otherwise says why (not plugged in, away, already charged).
    var body: some View {
        let pending = store.pendingAction
        if isCharging || pending == .teslaStop {
            SPARCActionButton(title: pending == .teslaStop ? "Stopping…" : "Stop charging", symbol: "stop.fill", kind: .danger,
                              height: height, busy: pending == .teslaStop) {
                Task { await store.requestTeslaCommand(.stop) }
            }
            .disabled(store.busy)
            .accessibilityIdentifier("tesla.stopCharging")
        } else {
            SPARCActionButton(title: pending == .teslaStart ? "Starting…" : "Start charging", symbol: "bolt.fill", kind: .primary,
                              height: height, busy: pending == .teslaStart) {
                Task { await store.requestTeslaCommand(.start) }
            }
            .disabled(store.busy)
            .opacity(store.teslaCommandProblem(.start) != nil && pending != .teslaStart ? 0.6 : 1)
            .accessibilityIdentifier("tesla.startCharging")
            .accessibilityHint(store.teslaCommandProblem(.start)?.title ?? "")
        }
    }
}

struct TeslaChargeLimitControl: View {
    @EnvironmentObject private var store: AppStore
    @State private var chargeLimit = 80
    @State private var limitSend: Task<Void, Never>?
    @State private var isSendingLimit = false

    private var unavailable: Bool { store.busy || isSendingLimit }

    var body: some View {
        HStack(spacing: 12) {
            Stepper(onIncrement: chargeLimit < 100 ? { changeLimit(by: 5) } : nil,
                    onDecrement: chargeLimit > 50 ? { changeLimit(by: -5) } : nil) {
                HStack(spacing: 8) {
                    Text("Charge limit").sparcFont(16, weight: .semibold)
                    Text(carLimit == nil ? "—" : "\(chargeLimit)%").sparcFont(16, weight: .semibold).monospacedDigit().foregroundStyle(SPARCTheme.spark)
                    if isSendingLimit || store.pendingAction == .teslaLimit {
                        ProgressView().controlSize(.small).tint(SPARCTheme.spark)
                    }
                }
            }
            .disabled(carLimit == nil || unavailable)
            .accessibilityIdentifier("tesla.chargeLimit")
        }
        .padding(16).sparcSurface(radius: 22)
        .onAppear { syncChargeLimit() }
        .onChange(of: carLimit) { _, _ in if limitSend == nil { syncChargeLimit() } }
        .onDisappear { limitSend?.cancel(); limitSend = nil }
    }

    private var carLimit: Int? {
        guard let target = store.profileTeslaReading?.targetPercent, target.isFinite else { return nil }
        guard (50...100).contains(target) else { return nil }
        return Int(target.rounded())
    }

    private func syncChargeLimit() {
        if let carLimit { chargeLimit = carLimit }
    }

    /// Coalesce taps before sending, including a partial step from 98% to 100%.
    private func changeLimit(by step: Int) {
        guard !unavailable, let carLimit else { return }
        let value = min(100, max(50, chargeLimit + step))
        if let problem = store.teslaCommandProblem(.setLimit, value: value) {
            store.teslaProblem = problem
            return
        }
        chargeLimit = value
        limitSend?.cancel()
        limitSend = nil
        guard value != carLimit else { return }
        let profileID = store.activeCarProfileID
        limitSend = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            await store.waitUntilIdle()
            guard !Task.isCancelled else { return }
            limitSend = nil
            guard store.activeCarProfileID == profileID, store.canSendTeslaCommands,
                  value == chargeLimit, value != self.carLimit, self.carLimit != nil else {
                syncChargeLimit()
                return
            }
            // Keep the control disabled until the command and its readback finish.
            isSendingLimit = true
            defer { isSendingLimit = false }
            await store.sendTeslaCommand(.setLimit, value: value)
            if store.errorMessage != nil { syncChargeLimit() }
        }
    }
}

/// What a Tesla needs before SPARC can charge it, at a glance: plugged in, at home, parked or asleep.
struct TeslaConditionsRow: View {
    @EnvironmentObject private var store: AppStore

    struct Item: Identifiable, Equatable {
        enum Tone { case good, warn, neutral }
        let id: String
        let text: String
        let symbol: String
        let tone: Tone
    }

    var body: some View {
        if let reading = store.profileTeslaReading, !store.connectionsIsStale {
            let items = Self.items(reading, tesla: store.connections?.tesla)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { ForEach(items) { chip($0) }; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 6) { ForEach(items) { chip($0) } }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("tesla.conditions")
        }
    }

    static func items(_ reading: ControllerConnections.Tesla.ChargeState, tesla: ControllerConnections.Tesla?) -> [Item] {
        var items: [Item] = []
        items.append(reading.pluggedIn
            ? Item(id: "plug", text: "Plugged in", symbol: "powerplug.fill", tone: .good)
            : Item(id: "plug", text: "Not plugged in", symbol: "exclamationmark.triangle.fill", tone: .warn))
        if reading.asleep != true {
            if reading.atHome == true {
                items.append(Item(id: "place", text: "At home", symbol: "house.fill", tone: .good))
            } else if reading.atHome == false {
                items.append(Item(id: "place", text: "Away from home", symbol: "exclamationmark.triangle.fill", tone: .warn))
            } else if tesla?.permissions?.location == false {
                items.append(Item(id: "place", text: "Location off", symbol: "location.slash", tone: .neutral))
            } else if tesla?.homeSet == false {
                items.append(Item(id: "place", text: "Home not set", symbol: "house", tone: .neutral))
            }
        }
        if reading.asleep == true {
            items.append(Item(id: "car", text: "Asleep", symbol: "moon.zzz.fill", tone: .neutral))
        } else if reading.parked == true {
            items.append(Item(id: "car", text: "Parked", symbol: "p.circle.fill", tone: .neutral))
        } else if reading.parked == false {
            items.append(Item(id: "car", text: "Driving", symbol: "car.side", tone: .neutral))
        }
        return items
    }

    private func chip(_ item: Item) -> some View {
        let color: Color = switch item.tone {
        case .good: SPARCTheme.spark
        case .warn: SPARCTheme.warning
        case .neutral: Color(white: 0.78)
        }
        return HStack(spacing: 5) {
            Image(systemName: item.symbol).font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
            Text(item.text).sparcFont(12, weight: .semibold)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10).frame(minHeight: 28)
        .background(color.opacity(item.tone == .neutral ? 0.08 : 0.12), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.28)))
        .fixedSize()
        .accessibilityIdentifier("tesla.condition.\(item.id)")
    }
}

struct TeslaCommandFeedback: View {
    @EnvironmentObject private var store: AppStore
    var showsError = false

    var body: some View {
        if showsError, let error = store.errorMessage {
            Text(TeslaMessage.friendly(error)).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
        } else if store.pendingTeslaAction == .wake || (store.isPending(.teslaStart, .teslaStop, .teslaLimit)
                                                         && store.profileTeslaReading?.asleep == true) {
            Text("Waking your Tesla… this can take up to half a minute.")
                .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                .accessibilityIdentifier("tesla.waking")
        } else if store.isPending(.teslaStart, .teslaStop, .teslaLimit) {
            Text("Sending to your Tesla…")
                .sparcFont(13).foregroundStyle(SPARCTheme.muted)
                .accessibilityIdentifier("tesla.waking")
        } else if let message = store.teslaCommandMessage {
            Text(message).sparcFont(13).foregroundStyle(SPARCTheme.spark)
        }
    }
}

// MARK: - Shared drawing (also used by the pairing screen)

/// The Bluetooth rune, drawn as a stroke so it scales with Dynamic Type.
struct ConnectionBluetoothGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(7, 7))
        path.addLine(to: p(17, 17))
        path.addLine(to: p(12, 21))
        path.addLine(to: p(12, 3))
        path.addLine(to: p(17, 7))
        path.addLine(to: p(7, 17))
        return path
    }
}

struct ConnectionBluetoothMark: View {
    var size: CGFloat = 18
    var color: Color = SPARCTheme.spark
    var weight: CGFloat = 2.3
    var body: some View {
        ConnectionBluetoothGlyph()
            .stroke(color, style: StrokeStyle(lineWidth: size / 24 * weight, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A Raspberry Pi board drawn from shapes. `mini` is the small icon used on device cards.
struct ConnectionPiBoard: View {
    var pcbStroke: Color = SPARCTheme.green
    var pins: Color = SPARCTheme.spark
    var led: Color = SPARCTheme.spark
    var mini = false

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 132, size.height / 96)
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x * scale, y: y * scale, width: w * scale, height: h * scale),
                     cornerRadius: r * scale, style: .continuous)
            }
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: (x - r) * scale, y: (y - r) * scale, width: r * 2 * scale, height: r * 2 * scale))
            }
            let pcb = Color(red: 15 / 255, green: 26 / 255, blue: 20 / 255)
            let chip = Color(white: 0.102)
            let edge = Color(white: 0.227)
            if mini {
                context.fill(rect(2.5, 2.5, 127, 91, 12), with: .color(pcb))
                context.stroke(rect(2.5, 2.5, 127, 91, 12), with: .color(pcbStroke), lineWidth: 5 * scale)
                context.fill(rect(44, 34, 38, 38, 6), with: .color(chip))
                context.stroke(rect(44, 34, 38, 38, 6), with: .color(pins), lineWidth: 3 * scale)
                context.fill(dot(18, 80, 6), with: .color(led))
            } else {
                context.fill(rect(2, 2, 128, 92, 12), with: .color(pcb))
                context.stroke(rect(2, 2, 128, 92, 12), with: .color(pcbStroke), lineWidth: 2 * scale)
                for row in [CGFloat(11), 17] {
                    for column in 0..<14 { context.fill(dot(16 + CGFloat(column) * 6, row, 1.7), with: .color(pins)) }
                }
                context.fill(rect(44, 36, 36, 36, 6), with: .color(chip))
                context.stroke(rect(44, 36, 36, 36, 6), with: .color(edge), lineWidth: 1.5 * scale)
                context.fill(rect(52, 44, 20, 20, 3), with: .color(Color(white: 0.137)))
                context.fill(rect(88, 42, 18, 14, 3), with: .color(chip))
                context.stroke(rect(88, 42, 18, 14, 3), with: .color(edge), lineWidth: 1.2 * scale)
                for y in [CGFloat(24), 46, 68] { context.fill(rect(114, y, 18, 16, 2), with: .color(Color(white: 0.165))) }
                context.fill(dot(16, 82, 3.4), with: .color(led))
            }
        }
        .aspectRatio(132.0 / 96.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Soft static glow behind a screen. It never moves.
struct ConnectionAmbientGlow: View {
    var color: Color
    var top: CGFloat = 30
    var body: some View {
        ZStack(alignment: .top) {
            SPARCTheme.background
            RadialGradient(colors: [color, .clear], center: .center, startRadius: 0, endRadius: 184)
                .frame(width: 368, height: 368)
                .offset(y: top - 60)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: - Connection screen

private enum ConnectionLook: Equatable { case connected, reconnecting, offline, none }

/// Home controller connection: status, sync, reconnect and forget.
struct ConnectionView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager
    @Environment(\.sparcToast) private var toast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A sync or reconnect started from this screen is running.
    @State private var working = false
    @State private var showSetup = false
    @State private var showNewBox = false
    @State private var confirmForget = false
    @State private var actionError: String?

    private var controller: PairedController? { manager.savedController }

    private var look: ConnectionLook {
        if store.isDemo { return .connected }
        guard controller != nil else { return .none }
        if store.isReconnecting { return .reconnecting }
        if store.isControllerConnected { return .connected }
        return working ? .reconnecting : .offline
    }

    private var overBluetooth: Bool { store.isDemo || controller?.bluetoothPeripheralID != nil }
    private var transport: String { overBluetooth ? "Bluetooth" : "Home network" }
    /// Pi status and Wi-Fi come over the saved Bluetooth pairing only.
    private var hasBluetoothController: Bool { controller?.bluetoothPeripheralID != nil }

    private var title: String { look == .none ? "No controller yet" : "Home controller" }
    private var subtitle: String {
        if look == .none { return "Connect your Raspberry Pi to charge on your schedule." }
        guard !store.isDemo, let controller else { return "Bluetooth" }
        // The Bluetooth name tells two Pis apart (every app-test Pi reports the same deviceName),
        // and the model is no longer assumed: this works for a Pi 4 or a Pi 5.
        return "\(controller.displayName) · \(transport)"
    }
    private var statusText: String {
        switch look {
        case .connected: "Connected"
        case .reconnecting: "Connecting…"
        case .offline, .none: "Not connected"
        }
    }
    private var statusColor: Color {
        switch look {
        case .connected: SPARCTheme.spark
        case .reconnecting: SPARCTheme.mint
        case .offline, .none: Color(white: 0.79)
        }
    }
    private var ambient: Color {
        switch look {
        case .connected: SPARCTheme.spark.opacity(0.16)
        case .reconnecting: SPARCTheme.spark.opacity(0.08)
        case .offline, .none: Color(white: 0.47).opacity(0.06)
        }
    }

    /// Facts the Pi itself reported over Bluetooth, e.g. "Wi-Fi: Home · Running for 3h 12m · 42°C".
    private var piFacts: [String] {
        guard !store.isDemo, hasBluetoothController, let status = manager.controllerStatus else { return [] }
        var items: [String] = []
        if let wifi = status.wifi {
            items.append(wifi.connected ? "Wi-Fi: \(wifi.ssid ?? "connected")" : "Wi-Fi: not connected")
        }
        items.append("Running for \(SPARCFormat.duration(status.uptimeSeconds / 60))")
        if let celsius = status.temperatureC { items.append("\(Int(celsius.rounded()))°C") }
        return items
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                switch look {
                case .connected:
                    facts.padding(.top, 20)
                    if !piFacts.isEmpty { piFactsRow.padding(.top, 10) }
                    if let offset = store.controllerClockOffset { clockWarning(offset).padding(.top, 10) }
                    syncButton.padding(.top, 12)
                case .reconnecting:
                    reconnectingCard.padding(.top, 20)
                case .offline:
                    offlineActions.padding(.top, 20)
                case .none:
                    SPARCActionButton(title: "Set up your SPARC box", symbol: "plus", kind: .primary, height: 58) { showNewBox = true }
                        .accessibilityIdentifier("connection.connect")
                        .padding(.top, 24)
                }
                if look != .none {
                    chargingProvider.padding(.top, 14)
                    nightNote.padding(.top, 14)
                    if !store.isDemo, controller != nil { controllersCard.padding(.top, 12) }
                    options.padding(.top, 12)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 32)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { ConnectionAmbientGlow(color: ambient) }
        .navigationTitle("Connection")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SPARCTheme.background, for: .navigationBar)
        .navigationDestination(isPresented: $showSetup) { ControllerSetupView() }
        .newBoxSetup(isPresented: $showNewBox, store: store, manager: manager)
        .animation(SPARCMotion.calm(SPARCMotion.quick, reduceMotion), value: look)
        .task {
            // Fresh Pi facts each time the screen opens, but only while the controller is reachable.
            if !store.isDemo, hasBluetoothController, look == .connected { await manager.refreshStatus() }
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 0) {
            ConnectionHero(look: look)
            HStack(spacing: 8) {
                if look == .connected { SPARCStatusDot() }
                Text(statusText).sparcFont(14, weight: .bold).tracking(0.14)
                    .foregroundStyle(statusColor)
            }
            .padding(.top, 4)
            .accessibilityIdentifier("connection.status")
            Text(title).sparcFont(28, weight: .bold).tracking(-0.84)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).sparcFont(14).foregroundStyle(SPARCTheme.muted)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    // MARK: Connected

    private var facts: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            ConnectionFactTile(title: "Connection") {
                Group {
                    if overBluetooth { ConnectionBluetoothMark(size: 20) }
                    else { Image(systemName: "wifi").font(.system(size: 18, weight: .semibold)).foregroundStyle(SPARCTheme.spark).accessibilityHidden(true) }
                }
                .frame(height: 22, alignment: .leading)
                Text(transport).sparcFont(14, weight: .semibold)
                    .lineLimit(2).minimumScaleFactor(0.85)
            }
            ConnectionFactTile(title: "Last sync") {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(working ? "Syncing" : store.lastSync.map { SPARCFormat.ago($0, now: context.date) } ?? "Not yet")
                        .sparcFont(20, weight: .bold).tracking(-0.4).monospacedDigit()
                        .foregroundStyle(working ? SPARCTheme.spark : .white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            ConnectionFactTile(title: "Security") {
                Image(systemName: "lock").font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(SPARCTheme.spark)
                    .frame(height: 22, alignment: .leading)
                    .accessibilityHidden(true)
                Text("Encrypted").sparcFont(14, weight: .semibold)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// One quiet line of real facts from the Pi.
    private var piFactsRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "cpu").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SPARCTheme.tertiary)
                .accessibilityHidden(true)
            Text(piFacts.joined(separator: " · ")).sparcFont(12.5).monospacedDigit()
                .foregroundStyle(SPARCTheme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection.piFacts")
    }

    private var syncButton: some View {
        SPARCActionButton(title: working ? "Syncing…" : "Sync now", symbol: "arrow.clockwise", kind: .tinted, height: 54, busy: working) {
            Task { await sync(announce: "Synced · schedule and charge are up to date") }
        }
        .accessibilityIdentifier("connection.syncNow")
    }

    // MARK: Reconnecting and offline

    private var reconnectingCard: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).tint(SPARCTheme.spark)
                .frame(width: 30, height: 30)
            Text("Reconnecting to your controller").sparcFont(15, weight: .semibold)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .sparcSurface(radius: 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection.reconnecting")
    }

    private var offlineActions: some View {
        VStack(spacing: 0) {
            SPARCActionButton(title: "Reconnect", symbol: "arrow.clockwise", kind: .primary, height: 58) {
                Task { await sync(announce: "Connected to Home controller") }
            }
            .shadow(color: SPARCTheme.spark.opacity(0.3), radius: 15, y: 10)
            .accessibilityIdentifier("connection.reconnect")
            if let message = store.connectionMessage {
                Text(message).sparcFont(12.5).foregroundStyle(SPARCTheme.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
                    .accessibilityIdentifier("connection.message")
            }
            tips.padding(.top, 14)
        }
    }

    private var tips: some View {
        let items = overBluetooth
            ? ["Move within 10 meters of the Pi.",
               "Check the Pi has power.",
               "Turn Bluetooth on."]
            : ["Join your Pi's Wi-Fi.",
               "Check the Pi has power.",
               "Allow Local Network for SPARC."]
        return VStack(alignment: .leading, spacing: 0) {
            Text("If it doesn't connect").sparcFont(13, weight: .semibold)
                .foregroundStyle(Color(white: 0.79))
                .padding(.top, 12).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(items.enumerated()), id: \.offset) { index, text in
                if index > 0 { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)").sparcFont(13.5, weight: .bold).foregroundStyle(SPARCTheme.spark)
                    Text(text).sparcFont(13.5).foregroundStyle(SPARCTheme.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 9).padding(.bottom, index == items.count - 1 ? 13 : 9)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
    }

    // MARK: Night note and options

    private var chargingProvider: some View {
        NavigationLink { TeslaConnectionSetupView() } label: {
            HStack(spacing: 12) {
                Image(systemName: "car.side").foregroundStyle(SPARCTheme.spark)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Charging with").sparcFont(12).foregroundStyle(SPARCTheme.muted)
                    Text(store.chargingCarName).sparcFont(16, weight: .semibold)
                    if store.connectionsIsStale { Text("Last confirmed").sparcFont(12).foregroundStyle(SPARCTheme.warning) }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(SPARCTheme.tertiary)
            }
            .padding(16).sparcSurface(radius: 20)
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityIdentifier("connection.chargingProvider")
    }

    /// A Pi with no internet keeps whatever time it had when it last shut down, and plans tonight's
    /// charging by that clock. Say so plainly, with the fix.
    private func clockWarning(_ offset: TimeInterval) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "clock.badge.exclamationmark").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SPARCTheme.warning)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text("Your SPARC box's clock is \(SPARCFormat.clockOffset(offset)), so it may charge at the wrong times. Connect it to Wi-Fi so it can set its clock.")
                .sparcFont(13.5).foregroundStyle(Color(white: 0.79))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 20)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection.clockWarning")
    }

    private var nightNote: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "moon").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(store.activeConnectionMode == .tesla
                 ? "Tesla charging uses manual commands. Refresh vehicle readings when you need them."
                 : "Your Pi keeps tonight's plan running even when your phone is away.")
                .sparcFont(13.5).foregroundStyle(Color(white: 0.79))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 20)
        .accessibilityElement(children: .combine)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let actionError {
                Text(actionError).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("connection.error")
            }
            VStack(spacing: 0) {
                if hasBluetoothController {
                    NavigationLink { ControllerStatusView() } label: {
                        optionRow("Status & Wi-Fi", chevron: true)
                    }
                    .buttonStyle(SPARCPressStyle())
                    .accessibilityIdentifier("connection.statusWiFi")
                    optionDivider
                }
                Button { showNewBox = true } label: {
                    optionRow(controller == nil ? "Set up your SPARC box" : "Set up another SPARC box", chevron: true)
                }
                .buttonStyle(SPARCPressStyle())
                .accessibilityIdentifier("connection.connectAnother")
                if controller != nil {
                    optionDivider
                    Button { actionError = nil; confirmForget = true } label: {
                        optionRow("Forget this controller", color: SPARCTheme.dangerText)
                    }
                    .buttonStyle(SPARCPressStyle())
                    .disabled(store.busy)
                    .accessibilityIdentifier("connection.forget")
                    .confirmationDialog("Forget this controller?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Forget controller", role: .destructive) { forget() }
                        Button("Keep it", role: .cancel) {}
                    } message: {
                        Text("The Pi keeps its schedule. You can reconnect any time.")
                    }
                }
            }
            .sparcSurface(radius: 22)
        }
    }

    /// Every controller saved on this iPhone: the one in use, then the kept ones to switch to.
    private var controllersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Your controllers", systemImage: "rectangle.stack").sparcFont(15, weight: .semibold)
            if let controller {
                controllerLine(controller) {
                    Text("In use").sparcFont(13, weight: .bold).foregroundStyle(SPARCTheme.spark)
                        .padding(.horizontal, 12).frame(minHeight: 30)
                        .background(SPARCTheme.spark.opacity(0.14), in: Capsule())
                }
            }
            ForEach(manager.otherControllers, id: \.deviceID) { other in
                controllerLine(other) {
                    Menu {
                        Button("Remove from this iPhone", systemImage: "trash", role: .destructive) {
                            manager.removeOtherController(other)
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(SPARCTheme.muted)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More for \(other.bluetoothName)")
                    Button { switchTo(other) } label: {
                        Text("Switch").sparcFont(14, weight: .bold).foregroundStyle(SPARCTheme.onSpark)
                            .padding(.horizontal, 16).frame(minHeight: 38)
                            .background(SPARCTheme.spark, in: Capsule())
                    }
                    .buttonStyle(SPARCPressStyle())
                    .disabled(working || store.busy)
                    .accessibilityLabel("Switch to \(other.bluetoothName)")
                    .accessibilityIdentifier("connection.switch.\(other.deviceID)")
                }
            }
            if manager.otherControllers.isEmpty {
                Text("Set up another SPARC box and it shows up here, to switch between them.")
                    .sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 22)
        .accessibilityIdentifier("connection.controllers")
    }

    private func controllerLine<Trailing: View>(_ item: PairedController,
                                                @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.bluetoothName).sparcFont(15, weight: .semibold)
                Text(item.bluetoothPeripheralID != nil ? "Bluetooth" : "Home network")
                    .sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private var optionDivider: some View { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }

    private func optionRow(_ title: String, color: Color = .white, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(title).sparcFont(15, weight: .semibold).foregroundStyle(color)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(white: 0.43))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: Actions

    /// A manual sync awaits the shared refresh rather than interrupting its Bluetooth transaction.
    private func sync(announce message: String) async {
        guard !working else { return }
        working = true
        defer { working = false }
        await store.refreshFromUser()
        guard !Task.isCancelled, store.userRefreshMessage == nil else { return }
        // Pi facts ride the same Bluetooth link, after canonical state has answered.
        if !store.isDemo, store.snapshot.state != .offline { await manager.refreshStatus() }
        guard !Task.isCancelled else { return }
        if store.isDemo || store.snapshot.state != .offline { toast(message) }
    }

    /// Makes a kept controller the one SPARC uses. Nothing from the previous box stays on screen.
    private func switchTo(_ other: PairedController) {
        actionError = nil
        manager.switchController(to: other)
        guard manager.savedController?.deviceID == other.deviceID else {
            actionError = manager.errorMessage ?? "Couldn't switch controllers. Try again."
            return
        }
        store.clearControllerState()
        toast("Switched to \(other.bluetoothName)")
        Task {
            working = true
            defer { working = false }
            await manager.reconnectSavedController()
            await store.refresh()
        }
    }

    private func forget() {
        store.forgetController()
        manager.forget()
        if manager.savedController == nil {
            actionError = nil
            DispatchQueue.main.async { showSetup = true }
        } else {
            actionError = manager.errorMessage ?? store.errorMessage ?? "Couldn't remove the controller. Try again."
        }
    }
}

// MARK: - Pieces

private struct ConnectionHero: View {
    let look: ConnectionLook

    var body: some View {
        let connected = look == .connected
        let dimmed = look == .offline || look == .none
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        ZStack {
            if look == .connected {
                Circle().strokeBorder(SPARCTheme.spark.opacity(0.22), lineWidth: 1).frame(width: 200, height: 200)
            }
            if look == .reconnecting {
                Circle().strokeBorder(Color(white: 0.137), lineWidth: 1).frame(width: 200, height: 200)
            }
            shape
                .fill(connected ? Color(red: 13 / 255, green: 23 / 255, blue: 18 / 255) : Color(white: 0.055))
                .overlay(shape.strokeBorder(connected ? SPARCTheme.spark.opacity(0.45) : Color(white: 0.165), lineWidth: 1))
                .shadow(color: connected ? SPARCTheme.spark.opacity(0.25) : .clear, radius: 20)
                .frame(width: 150, height: 118)
                .overlay {
                    ConnectionPiBoard(pcbStroke: connected ? SPARCTheme.green : Color(white: 0.227),
                                      pins: connected ? SPARCTheme.spark : Color(white: 0.29),
                                      led: dimmed ? Color(white: 0.29) : SPARCTheme.spark)
                        .frame(width: 118, height: 86)
                        .opacity(dimmed ? 0.45 : 1)
                }
                .overlay(alignment: .bottomTrailing) { badge.offset(x: 12, y: 12) }
        }
        .frame(width: 240, height: 220)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Raspberry Pi controller")
    }

    private var badge: some View {
        let fill: Color = switch look {
        case .connected: SPARCTheme.spark
        case .reconnecting: Color(red: 30 / 255, green: 58 / 255, blue: 44 / 255)
        case .offline, .none: Color(white: 0.165)
        }
        let glyph: Color = switch look {
        case .connected: SPARCTheme.onSpark
        case .reconnecting: SPARCTheme.spark
        case .offline, .none: SPARCTheme.tertiary
        }
        return ZStack {
            Circle().fill(.black).frame(width: 46, height: 46)
            Circle().fill(fill).frame(width: 40, height: 40)
            ConnectionBluetoothMark(size: 18, color: glyph)
        }
    }
}

private struct ConnectionFactTile<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).sparcFont(11.5, weight: .semibold).foregroundStyle(SPARCTheme.muted)
            content
        }
        .padding(.horizontal, 12).padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sparcSurface(radius: 20)
        .accessibilityElement(children: .combine)
    }
}
