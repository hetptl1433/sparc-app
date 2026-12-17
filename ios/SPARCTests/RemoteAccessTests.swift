import XCTest
import CryptoKit
@testable import SPARC

private struct RemoteCredentials: ControllerCredentialStore {
    let controller: PairedController
    func load() throws -> PairedController? { controller }
    func save(_ controller: PairedController) throws {}
    func clear() throws {}
}

private func answer(_ operation: String) throws -> [String: WireValue] {
    switch operation {
    case "get_snapshot": return try WireValue.dictionary(ChargeSnapshot.demo())
    case "get_settings": return try WireValue.dictionary(ControllerSettings(weekly: .default, today: nil))
    case "remote_status", "remote_link":
        return ["remote": .object(["linked": .bool(true), "boxId": .string("9b2f8c1e-3d4a-4f6b-8a7c-1e2d3f4a5b6c"),
                                   "connected": .bool(true), "error": .null])]
    default: return [:]
    }
}

private actor RemoteBluetooth: BluetoothControllerTransport {
    private(set) var operations: [String] = []
    func exchangeBLE(controller: PairedController, operation: String,
                     body: [String: WireValue]) async throws -> [String: WireValue] {
        operations.append(operation)
        return try answer(operation)
    }
}

private actor AwayWiFi: HomeWiFiTransport {
    private(set) var operations: [String] = []
    func reach(_ controller: PairedController) async throws { throw ControllerConnectionError.notOnThisNetwork }
    func exchangeWiFi(controller: PairedController, operation: String,
                      body: [String: WireValue]) async throws -> [String: WireValue] {
        throw ControllerConnectionError.notOnThisNetwork
    }
}

private actor HomePath: LocalNetworkPath {
    func current() -> LocalNetworkState { LocalNetworkState(onLocalNetwork: true, generation: 1) }
}

private actor FakeRelay: RemoteControllerTransport {
    enum Mode { case answers, notReached, lost }
    private var mode: Mode
    private(set) var operations: [String] = []
    private(set) var boxes: [String?] = []
    init(_ mode: Mode) { self.mode = mode }
    func exchangeRemote(controller: PairedController, operation: String,
                        body: [String: WireValue]) async throws -> [String: WireValue] {
        operations.append(operation)
        boxes.append(controller.remoteBoxID)
        switch mode {
        case .answers: return try answer(operation)
        case .notReached: throw RemoteRelayError.notReached("Your SPARC box isn't online.")
        case .lost: throw RemoteRelayError.lost
        }
    }
}

private let boxID = "9b2f8c1e-3d4a-4f6b-8a7c-1e2d3f4a5b6c"

private func controller(bluetooth: Bool = true, remote: Bool = true) -> PairedController {
    var paired = PairedController(deviceID: UUID().uuidString, deviceName: "Test Pi", host: "sparc.local",
                                  setupKey: String(repeating: "0", count: 64),
                                  bluetoothPeripheralID: bluetooth ? UUID().uuidString : nil)
    paired.remoteBoxID = remote ? boxID : nil
    return paired
}

private func router(_ paired: PairedController, relay: FakeRelay?, bluetooth: RemoteBluetooth) -> ControllerClientRouter {
    ControllerClientRouter(vault: RemoteCredentials(controller: paired), bluetooth: bluetooth,
                           wifi: AwayWiFi(), remote: relay, network: HomePath())
}

final class RemoteAccessTests: XCTestCase {
    // MARK: Routing

    func testAwayFromHomeTheRelayCarriesRequestsInsteadOfBluetooth() async throws {
        let relay = FakeRelay(.answers), bluetooth = RemoteBluetooth()
        let client = router(controller(), relay: relay, bluetooth: bluetooth)
        _ = try await client.fetchSnapshot()
        try await client.command("charge_now")
        let sent = await relay.operations, viaBluetooth = await bluetooth.operations, route = await client.currentRoute()
        XCTAssertEqual(sent, ["get_snapshot", "charge_now"])
        XCTAssertTrue(viaBluetooth.isEmpty)
        XCTAssertEqual(route, .remote)
        let slow = await client.usesSlowLink()
        XCTAssertFalse(slow)
    }

