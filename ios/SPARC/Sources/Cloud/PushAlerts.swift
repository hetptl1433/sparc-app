import UIKit
import UserNotifications

/// Alerts from SPARC on this iPhone (sent from SPARC Admin to a signed-in owner): permission, Apple's push
/// token, and refreshing Home when one arrives. Nothing is asked until the owner creates an account.
@MainActor
final class PushAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = PushAlerts()

    /// Apple's token for this iPhone, as hex; nil until alerts are allowed.
    @Published private(set) var token: String?
    /// nil until known.
    @Published private(set) var allowed: Bool?
    @Published private(set) var denied = false
    /// Runs when an alert arrives while SPARC is open, or when one is tapped.
    var onAlert: (() -> Void)?
    /// The box whose software update alert was tapped. Only opens Software Update, which asks that box itself.
    @Published var softwareUpdateBox: String?

    func start() {
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshPermission() }
    }

    func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            allowed = true
            denied = false
            UIApplication.shared.registerForRemoteNotifications()
        case .denied:
            allowed = false
            denied = true
        default:
            allowed = false
            denied = false
        }
    }

    /// The system question, once. Later calls only read the answer.
    @discardableResult
    func request() async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await refreshPermission()
        return granted
    }

    func didRegister(_ deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        if token != hex { token = hex }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { onAlert?() }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let box = SoftwareUpdatePush.box(from: response.notification.request.content.userInfo)
        await MainActor.run {
            onAlert?()
            if let box { softwareUpdateBox = box }
        }
    }

    /// Builds signed for development get alerts through Apple's sandbox; App Store and TestFlight builds don't.
    nonisolated static let sandbox: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        guard let key = text.range(of: "<key>aps-environment</key>") else { return false }
        return text[key.upperBound...].prefix(80).contains("development")
        #endif
    }()
}

/// Hands Apple's push token to `PushAlerts`.
@MainActor
final class SPARCAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PushAlerts.shared.start()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushAlerts.shared.didRegister(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}
}
