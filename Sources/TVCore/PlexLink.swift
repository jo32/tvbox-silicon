import Foundation

/// Signing in to Plex with a link code (#3658), as Plex's own TV apps do: plex.tv hands out a four-character code
/// (`POST /api/v2/pins`), the viewer enters it at plex.tv/link on a phone or computer, and the app asks every two
/// seconds (`GET /api/v2/pins/{id}`) until the code carries the account's token. The account's servers then come
/// from `GET /api/v2/resources`, each with its own access token and the addresses it answers at; the one picked is
/// saved like a server added with a pasted token: its address, and its token in the password field (the Keychain).
public struct PlexLink: Sendable {
    /// A code waiting to be entered at plex.tv/link.
    public struct PIN: Equatable, Sendable {
        public let id: Int
        public let code: String
        public let expiresAt: Date
        public init(id: Int, code: String, expiresAt: Date) { self.id = id; self.code = code; self.expiresAt = expiresAt }
    }

    /// A server the account can browse: its own or one shared with it.
    public struct Server: Identifiable, Equatable, Sendable {
        /// The server's machine identifier.
        public let id: String
        public let name: String
        public let owned: Bool
        /// The token this account uses on this server: a shared server's differs from the account's own.
        public let accessToken: String
        public let httpsRequired: Bool
        public let connections: [Connection]
        public init(id: String, name: String, owned: Bool, accessToken: String, httpsRequired: Bool = false, connections: [Connection]) {
            self.id = id; self.name = name; self.owned = owned; self.accessToken = accessToken
            self.httpsRequired = httpsRequired; self.connections = connections
        }
        /// Its addresses, best first (`PlexLink.ranked`).
        public var ranked: [Connection] { PlexLink.ranked(connections, httpsRequired: httpsRequired) }
    }

    /// One address a server answers at.
    public struct Connection: Equatable, Sendable {
        public let uri: String
        /// On the server's own network, as plex.tv saw it.
        public let local: Bool
        /// Through Plex's relay, which is slow and capped: the last resort.
        public let relay: Bool
        public let ipv6: Bool
        public init(uri: String, local: Bool, relay: Bool = false, ipv6: Bool = false) {
            self.uri = uri.hasSuffix("/") ? String(uri.dropLast()) : uri; self.local = local; self.relay = relay; self.ipv6 = ipv6
        }
        public var secure: Bool { uri.lowercased().hasPrefix("https:") }
        public enum Kind: Sendable { case local, remote, relay }
        public var kind: Kind { relay ? .relay : local ? .local : .remote }
    }

    public enum Failure: LocalizedError, Equatable, Sendable {
        /// The code expired, or nobody entered it in time.
        case expired
        /// The account has no servers to browse.
        case noServers
        /// None of the server's addresses answered.
        case unreachable(String)
        public var errorDescription: String? {
            switch self {
            case .expired: L10n.text("The code expired. Get a new code to try again.")
            case .noServers: L10n.text("This Plex account has no servers to browse.")
            case .unreachable(let name): L10n.text("%@ didn't answer at any of its addresses. Make sure it's on and signed in to Plex.", name)
            }
        }
    }

    public static let linkPage = URL(string: "https://plex.tv/link")!
    /// How often the code is asked about, and for how long at most.
    public static let pollInterval: Duration = .seconds(2)
    public static let pollTimeout: TimeInterval = 600

    /// plex.tv, or in Debug builds a local stand-in: `-qaPlexTV http://127.0.0.1:8795`. Tests never reach plex.tv:
    /// they pass a base of their own.
    public static var base: URL {
        #if DEBUG
        if let value = UserDefaults.standard.string(forKey: "qaPlexTV"), let url = URL(string: value) { return url }
        #endif
        return URL(string: "https://plex.tv")!
    }

    let session: URLSession
    let base: URL

