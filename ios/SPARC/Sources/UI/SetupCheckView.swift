import SwiftUI

/// One line of Check my setup: what works, and for anything that doesn't, the next step.
struct SetupCheck: Equatable, Identifiable {
    enum State: Equatable { case ok, todo, waiting, optional }
    enum Fix: Equatable { case box, tesla, plug }
    let id: String
    let title: String
    let detail: String
    let state: State
    let fix: Fix?

    /// The checks for a test owner, from what the app already knows. Nothing here talks to the box.
    static func items(paired: Bool, reachable: Bool, boxName: String?, transport: String,
                      connections: ControllerConnections?, connectionsStale: Bool) -> [SetupCheck] {
        var items: [SetupCheck] = []
        if !paired {
            items.append(.init(id: "box", title: "SPARC box", detail: "Not connected yet. Connect it with the code 0000.",
                               state: .todo, fix: .box))
        } else if !reachable {
            items.append(.init(id: "box", title: "SPARC box",
                               detail: "Can't reach \(boxName ?? "your box"). Bring your phone near it, or join its Wi-Fi.",
                               state: .waiting, fix: .box))
        } else {
            items.append(.init(id: "box", title: "SPARC box", detail: "Connected · \(boxName ?? "SPARC") over \(transport)",
                               state: .ok, fix: .box))
        }

        guard paired, let connections, !(connectionsStale && !reachable) else {
            items.append(.init(id: "tesla", title: "Tesla", detail: "Connect your SPARC box first.", state: .waiting, fix: nil))
            items.append(.init(id: "plug", title: "Smart plug", detail: "Optional. Connect your SPARC box first.",
                               state: .optional, fix: nil))
            return items
        }

        let tesla = connections.tesla
        let car = tesla.vehicles?.first { $0.id == tesla.vehicleId }
        if !tesla.configured {
            items.append(.init(id: "tesla", title: "Tesla",
                               detail: "This box has no Tesla setup. Ask whoever gave you the box to add it.",
                               state: .todo, fix: nil))
        } else if !tesla.authorized {
            items.append(.init(id: "tesla", title: "Tesla", detail: "Sign in to Tesla.", state: .todo, fix: .tesla))
        } else if tesla.vehicleId == nil {
            items.append(.init(id: "tesla", title: "Tesla", detail: "Signed in. Choose your car.", state: .todo, fix: .tesla))
        } else if tesla.keyPaired == false {
            items.append(.init(id: "tesla", title: "Tesla",
                               detail: "Approve SPARC once in the Tesla app, then check again.", state: .todo, fix: .tesla))
        } else {
            let name = car?.displayName ?? tesla.vehicleName ?? "your Tesla"
            items.append(.init(id: "tesla", title: "Tesla", detail: "Ready · \(name)", state: .ok, fix: .tesla))
        }

        let plug = connections.smartPlug
        if (plug.address ?? "").isEmpty {
            items.append(.init(id: "plug", title: "Smart plug", detail: "Optional. Not set up. Tap to find one.",
                               state: .optional, fix: .plug))
        } else if plug.verified == true {
            let outlet = plug.switchOn.map { $0 ? "outlet on" : "outlet off" } ?? "connected"
            items.append(.init(id: "plug", title: "Smart plug", detail: "Connected · \(outlet)", state: .ok, fix: .plug))
        } else {
            items.append(.init(id: "plug", title: "Smart plug",
                               detail: plug.error ?? "Saved, but SPARC can't reach it. Check it's on the same Wi-Fi.",
                               state: .todo, fix: .plug))
        }
        return items
    }

    /// "Everything works", or how many steps are left. Optional items don't count.
    static func summary(_ items: [SetupCheck]) -> String {
        let left = items.filter { $0.state == .todo || $0.state == .waiting }.count
        return left == 0 ? "Everything works" : (left == 1 ? "1 thing left" : "\(left) things left")
    }
}

/// Check my setup: the SPARC box, Tesla and the smart plug in one place, each with its next step.
struct SetupCheckView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var manager: ProvisioningManager
    @State private var checking = false

    private var items: [SetupCheck] {
        let controller = manager.savedController
        return SetupCheck.items(paired: store.isDemo || controller != nil, reachable: store.isControllerConnected,
                                boxName: store.isDemo ? "SPARC demo" : controller?.bluetoothName,
                                transport: controller?.bluetoothPeripheralID != nil ? "Bluetooth" : "Wi-Fi",
                                connections: store.connections, connectionsStale: store.connectionsIsStale)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Check my setup").sparcFont(30, weight: .bold).accessibilityAddTraits(.isHeader)
                Text(SetupCheck.summary(items)).sparcFont(15, weight: .semibold)
                    .foregroundStyle(SetupCheck.summary(items) == "Everything works" ? SPARCTheme.spark : SPARCTheme.warning)
                    .accessibilityIdentifier("setupCheck.summary")
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Rectangle().fill(Color(white: 0.11)).frame(height: 1) }
                        row(item)
                    }
                }
                .sparcSurface(radius: 22)
                SPARCActionButton(title: checking ? "Checking…" : "Check again", symbol: "arrow.clockwise",
                                  kind: .tinted, height: 48, busy: checking) {
                    Task { await check() }
                }
                .disabled(checking || store.busy)
                .accessibilityIdentifier("setupCheck.again")
                Text("Tesla and the smart plug are set up from your phone. You never need a computer.")
                    .sparcFont(12.5).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).padding(.bottom, 24)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .background(SPARCTheme.background).scrollIndicators(.hidden)
        .navigationBarTitleDisplayMode(.inline)
        .task { await check() }
    }

    @ViewBuilder private func row(_ item: SetupCheck) -> some View {
        if let fix = item.fix {
            NavigationLink { destination(fix) } label: { line(item, chevron: true) }
                .buttonStyle(SPARCPressStyle())
                .accessibilityIdentifier("setupCheck.\(item.id)")
        } else {
            line(item, chevron: false).accessibilityIdentifier("setupCheck.\(item.id)")
        }
    }

    private func line(_ item: SetupCheck, chevron: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol(item.state)).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(color(item.state)).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).sparcFont(15, weight: .semibold)
                Text(item.detail).sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(white: 0.43)).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func destination(_ fix: SetupCheck.Fix) -> some View {
        switch fix {
        case .box: if manager.savedController == nil { ControllerSetupView() } else { ConnectionView() }
        case .tesla: TeslaConnectionSetupView()
        case .plug: SmartPlugSettingsView()
        }
    }

    private func symbol(_ state: SetupCheck.State) -> String {
        switch state {
        case .ok: "checkmark.circle.fill"
        case .todo: "exclamationmark.circle.fill"
        case .waiting: "clock.fill"
        case .optional: "circle.dashed"
        }
    }

    private func color(_ state: SetupCheck.State) -> Color {
        switch state {
        case .ok: SPARCTheme.spark
        case .todo: SPARCTheme.warning
        case .waiting, .optional: SPARCTheme.muted
        }
    }

    private func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        await store.refresh()
    }
}