    func testRelayThatNeverReachedTheBoxFallsBackToBluetooth() async throws {
        let relay = FakeRelay(.notReached), bluetooth = RemoteBluetooth()
        let client = router(controller(), relay: relay, bluetooth: bluetooth)
        try await client.command("charge_now")
        let viaBluetooth = await bluetooth.operations, route = await client.currentRoute()
        XCTAssertEqual(viaBluetooth, ["charge_now"])
        XCTAssertEqual(route, .bluetooth)
    }

    func testALostChangeIsNeverSentTwice() async {
        let relay = FakeRelay(.lost), bluetooth = RemoteBluetooth()
        let client = router(controller(), relay: relay, bluetooth: bluetooth)
        do {
            try await client.command("charge_now")
            XCTFail("A change that may have arrived must not be repeated")
        } catch ControllerConnectionError.timeout {
        } catch {
            XCTFail("Expected a timeout, got \(error)")
        }
        let viaBluetooth = await bluetooth.operations
        XCTAssertTrue(viaBluetooth.isEmpty)
    }

    func testALostReadIsAskedAgainOverBluetooth() async throws {
        let relay = FakeRelay(.lost), bluetooth = RemoteBluetooth()
        let client = router(controller(), relay: relay, bluetooth: bluetooth)
        _ = try await client.fetchSnapshot()
        let viaBluetooth = await bluetooth.operations
        XCTAssertEqual(viaBluetooth, ["get_snapshot"])
    }

    func testRemoteOffOrNoRelayKeepsTodaysBluetoothPath() async throws {
        for (paired, relay) in [(controller(remote: false), FakeRelay(.answers)), (controller(), nil)] {
            let bluetooth = RemoteBluetooth()
            let client = router(paired, relay: relay, bluetooth: bluetooth)
            _ = try await client.fetchSnapshot()
            let viaBluetooth = await bluetooth.operations
            XCTAssertEqual(viaBluetooth, ["get_snapshot"])
            if let relay {
                let sent = await relay.operations
                XCTAssertTrue(sent.isEmpty)
            }
        }
    }

    func testWiFiOnlyPairingWithRemoteOnUsesTheRelayAndSaysWhenUnreachable() async throws {
        let bluetooth = RemoteBluetooth()
        let answers = FakeRelay(.answers)
        _ = try await router(controller(bluetooth: false), relay: answers, bluetooth: bluetooth).fetchSnapshot()
        let sent = await answers.operations
        XCTAssertEqual(sent, ["get_snapshot"])

        let offline = router(controller(bluetooth: false), relay: FakeRelay(.notReached), bluetooth: bluetooth)
        do {
            _ = try await offline.fetchSnapshot()
            XCTFail("Nothing can reach the box")
        } catch ControllerConnectionError.unavailable(let message) {
            XCTAssertTrue(message.hasPrefix("Can't reach your SPARC box"))
        }
        let viaBluetooth = await bluetooth.operations
        XCTAssertTrue(viaBluetooth.isEmpty)
    }

