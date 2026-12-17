import Foundation

/// Reaching a linked box from anywhere: the same sealed request as on home Wi-Fi, carried by the SPARC relay
/// (Supabase Realtime, private channel "box:<id>"). The relay can't read or change it; the box answers it
/// exactly as it answers Wi-Fi.
protocol RemoteControllerTransport: Sendable {
    func exchangeRemote(controller: PairedController, operation: String,
                        body: [String: WireValue]) async throws -> [String: WireValue]
}

enum RemoteRelayError: Error, Equatable {
    /// Nothing reached the box (not signed in, no internet, or the box isn't online). Safe to try Bluetooth.
    case notReached(String)
    /// The request was sent but no answer came back: it may have been applied.
    case lost
}

/// One message on the relay, as the box sends it back.
struct RelayReply: Decodable, Sendable {
    let rid: String
    let info: ControllerInfo?
    let envelope: String?
    let error: String?
}

actor RemoteRelay: RemoteControllerTransport {
    static let shared = RemoteRelay(account: .shared)

    private let account: CloudAccount
    private let http: URLSession
    private var socket: URLSessionWebSocketTask?
    private var topic: String?
    private var joinRef: String?
    private var token: String?
    private var ref = 0
    private var joinWaiter: CheckedContinuation<Void, Error>?
    private var joinTask: Task<Void, Error>?
    private var waiters: [String: CheckedContinuation<RelayReply, Error>] = [:]
    private var receiving: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?

    init(account: CloudAccount, http: URLSession = .shared) {
        self.account = account
        self.http = http
    }

    func exchangeRemote(controller: PairedController, operation: String,
                        body: [String: WireValue]) async throws -> [String: WireValue] {
        guard let boxID = controller.remoteBoxID else { throw RemoteRelayError.notReached("Remote access is off.") }
        // The box's boot challenge first: if this fails nothing was sent.
        let info: ControllerInfo
        do {
            let channel = try await join(boxID: boxID)
            let reply = try await ask(channel, payload: ["kind": "info"], timeout: 6)
            guard let value = reply.info else { throw RemoteRelayError.notReached("Your SPARC box isn't online.") }
            try value.validate()
            guard value.deviceId == controller.deviceID else { throw ControllerConnectionError.invalidMessage }
            info = value
        } catch RemoteRelayError.lost {
            // No answer to "info": nothing was sent yet, so Bluetooth may still reach it. Start afresh next time.
            close(RemoteRelayError.notReached("Your SPARC box isn't online."))
            throw RemoteRelayError.notReached("Your SPARC box isn't online.")
        } catch let error as RemoteRelayError {
            throw error
        } catch ControllerConnectionError.invalidMessage {
            throw ControllerConnectionError.invalidMessage
        } catch {
            throw RemoteRelayError.notReached((error as? LocalizedError)?.errorDescription ?? "Your SPARC box isn't online.")
        }
        let codec = try ControllerWireCodec(setupKey: controller.setupKey, info: info, client: .current)
        let id = UUID().uuidString.lowercased()
        let sealed = try codec.sealRequest(operation: operation, body: body, id: id, timestamp: info.serverTime)
        let slow = operation.hasPrefix("tesla_") || operation == "activate_connection" || operation == "find_smart_plugs"
        let channel: Channel
        do { channel = try await join(boxID: boxID) } catch {
            throw RemoteRelayError.notReached("Can't reach the SPARC server.")  // nothing sent yet
        }
        let reply: RelayReply
        do {
            reply = try await ask(channel, payload: ["kind": "exchange", "envelope": String(decoding: sealed, as: UTF8.self)],
                                  timeout: slow ? 45 : 25)
        } catch {
            throw RemoteRelayError.lost  // it may have reached the box
        }
        if let error = reply.error {
            if error == "authentication_failed" { throw ControllerConnectionError.invalidMessage }
            throw ControllerConnectionError.unavailable(error == "busy" ? "Your SPARC box is busy. Try again."
                                                        : "Your SPARC box could not complete this request.")
        }
        guard let envelope = reply.envelope else { throw ControllerConnectionError.invalidMessage }
        let response = try codec.openResponse(Data(envelope.utf8), expectedID: id)
        guard response.ok else {
            throw ControllerConnectionError.unavailable(ControllerWording.boxMessage(response.error?.message)
                                                        ?? "Your SPARC box could not complete this request.")
        }
        return response.body ?? [:]
    }

    /// Closes the relay connection (sign-out, or the app going to the background).
    func disconnect() {
        close(RemoteRelayError.notReached("Disconnected."))
    }

    // MARK: Channel

    /// The joined channel a request goes out on, so it is never sent on another box's channel.
    private struct Channel { let topic: String; let joinRef: String; let socket: URLSessionWebSocketTask }

    private func ask(_ channel: Channel, payload: [String: String], timeout: Double) async throws -> RelayReply {
        let rid = UUID().uuidString.lowercased()
        var body = payload
        body["rid"] = rid
        let message: [String: Any] = ["topic": channel.topic, "event": "broadcast", "ref": nextRef(), "join_ref": channel.joinRef,
                                      "payload": ["type": "broadcast", "event": "req", "payload": body]]
        return try await withCheckedThrowingContinuation { continuation in
            waiters[rid] = continuation
            Task {
                do {
                    guard self.socket === channel.socket else { throw RemoteRelayError.notReached("Reconnecting.") }
                    try await self.send(message)
                } catch { self.finish(rid, .failure(error)) }
            }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                self.finish(rid, .failure(RemoteRelayError.lost))
            }
        }
    }

    private func finish(_ rid: String, _ result: Result<RelayReply, Error>) {
        guard let waiter = waiters.removeValue(forKey: rid) else { return }
        waiter.resume(with: result)
    }

    private func join(boxID: String) async throws -> Channel {
        let wanted = "realtime:box:" + boxID.lowercased()
        let current = try await account.accessToken()
        if topic == wanted, let joinTask, let socket, socket.state == .running {
            // Joined (or joining): share it, and hand the relay a renewed sign-in.
            try await joinTask.value
            guard topic == wanted, let joinRef, self.socket === socket else { throw RemoteRelayError.notReached("Reconnecting.") }
            if current != token {
                token = current
                try await send(["topic": wanted, "event": "access_token", "ref": nextRef(), "join_ref": joinRef,
                                "payload": ["access_token": current]])
            }
            return Channel(topic: wanted, joinRef: joinRef, socket: socket)
        }
        close(RemoteRelayError.notReached("Reconnecting."))
        guard let config = account.config else { throw CloudError.notConfigured }
        let socket = http.webSocketTask(with: config.realtimeURL)
        socket.maximumMessageSize = 1 << 20
        self.socket = socket
        self.topic = wanted
        self.token = current
        let joinRef = nextRef()
        self.joinRef = joinRef
        socket.resume()
        receiving = Task { await self.receiveLoop(socket) }
        heartbeat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                try? await self.send(["topic": "phoenix", "event": "heartbeat", "payload": [String: String](), "ref": self.nextRef()])
            }
        }
        let join: [String: Any] = [
            "topic": wanted, "event": "phx_join", "ref": joinRef, "join_ref": joinRef,
            "payload": ["config": ["broadcast": ["ack": false, "self": false], "presence": ["enabled": false],
                                   "postgres_changes": [Any](), "private": true],
                        "access_token": current]]
        let task = Task { try await self.awaitJoin(join, ref: joinRef) }
        joinTask = task
        try await task.value
        guard topic == wanted, self.socket === socket else { throw RemoteRelayError.notReached("Reconnecting.") }
        return Channel(topic: wanted, joinRef: joinRef, socket: socket)
    }

    private func awaitJoin(_ join: [String: Any], ref: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            joinWaiter = continuation
            Task {
                do { try await self.send(join) } catch { self.failJoin(error, ref: ref) }
            }
            Task {
                try? await Task.sleep(for: .seconds(8))
                self.failJoin(RemoteRelayError.notReached("Can't reach the SPARC server."), ref: ref)
            }
        }
    }

    /// Fails the join `ref` only: a timer left from an earlier join never tears down a newer one.
    private func failJoin(_ error: Error, ref: String) {
        guard joinRef == ref, let waiter = joinWaiter else { return }
        joinWaiter = nil
        waiter.resume(throwing: error)
        close(error)
    }

    private func receiveLoop(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do { message = try await socket.receive() } catch {
                if self.socket === socket { close(RemoteRelayError.notReached("Lost the SPARC server.")) }
                return
            }
            let data: Data
            switch message {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            handle(data)
        }
    }

    private func handle(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = message["event"] as? String else { return }
        let payload = message["payload"] as? [String: Any] ?? [:]
        if event == "phx_reply", message["ref"] as? String == joinRef, let waiter = joinWaiter {
            joinWaiter = nil
            if payload["status"] as? String == "ok" {
                waiter.resume()
            } else {
                let error = RemoteRelayError.notReached("The SPARC server didn't open this box's channel.")
                waiter.resume(throwing: error)
                close(error)
            }
            return
        }
        if (event == "phx_error" || event == "phx_close"), message["topic"] as? String == topic {
            close(RemoteRelayError.notReached("The SPARC server closed this box's channel."))
            return
        }
        guard event == "broadcast", payload["event"] as? String == "res",
              let inner = payload["payload"], JSONSerialization.isValidJSONObject(inner),
              let innerData = try? JSONSerialization.data(withJSONObject: inner),
              let reply = try? JSONDecoder().decode(RelayReply.self, from: innerData) else { return }
        finish(reply.rid, .success(reply))
    }

    private func close(_ error: Error) {
        receiving?.cancel(); receiving = nil
        heartbeat?.cancel(); heartbeat = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        topic = nil
        joinRef = nil
        joinTask = nil
        if let waiter = joinWaiter { joinWaiter = nil; waiter.resume(throwing: error) }
        let pending = waiters
        waiters.removeAll()
        for waiter in pending.values { waiter.resume(throwing: error) }
    }

    private func nextRef() -> String {
        ref += 1
        return String(ref)
    }

    private func send(_ message: [String: Any]) async throws {
        guard let socket else { throw RemoteRelayError.notReached("Not connected.") }
        let data = try JSONSerialization.data(withJSONObject: message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }
}
