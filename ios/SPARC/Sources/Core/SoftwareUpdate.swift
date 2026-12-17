import Foundation
import Combine

/// SPARC box software updates (see sparc-pi docs/OTA.md). The box decides everything that matters: it checks the
/// release's signature against keys pinned on the box, waits until charging is safe, installs, checks itself and
/// rolls back on its own. This iPhone only shows what the box says and passes on the owner's choice, bound to the
/// exact release the owner saw (its digest). A push only opens this screen; it never carries an install.
struct SoftwareUpdateStatus: Decodable, Equatable, Sendable {
    struct Release: Decodable, Equatable, Sendable {
        let releaseId: String
        let version: String?
        let notes: [String]?
        let size: Int?
        let publishedAt: String?
        let channel: String?
    }
    struct Installed: Decodable, Equatable, Sendable {
        let releaseId: String
        let version: String?
        let counter: Int?
        let publishedAt: String?
    }
    /// What ran before the last install; "legacy" for software from before updates.
    struct Previous: Decodable, Equatable, Sendable {
        let releaseId: String?
        let version: String?
    }
    struct Box: Decodable, Equatable, Sendable {
        let board: String?
        let boardName: String?
        let installed: Installed?
        let legacyCode: String?
        let updaterReady: Bool
        let previous: Previous?
    }
    struct Offer: Decodable, Equatable, Sendable {
        let offerId: String
        let releaseId: String
        let version: String
        let channel: String?
        let notes: [String]?
        let size: Int?
        let publishedAt: String?
        let expiresAt: String?
        /// SHA-256 of the signed package. A choice is only accepted for this exact package.
        let digest: String
        let restartSeconds: Int?
        let status: String?
        let compatible: Bool?
        let reason: String?
        let minApp: String?
    }
    struct Request: Decodable, Equatable, Sendable {
        let releaseId: String
        let at: String?
        let status: String?
    }
    struct Decision: Decodable, Equatable, Sendable {
        let decision: String
        let at: String?
        let by: String?
        let remindAt: String?
    }
    struct Job: Decodable, Equatable, Sendable {
        let id: String?
        let releaseId: String?
        let version: String?
        let phase: String
        let detail: String?
        let auto: Bool?
        let notBefore: String?
        let nextChance: String?
    }
    struct Result: Decodable, Equatable, Sendable {
        let outcome: String
        let reason: String?
        let version: String?
        let releaseId: String?
        let at: String?
        let previous: Previous?
    }
    struct Auto: Decodable, Equatable, Sendable {
        let enabled: Bool
        let preferredMinutes: Int
    }

    let version: Int
    let status: String
    let box: Box
    let offer: Offer?
    let requestable: Release?
    let request: Request?
    let decision: Decision?
    let job: Job?
    let lastResult: Result?
    let lastCheck: String?
    let lastCheckOk: Bool?
    let auto: Auto
    /// Update notifications for this iPhone (on unless turned off); nil when the box doesn't know this iPhone.
    let notify: Bool?

    enum State: Equatable, Sendable {
        case upToDate, available, scheduled, requestable, requested, downloading, verifying, queued, waiting,
             installing, paused, offline, failed, rolledBack, unavailable, unknown
    }

    var state: State {
        switch status {
        case "upToDate": .upToDate
        case "available": .available
        case "scheduled": .scheduled
        case "requestable": .requestable
        case "requested": .requested
        case "downloading": .downloading
        case "verifying": .verifying
        case "queued": .queued
        case "waiting": .waiting
        case "installing": .installing
        case "paused": .paused
        case "offline": .offline
        case "failed": .failed
        case "rolled_back": .rolledBack
        case "unavailable": .unavailable
        default: .unknown
        }
    }

    /// Something for the owner to look at: shown in Settings even when notifications are off.
    var needsAttention: Bool { [.available, .requestable, .failed, .rolledBack].contains(state) }

