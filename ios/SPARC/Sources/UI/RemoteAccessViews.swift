import SwiftUI
import AuthenticationServices

/// Continue with Apple: signs in, or creates the SPARC account the first time.
struct CloudSignInButton: View {
    @EnvironmentObject private var remote: RemoteAccess
    var onSignedIn: () -> Void = {}
    @State private var nonce = AppleSignInNonce.make()

    var body: some View {
        SignInWithAppleButton(.continue) { request in
            nonce = AppleSignInNonce.make()
            request.requestedScopes = [.fullName, .email]
            request.nonce = nonce.hashed
        } onCompletion: { result in
            let reply = RemoteAccess.appleToken(result)
            let raw = nonce.raw
            Task {
                if await remote.signIn(idToken: reply.token, email: reply.email, name: reply.name,
                                       cancelled: reply.cancelled, rawNonce: raw) {
                    onSignedIn()
                }
            }
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 54)
        .clipShape(Capsule())
        .disabled(remote.working)
        .opacity(remote.working ? 0.5 : 1)
        .accessibilityIdentifier("account.signIn")
    }
}

/// Name and phone number: what creating the account asks. The phone number is optional.
struct AccountDetailsForm: View {
    @EnvironmentObject private var remote: RemoteAccess
    @AppStorage(OwnerName.key) private var ownerName = ""
    @Binding var name: String
    @Binding var phone: String
    @FocusState private var focused: Field?
    private enum Field { case name, phone }

    var body: some View {
        VStack(spacing: 0) {
            field("Name", text: $name, field: .name)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .submitLabel(.next)
                .onSubmit { focused = .phone }
                .accessibilityIdentifier("account.name")
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 16)
            field("Phone number (optional)", text: $phone, field: .phone)
                .textContentType(.telephoneNumber)
                .keyboardType(.phonePad)
                .accessibilityIdentifier("account.phone")
        }
        .sparcSurface(radius: 22)
        .onAppear {
            if name.isEmpty { name = remote.profile?.name ?? remote.appleName ?? ownerName }
            if phone.isEmpty { phone = remote.profile?.phone ?? "" }
        }
    }

    private func field(_ title: String, text: Binding<String>, field: Field) -> some View {
        TextField(title, text: text)
            .sparcFont(16)
            .autocorrectionDisabled()
            .focused($focused, equals: field)
            .padding(.horizontal, 16).frame(minHeight: 52)
    }
}

/// The Settings row that opens the account.
struct AccountSettingsRow: View {
    @EnvironmentObject private var remote: RemoteAccess
    @EnvironmentObject private var store: AppStore

    private var title: String { remote.profile?.name ?? "SPARC account" }

    private var subtitle: (String, Color) {
        if !remote.available { return ("Remote access needs setup", SPARCTheme.muted) }
        if !remote.signedIn { return ("Sign in or create an account", SPARCTheme.muted) }
        if remote.needsProfile { return ("Finish creating your account", SPARCTheme.warning) }
        if remote.supported == false { return ("Remote access needs a box update", SPARCTheme.muted) }
        if store.route == .remote { return ("Connected remotely", SPARCTheme.mint) }
        if remote.isOn { return ("Remote access on", SPARCTheme.mint) }
        if remote.nearbyOnly { return ("Remote off · Works only nearby", SPARCTheme.warning) }
        return (remote.email ?? "Signed in", SPARCTheme.muted)
    }

