import Foundation

/// Which way the last request reached the box.
enum ControllerRoute: String, Equatable, Sendable { case wifi, bluetooth, remote }

/// What the box says about its link to the SPARC relay (`remote_status`, `remote_link`, `remote_unlink`).
struct RemoteLinkStatus: Codable, Equatable, Sendable {
    let linked: Bool
    let boxId: String?
    let connected: Bool
    let error: String?

    static let off = RemoteLinkStatus(linked: false, boxId: nil, connected: false, error: nil)
}

enum RemoteAccessRequest {
    static let link = "remote_link"
    static let unlink = "remote_unlink"
    static let status = "remote_status"
    /// What a box older than remote access (cb901b6) says about an operation it doesn't have.
    static let updateBox = "Update your SPARC box to use remote access."

    static func linkBody(config: CloudConfig, code: String) -> [String: WireValue] {
        ["url": .string(config.url.absoluteString), "apiKey": .string(config.apiKey), "code": .string(code)]
    }

    static func decode(_ body: [String: WireValue]) throws -> RemoteLinkStatus {
        struct Reply: Decodable { let remote: RemoteLinkStatus }
        let reply = try ControllerJSON.decoder.decode(Reply.self, from: ControllerJSON.encoder.encode(body))
        if let box = reply.remote.boxId, UUID(uuidString: box) == nil { throw ControllerConnectionError.invalidMessage }
        return reply.remote
    }

    /// True when the box is too old to know remote access.
    static func isUnsupported(_ error: Error) -> Bool {
        if case ControllerConnectionError.unavailable(let message) = error {
            return message.contains("support that operation") || message == updateBox
        }
        return false
    }
}
