# iOS quality checks

SPARC's native app targets iPhone on iOS 17 or later. The checked-in Xcode project
has no third-party Swift packages and opens directly in Xcode. The approved Site
is the visual reference: pitch black, neutral glossy cards, dark green data,
compact Home schedule access, and the realistic Cybertruck cutout with a separate
charging-only white light bar.

## Bluetooth virtual-car acceptance (October 27 update)

The [physical-iPhone guide](BLUETOOTH_APP_TEST.md) covers this update. Use the
physical iPhone in Xcode; the owner will install and run the app. Confirm:

- Virtual car is immediately below Demo mode, default on, plugged in at 40%.
- Charge now animates the light and reports 11.5 kW; Pause turns the light off and
  reports zero; Resume continues; End returns to waiting.
- Battery and energy advance with elapsed time and stop at the target.
- Turning Virtual car off/on resets 40%; the preference survives relaunch.
- Bluetooth pairing succeeds without a LAN ping, then commands and schedule
  edits use the saved Bluetooth pairing. Pi settings survive a service restart.
- Virtual values and example prices are labeled, and vehicle control remains
  disconnected. The local Demo preference is independent of the Pi preference.

Unsigned device compilation is recorded separately from actual phone acceptance;
a successful compile does not establish Bluetooth radio behavior.

## Run the checks

On any Python 3 host:

```sh
python3 scripts/ios/generate_project.py --check
python3 scripts/ios/validate_project.py
```

On a Mac with Xcode and an installed iOS Simulator runtime:

```sh
bash scripts/ios/test.sh
SPARC_SIMULATOR_KIND=small SPARC_TEST_SCOPE=ui bash scripts/ios/test.sh
```

Or open `ios/SPARC.xcodeproj`, choose the shared **SPARC** scheme and an iPhone
simulator, then press **Command-U**. The script chooses an available regular
iPhone, or creates an iPhone SE (3rd generation) for the small-device run. Set
`SPARC_SIMULATOR_ID` to use a particular installed simulator.

## Automated coverage

