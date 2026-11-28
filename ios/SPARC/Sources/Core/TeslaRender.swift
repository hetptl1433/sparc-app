import Foundation

/// Tesla's own picture of a car, drawn by the image service behind tesla.com's design studio.
/// The model and model year come from the VIN; paint, wheels and trim come from the car's
/// `vehicle_config` when the Pi has read it, so the picture matches the owner's car.
///
/// The option codes per body generation follow MMM-Powerwall's compositor table
/// (github.com/MikeBishop/MMM-Powerwall, compositor.js, MIT License, © Mike Bishop),
/// whose codes were tried one by one against the service. The service is not documented:
/// a car it can't draw simply keeps SPARC's own art.
enum TeslaRender {
    enum Model: String, Sendable {
        case modelS = "ms", model3 = "m3", modelX = "mx", modelY = "my", cybertruck = "ct"
        var title: String {
            switch self {
            case .modelS: return "Model S"
            case .model3: return "Model 3"
            case .modelX: return "Model X"
            case .modelY: return "Model Y"
            case .cybertruck: return "Cybertruck"
            }
        }
    }

    struct Look: Equatable, Sendable {
        var carType: String?
        var exteriorColor: String?
        var wheelType: String?
        var trimBadging: String?
    }

    /// Pixels requested from the service; SPARC trims the empty canvas around the car itself.
    static let size = 1920

    /// The car's model: Tesla's own `car_type` when known, otherwise the VIN's fourth character.
    static func model(carType: String?, vin: String?) -> Model? {
        if let carType, let model = modelCodes[normalize(carType)] { return model }
        guard let vin, vin.count == 17 else { return nil }
        switch vin[vin.index(vin.startIndex, offsetBy: 3)].uppercased() {
        case "S": return .modelS
        case "3": return .model3
        case "X": return .modelX
        case "Y": return .modelY
        case "C": return .cybertruck
        default: return nil
        }
    }

    /// The VIN's tenth character is the model year.
    static func modelYear(vin: String?) -> Int? {
        guard let vin, vin.count == 17 else { return nil }
        let code = vin[vin.index(vin.startIndex, offsetBy: 9)].uppercased()
        if let index = Array("ABCDEFGHJKLMNPRSTVWXY").firstIndex(of: Character(code)) { return 2010 + index }
        if let digit = Int(code), (1...9).contains(digit) { return 2030 + digit }
        return nil
    }

    /// The picture's address, or nil for a Cybertruck (SPARC's own art) or a car the table can't draw.
    static func url(model: Model, look: Look = Look(), year: Int? = nil) -> URL? {
        urls(model: model, look: look, year: year).first
    }

