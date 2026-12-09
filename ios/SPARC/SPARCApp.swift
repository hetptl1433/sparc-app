import SwiftUI
import AppIntents

@main
struct SPARCApp: App {
    @StateObject private var store: AppStore
    @StateObject private var provisioning: ProvisioningManager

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
        let shared = store ?? AppStore(client: ControllerClientRouter(bluetooth: provisioning),
                                       controllerID: { provisioning.savedController?.deviceID },
                                       controllerNameProvider: { provisioning.savedController?.displayName })
        _store = StateObject(wrappedValue: shared)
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
                .preferredColorScheme(.dark)
                .onOpenURL { url in Task { await store.handleTeslaCallback(url) } }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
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
