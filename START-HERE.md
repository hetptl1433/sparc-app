# Start here: SPARC iPhone app

The app checkout belongs at `~/Documents/project/sparc APP`. The sibling `sparc`
folder is a different project.

Open [ios/SPARC.xcodeproj](ios/SPARC.xcodeproj) in Xcode, select the **SPARC**
scheme and an iPhone Simulator, then press Run. Simulator builds need no signing
account. Running on a physical iPhone needs your development team in the app
target's Signing & Capabilities.

The app opens in the approved waiting demo. Home always says **Charge now**.
Use the profile button for Settings and the Raspberry Pi connection flow.

- [Current status and remaining integration](docs/ios/STATUS.md)
- [iPhone setup and features](ios/README.md)
- [QA results, commands and hardware checklist](docs/ios/QA.md)
- [Raspberry Pi installation](https://github.com/hetptl1433/sparc-pi/blob/main/controller/README.md) (in sparc-pi)
- [Controller protocol](https://github.com/hetptl1433/sparc-pi/blob/main/docs/CONTROLLER_PROTOCOL.md) (in sparc-pi)

## Source map

- `ios/SPARC/SPARCApp.swift`: app entry and refresh lifecycle.
- `ios/SPARC/Sources/UI/`: screens, theme and vehicle rendering.
- `ios/SPARC/Sources/Core/`: schedules, state and demo persistence.
- `ios/SPARC/Sources/Connectivity/`: Bluetooth setup, encrypted LAN requests and
  Keychain pairing.
- `ios/SPARCTests/` and `ios/SPARCUITests/`: native unit and interface checks.
- The Raspberry Pi companion and its tests are in [sparc-pi](https://github.com/hetptl1433/sparc-pi). Keep that
  checkout next to this one (`../sparc-pi`); the research replays import its code.
- `sparc/` and `tests/`: the existing Python research/planning application.

The native app and setup companion are implemented. Physical radio/router
acceptance, the real vehicle adapter/planner connection, and signed distribution
remain separate integration/release steps, detailed in the status document.
