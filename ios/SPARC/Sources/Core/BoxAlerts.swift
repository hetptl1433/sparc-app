import Foundation

/// Something the SPARC box needs from its owner, with the one tap that fixes it when there is one.
struct BoxAlert: Identifiable, Equatable, Sendable {
    enum Tone: Sendable { case warning, info }

    enum Action: Equatable, Sendable {
        case reconnect, boxWiFi, signInTesla, allowTeslaAccess, chargeWithTesla, setHome, checkPlug, checkTesla
        case turnOnRemote, createAccount
        case approveKey(URL)
        case setLimit(Int)

        var title: String {
            switch self {
            case .reconnect: "Try again"
            case .boxWiFi: "Fix"
            case .signInTesla: "Sign in"
            case .allowTeslaAccess: "Allow"
            case .chargeWithTesla: "Use Tesla"
            case .setHome: "Set home"
            case .checkPlug, .checkTesla: "Check"
            case .approveKey: "Approve"
            case .setLimit(let percent): "Set \(percent)%"
            case .turnOnRemote: "Turn on"
            case .createAccount: "Sign in"
            }
        }
    }

    let id: String
    let symbol: String
    let title: String
    var detail: String? = nil
    var tone: Tone = .warning
    var action: Action? = nil
    /// Optional fixes can be hidden for a week; the ones charging needs stay.
    var dismissible = false
}

/// The box's network as the phone last saw it over Bluetooth.
enum BoxNetworkProblem: Sendable { case noWiFi, noInternet }

enum BoxAlerts {
    static let awayNote = "away from home"

    /// For owners who set up before remote access: offered once a box has it, hidden for a week with ×.
    static let remoteOffer = BoxAlert(id: "remote.offer", symbol: "globe", title: "Reach your box from anywhere",
                                      detail: "Turn on remote access", tone: .info, action: .turnOnRemote, dismissible: true)

    /// For owners without a SPARC account yet.
    static let accountOffer = BoxAlert(id: "account.offer", symbol: "person.crop.circle.badge.plus", title: "Sign in to SPARC",
                                       detail: "Alerts and remote access", tone: .info, action: .createAccount, dismissible: true)

    /// The Pi's routine note (`routineIssue`), as an alert with its fix.
    static func routine(_ note: String, wakeAllowed: Bool?) -> BoxAlert? {
        let lower = note.lowercased()
        let id = "routine." + String(note.prefix(80))
        if lower.contains(awayNote) {
            return BoxAlert(id: "routine.away", symbol: "location.slash", title: "Your Tesla is away",
                            detail: "SPARC leaves charging to you", tone: .info, dismissible: true)
        }
        if lower.contains("charge limit") {
            let target = firstPercent(after: "charge to ", in: note)
            let limit = firstPercent(after: "limit (", in: note)
            return BoxAlert(id: "routine.limit", symbol: "gauge.with.dots.needle.67percent", title: "Charge limit is too low",
                            detail: limit.map { "Your Tesla stopped at \($0)%" } ?? "Your Tesla stopped at its own limit",
                            action: target.map { .setLimit($0) })
        }
        if lower.contains("wake") {
            // The permission alert already says this.
            if wakeAllowed == false { return nil }
            return BoxAlert(id: "routine.wake", symbol: "moon.zzz", title: "SPARC can't wake your Tesla",
                            detail: "It keeps charging instead of waiting", action: .allowTeslaAccess)
        }
        return BoxAlert(id: id, symbol: "exclamationmark.triangle", title: "Charging needs a look",
                        detail: note, action: .checkTesla)
    }

    /// "80" from "… charge to 80%…".
    static func firstPercent(after marker: String, in text: String) -> Int? {
        guard let range = text.range(of: marker, options: .caseInsensitive) else { return nil }
        let digits = text[range.upperBound...].prefix { $0.isNumber }
        guard let value = Int(digits), (50...100).contains(value) else { return nil }
        return value
    }
}

