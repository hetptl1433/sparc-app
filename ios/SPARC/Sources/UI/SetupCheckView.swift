import SwiftUI

/// What each Connection icon stands for: what works, and for anything that doesn't, the next step
/// (VoiceOver reads it as the icon's hint).
struct SetupCheck: Equatable, Identifiable {
    enum State: Equatable { case ok, todo, waiting, optional }
    enum Fix: Equatable { case box, wifi, tesla, plug }
    let id: String
    let title: String
    let detail: String
    let state: State
    let fix: Fix?

    /// The checks, from what the app already knows. Nothing here talks to the box.
    /// `wifi` is what the box last said about its network (nil when unknown or a box that keeps its own settings);
    /// `clockOffset` is how far its clock is off, which shows a box with no internet whatever it says.
    static func items(paired: Bool, reachable: Bool, boxName: String?, transport: String,
                      connections: ControllerConnections?, connectionsStale: Bool,
                      wifi: ControllerStatus.WiFi? = nil, clockOffset: TimeInterval? = nil) -> [SetupCheck] {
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
        if paired, reachable, let wifi {
            if !wifi.needsNetwork(clockOffset: clockOffset) {
                items.append(.init(id: "wifi", title: "Wi-Fi", detail: "On \(wifi.ssid ?? "your network")", state: .ok, fix: .wifi))
            } else if wifi.connected, let name = wifi.ssid {
                items.append(.init(id: "wifi", title: "Wi-Fi", detail: "On \(name), but no internet. Check your router, or tap to change network.",
                                   state: .todo, fix: .wifi))
            } else {
                items.append(.init(id: "wifi", title: "Wi-Fi", detail: "Not on Wi-Fi, so no electricity prices. Tap to set it up.",
                                   state: .todo, fix: .wifi))
            }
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
}
