import XCTest
import Combine
@testable import SPARC

private enum MockFailure: Error { case unavailable }

private actor ReadCheckpoint {
    private var entered = false
    private var released = false
    private var read: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []
    func pause() async {
        entered = true
        let waiting = observers; observers.removeAll()
        for observer in waiting { observer.resume() }
        guard !released else { return }
        await withCheckedContinuation { read = $0 }
    }
    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func release() { released = true; read?.resume(); read = nil }
}

private actor MockControllerClient: ControllerClient {
    var snapshot: ChargeSnapshot
    var settings: ControllerSettings
    var failedOperations: Set<String>
    private(set) var teslaCommands: [String] = []
    private(set) var activationRequests: [ControllerConnectionMode] = []
    /// Tesla calls and activations in the order the store sent them.
    private(set) var teslaCalls: [String] = []
    private(set) var virtualStateEdits = 0
    private(set) var snapshotReads = 0
    private var snapshotCheckpoint: ReadCheckpoint?
    private var commandCheckpoint: ReadCheckpoint?
    private var oneShotSnapshotFailure: ControllerConnectionError?
    func pauseNextSnapshot(at checkpoint: ReadCheckpoint) { snapshotCheckpoint = checkpoint }
    func pauseNextCommand(at checkpoint: ReadCheckpoint) { commandCheckpoint = checkpoint }
    func failNextSnapshot(_ error: ControllerConnectionError) { oneShotSnapshotFailure = error }
    private(set) var sleepWindowUpdates: [SleepWindowUpdate] = []
    func saveSleepWindows(_ value: SleepWindowUpdate) async throws {
        if failedOperations.contains("sleepWindows") { throw MockFailure.unavailable }
        sleepWindowUpdates.append(value)
    }
    var confirmsActivation = true
    var resumedState: ChargeState = .charging
    func setFailedOperations(_ operations: Set<String>) { failedOperations = operations }
    func setResumedState(_ value: ChargeState) { resumedState = value }
    func setConfirmsActivation(_ value: Bool) { confirmsActivation = value }
    func setSettings(_ value: ControllerSettings) { settings = value }
    func setSnapshot(_ value: ChargeSnapshot) { snapshot = value }

    init(snapshot: ChargeSnapshot? = nil, settings: ControllerSettings = ControllerSettings(weekly: .default, today: nil),
         failedOperations: Set<String> = []) {
        var legacy = ChargeSnapshot.demo()
        legacy.virtualCar = nil; legacy.controlOnly = nil
        self.snapshot = snapshot ?? legacy
        self.settings = settings
        self.failedOperations = failedOperations
    }
    func fetchSnapshot() async throws -> ChargeSnapshot {
        snapshotReads += 1
        if let failure = oneShotSnapshotFailure { oneShotSnapshotFailure = nil; throw failure }
        if let checkpoint = snapshotCheckpoint {
            snapshotCheckpoint = nil
            await checkpoint.pause()
            try Task.checkCancellation()
        }
        if failedOperations.contains("snapshotCanceled") { throw CancellationError() }
        if failedOperations.contains("snapshotURLCanceled") { throw URLError(.cancelled) }
        if failedOperations.contains("snapshotQueueCanceled") { throw ControllerConnectionError.cancelled }
        if failedOperations.contains("snapshotDisconnected") { throw ControllerConnectionError.disconnected }
        if failedOperations.contains("snapshotInvalid") { throw ControllerConnectionError.invalidMessage }
        if failedOperations.contains("snapshot") { throw MockFailure.unavailable }
        if failedOperations.contains("givenAway") { throw ControllerConnectionError.unavailable("This SPARC box was reset for a new owner. Pair with it again to use it.") }
        return snapshot
    }
    private(set) var settingsReads = 0
    private(set) var historyReads = 0
    private(set) var savingsReads = 0
    func fetchSettings() async throws -> ControllerSettings {
        settingsReads += 1
        if failedOperations.contains("settings") { throw MockFailure.unavailable }
        if failedOperations.contains("givenAway") { throw ControllerConnectionError.unavailable("This SPARC box was reset for a new owner. Pair with it again to use it.") }
        return settings
    }
    private var teslaPages: [Int: ControllerHistoryPage] = [:]
    func setTeslaPages(_ pages: [Int: ControllerHistoryPage]) { teslaPages = pages }
    func fetchTeslaHistory(vehicleId: String, cursor: Int?) async throws -> ControllerHistoryPage {
        guard let page = teslaPages[cursor ?? 0] else { throw MockFailure.unavailable }
        return page
    }

    func fetchHistory(cursor: Int?) async throws -> ControllerHistoryPage {
        historyReads += 1
        throw ControllerConnectionError.unavailable("This controller has not provided charging history yet.")
    }
    func fetchCombinedSavings(kind: String) async throws -> CombinedSavingsReport {
        savingsReads += 1
        throw ControllerConnectionError.unavailable("Update the Pi for combined savings.")
    }
    /// Like the Pi, answer a charging command with the state it now has, when the test asks for that.
    var repliesWithState = false
    func setRepliesWithState(_ value: Bool) { repliesWithState = value }
    func commandReply(_ command: String) async throws -> ChargeSnapshot? {
        try await self.command(command)
        return repliesWithState ? snapshot : nil
    }
    var slowLink = false
    func setSlowLink(_ value: Bool) { slowLink = value }
    func usesSlowLink() async -> Bool { slowLink }
    func saveWeekly(_ value: WeeklySchedule) async throws {
        if failedOperations.contains("save") { throw MockFailure.unavailable }
        settings.weekly = value
    }
    func saveToday(_ value: TodayOverride?) async throws {
        if failedOperations.contains("save") { throw MockFailure.unavailable }
        settings.today = value
    }
    func setVirtualCarEnabled(_ enabled: Bool) async throws {
        if failedOperations.contains("virtual") { throw MockFailure.unavailable }
        settings.virtualCarEnabled = enabled
        snapshot = enabled ? .demo() : .noVehicle()
    }
    /// How the Pi's reply to the next commands fares on the way: answered, lost after the Pi acted, or the
    /// request itself lost before it reached the Pi.
    enum CommandReply { case answered, lost, neverArrived }
    var commandReply = CommandReply.answered
    func setCommandReply(_ value: CommandReply) { commandReply = value }
    func command(_ command: String) async throws {
        if let checkpoint = commandCheckpoint { commandCheckpoint = nil; await checkpoint.pause() }
        if failedOperations.contains("command") { throw MockFailure.unavailable }
        if commandReply == .neverArrived { throw ControllerConnectionError.timeout }
        snapshot.state = command == "pause" ? .paused : command == "end" ? .waiting : command == "resume" ? resumedState : .charging
        snapshot.powerKW = snapshot.controlOnly == true || snapshot.state != .charging ? 0 : 11.5
        // Like the Pi, record each change it made, when the test gave it a record to keep.
        if let control = settings.control {
            settings.control = ControllerControl(sequence: control.sequence + 1, operation: command)
            snapshot.control = settings.control
        }
        if commandReply == .lost { throw ControllerConnectionError.timeout }
    }
    /// The box's name, disconnecting this phone and resetting the box, as the Pi handles them.
    private(set) var profileSaves: [String] = []
    private(set) var phoneForgets = 0
    private(set) var resets = 0
    func saveProfile(name: String) async throws {
        if failedOperations.contains("profile") { throw MockFailure.unavailable }
        profileSaves.append(name)
        settings.profile = ControllerProfile(name: name.isEmpty ? "SPARC" : name)
    }
    func forgetThisPhone() async throws {
        phoneForgets += 1
        if failedOperations.contains("forget") { throw ControllerConnectionError.timeout }
    }
    private(set) var newOwnerResets = 0
    func resetControllerForNewOwner() async throws {
        if failedOperations.contains("new-owner") { throw MockFailure.unavailable }
        newOwnerResets += 1
        settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "SPARC")
    }
    func resetController() async throws {
        if failedOperations.contains("reset") { throw MockFailure.unavailable }
        resets += 1
        let sequence = (settings.control?.sequence ?? 0) + 1
        settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "SPARC")
        settings.control = ControllerControl(sequence: sequence, operation: "reset_controller")
    }
    func refreshTesla() async throws {
        teslaCalls.append("refresh")
        if failedOperations.contains("tesla_refresh") { throw MockFailure.unavailable }
        // Like the Pi, a Tesla check reads the selected car's approval again.
        if tracksApprovals, let id = settings.connections?.tesla.vehicleId {
            settings.connections?.tesla.commandsReady = !unapprovedCars.contains(id)
        }
    }
    func disconnectTesla(accountId: String?) async throws {
        let mode = settings.connections?.activeMode?.rawValue ?? "none"
        guard let accountId else {
            teslaCalls.append("disconnect:\(mode)")
            settings.connections?.tesla.authorized = false
            return
        }
        teslaCalls.append("disconnect:\(accountId):\(mode)")
        guard var tesla = settings.connections?.tesla else { return }
        tesla.accounts?.removeAll { $0.id == accountId }
        tesla.vehicles?.removeAll { $0.accountId == accountId }
        if tesla.accountId == accountId { tesla.accountId = nil; tesla.vehicleId = nil; tesla.vehicleName = nil }
        tesla.authorized = tesla.accounts?.isEmpty == false
        settings.connections?.tesla = tesla
    }
    func selectTeslaVehicle(_ vehicleId: String) async throws {
        teslaCalls.append("select:\(vehicleId)")
        if failedOperations.contains("tesla_select") { throw MockFailure.unavailable }
        guard var tesla = settings.connections?.tesla, let car = tesla.vehicles?.first(where: { $0.id == vehicleId }) else { return }
        tesla.vehicleId = car.id; tesla.vehicleName = car.displayName; tesla.accountId = car.accountId
        tesla.commandsReady = !unapprovedCars.contains(car.id)
        settings.connections?.tesla = tesla
    }
    var unapprovedCars: Set<String> = []
    var tracksApprovals = false
    func setUnapprovedCars(_ ids: Set<String>) { unapprovedCars = ids; tracksApprovals = true }
    func activateConnection(_ mode: ControllerConnectionMode) async throws {
        activationRequests.append(mode)
        teslaCalls.append("activate:\(mode.rawValue)")
        if confirmsActivation { settings.connections?.activeMode = mode }
    }
    func teslaCommand(_ command: TeslaChargeCommand, value: Int?) async throws {
        teslaCommands.append(command.rawValue)
        if let teslaCommandError { throw teslaCommandError }
        if failedOperations.contains("tesla_command") { throw MockFailure.unavailable }
    }
    var teslaCommandError: Error?
    func setTeslaCommandError(_ error: Error?) { teslaCommandError = error }
    func setVirtualCarState(batteryPercent: Double, pluggedIn: Bool) async throws { virtualStateEdits += 1 }
}

