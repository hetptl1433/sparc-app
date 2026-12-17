import Foundation
import CryptoKit
import Security

/// SPARC accounts: Sign in with Apple, kept by Supabase. Optional — without an account everything still works
/// nearby. The account only says which boxes are yours; the relay to them carries sealed messages it can't read.
struct CloudConfig: Equatable, Sendable {
    let url: URL
    let apiKey: String

    /// From Info.plist (`SPARCSupabaseURL`, `SPARCSupabaseKey`); nil until a project is set there.
    static let current: CloudConfig? = {
        let info = Bundle.main.infoDictionary ?? [:]
        return CloudConfig(url: info["SPARCSupabaseURL"] as? String, apiKey: info["SPARCSupabaseKey"] as? String)
    }()

    init?(url: String?, apiKey: String?) {
        guard let text = url?.trimmingCharacters(in: CharacterSet(charactersIn: " /")), let url = URL(string: text),
              url.scheme == "https", let host = url.host, host.hasSuffix(".supabase.co"), url.path.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.port == nil,
              host.split(separator: ".").count == 3,
              let apiKey, apiKey.hasPrefix("sb_publishable_"), (20...512).contains(apiKey.count), apiKey.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
        else { return nil }
        self.url = url
        self.apiKey = apiKey
    }

    func endpoint(_ path: String) -> URL { URL(string: url.absoluteString + path)! }

    var realtimeURL: URL {
        var parts = URLComponents(url: endpoint("/realtime/v1/websocket"), resolvingAgainstBaseURL: false)!
        parts.scheme = "wss"
        parts.queryItems = [URLQueryItem(name: "apikey", value: apiKey), URLQueryItem(name: "vsn", value: "1.0.0")]
        return parts.url!
    }
}

struct CloudSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String?
}

/// What the owner typed when creating the account. The phone number is optional.
struct CloudProfile: Codable, Equatable, Sendable {
    var name: String
    var phone: String?

    /// Trimmed, or nil when the name is empty or the phone number doesn't look like one.
    static func clean(name: String, phone: String) -> CloudProfile? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let phone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(name.count) else { return nil }
        if phone.isEmpty { return CloudProfile(name: name, phone: nil) }
        guard phone.range(of: #"^\+?[0-9][0-9 ().-]{5,22}$"#, options: .regularExpression) != nil,
              phone.filter(\.isNumber).count >= 7 else { return nil }
        return CloudProfile(name: name, phone: phone)
    }
}

/// An iPhone signed in to the account.
struct CloudPhone: Codable, Equatable, Identifiable, Sendable {
    let installation: String
    let name: String
    let appVersion: String?
    let lastSeen: Date?
    var id: String { installation }
    enum CodingKeys: String, CodingKey { case installation, name, appVersion = "app_version", lastSeen = "last_seen" }
}

/// What this iPhone tells the account about itself.
struct PhoneRegistration: Equatable, Sendable {
    let installation: String
    let name: String
    let appVersion: String
    let pushToken: String?
    let sandbox: Bool
    let boxDevices: [String]
}

/// A message from SPARC (sent from SPARC Admin), shown on Home until dismissed.
struct CloudNotification: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let boxDevice: String?
    let title: String
    let body: String?
    let level: String
    let createdAt: Date?
    enum CodingKeys: String, CodingKey { case id, boxDevice = "box_device", title, body, level, createdAt = "created_at" }
}

/// A box linked to the signed-in account.
struct CloudBox: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let deviceID: String
    let name: String
    let lastSeen: Date?
    enum CodingKeys: String, CodingKey { case id, deviceID = "device_id", name, lastSeen = "last_seen" }
}

enum CloudError: LocalizedError, Equatable {
    case notConfigured, signedOut, offline
    case server(String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Remote access isn't available in this version of SPARC."
        case .signedOut: return "Sign in with Apple to use remote access."
        case .offline: return "Can't reach the SPARC server. Check your internet connection."
        case .server(let message): return message
        }
    }
}

protocol CloudSessionStore: Sendable {
    func load() -> CloudSession?
    func save(_ session: CloudSession?)
}