    /// Version text: "1.2.0", or "Legacy cb901b6" for software from before updates.
    var installedText: String {
        if let installed = box.installed { return installed.version ?? installed.releaseId }
        return ["Legacy", box.legacyCode].compactMap { $0 }.joined(separator: " ")
    }
}

/// The six requests to the box. Only `status` works from any app; the rest need SPARC 0.3.5 or later.
enum SoftwareUpdateRequest: Equatable, Sendable {
    enum Choice: String, Sendable { case install, tonight, later, decline }

    case status
    case check
    case request(releaseId: String)
    case decide(offer: SoftwareUpdateStatus.Offer, choice: Choice)
    case setAuto(enabled: Bool, preferredMinutes: Int?)
    case setNotify(enabled: Bool)

    var operation: String {
        switch self {
        case .status: "software_update_status"
        case .check: "software_update_check"
        case .request: "software_update_request"
        case .decide: "software_update_decide"
        case .setAuto: "software_update_set_auto"
        case .setNotify: "software_update_set_notify"
        }
    }

    var body: [String: WireValue] {
        switch self {
        case .status, .check: return [:]
        case .request(let releaseId): return ["releaseId": .string(releaseId)]
        case .decide(let offer, let choice):
            return ["offerId": .string(offer.offerId), "releaseId": .string(offer.releaseId),
                    "digest": .string(offer.digest), "decision": .string(choice.rawValue)]
        case .setAuto(let enabled, let minutes):
            var body: [String: WireValue] = ["enabled": .bool(enabled)]
            if let minutes { body["preferredMinutes"] = .number(Double(minutes)) }
            return body
        case .setNotify(let enabled): return ["enabled": .bool(enabled)]
        }
    }

    /// Reads can be repeated safely; a choice is never sent twice.
    static let reads: Set<String> = ["software_update_status", "software_update_check"]

    static func decode(_ body: [String: WireValue]) throws -> SoftwareUpdateStatus {
        struct Reply: Decodable { let softwareUpdate: SoftwareUpdateStatus }
        let reply = try ControllerJSON.decoder.decode(Reply.self, from: ControllerJSON.encoder.encode(body))
        guard reply.softwareUpdate.version >= 1 else { throw ControllerConnectionError.invalidMessage }
        return reply.softwareUpdate
    }

    /// A box from before software updates (cb901b6 and earlier) doesn't know these requests.
    static let legacyMessage = "This SPARC box needs a one-time update before it can update itself."
    static func isUnsupported(_ error: Error) -> Bool {
        if case ControllerConnectionError.unavailable(let message) = error {
            return message.contains("support that operation") || message == legacyMessage
        }
        return false
    }
}

/// A tapped software update push: only which box, so SPARC can ask that box itself. Nothing else is trusted.
enum SoftwareUpdatePush {
    static func box(from userInfo: [AnyHashable: Any]) -> String? {
        guard let sparc = userInfo["sparc"] as? [String: Any], sparc["kind"] as? String == "software-update",
              let box = sparc["box"] as? String, let uuid = UUID(uuidString: box) else { return nil }
        return uuid.uuidString.lowercased()
    }
}

/// Words and times for the Software Update screen.
enum SoftwareUpdateWording {
    static func title(_ status: SoftwareUpdateStatus) -> String {
        switch status.state {
        case .upToDate: "Up to date"
        case .available: "Update available"
        case .scheduled: status.decision?.decision == "tonight" ? "Installs tonight" : "Install approved"
        case .requestable: "Update available"
        case .requested: status.request?.status == "declined" ? "Request declined" : "Requested"
        case .downloading: "Downloading"
        case .verifying: "Verifying"
        case .queued: "Queued"
        case .waiting: "Waiting for charging to finish"
        case .installing:
            switch status.job?.phase {
            case "restarting": "Restarting"
            case "checking": "Checking health"
            default: "Installing"
            }
        case .paused: "Paused"
        case .offline: "Can't check right now"
        case .failed: "Update failed"
        case .rolledBack: "Rolled back"
        case .unavailable: "Needs a one-time update"
        case .unknown: "Update"
        }
    }

