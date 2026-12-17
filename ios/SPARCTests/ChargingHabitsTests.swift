import XCTest
@testable import SPARC

/// The Pi learns when you usually plug in; the iPhone asks at setup and shows the Pi's one question.
final class ChargingHabitsTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T {
        try ControllerJSON.decoder.decode(T.self, from: Data(json.utf8))
    }

    private static let habitsJSON = """
    {"habits":{"answer":{"plugInMinutes":1110,"answeredAt":"2026-11-29T23:10:00.123456Z"},
     "usual":{"weeknight":{"minutes":1125,"toleranceMinutes":60,"plugIns":9,"source":"learned"},
              "weekend":{"minutes":1290,"toleranceMinutes":90,"plugIns":4,"source":"learned"}},
     "plugIns":[{"id":"0123456789ab","at":"2026-11-29T00:31:00Z","exact":true,"minutes":1111,"batteryPercent":61.0,
                 "away":false,"kind":"usual","usualMinutes":1125,"choice":"plan","choiceBy":"auto","keptCharging":false,
                 "unpluggedAt":"2026-11-29T13:40:00Z"},
                {"id":"ba9876543210","at":"2026-11-28T08:02:00Z","exact":false,"minutes":122,"batteryPercent":null,
                 "away":false,"kind":"unusual","usualMinutes":1125,"choice":null,"choiceBy":null,"keptCharging":true,
                 "unpluggedAt":null}],
     "question":null}}
    """

    func testTheHabitsReplyDecodesAndShowsTheLearnedTimes() throws {
        let habits = try decode(Self.habitsJSON, as: ChargingHabitsReply.self).habits
        XCTAssertNoThrow(try habits.validate())
        XCTAssertEqual(habits.answer?.plugInMinutes, 1110)
        XCTAssertEqual(habits.plugInMinutes, 1125)  // what SPARC learned wins over the setup answer
        XCTAssertEqual(habits.usual.weeknight?.learned, true)
        XCTAssertEqual(habits.weekendMinutes, 1290)
        XCTAssertEqual(habits.plugIns.map(\.kind), ["usual", "unusual"])
        XCTAssertNil(habits.plugIns[1].batteryPercent)
    }

    func testAWeekendTimeCloseToWeeknightsIsNotShownTwice() throws {
        var habits = try decode(Self.habitsJSON, as: ChargingHabitsReply.self).habits
        habits.usual.weekend?.minutes = 1140
        XCTAssertNil(habits.weekendMinutes)
        habits.usual.weekend = .init(minutes: 1290, toleranceMinutes: 90, plugIns: 1, source: "answer")
        XCTAssertNil(habits.weekendMinutes)
    }

    func testTheRoutineKeepsYourPlugInAndWeekendTimes() throws {
        // A routine saved before plug-in times decodes, and goes back to the Pi as it was.
        let older = try decode(#"{"targetPercent":80,"departureMinutes":420,"days":[1,2,3,4,5],"enabled":true,"mode":"smart","fixedStartMinutes":60}"#,
                               as: WeeklySchedule.self)
        XCTAssertNil(older.plugInMinutes)
        XCTAssertNil(older.weekend)
        XCTAssertEqual(try WireValue.dictionary(older).keys.sorted(),
                       ["days", "departureMinutes", "enabled", "fixedStartMinutes", "mode", "targetPercent"])

        var routine = older
        routine.days = Set(1...7)
        XCTAssertTrue(routine.offersWeekendTimes)
        routine.weekend = .init(plugInMinutes: 1350, departureMinutes: 600)
        let saved = routine.readyToSave(plugInFallback: 1110)
        XCTAssertEqual(saved.plugInMinutes, 1110, "the plug-in time on screen is saved")
        let body = try WireValue.dictionary(saved)
        XCTAssertEqual(body["plugInMinutes"], .number(1110))
        XCTAssertEqual(body["weekend"], .object(["plugInMinutes": .number(1350), "departureMinutes": .number(600)]))
        XCTAssertEqual(try ControllerJSON.decoder.decode(WeeklySchedule.self, from: ControllerJSON.encoder.encode(saved)), saved)

        routine.plugInMinutes = 1260
        XCTAssertEqual(routine.readyToSave(plugInFallback: 1110).plugInMinutes, 1260)
        // Weekend times only apply with both weekday and weekend mornings.
        routine.days = WeeklySchedule.weekdayMornings
        XCTAssertFalse(routine.offersWeekendTimes)
        XCTAssertNil(routine.readyToSave(plugInFallback: 1110).weekend)
        routine.days = WeeklySchedule.weekendMornings
        XCTAssertNil(routine.readyToSave(plugInFallback: 1110).weekend)

        routine.plugInMinutes = 1440
        XCTAssertThrowsError(try routine.validate())
        routine.plugInMinutes = 1260
        routine.weekend = .init(plugInMinutes: 0, departureMinutes: -15)
        XCTAssertThrowsError(try routine.validate())
    }

    func testAdviceRequiresHistoryFreshBatteryAndReserve() throws {
        let json = """
        {"asOf":"2026-12-18T01:00:00Z","days":14,
         "learned":{"tomorrowPercent":22,"dailyPercent":20.0,"budgetPercent":30,"weeklyKWh":105},
         "advice":{"lowCents":10,"usualCents":3,"batteryPercent":55,"reservePercent":20,
                   "canSkip":true,"observedAt":"2026-12-18T00:55:00Z"}}
        """
        var data = try decode(json, as: ChargingInsights.self)
        try data.validate()
        XCTAssertNotNil(data.currentAdvice(at: data.asOf, battery: 55))
        XCTAssertNil(data.currentAdvice(at: data.asOf, battery: 54))
        XCTAssertNil(data.currentAdvice(at: data.asOf.addingTimeInterval(1800), battery: 55))
        data.days = 13
        XCTAssertThrowsError(try data.validate())
        data.days = 14
        data.advice?.batteryPercent = 49
        XCTAssertThrowsError(try data.validate())
        data.advice?.canSkip = false
        try data.validate()
        XCTAssertEqual(ChargingHabitsRequest.alertBody(vehicle: "123", alert: .weekly, enabled: true),
                       ["vehicleId": .string("123"), "alert": .string("weekly"), "enabled": .bool(true)])
    }

    func testBadMinutesAreRejected() throws {
        var habits = try decode(Self.habitsJSON, as: ChargingHabitsReply.self).habits
        habits.answer?.plugInMinutes = 1440
        XCTAssertThrowsError(try habits.validate())
        XCTAssertThrowsError(try ChargingHabits.body(plugInMinutes: -1))
    }

    func testRequestBodiesMatchThePi() throws {
        XCTAssertEqual(try ChargingHabits.body(plugInMinutes: 1110), ["plugInMinutes": .number(1110)])
        XCTAssertEqual(try ChargingHabits.body(plugInMinutes: nil), ["plugInMinutes": .null])
        XCTAssertEqual(ChargingHabits.answerBody(id: "0123456789ab", choice: .chargeNow),
                       ["id": .string("0123456789ab"), "choice": .string("charge_now")])
        XCTAssertEqual(ChargingChoice.plan.rawValue, "plan")
    }

    func testASnapshotCarriesThePisQuestion() throws {
        var snapshot = ChargeSnapshot.disconnected(now: Date(timeIntervalSince1970: 1_796_000_000))
        snapshot.state = .charging
        let question = ChargingQuestion(id: "0123456789ab", kind: "routine",
                                        pluggedInAt: Date(timeIntervalSince1970: 1_796_000_000),
                                        usualMinutes: 1110, askedAt: Date(timeIntervalSince1970: 1_796_000_060),
                                        decideAt: Date(timeIntervalSince1970: 1_796_000_660))
        snapshot.chargingQuestion = question
        let data = try ControllerJSON.encoder.encode(snapshot)
        let decoded = try ControllerJSON.decoder.decode(ChargeSnapshot.self, from: data)
        XCTAssertEqual(decoded.chargingQuestion, question)
        XCTAssertNoThrow(try decoded.validate())
        XCTAssertFalse(question.isUnusual)
        // An older Pi sends no question at all.
        snapshot.chargingQuestion = nil
        let plain = try ControllerJSON.decoder.decode(ChargeSnapshot.self, from: ControllerJSON.encoder.encode(snapshot))
        XCTAssertNil(plain.chargingQuestion)
        // A malformed question fails the snapshot's check rather than being shown.
        snapshot.chargingQuestion = ChargingQuestion(id: "", kind: "unusual", pluggedInAt: .now, usualMinutes: 5000, askedAt: .now, decideAt: nil)
        XCTAssertThrowsError(try snapshot.validate())
    }

    @MainActor
    func testSavingAndAnsweringGoThroughTheClient() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ChargingHabitsTests.\(UUID().uuidString)"))
        let client = HabitsClient(habits: try decode(Self.habitsJSON, as: ChargingHabitsReply.self).habits)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi-a" })
        await store.refreshChargingHabits()
        XCTAssertEqual(store.chargingHabits?.plugInMinutes, 1125)
        await store.saveChargingHabits(plugInMinutes: 1200)
        XCTAssertNil(store.errorMessage)
        let saved = await client.saved
        XCTAssertEqual(saved, [1200])
        XCTAssertEqual(store.chargingHabits?.answer?.plugInMinutes, 1200)
        await store.saveChargingHabits(plugInMinutes: 2000)
        XCTAssertNotNil(store.errorMessage)
        let savedAfter = await client.saved
        XCTAssertEqual(savedAfter, [1200])
    }

    #if DEBUG
    @MainActor
    func testOnlyUpdatedBoxesEnableInsights() async throws {
        for legacy in [true, false] {
            let fixture = HistoryInterfaceFixture(teslaCar: "5YJ3E1EA0PF000000,model3,PearlWhite,Aero18",
                                                  teslaRoutine: true, teslaOptions: legacy ? ["legacy-habits"] : [])
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "ChargingHabitsTests.\(UUID().uuidString)"))
            let store = AppStore(defaults: defaults, client: fixture, now: { HistoryInterfaceFixture.now },
                                 arguments: [], controllerID: { "interface-test" }, controllerNameProvider: { nil })
            await store.refresh()
            XCTAssertFalse(store.supportsChargingInsights)
            await store.refreshChargingHabits()
            XCTAssertEqual(store.supportsChargingInsights, !legacy)
            await store.saveChargingAlert(.weekly, enabled: true)
            XCTAssertEqual(store.chargingHabits?.alerts?.weekly, legacy ? nil : true)
            await store.saveChargingHabits(plugInMinutes: 1200)
            XCTAssertEqual(store.chargingHabits?.answer?.plugInMinutes, 1200)
        }
    }

    @MainActor
    func testTheInterfaceFixtureAsksItsQuestion() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ChargingHabitsTests.\(UUID().uuidString)"))
        let fixture = HistoryInterfaceFixture(teslaCar: "5YJ3E1EA0PF000000,model3,PearlWhite,Aero18", teslaRoutine: true,
                                              chargingQuestion: "routine")
        let store = AppStore(defaults: defaults, client: fixture, now: { HistoryInterfaceFixture.now }, arguments: [],
                             controllerID: { "interface-test" }, controllerNameProvider: { nil })
        await store.refresh()
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        XCTAssertEqual(store.snapshot.chargingQuestion?.kind, "routine")
        XCTAssertEqual(store.chargingQuestion?.kind, "routine")
    }
    #endif

    @MainActor
    func testAnOlderPiSaysToUpdate() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ChargingHabitsTests.\(UUID().uuidString)"))
        let store = AppStore(defaults: defaults, client: OlderClient(), arguments: [], controllerID: { "pi-a" })
        await store.refreshChargingHabits()
        XCTAssertNil(store.chargingHabits)
        XCTAssertEqual(store.chargingHabitsMessage, ChargingHabitsRequest.updateMessage)
    }
}