| Area | Checks |
|---|---|
| Project | Every Swift file is referenced, all object references resolve, app/test targets and shared scheme exist, assets load, app icon is opaque 1024 × 1024, purpose strings and privacy manifest exist, ATS is limited to local networking. |
| Schedule | Chicago time zone, weekday/weekend/year transitions, spring missing hour, first fall repeated hour, exact-departure expiry, 30-minute ready buffer, disabled routine, invalid persisted values, fixed starts on the preceding evening, early temporary departures, and honest estimates when the target cannot fit before the ready buffer. |
| App state | Fresh demos always wait while keeping the saved routine; today-only edits expire without changing weekly settings; invalid persisted overrides are discarded; failed live commands and saves do not fabricate success; an acknowledged command whose follow-up read is lost raises no failure alert, shows Connecting… and recovers; a command whose reply is lost counts as done only when the Pi's own control record shows it, and is never sent twice; disabled demo schedules hide their deadline/window; unchanged demo polling emits no interface updates; disconnected mode starts without demo metrics; controller schedules load even when vehicle telemetry is unavailable. |
| Wire protocol | A shared Python/Swift known-answer fixture; authenticated first-time LAN pair + ping before saving; forged discovery, tampered tags, wrong key, boot/request/device identity, failed replacement/cancellation, redirects and response limits; BLE frames split across arbitrary MTUs, maximum and oversized payloads, zero/trailing data, parser recovery, strict local addresses, invalid setup keys, forged/wrong-direction envelopes, credentials absent from serialized requests. |
| Siri | Start, Stop (ends the session like End session), "have my car ready" (always the next occurrence of the spoken time, this departure only) and status use the same store as the buttons, read the box first when the app is closed, and never leave an in-app alert behind. |
| Last sync and Pi clock | Last sync is when this phone last read the Pi, by the phone's clock. A Pi whose clock is more than 5 minutes off (virtual car or no car) shows "Your SPARC box's clock is … behind/ahead" on the Connection screen; a Tesla reading's age never raises it, and a few seconds of Bluetooth delay never redraws the screen. |
| Tesla sign-in while the Pi is offline | A token refresh that never left the Pi (no name lookup, network unreachable, refused, certificate check failed) keeps the account signed in, and the same unspent token is used once it is back online. A refresh that may have reached Tesla still asks to sign in again, as before. |
| Speed over Bluetooth | Charge now, Pause, Resume and End show the state the Pi replied with: one exchange, no second read (it used to cost about 4 s more). Over Bluetooth the background poll reads settings every 60 s instead of 15 s and leaves history and savings to their own screens; on Wi-Fi nothing changes. |
| Slow Bluetooth replies | A request times out only after 15 s with nothing arriving (60 s at most in all), so a large reply that is still coming in is never cut off. |
| Cut-short Bluetooth replies | A reply that reached this phone only in part (sized for another phone's larger packets) is skipped, and this phone's own reply that follows still arrives. |
| Stays connected | With a Bluetooth pairing, SPARC connects at launch and keeps the link with the app in the background. Walk out of range and back, or restart the Pi, with SPARC closed to the background: it reconnects by itself, and reopening SPARC shows SPARC connected at once with fresh numbers. A refresh that times out while the Pi is away gives up, but the reconnect stays open. Leaving a search or setup screen reconnects the saved Pi. Forgetting the pairing does not reconnect it. |
| Cost with unpriced energy | When part of a session was charged while the Pi had no electricity prices (offline, or its clock wrong), Cost so far still shows the priced part with a "+" (for example $1.42+), and a note under the tiles says how many kWh are left out. With every hour priced it shows the plain amount. |
| Tesla looks like the virtual car | Home has the same card, status line, Pause/Resume/Manage, savings and rate tiles and plan card for a Tesla as for the virtual car. A row under the status shows Plugged in or Not plugged in, At home or Away from home (or Location off / Home not set), and Asleep, Parked or Driving. A car that needs the owner (unplugged or away) gets a warning sign. |
| Tesla commands that can't work | Every command stays on offer. Charge now on an unplugged car says "Your Tesla isn't plugged in"; on a charged car "Your Tesla is already charged"; away from home "Your Tesla isn't at home"; asleep without the waking permission "Your Tesla is asleep" with Sign in with Tesla. Nothing is sent, and the status is unchanged after OK. With waking allowed, Resume on an asleep car wakes it and starts. |
| Tesla home and waking | Settings → Tesla → Home and waking shows Location and Waking as allowed or off, with Allow in Tesla when either is off. With location allowed, Set home saves where the car is now, and Forget removes it. |
| Box name | Settings starts with the box's name, SPARC until renamed, with its initials (also on Home's Settings button). Profile renames it; another phone and the Pi's screen (Settings, its top bar) show the new name. An empty name goes back to SPARC. |
| Disconnect this iPhone | Profile → Disconnect this iPhone asks first, tells the Pi to drop this phone, forgets the pairing even when the Pi is away, and opens setup. Other phones and the Pi's schedule are unchanged. |
| Reset SPARC | Profile → Reset SPARC (or the Pi's screen: Settings → the name → Reset SPARC) asks first. Afterwards the box is called SPARC, the virtual car charges, schedules, plug and Tesla sign-ins are gone, and every phone stays connected and shows the same. Charging history stays. Don't try this on the real Pi without meaning it: Tesla must be signed in again. |
| Feel | Battery, power and session numbers roll to new values (still with Reduce Motion); a finished charging action gives a success tap, a failed one the error buzz. |
| UI | All five tabs, six Home states, actions that match the confirmed charging state, matching waiting explanations on Home and Charge, light-bar state, schedule sheet, today/weekly isolation, canceled drafts, saved weekly edits, start/pause/resume, controller setup entry, accessibility text, screenshots. Charge now is an action only while waiting or paused; active charging shows Pause and Manage. End session, Tesla Start/Stop, the Shelly switch, car switching and calendar choices act on the first tap with no second question; only the button that was tapped shows progress. The Tesla screen shows one Start or Stop button that matches the car, and its charge limit goes to the car a moment after the last tap. |

[GitHub Actions for this branch](https://github.com/hetptl1433/sparc-app/actions/workflows/ios.yml?query=branch%3Afeat%2Fnative-ios-controller)
is configured to run the unit and UI suite on a regular iPhone simulator, and the
UI suite on iPhone SE. It saves the Xcode log, `.xcresult`, exported screenshot
attachments and final simulator screenshot in **sparc-ios-regular-test-results**
and **sparc-ios-small-test-results**. Screenshots capture every tab, all Home
charging states, schedule edits, controller entry and accessibility text.

The Python workflow also installs the companion's dependencies and runs its
protocol/service tests on Python 3.11, 3.12 and 3.13, alongside the existing
research tests and native project validation.

Use deterministic launch arguments only when testing:

```text
--uitesting --state waiting
--uitesting --state charging
--uitesting --state paused
--uitesting --state complete
--uitesting --state unplugged
--uitesting --state offline
```

`--uitesting` isolates the launch from persisted demo settings. Normal app
launches retain weekly preferences and valid one-time goals. A fresh normal demo
opens waiting; live mode displays only confirmed controller responses.

## Physical acceptance run

Simulator tests cannot verify radio behavior. Before a hardware release, run this
matrix on an actual iPhone and controller with the companion service. Banana Pi
Pro / Armbian checks remain pending until the board is available; package metadata
and host tests do not establish that board's running services, architecture or
radio support.

| Scenario | Expected result |
|---|---|
| Read-only board inspection | Record actual CPU/userspace architecture, Python, interfaces, route to the SSH client, and active network services before choosing configuration. No connection is restarted or migrated. |
| First LAN pairing, Bluetooth absent or denied | Private IP/`.local` plus correct key and an open setup window authenticate the controller and save Keychain credentials; no BLE is required. |
| Forged public information, wrong key, tampered response or mismatched device ID | No trusted or saved pairing; previous credentials remain unchanged. |
| Setup window closed | First-time `pair` fails; an existing saved pairing can still ping and save schedules. |
| LAN-only restart without BlueZ/NetworkManager/Avahi | HTTP serves private-IP connections; persisted schedules and identity survive; optional Bonjour absence does not stop HTTP. |
| Weekly and one-time schedules | Save, restart service, reconnect/relaunch app and read the same values; clearing today leaves weekly intact. Vehicle adapter absence does not prevent storage. |
| First scan, Bluetooth allowed | Nearby advertised SPARC controllers appear; other BLE devices are filtered out. |
| Bluetooth off or permission denied | A clear recovery message and iPhone Settings entry; local-network setup remains available. |
| Wrong setup key | Authenticated exchange fails; credentials and paired-controller storage remain unchanged. |
| Correct key, setup window open | Controller identity is verified before Wi-Fi details are sent. |
| Wrong Wi-Fi password or unavailable SSID | A recoverable failure; no false connected state. |
| Bluetooth pair and ping | Both replies authenticate over Bluetooth before Keychain save; Wi-Fi/LAN is optional. |
| Cancel, disconnect or timeout during setup | Pending operations finish once, the app can scan/retry, and a prior saved controller remains available. |
| Different Wi-Fi, denied local-network access, Pi offline | A recovery message; Home has no fabricated live telemetry. |
| Pi restart or repeated encrypted request | New boot challenge invalidates old messages; duplicate requests are rejected. |
| Forget controller | The key is removed from this iPhone; Pi Wi-Fi and schedules remain on the Pi. |
| Real vehicle adapter absent | App-test mode provides explicitly virtual readings and controls; ordinary production mode still requires a real adapter. |
| Reduce Motion on | Headlight is steady while charging; transitions do not pulse or scale. |
| Siri, app closed, iPhone on home Wi-Fi | "Hey Siri, SPARC start charging", "…stop charging", "…have my car ready" (answer a time, e.g. 7 AM) and "…charging status" each answer in one sentence and match the app on next open. |
| Siri, away from home Wi-Fi but near the Pi | The same requests reach the Pi over Bluetooth. |
| Siri, away from home | Siri says SPARC can't reach the box; nothing is queued or sent later. |
| Pi with no internet (found 2026-11-26) | Connection shows Last sync "Just now" and the clock warning; opening Tesla says Tesla can't be reached and every account stays signed in (needs the 2026-11-26 Pi update on the box). |
| Real Tesla, new permissions (needs the 2026-11-27 Pi update) | Sign in with Tesla again and allow Vehicle Location and Vehicle Commands. Settings → Tesla shows both allowed. With the car parked at home, Set home, then Home shows At home. With the car asleep, Home shows Asleep and the last report time, and opening the app does not wake it. |
| Large iPhone (Pro Max) or iPad | Remove Tesla, Remove account and Forget controller questions point at the button that was tapped. |

Real Tesla authorization/control and live session history require a Pi vehicle
adapter. This build does not report them as connected. For App Store/TestFlight,
select the signing team in Xcode and verify capabilities, app privacy answers,
real-device permissions, radio tests and an archive with that team's credentials.

## Evidence boundaries

The October 27 adaptation passed **63 native tests (56 unit + 7 UI)** on Xcode 27 /
iOS 26.5, **29 controller tests** on macOS arm64 / Python 3.13.7 with cryptography
43.0.3, and **94 research tests with 1 skipped**. Host runtime and project checks
also passed. Exact logs and result bundle paths are in [current status](STATUS.md).
Three targeted iPhone SE UI tests also passed for LAN setup, the fresh waiting
demo/all tabs, and Charge now/headlight behavior across Home states; the full
small UI suite was not rerun for this adaptation.
Hardware checks remain pending; the Debian ARM installation route is supported
by package metadata and supplied target-side verification commands.

Previous October 26 verification on Xcode 27 / iOS 26.5 passed **55 tests in one clean iPhone
17 Pro run: 48 unit tests and all 7 UI tests**. All seven UI scenarios also have
passing small-iPhone evidence across the full run and a focused regression after
the tab hit-area correction. The unsigned Release build for the iPhone device SDK
passed. The research suite passed 94 tests with one skipped, and the companion
suite passed 21 tests.

The dated [current status](STATUS.md) records the exact result bundles under the
canonical checkout's `artifacts/ios/`, including the distinction between a clean
full run and focused regression evidence. An authored test or configured GitHub
workflow alone does not establish a passing remote run; inspect the linked
workflow's branch results separately.

Simulator checks do not establish successful Bluetooth pairing, router Wi-Fi
activation, vehicle control, signing, or App Store/TestFlight publication. Those
require the physical acceptance run and the owner's signing credentials.