final class AppStoreTests: XCTestCase {
    @MainActor
    func testTransientReadTimeoutShowsRecoveryWithoutInventingConfirmedTelemetry() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "paired-pi" })
        await store.refresh()
        let original = store.snapshot
        let before = await client.snapshotReads
        let retry = ReadCheckpoint()
        await client.failNextSnapshot(.timeout)
        await client.pauseNextSnapshot(at: retry)
        let refresh = Task { await store.refresh() }
        await retry.waitUntilEntered()
        XCTAssertTrue(store.isReconnecting)
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertEqual(store.snapshot.powerKW, 0)
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertNil(store.connectionMessage, "A manual reconnect prompt must wait until automatic recovery fails")
        XCTAssertEqual(store.chargingStatusTitle, "Connecting…")
        await retry.release()
        await refresh.value
        XCTAssertFalse(store.isReconnecting)
        XCTAssertEqual(store.snapshot, original)
        XCTAssertNil(store.connectionMessage)
        let after = await client.snapshotReads
        XCTAssertEqual(after, before + 2, "Only one bounded read-only retry is allowed")
    }

    @MainActor
    func testFailedReadRecoveryEndsOfflineAndInvalidResponsesAreNotRetried() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "paired-pi" })
        await store.refresh()
        for (failure, attempts) in [("snapshotDisconnected", 2), ("snapshotInvalid", 1)] {
            let before = await client.snapshotReads
            await client.setFailedOperations([failure])
            await store.refreshFromUser()
            let after = await client.snapshotReads
            XCTAssertEqual(after, before + attempts)
            XCTAssertFalse(store.isReconnecting)
            XCTAssertEqual(store.snapshot.state, .offline)
            XCTAssertEqual(store.snapshot.powerKW, 0)
            XCTAssertNotNil(store.connectionMessage)
            XCTAssertNotNil(store.userRefreshMessage)
            XCTAssertEqual(store.completedUserRefreshSequence, 0)
            await client.setFailedOperations([])
            await store.refresh()
            XCTAssertNotEqual(store.snapshot.state, .offline)
        }
    }

    @MainActor
    func testCanceledSceneRefreshDrainsSharedReadAndNextTabReusesIt() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        let before = store.snapshot
        let reads = await client.snapshotReads
        let checkpoint = ReadCheckpoint()
        await client.pauseNextSnapshot(at: checkpoint)
        let scene = Task { await store.refresh() }
        await checkpoint.waitUntilEntered()
        scene.cancel()
        let nextTab = Task { await store.refresh() }
        for _ in 0..<20 { await Task.yield() }
        let inFlightReads = await client.snapshotReads
        XCTAssertEqual(inFlightReads, reads + 1, "Navigation must join the existing read, not start another exchange")
        XCTAssertEqual(store.snapshot, before)
        XCTAssertNil(store.connectionMessage)
        await checkpoint.release()
        await scene.value
        await nextTab.value
        XCTAssertNotEqual(store.snapshot.state, .offline)
        XCTAssertNil(store.connectionMessage)
        await store.refresh()
        let finalReads = await client.snapshotReads
        XCTAssertEqual(finalReads, reads + 2, "The next foreground poll remains usable")
    }

    @MainActor
    func testReadCancellationDoesNotMarkHealthyControllerOfflineButRealFailureDoes() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        let before = store.snapshot
        for cancellation in ["snapshotCanceled", "snapshotURLCanceled", "snapshotQueueCanceled"] {
            await client.setFailedOperations([cancellation])
            await store.refresh()
            XCTAssertEqual(store.snapshot, before)
            XCTAssertNil(store.connectionMessage)
        }
        await client.setFailedOperations(["snapshot"])
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertEqual(store.snapshot.powerKW, 0)
        XCTAssertNotNil(store.connectionMessage)
        await client.setFailedOperations([])
        await store.refresh()
        XCTAssertEqual(store.snapshot, before)
        XCTAssertNil(store.connectionMessage)
    }

    @MainActor
    func testUserRefreshWaitsForBackgroundReadBeforePublishingUpdatedFeedback() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        let checkpoint = ReadCheckpoint()
        await client.pauseNextSnapshot(at: checkpoint)
        let background = Task { await store.refresh() }
        await checkpoint.waitUntilEntered()
        let user = Task { await store.refreshFromUser() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(store.userRefreshInProgress)
        XCTAssertEqual(store.completedUserRefreshSequence, 0, "An in-flight background read cannot count as Updated")
        await checkpoint.release()
        await background.value
        await user.value
        XCTAssertFalse(store.userRefreshInProgress)
        XCTAssertEqual(store.completedUserRefreshSequence, 1)
        XCTAssertNil(store.userRefreshMessage)
        let reads = await client.snapshotReads
        XCTAssertEqual(reads, 1)
    }

    @MainActor
    func testUserRefreshRechecksAPollSupersededByAnExplicitMutation() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        let staleRead = ReadCheckpoint()
        await client.pauseNextSnapshot(at: staleRead)
        let poll = Task { await store.refresh() }
        await staleRead.waitUntilEntered()
        let user = Task { await store.refreshFromUser() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(store.userRefreshInProgress)
        await store.chargeNow()
        await staleRead.release()
        await poll.value
        await user.value
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.userRefreshMessage)
        XCTAssertEqual(store.completedUserRefreshSequence, 1)
        XCTAssertEqual(store.snapshot.state, .charging)
        let reads = await client.snapshotReads
        XCTAssertEqual(reads, 3, "Only one fresh read follows the superseded poll and command readback")
    }

    @MainActor
    func testUserRefreshWaitsForMutationAndReportsAcceptedSuccessDespiteViewCancellation() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        let checkpoint = ReadCheckpoint()
        await client.pauseNextCommand(at: checkpoint)
        let mutation = Task { await store.chargeNow() }
        await checkpoint.waitUntilEntered()
        let user = Task { await store.refreshFromUser() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(store.busy)
        XCTAssertTrue(store.userRefreshInProgress)
        XCTAssertEqual(store.completedUserRefreshSequence, 0)
        await checkpoint.release()
        await mutation.value
        await user.value
        XCTAssertEqual(store.snapshot.state, .charging)
        XCTAssertEqual(store.completedUserRefreshSequence, 1)
        await client.setFailedOperations(["snapshot"])
        await store.refreshFromUser()
        XCTAssertEqual(store.completedUserRefreshSequence, 1)
        XCTAssertNotNil(store.userRefreshMessage)
        XCTAssertEqual(store.snapshot.state, .offline)
        await client.setFailedOperations([])
        let canceledRead = ReadCheckpoint()
        await client.pauseNextSnapshot(at: canceledRead)
        let canceledUser = Task { await store.refreshFromUser() }
        await canceledRead.waitUntilEntered()
        canceledUser.cancel()
        await canceledRead.release()
        await canceledUser.value
        XCTAssertFalse(store.userRefreshInProgress)
        XCTAssertEqual(store.completedUserRefreshSequence, 2, "The accepted store-owned request completed despite SwiftUI canceling its observer")
        XCTAssertNil(store.userRefreshMessage)
    }

    @MainActor
    func testPreCanceledUserRefreshDoesNotStartAJobOrPublishUpdated() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        let beforeStart = ReadCheckpoint()
        let canceled = Task { await beforeStart.pause(); await store.refreshFromUser() }
        await beforeStart.waitUntilEntered()
        canceled.cancel()
        await beforeStart.release()
        await canceled.value
        XCTAssertFalse(store.userRefreshInProgress)
        XCTAssertEqual(store.completedUserRefreshSequence, 0)
        let reads = await client.snapshotReads
        XCTAssertEqual(reads, 0)
    }

    @MainActor
    func testConcurrentUserRefreshObserversShareOneAcceptedJobAndOneCompletion() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        let read = ReadCheckpoint()
        await client.pauseNextSnapshot(at: read)
        let first = Task { await store.refreshFromUser() }
        await read.waitUntilEntered()
        let second = Task { await store.refreshFromUser() }
        for _ in 0..<20 { await Task.yield() }
        let pendingReads = await client.snapshotReads
        XCTAssertEqual(pendingReads, 1)
        XCTAssertEqual(store.completedUserRefreshSequence, 0)
        first.cancel()
        await read.release()
        await first.value
        await second.value
        XCTAssertFalse(store.userRefreshInProgress)
        XCTAssertEqual(store.completedUserRefreshSequence, 1)
        XCTAssertNil(store.userRefreshMessage)
    }

    @MainActor
    func testChangedControllerIdentityCannotPublishAnOldUserRefreshCompletion() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        var owner = "first-pi"
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { owner })
        let read = ReadCheckpoint()
        await client.pauseNextSnapshot(at: read)
        let refresh = Task { await store.refreshFromUser() }
        await read.waitUntilEntered()
        owner = "replacement-pi"
        await read.release()
        await refresh.value
        XCTAssertFalse(store.userRefreshInProgress)
        XCTAssertFalse(store.isReconnecting)
        XCTAssertEqual(store.completedUserRefreshSequence, 0)
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertNil(store.userRefreshMessage)
    }

    private func isolatedDefaults() -> (UserDefaults, String) {
        let name = "SPARC.Tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    /// Example data is test-only: a store runs the demo car only under the interface-test argument.
    @MainActor
    private func demoStore(_ defaults: UserDefaults, client: any ControllerClient = MockControllerClient(),
                           now: @escaping () -> Date = Date.init) -> AppStore {
        let store = AppStore(defaults: defaults, client: client, now: now, arguments: ["--uitesting"])
        XCTAssertTrue(store.isDemo)
        return store
    }

    /// An interface-test launch always starts from the default demo car and routine. Switching demo
    /// mode off and on again is what restores the choices saved while it ran.
    @MainActor
    private func reopenDemo(_ store: AppStore) {
        store.setDemoMode(false)
        XCTAssertFalse(store.isDemo)
        store.setDemoMode(true)
        XCTAssertTrue(store.isDemo)
    }

    private func appTestSnapshot() -> ChargeSnapshot {
        var snapshot = ChargeSnapshot.disconnected()
        snapshot.state = .waiting
        snapshot.vehicleName = "No vehicle connected"
        snapshot.controlOnly = true
        return snapshot
    }

    private func teslaSettings(active: ControllerConnectionMode = .virtual, ready: Bool = true) -> ControllerSettings {
        let connections = ControllerConnections(revision: 1, mode: .tesla, activeMode: active,
            virtual: .init(model: .cybertruck, batteryPercent: 20, pluggedIn: true),
            smartPlug: .init(address: nil, vehicleSource: .virtual, status: "not_configured"),
            tesla: .init(configured: true, authorized: true, status: "connected", vehicleName: "My Tesla", error: nil,
                vehicleId: "1", vehicles: [], keyPairingURL: nil, commandsReady: ready, chargeState: nil))
        return ControllerSettings(weekly: .default, today: nil, connections: connections)
    }

    @MainActor
    func testSavingsHistoryReadsPastSplitNightAndStopsOnBrokenCursor() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings(active: .tesla))
        let fixture = HistoryInterfaceFixture(teslaCar: "7SAYGDEE5PF000000,modely,UltraRed,Induction20")
        let full = try await fixture.fetchTeslaHistory(vehicleId: "1", cursor: nil)
        var first = full, last = full
        first.sessions = Array(full.sessions.prefix(3))
        first.nextCursor = 3
        last.sessions = Array(full.sessions.dropFirst(3))
        await client.setTeslaPages([0: first, 3: last])
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.loadSavingsHistory(through: "2026-11-04")
        XCTAssertEqual(store.selectedTeslaHistory?.sessions.count, 3)
        await store.loadSavingsHistory(through: "2026-11-03")
        XCTAssertEqual(store.chargingNights.first { $0.night == "2026-11-03" }?.sessions.count, 2)
        XCTAssertNil(store.selectedTeslaHistory?.nextCursor)
        await store.loadSavingsHistory(through: "", refresh: true)
        XCTAssertEqual(store.selectedTeslaHistory?.sessions.count, full.sessions.count)
        let nights = store.completeSavingsPages
        let date = HistoryInterfaceFixture.now
        for (window, expected) in [(SavingsWindow.week, 4), (.month, 5), (.year, 6), (.all, 7)] {
            XCTAssertEqual(nights.filter { window.bounds(now: date).contains($0.id) }.count, expected)
        }
        let selection = SavingsSelection(window: .custom, from: CampaignUpdate.date("2026-11-03"),
                                         to: CampaignUpdate.date("2026-11-04"))
        let selected = nights.filter { selection.bounds(date).contains($0.id) }
        XCTAssertEqual(selected.map(\.night), ["2026-11-04", "2026-11-03"])
        XCTAssertEqual(ChargingNightTotals(selected, prices: [:]).savedNights, 2)
        first.nextCursor = 0
        await client.setTeslaPages([0: first])
        await store.loadSavingsHistory(through: "", refresh: true)
        XCTAssertTrue(store.teslaHistoryIsStale)
        XCTAssertEqual(store.selectedTeslaHistory?.sessions.count, full.sessions.count)
    }

    @MainActor
    func testTeslaSetupDoesNotSwitchProvidersOrSendCommandsAndActivationRequiresConfirmation() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertFalse(store.canSendTeslaCommands)
        await store.sendTeslaCommand(.start)
        let initialCommands = await client.teslaCommands
        XCTAssertTrue(initialCommands.isEmpty)
        await client.setConfirmsActivation(false)
        await store.activateConnection(.tesla)
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertTrue(store.connectionsIsStale)
        await store.refresh()
        await client.setConfirmsActivation(true)
        await store.activateConnection(.tesla)
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        XCTAssertTrue(store.canSendTeslaCommands)
        XCTAssertNil(store.effectiveGoal, "Virtual schedule cannot be presented as a Tesla charging plan")
        let activatedCommands = await client.teslaCommands
        XCTAssertTrue(activatedCommands.isEmpty, "Activation itself cannot start or stop the real car")
    }

    @MainActor
    func testRemovingTeslaWhileItChargesMovesToTheVirtualCarFirst() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings(active: .tesla))
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        XCTAssertEqual(store.chargingCarName, "My Tesla")
        await store.disconnectTesla()
        XCTAssertNil(store.errorMessage)
        let calls = await client.teslaCalls
        XCTAssertEqual(calls, ["activate:virtual", "disconnect:virtual"], "Home must never point at a removed Tesla")
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertEqual(store.chargingCarName, "Virtual Cybertruck")
        XCTAssertEqual(store.connections?.tesla.authorized, false)
    }

    @MainActor
    func testTeslaStaysConnectedWhenTheVirtualCarCannotTakeOver() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings(active: .tesla))
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await client.setConfirmsActivation(false)
        await store.disconnectTesla()
        let calls = await client.teslaCalls
        XCTAssertEqual(calls, ["activate:virtual"], "Tesla is not removed while the Pi still charges with it")
        XCTAssertNotNil(store.errorMessage)
    }

    @MainActor
    func testSwitchingTeslaAccountMovesChargingToTheVirtualCarBeforeSignIn() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings(active: .tesla))
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.switchTeslaAccount()
        let calls = await client.teslaCalls
        XCTAssertEqual(calls, ["activate:virtual"])
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertNotNil(store.errorMessage, "This mock has no Tesla sign-in, so starting it reports an error")
    }

    @MainActor
    func testUsingTeslaReadsTheCarAgainFirstAndStaysOnVirtualWhenTeslaDoesNotAnswer() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await client.setFailedOperations(["tesla_refresh"])
        await store.useTeslaForCharging()
        var calls = await client.teslaCalls
        XCTAssertEqual(calls, ["refresh"])
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertNotNil(store.errorMessage)
        await client.setFailedOperations([])
        await store.useTeslaForCharging()
        calls = await client.teslaCalls
        XCTAssertEqual(calls, ["refresh", "refresh", "activate:tesla"])
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        let commands = await client.teslaCommands
        XCTAssertTrue(commands.isEmpty, "Switching cars never starts or stops charging")
    }

    private func severalTeslaAccounts(active: ControllerConnectionMode = .tesla) -> ControllerSettings {
        var settings = teslaSettings(active: active)
        settings.connections?.tesla.vehicles = [
            .init(id: "1", vin: "5YJ3E1EA7KF123456", displayName: "My Tesla", accountId: "a"),
            .init(id: "2", vin: "7SAYGDEE5PF654321", displayName: "Family Tesla", accountId: "b"),
            .init(id: "3", vin: "5YJYGDEE1LF000003", displayName: "Work Tesla", accountId: "c")]
        settings.connections?.tesla.accounts = [
            .init(id: "a", label: "Tesla account 1", authorized: true, vehicleCount: 1, error: nil),
            .init(id: "b", label: "Tesla account 2", authorized: true, vehicleCount: 1, error: nil),
            .init(id: "c", label: "Tesla account 3", authorized: false, vehicleCount: 1, error: "Sign in to this Tesla account again.")]
        settings.connections?.tesla.accountId = "a"
        return settings
    }

    @MainActor
    func testCalendarSyncAcceptsConfirmedVirtualCarWithoutRealVehicleTelemetry() async throws {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        var snapshot=ChargeSnapshot.demo();snapshot.virtualCar=true
        let client=MockControllerClient(snapshot:snapshot,settings:teslaSettings(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi-a"})
        await store.refresh()
        XCTAssertFalse(store.hasLiveTelemetry);XCTAssertTrue(store.isVirtualCarActive)
        let now=Date()
        try await store.sendSleepWindows(SleepWindowUpdate(enabled:true,windows:[SleepWindow(id:"sleep",start:now,departure:now.addingTimeInterval(9*3600))],targetPercent:80))
        let updates=await client.sleepWindowUpdates
        XCTAssertEqual(updates.count,1)
    }

    @MainActor
    func testAPausedCampaignLeavesTheWeeklyRoutineInCharge() async throws {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        let now = date("2026-11-28T02:00:00Z")  // Friday 8 PM in Chicago
        var campaign = CampaignSchedule(campaignId: "campaign-2026-11-05", startDate: "2026-11-05", nights: 7,
                                        startMinutes: 1320, departureMinutes: 420, initialBatteryPercent: 20,
                                        targetBatteryPercent: 80, screenSleepMinutes: 5, strategy: "day_ahead_live",
                                        timezone: "America/Chicago", enabled: false, revision: 4,
                                        firstStart: date("2026-11-06T04:00:00Z"), finalDeparture: date("2026-11-12T13:00:00Z"),
                                        currentSessionId: nil, phase: "paused", nextStart: nil, current: nil)
        var settings = teslaSettings(active: .virtual)
        settings.weekly = WeeklySchedule(targetPercent: 90, departureMinutes: 420, days: Set(1...7), enabled: true,
                                         mode: .smart, fixedStartMinutes: 1320)
        settings.campaign = campaign
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, now: { now }, arguments: [])
        await store.refresh()
        XCTAssertNotNil(store.campaign)
        XCTAssertNil(store.activeCampaign, "A paused campaign no longer sets the nights")
        XCTAssertEqual(store.effectiveGoal?.targetPercent, 90)
        XCTAssertEqual(store.effectiveGoal?.departure, date("2026-11-28T13:00:00Z"))  // Saturday 7 AM
        // A campaign that is still running keeps setting them.
        campaign.enabled = true; campaign.phase = "betweenNights"
        settings.campaign = campaign
        await client.setSettings(settings)
        await store.refresh()
        XCTAssertEqual(store.activeCampaign?.campaignId, "campaign-2026-11-05")
    }

    @MainActor
    func testCalendarGoalTakesPrecedenceOverThePausedCampaign() async throws {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let now=Date();let start=now.addingTimeInterval(3600);let wake=now.addingTimeInterval(10*3600)
        var settings=teslaSettings(active:.virtual)
        settings.sleepCalendar=SleepCalendarStatus(enabled:true,updatedAt:now,windowCount:14,nextStart:start,nextWake:wake,source:"Apple Calendar",automaticTesla:false)
        let client=MockControllerClient(settings:settings)
        let store=AppStore(defaults:defaults,client:client,now:{now},arguments:[])
        await store.refresh()
        XCTAssertEqual(store.effectiveGoal?.departure,wake)
        XCTAssertEqual(store.effectiveGoal?.readyBy,wake.addingTimeInterval(-1800))
        XCTAssertEqual(store.campaignWindow?.start,start)
    }

    @MainActor
    func testManualScheduleSelectionDisablesCalendarAndReadsTheConfirmedPiState() async throws {
        let (defaults, name) = isolatedDefaults(); defer { defaults.removePersistentDomain(forName: name) }
        var settings = teslaSettings(active: .virtual)
        settings.sleepCalendar = SleepCalendarStatus(enabled: true, updatedAt: Date(), windowCount: 0, nextStart: nil, nextWake: nil, source: "Apple Calendar", automaticTesla: false)
        var snapshot = ChargeSnapshot.demo(); snapshot.virtualCar = true
        let client = MockControllerClient(snapshot: snapshot, settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi-a" })
        await store.refresh()
        XCTAssertEqual(store.sleepCalendarStatus?.enabled, true)
        settings.sleepCalendar?.enabled = false
        await client.setSettings(settings)
        let switched = await store.sleepCalendar.disconnect(store: store)
        XCTAssertTrue(switched)
        XCTAssertEqual(store.sleepCalendarStatus?.enabled, false)
        XCTAssertEqual(store.snapshot.batteryPercent, snapshot.batteryPercent)
        let updates = await client.sleepWindowUpdates
        XCTAssertEqual(updates.count, 1)
        XCTAssertFalse(try XCTUnwrap(updates.first).enabled)
        XCTAssertTrue(try XCTUnwrap(updates.first).windows.isEmpty)
    }

    @MainActor
    func testRejectedManualScheduleSelectionKeepsCalendarActive() async {
        let (defaults, name) = isolatedDefaults(); defer { defaults.removePersistentDomain(forName: name) }
        var settings = teslaSettings(active: .virtual)
        settings.sleepCalendar = SleepCalendarStatus(enabled: true, updatedAt: Date(), windowCount: 0, nextStart: nil, nextWake: nil, source: "Apple Calendar", automaticTesla: false)
        var snapshot = ChargeSnapshot.demo(); snapshot.virtualCar = true
        let client = MockControllerClient(snapshot: snapshot, settings: settings, failedOperations: ["sleepWindows"])
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi-a" })
        await store.refresh()
        let switched = await store.sleepCalendar.disconnect(store: store)
        XCTAssertFalse(switched)
        XCTAssertEqual(store.sleepCalendarStatus?.enabled, true)
        XCTAssertFalse(store.sleepCalendar.working)
        let updates = await client.sleepWindowUpdates
        XCTAssertTrue(updates.isEmpty)
    }

    @MainActor
    func testAcknowledgedCalendarDisconnectWithFailedReadBackCannotSilentlyEnableItAgain() async {
        let (defaults, name) = isolatedDefaults(); defer { defaults.removePersistentDomain(forName: name) }
        var settings = teslaSettings(active: .virtual)
        settings.sleepCalendar = SleepCalendarStatus(enabled: true, updatedAt: Date(), windowCount: 0, nextStart: nil, nextWake: nil, source: "Apple Calendar", automaticTesla: false)
        var snapshot = ChargeSnapshot.demo(); snapshot.virtualCar = true
        let client = MockControllerClient(snapshot: snapshot, settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi-a" })
        await store.refresh()
        await client.setFailedOperations(["settings"])
        let switched = await store.sleepCalendar.disconnect(store: store)
        XCTAssertFalse(switched)
        XCTAssertTrue(store.sleepCalendar.message.contains("Calendar is off on your SPARC box"))
        XCTAssertEqual(store.sleepCalendarStatus?.enabled, true, "Do not fabricate canonical state when read-back failed")
        await store.sleepCalendar.refresh(store: store, force: true)
        let updates = await client.sleepWindowUpdates
        XCTAssertEqual(updates.count, 1)
        XCTAssertFalse(updates[0].enabled)
    }

    @MainActor
    func testProfileIdentityFollowsControllerAndSelectedTeslaAndDoesNotSendChargingCommands() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        var owner="pi-a"
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{owner})
        await store.refresh();XCTAssertEqual(store.activeCarProfileID,"pi-a:virtual")
        await store.useTeslaCar("2");XCTAssertEqual(store.activeCarProfileID,"pi-a:tesla:2")
        await store.useTeslaCar("1");XCTAssertEqual(store.activeCarProfileID,"pi-a:tesla:1")
        owner="pi-b";XCTAssertEqual(store.activeCarProfileID,"pi-b:tesla:1")
        let commands=await client.teslaCommands;XCTAssertTrue(commands.isEmpty)
    }

    @MainActor
    func testQuickProfileChoiceIsImmediateAndDoesNotActivateOrCommandAnyCar() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh()
        store.chooseCarProfile("tesla:2")
        XCTAssertEqual(store.activeCarProfileID,"pi:tesla:2")
        XCTAssertEqual(store.chargingCarName,"Family Tesla")
        XCTAssertEqual(store.activeConnectionMode,.virtual)
        XCTAssertNil(store.profileTeslaReading);XCTAssertNil(store.selectedTeslaHistory)
        XCTAssertFalse(store.canSendTeslaCommands)
        let calls=await client.teslaCalls;XCTAssertTrue(calls.isEmpty)
    }

    @MainActor
    func testReadOnlyTeslaProfileWorksWithoutKeyApprovalAndKeepsCommandsDisabled() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        await client.setUnapprovedCars(["2"])
        let store=AppStore(defaults:defaults,client:client,arguments:[])
        await store.refresh();store.chooseCarProfile("tesla:2");await store.prepareCarProfile()
        XCTAssertEqual(store.profileConnectionMode,.tesla)
        XCTAssertEqual(store.connections?.tesla.vehicleId,"2")
        XCTAssertEqual(store.activeConnectionMode,.virtual)
        XCTAssertFalse(store.canSendTeslaCommands);XCTAssertNil(store.errorMessage)
        let commands=await client.teslaCommands;XCTAssertTrue(commands.isEmpty)
        let activations=await client.activationRequests;XCTAssertTrue(activations.isEmpty)
    }

    @MainActor
    func testTeslaPresentationUsesTheSelectedCarBeforeActivatingIt() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let now = Date(timeIntervalSince1970: 1_794_000_000)
        var settings = severalTeslaAccounts(active: .virtual)
        settings.connections?.tesla.chargeState = .init(
            batteryPercent: 64, pluggedIn: true, powerKW: 7.2, state: "charging",
            updatedAt: now, vehicleName: "My Tesla", source: "TeslaFleetAPI",
            timestampSource: "vehicle", stale: false, targetPercent: 98,
            energyAddedKWh: 9.5, remainingMinutes: 78)
        var snapshot = ChargeSnapshot.demo(now: now)
        snapshot.batteryPercent = 80
        let client = MockControllerClient(snapshot: snapshot, settings: settings)
        let store = AppStore(defaults: defaults, client: client, now: { now }, arguments: [],
                             controllerID: { "pi" })
        await store.refresh()
        store.chooseCarProfile("tesla:1")

        let reading = TeslaChargingPresentation(store: store)
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertFalse(store.canSendTeslaCommands)
        XCTAssertEqual(reading.state, .charging)
        XCTAssertEqual(reading.batteryPercent, 64)
        XCTAssertEqual(reading.powerKW, 7.2)
        XCTAssertEqual(reading.targetPercent, 98)
        XCTAssertEqual(reading.energyKWh, 9.5)
        XCTAssertEqual(reading.remainingMinutes, 78)
        XCTAssertFalse(reading.isLastReading)

        store.chooseCarProfile("tesla:2")
        let differentCar = TeslaChargingPresentation(store: store)
        XCTAssertEqual(differentCar.state, .offline)
        XCTAssertNil(differentCar.batteryPercent)
        XCTAssertNil(differentCar.powerKW)
        XCTAssertNil(differentCar.targetPercent)
        XCTAssertNil(differentCar.energyKWh)
        XCTAssertNil(differentCar.remainingMinutes)
        XCTAssertFalse(differentCar.isLastReading)
        let commands = await client.teslaCommands
        XCTAssertTrue(commands.isEmpty)
    }

    @MainActor
    func testTeslaPresentationKeepsTheLastBatteryReadingWithoutStaleLiveMetrics() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let measuredAt = Date(timeIntervalSince1970: 1_794_000_000)
        var now = measuredAt
        var settings = severalTeslaAccounts(active: .tesla)
        settings.connections?.tesla.chargeState = .init(
            batteryPercent: 64, pluggedIn: true, powerKW: 7.2, state: "charging",
            updatedAt: measuredAt, vehicleName: "My Tesla", source: "TeslaFleetAPI",
            timestampSource: "vehicle", stale: false, targetPercent: 98,
            energyAddedKWh: 9.5, remainingMinutes: 78)
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, now: { now }, arguments: [],
                             controllerID: { "pi" })
        await store.refresh()

        for age in [-5.0, 120.0] {
            now = measuredAt.addingTimeInterval(age)
            let presentation = TeslaChargingPresentation(store: store)
            XCTAssertEqual(presentation.state, .charging, "Age: \(age)")
            XCTAssertEqual(presentation.powerKW, 7.2)
            XCTAssertFalse(presentation.isLastReading)
        }
        for age in [-6.0, 121.0] {
            now = measuredAt.addingTimeInterval(age)
            let presentation = TeslaChargingPresentation(store: store)
            XCTAssertEqual(presentation.state, .offline, "Age: \(age)")
            XCTAssertTrue(presentation.isLastReading)
            XCTAssertEqual(presentation.batteryPercent, 64)
            XCTAssertEqual(presentation.targetPercent, 98)
            XCTAssertNil(presentation.powerKW)
            XCTAssertNil(presentation.energyKWh)
            XCTAssertNil(presentation.remainingMinutes)
        }

        now = measuredAt
        settings.connections?.tesla.chargeState?.stale = true
        await client.setSettings(settings)
        await store.refresh()
        let rejectedReading = TeslaChargingPresentation(store: store)
        XCTAssertEqual(rejectedReading.state, .offline)
        XCTAssertTrue(rejectedReading.isLastReading)
        XCTAssertEqual(rejectedReading.batteryPercent, 64)
        XCTAssertNil(rejectedReading.powerKW)

        now = measuredAt.addingTimeInterval(121)
        settings.connections?.tesla.chargeState?.timestampSource = "received"
        settings.connections?.tesla.chargeState?.stale = false
        await client.setSettings(settings)
        await store.refresh()
        let piTimestamp = TeslaChargingPresentation(store: store)
        XCTAssertEqual(piTimestamp.state, .charging, "The Pi evaluates freshness for its own timestamps")
        XCTAssertEqual(piTimestamp.powerKW, 7.2)
        XCTAssertFalse(piTimestamp.isLastReading)
    }

    @MainActor
    func testTeslaOnTheRoutineGetsTheVirtualCarsScheduleScreens() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let measuredAt = Date(timeIntervalSince1970: 1_794_000_000)
        var settings = severalTeslaAccounts(active: .tesla)
        settings.connections?.tesla.chargeState = .init(
            batteryPercent: 62, pluggedIn: true, powerKW: 0, state: "stopped",
            updatedAt: measuredAt, vehicleName: "My Tesla", source: "TeslaFleetAPI",
            timestampSource: "vehicle", stale: false, targetPercent: 90,
            energyAddedKWh: 0, remainingMinutes: 0)
        var routine = ChargeSnapshot.disconnected(now: measuredAt)
        routine.state = .waiting; routine.batteryPercent = 62; routine.targetPercent = 80
        routine.readyBy = measuredAt.addingTimeInterval(8 * 3600)
        routine.windowStart = measuredAt.addingTimeInterval(3600); routine.windowEnd = measuredAt.addingTimeInterval(4 * 3600)
        routine.remainingMinutes = 150; routine.vehicleName = "My Tesla"; routine.virtualCar = false
        routine.source = "TeslaFleetAPI"; routine.manualOnly = false; routine.scheduleAvailable = true
        let client = MockControllerClient(snapshot: routine, settings: settings)
        let store = AppStore(defaults: defaults, client: client, now: { measuredAt }, arguments: [],
                             controllerID: { "pi" })
        await store.refresh()

        XCTAssertNotNil(store.teslaRoutineSnapshot)
        XCTAssertFalse(store.teslaChargesManually)
        XCTAssertEqual(store.teslaBatteryNow, "62%")
        let presentation = TeslaChargingPresentation(store: store)
        // The car says "Stopped" while it waits for its window; the routine knows it is waiting, not paused.
        XCTAssertEqual(presentation.state, .waiting)
        XCTAssertEqual(presentation.targetPercent, 80)
        XCTAssertEqual(presentation.remainingMinutes, 150)
        XCTAssertEqual(presentation.title, "Waiting for scheduled start")

        // An older Pi leaves the Tesla to the owner's taps: no schedule screens, and the car's own limit.
        routine.manualOnly = true; routine.scheduleAvailable = false; routine.energyAvailable = false
        routine.costAvailable = false; routine.savingsAvailable = false
        await client.setSnapshot(routine)
        await store.refresh()
        XCTAssertNil(store.teslaRoutineSnapshot)
        XCTAssertTrue(store.teslaChargesManually)
        XCTAssertNil(store.effectiveGoal)
        let manual = TeslaChargingPresentation(store: store)
        XCTAssertEqual(manual.state, .paused)
        XCTAssertEqual(manual.targetPercent, 90)
    }

    @MainActor
    func testTeslaProfileShowsTruckArtNamedForTheRealCar() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh();store.chooseCarProfile("tesla:2")
        XCTAssertEqual(store.profileConnectionMode,.tesla)
        XCTAssertTrue(store.usesCybertruckArtwork)
        XCTAssertEqual(store.displayVehicleName,"Family Tesla")
    }

    @MainActor
    func testConfirmedTeslaKeyKeepsControlsOnAfterThePiCheckLapses() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:teslaSettings(active:.tesla,ready:true))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh()
        XCTAssertTrue(store.teslaKeyApproved);XCTAssertTrue(store.canSendTeslaCommands)
        // Five minutes later the Pi stops calling its check fresh; the key is still approved.
        await client.setSettings(teslaSettings(active:.tesla,ready:false));await store.refresh()
        XCTAssertTrue(store.teslaKeyApproved);XCTAssertTrue(store.canSendTeslaCommands)
        // A phone that never saw the key confirmed still asks for approval.
        let (otherDefaults,otherName)=isolatedDefaults();defer{otherDefaults.removePersistentDomain(forName:otherName)}
        let other=AppStore(defaults:otherDefaults,client:client,arguments:[],controllerID:{"pi"})
        await other.refresh()
        XCTAssertFalse(other.teslaKeyApproved);XCTAssertFalse(other.canSendTeslaCommands)
    }

    @MainActor
    func testThePisLastKeyAnswerOutlastsItsFiveMinuteCheck() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        var settings=teslaSettings(active:.tesla,ready:false);settings.connections?.tesla.keyPaired=true
        let client=MockControllerClient(settings:settings)
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh()
        XCTAssertTrue(store.teslaKeyApproved);XCTAssertTrue(store.canSendTeslaCommands)
        // Tesla says no on a later check: the phone asks for approval even though it saw the key before.
        await client.setSettings(teslaSettings(active:.tesla,ready:true));await store.refresh()
        var refused=teslaSettings(active:.tesla,ready:false);refused.connections?.tesla.keyPaired=false
        await client.setSettings(refused);await store.refresh()
        XCTAssertFalse(store.teslaKeyApproved);XCTAssertFalse(store.canSendTeslaCommands)
    }

    @MainActor
    func testTeslaRejectingTheKeyForgetsTheApproval() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:teslaSettings(active:.tesla,ready:true))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        store.commandSettleDelay = .zero
        await store.refresh()
        await client.setSettings(teslaSettings(active:.tesla,ready:false));await store.refresh()
        await client.setTeslaCommandError(ControllerConnectionError.unavailable("Tesla signed charging commands are not ready; review virtual-key pairing and the local proxy."))
        await store.sendTeslaCommand(.start)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(store.teslaKeyApproved);XCTAssertFalse(store.canSendTeslaCommands)
    }

    @MainActor
    func testProxyTroubleOnThePiKeepsTheApprovalAndSaysSo() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:teslaSettings(active:.tesla,ready:true))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        store.commandSettleDelay = .zero
        await store.refresh()
        await client.setSettings(teslaSettings(active:.tesla,ready:false));await store.refresh()
        await client.setTeslaCommandError(ControllerConnectionError.unavailable("Tesla signed charging commands are not ready; the local proxy on the Pi did not answer."))
        await store.sendTeslaCommand(.start)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertTrue(store.teslaKeyApproved, "A proxy problem is not a reason to approve the key again")
        XCTAssertEqual(TeslaMessage.friendly(store.errorMessage ?? ""),
                       "SPARC can see your Tesla, but charging control isn't ready on your SPARC box yet. Restart your SPARC box, then try again.")
        // Turning Tesla on while the key is approved but the link is down points at the Pi, not the Tesla app.
        var linkDown=teslaSettings(active:.virtual,ready:false);linkDown.connections?.tesla.keyPaired=true
        await client.setSettings(linkDown);await store.refresh();store.errorMessage=nil
        await store.activateConnection(.tesla)
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertFalse(store.errorMessage?.contains("in the Tesla app") ?? true)
        XCTAssertTrue(TeslaMessage.friendly(store.errorMessage ?? "").contains("isn't ready on your SPARC box"))
    }

    func testPiCommandErrorsAreWordedForOwners() {
        XCTAssertEqual(TeslaMessage.friendly("Tesla has not approved SPARC's virtual-key for this car. Approve SPARC in the Tesla app, then try again."),
                       "Approve SPARC in the Tesla app, then try again.")
        XCTAssertEqual(TeslaMessage.friendly("Tesla charging permission must be reviewed. Sign in with Tesla again and allow charging commands."),
                       "Your Tesla sign-in needs to be done again. Connect Tesla to continue.")
    }

    @MainActor
    func testAcceptedTeslaCommandReadsTheCarAgain() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:teslaSettings(active:.tesla,ready:true))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        store.commandSettleDelay = .zero
        await store.refresh()
        await store.sendTeslaCommand(.stop)
        let commands=await client.teslaCommands;XCTAssertEqual(commands,["charge_stop"])
        let calls=await client.teslaCalls;XCTAssertEqual(calls.last,"refresh")
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.teslaCommandMessage,"Your Tesla stopped charging.")
    }

    func testCancelledTasksAreNotReportedAsFailures() {
        XCTAssertTrue(isCancellation(CancellationError()))
        XCTAssertTrue(isCancellation(URLError(.cancelled)))
        XCTAssertFalse(isCancellation(URLError(.timedOut)))
        XCTAssertFalse(isCancellation(ControllerConnectionError.unavailable("Pi offline")))
    }

    @MainActor
    func testRapidProfileChoicesPrepareOnlyTheLastCarAndPersistOnRelaunch() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh()
        store.chooseCarProfile("tesla:2");store.chooseCarProfile("virtual");store.chooseCarProfile("tesla:1")
        XCTAssertEqual(store.profileTeslaID,"1")
        await store.prepareCarProfile()
        let calls=await client.teslaCalls;XCTAssertEqual(calls,["refresh"])
        let relaunched=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await relaunched.refresh();XCTAssertEqual(relaunched.profileTeslaID,"1")
    }

    @MainActor
    func testRemovedCarAndAnotherPhonesVehicleChangeNeverReuseTheWrongData() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        var settings=severalTeslaAccounts(active:.virtual)
        let client=MockControllerClient(settings:settings)
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh();store.chooseCarProfile("tesla:2")
        XCTAssertNil(store.profileTeslaReading);XCTAssertFalse(store.showsTelemetry)
        settings.connections?.tesla.vehicles?.removeAll { $0.id == "2" }
        await client.setSettings(settings);await store.refresh()
        XCTAssertEqual(store.profileConnectionMode,.virtual)
        XCTAssertNil(store.profileTeslaID);XCTAssertNil(store.selectedTeslaHistory)
        store.chooseCarProfile("tesla:does-not-exist")
        XCTAssertEqual(store.profileConnectionMode,.virtual)
    }

    @MainActor
    func testOfflineReadOnlyProfileKeepsIdentityAndReportsUnavailableWithoutSendingCommands() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[],controllerID:{"pi"})
        await store.refresh();store.chooseCarProfile("tesla:2")
        await client.setFailedOperations(["tesla_refresh"]);await store.prepareCarProfile()
        XCTAssertEqual(store.profileTeslaID,"2")
        XCTAssertNotNil(store.errorMessage);XCTAssertFalse(store.canSendTeslaCommands)
        let commands=await client.teslaCommands;XCTAssertTrue(commands.isEmpty)
    }

    @MainActor
    func testResultsFollowTheViewedTeslaWhileThePiChargingProviderRemainsVirtual() async {
        let (defaults,name)=isolatedDefaults();defer{defaults.removePersistentDomain(forName:name)}
        let client=MockControllerClient(settings:severalTeslaAccounts(active:.virtual))
        let store=AppStore(defaults:defaults,client:client,arguments:[])
        await store.refresh();store.chooseCarProfile("tesla:2")
        XCTAssertEqual(store.activeConnectionMode,.virtual)
        XCTAssertEqual(store.defaultHistoryCar,.tesla)
        XCTAssertNil(store.selectedTeslaHistory)
        store.chooseCarProfile("virtual")
        XCTAssertEqual(store.defaultHistoryCar,.virtual)
    }

    @MainActor
    func testAddingATeslaAccountKeepsChargingWithTheCarInUse() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: severalTeslaAccounts())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        XCTAssertTrue(store.teslaHoldsSeveralAccounts)
        XCTAssertEqual(store.teslaAccounts.map(\.id), ["a", "b", "c"])
        await store.addTeslaAccount()
        let calls = await client.teslaCalls
        XCTAssertEqual(calls, [], "Adding an account must not move charging off the Tesla")
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        await store.switchTeslaAccount()
        let afterSwitch = await client.teslaCalls
        XCTAssertEqual(afterSwitch, [], "On a Pi with several accounts, switching account adds one")
    }

    @MainActor
    func testRemovingAnotherTeslaAccountKeepsTheCarInUseAndRemovingItsOwnAccountMovesToVirtualFirst() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: severalTeslaAccounts())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.removeTeslaAccount("b")
        var calls = await client.teslaCalls
        XCTAssertEqual(calls, ["disconnect:b:tesla"])
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        XCTAssertEqual(store.connections?.tesla.vehicles?.map(\.id), ["1", "3"])
        await store.removeTeslaAccount("missing")
        calls = await client.teslaCalls
        XCTAssertEqual(calls, ["disconnect:b:tesla"], "An account the Pi doesn't list is never sent")
        await store.removeTeslaAccount("a")
        calls = await client.teslaCalls
        XCTAssertEqual(calls, ["disconnect:b:tesla", "activate:virtual", "disconnect:a:virtual"])
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertNil(store.connections?.tesla.vehicleId)
        XCTAssertEqual(store.teslaAccounts.map(\.id), ["c"])
    }

    @MainActor
    func testChoosingAnotherTeslaGoesThroughTheVirtualCarAndNeverSendsAChargeCommand() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: severalTeslaAccounts())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.useTeslaCar("1")
        var calls = await client.teslaCalls
        XCTAssertEqual(calls, [], "The car already in use is left alone")
        await store.useTeslaCar("2")
        calls = await client.teslaCalls
        XCTAssertEqual(calls, ["activate:virtual", "select:2", "refresh", "activate:tesla"])
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        XCTAssertEqual(store.connections?.tesla.vehicleId, "2")
        XCTAssertEqual(store.connections?.tesla.accountId, "b")
        XCTAssertEqual(store.chargingCarName, "Family Tesla")
        await store.useTeslaCar("not-listed")
        let after = await client.teslaCalls
        XCTAssertEqual(after, calls, "Only a car the Pi lists can be chosen")
        let commands = await client.teslaCommands
        XCTAssertTrue(commands.isEmpty)
    }

    @MainActor
    func testATeslaThatHasNotApprovedSPARCLeavesTheVirtualCarCharging() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: severalTeslaAccounts())
        await client.setUnapprovedCars(["2"])
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.useTeslaCar("2")
        let calls = await client.teslaCalls
        XCTAssertEqual(calls, ["activate:virtual", "select:2", "refresh"])
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        XCTAssertEqual(store.connections?.tesla.vehicleId, "2")
        // Not an error: the owner is told the one step left, and SPARC waits for Tesla's approval by itself.
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.isWaitingForTeslaApproval)
        XCTAssertTrue(store.teslaCommandMessage?.contains("Approve SPARC in the Tesla app") == true)
    }

    @MainActor
    func testTeslaTakesOverByItselfOnceApproved() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: severalTeslaAccounts())
        await client.setUnapprovedCars(["2"])
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.useTeslaCar("2")
        XCTAssertEqual(store.activeConnectionMode, .virtual)
        // The owner approves SPARC in the Tesla app; the next background pass switches charging over.
        await client.setUnapprovedCars([])
        await store.autopilot()
        await store.autopilot()
        XCTAssertEqual(store.activeConnectionMode, .tesla)
        XCTAssertFalse(store.isWaitingForTeslaApproval)
    }

    @MainActor
    func testAPiWithOneTeslaAccountKeepsTheOldRemoveAndSwitchBehavior() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings(active: .tesla))
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        XCTAssertFalse(store.teslaHoldsSeveralAccounts)
        await store.removeTeslaAccount("anything")
        let calls = await client.teslaCalls
        XCTAssertEqual(calls, ["activate:virtual", "disconnect:virtual"], "An older Pi gets the empty body it accepts")
        XCTAssertEqual(TeslaAccountBody.disconnect(nil), [:])
        XCTAssertEqual(TeslaAccountBody.disconnect("a"), ["accountId": .string("a")])
    }

    func testTeslaStateFromPisWithAndWithoutAccountsDecodes() throws {
        let older = #"{"configured":true,"authorized":true,"status":"connected","vehicleId":"1","vehicles":[{"id":"1","vin":"5YJ3E1EA7KF123456","displayName":"My Tesla"}]}"#
        let newer = #"{"configured":true,"authorized":true,"status":"connected","vehicleId":"2","accountId":"b","vehicles":[{"id":"1","vin":"5YJ3E1EA7KF123456","displayName":"My Tesla","accountId":"a"},{"id":"2","vin":"7SAYGDEE5PF654321","displayName":"Family Tesla","accountId":"b"}],"accounts":[{"id":"a","label":"Tesla account 1","authorized":false,"vehicleCount":1,"error":"Sign in to this Tesla account again."},{"id":"b","label":"Tesla account 2","authorized":true,"vehicleCount":1}]}"#
        let old = try JSONDecoder().decode(ControllerConnections.Tesla.self, from: Data(older.utf8))
        XCTAssertNil(old.accounts)
        XCTAssertNil(old.vehicles?.first?.accountId)
        let new = try JSONDecoder().decode(ControllerConnections.Tesla.self, from: Data(newer.utf8))
        XCTAssertEqual(new.accounts?.map(\.authorized), [false, true])
        XCTAssertEqual(new.accounts?.first?.error, "Sign in to this Tesla account again.")
        XCTAssertEqual(new.vehicles?.map(\.accountId), ["a", "b"])
        XCTAssertEqual(new.accountId, "b")
    }

    func testTeslaErrorsAreWordedForOwners() {
        XCTAssertEqual(TeslaMessage.friendly("Tesla data is stale. Wake the car in the Tesla app, then refresh before activating it."),
                       "Your Tesla didn't answer. If it's asleep, open the Tesla app to wake it, then try again.")
        XCTAssertEqual(TeslaMessage.friendly("Tesla did not accept the request; it was not retried."),
                       "Your Tesla didn't answer. If it's asleep, open the Tesla app to wake it, then try again.")
        XCTAssertEqual(TeslaMessage.friendly("Approve SPARC in the Tesla app before charging with your Tesla."),
                       "Approve SPARC in the Tesla app, then try again.")
        XCTAssertEqual(TeslaMessage.friendly("Something unrelated."), "Something unrelated.")
    }

    @MainActor
    func testTeslaCommandsDoNotInventChargingTelemetryAndVirtualEditsAreBlocked() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: teslaSettings(active: .tesla))
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        let observed = store.snapshot
        await store.chargeNow()
        XCTAssertEqual(store.snapshot, observed, "A command receipt is not a charging measurement")
        XCTAssertNotNil(store.teslaCommandMessage)
        await store.pauseCharging()
        await store.setVirtualCarState(batteryPercent: 20, pluggedIn: true)
        let commands = await client.teslaCommands
        let virtualEdits = await client.virtualStateEdits
        XCTAssertEqual(commands, ["charge_start", "charge_stop"])
        XCTAssertEqual(virtualEdits, 0)
        await client.setFailedOperations(["tesla_command"])
        await store.sendTeslaCommand(.start)
        XCTAssertNil(store.teslaCommandMessage)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.snapshot, observed)
    }

    @MainActor
    func testControllerTestCommandsUseConfirmedStatesWithoutInventingTelemetry() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let store = AppStore(defaults: defaults, client: MockControllerClient(snapshot: appTestSnapshot()), arguments: [])
        await store.refresh()
        XCTAssertTrue(store.isControllerTest)
        XCTAssertFalse(store.isDemo)
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertFalse(store.showsTelemetry)
        XCTAssertTrue(store.canControlCharging)
        await store.chargeNow()
        XCTAssertEqual(store.snapshot.state, .charging)
        XCTAssertEqual(store.snapshot.powerKW, 0)
        await store.pauseCharging()
        XCTAssertEqual(store.snapshot.state, .paused)
        await store.resumeCharging()
        XCTAssertEqual(store.snapshot.state, .charging)
        await store.endCharging()
        XCTAssertEqual(store.snapshot.state, .waiting)
        XCTAssertTrue(store.records.isEmpty)
    }

    @MainActor
    func testSmartResumeKeepsCanonicalWaitingInsteadOfInventingAnActiveCharge() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = ChargeSnapshot.demo(now: instant)
        snapshot.state = .paused
        snapshot.virtualCar = true
        snapshot.smartCharging = true
        snapshot.plannerReason = "before_window"
        snapshot.nextChargeAt = instant.addingTimeInterval(3600)
        let client = MockControllerClient(snapshot: snapshot)
        await client.setResumedState(.waiting)
        let store = AppStore(defaults: defaults, client: client, now: { instant }, arguments: [])
        await store.refresh()
        await store.resumeCharging()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.snapshot.state, .waiting)
        XCTAssertEqual(store.snapshot.powerKW, 0)
        let presentation = ChargingPresentation(snapshot: store.snapshot, mode: .smart, hasSchedule: true, now: instant)
        XCTAssertEqual(presentation.title, "Waiting for a better time")
        XCTAssertTrue(presentation.canChargeNow)
        XCTAssertFalse(presentation.canResumeSmartPlan)
    }

    @MainActor
    func testControllerTestDisconnectClearsActiveStateAndRecoversWithoutDemoData() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let client = MockControllerClient(snapshot: appTestSnapshot())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        await store.chargeNow()
        await client.setFailedOperations(["snapshot"])
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertFalse(store.isControllerTest)
        XCTAssertFalse(store.canControlCharging)
        XCTAssertFalse(store.showsTelemetry)
        XCTAssertTrue(store.records.isEmpty)
        await client.setFailedOperations([])
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .charging)
        XCTAssertTrue(store.isControllerTest)
        XCTAssertFalse(store.showsTelemetry)
    }

    @MainActor
    func testControllerTestScheduleSaveUsesControllerAndUpdatesItsGoal() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let client = MockControllerClient(snapshot: appTestSnapshot())
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        var weekly = WeeklySchedule.default
        weekly.mode = .fixed
        weekly.targetPercent = 90
        await store.saveWeekly(weekly)
        let saved = try? await client.fetchSettings()
        XCTAssertEqual(saved?.weekly, weekly)
        XCTAssertEqual(store.weekly, weekly)
        XCTAssertTrue(store.isControllerTest)
        XCTAssertFalse(store.showsTelemetry)
        let confirmed = store.snapshot
        store.setDemoMode(true)
        XCTAssertFalse(store.isDemo, "Normal live mode cannot enable example data")
        XCTAssertTrue(store.isControllerTest)
        XCTAssertFalse(store.isVirtualCarActive)
        XCTAssertEqual(store.snapshot, confirmed)
    }

    @MainActor
    func testVirtualCarDefaultsOnAtFortyAndOptOutReturnsWithDemoMode() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = demoStore(defaults)
        XCTAssertTrue(store.virtualCarEnabled)
        XCTAssertTrue(store.isVirtualCarActive)
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertEqual(store.snapshot.batteryPercent, 40)
        XCTAssertEqual(store.snapshot.state, .waiting)
        await store.setVirtualCarEnabled(false)
        XCTAssertFalse(store.isVirtualCarActive)
        XCTAssertFalse(store.canControlCharging)
        XCTAssertEqual(store.snapshot.state, .unplugged)
        let relaunched = demoStore(defaults)
        XCTAssertTrue(relaunched.virtualCarEnabled, "Every interface-test launch starts from the default demo car")
        reopenDemo(relaunched)
        XCTAssertFalse(relaunched.virtualCarEnabled)
        XCTAssertFalse(relaunched.showsTelemetry)
        await relaunched.setVirtualCarEnabled(true)
        XCTAssertEqual(relaunched.snapshot.batteryPercent, 40)
        XCTAssertEqual(relaunched.snapshot.energyKWh, 0)
    }

    @MainActor
    func testVirtualChargeAccruesElapsedEnergyAndPauseResumeEnd() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var clock = ISO8601DateFormatter().date(from: "2026-10-26T23:00:00Z")!
        let store = demoStore(defaults, now: { clock })
        var weekly = WeeklySchedule.default
        weekly.enabled = false
        await store.saveWeekly(weekly)
        await store.chargeNow()
        clock.addTimeInterval(3600)
        await store.refresh()
        XCTAssertEqual(store.snapshot.batteryPercent, 50)
        XCTAssertEqual(store.snapshot.energyKWh, 11.5, accuracy: 0.000001)
        XCTAssertEqual(store.snapshot.estimatedCost, 2.415, accuracy: 0.000001)
        await store.pauseCharging()
        clock.addTimeInterval(3600)
        await store.refresh()
        XCTAssertEqual(store.snapshot.energyKWh, 11.5, accuracy: 0.000001)
        XCTAssertEqual(store.snapshot.state, .paused)
        await store.resumeCharging()
        clock.addTimeInterval(3600)
        await store.refresh()
        XCTAssertEqual(store.snapshot.batteryPercent, 60)
        await store.endCharging()
        clock.addTimeInterval(3600)
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .waiting)
        XCTAssertEqual(store.snapshot.energyKWh, 23, accuracy: 0.000001)
        await store.resumeCharging()
        clock.addTimeInterval(24 * 3600)
        await store.refresh()
        XCTAssertEqual(store.snapshot.batteryPercent, 80)
        XCTAssertEqual(store.snapshot.state, .complete)
        XCTAssertEqual(store.snapshot.energyKWh, 40 / 0.9, accuracy: 0.000001)
        let energy = store.snapshot.energyKWh
        await store.setVirtualCarEnabled(true)
        XCTAssertEqual(store.snapshot.energyKWh, energy, "An unchanged toggle must not reset the car")
    }

    @MainActor
    func testFixedVirtualWindowStartsAtChosenTimeAndStopsAtReadyDeadline() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var clock = ISO8601DateFormatter().date(from: "2026-10-27T10:59:00Z")! // 05:59 Chicago.
        let store = demoStore(defaults, now: { clock })
        var weekly = WeeklySchedule.default
        weekly.mode = .fixed; weekly.fixedStartMinutes = 360
        await store.saveWeekly(weekly)
        XCTAssertEqual(store.snapshot.windowStart, ISO8601DateFormatter().date(from: "2026-10-27T11:00:00Z"))
        XCTAssertEqual(store.snapshot.windowEnd, ISO8601DateFormatter().date(from: "2026-10-27T11:30:00Z"))
        clock.addTimeInterval(31 * 60)
        await store.refresh()
        XCTAssertEqual(store.snapshot.batteryPercent, 45)
        XCTAssertEqual(store.snapshot.energyKWh, 5.75, accuracy: 0.000001)
        XCTAssertEqual(store.snapshot.state, .waiting)
        clock.addTimeInterval(20 * 60)
        await store.chargeNow() // Manual charging remains possible in the final buffer.
        clock.addTimeInterval(20 * 60)
        await store.refresh()
        XCTAssertEqual(store.snapshot.energyKWh, 5.75 + 11.5 / 6, accuracy: 0.000001)
        XCTAssertEqual(store.snapshot.state, .waiting)
    }

    @MainActor
    func testControllerVirtualSourceAndFailedToggleNeverClaimRealTelemetry() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let client = MockControllerClient(snapshot: .demo(),
            settings: ControllerSettings(weekly: .default, today: nil, virtualCarEnabled: true))
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        XCTAssertTrue(store.isVirtualCarActive)
        XCTAssertTrue(store.isControllerTest)
        XCTAssertFalse(store.hasLiveTelemetry)
        await client.setFailedOperations(["virtual"])
        await store.setVirtualCarEnabled(false)
        XCTAssertTrue(store.virtualCarEnabled)
        XCTAssertTrue(store.isVirtualCarActive)
        XCTAssertNotNil(store.errorMessage)
        await client.setFailedOperations(["snapshot"])
        await store.setVirtualCarEnabled(false)
        XCTAssertTrue(store.virtualCarEnabled, "An unconfirmed acknowledgement must not change the switch")
        XCTAssertFalse(store.isVirtualCarActive)
        XCTAssertEqual(store.snapshot.state, .offline)
        await client.setFailedOperations([])
        await store.refresh()
        XCTAssertFalse(store.virtualCarEnabled)
        XCTAssertFalse(store.showsTelemetry)
        store.setDemoMode(true)
        XCTAssertFalse(store.isDemo, "Normal live mode cannot enable example data")
        XCTAssertFalse(store.virtualCarEnabled, "A local mode request cannot override the confirmed Pi setting")
    }

    @MainActor
    func testRepeatedUnchangedDemoRefreshDoesNotPublishTelemetryUpdates() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let now = ISO8601DateFormatter().date(from: "2026-10-26T23:00:00Z")!
        let store = demoStore(defaults, now: { now })
        let initialSnapshot = store.snapshot
        var publicationCount = 0
        let observation = store.objectWillChange.sink { publicationCount += 1 }
        defer { observation.cancel() }
        for _ in 0..<3 { await store.refresh() }
        XCTAssertEqual(publicationCount, 0, "An unchanged polling refresh must not invalidate the interface")
        XCTAssertEqual(store.snapshot, initialSnapshot)
    }

    @MainActor
    func testFixedLateEveningStartBelongsToNightBeforeMorningDeparture() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let now = ISO8601DateFormatter().date(from: "2026-10-26T23:00:00Z")!
        let store = demoStore(defaults, now: { now })
        var weekly = WeeklySchedule.default
        weekly.mode = .fixed
        weekly.fixedStartMinutes = 23 * 60
        await store.saveWeekly(weekly)
        let goal = try XCTUnwrap(store.effectiveGoal)
        XCTAssertEqual(goal.departure, ISO8601DateFormatter().date(from: "2026-10-27T12:00:00Z"))
        XCTAssertEqual(store.snapshot.windowStart, ISO8601DateFormatter().date(from: "2026-10-27T04:00:00Z"))
        XCTAssertLessThanOrEqual(store.snapshot.windowEnd, goal.readyBy)
    }

    @MainActor
    func testEarlyOneTimeDepartureKeepsDemoWindowBeforeReadyBuffer() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let now = ISO8601DateFormatter().date(from: "2026-10-27T00:00:00Z")!
        let store = demoStore(defaults, now: { now })
        let departure = ISO8601DateFormatter().date(from: "2026-10-27T06:00:00Z")!
        await store.saveToday(target: 80, departure: departure)
        let goal = try XCTUnwrap(store.effectiveGoal)
        XCTAssertGreaterThanOrEqual(store.snapshot.windowStart, now)
        XCTAssertGreaterThan(store.snapshot.windowEnd, store.snapshot.windowStart)
        XCTAssertLessThanOrEqual(store.snapshot.windowEnd, goal.readyBy)
    }

    @MainActor
    func testDisabledDemoRoutineRemovesScheduledDeadlineAndWindow() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = demoStore(defaults)
        var weekly = WeeklySchedule.default
        weekly.enabled = false
        await store.saveWeekly(weekly)
        XCTAssertNil(store.effectiveGoal)
        XCTAssertEqual(store.displayedReadyTime, "Not scheduled")
        XCTAssertEqual(store.displayedWindow, "No charging window scheduled")
        await store.chargeNow()
        XCTAssertEqual(store.snapshot.state, .charging)
    }

    @MainActor
    func testUnconfirmedAcceptedCommandClearsLiveTelemetryAndCanRecover() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [])
        await store.refresh()
        XCTAssertTrue(store.hasLiveTelemetry)
        await client.setFailedOperations(["snapshot"])
        store.confirmRetryDelays = [.zero, .zero]
        await store.chargeNow()
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertEqual(store.snapshot.powerKW, 0)
        XCTAssertNotNil(store.connectionMessage)
        // The Pi accepted it: a lost read afterwards is not shown as a failed command.
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.isReconnecting)
        XCTAssertNil(store.pendingAction)
        XCTAssertFalse(store.busy)
        await client.setFailedOperations([])
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .charging)
        XCTAssertTrue(store.hasLiveTelemetry)
        XCTAssertNil(store.connectionMessage)
    }

    @MainActor
    func testALostReplyToACommandThePiCarriedOutIsNotAFailure() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.control = ControllerControl(sequence: 3, operation: "set_weekly")
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        store.confirmRetryDelays = []
        await store.refresh()
        await client.setCommandReply(.lost)
        await store.endCharging()
        XCTAssertNil(store.errorMessage, "The Pi's own record shows it ended the session")
        XCTAssertEqual(store.snapshot.state, .waiting)
        XCTAssertEqual(store.control?.sequence, 4)
        XCTAssertNil(store.pendingAction)
        XCTAssertFalse(store.busy)
    }

    @MainActor
    func testARequestThatNeverReachedThePiIsStillReported() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.control = ControllerControl(sequence: 3, operation: "set_weekly")
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        store.confirmRetryDelays = []
        await store.refresh()
        let before = store.snapshot.state
        await client.setCommandReply(.neverArrived)
        await store.pauseCharging()
        XCTAssertNotNil(store.errorMessage, "Nothing changed on the Pi, so the owner must know to try again")
        XCTAssertEqual(store.snapshot.state, before)
        XCTAssertEqual(store.control?.sequence, 3)
        XCTAssertNil(store.pendingAction)
    }

    // MARK: Siri

    private func waitingSnapshot() -> ChargeSnapshot {
        var snapshot = ChargeSnapshot.demo()
        snapshot.virtualCar = nil; snapshot.controlOnly = nil
        snapshot.state = .waiting; snapshot.powerKW = 0; snapshot.batteryPercent = 62
        return snapshot
    }

    @MainActor
    func testSiriStartsAndStopsChargingLikeTheButtons() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(snapshot: waitingSnapshot())
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        // Siri may start SPARC in the background: the first request reads the box by itself.
        try await store.prepareForVoice()
        XCTAssertTrue(store.isControllerConnected)
        let started = try await store.startChargingByVoice()
        XCTAssertEqual(started, "Charging started. Your car is at 62%.")
        XCTAssertEqual(store.snapshot.state, .charging)
        let again = try await store.startChargingByVoice()
        XCTAssertEqual(again, "Your car is already charging, at 62%.")
        let stopped = try await store.stopChargingByVoice()
        XCTAssertEqual(stopped, "Charging stopped. Your car is at 62%.")
        XCTAssertEqual(store.snapshot.state, .waiting, "Stop ends the session like End session; the plan stays")
        let notCharging = try await store.stopChargingByVoice()
        XCTAssertEqual(notCharging, "Your car isn't charging.")
        XCTAssertNil(store.errorMessage, "Siri's answer must not also pop up as an alert in the app")
    }

    @MainActor
    func testSiriReadyByMeansTheNextMorningAndLeavesTheRoutineAlone() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 21, minute: 15))!
        let client = MockControllerClient(snapshot: waitingSnapshot())
        let store = AppStore(defaults: defaults, client: client, now: { now }, arguments: [], controllerID: { "pi" })
        try await store.prepareForVoice()
        let routine = store.weekly
        // Siri hands over "7 AM" on whatever day it likes; SPARC means the next 7 AM.
        let sevenAM = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 7, minute: 0))!
        let reply = try await store.readyByVoice(at: sevenAM, percent: 85, calendar: calendar)
        let expected = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 7, minute: 0))!
        XCTAssertEqual(store.today?.departure, expected)
        XCTAssertEqual(store.today?.targetPercent, 85)
        XCTAssertEqual(store.weekly, routine)
        XCTAssertTrue(reply.hasPrefix("Done. Your car will be at 85% by "), reply)
        XCTAssertTrue(reply.hasSuffix("tomorrow."), reply)
        // No battery level said: the usual target is kept.
        _ = try await store.readyByVoice(at: sevenAM, percent: nil, calendar: calendar)
        XCTAssertEqual(store.today?.targetPercent, 85)
    }

    @MainActor
    func testSiriChangesTheWeeklyRoutineAndTurnsItOffAndOn() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 21, minute: 15))!
        let client = MockControllerClient(snapshot: waitingSnapshot())
        let store = AppStore(defaults: defaults, client: client, now: { now }, arguments: [], controllerID: { "pi" })
        try await store.prepareForVoice()
        let halfPastSix = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 6, minute: 30))!
        let reply = try await store.changeScheduleByVoice(time: halfPastSix, percent: 90, weekends: false, calendar: calendar)
        XCTAssertEqual(store.weekly.departureMinutes, 6 * 60 + 30)
        XCTAssertEqual(store.weekly.targetPercent, 90)
        XCTAssertNil(store.today, "The routine changes, not just tomorrow")
        XCTAssertEqual(reply, "Done. Weekdays: 90% by 6:30 AM.")
        // Weekday-only routine: there are no weekend mornings to set.
        do {
            _ = try await store.changeScheduleByVoice(time: halfPastSix, percent: nil, weekends: true, calendar: calendar)
            XCTFail("expected an explanation")
        } catch let error as SPARCVoiceError {
            XCTAssertTrue(error.message.contains("no separate weekend mornings"))
        }
        let off = try await store.setScheduleByVoice(on: false)
        XCTAssertFalse(store.weekly.enabled)
        XCTAssertTrue(off.hasPrefix("Your weekly routine is off."))
        let on = try await store.setScheduleByVoice(on: true)
        XCTAssertTrue(store.weekly.enabled)
        XCTAssertEqual(on, "Your weekly routine is on. Weekdays: 90% by 6:30 AM.")
        XCTAssertEqual(store.scheduleByVoice(), "Weekdays: 90% by 6:30 AM.")
    }

    func testSiriDepartureTimeIsAlwaysTheNextOneAhead() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
        }
        XCTAssertEqual(AppStore.nextDeparture(at: at(1, 6, 30), after: at(24, 5), calendar: calendar), at(24, 6, 30))
        XCTAssertEqual(AppStore.nextDeparture(at: at(1, 6, 30), after: at(24, 7), calendar: calendar), at(25, 6, 30))
        XCTAssertEqual(AppStore.spokenTime(at(24, 22), now: at(24, 21), calendar: calendar).hasSuffix("today"), true)
    }

    @MainActor
    func testSiriWithoutAControllerOrConnectionSaysWhatToDo() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let unpaired = AppStore(defaults: defaults, client: MockControllerClient(), arguments: [], controllerID: { nil })
        do { try await unpaired.prepareForVoice(); XCTFail("An unpaired app has nothing to reach") }
        catch { XCTAssertEqual(error as? SPARCVoiceError, SPARCVoiceError("Open SPARC and connect your SPARC box first.")) }

        let away = AppStore(defaults: defaults, client: MockControllerClient(failedOperations: ["settings"]),
                            arguments: [], controllerID: { "pi" })
        do { try await away.prepareForVoice(); XCTFail("An unreachable box must not be reported as done") }
        catch { XCTAssertTrue((error as? SPARCVoiceError)?.message.contains("can't reach") == true) }
        try? await away.prepareForVoice(requireConnection: false)
        XCTAssertEqual(away.chargeStatusByVoice(), "SPARC can't reach your SPARC box right now.")
    }

    @MainActor
    func testSiriStatusReadsBatteryAndState() async throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = AppStore(defaults: defaults, client: MockControllerClient(snapshot: waitingSnapshot()),
                             arguments: [], controllerID: { "pi" })
        try await store.prepareForVoice(requireConnection: false)
        XCTAssertTrue(store.chargeStatusByVoice().hasPrefix("Your car is at 62%, waiting for cheaper power."))
    }

    /// Measured on a real Pi over Bluetooth: Pause took 8 to 10 seconds, most of it two reads after the Pi had
    /// already answered with the new state. That answer is now the confirmation.
    @MainActor
    func testAChargingCommandShowsThePisReplyWithoutReadingAgain() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var live = ChargeSnapshot.demo(); live.virtualCar = true; live.state = .charging
        let client = MockControllerClient(snapshot: live)
        var settings = await client.settings; settings.control = ControllerControl(sequence: 4, operation: "resume")
        await client.setSettings(settings)
        var stamped = live; stamped.control = settings.control; await client.setSnapshot(stamped)
        await client.setRepliesWithState(true)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        let readsBefore = (await client.snapshotReads, await client.settingsReads)
        await store.pauseCharging()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.snapshot.state, .paused)
        XCTAssertEqual(store.control?.sequence, 5)
        let readsAfter = (await client.snapshotReads, await client.settingsReads)
        XCTAssertEqual(readsAfter.0, readsBefore.0, "no second snapshot read")
        XCTAssertEqual(readsAfter.1, readsBefore.1, "no settings read")

        // A reply without the Pi's change record still works: the app reads the state, as before.
        await client.setRepliesWithState(false)
        await store.resumeCharging()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.snapshot.state, .charging)
        let readsLater = await client.settingsReads
        XCTAssertGreaterThan(readsLater, readsAfter.1)
    }

    /// Over Bluetooth the history and savings reports take 4 and 9 seconds, and a tap waits behind them,
    /// so the background poll leaves them to the screens that show them.
    @MainActor
    func testTheBluetoothPollLeavesLargeReportsToTheirScreens() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var live = ChargeSnapshot.demo(); live.virtualCar = true
        let client = MockControllerClient(snapshot: live)
        await client.setSlowLink(true)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        var reads = (await client.historyReads, await client.savingsReads)
        XCTAssertEqual(reads.0, 0); XCTAssertEqual(reads.1, 0)
        await store.refreshCombinedSavings()
        reads = (await client.historyReads, await client.savingsReads)
        XCTAssertEqual(reads.1, 1, "the Savings screen still loads its report")

        await client.setSlowLink(false)
        let fast = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await fast.refresh()
        reads = (await client.historyReads, await client.savingsReads)
        XCTAssertEqual(reads.0, 1, "on Wi-Fi the poll keeps them fresh as before")
        XCTAssertEqual(reads.1, 2)
    }

    /// Found on a real Pi with no internet: its clock was 6 days behind, so "Last sync" read "147 h ago"
    /// right after a sync. Last sync is the phone's own read time; the Pi's wrong clock gets its own warning.
    @MainActor
    func testLastSyncIsThePhonesReadTimeAndAWrongPiClockIsFlagged() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var clock = ISO8601DateFormatter().date(from: "2026-11-26T01:00:00Z")!
        var pi = ChargeSnapshot.demo(now: clock.addingTimeInterval(-147 * 3600)); pi.virtualCar = true
        let client = MockControllerClient(snapshot: pi)
        let store = AppStore(defaults: defaults, client: client, now: { clock }, arguments: [], controllerID: { "pi" })
        XCTAssertNil(store.lastSync)
        await store.refresh()
        XCTAssertEqual(store.lastSync, clock)
        XCTAssertEqual(store.controllerClockOffset, -147 * 3600)
        XCTAssertEqual(SPARCFormat.clockOffset(-147 * 3600), "6 days behind")

        // A Pi that is right, give or take Bluetooth delay, raises nothing.
        clock = clock.addingTimeInterval(60)
        pi.updatedAt = clock.addingTimeInterval(-3); await client.setSnapshot(pi)
        await store.refresh()
        XCTAssertEqual(store.lastSync, clock)
        XCTAssertNil(store.controllerClockOffset)

        // A Tesla reading carries the car's last report, not the Pi's clock: an old one is no clock warning.
        clock = clock.addingTimeInterval(60)
        var tesla = pi; tesla.virtualCar = false; tesla.controlOnly = false
        tesla.updatedAt = clock.addingTimeInterval(-5 * 3600); await client.setSnapshot(tesla)
        await store.refresh()
        XCTAssertEqual(store.lastSync, clock)
        XCTAssertNil(store.controllerClockOffset)
        XCTAssertEqual(SPARCFormat.clockOffset(3 * 3600 + 20), "3 hours ahead")
        XCTAssertEqual(SPARCFormat.clockOffset(-12 * 60), "12 minutes behind")
    }

    @MainActor
    func testFreshDemoLaunchAlwaysWaitsAndKeepsSavedRoutine() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let first = demoStore(defaults, client: client)
        var changed = WeeklySchedule.default
        changed.targetPercent = 90
        await first.saveWeekly(changed)
        await first.chargeNow()
        XCTAssertEqual(first.snapshot.state, .charging)
        let relaunched = demoStore(defaults, client: client)
        XCTAssertEqual(relaunched.snapshot.state, .waiting)
        XCTAssertEqual(relaunched.snapshot.powerKW, 0)
        XCTAssertEqual(relaunched.weekly, .default, "Every interface-test launch starts from the default routine")
        reopenDemo(relaunched)
        XCTAssertEqual(relaunched.snapshot.state, .waiting)
        XCTAssertEqual(relaunched.snapshot.powerKW, 0)
        XCTAssertEqual(relaunched.weekly.targetPercent, 90)
    }

    @MainActor
    func testTodayOverrideExpiresWithoutRewritingSavedWeeklySchedule() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var clock = ISO8601DateFormatter().date(from: "2026-10-26T23:00:00Z")!
        let store = demoStore(defaults, now: { clock })
        var weekly = WeeklySchedule.default
        weekly.targetPercent = 85
        await store.saveWeekly(weekly)
        let departure = clock.addingTimeInterval(3600)
        await store.saveToday(target: 95, departure: departure)
        XCTAssertEqual(store.snapshot.targetPercent, 95)
        XCTAssertEqual(store.weekly, weekly)
        clock = departure
        await store.refresh()
        XCTAssertNil(store.today)
        XCTAssertEqual(store.snapshot.targetPercent, 85)
        XCTAssertEqual(store.weekly, weekly)
        let relaunched = demoStore(defaults, now: { clock })
        reopenDemo(relaunched)
        XCTAssertNil(relaunched.today)
        XCTAssertEqual(relaunched.weekly, weekly)
    }

    @MainActor
    func testLiveModeStartsWithNoDemoMetrics() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let store = AppStore(defaults: defaults, client: MockControllerClient(), arguments: [])
        XCTAssertFalse(store.isDemo)
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertEqual(store.snapshot.batteryPercent, 0)
        XCTAssertEqual(store.snapshot.monthlySavings, 0)
        XCTAssertEqual(store.snapshot.currentRateCents, 0)
        XCTAssertTrue(store.records.isEmpty)
    }

    @MainActor
    func testFailedLiveCommandDoesNotOptimisticallyChangeChargingState() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let store = AppStore(defaults: defaults,
            client: MockControllerClient(failedOperations: ["command"]), arguments: [])
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .waiting)
        await store.chargeNow()
        XCTAssertEqual(store.snapshot.state, .waiting)
        XCTAssertEqual(store.snapshot.powerKW, 0)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(store.busy)
    }

    @MainActor
    func testFailedLiveSettingsSaveLeavesOldRoutine() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let store = AppStore(defaults: defaults,
            client: MockControllerClient(failedOperations: ["save"]), arguments: [])
        var changed = WeeklySchedule.default
        changed.targetPercent = 95
        await store.saveWeekly(changed)
        XCTAssertEqual(store.weekly, .default)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(store.busy)
    }

    @MainActor
    func testFailedLiveRefreshDoesNotShowSampleDataAsCurrent() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let store = AppStore(defaults: defaults,
            client: MockControllerClient(failedOperations: ["settings"]), arguments: [])
        await store.refresh()
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(store.weekly, .default)
        XCTAssertEqual(store.snapshot.monthlySavings, 0)
        XCTAssertNotNil(store.connectionMessage)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testControllerSettingsLoadEvenWhenVehicleTelemetryIsUnavailable() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let now = ISO8601DateFormatter().date(from: "2026-10-26T23:00:00Z")!
        var weekly = WeeklySchedule.default
        weekly.targetPercent = 85
        let today = TodayOverride(targetPercent: 95, departure: now.addingTimeInterval(3600))
        let client = MockControllerClient(settings: ControllerSettings(weekly: weekly, today: today),
                                          failedOperations: ["snapshot"])
        let store = AppStore(defaults: defaults, client: client, now: { now }, arguments: [])
        await store.refresh()
        XCTAssertEqual(store.weekly, weekly)
        XCTAssertEqual(store.today, today)
        XCTAssertEqual(store.displayedTarget, "95%")
        XCTAssertEqual(store.snapshot.state, .offline)
        XCTAssertFalse(store.hasLiveTelemetry)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNotNil(store.connectionMessage)
    }

    @MainActor
    func testMalformedStoredSettingsFallBackToDefaults() throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var bad = WeeklySchedule.default
        bad.targetPercent = 150
        defaults.set(try JSONEncoder().encode(ControllerSettings(weekly: bad, today: nil)), forKey: "sparc.demo.settings.v1")
        let store = AppStore(defaults: defaults, client: MockControllerClient(), arguments: [])
        XCTAssertEqual(store.weekly, .default)
        XCTAssertEqual(store.snapshot.targetPercent, 80)
    }

    @MainActor
    func testMalformedStoredOverrideIsDiscarded() throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let invalid = TodayOverride(targetPercent: 101, departure: .now.addingTimeInterval(3600))
        defaults.set(try JSONEncoder().encode(ControllerSettings(weekly: .default, today: invalid)), forKey: "sparc.demo.settings.v1")
        let store = AppStore(defaults: defaults, client: MockControllerClient(), arguments: [])
        XCTAssertNil(store.today)
        XCTAssertEqual(store.snapshot.targetPercent, 80)
    }

    @MainActor
    func testSampleRecordsGiveASixNightStreakAndFourOfSixMilestones() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = demoStore(defaults)
        XCTAssertEqual(store.smartNightStreak, 6)
        let nights = store.recentNights(7)
        XCTAssertEqual(nights.map(\.charged), [true, true, true, true, true, true, false])
        XCTAssertEqual(nights.last?.isTonight, true)
        let milestones = store.milestones
        XCTAssertEqual(milestones.filter(\.unlocked).map(\.id), ["first", "run5", "save10", "kwh100"])
        XCTAssertEqual(milestones.first { $0.id == "save25" }?.detail, "$8.92 to go")
        XCTAssertEqual(milestones.first { $0.id == "run10" }?.detail, "4 to go")
        XCTAssertEqual(store.displayVehicleName, "Cybertruck")
    }

    @MainActor
    func testNoRecordsMeansNoStreakAndNothingUnlocked() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "sparc.demoMode")
        let store = AppStore(defaults: defaults, client: MockControllerClient(), arguments: [])
        XCTAssertEqual(store.smartNightStreak, 0)
        XCTAssertTrue(store.milestones.allSatisfy { !$0.unlocked })
        XCTAssertEqual(store.milestones.first { $0.id == "save10" }?.detail, "$10.00 to go")
    }

    func testAgoNeverTicksBySeconds() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-45), now: now), "Just now")
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-125), now: now), "2 min ago")
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-7300), now: now), "2 h ago")
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-30 * 3_600), now: now), "Yesterday")
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-4 * 86_400), now: now), "4 days ago")
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-33 * 86_400), now: now), "4 weeks ago")
        XCTAssertEqual(SPARCFormat.ago(now.addingTimeInterval(-90 * 86_400), now: now), "3 months ago")
    }
}