private actor HabitsClient: ControllerClient {
    var habits: ChargingHabits
    var saved: [Int?] = []
    init(habits: ChargingHabits) { self.habits = habits }
    func fetchChargingHabits() async throws -> ChargingHabits { habits }
    func saveChargingHabits(plugInMinutes: Int?) async throws -> ChargingHabits {
        saved.append(plugInMinutes)
        habits.answer = plugInMinutes.map { ChargingHabits.Answer(plugInMinutes: $0, answeredAt: nil) }
        return habits
    }
    func fetchSnapshot() async throws -> ChargeSnapshot { .disconnected() }
    func fetchSettings() async throws -> ControllerSettings { ControllerSettings(weekly: .default, today: nil) }
    func saveWeekly(_ value: WeeklySchedule) async throws {}
    func saveToday(_ value: TodayOverride?) async throws {}
    func command(_ command: String) async throws {}
}

private actor OlderClient: ControllerClient {
    func fetchSnapshot() async throws -> ChargeSnapshot { .disconnected() }
    func fetchSettings() async throws -> ControllerSettings { ControllerSettings(weekly: .default, today: nil) }
    func saveWeekly(_ value: WeeklySchedule) async throws {}
    func saveToday(_ value: TodayOverride?) async throws {}
    func command(_ command: String) async throws {}
}