extension AppStore {
    /// Everything the owner should look at, most important first. Shown on Home and in Alerts.
    func boxAlerts(network: BoxNetworkProblem?) -> [BoxAlert] {
        guard !isDemo else { return [] }
        guard isControllerConnected else {
            // Anything else would come from old readings.
            return isReconnecting ? [] : [BoxAlert(id: "box.unreachable", symbol: "antenna.radiowaves.left.and.right.slash",
                                                   title: "Can't reach your SPARC box", detail: "Make sure it's on and nearby",
                                                   action: .reconnect)]
        }
        var list: [BoxAlert] = []
        switch network {
        case .noWiFi:
            list.append(BoxAlert(id: "box.wifi", symbol: "wifi.exclamationmark", title: "SPARC box has no Wi-Fi",
                                 detail: "No electricity prices", action: .boxWiFi))
        case .noInternet:
            list.append(BoxAlert(id: "box.internet", symbol: "wifi.exclamationmark", title: "SPARC box has no internet",
                                 detail: "Check your Wi-Fi", action: .boxWiFi))
        case nil: break
        }
        if let connections, !connectionsIsStale {
            let tesla = connections.tesla
            if profileConnectionMode == .tesla, tesla.configured {
                list += teslaAlerts(tesla)
            }
            let plug = connections.smartPlug
            if activeConnectionMode != .tesla, !(plug.address ?? "").isEmpty, plug.verified == false {
                list.append(BoxAlert(id: "plug.unreachable", symbol: "powerplug", title: "Smart plug not reachable",
                                     detail: plug.error ?? "Check it's on the same Wi-Fi", action: .checkPlug, dismissible: true))
            }
        }
        return list
    }

    private func teslaAlerts(_ tesla: ControllerConnections.Tesla) -> [BoxAlert] {
        guard tesla.authorized else {
            return [BoxAlert(id: "tesla.signIn", symbol: "person.crop.circle.badge.exclamationmark", title: "Sign in to Tesla",
                             detail: "SPARC can't reach your car", action: .signInTesla)]
        }
        if let account = tesla.accounts?.first(where: { $0.id == tesla.accountId }), account.error != nil {
            return [BoxAlert(id: "tesla.account", symbol: "person.crop.circle.badge.exclamationmark", title: "Tesla sign-in expired",
                             detail: account.label, action: .signInTesla)]
        }
        guard tesla.vehicleId != nil else { return [] }
        var list: [BoxAlert] = []
        if tesla.keyPaired == false {
            list.append(BoxAlert(id: "tesla.key", symbol: "key", title: "Approve SPARC in the Tesla app",
                                 detail: "Needed to start and stop charging", action: tesla.keyPairingURL.map { .approveKey($0) }))
        }
        if activeConnectionMode != .tesla {
            list.append(BoxAlert(id: "tesla.notActive", symbol: "car", title: "SPARC isn't charging your Tesla",
                                 detail: "It's set to the virtual car", action: .chargeWithTesla, dismissible: true))
        }
        if snapshot.source == "TeslaFleetAPI", let note = snapshot.routineIssue,
           let alert = BoxAlerts.routine(note, wakeAllowed: tesla.permissions?.wake) {
            list.append(alert)
        }
        if let permissions = tesla.permissions {
            switch (permissions.location, permissions.wake) {
            case (false, false):
                list.append(BoxAlert(id: "tesla.permissions", symbol: "lock.shield", title: "Allow location and waking",
                                     detail: "SPARC can't see if your Tesla is home or wake it", action: .allowTeslaAccess, dismissible: true))
            case (true, false):
                list.append(BoxAlert(id: "tesla.wake", symbol: "moon.zzz", title: "Allow waking",
                                     detail: "SPARC can't pause and resume your Tesla", action: .allowTeslaAccess, dismissible: true))
            case (false, true):
                list.append(BoxAlert(id: "tesla.location", symbol: "location.slash", title: "Allow location",
                                     detail: "SPARC can't tell when your Tesla is home", action: .allowTeslaAccess, dismissible: true))
            case (true, true): break
            }
            if permissions.location, tesla.homeSet == false {
                list.append(BoxAlert(id: "tesla.home", symbol: "house", title: "Set your Tesla's home",
                                     detail: "Uses where your car is now", action: .setHome, dismissible: true))
            }
        }
        if snapshot.teslaRoutine, tesla.chargeBackup == nil, let schedule = tesla.chargeState?.carSchedule, schedule.chargingMode == "startAt" {
            list.append(BoxAlert(id: "tesla.ownSchedule", symbol: "calendar.badge.exclamationmark",
                                 title: "Your Tesla has its own schedule", detail: "Review the timer on the charging screen",
                                 tone: .info, dismissible: true))
        }
        return list
    }
}