    var body: some View {
        NavigationLink { AccountView() } label: {
            HStack(spacing: 14) {
                Image(systemName: remote.signedIn ? "person.crop.circle.fill" : "person.crop.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(remote.signedIn ? SPARCTheme.spark : SPARCTheme.muted)
                    .frame(width: 36, height: 36)
                    .background((remote.signedIn ? SPARCTheme.spark : Color.white).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).sparcFont(16, weight: .semibold).lineLimit(1)
                    Text(subtitle.0).sparcFont(12.5).foregroundStyle(subtitle.1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(SPARCTheme.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .sparcSurface(radius: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(SPARCPressStyle())
        .accessibilityIdentifier("settings.account")
        .task { await remote.refresh() }
    }
}

/// The SPARC account: sign in or create one, your details, remote access for the box in use, devices, alerts.
struct AccountView: View {
    @EnvironmentObject private var remote: RemoteAccess
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var push: PushAlerts
    @Environment(\.sparcToast) private var toast
    @State private var confirmDelete = false
    @State private var confirmSignOut = false
    @State private var confirmTurnOff = false
    @State private var editing = false
    @State private var name = ""
    @State private var phone = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Account")
                    .sparcFont(30, weight: .bold).tracking(-0.9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let message = remote.errorMessage { notice(message).padding(.top, 14) }
                if !remote.available {
                    footnote("Remote access needs a configured SPARC account service. Nearby Wi-Fi and Bluetooth still work.")
                } else if !remote.signedIn {
                    hero(symbol: "person.crop.circle.badge.plus", title: "SPARC account", subtitle: "Alerts and remote access")
                        .padding(.top, 18)
                    CloudSignInButton { Task { await remote.refresh(force: true) } }.padding(.top, 24)
                    nearbyWarning.padding(.top, 14)
                } else if remote.needsProfile || editing {
                    label(editing ? "Your details" : "Create your account")
                    AccountDetailsForm(name: $name, phone: $phone)
                    SPARCActionButton(title: editing ? "Save" : "Create account", kind: .primary, height: 54, busy: remote.working) {
                        Task {
                            if await remote.saveProfile(name: name, phone: phone, askForAlerts: !editing) {
                                if !editing { toast("Account created") }
                                editing = false
                            }
                        }
                    }
                    .disabled(remote.working).padding(.top, 16)
                    .accessibilityIdentifier("account.save")
                    if editing {
                        Button("Cancel") { editing = false; remote.errorMessage = nil }
                            .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.muted)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                } else {
                    profileCard.padding(.top, 18)
                    if store.hasPairedController {
                        label("Remote access")
                        boxToggle
                        if remote.nearbyOnly { nearbyWarning.padding(.top, 10) }
                    }
                    label("Devices")
                    devices
                    label("Alerts")
                    alertsRow
                    label("Account")
                    actions
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 40)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.black.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await remote.refreshAccount()
            await remote.refresh(force: true)
        }
        .confirmationDialog("Turn off remote access?", isPresented: $confirmTurnOff, titleVisibility: .visible) {
            Button("Turn off", role: .destructive) { Task { await remote.turnOff() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("SPARC will only work when your iPhone is near your box.") }
    }

    // MARK: Pieces

    private var profileCard: some View {
        HStack(spacing: 14) {
            BoxAvatar(name: remote.profile?.name ?? "S", size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(remote.profile?.name ?? "SPARC account").sparcFont(18, weight: .bold).lineLimit(1)
                Text([remote.profile?.phone, remote.email].compactMap { $0 }.joined(separator: " · "))
                    .sparcFont(12.5).foregroundStyle(SPARCTheme.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Edit") {
                name = remote.profile?.name ?? ""
                phone = remote.profile?.phone ?? ""
                editing = true
            }
            .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.spark)
            .accessibilityIdentifier("account.edit")
        }
        .padding(16)
        .sparcSurface(radius: 22)
    }

    private var nearbyWarning: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "location.slash").foregroundStyle(SPARCTheme.warning).accessibilityHidden(true)
            Text(remote.signedIn ? "Remote access is off. SPARC works only near your box."
                                 : "Without an account, SPARC works only near your box.")
                .sparcFont(13).foregroundStyle(SPARCTheme.warning).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account.nearbyOnly")
    }

    private var boxStatus: String {
        if remote.supported == false { return "Update your SPARC box" }
        guard remote.isOn else { return "Off" }
        if store.route == .remote { return "Connected remotely" }
        if let status = remote.status, status.linked { return status.connected ? "Online" : "Waiting for your box" }
        return "On"
    }

    private var boxToggle: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.boxName).sparcFont(16, weight: .semibold)
                Text(boxStatus).sparcFont(12.5).foregroundStyle(remote.isOn ? SPARCTheme.mint : SPARCTheme.muted)
            }
            Spacer(minLength: 8)
            if remote.working { ProgressView().tint(.white) }
            Toggle("Remote access", isOn: Binding(get: { remote.isOn }, set: { on in
                if on {
                    Task { if await remote.turnOn() { toast("Remote access on") } }
                } else {
                    confirmTurnOff = true
                }
            }))
            .labelsHidden()
            .tint(SPARCTheme.spark)
            .disabled(remote.working || remote.supported != true || !store.isControllerConnected)
            .accessibilityIdentifier("account.remoteToggle")
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .sparcSurface(radius: 22)
    }

    private var devices: some View {
        VStack(spacing: 0) {
            countRow(symbol: "shippingbox", title: "SPARC boxes", count: remote.pairedBoxes.count,
                     detail: remote.pairedBoxes.map { box in
                         box.displayName + (box.remoteBoxID != nil ? " · Remote" : "")
                     })
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 66)
            countRow(symbol: "iphone", title: "iPhones", count: remote.phones.count,
                     detail: remote.phones.map { phone in
                         phone.installation == ControllerClientIdentity.current.id ? "This iPhone" : phone.name
                     })
            if let phones = store.registeredClients?.pairedCount, store.hasPairedController {
                Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 66)
                countRow(symbol: "dot.radiowaves.left.and.right", title: "Paired with \(store.boxName)", count: phones, detail: [])
            }
        }
        .sparcSurface(radius: 22)
        .accessibilityIdentifier("account.devices")
    }

