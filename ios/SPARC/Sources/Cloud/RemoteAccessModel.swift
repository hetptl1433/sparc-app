import Foundation
import Combine
import UIKit
import AuthenticationServices

/// The SPARC account and remote access as the screens see them. All optional: without an account, or with
/// remote access off, or on a box too old for it, everything works nearby exactly as before.
@MainActor
final class RemoteAccess: ObservableObject {
    /// False until the app is built with a SPARC server (Info.plist); every account control stays hidden then.
    nonisolated static var isAvailable: Bool { CloudConfig.current != nil }

    // Account
    @Published private(set) var signedIn = false
    @Published private(set) var email: String?
    @Published private(set) var profile: CloudProfile?
    /// The profile has been asked for since signing in (so a missing one means "create your account").
    @Published private(set) var profileLoaded = false
    /// The name Apple shared at the first sign-in, to fill in the form.
    @Published private(set) var appleName: String?
    @Published private(set) var phones: [CloudPhone] = []
    @Published private(set) var linkedBoxes: [CloudBox] = []
    @Published private(set) var notifications: [CloudNotification] = []

    // The box in use
    /// What the box says; nil until asked.
    @Published private(set) var status: RemoteLinkStatus?
    /// Whether the box has remote access at all (`remote-relay`); nil until known.
    @Published private(set) var supported: Bool?

    @Published private(set) var working = false
    @Published var errorMessage: String?

    private let account: CloudAccount
    private weak var store: AppStore?
    private weak var provisioning: ProvisioningManager?
    private let push: PushAlerts?
    /// The box last asked, so Home asks once per box rather than on every visit.
    private var askedDevice: String?
    private var lastRegistration: (PhoneRegistration, Date)?
    private var watchers: Set<AnyCancellable> = []

