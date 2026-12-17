import XCTest
@testable import SPARC

/// What a Pi with software updates answers (sparc-pi controller/sparc_controller/ota.py `view`), byte for byte in shape.
private func piReply(status: String = "available", offer: Bool = true, installed: Bool = false, job: String? = nil,
                     result: String? = nil, notify: String = "true") -> [String: WireValue] {
    let digest = String(repeating: "ab", count: 32)
    let json = """
    {"softwareUpdate": {"version": 1, "status": "\(status)",
     "box": {"board": "pi5", "boardName": "Raspberry Pi 5",
             "installed": \(installed ? #"{"releaseId": "sparc-pi-1.0.0-pi5", "version": "1.0.0", "counter": 1, "channel": "stable", "publishedAt": "2026-12-16T00:00:00Z"}"# : "null"),
             "legacyCode": "cb901b6", "updaterReady": true,
             "previous": \(result == "rolled_back" ? #"{"releaseId": null, "version": "legacy"}"# : "null")},
     "offer": \(offer ? """
        {"offerId": "offer-0001", "releaseId": "sparc-pi-1.1.0-pi5", "version": "1.1.0", "channel": "stable",
         "notes": ["Faster Tesla checks"], "size": 81234, "publishedAt": "2026-12-16T00:00:00Z",
         "expiresAt": "2027-03-01T00:00:00Z", "digest": "\(digest)", "restartSeconds": 60, "status": "active",
         "compatible": true, "reason": null, "minApp": "0.3.5"}
        """ : "null"),
     "requestable": null, "request": null, "decision": null,
     "job": \(job.map { #"{"id": "3c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a09", "releaseId": "sparc-pi-1.1.0-pi5", "version": "1.1.0", "phase": "\#($0)", "detail": "Waiting for charging to finish", "auto": false, "notBefore": "2026-12-17T05:00:00Z", "notAfter": "2026-12-17T13:00:00Z", "nextChance": "2026-12-17T07:00:00Z", "startedAt": "2026-12-17T04:59:00Z"}"# } ?? "null"),
     "lastResult": \(result.map { #"{"outcome": "\#($0)", "reason": "SPARC's self-check failed", "version": "1.1.0", "releaseId": "sparc-pi-1.1.0-pi5", "at": "2026-12-17T06:00:00Z", "previous": {"releaseId": null, "version": "legacy"}}"# } ?? "null"),
     "lastCheck": "2026-12-17T15:00:00Z", "lastCheckOk": true,
     "auto": {"enabled": false, "preferredMinutes": 1380}, "notify": \(notify)}}
    """
    return try! ControllerJSON.decoder.decode([String: WireValue].self, from: Data(json.utf8))
}

private actor UpdateClient: ControllerClient {
    var reply: [String: WireValue]
    var error: Error?
    private(set) var sent: [SoftwareUpdateRequest] = []
    init(reply: [String: WireValue] = piReply(), error: Error? = nil) { self.reply = reply; self.error = error }
    func set(reply: [String: WireValue]) { self.reply = reply }
    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus {
        sent.append(request)
        if let error { throw error }
        return try SoftwareUpdateRequest.decode(reply)
    }
    func fetchSnapshot() async throws -> ChargeSnapshot { .disconnected() }
    func fetchSettings() async throws -> ControllerSettings { ControllerSettings(weekly: .default, today: nil) }
    func saveWeekly(_ value: WeeklySchedule) async throws {}
    func saveToday(_ value: TodayOverride?) async throws {}
    func command(_ command: String) async throws {}
}

/// An app-side client that predates software updates: the protocol's default answers.
private actor PreUpdateClient: ControllerClient {
    func fetchSnapshot() async throws -> ChargeSnapshot { .disconnected() }
    func fetchSettings() async throws -> ControllerSettings { ControllerSettings(weekly: .default, today: nil) }
    func saveWeekly(_ value: WeeklySchedule) async throws {}
    func saveToday(_ value: TodayOverride?) async throws {}
    func command(_ command: String) async throws {}
}

private struct UpdateCredentials: ControllerCredentialStore {
    let controller: PairedController
    func load() throws -> PairedController? { controller }
    func save(_ controller: PairedController) throws {}
    func clear() throws {}
}

