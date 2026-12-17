import Foundation
import Combine
@preconcurrency import CoreBluetooth

enum ControllerWiFiCredentials {
    static func validate(ssid: String, password: String) throws {
        let hexPSK = password.utf8.count == 64 && password.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
        guard (1...32).contains(ssid.utf8.count), !ssid.contains("\0"), !password.contains("\0"),
              (8...63).contains(password.utf8.count) || hexPSK else {
            throw ControllerConnectionError.unavailable("Enter a Wi-Fi name and a WPA2/WPA3 personal password (8–63 bytes or 64 hex digits).")
        }
    }
}

/// What the Pi reports for the Status screen: its health, Bluetooth and Wi-Fi.
struct ControllerStatus: Equatable, Sendable {
    struct WiFi: Equatable, Sendable {
        let connected: Bool
        let ssid: String?
        /// The Pi accepts a new network while it is offline, or in the first ten minutes after it starts.
        let canSetUp: Bool

        /// The box takes a new network while it is offline, or for this long after it starts.
        static let setupWindow: TimeInterval = 600

        /// Whether the box still needs a Wi-Fi network. Boxes before December 2026 call a box with no Wi-Fi in
        /// reach connected, so the app doesn't take "connected" alone: a box on Wi-Fi names its network, and a
        /// box on the internet keeps its clock right.
        func needsNetwork(clockOffset: TimeInterval?) -> Bool { !connected || ssid == nil || clockOffset != nil }

        /// Whether the box is on this network now.
        func isOn(_ network: String) -> Bool { connected && ssid == network }

        /// How long setup stays open, when only the ten minutes after the box started keep it open (the box
        /// believes it is online). Nil when setup is closed, or open for as long as the box stays offline.
        func setupClosesIn(uptimeSeconds: Int) -> TimeInterval? {
            guard canSetUp, connected else { return nil }
            return max(0, Self.setupWindow - TimeInterval(uptimeSeconds))
        }
    }
    let uptimeSeconds: Int
    let temperatureC: Double?
    let bluetooth: Bool
    /// Nil when this controller keeps its own network settings.
    let wifi: WiFi?

    init?(_ body: [String: WireValue]) {
        guard case .number(let uptime)? = body["uptimeSeconds"], uptime >= 0,
              let seconds = Int(exactly: uptime), case .bool(let bluetooth)? = body["bluetooth"] else { return nil }
        uptimeSeconds = seconds
        self.bluetooth = bluetooth
        if case .number(let celsius)? = body["temperatureC"], celsius.isFinite, (-100...200).contains(celsius) { temperatureC = celsius } else { temperatureC = nil }
        if case .object(let fields)? = body["wifi"], case .bool(let connected)? = fields["connected"],
           case .bool(let canSetUp)? = fields["canSetUp"] {
            wifi = WiFi(connected: connected, ssid: fields["ssid"]?.string, canSetUp: canSetUp)
        } else {
            wifi = nil
        }
    }
}

struct ControllerWiFiNetwork: Identifiable, Equatable, Sendable {
    let ssid: String
    let strength: Int
    var id: String { ssid }

    /// Password-protected networks only: the Pi joins WPA2/WPA3 personal networks.
    static func list(_ body: [String: WireValue]) -> [ControllerWiFiNetwork] {
        guard case .array(let items)? = body["networks"] else { return [] }
        return items.compactMap { item in
            guard case .object(let fields) = item, let ssid = fields["ssid"]?.string, !ssid.isEmpty,
                  case .number(let strength)? = fields["strength"], (0...100).contains(strength),
                  let percent = Int(exactly: strength), fields["secured"] == .bool(true) else { return nil }
            return ControllerWiFiNetwork(ssid: ssid, strength: percent)
        }
    }
}

struct DiscoveredController: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}
enum ProvisioningStage: String { case idle, scanning, connecting, needsKey, paired, configuringWiFi, ready }

/// A bounded FIFO for one radio. Cancelled views release their waiting request
/// without keeping a continuation alive until a long network action finishes.
@MainActor
final class ControllerExchangeGate {
    private let limit: Int
    private var occupied = false
    private var waiters: [(UUID, CheckedContinuation<Void, Error>)] = []
    var waitingCount: Int { waiters.count }
    init(limit: Int = 8) { self.limit = max(1, limit) }
    func acquire() async throws {
        try Task.checkCancellation()
        if !occupied { occupied = true; return }
        guard waiters.count < limit else { throw ControllerConnectionError.unavailable("Your SPARC box is busy. Wait for the current requests to finish.") }
        let id = UUID()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: ControllerConnectionError.cancelled); return }
                waiters.append((id, continuation))
            }
        }, onCancel: { [weak self] in Task { @MainActor in self?.cancel(id) } })
    }
    /// Once a framed exchange starts, the shared session owns it through the
    /// final write acknowledgment. A disappearing view can cancel its result,
    /// but cannot leave half a frame or a late acknowledgment for the next caller.
    /// The operation supplies its own connection/challenge/response timeouts.
    func perform<Value: Sendable>(_ operation: @escaping @MainActor @Sendable () async throws -> Value) async throws -> Value {
        try await acquire()
        do { try Task.checkCancellation() }
        catch { release(); throw error }
        let exchange = Task { @MainActor in
            defer { self.release() }
            return try await operation()
        }
        let result = await exchange.result
        try Task.checkCancellation()
        return try result.get()
    }
    func release() {
        if waiters.isEmpty { occupied = false }
        else { waiters.removeFirst().1.resume() }
    }
    func cancelQueued() {
        let queued = waiters; waiters.removeAll()
        for (_, continuation) in queued { continuation.resume(throwing: ControllerConnectionError.cancelled) }
    }
    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.0 == id }) else { return }
        waiters.remove(at: index).1.resume(throwing: ControllerConnectionError.cancelled)
    }
}