    init(account: CloudAccount = .shared, store: AppStore, provisioning: ProvisioningManager, usesPush: Bool = true) {
        self.account = account
        self.store = store
        self.provisioning = provisioning
        self.push = usesPush ? PushAlerts.shared : nil
        guard account.config != nil else { return }
        push?.onAlert = { [weak self] in Task { await self?.refreshNotifications() } }
        // A new alert token, or a box paired or forgotten: tell the account (signed in only).
        push?.$token.dropFirst().sink { [weak self] _ in Task { await self?.registerThisPhone() } }.store(in: &watchers)
        provisioning.$savedController.map { $0?.deviceID }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in Task { await self?.registerThisPhone() } }.store(in: &watchers)
        Task { await self.loadAccount() }
    }

    var available: Bool { account.config != nil }

    /// Signed in, but the account has no name yet: the "create your account" form comes next.
    var needsProfile: Bool { signedIn && profileLoaded && profile == nil }

    /// On for the box in use: the phone knows its relay id and the box hasn't said otherwise.
    var isOn: Bool {
        provisioning?.savedController?.remoteBoxID != nil && status?.linked != false
    }

    /// Remote access is off on a box that has it: SPARC works only nearby.
    var nearbyOnly: Bool { available && supported == true && !isOn }

    /// The boxes this iPhone is paired with.
    var pairedBoxes: [PairedController] {
        guard let provisioning else { return [] }
        return (provisioning.savedController.map { [$0] } ?? []) + provisioning.otherControllers
    }

    // MARK: Home

    /// Messages from SPARC, as Home alerts. × marks one read.
    var noteAlerts: [BoxAlert] {
        notifications.map { note in
            BoxAlert(id: "note." + note.id, symbol: note.level == "warning" ? "exclamationmark.bubble" : "bell",
                     title: note.title, detail: note.body, tone: note.level == "warning" ? .warning : .info, dismissible: true)
        }
    }

    /// For owners who set up before accounts: create one, then turn on remote access. Hidden for a week with ×.
    var offerAlert: BoxAlert? {
        guard available, let store, !store.isDemo, store.hasPairedController else { return nil }
        if !signedIn || needsProfile { return BoxAlerts.accountOffer }
        return supported == true && status?.linked == false && provisioning?.savedController?.remoteBoxID == nil
            ? BoxAlerts.remoteOffer : nil
    }

    // MARK: Account

    private func loadAccount() async {
        signedIn = await account.isSignedIn
        email = await account.email
        if signedIn { await refreshAccount() }
    }

    /// Profile, iPhones, linked boxes and messages. Quietly keeps what it had when offline.
    func refreshAccount() async {
        guard available, signedIn else { return }
        do {
            async let profile = account.profile()
            async let phones = account.phones()
            async let boxes = account.boxes()
            async let notes = account.notifications()
            self.profile = try await profile
            profileLoaded = true
            self.phones = (try? await phones) ?? self.phones
            linkedBoxes = (try? await boxes) ?? linkedBoxes
            notifications = (try? await notes) ?? notifications
            await registerThisPhone()
        } catch CloudError.signedOut {
            clearAccount()
        } catch {}
    }

    func refreshNotifications() async {
        guard available, signedIn else { return }
        if let notes = try? await account.notifications() { notifications = notes }
    }

    func dismissNotification(_ id: String) async {
        notifications.removeAll { $0.id == id }
        try? await account.dismissNotification(id)
    }

    /// The Apple ID token from Sign in with Apple, or why there is none.
    nonisolated static func appleToken(_ result: Result<ASAuthorization, Error>)
        -> (token: String?, email: String?, name: String?, cancelled: Bool) {
        switch result {
        case .failure(let error):
            return (nil, nil, nil, (error as? ASAuthorizationError)?.code == .canceled)
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken, let token = String(data: data, encoding: .utf8) else { return (nil, nil, nil, false) }
            let name = credential.fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
            return (token, credential.email, name?.isEmpty == false ? name : nil, false)
        }
    }

    /// Signs in, or creates the account the first time; both are the same with Apple.
    @discardableResult
    func signIn(idToken: String?, email appleEmail: String?, name: String?, cancelled: Bool, rawNonce: String) async -> Bool {
        errorMessage = nil
        guard let idToken else {
            if !cancelled { errorMessage = "Sign in didn't finish. Try again." }
            return false
        }
        working = true
        defer { working = false }
        do {
            let session = try await account.signInWithApple(idToken: idToken, rawNonce: rawNonce)
            signedIn = true
            email = session.email ?? appleEmail
            if let name { appleName = name }
            profileLoaded = false
            await refreshAccount()
            if let provisioning, let controller = provisioning.savedController, let status {
                await reconcile(status, deviceID: controller.deviceID)
            }
            return true
        } catch {
            errorMessage = Self.message(error)
            return false
        }
    }

    /// Creates (or edits) the account's name and phone number, then offers alerts on this iPhone.
    @discardableResult
    func saveProfile(name: String, phone: String, askForAlerts: Bool = true) async -> Bool {
        errorMessage = nil
        guard let clean = CloudProfile.clean(name: name, phone: phone) else {
            errorMessage = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter your name." : "Check the phone number."
            return false
        }
        working = true
        defer { working = false }
        do {
            try await account.saveProfile(clean)
            profile = clean
            profileLoaded = true
        } catch {
            errorMessage = Self.message(error)
            return false
        }
        if askForAlerts, let push, push.allowed != true, !push.denied { await push.request() }
        await registerThisPhone(force: true)
        return true
    }

    /// Tells the account about this iPhone: name, version, alert token and paired boxes. At most daily unless changed.
    func registerThisPhone(force: Bool = false) async {
        guard available, signedIn, profile != nil else { return }
        let client = ControllerClientIdentity.current
        let registration = PhoneRegistration(installation: client.id, name: UIDevice.current.model, appVersion: client.appVersion,
                                             pushToken: push?.token, sandbox: PushAlerts.sandbox,
                                             boxDevices: pairedBoxes.map { $0.deviceID.lowercased() })
        if !force, let (last, at) = lastRegistration, last == registration, Date().timeIntervalSince(at) < 86_400 { return }
        do {
            try await account.registerPhone(registration)
            lastRegistration = (registration, Date())
            if let list = try? await account.phones() { phones = list }
        } catch {}
    }

    func enableAlerts() async {
        guard let push else { return }
        if push.denied {
            if let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) }
            return
        }
        await push.request()
        await registerThisPhone(force: true)
    }

    /// The box stays linked; this iPhone stops getting the account's alerts. Sign in again any time.
    func signOut() async {
        try? await account.forgetPhone(installation: ControllerClientIdentity.current.id)
        await account.signOut()
        await RemoteRelay.shared.disconnect()
        clearAccount()
    }

    /// Deletes the SPARC account and unlinks every box from it. Boxes keep working nearby.
    func deleteAccount() async {
        guard !working else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            try await account.deleteAccount()
            await RemoteRelay.shared.disconnect()
            provisioning?.forgetRemoteBoxes()
            clearAccount()
            askedDevice = nil
        } catch {
            errorMessage = Self.message(error)
            return
        }
        await refresh(force: true)
    }

    private func clearAccount() {
        signedIn = false
        email = nil
        profile = nil
        profileLoaded = false
        phones = []
        linkedBoxes = []
        notifications = []
        lastRegistration = nil
        errorMessage = nil
    }

    // MARK: Box

    /// Asks the box once per launch (Home), or every time (`force`, the account screen and setup).
    func refresh(force: Bool = false) async {
        guard available, let store, !store.isDemo, store.isControllerConnected, store.hasPairedController else { return }
        let deviceID = provisioning?.savedController?.deviceID ?? ""
        guard force || askedDevice != deviceID else { return }
        if askedDevice != deviceID {
            // Another box: what the last one said doesn't apply.
            supported = nil
            status = nil
        }
        askedDevice = deviceID
        do {
            let value = try await store.client.remoteStatus()
            supported = true
            status = value
            await reconcile(value, deviceID: deviceID)
        } catch {
            if RemoteAccessRequest.isUnsupported(error) {
                supported = false
                status = nil
            } else {
                askedDevice = nil  // ask again next time
            }
        }
    }

    /// Keeps the phone's saved relay id in step with the box (a reset, or turned on from another iPhone).
    private func reconcile(_ value: RemoteLinkStatus, deviceID: String) async {
        guard let provisioning, let controller = provisioning.savedController, controller.deviceID == deviceID else { return }
        guard value.linked, let box = value.boxId?.lowercased() else {
            if controller.remoteBoxID != nil { provisioning.setRemoteBoxID(nil, deviceID: deviceID) }
            return
        }
        guard signedIn, let boxes = try? await account.boxes() else { return }
        linkedBoxes = boxes
        // Turned on from another iPhone on this account: use it. Linked to another account: not ours to use.
        let onThisAccount = boxes.contains(where: { $0.id.lowercased() == box })
        if onThisAccount, controller.remoteBoxID?.lowercased() != box {
            provisioning.setRemoteBoxID(box, deviceID: deviceID)
        } else if !onThisAccount, controller.remoteBoxID != nil {
            provisioning.setRemoteBoxID(nil, deviceID: deviceID)
        }
    }

    /// Links the box (nearby) to this account. The box gets a one-time code, never a key to the car.
    @discardableResult
    func turnOn() async -> Bool {
        guard let store, let provisioning, let controller = provisioning.savedController, let config = account.config,
              !working else { return false }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            let code = try await account.createLinkCode()
            let value = try await store.client.remoteLink(config: config, code: code)
            supported = true
            status = value
            guard value.linked, let box = value.boxId else {
                throw CloudError.server(value.error ?? "Your SPARC box couldn't reach the SPARC server.")
            }
            provisioning.setRemoteBoxID(box.lowercased(), deviceID: controller.deviceID)
            if let boxes = try? await account.boxes() { linkedBoxes = boxes }
            return true
        } catch {
            if RemoteAccessRequest.isUnsupported(error) { supported = false }
            errorMessage = Self.message(error)
            return false
        }
    }

    /// Unlinks the box. When it can't be reached, the account drops it and the box notices on its next check-in.
    func turnOff() async {
        guard let store, let provisioning, let controller = provisioning.savedController, !working else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        var reachedBox = true
        do { status = try await store.client.remoteUnlink() } catch { reachedBox = false }
        if let box = controller.remoteBoxID ?? status?.boxId {
            do { try await account.removeBox(box) } catch {
                if !reachedBox {
                    errorMessage = Self.message(error)
                    return
                }
            }
        }
        if !reachedBox { status = .off }
        provisioning.setRemoteBoxID(nil, deviceID: controller.deviceID)
        linkedBoxes.removeAll { $0.deviceID.lowercased() == controller.deviceID.lowercased() }
    }

    /// The relay link is dropped while the app is in the background; the next request reopens it.
    func appMovedToBackground() {
        Task { await RemoteRelay.shared.disconnect() }
    }

    func appBecameActive() {
        Task {
            await refreshNotifications()
            await push?.refreshPermission()
        }
    }

    private static func message(_ error: Error) -> String {
        if RemoteAccessRequest.isUnsupported(error) { return RemoteAccessRequest.updateBox }
        return (error as? LocalizedError)?.errorDescription ?? "Something went wrong. Try again."
    }
}