/// The SPARC box's name (SPARC until renamed), disconnecting this phone, and resetting the box.
final class BoxProfileTests: XCTestCase {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let name = "SPARC.Tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @MainActor
    func testTheBoxIsCalledSparcUntilRenamedAndTheNameComesFromThePi() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        // A Pi from before names sends none.
        await store.refresh()
        XCTAssertEqual(store.boxName, "SPARC")
        let ok1 = await store.renameBox("  Garage   box ")
        XCTAssertTrue(ok1)
        XCTAssertEqual(store.boxName, "Garage box")
        let sent = await client.profileSaves
        XCTAssertEqual(sent, ["Garage box"])
        // Another phone renamed it: the next read shows the new name.
        var settings = await client.settings
        settings.profile = ControllerProfile(name: "Home")
        await client.setSettings(settings)
        await store.refresh()
        XCTAssertEqual(store.boxName, "Home")
        // Empty goes back to SPARC; the Pi is sent an empty name.
        let ok2 = await store.renameBox("   ")
        XCTAssertTrue(ok2)
        XCTAssertEqual(store.boxName, "SPARC")
        let all = await client.profileSaves
        XCTAssertEqual(all.last, "")
    }

    @MainActor
    func testATooLongNameIsNeverSent() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        let ok3 = await store.renameBox(String(repeating: "x", count: 31))
        XCTAssertFalse(ok3)
        XCTAssertNotNil(store.errorMessage)
        let sent = await client.profileSaves
        XCTAssertEqual(sent, [])
        XCTAssertEqual(store.boxName, "SPARC")
    }

    @MainActor
    func testResettingTheBoxReadsItCleanAndForgetsThisPhonesLinksToTheOldSetup() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "Garage")
        settings.control = ControllerControl(sequence: 7, operation: "set_weekly")
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        XCTAssertEqual(store.boxName, "Garage")
        store.chooseCarProfile("virtual")
        XCTAssertNotNil(defaults.string(forKey: "sparc.carProfile.v1.pi"))
        let ok4 = await store.resetController()
        XCTAssertTrue(ok4)
        let resets = await client.resets
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(store.boxName, "SPARC")
        XCTAssertEqual(store.control?.sequence, 8, "The reset continues the Pi's change count, so every phone applies it")
        XCTAssertNil(defaults.string(forKey: "sparc.carProfile.v1.pi"))
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testResettingForANewOwnerSendsItsOwnConfirmationAndReadsNothingAfter() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "Garage")
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        store.chooseCarProfile("virtual")
        let reads = await client.settingsReads
        for key in ["sparc.teslaKeyConfirmed.v1.pi", "sparc.controller.history.v1.pi", "sparc.combinedSavings.v1.pi"] {
            defaults.set(Data("old owner".utf8), forKey: key)
        }
        let ok = await store.resetForNewOwner()
        XCTAssertTrue(ok)
        for key in ["sparc.teslaKeyConfirmed.v1.pi", "sparc.controller.history.v1.pi", "sparc.combinedSavings.v1.pi"] {
            XCTAssertNil(defaults.object(forKey: key), "Nothing of the last owner's box stays on this iPhone: \(key)")
        }
        let newOwner = await client.newOwnerResets, plain = await client.resets
        XCTAssertEqual(newOwner, 1)
        XCTAssertEqual(plain, 0, "A new-owner reset is not the everyday reset")
        let readsAfter = await client.settingsReads
        XCTAssertEqual(readsAfter, reads, "Any read would put this iPhone back on the box's list of phones")
        XCTAssertNil(defaults.string(forKey: "sparc.carProfile.v1.pi"))
        XCTAssertNil(store.pendingAccountAction)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testANewOwnerResetWaitsForAChangeOnItsWayInsteadOfSkippingIt() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient()
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        let checkpoint = ReadCheckpoint()
        await client.pauseNextCommand(at: checkpoint)
        let mutation = Task { await store.chargeNow() }
        await checkpoint.waitUntilEntered()
        XCTAssertTrue(store.busy)
        let reset = Task { await store.resetForNewOwner() }
        for _ in 0..<20 { await Task.yield() }
        let early = await client.newOwnerResets
        XCTAssertEqual(early, 0, "Nothing is sent while the other change is on its way")
        await checkpoint.release()
        await mutation.value
        let ok = await reset.value
        XCTAssertTrue(ok, "The reset runs once the box is free, rather than reporting success without being sent")
        let sent = await client.newOwnerResets
        XCTAssertEqual(sent, 1)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testAPhoneLeftOnABoxResetForANewOwnerLetsItGo() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = ["sparc.carProfile.v1.pi", "sparc.teslaKeyConfirmed.v1.pi", "sparc.controller.history.v1.pi", "sparc.combinedSavings.v1.pi"]
        let client = MockControllerClient(settings: ControllerSettings(weekly: .default, today: nil), failedOperations: ["givenAway"])
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        for key in keys { defaults.set(Data("old owner".utf8), forKey: key) }
        await store.refresh()
        XCTAssertEqual(store.boxGivenAway, "pi", "Another phone gave the box away: this iPhone learns it from the box's refusal")
        store.forgetGivenAwayBox("pi")
        XCTAssertNil(store.boxGivenAway)
        for key in keys { XCTAssertNil(defaults.object(forKey: key), key) }
        // An everyday failure is not a box given away.
        let other = AppStore(defaults: defaults, client: MockControllerClient(failedOperations: ["snapshot", "settings"]), arguments: [], controllerID: { "pi" })
        await other.refresh()
        XCTAssertNil(other.boxGivenAway)
    }

    @MainActor
    func testANewOwnerResetThePiRefusesChangesNothingHere() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let client = MockControllerClient(settings: ControllerSettings(weekly: .default, today: nil), failedOperations: ["new-owner"])
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        store.chooseCarProfile("virtual")
        let ok = await store.resetForNewOwner()
        XCTAssertFalse(ok)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertNotNil(defaults.string(forKey: "sparc.carProfile.v1.pi"), "Nothing here changes when the box says no")
        XCTAssertNil(store.pendingAccountAction)
    }

    @MainActor
    func testAResetThePiRefusesChangesNothingHere() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "Garage")
        let client = MockControllerClient(settings: settings, failedOperations: ["reset"])
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        let ok5 = await store.resetController()
        XCTAssertFalse(ok5)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.boxName, "Garage")
        XCTAssertNil(store.pendingAccountAction)
    }

    @MainActor
    func testAnotherPhonesResetIsNoticedHere() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "Garage")
        settings.control = ControllerControl(sequence: 4, operation: "set_weekly")
        let client = MockControllerClient(settings: settings)
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        store.chooseCarProfile("virtual")
        // The other phone's reset, as this phone reads it next.
        try? await client.resetController()
        await store.refresh()
        XCTAssertEqual(store.boxName, "SPARC")
        XCTAssertEqual(store.control?.operation, "reset_controller")
        XCTAssertNil(defaults.string(forKey: "sparc.carProfile.v1.pi"))
    }

    @MainActor
    func testDisconnectingAsksThePiToForgetThisPhoneAndForgetsItEvenWhenThePiIsAway() async {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ControllerSettings(weekly: .default, today: nil)
        settings.profile = ControllerProfile(name: "Garage")
        let client = MockControllerClient(settings: settings, failedOperations: ["forget"])
        let store = AppStore(defaults: defaults, client: client, arguments: [], controllerID: { "pi" })
        await store.refresh()
        await store.disconnectThisPhone()
        let forgets = await client.phoneForgets
        XCTAssertEqual(forgets, 1)
        XCTAssertNil(store.profileName)
        XCTAssertEqual(store.boxName, "SPARC")
        XCTAssertNil(store.pendingAccountAction)
    }

    func testBoxNamesAreCleanedAndShortenedToInitials() {
        XCTAssertEqual(BoxName.clean("  Home \n Garage "), "Home Garage")
        XCTAssertNil(BoxName.clean("   "))
        XCTAssertEqual(BoxName.initials("SPARC"), "S")
        XCTAssertEqual(BoxName.initials("home garage"), "HG")
        XCTAssertFalse(BoxName.isTooLong(String(repeating: "x", count: 30)))
        XCTAssertTrue(BoxName.isTooLong(String(repeating: "x", count: 31)))
    }
}
