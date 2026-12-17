import Foundation
import Security

struct PairedController: Codable, Equatable, Sendable {
    let deviceID: String
    let deviceName: String
    var host: String
    var port: Int = 8766
    let setupKey: String
    /// Missing in existing saved pairings: those continue to use the LAN transport.
    var bluetoothPeripheralID: String? = nil
    /// The box's id on the SPARC relay once the owner turned on remote access; nil means nearby only.
    var remoteBoxID: String? = nil

    /// The name the Pi advertises over Bluetooth ("SPARC-" and the first four characters
    /// of its ID). Every app-test Pi reports the same deviceName, so this is what tells
    /// two controllers apart, and it matches the nearby list.
    var bluetoothName: String { "SPARC-" + deviceID.prefix(4).uppercased() }
    var displayName: String { "\(bluetoothName) · \(deviceName)" }
}

protocol ControllerCredentialStore: Sendable {
    /// The controller the app uses now.
    func load() throws -> PairedController?
    func save(_ controller: PairedController) throws
    func clear() throws
    /// Other controllers kept on this iPhone to switch back to. Never used for controls.
    func loadOthers() throws -> [PairedController]
    func saveOthers(_ controllers: [PairedController]) throws
}

extension ControllerCredentialStore {
    /// Stores that keep only one controller have nothing to switch to.
    func loadOthers() throws -> [PairedController] { [] }
    func saveOthers(_ controllers: [PairedController]) throws {}
}

/// The pairing credential stays on this device and is unavailable while it is locked.
/// The controller in use keeps its original Keychain item, so everything that reads it is unchanged;
/// controllers kept to switch to live in a second item.
final class ControllerVault: ControllerCredentialStore, @unchecked Sendable {
    static let shared = ControllerVault()
    private let lock = NSLock()
    private let service = "app.sparc.controller"
    private static let activeAccount = "paired-controller-v1"
    private static let othersAccount = "other-controllers-v1"
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func load() throws -> PairedController? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try read(Self.activeAccount) else { return nil }
        return try JSONDecoder().decode(PairedController.self, from: data)
    }
    func save(_ controller: PairedController) throws {
        lock.lock(); defer { lock.unlock() }
        try write(JSONEncoder().encode(controller), account: Self.activeAccount)
    }
    func clear() throws {
        lock.lock(); defer { lock.unlock() }
        try delete(Self.activeAccount)
    }
    func loadOthers() throws -> [PairedController] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try read(Self.othersAccount) else { return [] }
        return try JSONDecoder().decode([PairedController].self, from: data)
    }
    func saveOthers(_ controllers: [PairedController]) throws {
        lock.lock(); defer { lock.unlock() }
        if controllers.isEmpty { try delete(Self.othersAccount) }
        else { try write(JSONEncoder().encode(controllers), account: Self.othersAccount) }
    }

    private func read(_ account: String) throws -> Data? {
        var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw ControllerConnectionError.unavailable("Unlock your iPhone to access your SPARC box.") }
        return data
    }
    private func write(_ data: Data, account: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let q = query(account)
        var status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(q.merging(attributes) { _, new in new } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw ControllerConnectionError.unavailable("The pairing could not be saved securely. Unlock your iPhone and retry.") }
    }
    private func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ControllerConnectionError.unavailable("The saved pairing could not be removed.") }
    }
}