/// Core Bluetooth is deliberately initialized only after the user chooses Scan.
@MainActor final class ProvisioningManager: NSObject, ObservableObject, BluetoothControllerTransport, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "7C49B5A0-8D22-4FB8-A3A8-6D7703100001")
    private static let infoUUID = CBUUID(string: "7C49B5A0-8D22-4FB8-A3A8-6D7703100002")
    private static let writeUUID = CBUUID(string: "7C49B5A0-8D22-4FB8-A3A8-6D7703100003")
    private static let notifyUUID = CBUUID(string: "7C49B5A0-8D22-4FB8-A3A8-6D7703100004")
    @Published private(set) var devices: [DiscoveredController] = []
    @Published private(set) var stage: ProvisioningStage = .idle
    @Published var errorMessage: String?
    @Published private(set) var statusMessage = "Connect your SPARC box to your home network, or scan nearby using Bluetooth."
    @Published private(set) var connectedDeviceName: String?
    @Published private(set) var savedController: PairedController?
    @Published private(set) var pendingController: PairedController?
    @Published private(set) var isWorking = false
    @Published private(set) var controllerStatus: ControllerStatus?
    @Published private(set) var wifiNetworks: [ControllerWiFiNetwork] = []
    @Published private(set) var statusWorking = false
    @Published private(set) var statusError: String?
    @Published private(set) var wifiNotice: String?
    /// The notice reports a failure (shown as an error), not progress.
    @Published private(set) var wifiNoticeIsError = false
    /// A Wi-Fi scan or join is on its way. Separate from status reads, so a background status read never
    /// blocks or silently drops the owner's tap.
    @Published private(set) var wifiBusy = false
    /// When the box stops taking Wi-Fi changes, when only its first ten minutes keep setup open.
    @Published private(set) var wifiSetupClosesAt: Date?
    /// How the last Wi-Fi join ended, for a success or error haptic.
    struct WiFiJoinOutcome: Equatable { let attempt: Int; let joined: Bool }
    @Published private(set) var wifiJoinOutcome: WiFiJoinOutcome?
    private func finishJoin(_ joined: Bool) -> Bool {
        wifiJoinOutcome = WiFiJoinOutcome(attempt: (wifiJoinOutcome?.attempt ?? 0) + 1, joined: joined)
        return joined
    }
    /// Controllers paired before, kept on this iPhone to switch back to. Only `savedController` is ever used.
    @Published private(set) var otherControllers: [PairedController] = []
    /// Whether the controller being set up accepts a short pairing code. Without one, only its 64-character
    /// setup key works, and the Pi does not answer a request sealed with anything else.
    @Published private(set) var acceptsPairingCode = false
    /// Goes up each time a pairing is saved, so a setup screen can tell a pairing it started from the box it opened with.
    @Published private(set) var pairingsCompleted = 0
    /// Set by the owner before connecting another controller: true keeps the current one to switch back to,
    /// false replaces it. Back to true after each pairing.
    var keepsPreviousController = true
    var controllerForSetup: PairedController? { pendingController ?? savedController }
    /// Copying an SD card does not copy its radio. Names alone must never
    /// identify the saved controller while both original and replacement run.
    func isSavedController(_ device: DiscoveredController) -> Bool {
        savedController?.bluetoothPeripheralID.flatMap(UUID.init(uuidString:)) == device.id
    }
    /// Status and Wi-Fi setup use the saved, encrypted Bluetooth pairing and never move it to the LAN.
    private var bluetoothController: PairedController? {
        savedController.flatMap { $0.bluetoothPeripheralID == nil ? nil : $0 }
    }
    private var generation: UInt64 = 0
    private let vault: any ControllerCredentialStore
    private let verifyController: @Sendable (PairedController) async throws -> Void
    private let pairController: @Sendable (String, String) async throws -> PairedController
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var infoCharacteristic: CBCharacteristic?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var info: ControllerInfo?
    private var codec: ControllerWireCodec?
    private var pending: CheckedContinuation<ControllerWireResponse, Error>?
    private var pendingID: String?
    private var pendingResponse: Result<ControllerWireResponse, Error>?
    private var writeInFlight = false
    private var chunks: [Data] = []
    private var receiveBuffer = ControllerNotificationStream()
    private var timeoutTask: Task<Void, Never>?
    private var wantsScan = false
    private var reconnectCandidate: PairedController?
    private var connectionWaiter: CheckedContinuation<Void, Error>?
    private var challengeWaiter: CheckedContinuation<ControllerInfo, Error>?
    private var connectionAttemptID: UUID?
    private var challengeAttemptID: UUID?
    private let exchangeGate = ControllerExchangeGate()
    /// True from Search until the owner pairs a controller, reconnects the saved one, or
    /// cancels/leaves setup. The 15-second scan ends long before the owner taps a result,
    /// and the app's background refresh (every 4 seconds, plus the refreshes each screen
    /// runs when it appears) must not take the radio back to the saved controller in
    /// between: that hid the found list behind "Connecting securely" and could switch the
    /// screen to the saved Pi while the owner was choosing another one.
    @Published private(set) var isChoosingController = false
    /// Like headphones: with a saved Bluetooth box, SPARC keeps a connection request open with iOS whenever the
    /// link is down. iOS connection requests never expire, so iOS reconnects the moment the box is in range or
    /// back from a restart, with SPARC open, in the background, or relaunched by iOS (state restoration), and
    /// opening the app rarely waits for a connection.
    private var holdingLink = false
    /// A link SPARC itself just reset; its disconnect callback opens the standing request again.
    private var reholdAfterDisconnect: UUID?
    /// The box's link as iOS kept it while SPARC was closed.
    private var restoredPeripheral: CBPeripheral?
    static let restoreIdentifier = "com.hetpatel.sparc.controller-link"

    init(vault: any ControllerCredentialStore = ControllerVault.shared,
         verifyController: (@Sendable (PairedController) async throws -> Void)? = nil,
         pairController: (@Sendable (String, String) async throws -> PairedController)? = nil) {
        self.vault = vault
        self.verifyController = verifyController ?? { paired in try await LocalControllerClient(vault: vault).ping(paired) }
        self.pairController = pairController ?? { host, key in try await LocalControllerClient(vault: vault).pair(host: host, setupKey: key) }
        super.init()
        do { savedController = try vault.load() } catch { errorMessage = error.localizedDescription }
        otherControllers = ((try? vault.loadOthers()) ?? []).filter { $0.deviceID != savedController?.deviceID }
    }
    #if DEBUG
    /// The simulator has no Bluetooth: `--fake-box` stands in a paired box that answers status and Wi-Fi.
    /// With `nearby`, the box isn't paired yet: a scan finds it and it pairs with `code` (0000 unless told otherwise).
    private var fakeBox: FakeBluetoothBox?
    private var fakeBoxNearby = false
    private var fakeBoxCode = ControllerPairingCode.default
    private static let fakeBoxPeripheral = UUID(uuidString: "FA4E0B0C-0000-4000-8000-0000000000FA")!
    private static var fakePairedBox: PairedController {
        PairedController(deviceID: "fa4e0b0c-5a2c-4d1e-9a7b-0c1d2e3f4a5b", deviceName: "SPARC", host: "sparc.local",
                         setupKey: String(repeating: "0", count: 64), bluetoothPeripheralID: "FAKE-BOX")
    }
    func useFakeBox(wifi: String, nearby: Bool = false, code: String? = nil) {
        fakeBox = FakeBluetoothBox(mode: wifi)
        fakeBoxNearby = nearby
        if let code { fakeBoxCode = code }
        savedController = nearby ? nil : Self.fakePairedBox
        otherControllers = []
    }
    private func fakeScan() {
        stage = .scanning; statusMessage = "Looking for nearby SPARC controllers…"
        let attempt = generation
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled, self.generation == attempt, self.stage == .scanning else { return }
            if self.fakeBoxNearby {
                self.devices = [DiscoveredController(id: Self.fakeBoxPeripheral, name: "SPARC-FA4E", rssi: -48)]
            }
            try? await Task.sleep(nanoseconds: 13_000_000_000)
            guard !Task.isCancelled, self.generation == attempt else { return }
            self.finishScanning()
        }
    }
    private func fakeConnect(_ device: DiscoveredController) {
        generation &+= 1; timeoutTask?.cancel(); wantsScan = false; errorMessage = nil; isWorking = false
        connectedDeviceName = device.name; acceptsPairingCode = false
        stage = .connecting; statusMessage = "Connecting to \(device.name)…"
        let attempt = generation
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard generation == attempt, stage == .connecting else { return }
            // As a real box: offers a pairing code, and the default one is tried first.
            stage = .needsKey; acceptsPairingCode = true
            statusMessage = "Connecting to your SPARC box…"
            await pair(setupKey: ControllerPairingCode.default, automatic: true)
        }
    }
    private func fakePair(_ entered: String, automatic: Bool) async {
        let attempt = generation; isWorking = true; errorMessage = nil
        defer { if generation == attempt { isWorking = false } }
        try? await Task.sleep(nanoseconds: automatic ? 800_000_000 : 1_500_000_000)
        guard generation == attempt, stage == .needsKey else { return }
        if entered == fakeBoxCode {
            fakeBoxNearby = false
            try? saveVerified(Self.fakePairedBox)
        } else if automatic {
            statusMessage = "Enter this controller’s pairing code or its 64-character setup key."
        } else {
            errorMessage = "No answer from your SPARC box. The code or setup key is probably wrong. Check it and try again."
        }
    }
    #endif

    /// Record the owner's setup intent before Core Bluetooth can call back.
    /// Runtime polling must not replace this intent with an old saved peripheral.
    func prepareForBluetoothSetup() {
        cancel(); errorMessage = nil; devices = []; peripherals = [:]; wantsScan = true
        isChoosingController = true
        stage = .scanning
        statusMessage = "Preparing to find your SPARC box…"
    }
    private func makeCentral() -> CBCentralManager {
        CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier])
    }
    /// At launch with a saved Bluetooth box (so Bluetooth permission was already given), connect now rather than on
    /// the first refresh. Creating the central at launch also lets iOS hand back a link it kept while SPARC was closed.
    func holdSavedLinkAtLaunch() {
        guard bluetoothController != nil, central == nil else { return }
        central = makeCentral()
    }
    func startScan() {
        prepareForBluetoothSetup()
        #if DEBUG
        if fakeBox != nil { fakeScan(); return }
        #endif
        if central == nil { central = makeCentral() }
        else if central?.state == .poweredOn { beginScan() }
        else { explainBluetoothState() }
    }
    private func beginScan() {
        guard wantsScan else { return }
        stage = .scanning; statusMessage = "Looking for nearby SPARC controllers…"
        central?.scanForPeripherals(withServices: [Self.serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.finishScanning()
        }
    }
    /// Ends the 15-second scan. The list it found stays available while the owner chooses.
    func finishScanning() {
        guard stage == .scanning else { return }
        central?.stopScan(); stage = .idle; wantsScan = false
        statusMessage = devices.isEmpty ? "No SPARC box found. Bring it nearby and open its setup window, then scan again." : "Choose your SPARC box below."
    }
    func connect(_ device: DiscoveredController) {
        #if DEBUG
        if fakeBox != nil, device.id == Self.fakeBoxPeripheral { fakeConnect(device); return }
        #endif
        guard let candidate = peripherals[device.id], central?.state == .poweredOn else { return }
        exchangeGate.cancelQueued()
        generation &+= 1; failConnectionWaiters(ControllerConnectionError.cancelled); failPending(ControllerConnectionError.cancelled); pendingController = nil; isWorking = false
        timeoutTask?.cancel(); central?.stopScan(); wantsScan = false; errorMessage = nil
        if let old = peripheral, old.identifier != candidate.identifier { central?.cancelPeripheralConnection(old) }
        peripheral = candidate; candidate.delegate = self; connectedDeviceName = device.name
        info = nil; codec = nil; infoCharacteristic = nil; writeCharacteristic = nil; notifyCharacteristic = nil
        acceptsPairingCode = false
        receiveBuffer = ControllerNotificationStream()
        stage = .connecting; statusMessage = "Connecting to \(device.name)…"
        central?.connect(candidate)
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self, self.stage == .connecting else { return }
            self.connectionFailed(ControllerConnectionError.timeout)
        }
    }
    /// `automatic`: the app is trying the default code by itself. A wrong code just shows the code field, with no
    /// error about a code nobody typed.
    func pair(setupKey: String, automatic: Bool = false) async {
        #if DEBUG
        if fakeBox != nil, peripheral == nil, stage == .needsKey, !isWorking {
            await fakePair(setupKey.trimmingCharacters(in: .whitespacesAndNewlines), automatic: automatic)
            return
        }
        #endif
        guard stage == .needsKey, let info, !isWorking else { return }
        let entered = setupKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // The Pi silently ignores a request sealed with the wrong key, so sending a short code to a
        // controller that has none would only wait for a reply that never comes.
        if ControllerPairingCode.setupKey(for: entered) != nil, !info.capabilities.contains("pairing-code") {
            errorMessage = ControllerPairingCode.notOffered
            return
        }
        let attempt = generation; isWorking = true; errorMessage = nil
        defer { if generation == attempt { isWorking = false } }
        let setupKey = ControllerPairingCode.setupKey(for: entered) ?? entered
        do {
            codec = try ControllerWireCodec(setupKey: setupKey, info: info, client: .current)
            let reply = try await exchange(operation: "pair")
            guard generation == attempt else { return }
            guard reply.body?["deviceId"]?.string == info.deviceId else { throw ControllerConnectionError.invalidMessage }
            let host = reply.body?["host"]?.string ?? "sparc-\(info.deviceId.prefix(8)).local"
            guard let peripheral else { throw ControllerConnectionError.cancelled }
            let paired = PairedController(deviceID: info.deviceId, deviceName: info.name, host: host,
                                          setupKey: setupKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                                          bluetoothPeripheralID: peripheral.identifier.uuidString)
            // An authenticated BLE ping proves the transport that will actually carry controls.
            // No LAN request or untrusted advertised host is needed for Bluetooth-only use.
            let proof = try await exchange(operation: "ping")
            guard proof.body?["deviceId"]?.string == paired.deviceID,
                  proof.body?["connected"] == .bool(true) else { throw ControllerConnectionError.invalidMessage }
            try Task.checkCancellation()
            guard generation == attempt else { return }
            try saveVerified(paired)
        } catch {
            guard generation == attempt else { return }
            if Task.isCancelled || error is CancellationError { cancel(); return }
            pendingController = nil; codec = nil
            // No reply to `pair` almost always means the code or key was wrong: the Pi drops what it can't open.
            if automatic {
                errorMessage = nil
                statusMessage = "Enter this controller’s pairing code or its 64-character setup key."
            } else if case .timeout? = error as? ControllerConnectionError {
                errorMessage = "No answer from your SPARC box. The code or setup key is probably wrong. Check it and try again."
            } else {
                errorMessage = error.localizedDescription
            }
            stage = peripheral == nil ? .idle : .needsKey
        }
    }
    func refreshStatus() async {
        guard let paired = bluetoothController, !statusWorking else { return }
        statusWorking = true
        defer { statusWorking = false }
        do {
            let body = try await routedExchange(controller: paired, operation: "status", body: [:], timeout: 15)
            guard let status = ControllerStatus(body) else { throw ControllerConnectionError.invalidMessage }
            controllerStatus = status
            wifiSetupClosesAt = status.wifi?.setupClosesIn(uptimeSeconds: status.uptimeSeconds).map { Date().addingTimeInterval($0) }
            statusError = nil
        } catch {
            guard !Task.isCancelled, !ControllerRequestCancellation.contains(error) else { return }
            statusError = error.localizedDescription
        }
    }

    /// A screen starting fresh (a new join sheet, or after a confirmed join) drops the last Wi-Fi message.
    func clearWiFiNotice() {
        guard !wifiBusy else { return }
        setWiFiNotice(nil)
    }

    private func setWiFiNotice(_ text: String?, error: Bool = false) {
        wifiNotice = text; wifiNoticeIsError = error && text != nil
    }

    /// A scan or join waits for a status read already on its way (at most 20 s) instead of being dropped:
    /// the screen reads status when it opens, and a tap at that moment must still work.
    private func waitForStatusRead() async {
        for _ in 0..<100 where statusWorking { try? await Task.sleep(nanoseconds: 200_000_000) }
    }

    func scanWiFi() async {
        guard let paired = bluetoothController, !wifiBusy else { return }
        wifiBusy = true
        defer { wifiBusy = false }
        await waitForStatusRead()
        setWiFiNotice(nil)
        do {
            // The box reads its network state (up to 10 s) and then scans (up to 20 s) before it answers.
            let body = try await routedExchange(controller: paired, operation: "wifi.scan", body: [:], timeout: 45)
            wifiNetworks = ControllerWiFiNetwork.list(body)
            if wifiNetworks.isEmpty {
                setWiFiNotice("No networks found. Scan again, or tap Other… to type one.")
            }
        } catch {
            guard !Task.isCancelled, !ControllerRequestCancellation.contains(error) else { return }
            setWiFiNotice(error.localizedDescription, error: true)
            // Setup may have closed (the box's ten minutes ran out): read status so the screen can say what to do.
            await refreshStatus()
        }
    }

    /// Sends the network over Bluetooth. If joining fails, the box goes back to its previous network.
    /// The box joins Wi-Fi on the same radio it uses for Bluetooth, so the link can drop while it joins and its
    /// answer is lost even when it joined. Then the app asks the box which network it is on before saying anything.
    @discardableResult
    func configureWiFi(ssid: String, password: String) async -> Bool {
        guard let paired = bluetoothController, !wifiBusy else { return false }
        do { try ControllerWiFiCredentials.validate(ssid: ssid, password: password) }
        catch { setWiFiNotice(error.localizedDescription, error: true); return false }
        wifiBusy = true
        defer { wifiBusy = false }
        await waitForStatusRead()
        setWiFiNotice("Joining \(ssid)…")
        do {
            let body = try await routedExchange(controller: paired, operation: "wifi.provision",
                                                body: ["ssid": .string(ssid), "password": .string(password)], timeout: 75)
            guard body["connected"] == .bool(true) else { throw ControllerConnectionError.invalidMessage }
            return await joined(ssid)
        } catch {
            if Self.wifiJoinMayHaveWorked(error) {
                setWiFiNotice("Still joining \(ssid)…")
                // The box may still be joining (up to a minute), and it answers this phone in order.
                for _ in 0..<9 {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    await refreshStatus()
                    if controllerStatus?.wifi?.isOn(ssid) == true { return await joined(ssid) }
                }
            } else {
                await refreshStatus()
                if controllerStatus?.wifi?.isOn(ssid) == true { return await joined(ssid) }
            }
            setWiFiNotice(Self.wifiJoinFailure(error, setupClosed: controllerStatus?.wifi?.canSetUp == false), error: true)
            return finishJoin(false)
        }
    }

    private func joined(_ ssid: String) async -> Bool {
        wifiNetworks = []
        setWiFiNotice("Joined \(ssid).")
        await refreshStatus()
        return finishJoin(true)
    }

    /// The box answered with a reason (or nothing was sent): it did not join. Any other failure is a lost
    /// Bluetooth link or a late answer, after which the box may well be on the new network.
    nonisolated static func wifiJoinMayHaveWorked(_ error: Error) -> Bool {
        switch error as? ControllerConnectionError {
        case .unavailable?, .cancelled?, .invalidKey?, .notPaired?: return false
        default: return true
        }
    }

    /// What to tell the owner when the box didn't join, with the usual real-world reasons.
    nonisolated static func wifiJoinFailure(_ error: Error, setupClosed: Bool) -> String {
        if setupClosed {
            return "Your SPARC box stopped taking Wi-Fi changes. Restart it to try again."
        }
        guard case .unavailable(let reason)? = error as? ControllerConnectionError else {
            return "Your SPARC box didn't confirm it joined. Move closer and try again."
        }
        // Anything else the box (or this phone, before sending) said is already the reason and its fix.
        guard reason.localizedCaseInsensitiveContains("could not join") else { return reason }
        return "Couldn't join. Check the password. Your SPARC box needs a 2.4 GHz network with WPA2."
    }
    /// First-time LAN setup needs only a local address and the owner's private key.
    /// The transport authenticates pair + ping before this method can persist anything.
    func pairOnLAN(host: String, setupKey: String) async {
        guard !isWorking else { return }
        cancel()
        let attempt = generation; isWorking = true; stage = .connecting
        defer { if generation == attempt { isWorking = false } }
        errorMessage = nil; statusMessage = "Verifying your SPARC box's private setup key over the home network…"
        do {
            _ = try ControllerAddress.url(host: host, port: 8766, path: "/v1/info")
            let paired = try await pairController(host, setupKey)
            try Task.checkCancellation()
            guard generation == attempt else { return }
            try saveVerified(paired)
        } catch {
            guard generation == attempt else { return }
            if Task.isCancelled || error is CancellationError { cancel(); return }
            stage = .idle; errorMessage = error.localizedDescription
            statusMessage = "Use the same home network and open your SPARC box's setup window, then retry."
        }
    }
    func connectOnLAN(host: String) async {
        guard !isWorking, controllerForSetup != nil else { return }
        let attempt = generation; isWorking = true
        defer { if generation == attempt { isWorking = false } }
        errorMessage = nil; statusMessage = "Verifying your SPARC box on your home network…"
        do {
            try await verifyLAN(host: host, attempt: attempt)
        } catch { guard generation == attempt else { return }; if Task.isCancelled || error is CancellationError { cancel(); return }; stage = .paired; errorMessage = error.localizedDescription; statusMessage = "Use the same home network as your SPARC box. You can retry with its private IP address." }
    }
    private func verifyLAN(host: String, attempt: UInt64) async throws {
        guard var paired = controllerForSetup else { throw ControllerConnectionError.notPaired }
        _ = try ControllerAddress.url(host: host, port: paired.port, path: "/v1/info")
        paired.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        paired.bluetoothPeripheralID = nil
        try await verifyController(paired)
        try Task.checkCancellation()
        guard generation == attempt else { throw ControllerConnectionError.cancelled }
        try saveVerified(paired)
    }
    private func saveVerified(_ paired: PairedController) throws {
        let previous = savedController
        var others = otherControllers.filter { $0.deviceID != paired.deviceID }
        if keepsPreviousController, let previous, previous.deviceID != paired.deviceID {
            others.insert(previous, at: 0)
        }
        try vault.save(paired); savedController = paired; pendingController = nil
        pairingsCompleted += 1
        keepsPreviousController = true
        if others != otherControllers {
            // The new pairing is already saved; a failure here only loses the list to switch back to.
            try? vault.saveOthers(others)
            otherControllers = others
        }
        isChoosingController = false
        if paired.bluetoothPeripheralID == nil { stopBluetooth() }
        stage = .ready
        statusMessage = paired.bluetoothPeripheralID == nil
            ? "Connected securely over your home network. Schedules can now be saved to your SPARC box."
            : "Connected securely over Bluetooth. Schedules and controls communicate directly with your SPARC box."
    }

    /// Makes a kept controller the one SPARC uses. The current one is kept to switch back to.
    /// Nothing is sent to either Pi; the app reconnects to the chosen one like it does at launch.
    func switchController(to chosen: PairedController) {
        guard let index = otherControllers.firstIndex(where: { $0.deviceID == chosen.deviceID }) else { return }
        cancel()
        var others = otherControllers
        others.remove(at: index)
        if let current = savedController { others.insert(current, at: 0) }
        do {
            try vault.save(chosen)
            try vault.saveOthers(others)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        savedController = chosen; otherControllers = others
        controllerStatus = nil; wifiNetworks = []; statusError = nil; wifiNotice = nil; wifiNoticeIsError = false; wifiSetupClosesAt = nil
        statusMessage = "Switched to \(chosen.bluetoothName). It reconnects when it's nearby."
        holdSavedLink()
    }

    /// Remembers (or forgets) a box's id on the SPARC relay, so the app can reach it from anywhere.
    func setRemoteBoxID(_ id: String?, deviceID: String) {
        do {
            if var current = savedController, current.deviceID == deviceID {
                guard current.remoteBoxID != id else { return }
                current.remoteBoxID = id
                try vault.save(current)
                savedController = current
            } else if let index = otherControllers.firstIndex(where: { $0.deviceID == deviceID }) {
                var others = otherControllers
                guard others[index].remoteBoxID != id else { return }
                others[index].remoteBoxID = id
                try vault.saveOthers(others)
                otherControllers = others
            }
        } catch { errorMessage = error.localizedDescription }
    }

    /// After the account is deleted no box is reachable remotely.
    func forgetRemoteBoxes() {
        if let current = savedController, current.remoteBoxID != nil { setRemoteBoxID(nil, deviceID: current.deviceID) }
        for other in otherControllers where other.remoteBoxID != nil { setRemoteBoxID(nil, deviceID: other.deviceID) }
    }

    /// Removes a kept controller from this iPhone. The controller in use is never touched here.
    func removeOtherController(_ controller: PairedController) {
        let others = otherControllers.filter { $0.deviceID != controller.deviceID }
        do { try vault.saveOthers(others); otherControllers = others }
        catch { errorMessage = error.localizedDescription }
    }

    func reconnectSavedController() async {
        guard let paired = savedController, !wantsScan, (stage == .idle || stage == .ready), !isWorking else { return }
        if paired.bluetoothPeripheralID == nil { await connectOnLAN(host: paired.host); return }
        let attempt = generation
        errorMessage = nil
        // The owner picked the saved controller; if it can't be reached, they keep choosing.
        let wasChoosing = isChoosingController
        isChoosingController = false
        do {
            let proof = try await exchangeBLE(controller: paired, operation: "ping", body: [:])
            try Task.checkCancellation()
            guard generation == attempt else { return }
            guard proof["deviceId"]?.string == paired.deviceID, proof["connected"] == .bool(true) else {
                throw ControllerConnectionError.invalidMessage
            }
            stage = .ready
            statusMessage = "Your SPARC box is connected."
        } catch {
            guard generation == attempt else { return }
            if Task.isCancelled || error is CancellationError { cancel(); return }
            errorMessage = error.localizedDescription
            stage = .idle
            isChoosingController = wasChoosing
        }
    }

    /// Used by the routed app client, with the same central manager as pairing.
    /// Every operation obtains a fresh boot challenge and never retries a mutation.
    func exchangeBLE(controller: PairedController, operation: String,
                     body: [String: WireValue]) async throws -> [String: WireValue] {
        // Savings, history and rates are the largest replies; on a Pi that still sends 20-byte notifications
        // they can need more than 15 seconds, and a timeout there must not look like a lost controller.
        let timeout: UInt64 = (operation.hasPrefix("tesla_") || operation == "activate_connection") ? 45
            : (["get_savings", "get_history", "get_rates"].contains(operation) ? 40
            : (["check_smart_plug", "set_smart_plug_power", "find_smart_plugs", "software_update_check"].contains(operation) ? 30 : 15))
        return try await routedExchange(controller: controller, operation: operation, body: body, timeout: timeout)
    }

    /// Joining Wi-Fi can take the Pi up to a minute, so callers choose how long to wait.
    private func routedExchange(controller: PairedController, operation: String,
                                body: [String: WireValue], timeout: UInt64) async throws -> [String: WireValue] {
        #if DEBUG
        if let fakeBox { return try await fakeBox.answer(operation, body) }
        #endif
        // The gate drops canceled queued callers. An active exchange belongs to
        // this app-wide session, so navigation/scene cancellation cannot drop BLE.
        return try await exchangeGate.perform { [self] in
            try await sessionExchange(controller: controller, operation: operation, body: body, timeout: timeout)
        }
    }

    private func sessionExchange(controller: PairedController, operation: String,
                                 body: [String: WireValue], timeout: UInt64) async throws -> [String: WireValue] {
        // Covers every automatic path: the app-wide refresh loop, screen refreshes,
        // history, Status and Wi-Fi all reach the radio through here.
        guard !isChoosingController else {
            throw ControllerConnectionError.unavailable("Finish choosing your SPARC box in Settings, or cancel the search, then try again.")
        }
        guard !wantsScan, (stage == .idle || stage == .ready),
              !isWorking, pending == nil, connectionWaiter == nil, challengeWaiter == nil else {
            throw ControllerConnectionError.unavailable("Your SPARC box is busy. Wait for the current request to finish.")
        }
        guard let identifier = controller.bluetoothPeripheralID, UUID(uuidString: identifier) != nil else {
            throw ControllerConnectionError.invalidMessage
        }
        let attempt = generation
        isWorking = true
        defer { if generation == attempt { isWorking = false } }
        try await ensureBluetoothConnection(controller)
        try Task.checkCancellation()
        guard generation == attempt else { throw ControllerConnectionError.cancelled }
        let challenge = try await readFreshChallenge()
        guard challenge.deviceId == controller.deviceID else { throw ControllerConnectionError.invalidMessage }
        codec = try ControllerWireCodec(setupKey: controller.setupKey, info: challenge, client: .current)
        let response = try await exchange(operation: operation, body: body, timeout: timeout)
        try Task.checkCancellation()
        guard generation == attempt else { throw ControllerConnectionError.cancelled }
        return response.body ?? [:]
    }

    private func ensureBluetoothConnection(_ controller: PairedController) async throws {
        guard let identifier = controller.bluetoothPeripheralID.flatMap(UUID.init(uuidString:)) else {
            throw ControllerConnectionError.invalidMessage
        }
        if peripheral?.identifier == identifier, peripheral?.state == .connected,
           infoCharacteristic != nil, writeCharacteristic != nil, notifyCharacteristic?.isNotifying == true {
            return
        }
        // A standing request (or a link it is still setting up) completes this wait; otherwise start one.
        let holding = holdingLink && peripheral?.identifier == identifier
        if !holding { stopBluetooth() }
        let attemptID = UUID()
        connectionAttemptID = attemptID
        reconnectCandidate = controller
        stage = .connecting
        statusMessage = "Reconnecting to your SPARC box…"
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                connectionWaiter = continuation
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    guard !Task.isCancelled else { return }
                    self?.connectionWaitEnded(ControllerConnectionError.timeout)
                }
                if central == nil { central = makeCentral() }
                else if central?.state == .poweredOn {
                    if !holding { beginSavedConnection() }
                    else if let peripheral, peripheral.state == .disconnected { central?.connect(peripheral) }
                }
                else if central?.state != .unknown && central?.state != .resetting {
                    connectionFailed(ControllerConnectionError.unavailable("Bluetooth is unavailable. Turn it on and allow SPARC access in iPhone Settings."))
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in
                guard self?.connectionAttemptID == attemptID else { return }
                self?.connectionWaitEnded(ControllerConnectionError.cancelled)
            }
        })
    }

    /// A request stops waiting for the link. If the box is out of range or restarting, the standing request stays
    /// open so the link returns by itself; a link that connected but never finished setting up is reset instead.
    private func connectionWaitEnded(_ error: Error) {
        guard holdingLink, let peripheral, peripheral.state != .connected else { connectionFailed(error); return }
        timeoutTask?.cancel(); timeoutTask = nil
        let waiter = connectionWaiter; connectionWaiter = nil; connectionAttemptID = nil
        if stage == .connecting { stage = .idle }
        waiter?.resume(throwing: error)
    }

    /// Opens (or keeps) the standing connection request for the saved Bluetooth box. Never during setup or a search,
    /// and never in place of another box's link.
    private func holdSavedLink(_ known: CBPeripheral? = nil) {
        guard let saved = bluetoothController, let id = saved.bluetoothPeripheralID.flatMap(UUID.init(uuidString:)),
              let central, central.state == .poweredOn, !wantsScan, !isChoosingController, pendingController == nil else { return }
        if let current = peripheral {
            if current.identifier == id { holdingLink = true }
            return
        }
        guard let candidate = known?.identifier == id ? known : central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        peripheral = candidate; candidate.delegate = self; connectedDeviceName = saved.deviceName
        reconnectCandidate = saved; holdingLink = true
        infoCharacteristic = nil; writeCharacteristic = nil; notifyCharacteristic = nil; info = nil; codec = nil
        receiveBuffer = ControllerNotificationStream()
        switch candidate.state {
        case .connected: candidate.discoverServices([Self.serviceUUID])
        case .connecting: break
        default: central.connect(candidate)
        }
    }

    private func isSavedBluetooth(_ peripheral: CBPeripheral) -> Bool {
        bluetoothController?.bluetoothPeripheralID.flatMap(UUID.init(uuidString:)) == peripheral.identifier
    }

    private func beginSavedConnection() {
        guard let central, central.state == .poweredOn,
              let savedIdentifier = reconnectCandidate?.bluetoothPeripheralID,
              let identifier = UUID(uuidString: savedIdentifier), connectionWaiter != nil else { return }
        if let candidate = central.retrievePeripherals(withIdentifiers: [identifier]).first {
            connectSavedPeripheral(candidate)
        } else {
            // Reconnect only the saved peripheral; unrelated advertisements cannot replace it.
            central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
        }
    }
    private func connectSavedPeripheral(_ candidate: CBPeripheral) {
        central?.stopScan()
        peripheral = candidate
        candidate.delegate = self
        connectedDeviceName = reconnectCandidate?.deviceName
        holdingLink = true
        central?.connect(candidate)
    }
    private func readFreshChallenge() async throws -> ControllerInfo {
        guard let peripheral, peripheral.state == .connected, let infoCharacteristic else {
            throw ControllerConnectionError.disconnected
        }
        let attemptID = UUID()
        challengeAttemptID = attemptID
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                challengeWaiter = continuation
                timeoutTask?.cancel()
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard !Task.isCancelled else { return }
                    self?.connectionFailed(ControllerConnectionError.timeout)
                }
                peripheral.readValue(for: infoCharacteristic)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in
                guard self?.challengeAttemptID == attemptID else { return }
                self?.connectionFailed(ControllerConnectionError.cancelled)
            }
        })
    }

    func cancel() {
        let stopping = peripheral
        exchangeGate.cancelQueued()
        generation &+= 1; pendingController = nil; isWorking = false; errorMessage = nil
        isChoosingController = false
        timeoutTask?.cancel(); timeoutTask = nil; wantsScan = false; central?.stopScan()
        failPending(ControllerConnectionError.cancelled)
        stopBluetooth()
        // Leaving a search or setup never leaves the saved box disconnected: once this link closes it is asked for
        // again, unless a new search has started or the pairing was removed by then.
        if let stopping, isSavedBluetooth(stopping) { reholdAfterDisconnect = stopping.identifier }
        stage = .idle
        statusMessage = savedController == nil ? "Connect your SPARC box to your home network, or scan nearby using Bluetooth." : "Your saved pairing is available. Reconnect nearby over Bluetooth or use your saved home-network connection."
    }
    private func stopBluetooth() {
        holdingLink = false; reholdAfterDisconnect = nil
        timeoutTask?.cancel(); timeoutTask = nil; wantsScan = false; central?.stopScan()
        failConnectionWaiters(ControllerConnectionError.cancelled)
        let previous = peripheral
        peripheral = nil; infoCharacteristic = nil; writeCharacteristic = nil; notifyCharacteristic = nil; info = nil; codec = nil
        connectedDeviceName = nil; receiveBuffer = ControllerNotificationStream()
        if let previous { central?.cancelPeripheralConnection(previous) }
    }
    /// The box in use went to a new owner and no longer knows this iPhone. A kept box takes its place, so nothing
    /// is ever left without a box while others are saved; with none kept, this iPhone forgets it and setup starts over.
    /// Returns the box now in use, if any.
    @discardableResult
    func forgetForNewOwner() -> PairedController? {
        guard let gone = savedController else { return nil }
        if let next = otherControllers.first {
            switchController(to: next)
            if savedController?.deviceID == next.deviceID {
                removeOtherController(gone)
                return next
            }
        }
        forget()
        return savedController
    }
    func forget() {
        cancel()
        do {
            try vault.clear(); savedController = nil; statusMessage = "Pairing removed from this iPhone."
            controllerStatus = nil; wifiNetworks = []; statusError = nil; wifiNotice = nil; wifiNoticeIsError = false; wifiSetupClosesAt = nil
        }
        catch { errorMessage = error.localizedDescription }
    }
    private func exchange(operation: String, body: [String: WireValue] = [:], timeout: UInt64 = 15) async throws -> ControllerWireResponse {
        guard pending == nil, let codec, let info, let peripheral, let characteristic = writeCharacteristic,
              notifyCharacteristic?.isNotifying == true else { throw ControllerConnectionError.unavailable("Reconnect your SPARC box over Bluetooth before continuing setup.") }
        let id = UUID().uuidString.lowercased()
        // Device time from the challenge avoids requiring a first-boot Pi to have network time already.
        let data = try codec.sealRequest(operation: operation, body: body, id: id, timestamp: info.serverTime + ProcessInfo.processInfo.systemUptime - infoReceivedAt)
        let framed = try ControllerFrameBuffer.frame(data)
        // iOS reports 512 for .withResponse and would split larger-than-MTU chunks into
        // prepared writes; one ATT packet per chunk keeps every Pi write at offset 0.
        let mtu = max(20, min(peripheral.maximumWriteValueLength(for: .withoutResponse), 512))
        chunks = stride(from: 0, to: framed.count, by: mtu).map { Data(framed[$0..<min($0+mtu, framed.count)]) }
        pendingID = id
        pendingResponse = nil; writeInFlight = false
        #if DEBUG
        timing = (operation, framed.count, 0, ProcessInfo.processInfo.systemUptime)
        #endif
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                let started = ProcessInfo.processInfo.systemUptime
                lastReplyChunkAt = started
                armReplyTimeout(after: Double(timeout), quietLimit: Double(timeout), started: started, id: id)
                if let first = chunks.first {
                    chunks.removeFirst(); writeInFlight = true
                    peripheral.writeValue(first, for: characteristic, type: .withResponse)
                }
            }
        }, onCancel: { [weak self] in Task { @MainActor in guard self?.pendingID == id else { return }; self?.failPending(ControllerConnectionError.cancelled, disconnect: true) } })
    }
    private var infoReceivedAt: Double = 0
    private var consecutiveTimeouts = 0
    /// When the last piece of the current reply arrived.
    private var lastReplyChunkAt: Double = 0
    /// However slowly a reply arrives, no request waits longer than this.
    static let longestReply: Double = 60

    /// The wait counts from the last piece received: a large reply still arriving over a slow Bluetooth link
    /// is not a lost link. Silence for `quietLimit` seconds, or `longestReply` in all, ends the request.
    private func armReplyTimeout(after delay: Double, quietLimit: Double, started: Double, id: String) {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.pendingID == id else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let quiet = now - self.lastReplyChunkAt
            if quiet < quietLimit, now - started < Self.longestReply {
                self.armReplyTimeout(after: min(quietLimit - quiet, Self.longestReply - (now - started)),
                                     quietLimit: quietLimit, started: started, id: id)
                return
            }
            // One slow reply is not a lost link: keep it (and the framing of any late reply, which the
            // next request ignores by ID). Reconnecting costs seconds, so drop it only on a second
            // timeout in a row or when Core Bluetooth no longer reports it connected.
            self.consecutiveTimeouts += 1
            let dead = self.consecutiveTimeouts >= 2 || self.peripheral?.state != .connected
            self.failPending(ControllerConnectionError.timeout, disconnect: dead)
        }
    }
    private func failPending(_ error: Error, disconnect: Bool = false) {
        timeoutTask?.cancel(); timeoutTask = nil; chunks = []; pendingID = nil
        pendingResponse = nil; writeInFlight = false
        let continuation = pending; pending = nil; continuation?.resume(throwing: error)
        if disconnect, let peripheral {
            consecutiveTimeouts = 0
            // A fresh link for the saved box is asked for again once this one has closed.
            holdingLink = false
            if isSavedBluetooth(peripheral) { reholdAfterDisconnect = peripheral.identifier }
            central?.cancelPeripheralConnection(peripheral); self.peripheral = nil; connectedDeviceName = nil; stage = .idle
            // A fresh link starts a fresh notification stream.
            receiveBuffer = ControllerNotificationStream()
        }
    }
    private func failConnectionWaiters(_ error: Error) {
        reconnectCandidate = nil; connectionAttemptID = nil; challengeAttemptID = nil
        let connection = connectionWaiter; connectionWaiter = nil
        let challenge = challengeWaiter; challengeWaiter = nil
        connection?.resume(throwing: error)
        challenge?.resume(throwing: error)
    }
    private func connectionFailed(_ error: Error) {
        failConnectionWaiters(error)
        failPending(error); errorMessage = error.localizedDescription; stage = .idle
        holdingLink = false
        if let peripheral {
            // A saved box's link that timed out or dropped while being set up is asked for again. A cancel, Bluetooth
            // turned off, or a box that answers as a different controller is not retried on its own.
            if Self.isPassing(error), isSavedBluetooth(peripheral) { reholdAfterDisconnect = peripheral.identifier }
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil; connectedDeviceName = nil
    }
    private static func isPassing(_ error: Error) -> Bool {
        switch error as? ControllerConnectionError {
        case .timeout?, .disconnected?, nil: return true
        default: return false
        }
    }
    private func explainBluetoothState() {
        switch central?.state {
        case .poweredOff: errorMessage = "Bluetooth is off. Turn it on in Control Center, then search again."
        case .unauthorized: errorMessage = "SPARC needs Bluetooth to find your box. Allow it in iPhone Settings."
        case .unsupported: errorMessage = "This device can't use Bluetooth. Tap Other ways to connect."
        case .resetting: statusMessage = "Bluetooth is restarting. Try scanning again in a moment."
        default: statusMessage = "Waiting for Bluetooth…"
        }
        stage = .idle
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // A new central begins as unknown; wait for its powered-on callback.
        if central.state == .unknown || central.state == .resetting {
            if wantsScan || connectionWaiter != nil { statusMessage = "Waiting for Bluetooth…" }
            return
        }
        if central.state == .poweredOn {
            let restored = restoredPeripheral; restoredPeripheral = nil
            if connectionWaiter != nil {
                if let restored, peripheral == nil { holdSavedLink(restored) } else { beginSavedConnection() }
            }
            else if wantsScan { beginScan() }
            // Launch, Bluetooth turned back on, or iOS reopened SPARC for its link: keep the saved box connected.
            else { holdSavedLink(restored) }
        }
        else {
            holdingLink = false
            // An old central may change state while LAN pairing is running.
            guard wantsScan || peripheral != nil || pending != nil || connectionWaiter != nil else { return }
            central.stopScan()
            failConnectionWaiters(ControllerConnectionError.unavailable("Bluetooth is unavailable."))
            failPending(ControllerConnectionError.unavailable("Bluetooth is unavailable."))
            peripheral = nil; connectedDeviceName = nil; explainBluetoothState()
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        if connectionWaiter != nil,
           peripheral.identifier.uuidString.caseInsensitiveCompare(reconnectCandidate?.bluetoothPeripheralID ?? "") == .orderedSame {
            connectSavedPeripheral(peripheral)
            return
        }
        guard stage == .scanning, wantsScan else { return }
        peripherals[peripheral.identifier] = peripheral
        let device = DiscoveredController(id: peripheral.identifier, name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "SPARC controller", rssi: RSSI.intValue)
        if let index = devices.firstIndex(where: { $0.id == device.id }) { devices[index] = device } else { devices.append(device) }
        devices.sort { $0.rssi > $1.rssi }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) { guard self.peripheral?.identifier == peripheral.identifier else { return }; peripheral.discoverServices([Self.serviceUUID]) }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { guard self.peripheral?.identifier == peripheral.identifier else { return }; connectionFailed(error ?? ControllerConnectionError.unavailable("Could not connect. Keep your SPARC box nearby and retry.")) }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        // iOS reopened SPARC in the background for the link it kept; pick it up once Bluetooth reports on.
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        restoredPeripheral = restored.first(where: isSavedBluetooth)
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.peripheral == nil, reholdAfterDisconnect == peripheral.identifier {
            // SPARC reset this link itself; ask for a fresh one after a short pause so a box that is still
            // starting up is not hammered with connections.
            reholdAfterDisconnect = nil
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.holdSavedLink(peripheral)
            }
            return
        }
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        self.peripheral = nil; connectedDeviceName = nil; holdingLink = false
        let failure = ControllerConnectionError.disconnected
        failConnectionWaiters(failure)
        failPending(failure)
        stage = .idle
        statusMessage = savedController == nil ? "Controller disconnected. Scan to reconnect."
            : "Bluetooth disconnected. SPARC will reconnect to your SPARC box when it is nearby."
        // Out of range or the box restarted: iOS reconnects as soon as it can, like headphones.
        holdSavedLink(peripheral)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { connectionFailed(error ?? ControllerConnectionError.invalidMessage); return }
        peripheral.discoverCharacteristics([Self.infoUUID, Self.writeUUID, Self.notifyUUID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        guard error == nil, let characteristics = service.characteristics,
              let info = characteristics.first(where: { $0.uuid == Self.infoUUID }), info.properties.contains(.read),
              let write = characteristics.first(where: { $0.uuid == Self.writeUUID }), write.properties.contains(.write),
              let notify = characteristics.first(where: { $0.uuid == Self.notifyUUID }), notify.properties.contains(.notify) else {
            connectionFailed(error ?? ControllerConnectionError.invalidMessage); return
        }
        infoCharacteristic = info; writeCharacteristic = write; notifyCharacteristic = notify
        peripheral.readValue(for: info); peripheral.setNotifyValue(true, for: notify)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == Self.notifyUUID { receiveBuffer = ControllerNotificationStream() }
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        guard error == nil, characteristic.isNotifying else { connectionFailed(error ?? ControllerConnectionError.invalidMessage); return }
        finishDiscovery()
    }
    private func finishDiscovery() {
        guard info != nil, notifyCharacteristic?.isNotifying == true else { return }
        if stage == .ready, codec != nil, reconnectCandidate == nil { return }
        timeoutTask?.cancel(); timeoutTask = nil
        if let candidate = reconnectCandidate {
            do {
                guard info?.deviceId == candidate.deviceID, let info else { throw ControllerConnectionError.invalidMessage }
                codec = try ControllerWireCodec(setupKey: candidate.setupKey, info: info, client: .current)
                reconnectCandidate = nil; connectionAttemptID = nil; holdingLink = false
                stage = .ready
                statusMessage = "Your SPARC box is connected."
                let waiter = connectionWaiter; connectionWaiter = nil
                waiter?.resume()
            } catch { connectionFailed(error) }
        } else {
            stage = .needsKey
            acceptsPairingCode = info?.capabilities.contains("pairing-code") == true
            if acceptsPairingCode {
                // SPARC boxes come with the code 0000: connect without typing. The code field appears only if the
                // box has another code.
                statusMessage = "Connecting to your SPARC box…"
                // Busy from now on, so the code field never flashes up before the default code is tried.
                isWorking = true
                let attempt = generation
                Task {
                    // Connecting elsewhere or cancelling in between already cleared `isWorking`.
                    guard generation == attempt else { return }
                    isWorking = false
                    guard stage == .needsKey else { return }
                    await pair(setupKey: ControllerPairingCode.default, automatic: true)
                }
            } else {
                statusMessage = "This controller has no pairing code. Enter its 64-character setup key."
            }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        guard error == nil, let value = characteristic.value else { connectionFailed(error ?? ControllerConnectionError.invalidMessage); return }
        if characteristic.uuid == Self.infoUUID {
            do {
                let decoded = try JSONDecoder().decode(ControllerInfo.self, from: value)
                try decoded.validate()
                info = decoded; infoReceivedAt = ProcessInfo.processInfo.systemUptime
                if let waiter = challengeWaiter {
                    challengeWaiter = nil; challengeAttemptID = nil; timeoutTask?.cancel(); timeoutTask = nil
                    waiter.resume(returning: decoded)
                } else { finishDiscovery() }
            } catch { connectionFailed(error) }
        } else if characteristic.uuid == Self.notifyUUID {
            // Keep framing the shared stream even while this phone has no request.
            if pending != nil { lastReplyChunkAt = ProcessInfo.processInfo.systemUptime }
            #if DEBUG
            if pending != nil { timing.received += value.count }
            #endif
            for payload in receiveBuffer.append(value) {
                guard pending != nil, let pendingID, let codec,
                      let response = try? codec.openResponse(payload),
                      response.id.caseInsensitiveCompare(pendingID) == .orderedSame else { continue }
                pendingResponse = response.ok ? .success(response)
                    : .failure(ControllerConnectionError.unavailable(ControllerWording.boxMessage(response.error?.message) ?? "Your SPARC box could not complete this request."))
                finishPendingResponse()
            }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        guard error == nil else { failPending(error!, disconnect: true); return }
        writeInFlight = false
        guard pending != nil else { return }
        if !chunks.isEmpty {
            let next = chunks.removeFirst(); writeInFlight = true
            peripheral.writeValue(next, for: characteristic, type: .withResponse)
        } else { finishPendingResponse() }
    }
    private func finishPendingResponse() {
        // A notification can arrive before the final write acknowledgment. Do not
        // allow that late acknowledgment to consume a chunk from the next request.
        guard !writeInFlight, chunks.isEmpty, let response = pendingResponse, let continuation = pending else { return }
        pendingResponse = nil; pending = nil; pendingID = nil
        timeoutTask?.cancel(); timeoutTask = nil
        consecutiveTimeouts = 0
        #if DEBUG
        SPARCTiming.log("ble \(timing.operation) sent=\(timing.sent)B received=\(timing.received)B", since: timing.started)
        #endif
        continuation.resume(with: response)
    }
    #if DEBUG
    private var timing: (operation: String, sent: Int, received: Int, started: TimeInterval) = ("", 0, 0, 0)
    #endif
}

#if DEBUG
/// A pretend SPARC box for the simulator (debug builds only), answering the Bluetooth requests the Wi-Fi
/// screens make, with the same rules and messages as a box in the field running older software:
/// - `--fake-wifi home`: on "Home Wi-Fi", setup closed (change it: the box "restarts" after a few status reads).
/// - `--fake-wifi lost`: says connected with no network, setup closed (the case a moved box hits).
/// - `--fake-wifi off`: not on Wi-Fi, setup open.
/// Join with password `wrongpass` to see a refusal, or pick "Drops Bluetooth" to see the link drop mid-join.
/// `--fake-box-nearby` starts unpaired (setup finds it and pairs with 0000); `--fake-box-code 1234` gives it another code.
@MainActor final class FakeBluetoothBox {
    private var connected: Bool
    private var ssid: String?
    private var started: Date
    private var lastStatusRead: Date?
    private var pollingReads = 0

    init(mode: String) {
        switch mode {
        case "lost": connected = true; ssid = nil; started = Date().addingTimeInterval(-6 * 3_600)
        case "off": connected = false; ssid = nil; started = Date().addingTimeInterval(-6 * 3_600)
        default: connected = true; ssid = "Home Wi-Fi"; started = Date().addingTimeInterval(-6 * 3_600)
        }
    }

    private var uptime: TimeInterval { Date().timeIntervalSince(started) }
    /// Older boxes take a network while offline or in their first ten minutes; a box with no network that
    /// still says "connected" counts as online.
    private var canSetUp: Bool { !connected || uptime < 600 }

    func answer(_ operation: String, _ body: [String: WireValue]) async throws -> [String: WireValue] {
        switch operation {
        case "status":
            try await Task.sleep(nanoseconds: 400_000_000)
            noteStatusRead()
            var wifi: [String: WireValue] = ["connected": .bool(connected), "canSetUp": .bool(canSetUp)]
            wifi["ssid"] = ssid.map { .string($0) } ?? .null
            return ["uptimeSeconds": .number(Double(Int(uptime))), "bluetooth": .bool(true), "temperatureC": .number(41), "wifi": .object(wifi)]
        case "wifi.scan":
            try await Task.sleep(nanoseconds: 2_000_000_000)
            guard canSetUp else { throw Self.closed }
            let names: [(String, Double)] = [("Home Wi-Fi", 86), ("Neighbors 2.4G", 52), ("Drops Bluetooth", 40), ("Coffee Shop Guest", 22)]
            return ["networks": .array(names.map { .object(["ssid": .string($0.0), "strength": .number($0.1), "secured": .bool(true)]) })]
        case "wifi.provision":
            try await Task.sleep(nanoseconds: 4_000_000_000)
            guard canSetUp else { throw Self.closed }
            guard case .string(let name)? = body["ssid"], case .string(let password)? = body["password"] else {
                throw ControllerConnectionError.invalidMessage
            }
            if password == "wrongpass" {
                throw ControllerConnectionError.unavailable("The Pi could not join that network. Check its signal, Wi-Fi name and password, then retry.")
            }
            connected = true; ssid = name
            // The radio is shared: joining can drop Bluetooth before the answer leaves the box.
            if name == "Drops Bluetooth" { throw ControllerConnectionError.disconnected }
            return ["connected": .bool(true)]
        default:
            throw ControllerConnectionError.unavailable("The fake SPARC box doesn't answer \(operation).")
        }
    }

    /// The restart steps read status every 4 seconds. After a few of those in a row, act as if the owner
    /// unplugged the box and plugged it back in.
    private func noteStatusRead() {
        let now = Date()
        if let last = lastStatusRead, now.timeIntervalSince(last) < 6 { pollingReads += 1 } else { pollingReads = 0 }
        lastStatusRead = now
        if pollingReads >= 3, !canSetUp { started = now; pollingReads = 0 }
    }

    private static let closed = ControllerConnectionError.unavailable(
        "Your Pi is already on Wi-Fi. To switch networks, restart the Pi and set Wi-Fi within 10 minutes.")
}
#endif
