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
