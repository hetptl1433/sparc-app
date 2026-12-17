import Foundation

/// Canceling a screen's read is not evidence that its saved controller went away.
enum ControllerRequestCancellation {
    static func contains(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if case ControllerConnectionError.cancelled = error { return true }
        return (error as? URLError)?.code == .cancelled
    }
}

enum ControllerReadRecovery {
    static func isRecoverable(_ error: Error) -> Bool {
        if let connection = error as? ControllerConnectionError {
            switch connection {
            case .timeout, .disconnected: return true
            default: return false
            }
        }
        guard let code = (error as? URLError)?.code else { return false }
        return code == .timedOut || code == .networkConnectionLost
    }
}

protocol ControllerClient: Sendable {
    func fetchSnapshot() async throws -> ChargeSnapshot
    func fetchSettings() async throws -> ControllerSettings
    func fetchRates(day: String) async throws -> ControllerRatePage
    func fetchChargeForecast(fixedStartMinutes: Int?) async throws -> ControllerChargeForecast
    func fetchCombinedSavings(kind: String) async throws -> CombinedSavingsReport
    func saveSleepWindows(_ value: SleepWindowUpdate) async throws
    func saveWeekly(_ value: WeeklySchedule) async throws
    func saveToday(_ value: TodayOverride?) async throws
    func command(_ command: String) async throws
    /// Sends a charging command and returns the charging state the Pi replied with, so the app needs no
    /// second read to show it. nil when the reply carries no state (an older Pi, or a test double).
    func commandReply(_ command: String) async throws -> ChargeSnapshot?
    /// True while requests travel over Bluetooth, which moves about a kilobyte a second: the app then
    /// reads only what is on screen and leaves large reports to the screens that show them.
    func usesSlowLink() async -> Bool
    func setVirtualCarEnabled(_ enabled: Bool) async throws
    func fetchHistory(cursor: Int?) async throws -> ControllerHistoryPage
    /// One Tesla's own charging history. The virtual car's sessions never appear in it.
    func fetchTeslaHistory(vehicleId: String, cursor: Int?) async throws -> ControllerHistoryPage
    func saveCampaign(_ value: CampaignUpdate) async throws
    func setVirtualCarState(batteryPercent: Double, pluggedIn: Bool) async throws
    func saveConnectionSettings(_ value: ConnectionSettingsUpdate) async throws
    func checkSmartPlug(password: String?) async throws
    /// Shelly devices on the SPARC box's Wi-Fi, read-only. Takes up to about 10 seconds.
    func findSmartPlugs() async throws -> [FoundSmartPlug]
    func setSmartPlugPower(on: Bool) async throws
    func authorizeTesla() async throws -> TeslaAuthorization
    func completeTeslaAuthorization(code: String, state: String) async throws
    func refreshTesla() async throws
    func selectTeslaVehicle(_ vehicleId: String) async throws
    /// Removes one Tesla account, or every account when `accountId` is nil.
    func disconnectTesla(accountId: String?) async throws
    func activateConnection(_ mode: ControllerConnectionMode) async throws
    func reviewTeslaSchedules(vehicle: String) async throws -> TeslaScheduleReview
    func setTeslaBackup(vehicle: String, change: TeslaBackupChange) async throws -> TeslaBackupReceipt
    func removeTeslaSchedule(vehicle: String, confirmation: String) async throws -> TeslaScheduleRemoval
    func teslaCommand(_ command: TeslaChargeCommand, value: Int?) async throws
    /// Wake the selected Tesla, or save or forget its home. The Pi replies with its Tesla state, read next.
    func teslaAction(_ action: TeslaAction) async throws
    /// Saves a home looked up from its address on this iPhone (`tesla_set_home` with a body).
    func setTeslaHome(_ place: HomePlace) async throws
    /// Renames the SPARC box; an empty name goes back to "SPARC".
    func saveProfile(name: String) async throws
    /// Takes this phone off the Pi's list of phones. The phone then forgets the Pi itself.
    func forgetThisPhone() async throws
    /// Erases the owner's settings, car sign-ins and saved phones on the Pi and names it SPARC again. Wi-Fi, pairing and history stay.
    func resetController() async throws
    /// Readies the box for someone else: also erases charging history and every phone, this one included.
    /// Wi-Fi, pairing and the box's Tesla app setup stay.
    func resetControllerForNewOwner() async throws
    /// When you usually plug in: your setup answer, what the Pi learned, and your latest plug-ins.
    func fetchChargingHabits() async throws -> ChargingHabits
    /// Saves the time you usually plug in (minutes after midnight, Chicago), or forgets it with nil.
    func saveChargingHabits(plugInMinutes: Int?) async throws -> ChargingHabits
    func saveChargingAlert(vehicle: String, alert: ChargingAlert, enabled: Bool) async throws -> ChargingHabits
    /// Answers the Pi's question about the latest plug-in. Returns the charging state it replied with, if whole.
    func answerChargingQuestion(id: String, choice: ChargingChoice) async throws -> ChargeSnapshot?
    /// Remote access through the SPARC relay (boxes with the `remote-relay` capability).
    func remoteStatus() async throws -> RemoteLinkStatus
    func remoteLink(config: CloudConfig, code: String) async throws -> RemoteLinkStatus
    func remoteUnlink() async throws -> RemoteLinkStatus
    /// Software updates (boxes with `software-update`); an older box says it doesn't know the request.
    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus
    /// How the last request reached the box; nil when unknown.
    func currentRoute() async -> ControllerRoute?
}

/// Requests for the box's name, for disconnecting a phone and for resetting the Pi.
enum ControllerAccountRequest {
    static let saveProfile = "set_profile", forgetPhone = "forget_client", reset = "reset_controller"
    static func profileBody(_ name: String) -> [String: WireValue] { ["name": .string(name)] }
    static let resetBody: [String: WireValue] = ["confirm": .string("reset")]
    static let newOwnerBody: [String: WireValue] = ["confirm": .string("new-owner")]
    static let newOwnerUpdate = "Update your SPARC box's software to reset it for a new owner."
}

/// A box from before the new-owner reset refuses its confirmation as if it were missing; say what to do instead.
enum NewOwnerReset {
    /// The box was reset for a new owner and refuses this iPhone until it pairs again (the Pi's own words).
    static func isRefusal(_ error: Error) -> Bool {
        error.localizedDescription.contains("was reset for a new owner")
    }
    static func explain(_ error: Error) -> Error {
        error.localizedDescription.contains("Confirm the reset")
            ? ControllerConnectionError.unavailable(ControllerAccountRequest.newOwnerUpdate) : error
    }
}

