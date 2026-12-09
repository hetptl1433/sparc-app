import XCTest
@testable import SPARC

/// First-run setup: your name (this iPhone only), home from its address (kept on the Pi), and what the Tesla
/// already knows (its charge limit, departure time and own Scheduled Charging).
final class OwnerSetupTests: XCTestCase {
    func testTheNameIsTidiedAndGreetsWithTheFirstName() {
        XCTAssertEqual(OwnerName.clean("  Het   Patel \n"), "Het Patel")
        XCTAssertEqual(OwnerName.first(" Het Patel"), "Het")
        XCTAssertNil(OwnerName.clean("   "))
        XCTAssertNil(OwnerName.first(""))
        XCTAssertEqual(OwnerName.clean(String(repeating: "a", count: 90))?.count, OwnerName.maxLength)
    }

    func testAnIPhoneSetUpBeforeThisVersionIsAskedItsNameAndHomeOnce() {
        func shows(done: Bool, aboutYou: Bool, demo: Bool = false, paired: Bool = true) -> Bool {
            OnboardingState.showsCatchUp(done: done, aboutYou: aboutYou, demo: demo, paired: paired, arguments: [])
        }
        XCTAssertTrue(shows(done: true, aboutYou: false), "set up before: ask once")
        XCTAssertFalse(shows(done: true, aboutYou: true), "already asked")
        XCTAssertFalse(shows(done: false, aboutYou: false), "first-time setup asks instead")
        XCTAssertFalse(shows(done: true, aboutYou: false, demo: true))
        XCTAssertFalse(shows(done: true, aboutYou: false, paired: false))
        XCTAssertTrue(OnboardingState.showsCatchUp(done: false, aboutYou: true, demo: false, paired: false,
                                                   arguments: ["--uitesting", "--catch-up"]))
        XCTAssertFalse(OnboardingState.showsCatchUp(done: true, aboutYou: false, demo: false, paired: true,
                                                    arguments: ["--uitesting"]))
    }

