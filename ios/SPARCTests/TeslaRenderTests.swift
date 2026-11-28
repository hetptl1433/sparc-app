import XCTest
@testable import SPARC

final class TeslaRenderTests: XCTestCase {
    func testTheVinTellsTheModelAndYearWhenTheCarHasNotBeenRead() {
        XCTAssertEqual(TeslaRender.model(carType: nil, vin: "7SAYGDEE5PF000000"), .modelY)
        XCTAssertEqual(TeslaRender.modelYear(vin: "7SAYGDEE5PF000000"), 2023)
        XCTAssertEqual(TeslaRender.model(carType: nil, vin: "5YJ3E1EA7KF000000"), .model3)
        XCTAssertEqual(TeslaRender.modelYear(vin: "5YJ3E1EA7KF000000"), 2019)
        XCTAssertEqual(TeslaRender.model(carType: nil, vin: "5YJSA1E26MF000000"), .modelS)
        XCTAssertEqual(TeslaRender.model(carType: nil, vin: "7SAXCBE69NF000000"), .modelX)
        XCTAssertEqual(TeslaRender.model(carType: nil, vin: "7G2CEHED0RA000000"), .cybertruck)
        XCTAssertNil(TeslaRender.model(carType: nil, vin: "short"))
        // Tesla's own word wins over the VIN.
        XCTAssertEqual(TeslaRender.model(carType: "modelx", vin: "5YJ3E1EA7KF000000"), .modelX)
    }

    func testACybertruckKeepsSparcsOwnArt() {
        XCTAssertTrue(TeslaRender.urls(model: .cybertruck).isEmpty)
        let truck = ControllerConnections.Tesla.Vehicle(id: "1", vin: "7G2CEHED0RA000000", displayName: "Truck")
        XCTAssertTrue(TeslaRender.urls(for: truck).isEmpty)
    }

    func testTheCarIsDrawnInItsOwnPaintAndWheels() throws {
        let car = ControllerConnections.Tesla.Vehicle(
            id: "1", vin: "7SAYGDEE5SF000000", displayName: "Family",
            look: .init(carType: "modely", exteriorColor: "UltraRed", wheelType: "Helix20", trimBadging: "74d"))
        let first = try XCTUnwrap(TeslaRender.urls(for: car).first?.absoluteString)
        XCTAssertTrue(first.hasPrefix("https://static-assets.tesla.com/configurator/compositor?"), first)
        XCTAssertTrue(first.contains("model=my"), first)
        XCTAssertTrue(first.contains("$PR01"), "Ultra Red: \(first)")
        XCTAssertTrue(first.contains("$WY20B"), "Helix 20-inch wheels: \(first)")
        XCTAssertTrue(first.contains("bkba_opt=1"), "Transparent background: \(first)")
    }

    func testAnOlderCarUsesTheOlderBodyAndAPaintTheServiceCantDrawFallsBack() throws {
        let old = try XCTUnwrap(TeslaRender.url(model: .model3, look: .init(exteriorColor: "PearlWhite", wheelType: "Pinwheel18"), year: 2019))
        XCTAssertTrue(old.absoluteString.hasPrefix("https://static-assets.tesla.com/v1/compositor/?model=m3"), old.absoluteString)
        // Marine Blue on the base Model Y wheels is refused by the service: the next address shows its usual paint.
        let refused = TeslaRender.urls(model: .modelY, look: .init(exteriorColor: "MarineBlue", wheelType: "Aperture18"), year: 2026)
        XCTAssertGreaterThan(refused.count, 1)
        XCTAssertTrue(refused[0].absoluteString.contains("$PB02"))
        XCTAssertFalse(refused[1].absoluteString.contains("$PB02"))
        XCTAssertEqual(Set(refused).count, refused.count, "No address is tried twice")
    }

    func testTheOldPisCarListStillDecodes() throws {
        let json = #"{"id":"1","vin":"7SAYGDEE5PF000000","displayName":"Y"}"#
        let car = try JSONDecoder().decode(ControllerConnections.Tesla.Vehicle.self, from: Data(json.utf8))
        XCTAssertNil(car.look)
        XCTAssertFalse(TeslaRender.urls(for: car).isEmpty, "The model alone is enough for a picture")
    }
}
