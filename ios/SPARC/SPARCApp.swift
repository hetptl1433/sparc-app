import SwiftUI
import AppIntents

@main
struct SPARCApp: App {
    @UIApplicationDelegateAdaptor(SPARCAppDelegate.self) private var appDelegate
    @StateObject private var store: AppStore
    @StateObject private var provisioning: ProvisioningManager
    @StateObject private var remote: RemoteAccess
    @StateObject private var updates: SoftwareUpdates

    init() {
        let provisioning = ProvisioningManager()
        _provisioning = StateObject(wrappedValue: provisioning)
        // Stay connected to a paired Bluetooth box from launch, like headphones (UI tests use fixtures instead).
        if !ProcessInfo.processInfo.arguments.contains("--uitesting") { provisioning.holdSavedLinkAtLaunch() }
        #if DEBUG
        let launch = ProcessInfo.processInfo.arguments
        if launch.contains("--uitesting"), launch.contains("--fake-box") {
            func value(_ flag: String) -> String? {
                launch.firstIndex(of: flag).flatMap { launch.indices.contains($0 + 1) ? launch[$0 + 1] : nil }
            }
            provisioning.useFakeBox(wifi: value("--fake-wifi") ?? "home", nearby: launch.contains("--fake-box-nearby"),
                                    code: value("--fake-box-code"))
        }
        #endif
        OnboardingState.migrate(hasController: provisioning.savedController != nil)
        var store: AppStore?
        #if DEBUG
        store = Self.historyInterfaceTestStore()
        #endif
        // Away from home, a box with remote access on is reached through the SPARC relay.
        let relay: (any RemoteControllerTransport)? = RemoteAccess.isAvailable ? RemoteRelay.shared : nil
        let shared = store ?? AppStore(client: ControllerClientRouter(bluetooth: provisioning, remote: relay),
                                       controllerID: { provisioning.savedController?.deviceID },
                                       controllerNameProvider: { provisioning.savedController?.displayName })
        _store = StateObject(wrappedValue: shared)
        _remote = StateObject(wrappedValue: RemoteAccess(store: shared, provisioning: provisioning))
        // Software updates for the box in use: every answer comes from the box itself.
        let updates = SoftwareUpdates(client: { shared.client },
                                      currentBox: { shared.isDemo ? nil : shared.calendarControllerID?.lowercased() })
        updates.follow(provisioning.$savedController.map { $0?.deviceID.lowercased() })
        _updates = StateObject(wrappedValue: updates)
        // Siri and Shortcuts act through this same store, so a spoken request and a tap never race each other.
        AppDependencyManager.shared.add(dependency: shared)
    }

    #if DEBUG
    /// `--uitesting --history-interface-test` (debug builds only): a live, non-demo store fed by the
    /// fixed controller results in `HistoryInterfaceFixture`, with its own throwaway defaults, so the
    /// Savings, Records and nightly-schedule screens can be checked without a Pi or the Keychain.
    private static func historyInterfaceTestStore() -> AppStore? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--uitesting"), arguments.contains("--history-interface-test") else { return nil }
        let suite = "sparc.history-interface-test"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        guard let defaults = UserDefaults(suiteName: suite) else { return nil }
        let delay: Duration = arguments.contains("--slow-controller-requests") ? .seconds(3) : .zero
        let tesla = arguments.firstIndex(of: "--tesla-car").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let teslaState = arguments.firstIndex(of: "--tesla-state").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let fixture = HistoryInterfaceFixture(requestDelay: delay, teslaCar: tesla, unpricedEnergy: arguments.contains("--unpriced-energy"),
                                              teslaState: teslaState, teslaExtras: !arguments.contains("--tesla-charging-only"),
                                              teslaRoutine: arguments.contains("--tesla-routine"),
                                              profileName: arguments.firstIndex(of: "--profile-name").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil },
                                              chargingQuestion: arguments.firstIndex(of: "--charging-question").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil },
                                              teslaOptions: Set(arguments.firstIndex(of: "--tesla-options").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }?
                                                .split(separator: ",").map(String.init) ?? []))
        return AppStore(defaults: defaults, client: fixture, now: { HistoryInterfaceFixture.now },
                        arguments: [], controllerID: { "interface-test" }, controllerNameProvider: { nil })
    }
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            SPARCRootView()
                .environmentObject(store)
                .environmentObject(provisioning)
                .environmentObject(remote)
                .environmentObject(updates)
                .environmentObject(PushAlerts.shared)
                .preferredColorScheme(.dark)
                .onOpenURL { url in Task { await store.handleTeslaCallback(url) } }
                .task(id: scenePhase) {
                    if scenePhase == .background { remote.appMovedToBackground() }
                    guard scenePhase == .active else { return }
                    remote.appBecameActive()
                    // Opening the app reads everything; after that the loop stays light.
                    await store.refresh()
                    while !Task.isCancelled {
                        await store.autopilot()
                        do { try await Task.sleep(for: .seconds(4)) }
                        catch { return }
                        await store.poll()
                    }
                }
        }
    }
}