    func testStartingOverForANewOwnerForgetsTheNameAndShowsWelcome() {
        let name = "sparc.tests.startOver.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: OnboardingState.doneKey)
        defaults.set(true, forKey: OnboardingState.startedKey)
        defaults.set(true, forKey: OnboardingState.aboutYouKey)
        defaults.set("Het", forKey: OwnerName.key)
        OnboardingState.startOver(defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: OnboardingState.doneKey))
        XCTAssertFalse(defaults.bool(forKey: OnboardingState.startedKey))
        XCTAssertFalse(defaults.bool(forKey: OnboardingState.aboutYouKey))
        XCTAssertNil(defaults.string(forKey: OwnerName.key))
        XCTAssertTrue(OnboardingState.shows(done: defaults.bool(forKey: OnboardingState.doneKey), demo: false, arguments: []))
        // An old box answers the new-owner reset as if its confirmation were missing: the owner is told to update it.
        let refused = NewOwnerReset.explain(ControllerConnectionError.unavailable("Confirm the reset to erase SPARC's settings."))
        XCTAssertEqual(refused.localizedDescription, ControllerAccountRequest.newOwnerUpdate)
        XCTAssertEqual(NewOwnerReset.explain(ControllerConnectionError.timeout).localizedDescription,
                       ControllerConnectionError.timeout.localizedDescription)
        XCTAssertEqual(ControllerAccountRequest.newOwnerBody, ["confirm": .string("new-owner")])
    }

    func testAHomeIsSentAsCoordinatesWithItsAddress() throws {
        let place = HomePlace(latitude: 41.8789, longitude: -87.6359, label: " 233 S Wacker Dr,\n Chicago, IL ")
        XCTAssertNoThrow(try place.validate())
        XCTAssertEqual(place.body, ["latitude": .number(41.8789), "longitude": .number(-87.6359),
                                    "label": .string("233 S Wacker Dr, Chicago, IL")])
        XCTAssertEqual(HomePlace(latitude: 0, longitude: 0, label: "  ").body.keys.sorted(), ["latitude", "longitude"])
        XCTAssertEqual(HomePlace(latitude: 0, longitude: 0, label: String(repeating: "x", count: 300)).cleanLabel?.count, 120)
        XCTAssertThrowsError(try HomePlace(latitude: 91, longitude: 0).validate())
        XCTAssertThrowsError(try HomePlace(latitude: .nan, longitude: 0).validate())
        XCTAssertTrue(HomeRequest.isOlderPiRefusal("Set or forget the Tesla home without extra fields."))
        XCTAssertFalse(HomeRequest.isOlderPiRefusal("Select a Tesla vehicle first."))
    }

    func testThePisHomeAndTheCarsOwnScheduleDecode() throws {
        let home = try ControllerJSON.decoder.decode(ControllerConnections.Tesla.Home.self,
                                                     from: Data(#"{"source":"address","label":"233 S Wacker Dr","setAt":"2026-11-29T23:10:00Z"}"#.utf8))
        XCTAssertEqual(home, .init(source: "address", label: "233 S Wacker Dr"))
        let schedule = try ControllerJSON.decoder.decode(ControllerConnections.Tesla.ChargeState.CarSchedule.self,
                                                         from: Data(#"{"chargingMode":"startAt","startMinutes":1380,"departureMinutes":null}"#.utf8))
        XCTAssertEqual(schedule, .init(chargingMode: "startAt", startMinutes: 1380, departureMinutes: nil))
    }

    func testSetupFillsInWhatTheTeslaKnows() {
        var reading = ControllerConnections.Tesla.ChargeState(batteryPercent: 71, pluggedIn: true, powerKW: 0, state: "paused",
                                                              updatedAt: .now, vehicleName: "CYR", source: "TeslaFleetAPI",
                                                              timestampSource: "vehicle", stale: false, targetPercent: 93)
        reading.carSchedule = .init(chargingMode: "departBy", startMinutes: nil, departureMinutes: 450)
        var tesla = ControllerConnections.Tesla(configured: true, authorized: true, status: "connected", vehicleName: "CYR",
                                                error: nil, vehicleId: "1", vehicles: [], keyPairingURL: nil, commandsReady: true,
                                                keyPaired: true, chargeState: reading)
        var facts = TeslaSetupFacts(tesla)
        XCTAssertEqual(facts.carName, "CYR")
        XCTAssertEqual(facts.limitPercent, 93)
        XCTAssertEqual(facts.targetChoice, 90)
        XCTAssertEqual(facts.departureMinutes, 450)
        XCTAssertEqual(facts.ownSchedule, "departBy")
        XCTAssertFalse(facts.isEmpty)
        tesla.chargeState?.carSchedule = .init(chargingMode: "off", startMinutes: nil, departureMinutes: nil)
        tesla.chargeState?.targetPercent = nil
        facts = TeslaSetupFacts(tesla)
        XCTAssertNil(facts.ownSchedule)
        XCTAssertTrue(facts.isEmpty)
        XCTAssertTrue(TeslaSetupFacts(nil).isEmpty)
    }

    #if DEBUG
    @MainActor
    func testSavingAHomeFromItsAddressReachesThePi() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "OwnerSetupTests.\(UUID().uuidString)"))
        let fixture = HistoryInterfaceFixture(teslaCar: "5YJ3E1EA0PF000000,model3,PearlWhite,Pinwheel18", teslaRoutine: true,
                                              teslaOptions: ["location-off", "no-home"])
        let store = AppStore(defaults: defaults, client: fixture, now: { HistoryInterfaceFixture.now }, arguments: [],
                             controllerID: { "interface-test" }, controllerNameProvider: { nil })
        await store.refresh()
        XCTAssertEqual(store.connections?.tesla.homeSet, false)
        XCTAssertEqual(store.connections?.tesla.permissions?.location, false)
        await store.saveTeslaHome(HomePlace(latitude: 41.8789, longitude: -87.6359, label: "233 S Wacker Dr, Chicago"))
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.connections?.tesla.homeSet, true)
        XCTAssertEqual(store.connections?.tesla.home, .init(source: "address", label: "233 S Wacker Dr, Chicago"))
        XCTAssertNil(store.connections?.tesla.chargeState?.atHome, "without Location SPARC still can't tell")
        // Where the car is now needs Location.
        await store.saveTeslaHome(nil)
        XCTAssertNotNil(store.errorMessage)
        await store.saveTeslaHome(HomePlace(latitude: 200, longitude: 0))
        XCTAssertEqual(store.errorMessage, HomeRequest.Problem.place.errorDescription)
    }
    #endif
}

