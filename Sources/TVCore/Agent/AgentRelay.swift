import CryptoKit
import Foundation
import Network

/// Connect Agents from any network, with nothing else installed (Docs/agent.md "Other agents"): keeps one connection open
/// to Yingxia's relay (Services/agent-relay), which passes an agent's requests down and the answers back. `AgentServer`
/// answers them, and asks for the key, as it does on the Wi-Fi. The relay takes only apps signed in to a Yingxia account.
@MainActor public final class AgentRelay {
    public nonisolated static let home = URL(string: "https://yingxia-agents.getmegaportal.com")!

    public enum State: Equatable, Sendable { case off, connecting, connected, signedOut }
    public private(set) var state = State.off { didSet { if state != oldValue { onState?(state) } } }
    public var onState: ((State) -> Void)?

    private let base: URL
    private let answer: (AgentHTTPRequest) async -> AgentHTTPReply
    private var running: Task<Void, Never>?
    private var watch: NWPathMonitor?
    private var known: NWPath?
    private var socket: URLSessionWebSocketTask?
    /// The relay answered the last ping.
    private var heard = false
    /// When an answer was last being sent; the system still holds the end of it for a while.
    private var sentAt: ContinuousClock.Instant?
    private var sending = 0
    /// The wait before trying again, which a changed network ends.
    private var pause: Task<Void, Never>?

    public init(base: URL = AgentRelay.home, answer: @escaping (AgentHTTPRequest) async -> AgentHTTPReply) {
        self.base = base; self.answer = answer
    }

    /// Tells the relay which address is this app's, without giving away the key it is made from.
    nonisolated static func secret(for key: String) -> String {
        text(HMAC<SHA256>.authenticationCode(for: Data("yingxia relay".utf8), using: SymmetricKey(data: Data(key.utf8))))
    }
    private nonisolated static func text(_ bytes: some Sequence<UInt8>) -> String {
        Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    /// Where agents find the app that has `key`; another key, another address.
    public nonisolated static func address(for key: String, base: URL = AgentRelay.home) -> String {
        let id = text(SHA256.hash(data: Data(secret(for: key).utf8)).prefix(16))
        return base.appending(path: id).appending(path: "mcp").absoluteString
    }

    /// `session`: the Yingxia account's.
    public func start(key: String, session: String) {
        guard running == nil, !key.isEmpty else { return }
        state = .connecting
        let watch = NWPathMonitor()
        known = nil
        watch.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, self.watch === watch else { return }
                let last = self.known
                self.known = path
                guard let before = last, before != path, path.status == .satisfied else { return }
                self.pause?.cancel()
                // Another network: the old connection may look alive for minutes.
                if before.availableInterfaces.first != path.availableInterfaces.first { self.socket?.cancel(with: .goingAway, reason: nil) }
            }
        }
        watch.start(queue: .global(qos: .utility))
        self.watch = watch
        running = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard let talked = await self?.connect(key: key, session: session), !Task.isCancelled else { return }
                tries = talked ? 0 : min(tries + 1, 6)
                guard let self else { return }
                // Nothing changes until someone signs in again.
                if self.state == .signedOut { return }
                self.state = .connecting
                let wait = Task { _ = try? await Task.sleep(for: .seconds(Double(1 << tries) * .random(in: 0.8...1.2))) }
                self.pause = wait
                await wait.value
            }
        }
    }

    public func stop() {
        running?.cancel(); running = nil
        watch?.cancel(); watch = nil
        pause?.cancel(); pause = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        state = .off
    }

    private struct Ask: Decodable { let id: String; let headers: [String: String]; let body: String }
    private struct Reply: Encodable { let id: String; let status: Int; let headers: [String: String]; let body: String }

    /// One connection, until it ends; whether it was ever up.
    private func connect(key: String, session: String) async -> Bool {
        var request = URLRequest(url: base.appending(path: "v1/connect"), timeoutInterval: 20)
        ServerPass.signIfOurs(&request)
        request.setValue("Bearer " + session, forHTTPHeaderField: "Authorization")
        request.setValue(Self.secret(for: key), forHTTPHeaderField: "X-Relay-Secret")
        // Signed as https; a WebSocket has a scheme of its own.
        if let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = parts.scheme == "http" ? "ws" : "wss"
            request.url = parts.url
        }
        let socket = URLSession.shared.webSocketTask(with: request)
        // A script being saved can be large.
        socket.maximumMessageSize = 8 << 20
        self.socket = socket
        socket.resume()
        var talked = false
        // Says it is still here, which the relay answers in its sleep; without an answer the connection is dead.
        let pulse = Task {
            while !Task.isCancelled {
                guard (try? await socket.send(.string("ping"))) != nil else { return }
                heard = false
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { return }
                // On a slow connection the ping waits behind a long answer (the list of tools): hanging up then lost the
                // answer, every time it was asked for (#10851).
                for _ in 0..<8 where !heard && (sending > 0 || sentAt.map { .now - $0 < .seconds(60) } == true) {
                    try? await Task.sleep(for: .seconds(10))
                    if Task.isCancelled { return }
                }
                if !heard {
                    Diagnostics.shared.record(.warning, "assistant", "relay went silent")
                    return socket.cancel(with: .goingAway, reason: nil)
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        defer { pulse.cancel(); socket.cancel(with: .goingAway, reason: nil) }
        while !Task.isCancelled, let message = try? await socket.receive() {
            guard self.socket === socket else { break }
            heard = true
            if !talked { talked = true; state = .connected }
            guard case .string(let text) = message, text != "pong", let ask = try? JSONDecoder().decode(Ask.self, from: Data(text.utf8)) else { continue }
            // Not awaited: a call can wait two minutes for the viewer, and app_state is asked meanwhile.
            Task {
                let headers = Dictionary(ask.headers.map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
                let reply = await answer(AgentHTTPRequest(method: "POST", path: "/mcp", headers: headers, body: Data(ask.body.utf8)))
                let back = Reply(id: ask.id, status: reply.status, headers: reply.headers, body: String(decoding: reply.body, as: UTF8.self))
                guard let data = try? JSONEncoder().encode(back) else { return }
                sending += 1
                defer { sending -= 1; sentAt = .now }
                do { try await socket.send(.string(String(decoding: data, as: UTF8.self))) }
                catch { Diagnostics.shared.record(.warning, "assistant", "relay answer lost bytes=\(data.count) \(error.localizedDescription)") }
            }
        }
        if !talked, !Task.isCancelled, (socket.response as? HTTPURLResponse)?.statusCode == 401 { state = .signedOut }
        return talked
    }
}