/// A box over Bluetooth: today's Pi (with updates), or the deployed cb901b6 Pi that doesn't know them.
private actor UpdateBluetooth: BluetoothControllerTransport {
    let legacy: Bool
    private(set) var operations: [String] = []
    private(set) var bodies: [[String: WireValue]] = []
    init(legacy: Bool) { self.legacy = legacy }
    func exchangeBLE(controller: PairedController, operation: String,
                     body: [String: WireValue]) async throws -> [String: WireValue] {
        operations.append(operation)
        bodies.append(body)
        if legacy {  // cb901b6 service.py, through the app's own wording rules
            throw ControllerConnectionError.unavailable(ControllerWording.boxMessage(
                "This controller does not support that operation. Update the app and controller together.")!)
        }
        return piReply()
    }
}

private actor LostRelay: RemoteControllerTransport {
    private(set) var operations: [String] = []
    func exchangeRemote(controller: PairedController, operation: String,
                        body: [String: WireValue]) async throws -> [String: WireValue] {
        operations.append(operation)
        throw RemoteRelayError.lost
    }
}

private actor AwayFromHome: HomeWiFiTransport {
    func reach(_ controller: PairedController) async throws { throw ControllerConnectionError.notOnThisNetwork }
    func exchangeWiFi(controller: PairedController, operation: String,
                      body: [String: WireValue]) async throws -> [String: WireValue] {
        throw ControllerConnectionError.notOnThisNetwork
    }
}

private actor UpdateHomePath: LocalNetworkPath {
    func current() -> LocalNetworkState { LocalNetworkState(onLocalNetwork: true, generation: 1) }
}

private func pairedBox(remote: Bool = false) -> PairedController {
    var paired = PairedController(deviceID: UUID().uuidString.lowercased(), deviceName: "Test Pi", host: "sparc.local",
                                  setupKey: String(repeating: "0", count: 64), bluetoothPeripheralID: UUID().uuidString)
    paired.remoteBoxID = remote ? "9b2f8c1e-3d4a-4f6b-8a7c-1e2d3f4a5b6c" : nil
    return paired
}

@MainActor
final class SoftwareUpdateTests: XCTestCase {
    // MARK: What the box says

    func testDecodesThePiStatusAndIgnoresFieldsItDoesntUse() throws {
        let status = try SoftwareUpdateRequest.decode(piReply(job: "waiting"))
        XCTAssertEqual(status.state, .available)
        XCTAssertEqual(status.box.boardName, "Raspberry Pi 5")
        XCTAssertEqual(status.installedText, "Legacy cb901b6")
        XCTAssertEqual(status.offer?.version, "1.1.0")
        XCTAssertEqual(status.offer?.digest.count, 64)
        XCTAssertEqual(status.job?.phase, "waiting")
        XCTAssertEqual(status.auto, .init(enabled: false, preferredMinutes: 1380))
        XCTAssertEqual(status.notify, true)
        XCTAssertTrue(status.needsAttention)
        let installed = try SoftwareUpdateRequest.decode(piReply(status: "upToDate", offer: false, installed: true))
        XCTAssertEqual(installed.installedText, "1.0.0")
        XCTAssertFalse(installed.needsAttention)
    }

    func testEveryStateHasWordsAndRollbackShowsThePreviousVersion() throws {
        for (raw, title) in [("upToDate", "Up to date"), ("downloading", "Downloading"), ("verifying", "Verifying"),
                             ("queued", "Queued"), ("waiting", "Waiting for charging to finish"), ("offline", "Can't check right now"),
                             ("failed", "Update failed"), ("rolled_back", "Rolled back"), ("unavailable", "Needs a one-time update"),
                             ("paused", "Paused"), ("someday", "Update")] {
            let status = try SoftwareUpdateRequest.decode(piReply(status: raw, offer: false))
            XCTAssertEqual(SoftwareUpdateWording.title(status), title, raw)
        }
        let back = try SoftwareUpdateRequest.decode(piReply(status: "rolled_back", offer: false, result: "rolled_back"))
        XCTAssertEqual(back.state, .rolledBack)
        XCTAssertEqual(back.box.previous?.version, "legacy")
        XCTAssertEqual(back.lastResult?.reason, "SPARC's self-check failed")
        XCTAssertTrue(back.needsAttention)
        let installing = try SoftwareUpdateRequest.decode(piReply(status: "installing", offer: false, job: "checking"))
        XCTAssertEqual(SoftwareUpdateWording.title(installing), "Checking health")
    }

    func testAnUnknownBoxWithoutThisIPhoneHasNoNotificationSetting() throws {
        let status = try SoftwareUpdateRequest.decode(piReply(notify: "null"))
        XCTAssertNil(status.notify)
    }

    // MARK: What the app sends