/// Connection icon checks and Find plugs: what a test owner sees when setting SPARC up alone.
final class SetupCheckTests: XCTestCase {
    private func connections(teslaConfigured: Bool = true, authorized: Bool = false, vehicleId: String? = nil,
                             keyPaired: Bool? = nil, plugAddress: String? = nil, plugVerified: Bool? = nil) -> ControllerConnections {
        var tesla = ControllerConnections.Tesla(configured: teslaConfigured, authorized: authorized, status: "x", vehicleName: nil,
                                                error: nil, vehicleId: vehicleId, vehicles: [], keyPairingURL: nil,
                                                commandsReady: nil, chargeState: nil)
        tesla.keyPaired = keyPaired
        var plug = ControllerConnections.SmartPlug(address: plugAddress, vehicleSource: .virtual, status: "x")
        plug.verified = plugVerified
        return ControllerConnections(revision: 1, mode: .virtual, activeMode: .virtual,
                                     virtual: .init(model: .cybertruck, batteryPercent: 40, pluggedIn: true),
                                     smartPlug: plug, tesla: tesla)
    }

    private func states(_ items: [SetupCheck]) -> [String: SetupCheck.State] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.state) })
    }

    func testANewOwnerIsToldToConnectTheBoxFirst() {
        let items = SetupCheck.items(paired: false, reachable: false, boxName: nil, transport: "Bluetooth",
                                     connections: nil, connectionsStale: false)
        XCTAssertEqual(items.map(\.id), ["box", "tesla", "plug"])
        XCTAssertEqual(items[0].fix, .box)
        XCTAssertTrue(items[0].detail.contains("0000"))
        XCTAssertEqual(states(items), ["box": .todo, "tesla": .waiting, "plug": .optional])
    }

    func testTeslaStepsGoSignInThenCarThenApprovalThenReady() {
        func tesla(_ value: ControllerConnections) -> SetupCheck {
            SetupCheck.items(paired: true, reachable: true, boxName: "SPARC-AEE2", transport: "Bluetooth",
                             connections: value, connectionsStale: false)[1]
        }
        XCTAssertEqual(tesla(connections(teslaConfigured: false)).fix, nil)
        XCTAssertTrue(tesla(connections(teslaConfigured: false)).detail.contains("no Tesla setup"))
        XCTAssertEqual(tesla(connections()).detail, "Sign in to Tesla.")
        XCTAssertEqual(tesla(connections(authorized: true)).detail, "Signed in. Choose your car.")
        XCTAssertTrue(tesla(connections(authorized: true, vehicleId: "1", keyPaired: false)).detail.contains("Approve SPARC"))
        let ready = tesla(connections(authorized: true, vehicleId: "1", keyPaired: true))
        XCTAssertEqual(ready.state, .ok)
        XCTAssertEqual(ready.fix, .tesla)
    }

    func testThePlugIsOptionalUntilSavedAndThenMustAnswer() {
        func plug(_ value: ControllerConnections) -> SetupCheck {
            SetupCheck.items(paired: true, reachable: true, boxName: "SPARC-AEE2", transport: "Wi-Fi",
                             connections: value, connectionsStale: false)[2]
        }
        XCTAssertEqual(plug(connections()).state, .optional)
        XCTAssertEqual(plug(connections(plugAddress: "192.168.1.50", plugVerified: false)).state, .todo)
        XCTAssertEqual(plug(connections(plugAddress: "192.168.1.50", plugVerified: true)).state, .ok)
        let all = SetupCheck.items(paired: true, reachable: true, boxName: "SPARC-AEE2", transport: "Wi-Fi",
                                   connections: connections(authorized: true, vehicleId: "1", keyPaired: true),
                                   connectionsStale: false)
        XCTAssertEqual(all[0].detail, "Connected · SPARC-AEE2 over Wi-Fi")
    }

    func testWiFiLineShowsOnlyWhatTheBoxReported() {
        func items(_ wifi: ControllerStatus.WiFi?, clock: TimeInterval? = nil) -> [SetupCheck] {
            SetupCheck.items(paired: true, reachable: true, boxName: "SPARC-AEE2", transport: "Bluetooth",
                             connections: connections(), connectionsStale: false, wifi: wifi, clockOffset: clock)
        }
        XCTAssertFalse(items(nil).map(\.id).contains("wifi"))
        let on = items(.init(connected: true, ssid: "Home", canSetUp: false))
        XCTAssertEqual(on.map(\.id), ["box", "wifi", "tesla", "plug"])
        XCTAssertEqual(on[1].state, .ok)
        XCTAssertEqual(on[1].detail, "On Home")
        XCTAssertEqual(on[1].fix, .wifi)
        // An older box says "connected" with no network when no Wi-Fi is in reach.
        let unnamed = items(.init(connected: true, ssid: nil, canSetUp: false))[1]
        XCTAssertEqual(unnamed.state, .todo)
        XCTAssertTrue(unnamed.detail.contains("Not on Wi-Fi"))
        let noInternet = items(.init(connected: true, ssid: "Home", canSetUp: false), clock: 3_600)[1]
        XCTAssertEqual(noInternet.state, .todo)
        XCTAssertTrue(noInternet.detail.contains("no internet"))
        // Not paired: no Wi-Fi line at all.
        XCTAssertFalse(SetupCheck.items(paired: false, reachable: false, boxName: nil, transport: "Bluetooth", connections: nil,
                                        connectionsStale: false, wifi: .init(connected: false, ssid: nil, canSetUp: true))
            .map(\.id).contains("wifi"))
    }

    func testAnUnreachableBoxWaitsAndHidesItsLastSavedState() {
        let items = SetupCheck.items(paired: true, reachable: false, boxName: "SPARC-AEE2", transport: "Bluetooth",
                                     connections: connections(authorized: true), connectionsStale: true)
        XCTAssertEqual(states(items), ["box": .waiting, "tesla": .waiting, "plug": .optional])
        XCTAssertTrue(items[0].detail.contains("SPARC-AEE2"))
    }

    func testFoundPlugsDecodeFromTheBoxReply() throws {
        let body: [String: WireValue] = ["plugs": .array([
            .object(["address": .string("192.168.1.50"), "deviceId": .string("shellyplugusg4-abc"), "model": .string("S4PL-00116US"),
                     "deviceName": .string("Shelly Plug US Gen4"), "name": .null, "authRequired": .bool(true), "supported": .bool(true)]),
            .object(["address": .string("192.168.1.40"), "deviceId": .string("shelly1-x"), "model": .string("S3SW-001X16EU"),
                     "deviceName": .string("Mini1G3"), "name": .string("Porch"), "authRequired": .bool(false), "supported": .bool(false)]),
        ])]
        let plugs = try FoundSmartPlugs.decode(body)
        XCTAssertEqual(plugs.map(\.address), ["192.168.1.50", "192.168.1.40"])
        XCTAssertEqual(plugs[0].title, "Shelly Plug US Gen4")
        XCTAssertEqual(plugs[1].title, "Porch")
        XCTAssertTrue(plugs[0].authRequired)
        XCTAssertFalse(plugs[1].supported)
    }
}