/// A Pi that holds one Tesla account rejects extra fields, so "remove everything" sends an empty body.
enum TeslaAccountBody {
    static func disconnect(_ accountId: String?) -> [String: WireValue] {
        accountId.map { ["accountId": .string($0)] } ?? [:]
    }
}

extension ControllerClient {
    func commandReply(_ command: String) async throws -> ChargeSnapshot? { try await self.command(command); return nil }
    func usesSlowLink() async -> Bool { false }
    func remoteStatus() async throws -> RemoteLinkStatus { throw ControllerConnectionError.unavailable(RemoteAccessRequest.updateBox) }
    func remoteLink(config: CloudConfig, code: String) async throws -> RemoteLinkStatus {
        throw ControllerConnectionError.unavailable(RemoteAccessRequest.updateBox)
    }
    func remoteUnlink() async throws -> RemoteLinkStatus { throw ControllerConnectionError.unavailable(RemoteAccessRequest.updateBox) }
    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus {
        throw ControllerConnectionError.unavailable(SoftwareUpdateRequest.legacyMessage)
    }
    func currentRoute() async -> ControllerRoute? { nil }
    func saveSleepWindows(_ value: SleepWindowUpdate) async throws { throw ControllerConnectionError.unavailable("Update your SPARC box for Apple Calendar schedules.") }
    func fetchCombinedSavings(kind: String) async throws -> CombinedSavingsReport {
        throw ControllerConnectionError.unavailable("Update your SPARC box for combined savings.")
    }
    func fetchRates(day: String) async throws -> ControllerRatePage {
        throw ControllerConnectionError.unavailable("Update your SPARC box's software to see hourly rate history.")
    }
    func fetchChargeForecast(fixedStartMinutes: Int?) async throws -> ControllerChargeForecast {
        throw ControllerConnectionError.unavailable("Update your SPARC stick to see the charging forecast.")
    }
    func activateConnection(_ mode: ControllerConnectionMode) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box to select the active charging provider.")
    }
    func reviewTeslaSchedules(vehicle: String) async throws -> TeslaScheduleReview {
        throw ControllerConnectionError.unavailable("Update your SPARC stick to manage Tesla schedules.")
    }
    func setTeslaBackup(vehicle: String, change: TeslaBackupChange) async throws -> TeslaBackupReceipt {
        throw ControllerConnectionError.unavailable("Update your SPARC box to link a Tesla timer.")
    }
    func removeTeslaSchedule(vehicle: String, confirmation: String) async throws -> TeslaScheduleRemoval {
        throw ControllerConnectionError.unavailable("Update your SPARC stick to manage Tesla schedules.")
    }
    func teslaCommand(_ command: TeslaChargeCommand, value: Int?) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box to send Tesla charging commands.")
    }
    func teslaAction(_ action: TeslaAction) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box's software to wake your Tesla or save its home.")
    }
    func setTeslaHome(_ place: HomePlace) async throws {
        throw ControllerConnectionError.unavailable(HomeRequest.updateMessage)
    }
    func saveProfile(name: String) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box's software to rename it.")
    }
    func forgetThisPhone() async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box's software to remove this iPhone from it.")
    }
    func resetController() async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box's software to reset it from your iPhone.")
    }
    func resetControllerForNewOwner() async throws {
        throw ControllerConnectionError.unavailable(ControllerAccountRequest.newOwnerUpdate)
    }
    func fetchChargingHabits() async throws -> ChargingHabits {
        throw ControllerConnectionError.unavailable(ChargingHabitsRequest.updateMessage)
    }
    func saveChargingAlert(vehicle: String, alert: ChargingAlert, enabled: Bool) async throws -> ChargingHabits {
        throw ControllerConnectionError.unavailable(ChargingHabitsRequest.updateMessage)
    }
    func saveChargingHabits(plugInMinutes: Int?) async throws -> ChargingHabits {
        throw ControllerConnectionError.unavailable(ChargingHabitsRequest.updateMessage)
    }
    func answerChargingQuestion(id: String, choice: ChargingChoice) async throws -> ChargeSnapshot? {
        throw ControllerConnectionError.unavailable(ChargingHabitsRequest.updateMessage)
    }
    func setSmartPlugPower(on: Bool) async throws { throw ControllerConnectionError.unavailable("Update your SPARC box to control a smart plug.") }
    func saveConnectionSettings(_ value: ConnectionSettingsUpdate) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box to configure its connections.")
    }
    func checkSmartPlug(password: String?) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box to check a smart plug.")
    }
    func findSmartPlugs() async throws -> [FoundSmartPlug] {
        throw ControllerConnectionError.unavailable("This SPARC box can't search for plugs. Add yours by IP address in Settings.")
    }
    func authorizeTesla() async throws -> TeslaAuthorization {
        throw ControllerConnectionError.unavailable("Tesla authorization requires private configuration on your SPARC box.")
    }
    func completeTeslaAuthorization(code: String, state: String) async throws { throw ControllerConnectionError.unavailable("Update your SPARC box to finish Tesla authorization.") }
    func refreshTesla() async throws { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
    func selectTeslaVehicle(_ vehicleId: String) async throws { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
    func disconnectTesla(accountId: String?) async throws { throw ControllerConnectionError.unavailable("Tesla access is not available on this controller.") }
    func setVirtualCarState(batteryPercent: Double, pluggedIn: Bool) async throws {
        throw ControllerConnectionError.unavailable("Update your SPARC box to edit its simulated car state.")
    }
    func fetchHistory(cursor: Int?) async throws -> ControllerHistoryPage {
        throw ControllerConnectionError.unavailable("This controller has not provided charging history yet.")
    }
    func fetchTeslaHistory(vehicleId: String, cursor: Int?) async throws -> ControllerHistoryPage {
        throw ControllerConnectionError.unavailable(Self.teslaHistoryUpdateMessage)
    }
    static var teslaHistoryUpdateMessage: String { "Update your SPARC box's software to record your Tesla's charges." }
    /// The `get_history` body for one car. Omitting `car` keeps older controllers on the virtual car.
    static func historyBody(limit: Int, cursor: Int?, teslaVehicleId: String? = nil) -> [String: WireValue] {
        var body: [String: WireValue] = ["limit": .number(Double(limit))]
        if let cursor { body["cursor"] = .number(Double(cursor)) }
        if let teslaVehicleId { body["car"] = .string("tesla"); body["vehicleId"] = .string(teslaVehicleId) }
        return body
    }
    func saveCampaign(_ value: CampaignUpdate) async throws {
        throw ControllerConnectionError.unavailable("This controller does not support the finite nightly schedule yet.")
    }
    func setVirtualCarEnabled(_ enabled: Bool) async throws {
        throw ControllerConnectionError.unavailable("This controller does not support Virtual car. Update the app and controller together.")
    }
}

enum ControllerAddress {
    static func url(host: String, port: Int, path: String) throws -> URL {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pieces = name.split(separator: ".", omittingEmptySubsequences: false)
        let octets = pieces.compactMap { Int($0) }
        let privateIPv4 = pieces.count == 4 && octets.count == 4 && pieces.allSatisfy { !$0.isEmpty && ($0.count == 1 || !$0.hasPrefix("0")) && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && octets.allSatisfy { (0...255).contains($0) }
            && (octets[0] == 10 || octets[0] == 127 || (octets[0] == 192 && octets[1] == 168)
                || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 169 && octets[1] == 254))
        let localName = name.hasSuffix(".local") && name.count <= 253
            && name.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.").contains($0) }
            && pieces.allSatisfy { !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") }
        guard (privateIPv4 || localName || name == "localhost"), (1...65535).contains(port), path.hasPrefix("/") else {
            throw ControllerConnectionError.invalidAddress
        }
        var c = URLComponents(); c.scheme = "http"; c.host = name; c.port = port; c.path = path
        guard let url = c.url else { throw ControllerConnectionError.invalidAddress }
        return url
    }
}

actor LocalControllerClient: ControllerClient {
    private let vault: any ControllerCredentialStore
    private let session: URLSession
    init(vault: any ControllerCredentialStore = ControllerVault.shared, configuration: URLSessionConfiguration? = nil) {
        self.vault = vault
        let configuration = configuration ?? URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 55
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: ControllerRedirectBlocker(), delegateQueue: nil)
    }
    func fetchSnapshot() async throws -> ChargeSnapshot { let body = try await exchange(operation: "get_snapshot"); return try decode(body) }
    func fetchSettings() async throws -> ControllerSettings { let body = try await exchange(operation: "get_settings"); return try decode(body) }
    func saveSleepWindows(_ value: SleepWindowUpdate) async throws {
        try value.validate()
        _ = try await exchange(operation: "set_sleep_windows", body: WireValue.dictionary(value))
    }
    func fetchCombinedSavings(kind: String) async throws -> CombinedSavingsReport {
        try decode(try await exchange(operation:"get_savings",body:["kind":.string(kind)]))
    }
    func fetchRates(day: String) async throws -> ControllerRatePage {
        try decode(try await exchange(operation: "get_rates", body: ["day": .string(day)]))
    }
    func fetchChargeForecast(fixedStartMinutes: Int?) async throws -> ControllerChargeForecast {
        let body: [String: WireValue] = fixedStartMinutes.map { ["fixedStartMinutes": .number(Double($0))] } ?? [:]
        return try decode(try await exchange(operation: "get_charge_forecast", body: body))
    }
    func fetchHistory(cursor: Int?) async throws -> ControllerHistoryPage {
        var body: [String: WireValue] = ["limit": .number(8)]
        if let cursor { body["cursor"] = .number(Double(cursor)) }
        return try decode(try await exchange(operation: "get_history", body: body))
    }
    func fetchTeslaHistory(vehicleId: String, cursor: Int?) async throws -> ControllerHistoryPage {
        let body = Self.historyBody(limit: 8, cursor: cursor, teslaVehicleId: vehicleId)
        return try decode(try await exchange(operation: "get_history", body: body))
    }
    func saveCampaign(_ value: CampaignUpdate) async throws {
        try value.validate()
        _ = try await exchange(operation: "set_campaign", body: WireValue.dictionary(value))
    }
    func saveWeekly(_ value: WeeklySchedule) async throws { _ = try await exchange(operation: "set_weekly", body: WireValue.dictionary(value)) }
    func saveToday(_ value: TodayOverride?) async throws {
        let body: [String: WireValue] = try value.map { ["today": .object(try WireValue.dictionary($0))] } ?? ["today": .null]
        _ = try await exchange(operation: "set_today", body: body)
    }
    func command(_ command: String) async throws { _ = try await commandReply(command) }
    func commandReply(_ command: String) async throws -> ChargeSnapshot? {
        guard ["charge_now", "pause", "resume", "end"].contains(command) else { throw ControllerConnectionError.invalidMessage }
        return Self.chargeState(in: try await exchange(operation: command))
    }
    func setVirtualCarEnabled(_ enabled: Bool) async throws {
        _ = try await exchange(operation: "set_virtual_car", body: ["enabled": .bool(enabled)])
    }
    func setVirtualCarState(batteryPercent: Double, pluggedIn: Bool) async throws {
        guard batteryPercent.isFinite, (0...100).contains(batteryPercent) else { throw SnapshotError.invalid }
        _ = try await exchange(operation: "set_virtual_car_state", body: ["batteryPercent": .number(batteryPercent), "pluggedIn": .bool(pluggedIn)])
    }
    func saveConnectionSettings(_ value: ConnectionSettingsUpdate) async throws {
        try value.validate()
        _ = try await exchange(operation: "set_connection_settings", body: WireValue.dictionary(value))
    }
    func checkSmartPlug(password: String?) async throws {
        var body: [String: WireValue] = [:]
        if let password, !password.isEmpty { body["password"] = .string(password) }
        _ = try await exchange(operation: "check_smart_plug", body: body)
    }
    func setSmartPlugPower(on: Bool) async throws { _ = try await exchange(operation: "set_smart_plug_power", body: ["on": .bool(on)]) }
    func findSmartPlugs() async throws -> [FoundSmartPlug] {
        try FoundSmartPlugs.decode(try await exchange(operation: "find_smart_plugs"))
    }
    func authorizeTesla() async throws -> TeslaAuthorization {
        let value: TeslaAuthorization = try decode(try await exchange(operation: "tesla_authorize"))
        try value.validate(); return value
    }
    func completeTeslaAuthorization(code: String, state: String) async throws {
        _ = try await exchange(operation: "tesla_complete_authorization", body: ["code": .string(code), "state": .string(state)])
    }
    func refreshTesla() async throws { _ = try await exchange(operation: "tesla_refresh") }
    func teslaAction(_ action: TeslaAction) async throws { _ = try await exchange(operation: action.rawValue) }
    func setTeslaHome(_ place: HomePlace) async throws {
        _ = try await exchange(operation: TeslaAction.setHome.rawValue, body: place.body)
    }
    func saveProfile(name: String) async throws {
        _ = try await exchange(operation: ControllerAccountRequest.saveProfile, body: ControllerAccountRequest.profileBody(name))
    }
    func forgetThisPhone() async throws { _ = try await exchange(operation: ControllerAccountRequest.forgetPhone) }
    func remoteStatus() async throws -> RemoteLinkStatus {
        try RemoteAccessRequest.decode(try await exchange(operation: RemoteAccessRequest.status))
    }
    func remoteLink(config: CloudConfig, code: String) async throws -> RemoteLinkStatus {
        try RemoteAccessRequest.decode(try await exchange(operation: RemoteAccessRequest.link,
                                                          body: RemoteAccessRequest.linkBody(config: config, code: code)))
    }
    func remoteUnlink() async throws -> RemoteLinkStatus {
        try RemoteAccessRequest.decode(try await exchange(operation: RemoteAccessRequest.unlink))
    }
    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus {
        try SoftwareUpdateRequest.decode(try await exchange(operation: request.operation, body: request.body))
    }
    func currentRoute() async -> ControllerRoute? { .wifi }
    func resetController() async throws {
        _ = try await exchange(operation: ControllerAccountRequest.reset, body: ControllerAccountRequest.resetBody)
    }
    func resetControllerForNewOwner() async throws {
        do { _ = try await exchange(operation: ControllerAccountRequest.reset, body: ControllerAccountRequest.newOwnerBody) }
        catch { throw NewOwnerReset.explain(error) }
    }
    func fetchChargingHabits() async throws -> ChargingHabits {
        let reply: ChargingHabitsReply = try decode(try await exchange(operation: ChargingHabitsRequest.get))
        try reply.habits.validate(); return reply.habits
    }
    func saveChargingAlert(vehicle: String, alert: ChargingAlert, enabled: Bool) async throws -> ChargingHabits {
        let body = ChargingHabitsRequest.alertBody(vehicle: vehicle, alert: alert, enabled: enabled)
        let reply: ChargingHabitsReply = try decode(try await exchange(operation: ChargingHabitsRequest.set, body: body))
        try reply.habits.validate()
        return reply.habits
    }
    func saveChargingHabits(plugInMinutes: Int?) async throws -> ChargingHabits {
        let body = try ChargingHabits.body(plugInMinutes: plugInMinutes)
        let reply: ChargingHabitsReply = try decode(try await exchange(operation: ChargingHabitsRequest.set, body: body))
        try reply.habits.validate(); return reply.habits
    }
    func answerChargingQuestion(id: String, choice: ChargingChoice) async throws -> ChargeSnapshot? {
        Self.chargeState(in: try await exchange(operation: ChargingHabitsRequest.answer,
                                                body: ChargingHabits.answerBody(id: id, choice: choice)))
    }
    func selectTeslaVehicle(_ vehicleId: String) async throws {
        _ = try await exchange(operation: "tesla_select_vehicle", body: ["vehicleId": .string(vehicleId)])
    }
    func disconnectTesla(accountId: String?) async throws {
        _ = try await exchange(operation: "tesla_disconnect", body: TeslaAccountBody.disconnect(accountId))
    }
    func activateConnection(_ mode: ControllerConnectionMode) async throws {
        guard mode == .tesla || mode == .virtual else { throw ControllerConnectionError.invalidMessage }
        _ = try await exchange(operation: "activate_connection", body: ["mode": .string(mode.rawValue)])
    }
    func reviewTeslaSchedules(vehicle: String) async throws -> TeslaScheduleReview {
        return try decode(try await exchange(operation: "tesla_charge_schedules", body: ["vehicleId": .string(vehicle)]))
    }
    func setTeslaBackup(vehicle: String, change: TeslaBackupChange) async throws -> TeslaBackupReceipt {
        return try decode(try await exchange(operation: change.operation, body: change.body(vehicle: vehicle)))
    }
    func removeTeslaSchedule(vehicle: String, confirmation: String) async throws -> TeslaScheduleRemoval {
        return try decode(try await exchange(operation: "tesla_remove_charge_schedule", body: ["vehicleId": .string(vehicle), "confirmation": .string(confirmation)]))
    }
    func teslaCommand(_ command: TeslaChargeCommand, value: Int?) async throws {
        try command.validate(value: value)
        var body: [String: WireValue] = ["command": .string(command.rawValue)]
        if let value { body["value"] = .number(Double(value)) }
        let receipt: TeslaCommandReceipt = try decode(try await exchange(operation: "tesla_command", body: body))
        try receipt.validate(expected: command)
    }
    /// A public challenge supplies the candidate identity, never proof of trust.
    /// Keep the entered address; a discovery response cannot redirect the key elsewhere.
    func pair(host: String, setupKey: String, port: Int = 8766) async throws -> PairedController {
        let address = try ControllerAddress.url(host: host, port: port, path: "/v1/info")
        let info = try await challenge(at: address)
        let key = setupKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidate = PairedController(deviceID: info.deviceId, deviceName: info.name,
                                        host: address.host ?? host, port: port, setupKey: key)
        let body = try await exchange(operation: "pair", controller: candidate, info: info)
        guard body["deviceId"]?.string == candidate.deviceID else { throw ControllerConnectionError.invalidMessage }
        try Task.checkCancellation()
        try await ping(candidate)
        try Task.checkCancellation()
        return candidate
    }
    func ping(_ controller: PairedController) async throws {
        let body = try await exchange(operation: "ping", paired: controller)
        guard body["deviceId"]?.string == controller.deviceID, body["connected"] == .bool(true) else {
            throw ControllerConnectionError.invalidMessage
        }
    }
    private func decode<T: Decodable>(_ result: [String: WireValue]) throws -> T {
        return try ControllerJSON.decoder.decode(T.self, from: ControllerJSON.encoder.encode(result))
    }
    /// The charging state a command reply carries, if it is a whole, valid one. Anything else is nil and the
    /// app reads the state instead: the command itself was already accepted.
    nonisolated static func chargeState(in reply: [String: WireValue]) -> ChargeSnapshot? {
        guard let data = try? ControllerJSON.encoder.encode(reply),
              let value = try? ControllerJSON.decoder.decode(ChargeSnapshot.self, from: data),
              (try? value.validate()) != nil else { return nil }
        return value
    }
    private func fetch(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= ControllerFrameBuffer.maximumLength else {
            throw ControllerConnectionError.unavailable("The home controller returned an unavailable response. Try again on your home Wi-Fi.")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < ControllerFrameBuffer.maximumLength else { throw ControllerConnectionError.invalidMessage }
            data.append(byte)
        }
        return data
    }
    private func exchange(operation: String, body: [String: WireValue] = [:], paired: PairedController? = nil) async throws -> [String: WireValue] {
        guard let controller = try paired ?? vault.load() else { throw ControllerConnectionError.notPaired }
        guard controller.bluetoothPeripheralID == nil else {
            throw ControllerConnectionError.unavailable("This controller uses Bluetooth. Reconnect it nearby before continuing.")
        }
        let info = try await challenge(at: ControllerAddress.url(host: controller.host, port: controller.port, path: "/v1/info"))
        return try await exchange(operation: operation, body: body, controller: controller, info: info)
    }
    private func challenge(at address: URL) async throws -> ControllerInfo { try await challenge(URLRequest(url: address)) }
    private func challenge(_ request: URLRequest) async throws -> ControllerInfo {
        try Task.checkCancellation()
        let data = try await fetch(request)
        let info = try JSONDecoder().decode(ControllerInfo.self, from: data)
        try info.validate()
        return info
    }
    private func exchange(operation: String, body: [String: WireValue] = [:], controller: PairedController,
                          info: ControllerInfo) async throws -> [String: WireValue] {
        try Task.checkCancellation()
        guard info.deviceId == controller.deviceID else { throw ControllerConnectionError.invalidMessage }
        let codec = try ControllerWireCodec(setupKey: controller.setupKey, info: info, client: .current)
        let id = UUID().uuidString.lowercased()
        var request = URLRequest(url: try ControllerAddress.url(host: controller.host, port: controller.port, path: "/v1/exchange"))
        if operation.hasPrefix("tesla_") || operation == "activate_connection" { request.timeoutInterval = 45 }
        // A software update check waits for SPARC Admin (up to 20 seconds on the box).
        if operation == "find_smart_plugs" || operation == "software_update_check" { request.timeoutInterval = 30 }
        request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try codec.sealRequest(operation: operation, body: body, id: id, timestamp: info.serverTime)
        let response = try codec.openResponse(try await fetch(request), expectedID: id)
        guard response.ok else { throw ControllerConnectionError.unavailable(ControllerWording.boxMessage(response.error?.message) ?? "Your SPARC box could not complete this request.") }
        return response.body ?? [:]
    }
}

/// Home Wi-Fi for a Pi that was paired over Bluetooth: the same sealed messages, straight to the Pi.
/// No server or internet is involved; the phone and the Pi just need to share a network.
protocol HomeWiFiTransport: Sendable {
    /// Confirms the paired Pi answers on this network, or throws `notOnThisNetwork`.
    func reach(_ controller: PairedController) async throws
    func exchangeWiFi(controller: PairedController, operation: String,
                      body: [String: WireValue]) async throws -> [String: WireValue]
}

extension LocalControllerClient: HomeWiFiTransport {
    /// How long the Pi gets to answer on Wi-Fi before the phone uses Bluetooth instead. At home it answers
    /// in a fraction of this; away from home this is the most a request waits before Bluetooth takes over.
    static let wifiReachSeconds: Double = 2

    func reach(_ controller: PairedController) async throws { _ = try await wifiChallenge(controller) }

    func exchangeWiFi(controller: PairedController, operation: String,
                      body: [String: WireValue]) async throws -> [String: WireValue] {
        let info = try await wifiChallenge(controller)
        return try await exchange(operation: operation, body: body, controller: controller, info: info)
    }

    /// Asks for the Pi's public identity. Nothing has been sent to the Pi when this fails, so the caller
    /// can safely send the request over Bluetooth instead. A different device at the saved name counts as
    /// "not on this network": the request is never sealed for it.
    private func wifiChallenge(_ controller: PairedController) async throws -> ControllerInfo {
        do {
            var request = URLRequest(url: try ControllerAddress.url(host: controller.host, port: controller.port, path: "/v1/info"))
            request.timeoutInterval = Self.wifiReachSeconds
            let info = try await withThrowingTaskGroup(of: ControllerInfo.self) { group in
                group.addTask { try await self.challenge(request) }
                group.addTask {
                    try await Task.sleep(for: .seconds(Self.wifiReachSeconds))
                    throw ControllerConnectionError.notOnThisNetwork
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw ControllerConnectionError.notOnThisNetwork }
                return first
            }
            guard info.deviceId == controller.deviceID else { throw ControllerConnectionError.notOnThisNetwork }
            return info
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ControllerConnectionError.notOnThisNetwork
        }
    }
}

/// Do not follow an untrusted LAN device's redirect with a controller request attached.
private final class ControllerRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}


