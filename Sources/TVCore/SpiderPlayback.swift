import Foundation
import Network

/// Plays what a JavaScript source's own proxy answers, as FongMi's player does: `playerContent` returns a
/// `getProxy()` address, and the script's `proxy(params)` answers it with the playlist it decrypted. The player fetches
/// addresses itself, unlike posters (`SpiderProxy.data`), so these are served over loopback, behind a per-launch token.
/// Proxy addresses inside such a playlist (a variant, a key, a segment) are served here too; its other addresses are
/// left as the script wrote them. The script is asked again each time the player reads an address, so a live playlist
/// moves on.
actor SpiderPlayback {
    static let shared = SpiderPlayback()
    private let token = UUID().uuidString.lowercased()
    private let queue = DispatchQueue(label: "tvbox.spider.playback")
    private let answer: @Sendable (String) async throws -> LoopbackPlaylist.Answer
    private var listener: NWListener?
    private var port: UInt16?
    private var starting: Task<UInt16, Error>?
    /// The answer `open` checked, by query, for the player's first read: the script isn't asked twice to start.
    private var opened: [String: (answer: LoopbackPlaylist.Answer, at: ContinuousClock.Instant)] = [:]

    /// `answer` is what the source answers a proxy query with.
    init(answer: @escaping @Sendable (String) async throws -> LoopbackPlaylist.Answer = { try await SpiderProxy.answer($0) }) { self.answer = answer }

    /// Where the player reads `url`, a proxy address of the JavaScript source `siteKey`: this server for a playlist, or
    /// the address the script redirects to. Anything else is refused: a script hands its whole answer over at once, so
    /// a video file can't be read through it.
    func open(_ url: URL, siteKey: String) async throws -> URL {
        let query = Self.query(of: url, siteKey: siteKey)
        let first = try await answer(query)
        if let location = first.redirect { return location }
        guard (200..<300).contains(first.status) else { throw TVError.http(first.status) }
        guard HLSSanitizer.text(first.body) != nil else {
            Diagnostics.shared.record(.warning, "spider.proxy", "source=\(siteKey) answered playback with no playlist bytes=\(first.body.count)")
            throw TVError.unsupported(L10n.text("This source needs a playback proxy that is not supported yet."))
        }
        opened = opened.filter { Self.fresh($0.value.at) }
        opened[query] = (first, .now)
        guard let address = Self.address(query, name: "index.m3u8", port: try await listen(), token: token) else { throw TVError.invalidURL }
        return address
    }

    /// Whether `url` is one of this server's addresses.
    nonisolated func serves(_ url: URL) -> Bool {
        url.scheme == "http" && url.host() == "127.0.0.1" && url.pathComponents.dropFirst().first == token
    }

    /// Listens again, on the same port, when `url` is served here and nothing answers: iOS and tvOS take back a
    /// suspended app's listening sockets.
    nonisolated func wake(_ url: URL) async {
        guard serves(url) else { return }
        _ = try? await listen()
    }

    /// For tests: stops listening, as iOS does to a suspended app.
    func drop() { listener?.cancel() }

    // MARK: Addresses

    /// The query of a proxy address, naming its source: without a `siteKey` it would go to whichever source answered last.
    static func query(of url: URL, siteKey: String) -> String {
        let query = url.query(percentEncoded: true) ?? ""
        guard !LoopbackPlaylist.parameters(query).contains(where: { $0.name == "siteKey" }) else { return query }
        return query + "&siteKey=" + (siteKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? siteKey)
    }

    private static func address(_ query: String, name: String, port: UInt16, token: String) -> URL? {
        URL(string: "http://127.0.0.1:\(port)/\(token)/\(name)?\(query)")
    }

    private static func fresh(_ time: ContinuousClock.Instant) -> Bool { time.duration(to: .now) < .seconds(60) }

    /// `text` with its proxy addresses, on lines of their own or in `URI="…"`, given by `serve`, which is told the name
    /// each is served under: a playlist's (a variant or a rendition) or a segment's.
    static func rewrite(_ text: String, serve: (URL, String) -> URL?) -> String {
        let segment = text.contains("#EXT-X-MAP") ? "media.m4s" : "media.ts"
        var variantNext = false
        return text.components(separatedBy: "\n").map { line in
            let tag = line.hasPrefix("#")
            let playlist = tag ? line.hasPrefix("#EXT-X-MEDIA:") || line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") : variantNext
            if tag { variantNext = line.hasPrefix("#EXT-X-STREAM-INF") }
            else if !line.allSatisfy(\.isWhitespace) { variantNext = false }
            let pattern = tag ? #"(?<=URI=")[^"]+"# : #"\S+"#
            guard let range = line.range(of: pattern, options: .regularExpression),
                  let url = URL(string: LoopbackPlaylist.normalize(String(line[range]))), SpiderProxy.handles(url),
                  let served = serve(url, playlist ? "index.m3u8" : segment) else { return line }
            return line.replacingCharacters(in: range, with: served.absoluteString)
        }.joined(separator: "\n")
    }

    // MARK: Serving

    private func listen() async throws -> UInt16 {
        if let starting { return try await starting.value }
        let task = Task { try await self.ready() }
        starting = task
        defer { starting = nil }
        return try await task.value
    }

    private func ready() async throws -> UInt16 {
        if let port, let probe = Self.address("", name: "", port: port, token: token), listener?.state == .ready,
           await !PlaybackFailure.loopbackPortRefuses(probe) { return port }
        listener?.cancel(); listener = nil
        // The same port, so the addresses the player holds go on working.
        if let port, let kept = NWEndpoint.Port(rawValue: port), let again = try? await bind(kept) { return again }
        let fresh = try await bind(.any)
        port = fresh
        return fresh
    }

    private func bind(_ port: NWEndpoint.Port) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        let server = try NWListener(using: parameters)
        listener = server
        server.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global(qos: .userInitiated))
            self?.receive(connection, buffer: Data())
        }
        let started = OneShot<UInt16>()
        return try await withCheckedThrowingContinuation { continuation in
            started.set(continuation)
            server.stateUpdateHandler = { state in
                switch state {
                case .ready: if let port = server.port { started.resume(.success(port.rawValue)) }
                case .failed(let error), .waiting(let error): started.resume(.failure(error))
                case .cancelled: started.resume(.failure(CancellationError()))
                default: break
                }
            }
            server.start(queue: queue)
        }
    }

    private nonisolated func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            let bytes = buffer + (data ?? Data())
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil { Task { await self.serve(connection, request: bytes) } }
            else if error != nil || complete || bytes.count > 65536 { connection.cancel() }
            else { self.receive(connection, buffer: bytes) }
        }
    }

    private func serve(_ connection: NWConnection, request: Data) async {
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let fields = (lines.first ?? "").split(separator: " ")
        guard fields.count >= 2, fields[0] == "GET" || fields[0] == "HEAD" else { LocalMediaServer.send(connection, status: 405); return }
        let target = fields[1].split(separator: "?", maxSplits: 1).map(String.init)
        guard target.count == 2, target[0].hasPrefix("/\(token)/"), let port else { LocalMediaServer.send(connection, status: 404); return }
        let query = target[1], head = fields[0] == "HEAD"
        let reply: LoopbackPlaylist.Answer
        if let first = opened[query], Self.fresh(first.at) {
            reply = first.answer
            if !head { opened[query] = nil }
        } else {
            do { reply = try await answer(query) } catch { LocalMediaServer.send(connection, status: 502); return }
        }
        if let location = reply.redirect { LocalMediaServer.send(connection, status: 302, extra: "Location: \(location.absoluteString)\r\n"); return }
        guard (200..<300).contains(reply.status) else { LocalMediaServer.send(connection, status: (400..<600).contains(reply.status) ? reply.status : 502); return }
        var body = reply.body, name = (target[0] as NSString).pathExtension
        if let text = HLSSanitizer.text(body) {
            let siteKey = LoopbackPlaylist.parameters(query).first { $0.name == "siteKey" }?.value ?? ""
            body = Data(Self.rewrite(text) { url, name in
                Self.address(Self.query(of: url, siteKey: siteKey), name: name, port: port, token: token)
            }.utf8)
            name = "m3u8"
        }
        LocalMediaServer.answer(connection, size: Int64(body.count), header: lines.first { $0.lowercased().hasPrefix("range: bytes=") }, head: head, name: name) { range in
            Data(body[body.startIndex + Int(range.lowerBound)...body.startIndex + Int(range.upperBound)])
        }
    }
}