/// This iPhone's sign-in, in the Keychain, only while unlocked and never synced.
final class KeychainCloudSessionStore: CloudSessionStore, @unchecked Sendable {
    static let shared = KeychainCloudSessionStore()
    private let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: "app.sparc.cloud",
                                        kSecAttrAccount as String: "session-v1"]
    func load() -> CloudSession? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData as String] = true
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(CloudSession.self, from: data)
    }
    func save(_ session: CloudSession?) {
        SecItemDelete(query as CFDictionary)
        guard let session, let data = try? JSONEncoder().encode(session) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// Sign in with Apple asks for the SHA-256 of a one-time value; Supabase checks the value itself.
enum AppleSignInNonce {
    static func make() -> (raw: String, hashed: String) {
        let raw = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let hashed = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        return (raw, hashed)
    }
}

actor CloudAccount {
    static let shared = CloudAccount(config: .current)

    let config: CloudConfig?
    private let store: any CloudSessionStore
    private let http: URLSession
    private let now: @Sendable () -> Date
    private(set) var session: CloudSession?
    private var refreshing: Task<CloudSession, Error>?

    init(config: CloudConfig?, store: any CloudSessionStore = KeychainCloudSessionStore.shared,
         http: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.store = store
        self.http = http
        self.now = now
        self.session = config == nil ? nil : store.load()
    }

    var email: String? { session?.email }
    var isSignedIn: Bool { session != nil }

    // MARK: Sign-in

    func signInWithApple(idToken: String, rawNonce: String) async throws -> CloudSession {
        let body: [String: Any] = ["provider": "apple", "id_token": idToken, "nonce": rawNonce]
        let data = try await send("/auth/v1/token?grant_type=id_token", body: body, signedIn: false)
        let session = try Self.session(from: data, now: now())
        set(session)
        return session
    }

    /// Signs out this iPhone only; the owner's other iPhones stay signed in.
    func signOut() async {
        if let token = session?.accessToken {
            _ = try? await raw("/auth/v1/logout?scope=local", body: [:], bearer: token)
        }
        set(nil)
    }

    /// A current access token, renewed when it's about to run out (or when the server turned `rejected` down).
    func accessToken(rejected: String? = nil) async throws -> String {
        guard config != nil else { throw CloudError.notConfigured }
        guard let current = session else { throw CloudError.signedOut }
        let mustRenew = rejected != nil && rejected == current.accessToken
        if !mustRenew, current.expiresAt.timeIntervalSince(now()) > 60 { return current.accessToken }
        if let refreshing { return try await refreshing.value.accessToken }
        let task = Task { () throws -> CloudSession in
            let data = try await self.raw("/auth/v1/token?grant_type=refresh_token",
                                          body: ["refresh_token": current.refreshToken], bearer: nil)
            var renewed = try Self.session(from: data, now: self.now())
            if renewed.email == nil { renewed.email = current.email }
            return renewed
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            let renewed = try await task.value
            // Signed out (or in again) while renewing: keep what is there now.
            guard session?.refreshToken == current.refreshToken else {
                guard let session else { throw CloudError.signedOut }
                return session.accessToken
            }
            set(renewed)
            return renewed.accessToken
        } catch let failure as HTTPFailure where (400...404).contains(failure.status) {
            // The sign-in was revoked, used up or the account deleted: sign in again.
            if session?.refreshToken == current.refreshToken { set(nil) }
            throw CloudError.signedOut
        } catch let failure as HTTPFailure {
            // The server is busy or down: still signed in, try again later.
            throw CloudError.server(failure.message ?? "The SPARC server couldn't do that. Try again.")
        }
    }

    private func set(_ session: CloudSession?) {
        self.session = session
        store.save(session)
    }

    // MARK: Boxes

    func boxes() async throws -> [CloudBox] {
        let data = try await send("/rest/v1/boxes?select=id,device_id,name,last_seen&order=created_at.asc", method: "GET")
        return try Self.decoder.decode([CloudBox].self, from: data)
    }

    /// A one-time code the phone hands a nearby box so it can link itself to this account.
    func createLinkCode() async throws -> String {
        let data = try await send("/rest/v1/rpc/create_box_link_code", body: [:])
        guard let code = try? JSONDecoder().decode(String.self, from: data), code.count == 48 else {
            throw CloudError.server("The SPARC server answered oddly. Try again.")
        }
        return code
    }

    func removeBox(_ id: String) async throws {
        _ = try await send("/rest/v1/rpc/remove_box", body: ["box": id])
    }

    /// Deletes the account and unlinks every box. Boxes keep working nearby.
    func deleteAccount() async throws {
        _ = try await send("/rest/v1/rpc/delete_my_account", body: [:])
        set(nil)
    }

    // MARK: Profile, iPhones, notifications

    func profile() async throws -> CloudProfile? {
        guard let me = session?.userID else { throw CloudError.signedOut }
        let data = try await send("/rest/v1/profiles?select=name,phone&user_id=eq.\(me)", method: "GET")
        return try Self.decoder.decode([CloudProfile].self, from: data).first
    }

    func saveProfile(_ profile: CloudProfile) async throws {
        _ = try await send("/rest/v1/rpc/save_profile", body: ["full_name": profile.name, "phone_number": profile.phone ?? NSNull()])
    }

    /// The iPhones signed in to this account (this one included once registered).
    func phones() async throws -> [CloudPhone] {
        let data = try await send("/rest/v1/phones?select=installation,name,app_version,last_seen&order=last_seen.desc", method: "GET")
        return try Self.decoder.decode([CloudPhone].self, from: data)
    }

    /// Tells the account about this iPhone: its alert token and the boxes it's paired with.
    func registerPhone(_ phone: PhoneRegistration) async throws {
        _ = try await send("/rest/v1/rpc/register_phone", body: [
            "install": phone.installation, "phone_name": phone.name, "version": phone.appVersion,
            "token": phone.pushToken ?? NSNull(), "sandbox": phone.sandbox, "boxes": phone.boxDevices,
        ])
    }

    func forgetPhone(installation: String) async throws {
        _ = try await send("/rest/v1/rpc/forget_phone", body: ["install": installation])
    }

    /// Unread messages from SPARC, newest first.
    func notifications() async throws -> [CloudNotification] {
        let data = try await send("/rest/v1/notifications?select=id,box_device,title,body,level,created_at&read_at=is.null"
                                  + "&order=created_at.desc&limit=20", method: "GET")
        return try Self.decoder.decode([CloudNotification].self, from: data)
    }

    func dismissNotification(_ id: String) async throws {
        _ = try await send("/rest/v1/rpc/dismiss_notification", body: ["note": id])
    }

    // MARK: HTTP

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let formats: [ISO8601DateFormatter.Options] = [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]]
            for options in formats {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = options
                if let date = formatter.date(from: text) { return date }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "date"))
        }
        return decoder
    }()

    static func session(from data: Data, now: Date) throws -> CloudSession {
        struct Reply: Decodable {
            struct User: Decodable { let id: String; let email: String? }
            let access_token: String
            let refresh_token: String
            let expires_in: Double?
            let expires_at: Double?
            let user: User
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw CloudError.server("The SPARC server answered oddly. Try again.")
        }
        let expires = reply.expires_at.map { Date(timeIntervalSince1970: $0) } ?? now.addingTimeInterval(reply.expires_in ?? 3600)
        return CloudSession(accessToken: reply.access_token, refreshToken: reply.refresh_token, expiresAt: expires,
                            userID: reply.user.id, email: reply.user.email)
    }

    /// A request as the signed-in owner (or, `signedIn: false`, with the publishable key only). A 401 renews the
    /// sign-in once and tries again (the phone's clock may be off); only a second 401 signs out.
    private func send(_ path: String, method: String = "POST", body: [String: Any]? = nil,
                      signedIn: Bool = true) async throws -> Data {
        do {
            guard signedIn else { return try await raw(path, method: method, body: body, bearer: nil) }
            let token = try await accessToken()
            do { return try await raw(path, method: method, body: body, bearer: token) }
            catch let failure as HTTPFailure where failure.status == 401 {
                let renewed = try await accessToken(rejected: token)
                do { return try await raw(path, method: method, body: body, bearer: renewed) }
                catch let again as HTTPFailure where again.status == 401 {
                    if session?.accessToken == renewed { set(nil) }
                    throw CloudError.signedOut
                }
            }
        } catch let failure as HTTPFailure {
            throw CloudError.server(failure.message ?? "The SPARC server couldn't do that. Try again.")
        }
    }

    private struct HTTPFailure: Error { let status: Int; let message: String? }

    private func raw(_ path: String, method: String = "POST", body: [String: Any]?, bearer: String?) async throws -> Data {
        guard let config else { throw CloudError.notConfigured }
        var request = URLRequest(url: config.endpoint(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(config.apiKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await http.data(for: request) }
        catch { throw CloudError.offline }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw HTTPFailure(status: status, message: Self.message(data)) }
        return data
    }

    private static func message(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["message", "msg", "error_description"] {
            if let text = object[key] as? String, !text.isEmpty { return String(text.prefix(200)) }
        }
        return nil
    }
}