    static func symbol(_ state: SoftwareUpdateStatus.State) -> String {
        switch state {
        case .upToDate: "checkmark.seal"
        case .available, .requestable: "arrow.down.circle"
        case .scheduled, .queued, .waiting: "clock"
        case .requested: "paperplane"
        case .downloading, .verifying, .installing: "arrow.triangle.2.circlepath"
        case .paused: "pause.circle"
        case .offline: "wifi.exclamationmark"
        case .failed: "exclamationmark.triangle"
        case .rolledBack: "arrow.uturn.backward.circle"
        case .unavailable, .unknown: "shippingbox"
        }
    }

    static func size(_ bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func restart(_ seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        return seconds < 90 ? "Restarts for about \(max(1, (seconds + 29) / 60)) min" : "Restarts for about \((seconds + 59) / 60) min"
    }

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    static func date(_ text: String?) -> Date? { text.flatMap { iso.date(from: $0) } }

    /// "Dec 16" in the box's time zone.
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = SPARCFormat.zone
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

    /// Minutes after midnight (the box's time zone) as "11:00 PM".
    static func time(minutes: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = SPARCFormat.zone
        let start = calendar.startOfDay(for: Date())
        let date = calendar.date(byAdding: .minute, value: max(0, min(1439, minutes)), to: start) ?? start
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = SPARCFormat.zone
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }
}

/// The Software Update screen's state for the box in use. Every answer comes from the box itself.
@MainActor
final class SoftwareUpdates: ObservableObject {
    @Published private(set) var status: SoftwareUpdateStatus?
    /// False for a box from before software updates; nil until known.
    @Published private(set) var supported: Bool?
    @Published private(set) var working: SoftwareUpdateRequest?
    @Published var errorMessage: String?
    /// A software update push was tapped for the box in use (or one this iPhone switched to).
    @Published var openRequested = false

    private let client: () -> any ControllerClient
    private let currentBox: () -> String?
    private var askedBox: String?
    private var watchers: Set<AnyCancellable> = []

    init(client: @escaping () -> any ControllerClient, currentBox: @escaping () -> String?) {
        self.client = client
        self.currentBox = currentBox
    }

    /// Watches a box switch: nothing from the previous box stays on screen.
    func follow(_ boxes: some Publisher<String?, Never>) {
        boxes.removeDuplicates().sink { [weak self] box in
            guard let self, box != self.askedBox else { return }
            self.status = nil; self.supported = nil; self.errorMessage = nil; self.askedBox = nil
        }.store(in: &watchers)
    }

    /// Reads the box's update status. Quiet: an unreachable box keeps the last answer.
    func refresh() async {
        guard let box = currentBox() else { status = nil; supported = nil; return }
        await send(.status, box: box)
    }

    /// Asks once per box per launch, for the Settings badge.
    func refreshIfNeeded() async {
        guard let box = currentBox(), box != askedBox || status == nil, supported != false else { return }
        await send(.status, box: box)
    }

    func perform(_ request: SoftwareUpdateRequest) async {
        guard working == nil, let box = currentBox() else { return }
        await send(request, box: box)
    }

    private func send(_ request: SoftwareUpdateRequest, box: String) async {
        let changes = !SoftwareUpdateRequest.reads.contains(request.operation) || request == .check
        if changes { working = request; errorMessage = nil }
        defer { if changes { working = nil } }
        do {
            let value = try await client().softwareUpdate(request)
            guard currentBox() == box else { return }
            askedBox = box
            supported = true
            if status != value { status = value }
            if request != .status { errorMessage = nil }
        } catch where SoftwareUpdateRequest.isUnsupported(error) {
            guard currentBox() == box else { return }
            askedBox = box
            supported = false
            status = nil
        } catch is CancellationError {
        } catch {
            guard currentBox() == box else { return }
            if changes || status == nil { errorMessage = error.localizedDescription }
        }
    }
}
