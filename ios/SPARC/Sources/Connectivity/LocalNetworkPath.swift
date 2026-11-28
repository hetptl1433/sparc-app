import Foundation
import Network

/// Whether the phone is on a Wi-Fi or wired network, and a number that changes whenever it joins,
/// leaves or switches one, so the controller route is worked out again for the new network.
struct LocalNetworkState: Equatable, Sendable {
    var onLocalNetwork: Bool
    var generation: Int
}

protocol LocalNetworkPath: Sendable {
    func current() async -> LocalNetworkState
}

/// The phone's network as iOS reports it. Nothing is sent anywhere; this only watches the path.
final class SystemLocalNetworkPath: LocalNetworkPath, @unchecked Sendable {
    static let shared = SystemLocalNetworkPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    // Until iOS reports the path, assume a home network so the first request tries Wi-Fi.
    private var state = LocalNetworkState(onLocalNetwork: true, generation: 0)
    private var lastPath: String?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in self?.update(path) }
        monitor.start(queue: DispatchQueue(label: "sparc.local-network", qos: .utility))
    }

    func current() async -> LocalNetworkState { snapshot() }

    private func snapshot() -> LocalNetworkState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    private func update(_ path: NWPath) {
        let local = path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
        // The gateway differs between networks even when the Wi-Fi interface stays the same.
        let description = "\(local)|" + path.availableInterfaces.map(\.name).joined(separator: ",")
            + "|" + path.gateways.map { "\($0)" }.joined(separator: ",")
        lock.lock(); defer { lock.unlock() }
        guard description != lastPath else { return }
        lastPath = description
        state = LocalNetworkState(onLocalNetwork: local, generation: state.generation + 1)
    }
}