    private func countRow(symbol: String, title: String, count: Int, detail: [String]) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SPARCTheme.muted)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).sparcFont(15, weight: .semibold)
                if !detail.isEmpty {
                    Text(detail.joined(separator: ", ")).sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text("\(count)").sparcFont(17, weight: .bold).monospacedDigit()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var alertsRow: some View {
        HStack(spacing: 14) {
            Image(systemName: push.allowed == true ? "bell.badge.fill" : "bell.slash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(push.allowed == true ? SPARCTheme.spark : SPARCTheme.muted)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Alerts on this iPhone").sparcFont(15, weight: .semibold)
                Text(push.allowed == true ? "On" : push.denied ? "Off in iPhone Settings" : "Off")
                    .sparcFont(12.5).foregroundStyle(push.allowed == true ? SPARCTheme.mint : SPARCTheme.muted)
            }
            Spacer(minLength: 8)
            if push.allowed != true {
                Button(push.denied ? "Settings" : "Turn on") { Task { await remote.enableAlerts() } }
                    .sparcFont(15, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                    .accessibilityIdentifier("account.alerts")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .sparcSurface(radius: 22)
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button { confirmSignOut = true } label: {
                actionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Sign out", tint: .white)
            }
            .buttonStyle(SPARCPressStyle())
            .disabled(remote.working)
            .accessibilityIdentifier("account.signOut")
            .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await remote.signOut() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Your SPARC box keeps working nearby.") }
            Button { confirmDelete = true } label: {
                actionRow(symbol: "trash", title: "Delete account", tint: SPARCTheme.dangerText)
            }
            .buttonStyle(SPARCPressStyle())
            .disabled(remote.working)
            .accessibilityIdentifier("account.delete")
            .confirmationDialog("Delete your SPARC account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task {
                        await remote.deleteAccount()
                        if remote.errorMessage == nil { toast("Account deleted") }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Your name, phone number and alerts are deleted, and remote access turns off. Your boxes keep working nearby.") }
        }
    }

    private func hero(symbol: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(SPARCTheme.spark)
                .frame(width: 56, height: 56)
                .background(SPARCTheme.spark.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).sparcFont(17, weight: .semibold)
                Text(subtitle).sparcFont(13).foregroundStyle(SPARCTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .sparcFont(12, weight: .semibold).tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(SPARCTheme.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 8).padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func footnote(_ text: String) -> some View {
        Text(text).sparcFont(12.5).foregroundStyle(SPARCTheme.muted)
            .padding(.horizontal, 4).padding(.top, 14)
    }

    private func actionRow(symbol: String, title: String, tint: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            Text(title).sparcFont(15, weight: .semibold)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .sparcSurface(radius: 22)
        .contentShape(Rectangle())
    }

    private func notice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(SPARCTheme.danger).accessibilityHidden(true)
            Text(message).sparcFont(13).foregroundStyle(SPARCTheme.dangerText).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SPARCTheme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(SPARCTheme.danger.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