/// The same authenticated operations can travel over LAN or the owner's saved BLE peripheral.
protocol BluetoothControllerTransport: Sendable {
    func exchangeBLE(controller: PairedController, operation: String,
                     body: [String: WireValue]) async throws -> [String: WireValue]
}

/// Sends each request to the saved Pi. A Pi paired over Bluetooth is reached over home Wi-Fi whenever the
/// phone shares its network, which is much faster, and over Bluetooth otherwise, so it keeps working
/// nearby on any network or none. No server or internet is involved either way.
actor ControllerClientRouter: ControllerClient {
    private let vault: any ControllerCredentialStore
    private let bluetooth: any BluetoothControllerTransport
    private let lan: any ControllerClient
    private let wifi: (any HomeWiFiTransport)?
    private let remote: (any RemoteControllerTransport)?
    private let network: any LocalNetworkPath
    private let now: @Sendable () -> Date
    /// How the last request reached the box, for the connection label.
    private(set) var lastRoute: ControllerRoute?

    /// Which way the last requests went on the phone's current network.
    private enum Route: Equatable { case tryWiFi, wifi, bluetooth(since: Date) }
    private var route = Route.tryWiFi
    private var routeNetwork: Int?
    private var wifiCheck: Task<Void, Never>?
    /// While on Bluetooth, how often Wi-Fi is checked again in the background (never in a request's way).
    static let wifiRecheckSeconds: TimeInterval = 30

    /// `wifi` defaults to the LAN client when it can carry Bluetooth pairings; a test LAN client that
    /// can't leaves Bluetooth pairings on Bluetooth only.
    init(vault: any ControllerCredentialStore = ControllerVault.shared,
         bluetooth: any BluetoothControllerTransport,
         lan: (any ControllerClient)? = nil,
         wifi: (any HomeWiFiTransport)? = nil,
         remote: (any RemoteControllerTransport)? = nil,
         network: (any LocalNetworkPath)? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.vault = vault
        self.bluetooth = bluetooth
        self.remote = remote
        let lan = lan ?? LocalControllerClient(vault: vault)
        self.lan = lan
        self.wifi = wifi ?? (lan as? any HomeWiFiTransport)
        self.network = network ?? SystemLocalNetworkPath.shared
        self.now = now
    }

    /// Home Wi-Fi first when the phone is on a network the Pi was last found on (or hasn't been tried on),
    /// Bluetooth otherwise. A request that never reached the Pi over Wi-Fi goes over Bluetooth at once;
    /// a change that may have reached it is not sent twice.
    private func exchangeNearby(controller: PairedController, operation: String,
                                body: [String: WireValue]) async throws -> [String: WireValue] {
        if let wifi, await shouldTryWiFi(controller) {
            do {
                let reply = try await wifi.exchangeWiFi(controller: controller, operation: operation, body: body)
                route = .wifi
                lastRoute = .wifi
                return reply
            } catch {
                guard let mayHaveReachedPi = Self.wifiPathFailure(error) else { throw error }
                route = .bluetooth(since: now())
                if mayHaveReachedPi && !Self.isRead(operation) { throw ControllerConnectionError.timeout }
            }
        }
        // Away from home Wi-Fi: the SPARC relay when the owner turned on remote access, else Bluetooth.
        var remoteProblem: String?
        if let remote, controller.remoteBoxID != nil {
            do {
                let reply = try await remote.exchangeRemote(controller: controller, operation: operation, body: body)
                lastRoute = .remote
                return reply
            } catch RemoteRelayError.notReached(let reason) {
                remoteProblem = reason  // nothing was sent: Bluetooth may still reach it
            } catch RemoteRelayError.lost {
                guard Self.isRead(operation) else { throw ControllerConnectionError.timeout }
                remoteProblem = "Your SPARC box didn't answer."
            }
        }
        guard controller.bluetoothPeripheralID != nil else {
            throw ControllerConnectionError.unavailable(remoteProblem.map { "Can't reach your SPARC box. \($0)" }
                                                        ?? "Can't reach your SPARC box. Check that it's on.")
        }
        let reply = try await bluetooth.exchangeBLE(controller: controller, operation: operation, body: body)
        lastRoute = .bluetooth
        return reply
    }

    private func shouldTryWiFi(_ controller: PairedController) async -> Bool {
        let state = await network.current()
        if state.generation != routeNetwork {
            // A new or changed network: the Pi may be on it. Forget what the last network taught us.
            routeNetwork = state.generation
            route = .tryWiFi
            wifiCheck?.cancel(); wifiCheck = nil
        }
        guard state.onLocalNetwork else { return false }
        switch route {
        case .tryWiFi, .wifi: return true
        case .bluetooth(let since):
            if now().timeIntervalSince(since) >= Self.wifiRecheckSeconds { checkWiFiInBackground(controller, network: state.generation) }
            return false
        }
    }

    private func checkWiFiInBackground(_ controller: PairedController, network generation: Int) {
        guard wifiCheck == nil, let wifi else { return }
        wifiCheck = Task {
            let found = (try? await wifi.reach(controller)) != nil
            self.finishWiFiCheck(found: found, network: generation)
        }
    }

    private func finishWiFiCheck(found: Bool, network generation: Int) {
        // A check from a network the phone has since left changes nothing.
        guard generation == routeNetwork else { return }
        wifiCheck = nil
        guard case .bluetooth = route else { return }
        route = found ? .wifi : .bluetooth(since: now())
    }

    /// Lets a test wait for a background Wi-Fi check to finish.
    func settleWiFiCheck() async { await wifiCheck?.value }

    /// nil: the Pi itself answered (or the request was cancelled), so the error stands.
    /// false: nothing reached the Pi. true: the connection broke after the request was sent.
    private static func wifiPathFailure(_ error: Error) -> Bool? {
        if ControllerRequestCancellation.contains(error) { return nil }
        if case ControllerConnectionError.notOnThisNetwork = error { return false }
        guard let code = (error as? URLError)?.code else { return nil }
        switch code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .notConnectedToInternet, .secureConnectionFailed, .cannotLoadFromNetwork:
            return true
        default: return nil
        }
    }

    /// Reads can be repeated safely over Bluetooth; changes are never sent twice.
    private static func isRead(_ operation: String) -> Bool {
        operation.hasPrefix("get_") || ["ping", "status", "find_smart_plugs", "remote_status", "tesla_charge_schedules"].contains(operation)
            || SoftwareUpdateRequest.reads.contains(operation)
    }

    func fetchSnapshot() async throws -> ChargeSnapshot {
        if let controller = try bluetoothController() {
            let body = try await exchangeNearby(controller: controller, operation: "get_snapshot", body: [:])
            return try decode(body)
        }
        return try await lan.fetchSnapshot()
    }
    func fetchSettings() async throws -> ControllerSettings {
        if let controller = try bluetoothController() {
            let body = try await exchangeNearby(controller: controller, operation: "get_settings", body: [:])
            return try decode(body)
        }
        return try await lan.fetchSettings()
    }
    func saveWeekly(_ value: WeeklySchedule) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_weekly", body: WireValue.dictionary(value))
        } else { try await lan.saveWeekly(value) }
    }
    func saveSleepWindows(_ value: SleepWindowUpdate) async throws {
        try value.validate()
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_sleep_windows", body: WireValue.dictionary(value))
        } else { try await lan.saveSleepWindows(value) }
    }
    func fetchCombinedSavings(kind: String) async throws -> CombinedSavingsReport {
        if let controller = try bluetoothController() {
            return try decode(try await exchangeNearby(controller:controller,operation:"get_savings",body:["kind":.string(kind)]))
        }
        return try await lan.fetchCombinedSavings(kind:kind)
    }
    func fetchRates(day: String) async throws -> ControllerRatePage {
        if let controller = try bluetoothController() {
            return try decode(try await exchangeNearby(controller: controller, operation: "get_rates", body: ["day": .string(day)]))
        }
        return try await lan.fetchRates(day: day)
    }
    func fetchChargeForecast(fixedStartMinutes: Int?) async throws -> ControllerChargeForecast {
        if let controller = try bluetoothController() {
            let body: [String: WireValue] = fixedStartMinutes.map { ["fixedStartMinutes": .number(Double($0))] } ?? [:]
            return try decode(try await exchangeNearby(controller: controller, operation: "get_charge_forecast", body: body))
        }
        return try await lan.fetchChargeForecast(fixedStartMinutes: fixedStartMinutes)
    }
    func fetchHistory(cursor: Int?) async throws -> ControllerHistoryPage {
        if let controller = try bluetoothController() {
            var body: [String: WireValue] = ["limit": .number(4)]
            if let cursor { body["cursor"] = .number(Double(cursor)) }
            return try decode(try await exchangeNearby(controller: controller, operation: "get_history", body: body))
        }
        return try await lan.fetchHistory(cursor: cursor)
    }
    func fetchTeslaHistory(vehicleId: String, cursor: Int?) async throws -> ControllerHistoryPage {
        if let controller = try bluetoothController() {
            let body = Self.historyBody(limit: 4, cursor: cursor, teslaVehicleId: vehicleId)
            return try decode(try await exchangeNearby(controller: controller, operation: "get_history", body: body))
        }
        return try await lan.fetchTeslaHistory(vehicleId: vehicleId, cursor: cursor)
    }
    func saveCampaign(_ value: CampaignUpdate) async throws {
        try value.validate()
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_campaign", body: WireValue.dictionary(value))
        } else { try await lan.saveCampaign(value) }
    }
    func saveToday(_ value: TodayOverride?) async throws {
        if let controller = try bluetoothController() {
            let body: [String: WireValue] = try value.map { ["today": .object(try WireValue.dictionary($0))] } ?? ["today": .null]
            _ = try await exchangeNearby(controller: controller, operation: "set_today", body: body)
        } else { try await lan.saveToday(value) }
    }
    func command(_ command: String) async throws { _ = try await commandReply(command) }
    func commandReply(_ command: String) async throws -> ChargeSnapshot? {
        guard ["charge_now", "pause", "resume", "end"].contains(command) else { throw ControllerConnectionError.invalidMessage }
        if let controller = try bluetoothController() {
            return LocalControllerClient.chargeState(in: try await exchangeNearby(controller: controller, operation: command, body: [:]))
        }
        return try await lan.commandReply(command)
    }
    func usesSlowLink() async -> Bool {
        // Only Bluetooth is slow; a Wi-Fi-only pairing with remote access is never on it.
        guard let controller = try? bluetoothController(), controller.bluetoothPeripheralID != nil else { return false }
        if case .wifi = route { return false }
        if lastRoute == .remote { return false }
        return true
    }

    func setVirtualCarEnabled(_ enabled: Bool) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_virtual_car", body: ["enabled": .bool(enabled)])
        } else { try await lan.setVirtualCarEnabled(enabled) }
    }

    func setVirtualCarState(batteryPercent: Double, pluggedIn: Bool) async throws {
        guard batteryPercent.isFinite, (0...100).contains(batteryPercent) else { throw SnapshotError.invalid }
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_virtual_car_state",
                                                body: ["batteryPercent": .number(batteryPercent), "pluggedIn": .bool(pluggedIn)])
        } else { try await lan.setVirtualCarState(batteryPercent: batteryPercent, pluggedIn: pluggedIn) }
    }

    func saveConnectionSettings(_ value: ConnectionSettingsUpdate) async throws {
        try value.validate()
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_connection_settings", body: WireValue.dictionary(value))
        } else { try await lan.saveConnectionSettings(value) }
    }
    func checkSmartPlug(password: String?) async throws {
        if let controller = try bluetoothController() {
            var body: [String: WireValue] = [:]
            if let password, !password.isEmpty { body["password"] = .string(password) }
            _ = try await exchangeNearby(controller: controller, operation: "check_smart_plug", body: body)
        } else { try await lan.checkSmartPlug(password: password) }
    }
    func setSmartPlugPower(on: Bool) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "set_smart_plug_power", body: ["on": .bool(on)])
        } else { try await lan.setSmartPlugPower(on: on) }
    }
    func findSmartPlugs() async throws -> [FoundSmartPlug] {
        if let controller = try bluetoothController() {
            return try FoundSmartPlugs.decode(try await exchangeNearby(controller: controller, operation: "find_smart_plugs", body: [:]))
        }
        return try await lan.findSmartPlugs()
    }
    func authorizeTesla() async throws -> TeslaAuthorization {
        if let controller = try bluetoothController() {
            let result = try await exchangeNearby(controller: controller, operation: "tesla_authorize", body: [:])
            let value: TeslaAuthorization = try decode(result)
            try value.validate(); return value
        }
        return try await lan.authorizeTesla()
    }
    func completeTeslaAuthorization(code: String, state: String) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "tesla_complete_authorization", body: ["code": .string(code), "state": .string(state)])
        } else { try await lan.completeTeslaAuthorization(code: code, state: state) }
    }
    func refreshTesla() async throws {
        if let controller = try bluetoothController() { _ = try await exchangeNearby(controller: controller, operation: "tesla_refresh", body: [:]) }
        else { try await lan.refreshTesla() }
    }
    func teslaAction(_ action: TeslaAction) async throws {
        if let controller = try bluetoothController() { _ = try await exchangeNearby(controller: controller, operation: action.rawValue, body: [:]) }
        else { try await lan.teslaAction(action) }
    }
    func setTeslaHome(_ place: HomePlace) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: TeslaAction.setHome.rawValue, body: place.body)
        } else { try await lan.setTeslaHome(place) }
    }
    func saveProfile(name: String) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: ControllerAccountRequest.saveProfile, body: ControllerAccountRequest.profileBody(name))
        } else { try await lan.saveProfile(name: name) }
    }
    func forgetThisPhone() async throws {
        if let controller = try bluetoothController() { _ = try await exchangeNearby(controller: controller, operation: ControllerAccountRequest.forgetPhone, body: [:]) }
        else { try await lan.forgetThisPhone() }
    }
    func resetController() async throws {
        if let controller = try nearbyController() {
            _ = try await exchangeNearby(controller: controller, operation: ControllerAccountRequest.reset, body: ControllerAccountRequest.resetBody)
        } else { try await lan.resetController() }
    }
    func resetControllerForNewOwner() async throws {
        if let controller = try nearbyController() {
            do {
                _ = try await exchangeNearby(controller: controller, operation: ControllerAccountRequest.reset,
                                             body: ControllerAccountRequest.newOwnerBody)
            } catch { throw NewOwnerReset.explain(error) }
        } else { try await lan.resetControllerForNewOwner() }
    }
    func fetchChargingHabits() async throws -> ChargingHabits {
        guard let controller = try bluetoothController() else { return try await lan.fetchChargingHabits() }
        let reply: ChargingHabitsReply = try decode(try await exchangeNearby(controller: controller, operation: ChargingHabitsRequest.get, body: [:]))
        try reply.habits.validate(); return reply.habits
    }
    func saveChargingAlert(vehicle: String, alert: ChargingAlert, enabled: Bool) async throws -> ChargingHabits {
        guard let controller = try bluetoothController() else {
            return try await lan.saveChargingAlert(vehicle: vehicle, alert: alert, enabled: enabled)
        }
        let body = ChargingHabitsRequest.alertBody(vehicle: vehicle, alert: alert, enabled: enabled)
        let reply: ChargingHabitsReply = try decode(try await exchangeNearby(controller: controller, operation: ChargingHabitsRequest.set, body: body))
        try reply.habits.validate()
        return reply.habits
    }
    func saveChargingHabits(plugInMinutes: Int?) async throws -> ChargingHabits {
        guard let controller = try bluetoothController() else { return try await lan.saveChargingHabits(plugInMinutes: plugInMinutes) }
        let body = try ChargingHabits.body(plugInMinutes: plugInMinutes)
        let reply: ChargingHabitsReply = try decode(try await exchangeNearby(controller: controller, operation: ChargingHabitsRequest.set, body: body))
        try reply.habits.validate(); return reply.habits
    }
    func answerChargingQuestion(id: String, choice: ChargingChoice) async throws -> ChargeSnapshot? {
        guard let controller = try bluetoothController() else { return try await lan.answerChargingQuestion(id: id, choice: choice) }
        return LocalControllerClient.chargeState(in: try await exchangeNearby(controller: controller, operation: ChargingHabitsRequest.answer,
                                                                              body: ChargingHabits.answerBody(id: id, choice: choice)))
    }
    func selectTeslaVehicle(_ vehicleId: String) async throws {
        if let controller = try bluetoothController() { _ = try await exchangeNearby(controller: controller, operation: "tesla_select_vehicle", body: ["vehicleId": .string(vehicleId)]) }
        else { try await lan.selectTeslaVehicle(vehicleId) }
    }
    func disconnectTesla(accountId: String?) async throws {
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "tesla_disconnect", body: TeslaAccountBody.disconnect(accountId))
        } else { try await lan.disconnectTesla(accountId: accountId) }
    }
    func activateConnection(_ mode: ControllerConnectionMode) async throws {
        guard mode == .tesla || mode == .virtual else { throw ControllerConnectionError.invalidMessage }
        if let controller = try bluetoothController() {
            _ = try await exchangeNearby(controller: controller, operation: "activate_connection", body: ["mode": .string(mode.rawValue)])
        } else { try await lan.activateConnection(mode) }
    }
    func reviewTeslaSchedules(vehicle: String) async throws -> TeslaScheduleReview {
        if let controller = try bluetoothController() {
            return try decode(try await exchangeNearby(controller: controller, operation: "tesla_charge_schedules", body: ["vehicleId": .string(vehicle)]))
        }
        return try await lan.reviewTeslaSchedules(vehicle: vehicle)
    }
    func setTeslaBackup(vehicle: String, change: TeslaBackupChange) async throws -> TeslaBackupReceipt {
        if let controller = try bluetoothController() {
            return try decode(try await exchangeNearby(controller: controller, operation: change.operation,
                                                       body: change.body(vehicle: vehicle)))
        }
        return try await lan.setTeslaBackup(vehicle: vehicle, change: change)
    }
    func removeTeslaSchedule(vehicle: String, confirmation: String) async throws -> TeslaScheduleRemoval {
        if let controller = try bluetoothController() {
            return try decode(try await exchangeNearby(controller: controller, operation: "tesla_remove_charge_schedule", body: ["vehicleId": .string(vehicle), "confirmation": .string(confirmation)]))
        }
        return try await lan.removeTeslaSchedule(vehicle: vehicle, confirmation: confirmation)
    }
    func teslaCommand(_ command: TeslaChargeCommand, value: Int?) async throws {
        try command.validate(value: value)
        if let controller = try bluetoothController() {
            var body: [String: WireValue] = ["command": .string(command.rawValue)]
            if let value { body["value"] = .number(Double(value)) }
            let receipt: TeslaCommandReceipt = try decode(try await exchangeNearby(controller: controller, operation: "tesla_command", body: body))
            try receipt.validate(expected: command)
        } else { try await lan.teslaCommand(command, value: value) }
    }

    func remoteStatus() async throws -> RemoteLinkStatus {
        if let controller = try bluetoothController() {
            return try RemoteAccessRequest.decode(try await exchangeNearby(controller: controller, operation: RemoteAccessRequest.status, body: [:]))
        }
        return try await lan.remoteStatus()
    }
    /// Linking needs the box nearby (Wi-Fi or Bluetooth); the box refuses it over the relay.
    func remoteLink(config: CloudConfig, code: String) async throws -> RemoteLinkStatus {
        let body = RemoteAccessRequest.linkBody(config: config, code: code)
        if let controller = try nearbyController() {
            return try RemoteAccessRequest.decode(try await exchangeNearby(controller: controller, operation: RemoteAccessRequest.link, body: body))
        }
        return try await lan.remoteLink(config: config, code: code)
    }
    func remoteUnlink() async throws -> RemoteLinkStatus {
        if let controller = try bluetoothController() {
            return try RemoteAccessRequest.decode(try await exchangeNearby(controller: controller, operation: RemoteAccessRequest.unlink, body: [:]))
        }
        return try await lan.remoteUnlink()
    }
    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus {
        if let controller = try bluetoothController() {
            return try SoftwareUpdateRequest.decode(try await exchangeNearby(controller: controller, operation: request.operation, body: request.body))
        }
        return try await lan.softwareUpdate(request)
    }
    func currentRoute() async -> ControllerRoute? {
        guard (try? bluetoothController()) != nil else { return await lan.currentRoute() }
        return lastRoute
    }

    /// The saved box when this router carries its requests (Bluetooth pairings, and any box with remote
    /// access on); nil for an old Wi-Fi-only pairing, which the LAN client handles as before.
    private func bluetoothController() throws -> PairedController? {
        guard let controller = try vault.load() else { throw ControllerConnectionError.notPaired }
        if let identifier = controller.bluetoothPeripheralID {
            guard UUID(uuidString: identifier) != nil, UUID(uuidString: controller.deviceID) != nil else {
                throw ControllerConnectionError.invalidMessage
            }
            return controller
        }
        guard let box = controller.remoteBoxID, remote != nil else { return nil }
        guard UUID(uuidString: box) != nil, UUID(uuidString: controller.deviceID) != nil else {
            throw ControllerConnectionError.invalidMessage
        }
        return controller
    }
    /// For what the box does only for a phone nearby (reset, linking): Wi-Fi or Bluetooth, never the relay, which
    /// the box refuses for these. A Wi-Fi-only pairing stays with the LAN client as before remote access.
    private func nearbyController() throws -> PairedController? {
        guard var controller = try bluetoothController(), controller.bluetoothPeripheralID != nil else { return nil }
        controller.remoteBoxID = nil
        return controller
    }
    private func decode<T: Decodable>(_ body: [String: WireValue]) throws -> T {
        try ControllerJSON.decoder.decode(T.self, from: ControllerJSON.encoder.encode(body))
    }
}

/// Decodes the `find_smart_plugs` reply, keeping only entries the app can use.
enum FoundSmartPlugs {
    static func decode(_ body: [String: WireValue]) throws -> [FoundSmartPlug] {
        struct Reply: Decodable { let plugs: [FoundSmartPlug] }
        let data = try ControllerJSON.encoder.encode(body)
        let plugs = try JSONDecoder().decode(Reply.self, from: data).plugs
        return Array(plugs.filter { !$0.address.isEmpty && $0.address.count <= 64 }.prefix(32))
    }
}