    /// The exact car first, then the same generation in its usual paint, then also on its usual wheels:
    /// the service refuses a few paint and wheel pairs it doesn't sell together.
    static func urls(model: Model, look: Look = Look(), year: Int? = nil) -> [URL] {
        guard model != .cybertruck else { return [] }
        let paint = paintCodes[normalize(look.exteriorColor)]
        guard let (generation, wheel) = pickGeneration(model: model, paint: paint, wheelKey: normalize(look.wheelType), year: year) else { return [] }
        let chosenPaint = paint.flatMap { generation.paints.contains($0) ? $0 : nil } ?? generation.paints[0]
        let candidates = [address(generation, wheel, chosenPaint, look.trimBadging),
                          address(generation, wheel, generation.paints[0], look.trimBadging),
                          address(generation, generation.defaultWheel, generation.paints[0], nil)]
        var seen = Set<URL>()
        return candidates.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    static func urls(for vehicle: ControllerConnections.Tesla.Vehicle) -> [URL] {
        guard let model = model(carType: vehicle.look?.carType, vin: vehicle.vin) else { return [] }
        let look = Look(carType: vehicle.look?.carType, exteriorColor: vehicle.look?.exteriorColor,
                        wheelType: vehicle.look?.wheelType, trimBadging: vehicle.look?.trimBadging)
        return urls(model: model, look: look, year: modelYear(vin: vehicle.vin))
    }

    private static func address(_ generation: Generation, _ wheel: Wheel, _ paint: String, _ badge: String?) -> URL? {
        let trim = (wheel.trimAWD != nil && isDualMotor(badge)) ? wheel.trimAWD : wheel.trim
        let codes = [trim, paint, wheel.code, wheel.interior].compactMap { $0 }
        var query = ["model=\(generation.model.rawValue)", "view=STUD_3QTR", "size=\(size)", "bkba_opt=1"]
        let base: String
        if generation.configurator {
            base = "https://static-assets.tesla.com/configurator/compositor"
            query += ["context=design_studio_2", "crop=0,0,0,0", "overlay=0", "options=" + codes.map { "$" + $0 }.joined(separator: ",")]
        } else {
            base = "https://static-assets.tesla.com/v1/compositor/"
            query.append("options=" + codes.joined(separator: ","))
        }
        return URL(string: base + "?" + query.joined(separator: "&"))
    }

    // MARK: Tables

    private struct Wheel {
        let code: String
        var trim: String? = nil
        var trimAWD: String? = nil
        var interior: String? = nil
        func with(code: String) -> Wheel { Wheel(code: code, trim: trim, trimAWD: trimAWD, interior: interior) }
    }

    private struct Generation {
        let model: Model
        let first: Int
        let last: Int?
        let configurator: Bool
        let paints: [String]
        let wheels: [String: Wheel]
        let defaultWheel: Wheel
        func built(in year: Int) -> Bool { first <= year && (last.map { year <= $0 } ?? true) }
    }

    private static let modelCodes: [String: Model] = [
        "models": .modelS, "models2": .modelS, "lychee": .modelS,
        "model3": .model3,
        "modelx": .modelX, "tamarind": .modelX,
        "modely": .modelY,
        "cybertruck": .cybertruck,
    ]

    /// Keys are lowercase letters and digits only.
    private static let paintCodes: [String: String] = [
        "white": "PPSW", "pearl": "PPSW", "pearlwhite": "PPSW", "pearlwhitemulticoat": "PPSW",
        "solidwhite": "PBCW",
        "black": "PBSB", "solidblack": "PBSB",
        "obsidianblack": "PMBL", "metallicblack": "PMBL",
        "midnightsilver": "PMNG", "midnightsilvermetallic": "PMNG", "steelgrey": "PMNG",
        "silver": "PMSS", "silvermetallic": "PMSS",
        "blue": "PPSB", "deepblue": "PPSB", "deepbluemetallic": "PPSB", "signatureblue": "PPSB",
        "metallicblue": "PMMB",
        "red": "PPMR", "redmulticoat": "PPMR", "signaturered": "PPSR",
        "brown": "PMAB", "metallicbrown": "PMAB",
        "titaniumcopper": "PPTI", "dolphingrey": "PMTG",
        "green": "PMSG", "metallicgreen": "PMSG",
        "quicksilver": "PN00", "stealthgrey": "PN01", "stealthgray": "PN01", "lunarsilver": "PN02",
        "midnightcherryred": "PR00", "ultrared": "PR01",
        "diamondblack": "PX02", "blackdiamond": "PX02",
        "frostblue": "PB00", "glacierblue": "PB01", "marineblue": "PB02",
    ]

    private static let gemini19 = Wheel(code: "WY19B", trim: "MTY09", interior: "INPB0")
    private static let aperture18 = Wheel(code: "WY18P", trim: "MTY61", trimAWD: "MTY77", interior: "IBB3")
    private static let crossflow19 = Wheel(code: "WY19P", trim: "MTY60", trimAWD: "MTY48", interior: "IPB12")
    private static let arachnid21 = Wheel(code: "WY21A", trim: "MTY70", interior: "IPB14")
    private static let aero18 = Wheel(code: "W38B")
    private static let sport19 = Wheel(code: "W39B")
    private static let performance20 = Wheel(code: "W32P")
    private static let gunpowder20 = Wheel(code: "W33D")
    private static let photon18 = Wheel(code: "W38A", trim: "MT369", interior: "IPB2")
    private static let nova19 = Wheel(code: "W39G", trim: "MT369", trimAWD: "MT370", interior: "IPB2")
    private static let warp20 = Wheel(code: "W30A", trim: "MT371", interior: "IPB4")
    private static let slipstream19 = Wheel(code: "WT19")
    private static let aeroturbine19 = Wheel(code: "WTAS")
    private static let turbine21 = Wheel(code: "WTSG")
    private static let tempest19 = Wheel(code: "WS90", trim: "MTS13", interior: "IBE00")
    private static let aeroturbine20 = Wheel(code: "WT20")
    private static let slipstream20 = Wheel(code: "WTSC")
    private static let turbine22 = Wheel(code: "WT22")
    private static let onyx22 = Wheel(code: "WTUT")
    private static let cyberstream20 = Wheel(code: "WX00", trim: "MTX10", interior: "IBE00")

    /// Each body generation, oldest first. Wheel names match by prefix, longest first.
    private static let generations: [Generation] = [
        Generation(model: .modelY, first: 2020, last: 2025, configurator: false,
                   paints: ["PPSW", "PBSB", "PMNG", "PPSB", "PPMR", "PN00", "PN01", "PR00", "PR01"],
                   wheels: ["gemini19": gemini19, "apollo19": gemini19,
                            "apollo19metallicshadow": gemini19.with(code: "WY19C"),
                            "induction20": gemini19.with(code: "WY20P"),
                            "uberturbine21": Wheel(code: "WY21P", trim: "MTY12", interior: "INPB0")],
                   defaultWheel: gemini19),
        Generation(model: .modelY, first: 2025, last: nil, configurator: true,
                   paints: ["PN01", "PPSW", "PX02", "PN00", "PR01", "PB01", "PB02", "PPSB"],
                   wheels: ["aperture18": aperture18, "photon18": aperture18, "crossflow19": crossflow19,
                            "helix20": crossflow19.with(code: "WY20B"), "arachnid21": arachnid21, "uberturbine21": arachnid21],
                   defaultWheel: crossflow19),
        Generation(model: .model3, first: 2017, last: 2023, configurator: false,
                   paints: ["PPSW", "PBSB", "PMNG", "PPSB", "PPMR", "PMBL", "PMSS"],
                   wheels: ["pinwheel18": aero18, "aero18": aero18, "pinwheelrefresh18": Wheel(code: "W40B"),
                            "stiletto19": sport19, "sport19": sport19, "sportwheel19": sport19, "aeroturbine19": sport19,
                            "gemini19": sport19, "stilettorefresh19": Wheel(code: "W41B"), "stiletto20": performance20,
                            "stiletto20dark": Wheel(code: "W32D"), "performance20": performance20,
                            "performancewheel20": performance20, "uberturbine20": gunpowder20, "zerog20": gunpowder20],
                   defaultWheel: aero18),
        Generation(model: .model3, first: 2024, last: nil, configurator: true,
                   paints: ["PN01", "PPSW", "PPSB", "PBSB", "PR01", "PN00", "PX02", "PB02"],
                   // The service draws Prismata wheels only on the rear-drive trim (tried 2026-11-24).
                   wheels: ["prismata18": Wheel(code: "W38C", trim: "MT367", interior: "IBB4"),
                            "photon18": photon18, "glider18": photon18, "nova18": photon18, "nova19": nova19,
                            "helix19": nova19, "warp20": warp20, "performance20": warp20],
                   defaultWheel: photon18),
        Generation(model: .modelS, first: 2012, last: 2020, configurator: false,
                   paints: ["PPSW", "PBCW", "PBSB", "PMBL", "PMNG", "PMSS", "PMTG", "PPTI", "PMAB", "PMSG", "PPSB", "PMMB", "PPMR", "PPSR"],
                   wheels: ["base19": slipstream19, "slipstream19": slipstream19, "aero19": aeroturbine19,
                            "aeroturbine19": aeroturbine19, "turbine19": aeroturbine19, "arachnid21grey": turbine21,
                            "arachnid21black": turbine21, "arachnid21silver": aeroturbine19, "super21gray": turbine21,
                            "super21silver": Wheel(code: "WTSS"), "silver21": Wheel(code: "WT21"), "charcoal21": turbine21,
                            "twinturbine21": Wheel(code: "WTTB")],
                   defaultWheel: slipstream19),
        Generation(model: .modelS, first: 2021, last: 2025, configurator: true,
                   paints: ["PPSW", "PBSB", "PMNG", "PPSB", "PPMR", "PN01", "PR01", "PN02"],
                   wheels: ["cardenio19": tempest19, "tempest19": tempest19, "arachnid21": tempest19.with(code: "WS11")],
                   defaultWheel: tempest19),
        Generation(model: .modelS, first: 2025, last: nil, configurator: true,
                   paints: ["PN01", "PPSW", "PX02", "PB00", "PR01", "PN02"],
                   wheels: [:], defaultWheel: Wheel(code: "WS93", trim: "MTS22", interior: "IBE01")),
        Generation(model: .modelX, first: 2015, last: 2020, configurator: false,
                   paints: ["PPSW", "PBCW", "PBSB", "PMBL", "PMNG", "PMSS", "PPSB", "PPMR"],
                   wheels: ["aeroturbine20": aeroturbine20, "slipstream20": slipstream20, "slipstream20silver": aeroturbine20,
                            "aeroturbine22": turbine22, "turbine22": turbine22, "turbine22dark": onyx22, "onyx22black": onyx22],
                   defaultWheel: aeroturbine20),
        Generation(model: .modelX, first: 2021, last: 2025, configurator: true,
                   paints: ["PPSW", "PBSB", "PMNG", "PPSB", "PPMR"],
                   wheels: ["cyberstream20": cyberstream20, "newturbine22": cyberstream20.with(code: "WX20")],
                   defaultWheel: cyberstream20),
        Generation(model: .modelX, first: 2025, last: nil, configurator: true,
                   paints: ["PN01", "PPSW", "PX02", "PB00", "PR01", "PN02"],
                   wheels: [:], defaultWheel: Wheel(code: "WX02", trim: "MTX22", interior: "IBE01")),
    ]

    /// By model year when known, then by paint, then by wheel. A wheel no generation knows most
    /// likely belongs to a newer car, so the newest candidate shows its usual wheels.
    private static func pickGeneration(model: Model, paint: String?, wheelKey: String, year: Int?) -> (Generation, Wheel)? {
        var candidates = generations.filter { $0.model == model }
        if let year {
            let ofYear = candidates.filter { $0.built(in: year) }
            if !ofYear.isEmpty { candidates = ofYear }
        }
        if let paint {
            let painted = candidates.filter { $0.paints.contains(paint) }
            if !painted.isEmpty { candidates = painted }
        }
        if !wheelKey.isEmpty {
            for generation in candidates {
                if let name = generation.wheels.keys.sorted(by: { $0.count > $1.count }).first(where: { wheelKey.hasPrefix($0) }) {
                    return (generation, generation.wheels[name]!)
                }
            }
        }
        guard let newest = candidates.last else { return nil }
        return (newest, newest.defaultWheel)
    }

    private static func isDualMotor(_ badge: String?) -> Bool {
        let badge = normalize(badge)
        return badge.hasPrefix("p") || badge.range(of: #"\d+d$"#, options: .regularExpression) != nil
    }

    private static func normalize(_ value: String?) -> String {
        (value ?? "").lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