    func testAChoiceIsBoundToTheExactPackageAndNothingElse() throws {
        let offer = try XCTUnwrap(try SoftwareUpdateRequest.decode(piReply()).offer)
        let body = SoftwareUpdateRequest.decide(offer: offer, choice: .tonight).body
        XCTAssertEqual(Set(body.keys), ["offerId", "releaseId", "digest", "decision"])
        XCTAssertEqual(body["digest"], .string(offer.digest))
        XCTAssertEqual(body["decision"], .string("tonight"))
        XCTAssertEqual(SoftwareUpdateRequest.status.body, [:])
        XCTAssertEqual(SoftwareUpdateRequest.check.body, [:])
        XCTAssertEqual(SoftwareUpdateRequest.setNotify(enabled: false).body, ["enabled": .bool(false)])
        XCTAssertEqual(SoftwareUpdateRequest.request(releaseId: "sparc-pi-1.1.0-pi5").body, ["releaseId": .string("sparc-pi-1.1.0-pi5")])
    }

    func testPreferredTimeGoesAsAWholeNumberThePiAccepts() throws {
        let body = SoftwareUpdateRequest.setAuto(enabled: true, preferredMinutes: 120).body
        let text = String(decoding: try ControllerJSON.encoder.encode(body), as: UTF8.self)
        XCTAssertTrue(text.contains("\"preferredMinutes\":120"), text)
        XCTAssertFalse(text.contains("120.0"), text)
        XCTAssertEqual(Set(SoftwareUpdateRequest.setAuto(enabled: false, preferredMinutes: nil).body.keys), ["enabled"])
    }

    // MARK: Pushes

    func testATappedPushOnlyNamesABox() {
        let box = "AEE2BB93-EE06-4C3D-B634-194FECB521E4"
        XCTAssertEqual(SoftwareUpdatePush.box(from: ["sparc": ["kind": "software-update", "box": box, "offer": "x",
                                                               "event": "available", "install": true]]),
                       box.lowercased())
        XCTAssertNil(SoftwareUpdatePush.box(from: ["sparc": ["kind": "notification", "box": box]]))
        XCTAssertNil(SoftwareUpdatePush.box(from: ["sparc": ["kind": "software-update", "box": "../etc"]]))
        XCTAssertNil(SoftwareUpdatePush.box(from: ["aps": ["alert": "x"]]))
    }

    // MARK: Mixed versions

    func testTheDeployedPiWithoutUpdatesShowsLegacyAndStaysUsable() async throws {
        let paired = pairedBox()
        let bluetooth = UpdateBluetooth(legacy: true)
        let client = ControllerClientRouter(vault: UpdateCredentials(controller: paired), bluetooth: bluetooth,
                                            wifi: AwayFromHome(), remote: nil, network: UpdateHomePath())
        let updates = SoftwareUpdates(client: { client }, currentBox: { paired.deviceID })
        await updates.refresh()
        XCTAssertEqual(updates.supported, false)
        XCTAssertNil(updates.status)
        XCTAssertNil(updates.errorMessage, "an older box isn't an error")
        let sent = await bluetooth.operations
        XCTAssertEqual(sent, ["software_update_status"], "asked once; nothing else is sent to an old box")
        await updates.refreshIfNeeded()
        let again = await bluetooth.operations
        XCTAssertEqual(again.count, 1, "an old box isn't asked again on every visit")
    }

    func testAnAppClientWithoutUpdatesReportsLegacy() async {
        let client = PreUpdateClient()
        let updates = SoftwareUpdates(client: { client }, currentBox: { "box" })
        await updates.refresh()
        XCTAssertEqual(updates.supported, false)
    }

    func testTheNewPiAnswersOverBluetooth() async throws {
        let paired = pairedBox()
        let bluetooth = UpdateBluetooth(legacy: false)
        let client = ControllerClientRouter(vault: UpdateCredentials(controller: paired), bluetooth: bluetooth,
                                            wifi: AwayFromHome(), remote: nil, network: UpdateHomePath())
        let status = try await client.softwareUpdate(.status)
        XCTAssertEqual(status.state, .available)
        let bodies = await bluetooth.bodies
        XCTAssertEqual(bodies, [[:]])
    }

    func testALostChoiceIsNeverSentTwiceButAStatusReadIs() async throws {
        let paired = pairedBox(remote: true)
        let relay = LostRelay(), bluetooth = UpdateBluetooth(legacy: false)
        let client = ControllerClientRouter(vault: UpdateCredentials(controller: paired), bluetooth: bluetooth,
                                            wifi: AwayFromHome(), remote: relay, network: UpdateHomePath())
        _ = try await client.softwareUpdate(.status)
        let offer = try XCTUnwrap(try SoftwareUpdateRequest.decode(piReply()).offer)
        do {
            _ = try await client.softwareUpdate(.decide(offer: offer, choice: .install))
            XCTFail("A choice that may have reached the box must not be repeated")
        } catch ControllerConnectionError.timeout {
        }
        let viaRelay = await relay.operations, viaBluetooth = await bluetooth.operations
        XCTAssertEqual(viaRelay, ["software_update_status", "software_update_decide"])
        XCTAssertEqual(viaBluetooth, ["software_update_status"])
    }