    func testLinkingIsSentNearbyNeverThroughTheRelay() async throws {
        let relay = FakeRelay(.answers), bluetooth = RemoteBluetooth()
        let client = router(controller(), relay: relay, bluetooth: bluetooth)
        let config = try XCTUnwrap(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_publishable_abcdefghijklmnop"))
        let status = try await client.remoteLink(config: config, code: String(repeating: "a", count: 48))
        XCTAssertTrue(status.linked)
        XCTAssertEqual(status.boxId, boxID)
        let sent = await relay.operations, viaBluetooth = await bluetooth.operations
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(viaBluetooth, ["remote_link"])
    }

    func testResetGoesNearbyEvenWithRemoteAccessOn() async throws {
        let relay = FakeRelay(.answers), bluetooth = RemoteBluetooth()
        let client = router(controller(), relay: relay, bluetooth: bluetooth)
        try await client.resetController()
        try await client.resetControllerForNewOwner()
        let sent = await relay.operations, viaBluetooth = await bluetooth.operations
        XCTAssertTrue(sent.isEmpty, "The box refuses a reset over the relay")
        XCTAssertEqual(viaBluetooth.count, 2)
    }

    // MARK: Messages

    func testOldBoxesAreToldApartFromOtherFailures() {
        XCTAssertTrue(RemoteAccessRequest.isUnsupported(ControllerConnectionError.unavailable(
            "This controller does not support that operation. Update the app and controller together.")))
        XCTAssertTrue(RemoteAccessRequest.isUnsupported(ControllerConnectionError.unavailable(RemoteAccessRequest.updateBox)))
        XCTAssertFalse(RemoteAccessRequest.isUnsupported(ControllerConnectionError.timeout))
        XCTAssertFalse(RemoteAccessRequest.isUnsupported(ControllerConnectionError.unavailable("Setup window is closed.")))
    }

    func testStatusDecodingRejectsABadBoxID() throws {
        let good = try RemoteAccessRequest.decode(try answer("remote_status"))
        XCTAssertEqual(good, RemoteLinkStatus(linked: true, boxId: boxID, connected: true, error: nil))
        let off = try RemoteAccessRequest.decode(["remote": .object(["linked": .bool(false), "connected": .bool(false)])])
        XCTAssertEqual(off, .off)
        XCTAssertThrowsError(try RemoteAccessRequest.decode(["remote": .object(["linked": .bool(true), "boxId": .string("not-a-box"),
                                                                                  "connected": .bool(false)])]))
    }

    func testLinkBodyCarriesOnlyTheServerAndTheOneTimeCode() throws {
        let config = try XCTUnwrap(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co/", apiKey: "sb_publishable_abcdefghijklmnop"))
        let body = RemoteAccessRequest.linkBody(config: config, code: "c0de")
        XCTAssertEqual(body, ["url": .string("https://abcdefghijklmnopqrst.supabase.co"),
                              "apiKey": .string("sb_publishable_abcdefghijklmnop"), "code": .string("c0de")])
    }

    // MARK: Account

    func testOnlyASupabaseHTTPSServerIsAccepted() {
        XCTAssertNotNil(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_publishable_abcdefghijklmnop"))
        XCTAssertNil(CloudConfig(url: "", apiKey: ""))
        XCTAssertNil(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_secret_abcdefghijklmnop"))
        XCTAssertNil(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co?redirect=foo", apiKey: "sb_publishable_abcdefghijklmnop"))
        XCTAssertNil(CloudConfig(url: nil, apiKey: nil))
        XCTAssertNil(CloudConfig(url: "http://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_publishable_abcdefghijklmnop"))
        XCTAssertNil(CloudConfig(url: "https://example.com", apiKey: "sb_publishable_abcdefghijklmnop"))
        XCTAssertNil(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co/rest", apiKey: "sb_publishable_abcdefghijklmnop"))
        XCTAssertNil(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "short"))
        XCTAssertNil(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_publishable_abc&def=ghijklmnop"))
    }

    func testRealtimeAddressIsTheSecureSocket() throws {
        let config = try XCTUnwrap(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_publishable_abcdefghijklmnop"))
        XCTAssertEqual(config.realtimeURL.absoluteString,
                       "wss://abcdefghijklmnopqrst.supabase.co/realtime/v1/websocket?apikey=sb_publishable_abcdefghijklmnop&vsn=1.0.0")
    }

    func testSignInReplyBecomesASession() throws {
        let reply = #"{"access_token":"a1","refresh_token":"r1","expires_in":3600,"expires_at":1800003600,"#
            + #""user":{"id":"u1","email":"owner@privaterelay.appleid.com"}}"#
        let session = try CloudAccount.session(from: Data(reply.utf8), now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(session, CloudSession(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1_800_003_600),
                                             userID: "u1", email: "owner@privaterelay.appleid.com"))
        XCTAssertThrowsError(try CloudAccount.session(from: Data(#"{"error":"invalid_grant"}"#.utf8), now: Date()))
    }

    func testAppleGetsTheHashOfTheNonceSupabaseChecks() {
        let nonce = AppleSignInNonce.make()
        XCTAssertEqual(nonce.raw.count, 64)
        XCTAssertEqual(nonce.hashed, SHA256.hash(data: Data(nonce.raw.utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertNotEqual(nonce.raw, AppleSignInNonce.make().raw)
    }

    func testWithoutAServerNothingIsSentAndEverythingSaysSo() async {
        let account = CloudAccount(config: nil, store: NoSessions())
        do {
            _ = try await account.accessToken()
            XCTFail("No server")
        } catch {
            XCTAssertEqual(error as? CloudError, .notConfigured)
        }
        let signedIn = await account.isSignedIn
        XCTAssertFalse(signedIn)
    }

    func testRemoteOfferIsAnOptionalInfoAlert() {
        let offer = BoxAlerts.remoteOffer
        XCTAssertEqual(offer.tone, .info)
        XCTAssertTrue(offer.dismissible)
        XCTAssertEqual(offer.action, .turnOnRemote)
        XCTAssertEqual(offer.action?.title, "Turn on")
    }

    func testOlderSavedPairingsStillLoadWithRemoteOff() throws {
        let saved = #"{"deviceID":"\#(UUID().uuidString)","deviceName":"Pi","host":"sparc.local","port":8766,"setupKey":"\#(String(repeating: "0", count: 64))"}"#
        let paired = try JSONDecoder().decode(PairedController.self, from: Data(saved.utf8))
        XCTAssertNil(paired.remoteBoxID)
    }
}

// MARK: - Accounts

private final class StubServer: URLProtocol {
    nonisolated(unsafe) static var answer: ((URLRequest, Data) -> (Int, String))?
    nonisolated(unsafe) static var seen: [(URLRequest, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Self.seen.append((request, body))
        let (status, text) = Self.answer?(request, body) ?? (500, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class MemorySessions: CloudSessionStore, @unchecked Sendable {
    var saved: CloudSession?
    init(_ session: CloudSession? = nil) { saved = session }
    func load() -> CloudSession? { saved }
    func save(_ session: CloudSession?) { saved = session }
}

private func stubbedAccount(_ sessions: MemorySessions) throws -> CloudAccount {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubServer.self]
    let config = try XCTUnwrap(CloudConfig(url: "https://abcdefghijklmnopqrst.supabase.co", apiKey: "sb_publishable_abcdefghijklmnop"))
    return CloudAccount(config: config, store: sessions, http: URLSession(configuration: configuration),
                        now: { Date(timeIntervalSince1970: 1_800_000_000) })
}

private func json(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

final class CloudAccountTests: XCTestCase {
    override func setUp() { StubServer.seen = []; StubServer.answer = nil }

    func testProfileNeedsANameAndAPlausiblePhoneNumber() {
        XCTAssertEqual(CloudProfile.clean(name: "  Het  ", phone: ""), CloudProfile(name: "Het", phone: nil))
        XCTAssertEqual(CloudProfile.clean(name: "Het", phone: " +1 (312) 555-0100 "), CloudProfile(name: "Het", phone: "+1 (312) 555-0100"))
        XCTAssertNil(CloudProfile.clean(name: "   ", phone: ""))
        XCTAssertNil(CloudProfile.clean(name: String(repeating: "a", count: 61), phone: ""))
        XCTAssertNil(CloudProfile.clean(name: "Het", phone: "call me"))
        XCTAssertNil(CloudProfile.clean(name: "Het", phone: "12-34"))
    }

    func testContinueWithAppleCreatesTheSessionAndKeepsIt() async throws {
        let sessions = MemorySessions()
        let account = try stubbedAccount(sessions)
        StubServer.answer = { request, _ in
            (200, #"{"access_token":"a1","refresh_token":"r1","expires_in":3600,"user":{"id":"u1","email":"x@privaterelay.appleid.com"}}"#)
        }
        let session = try await account.signInWithApple(idToken: "apple.jwt", rawNonce: "raw")
        XCTAssertEqual(session.userID, "u1")
        XCTAssertEqual(sessions.saved?.refreshToken, "r1")
        let (request, body) = try XCTUnwrap(StubServer.seen.first)
        XCTAssertEqual(request.url?.absoluteString, "https://abcdefghijklmnopqrst.supabase.co/auth/v1/token?grant_type=id_token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "The publishable key is not a bearer token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_abcdefghijklmnop")
        XCTAssertEqual(json(body)["provider"] as? String, "apple")
        XCTAssertEqual(json(body)["id_token"] as? String, "apple.jwt")
        XCTAssertEqual(json(body)["nonce"] as? String, "raw")
    }

    func testProfileAndPhoneAreSavedAsTheSignedInOwner() async throws {
        let session = CloudSession(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1_800_003_600), userID: "u1")
        let account = try stubbedAccount(MemorySessions(session))
        StubServer.answer = { _, _ in (204, "") }
        try await account.saveProfile(CloudProfile(name: "Het", phone: nil))
        try await account.registerPhone(PhoneRegistration(installation: "i1", name: "iPhone", appVersion: "0.3.2", pushToken: "ab",
                                                          sandbox: true, boxDevices: ["d1"]))
        XCTAssertEqual(StubServer.seen.count, 2)
        let (profile, profileBody) = StubServer.seen[0]
        XCTAssertTrue(profile.url?.path.hasSuffix("/rpc/save_profile") == true)
        XCTAssertEqual(profile.value(forHTTPHeaderField: "Authorization"), "Bearer a1")
        XCTAssertEqual(json(profileBody)["full_name"] as? String, "Het")
        XCTAssertTrue(json(profileBody)["phone_number"] is NSNull)
        let phone = json(StubServer.seen[1].1)
        XCTAssertEqual(phone["install"] as? String, "i1")
        XCTAssertEqual(phone["token"] as? String, "ab")
        XCTAssertEqual(phone["sandbox"] as? Bool, true)
        XCTAssertEqual(phone["boxes"] as? [String], ["d1"])
    }

    func testMessagesDecodeAndARejectedSignInSignsOut() async throws {
        let session = CloudSession(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1_800_003_600), userID: "u1")
        let sessions = MemorySessions(session)
        let account = try stubbedAccount(sessions)
        StubServer.answer = { _, _ in
            (200, #"[{"id":"n1","box_device":null,"title":"Charging didn’t start","body":"Check your Tesla","level":"warning","created_at":"2026-12-14T15:00:00.123456+00:00"}]"#)
        }
        let notes = try await account.notifications()
        XCTAssertEqual(notes.map(\.title), ["Charging didn’t start"])
        XCTAssertEqual(notes.first?.level, "warning")
        XCTAssertNotNil(notes.first?.createdAt)

        StubServer.answer = { _, _ in (401, #"{"message":"JWT expired"}"#) }
        do {
            _ = try await account.notifications()
            XCTFail("A rejected sign-in must sign out")
        } catch {
            XCTAssertEqual(error as? CloudError, .signedOut)
        }
        XCTAssertNil(sessions.saved)
    }

    func testABusyServerDoesNotSignOutAndSignOutIsThisIPhoneOnly() async throws {
        let session = CloudSession(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1_800_000_030), userID: "u1")
        let sessions = MemorySessions(session)
        let account = try stubbedAccount(sessions)
        StubServer.answer = { _, _ in (503, #"{"message":"busy"}"#) }  // the renewal (token runs out in 30 s) fails
        do {
            _ = try await account.boxes()
            XCTFail("expected a server error")
        } catch {
            XCTAssertNotEqual(error as? CloudError, .signedOut)
        }
        XCTAssertEqual(sessions.saved?.refreshToken, "r1", "A busy server must not sign the owner out")

        StubServer.seen = []
        StubServer.answer = { _, _ in (204, "") }
        await account.signOut()
        XCTAssertEqual(StubServer.seen.first?.0.url?.query, "scope=local")
        XCTAssertNil(sessions.saved)
    }

    func testARejectedTokenIsRenewedOnceAndRetried() async throws {
        let session = CloudSession(accessToken: "old", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1_800_003_600), userID: "u1")
        let sessions = MemorySessions(session)
        let account = try stubbedAccount(sessions)
        StubServer.answer = { request, _ in
            if request.url?.query == "grant_type=refresh_token" {
                return (200, #"{"access_token":"new","refresh_token":"r2","expires_in":3600,"user":{"id":"u1"}}"#)
            }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer new" ? (200, "[]") : (401, #"{"message":"JWT expired"}"#)
        }
        let boxes = try await account.boxes()
        XCTAssertTrue(boxes.isEmpty)
        XCTAssertEqual(sessions.saved?.accessToken, "new")
        XCTAssertEqual(StubServer.seen.count, 3)
    }

    func testAccountOfferIsOptional() {
        XCTAssertEqual(BoxAlerts.accountOffer.action, .createAccount)
        XCTAssertEqual(BoxAlerts.accountOffer.action?.title, "Sign in")
        XCTAssertTrue(BoxAlerts.accountOffer.dismissible)
        XCTAssertEqual(BoxAlerts.accountOffer.tone, .info)
    }
}

private final class NoSessions: CloudSessionStore, @unchecked Sendable {
    func load() -> CloudSession? { nil }
    func save(_ session: CloudSession?) {}
}
