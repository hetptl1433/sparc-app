import XCTest
@testable import SPARC

final class SnapshotValidationTests: XCTestCase {
    private let presentationNow = Date(timeIntervalSince1970: 1_800_000_000)

    private func presentationSnapshot(_ state: ChargeState) -> ChargeSnapshot {
        var snapshot = ChargeSnapshot.demo(now: presentationNow)
        snapshot.state = state
        snapshot.powerKW = state == .charging ? 11.5 : 0
        snapshot.windowStart = presentationNow.addingTimeInterval(3600)
        snapshot.windowEnd = presentationNow.addingTimeInterval(7200)
        return snapshot
    }

    func testAdaptiveTeslaPlanKeepsBothTargetsAndValidatesTheEffectiveGoal() throws {
        var snapshot = presentationSnapshot(.charging)
        XCTAssertNil(snapshot.teslaLimitPercent)
        snapshot.virtualCar = false
        snapshot.source = "TeslaFleetAPI"
        snapshot.manualOnly = false
        snapshot.scheduleAvailable = true
        snapshot.targetPercent = 80
        snapshot.requestedTargetPercent = 85
        snapshot.teslaLimitPercent = 80
        snapshot.planningPowerKW = 7.04
        snapshot.planningPowerSource = "measured"
        snapshot.planningAmps = 32
        snapshot.planningVoltage = 220
        snapshot.wakeAllowed = false
        let bytes = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ChargeSnapshot.self, from: bytes)
        XCTAssertEqual(decoded, snapshot)
        try decoded.validate()
        snapshot.targetPercent = 85
        XCTAssertThrowsError(try snapshot.validate())
        snapshot.requestedTargetPercent = 80
        snapshot.teslaLimitPercent = 90
        snapshot.targetPercent = 80
        try snapshot.validate()
        snapshot.planningPowerKW = -1
        XCTAssertThrowsError(try snapshot.validate())
        snapshot.planningPowerKW = nil
        snapshot.teslaLimitPercent = nil
        try snapshot.validate()
    }

    func testPlannerMetadataRoundTripsAndOlderSnapshotsRemainCompatible() throws {
        var snapshot = presentationSnapshot(.waiting)
        snapshot.smartCharging = true
        snapshot.plannerReason = "before_window"
        snapshot.nextChargeAt = presentationNow.addingTimeInterval(5400)
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ChargeSnapshot.self, from: encoded)
        XCTAssertEqual(decoded, snapshot)
        try decoded.validate()

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in ["smartCharging", "plannerReason", "nextChargeAt"] { legacy.removeValue(forKey: key) }
        let older = try JSONDecoder().decode(ChargeSnapshot.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(older.smartCharging)
        XCTAssertNil(older.plannerReason)
        XCTAssertNil(older.nextChargeAt)
        XCTAssertEqual(older.state, .waiting)
        try older.validate()
    }

    func testChargeForecastDecodesPartialWindowsNegativePricesAndUnknownHours() throws {
        let data = Data("""
        {
          "generatedAt": "2026-12-12T04:45:00.123456Z",
          "dayEnd": "2026-12-12T06:00:00Z",
          "includesDelivery": true,
          "hours": [
            {"start": "2026-12-12T04:00:00Z", "priceCents": -1.25},
            {"start": "2026-12-12T05:00:00Z", "priceCents": null}
          ],
          "planUpdatedAt": "2026-12-12T04:45:00Z",
          "reason": "price_plan",
          "manualState": null,
          "plannedCostUSD": -0.02,
          "intervals": [{"start": "2026-12-12T04:45:00.123456Z", "end": "2026-12-12T04:55:00Z"}]
        }
        """.utf8)
        var forecast = try ControllerJSON.decoder.decode(ControllerChargeForecast.self, from: data)
        try forecast.validate()
        XCTAssertEqual(forecast.hours[0].priceCents, -1.25)
        XCTAssertNil(forecast.hours[1].priceCents)
        XCTAssertEqual(forecast.intervals[0].start, forecast.generatedAt)
        XCTAssertNil(forecast.comparison)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["comparison"] = ["energyKWh": 7.0, "deadline": "2026-12-12T14:00:00Z",
                              "plannedCostUSD": -0.02, "fixedPriceCostUSD": 0.59, "fixedStartStatus": "missing"]
        let withComparison = try ControllerJSON.decoder.decode(ControllerChargeForecast.self, from: JSONSerialization.data(withJSONObject: json))
        try withComparison.validate()
        XCTAssertEqual(withComparison.comparison?.fixedPriceCostUSD, 0.59)
        XCTAssertNil(withComparison.comparison?.fixedStartCostUSD)
        XCTAssertNil(forecast.lastDecision)
        XCTAssertNil(forecast.measuredPower)
        json["lastDecision"] = ["code": "start_while_awake", "at": "2026-12-12T04:35:00Z"]
        json["measuredPower"] = ["powerKW": 7.04, "at": "2026-12-12T04:44:00Z"]
        var observed = try ControllerJSON.decoder.decode(ControllerChargeForecast.self, from: JSONSerialization.data(withJSONObject: json))
        try observed.validate()
        XCTAssertTrue(observed.lastDecision?.explanation?.contains("awake") == true)
        XCTAssertEqual(observed.measuredPower?.powerKW, 7.04)
        observed.lastDecision?.code = "unknown"
        XCTAssertNil(observed.lastDecision?.explanation)
        observed.measuredPower?.at = observed.generatedAt.addingTimeInterval(-901)
        XCTAssertThrowsError(try observed.validate())
        observed.measuredPower = nil
        observed.lastDecision?.at = observed.generatedAt.addingTimeInterval(1)
        XCTAssertThrowsError(try observed.validate())
        forecast.intervals[0].end = forecast.dayEnd.addingTimeInterval(1)
        XCTAssertThrowsError(try forecast.validate())
    }

    func testChargingPresentationUsesActualStateDespiteFutureOptimizerPlan() {
        var snapshot = presentationSnapshot(.charging)
        snapshot.smartCharging = true
        snapshot.plannerReason = "before_window"
        snapshot.nextChargeAt = presentationNow.addingTimeInterval(5400)
        snapshot.control = ControllerControl(sequence: 1, operation: "charge_now", updatedAt: presentationNow,
                                             clientId: nil, clientName: nil)
        let presentation = ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true, now: presentationNow)
        XCTAssertEqual(presentation.title, "Charging now")
        XCTAssertFalse(presentation.canChargeNow)
        XCTAssertTrue(presentation.canResumeSmartPlan)
        XCTAssertFalse(presentation.detail(startTime: "10:30 PM").localizedCaseInsensitiveContains("waiting"))
    }

    func testOptimizerWaitingExplainsItsNextStartWithoutOfferingPause() {
        var snapshot = presentationSnapshot(.waiting)
        snapshot.smartCharging = true
        snapshot.nextChargeAt = presentationNow.addingTimeInterval(5400)
        let presentation = ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true, now: presentationNow)
        XCTAssertEqual(presentation.title, "Waiting for a better time")
        XCTAssertEqual(presentation.plannedStart, snapshot.nextChargeAt)
        XCTAssertTrue(presentation.canChargeNow)
        XCTAssertFalse(presentation.canResumeSmartPlan)
        XCTAssertTrue(presentation.detail(startTime: "10:30 PM").contains("Waiting for better charging hours."))
        XCTAssertTrue(presentation.detail(startTime: "10:30 PM").contains("10:30 PM"))
    }

    func testWaitingWithoutScheduleDoesNotInventAStartTime() {
        let presentation = ChargingPresentation(snapshot: presentationSnapshot(.waiting), mode: .smart,
                                                hasSchedule: false, now: presentationNow)
        XCTAssertEqual(presentation.title, "Ready to charge")
        XCTAssertNil(presentation.plannedStart)
        XCTAssertTrue(presentation.canChargeNow)
        XCTAssertTrue(presentation.detail(startTime: nil).contains("No charging window is scheduled."))
        XCTAssertFalse(presentation.detail(startTime: nil).localizedCaseInsensitiveContains("starts at"))
    }

    func testFixedScheduleUsesScheduledWaitingCopy() {
        let snapshot = presentationSnapshot(.waiting)
        let presentation = ChargingPresentation(snapshot: snapshot, mode: .fixed, hasSchedule: true, now: presentationNow)
        XCTAssertEqual(presentation.title, "Waiting for scheduled start")
        XCTAssertEqual(presentation.plannedStart, snapshot.windowStart)
        XCTAssertTrue(presentation.detail(startTime: "10:00 PM").contains("10:00 PM"))
    }

    func testPresentationActionsFollowAllCanonicalStates() {
        let cases: [(ChargeState, String, Bool)] = [
            (.waiting, "Waiting for a better time", true), (.charging, "Charging now", false),
            (.paused, "Paused", true), (.complete, "Target reached", false),
        ]
        for (state, title, canChargeNow) in cases {
            var snapshot = presentationSnapshot(state)
            snapshot.smartCharging = true
            let presentation = ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true, now: presentationNow)
            XCTAssertEqual(presentation.title, title, "Wrong title for \(state)")
            XCTAssertEqual(presentation.canChargeNow, canChargeNow, "Wrong action for \(state)")
            XCTAssertEqual(presentation.canResumeSmartPlan, state == .charging)
        }
        for state in [ChargeState.unplugged, .offline] {
            let presentation = ChargingPresentation(snapshot: presentationSnapshot(state), mode: .smart,
                                                    hasSchedule: true, now: presentationNow)
            XCTAssertFalse(presentation.canChargeNow)
            XCTAssertFalse(presentation.canResumeSmartPlan)
        }
    }

    func testSmartPlanChoiceRequiresSmartChargingAndCurrentChargingState() {
        var snapshot = presentationSnapshot(.charging)
        snapshot.control = ControllerControl(sequence: 1, operation: "charge_now", updatedAt: presentationNow,
                                             clientId: nil, clientName: nil)
        XCTAssertFalse(ChargingPresentation(snapshot: snapshot, mode: .fixed, hasSchedule: true,
                                            now: presentationNow).canResumeSmartPlan)
        snapshot.smartCharging = true
        snapshot.control?.operation = "resume"
        XCTAssertTrue(ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true,
                                           now: presentationNow).canResumeSmartPlan)
        snapshot.control?.operation = "charge_now"
        snapshot.state = .waiting
        XCTAssertFalse(ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true,
                                            now: presentationNow).canResumeSmartPlan)
    }

    func testCalendarSyncAuditMarkerCannotHideSmartPlanChoiceDuringACharge() {
        var snapshot = presentationSnapshot(.charging)
        snapshot.smartCharging = true
        snapshot.plannerReason = "before_window"
        snapshot.nextChargeAt = presentationNow.addingTimeInterval(3600)
        snapshot.control = ControllerControl(sequence: 69, operation: "charge_now", updatedAt: presentationNow,
                                             clientId: nil, clientName: nil)
        let before = ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true, now: presentationNow)
        snapshot.control?.operation = "set_sleep_windows"
        snapshot.control?.sequence = 70
        let after = ChargingPresentation(snapshot: snapshot, mode: .smart, hasSchedule: true, now: presentationNow)
        XCTAssertEqual(after.title, "Charging now")
        XCTAssertTrue(before.canResumeSmartPlan)
        XCTAssertTrue(after.canResumeSmartPlan)
        XCTAssertEqual(after.detail(startTime: nil), before.detail(startTime: nil))
        XCTAssertEqual(after.plannedStart, before.plannedStart)
    }

    func testDemoStartsWaitingWithUnlitCarAndNoChargingPower() throws {
        let snapshot = ChargeSnapshot.demo()
        try snapshot.validate()
        XCTAssertEqual(snapshot.state, .waiting)
        XCTAssertEqual(snapshot.powerKW, 0)
        XCTAssertEqual(snapshot.batteryPercent, 40)
        XCTAssertEqual(snapshot.targetPercent, 80)
    }

    func testInvalidTelemetryIsRejected() {
        let invalidMutations: [(inout ChargeSnapshot) -> Void] = [
            { $0.batteryPercent = -1 }, { $0.batteryPercent = 101 },
            { $0.targetPercent = 101 }, { $0.powerKW = -.infinity },
            { $0.energyKWh = -1 }, { $0.monthlySavings = .nan },
            { $0.currentRateCents = .infinity }, { $0.remainingMinutes = -1 },
            { $0.remainingMinutes = 10081 }, { $0.vehicleName = "  " },
            { $0.vehicleName = String(repeating: "a", count: 129) },
            { $0.windowEnd = $0.windowStart.addingTimeInterval(-1) },
            { $0.readyBy = Date(timeIntervalSince1970: .nan) },
            { $0.updatedAt = Date(timeIntervalSince1970: .infinity) },
        ]
        for (index, mutate) in invalidMutations.enumerated() {
            var snapshot = ChargeSnapshot.demo()
            mutate(&snapshot)
            XCTAssertThrowsError(try snapshot.validate(), "Mutation \(index) was accepted")
        }
    }

    func testNegativeElectricityPriceIsValid() throws {
        var snapshot = ChargeSnapshot.demo()
        snapshot.currentRateCents = -2.5
        try snapshot.validate()
    }

    func testUnknownChargeStateDoesNotDecodeAsWaiting() throws {
        let data = try JSONEncoder().encode(ChargeSnapshot.demo())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["state"] = "telemetry-unavailable"
        let changed = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try JSONDecoder().decode(ChargeSnapshot.self, from: changed))
    }

    func testControlOnlySnapshotCannotSmuggleSampleTelemetry() throws {
        var snapshot = ChargeSnapshot.disconnected()
        snapshot.controlOnly = true
        snapshot.state = .charging
        try snapshot.validate()
        snapshot.powerKW = 11.5
        XCTAssertThrowsError(try snapshot.validate())
        snapshot.powerKW = 0
        snapshot.batteryPercent = 62
        XCTAssertThrowsError(try snapshot.validate())
    }

    func testSnapshotsWithoutControlOnlyFlagRemainCompatible() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ChargeSnapshot.demo())) as? [String: Any])
        object.removeValue(forKey: "controlOnly")
        let decoded = try JSONDecoder().decode(ChargeSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.controlOnly)
        try decoded.validate()
    }
    func testLegacySnapshotAndSettingsDecodeWithoutVirtualMarkers() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ChargeSnapshot.demo())) as? [String: Any])
        object.removeValue(forKey: "controlOnly")
        object.removeValue(forKey: "virtualCar")
        let snapshot = try JSONDecoder().decode(ChargeSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(snapshot.virtualCar)
        XCTAssertNil(snapshot.controlOnly)
        let settings = try JSONDecoder().decode(ControllerSettings.self,
            from: JSONEncoder().encode(ControllerSettings(weekly: .default, today: nil)))
        XCTAssertNil(settings.virtualCarEnabled)
        try snapshot.validate()
    }

    func testVirtualAndControlOnlyMarkersCannotBothBeTrue() {
        var snapshot = ChargeSnapshot.noVehicle()
        snapshot.virtualCar = true
        XCTAssertThrowsError(try snapshot.validate())
    }

}