    public init(session: URLSession? = nil, base: URL = PlexLink.base) {
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            return URLSession(configuration: configuration)
        }()
        self.base = base
    }

    /// A new four-character code (`strong=false`; a strong one is too long to type).
    public func requestPIN(now: Date = Date()) async throws -> PIN {
        let answer = try await call("POST", "/api/v2/pins", query: ["strong": "false"]) as? [String: Any]
        guard let id = (answer?["id"] as? NSNumber)?.intValue, let code = answer?["code"] as? String, !code.isEmpty else {
            throw TVError.unsupported(L10n.text("plex.tv didn't return a code. Try again."))
        }
        let lifetime = (answer?["expiresIn"] as? NSNumber)?.doubleValue ?? 900
        return PIN(id: id, code: code, expiresAt: now.addingTimeInterval(lifetime))
    }

    /// The account's token once the code has been entered, else nil. A code plex.tv no longer knows has expired.
    public func token(for pin: PIN) async throws -> String? {
        do {
            let answer = try await call("GET", "/api/v2/pins/\(pin.id)", query: ["code": pin.code]) as? [String: Any]
            return (answer?["authToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } catch TVError.http(let status) where status == 404 || status == 410 {
            throw Failure.expired
        }
    }

    /// Asks about the code every `interval` until it carries a token, it expires, `timeout` passes, or the task is
    /// cancelled. A request that fails now and then (the network dropping a moment) is asked again; several in a
    /// row end the wait with the last error.
    public func waitForToken(_ pin: PIN, interval: Duration = PlexLink.pollInterval, timeout: TimeInterval = PlexLink.pollTimeout,
                             now: @Sendable () -> Date = { Date() },
                             sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> String {
        var poll = PlexPINPoll(pin: pin, started: now(), timeout: timeout)
        while true {
            try Task.checkCancellation()
            var answer: PlexPINPoll.Answer
            do { answer = try await token(for: pin).map(PlexPINPoll.Answer.token) ?? .pending }
            catch Failure.expired { answer = .gone }
            catch {
                if Task.isCancelled { throw CancellationError() }
                answer = .failed(error.localizedDescription)
            }
            switch poll.next(answer, now: now()) {
            case .linked(let token): return token
            case .expired: throw Failure.expired
            case .failed(let message): throw TVError.unsupported(message)
            case .wait: try await sleep(interval)
            }
        }
    }

    /// The servers the account can browse, those it owns first. Players and other devices aren't listed.
    public func servers(token: String) async throws -> [Server] {
        let answer = try await call("GET", "/api/v2/resources", query: ["includeHttps": "1", "includeRelay": "1"], token: token)
        let servers = (answer as? [[String: Any]] ?? []).compactMap(Self.server)
        return servers.enumerated().sorted { ($0.element.owned ? 0 : 1, $0.offset) < ($1.element.owned ? 0 : 1, $1.offset) }.map(\.element)
    }

    static func server(_ device: [String: Any]) -> Server? {
        let provides = (device["provides"] as? String ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard provides.contains("server"), let id = device["clientIdentifier"] as? String, !id.isEmpty,
              let token = device["accessToken"] as? String, !token.isEmpty else { return nil }
        let name = (device["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let connections = (device["connections"] as? [[String: Any]] ?? []).compactMap { connection -> Connection? in
            guard let uri = connection["uri"] as? String, let url = URL(string: uri), url.host() != nil else { return nil }
            return Connection(uri: uri, local: connection["local"] as? Bool ?? false, relay: connection["relay"] as? Bool ?? false,
                              ipv6: connection["IPv6"] as? Bool ?? false)
        }
        guard !connections.isEmpty else { return nil }
        return Server(id: id, name: name.isEmpty ? "Plex" : name, owned: device["owned"] as? Bool ?? false, accessToken: token,
                      httpsRequired: device["httpsRequired"] as? Bool ?? false, connections: connections)
    }

    /// A server's addresses, best first: on its own network before over the internet before through the relay; within
    /// each, the secure plex.direct address before the plain one, and IPv4 before IPv6. A server that wants secure
    /// connections doesn't get the plain ones at all.
    public static func ranked(_ connections: [Connection], httpsRequired: Bool) -> [Connection] {
        func rank(_ connection: Connection) -> Int {
            (connection.relay ? 200 : connection.local ? 0 : 100) + (connection.secure ? 0 : 10) + (connection.ipv6 ? 1 : 0)
        }
        return connections.enumerated()
            .filter { !httpsRequired || $0.element.secure }
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// The best of the server's addresses that answers now. All are tried at once, each for a few seconds, as a
    /// plex.direct name some routers won't resolve, or a remote address behind a closed port, may not answer.
    public func connection(for server: Server, wait: TimeInterval = 5) async throws -> Connection {
        let ranked = server.ranked
        let answering = await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, connection) in ranked.enumerated() {
                group.addTask { (index, await self.answers(connection, wait: wait)) }
            }
            var found: Set<Int> = []
            for await (index, ok) in group where ok { found.insert(index) }
            return found
        }
        guard let best = answering.min() else {
            Diagnostics.shared.record(.warning, "files", "plex link: no address answered of \(ranked.count)")
            throw Failure.unreachable(server.name)
        }
        Diagnostics.shared.record(.info, "files", "plex link: address \(best + 1)/\(ranked.count) kind=\(ranked[best].kind) secure=\(ranked[best].secure)")
        return ranked[best]
    }

    /// Whether a Plex server answers at the address: `/identity` needs no token.
    func answers(_ connection: Connection, wait: TimeInterval) async -> Bool {
        guard let url = URL(string: connection.uri + "/identity") else { return false }
        var request = URLRequest(url: url, timeoutInterval: wait)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return (answer["MediaContainer"] as? [String: Any])?["machineIdentifier"] != nil
    }

    /// The server as Cloud Files keeps it: at the address picked, with this account's token for it. `id` keeps the
    /// entry being edited.
    public static func saved(_ server: Server, at connection: Connection, id: String? = nil) -> AListServer {
        AListServer(id: id ?? UUID().uuidString, name: server.name, address: connection.uri, password: server.accessToken, kind: .plex)
    }

    private func call(_ method: String, _ path: String, query: [String: String], token: String? = nil) async throws -> Any {
        guard var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else { throw TVError.invalidURL }
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        Plex.clientHeaders(token: token).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), let answer = try? JSONSerialization.jsonObject(with: data) else {
            Diagnostics.shared.record(.warning, "files", "plex.tv \(method) \(path.hasPrefix("/api/v2/pins/") ? "/api/v2/pins/{id}" : path) status=\(status)")
            throw TVError.http(status)
        }
        return answer
    }
}

/// The wait for a link code, step by step: each answer about the code, and what comes of it.
public struct PlexPINPoll: Equatable, Sendable {
    public enum Answer: Equatable, Sendable {
        /// Not entered yet.
        case pending
        case token(String)
        /// plex.tv no longer knows the code.
        case gone
        /// The request failed.
        case failed(String)
    }

    public enum Step: Equatable, Sendable {
        case wait
        case linked(String)
        case expired
        case failed(String)
    }

    /// Failed requests in a row that end the wait.
    static let failureLimit = 5
    let expiresAt: Date
    let deadline: Date
    private(set) var failures = 0

    public init(pin: PlexLink.PIN, started: Date, timeout: TimeInterval) {
        expiresAt = pin.expiresAt
        deadline = started.addingTimeInterval(timeout)
    }

    public mutating func next(_ answer: Answer, now: Date) -> Step {
        switch answer {
        case .token(let token) where !token.isEmpty: return .linked(token)
        case .gone: return .expired
        case .failed(let message):
            failures += 1
            if failures >= Self.failureLimit { return .failed(message) }
        default: failures = 0
        }
        return now >= expiresAt || now >= deadline ? .expired : .wait
    }
}