    // MARK: The screen's state

    func testSwitchingBoxesDropsTheOldAnswerAndALateReplyIsIgnored() async {
        var current: String? = "box-a"
        let client = UpdateClient()
        let updates = SoftwareUpdates(client: { client }, currentBox: { current })
        let boxes = PassthroughSubjectBox()
        updates.follow(boxes.subject)
        await updates.refresh()
        XCTAssertEqual(updates.status?.state, .available)
        current = "box-b"
        boxes.subject.send("box-b")
        XCTAssertNil(updates.status)
        XCTAssertNil(updates.supported)
        // A reply that arrives after the switch belongs to the old box.
        let holder = BoxHolder("box-a")
        let switching = SwitchingClient(holder: holder)
        let slow = SoftwareUpdates(client: { switching }, currentBox: { holder.value })
        await slow.perform(.check)
        XCTAssertEqual(holder.value, "box-c")
        XCTAssertNil(slow.status)
        XCTAssertNil(slow.errorMessage)
    }

    func testAChoiceShowsBusyThenTheBoxsAnswer() async throws {
        let client = UpdateClient()
        let updates = SoftwareUpdates(client: { client }, currentBox: { "box" })
        await updates.refresh()
        let offer = try XCTUnwrap(updates.status?.offer)
        await client.set(reply: piReply(status: "scheduled"))
        await updates.perform(.decide(offer: offer, choice: .tonight))
        XCTAssertNil(updates.working)
        XCTAssertEqual(updates.status?.state, .scheduled)
        let sent = await client.sent
        XCTAssertEqual(sent.map(\.operation), ["software_update_status", "software_update_decide"])
    }

    func testABoxErrorIsShownForAChoiceButAQuietReadKeepsTheLastAnswer() async throws {
        let client = UpdateClient()
        let updates = SoftwareUpdates(client: { client }, currentBox: { "box" })
        await updates.refresh()
        let failing = UpdateClient(error: ControllerConnectionError.unavailable("This update changed. Check again before choosing."))
        let later = SoftwareUpdates(client: { failing }, currentBox: { "box" })
        let offer = try XCTUnwrap(updates.status?.offer)
        await later.perform(.decide(offer: offer, choice: .install))
        XCTAssertEqual(later.errorMessage, "This update changed. Check again before choosing.")
        XCTAssertEqual(later.supported, nil)
        await updates.refresh()
        XCTAssertNil(updates.errorMessage)
    }

    func testTimesAreShownInTheBoxsTimeZone() {
        XCTAssertEqual(SoftwareUpdateWording.time(minutes: 1380), "11:00 PM")
        XCTAssertEqual(SoftwareUpdateWording.time(minutes: 120), "2:00 AM")
        XCTAssertEqual(SoftwareUpdateWording.size(81234), ByteCountFormatter.string(fromByteCount: 81234, countStyle: .file))
        XCTAssertNil(SoftwareUpdateWording.size(nil))
        XCTAssertEqual(SoftwareUpdateWording.restart(60), "Restarts for about 1 min")
        XCTAssertEqual(SoftwareUpdateWording.restart(300), "Restarts for about 5 min")
    }
}

import Combine

private final class BoxHolder: @unchecked Sendable {
    var value: String?
    init(_ value: String?) { self.value = value }
}

/// The owner switches boxes while the request is on its way.
private actor SwitchingClient: ControllerClient {
    let holder: BoxHolder
    init(holder: BoxHolder) { self.holder = holder }
    func softwareUpdate(_ request: SoftwareUpdateRequest) async throws -> SoftwareUpdateStatus {
        holder.value = "box-c"
        return try SoftwareUpdateRequest.decode(piReply())
    }
    func fetchSnapshot() async throws -> ChargeSnapshot { .disconnected() }
    func fetchSettings() async throws -> ControllerSettings { ControllerSettings(weekly: .default, today: nil) }
    func saveWeekly(_ value: WeeklySchedule) async throws {}
    func saveToday(_ value: TodayOverride?) async throws {}
    func command(_ command: String) async throws {}
}

@MainActor
private final class PassthroughSubjectBox {
    let subject = PassthroughSubject<String?, Never>()
}
