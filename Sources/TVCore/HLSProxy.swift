import Foundation
import Network

/// A private loopback endpoint between AVPlayer and an HLS stream. Only URLs found in this playback's playlists are
/// registered; it is not an open web proxy. The Mac plays every HLS stream through it; iPhone, iPad and Apple TV
/// when a stream played directly failed in a way it gets past (`recovers`).
///
/// What it does that AVPlayer alone doesn't, as players built on FFmpeg or ExoPlayer do:
/// - waits for a slow first playlist, and asks again for one that doesn't come (AVPlayer gives up after 20 s with
///   -1008/-12884; ExoPlayer asks again), within a time budget for the whole start;
/// - repairs playlists AVPlayer refuses (`HLSSanitizer`) and cuts spliced-in ads (`AdSkip`);
/// - drops the picture some hosts put before each MPEG-TS segment (`MediaPayload`);
/// - asks once more after a dropped connection or a 502, 503 or 504, and otherwise passes the server's own status on;
/// - renews a live playlist whose reload is refused (an expired signature) from a fresh address of the same stream, under
///   the names AVPlayer already knows (`renewsLive(with:)`), so the item plays on instead of opening again.
/// - keeps a loopback live relay's segment names stable when it regenerates its paths on every playlist reload.
///
/// Memory stays bounded: a playlist is read to at most 16 MB and given up on as soon as its first bytes are a stream
/// (an `.m3u8` address that sends endless MPEG-TS), and segments are passed through as they come, not held whole.
public actor HLSProxy {
    /// Upstream transfer counters for the player's loading card, and the last upstream failure: AVPlayer only hears
    /// the status the proxy answers, so speed and the real reason must come from here.
    public final class Stats: @unchecked Sendable {
        public struct Snapshot {
            public var received: Int64 = 0
            public var host: String?
            public var status: Int?
            public var failure: String?
            /// The `URLError` code of the last upstream failure that wasn't an HTTP answer. A certificate the system
            /// refused is -1200…-1206 (AVPlayer is answered 495 for it; see `gatewayStatus(for:)`).
            public var code: Int?
        }
        private let lock = NSLock()
        private var value = Snapshot()
        public var snapshot: Snapshot { lock.withLock { value } }
        func received(_ count: Int, from host: String?) {
            guard count > 0 else { return }
            lock.withLock { value.received += Int64(count); value.host = host ?? value.host; value.status = nil; value.failure = nil; value.code = nil }
        }
        func failed(_ host: String?, status: Int?, message: String?, code: Int? = nil) {
            lock.withLock { value.host = host ?? value.host; value.status = status; value.failure = message; value.code = code }
        }
    }

    /// Why the proxy can't serve a stream.
    public enum Failure: LocalizedError, Equatable {
        /// The address sends a stream (MPEG-TS, FLV, MP4…), not a playlist: there is nothing to repair, and it is
        /// not read on.
        case notPlaylist(String)
        /// A "playlist" over 16 MB.
        case tooLarge
        /// The first playlist's server answered this status.
        case status(Int)
        public var errorDescription: String? {
            switch self {
            case .notPlaylist(let kind): "not an HLS playlist (\(kind))"
            case .tooLarge: "playlist over 16 MB"
            case .status(let status): "HTTP \(status)"
            }
        }
    }

    /// How long `start` may take before AVPlayer is given the stream.
    public enum Patience: Sendable {
        /// The stream's own start (the Mac plays every HLS stream through the proxy): up to 45 s in all, a second
        /// request for the first playlist after 10 s.
        case opening
        /// iOS and tvOS use the proxy for ad filtering when the address actually serves HLS. A failed first request
        /// returns to the native path within AVPlayer's usual opening window.
        case adFiltering
        /// A retry after AVPlayer already gave up on the stream (it waited up to 20 s): up to 30 s in all, a second
        /// request after 8 s, and any failure of the first playlist is thrown, so the player reports the first
        /// failure and moves on to the next line.
        case retry
        /// Identify a replay response without delaying normal HLS playback or fetching its renditions.
        case probe
        /// A selected rendition timed out on the initial proxy. Warm up renditions with the original opening budget.
        case retryRenditions
        var budget: Duration {
            switch self {
            case .opening, .retryRenditions: .seconds(45)
            case .adFiltering: .seconds(3)
            case .probe: .seconds(18)
            case .retry: .seconds(30)
            }
        }
        var hedge: Duration {
            switch self {
            case .opening, .retryRenditions: .seconds(10)
            case .adFiltering: .seconds(1)
            case .probe: .seconds(6)
            case .retry: .seconds(8)
            }
        }
        var prefetchesRenditions: Bool { self == .retry || self == .retryRenditions }
    }

    public nonisolated let stats = Stats()
    /// What was repaired for this stream so far (`HLSSanitizer`'s fixes, `image-header`, `retry`, `slow-playlist`).
    public private(set) var repairs: [String] = []
    private let token = UUID().uuidString
    private let headers: [String: String]
    private let cacheMedia: Bool
    /// Finished media playlists' ordinary segment URIs only; URI attributes such as keys and maps never enter this set.
    private var cacheableSegmentsByPlaylist: [String: Set<String>] = [:]
    private var liveSegmentKeys: Set<String> = []
    private var nonMediaSegmentKeys: Set<String> = []
    /// Media playlists named by a SUBTITLES rendition in a master playlist.
    private var subtitlePlaylistKeys: Set<String> = []
    private let queue = DispatchQueue(label: "tvbox.hls")
    private var listener: NWListener?
    private var routes: [String: URL] = [:]
    /// The key each upstream URL was given. A live playlist is fetched again every few seconds and
    /// must name its segments the same way each time; fresh names make AVPlayer fail (-12312).
    private var keys: [URL: String] = [:]
    private var base: URL?
    private var startup: CheckedContinuation<Void, Error>?
    /// Startup responses and renewed playlists, each served once while fresh.
    private var prefetched: [String: (reply: Upstream, at: Date)] = [:]
    private var opening: (deadline: ContinuousClock.Instant, patience: Patience)?
    private var requestedPlaylists: Set<String> = []
    private var openingRequests: [String: Task<Upstream, Error>] = [:]
    /// A fresh address of the stream, and the headers it is asked with, for a live playlist whose reload was refused.
    public typealias Renew = @Sendable () async -> (url: URL, headers: [String: String])?
    private var renew: Renew?
    /// The key of the stream's own address (`start`).
    private var root: String?
    /// What each live media playlist last showed AVPlayer, by key: a refused one is renewed only into a window that
    /// carries on from it.
    private var windows: [String: LiveHLSRenewal.Window] = [:]
    /// Playlists read from a renewed address: their segments keep the names AVPlayer knows them by (`noteWindow`).
    private var renewedKeys: Set<String> = []
    private var renewing: Task<[String: Upstream]?, Never>?
    private var renewals = 0
    private var renewalFailed = false
    private var lastRenewal: ContinuousClock.Instant?
    private var cooldown = LiveHLSRenewal.cooldown
    /// The names each live media playlist listed when AVPlayer last read it, by the playlist's key (#3783).
    private var listed: [String: Set<String>] = [:]
    /// Names that went out of every live playlist's window, oldest first. A live stream adds a name for each segment,
    /// for hours: past `retiredLimit` of these, the oldest are forgotten. AVPlayer never asks again for a segment its
    /// live playlist stopped listing that long ago; a VOD playlist's names are kept for as long as the stream plays.
    private var retired: [String] = []
    static let retiredLimit = 512
    static let playlistLimit = 16 << 20
    /// How far to look for MPEG-TS when a segment starts with an image.
    static let headLimit = 64 << 10
    #if DEBUG
    private var qaDropped = false
    #endif
    /// Buffer Ahead (`bufferAhead(after:)`): each finished media playlist's segments in order, where each name sits,
    /// the copies on disk and those on their way, the folder and the room they have.
    var segmentOrder: [String: [(name: String, seconds: Double)]] = [:]
    var segmentPlace: [String: (playlist: String, position: Int)] = [:]
    var buffered: [String: BufferedSegment] = [:]
    var buffering: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    var bufferFolder: URL?
    var bufferRoom: Int64 = 0
    var bufferUsed: Int64 = 0
    var lastSegment: String?
    /// Segments whose copy failed: never tried again, so a server that refuses one is not asked over and over.
    var bufferFailed: Set<String> = []
    /// For tests: the minutes, in seconds, instead of the setting's.
    var bufferSeconds: Double?
    func setBufferSeconds(_ seconds: Double?) { bufferSeconds = seconds }
    public init(headers: [String: String], cacheMedia: Bool = false) { self.headers = headers; self.cacheMedia = cacheMedia }

    /// Where a fresh address of the stream comes from when the server refuses a reload of a live playlist AVPlayer is
    /// reading (401, 403, 404, 410, or a short answer that isn't a playlist): the room's platform or the episode's
    /// source. The fresh playlist is served under the refused one's name, and the item plays on, when it is the same
    /// stream: the same address but for its signature, the same headers, and a window that carries on from the last one
    /// (`LiveHLSRenewal`). Otherwise, or when a renewal failed once, AVPlayer gets the refusal, as without this.
    /// Renewals are at least `LiveHLSRenewal.cooldown` apart and at most `LiveHLSRenewal.limit`; nothing is polled.
    public func renewsLive(with renew: Renew?, cooldown: Duration = LiveHLSRenewal.cooldown) { self.renew = renew; self.cooldown = cooldown }

    /// The loopback address of `url`'s playlist once its first response is in. Normal startup lets AVPlayer select
    /// its own renditions. Recovery warms them up before giving AVPlayer a stream it already timed out on.
    public func start(url: URL, patience: Patience = .opening) async throws -> URL {
        do { try await bind() }
        catch { stop(); throw error }
        let address = register(url, kind: .playlist)
        root = address.lastPathComponent
        let clock = ContinuousClock()
        let deadline = clock.now + patience.budget
        opening = (deadline, patience)
        let started = clock.now
        do {
            let first = try await firstPlaylist(url, until: deadline, hedge: patience.hedge)
            guard (200..<300).contains(first.status) || patience == .opening else { throw Failure.status(first.status) }
            if patience == .adFiltering, !Self.startsPlaylist(first.data), HLSSanitizer.text(first.data) == nil {
                throw Failure.notPlaylist("non-HLS response")
            }
            if patience.prefetchesRenditions { await prefetchVariants(of: first, until: deadline) }
            try Task.checkCancellation()
            prefetched[address.lastPathComponent] = (first, .now)
            let seconds = (clock.now - started).components.seconds
            if seconds > 15 { repaired("slow-playlist", host: url.host(), detail: "seconds=\(seconds)") }
        } catch {
            if Task.isCancelled { stop(); throw CancellationError() }
            var status: Int?
            if case .status(let code)? = error as? Failure { status = code }
            stats.failed(url.host(), status: status, message: error.localizedDescription, code: (error as? URLError)?.code.rawValue)
            // A stream that isn't a playlist plays without the proxy; a retry reports the stream's first failure.
            if patience != .opening || error is Failure { stop(); throw error }
            // AVPlayer hears of it at once, rather than after another wait for the same server.
            prefetched[address.lastPathComponent] = (Upstream(status: Self.gatewayStatus(for: error), data: Data(), url: url,
                                                              failure: error.localizedDescription, code: (error as? URLError)?.code.rawValue), .now)
        }
        #if DEBUG
        dropForQA()
        #endif
        return address
    }

    /// Whether `url` is one of this proxy's addresses.
    public nonisolated func serves(_ url: URL) -> Bool {
        url.scheme == "http" && url.host() == "127.0.0.1" && url.pathComponents.dropFirst().first == token
    }

    /// Script-owned HTTP HLS servers, including Python relays, need the adapter even when ad filtering is off.
    public nonisolated static func isLoopbackPlaylist(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http" && url.pathExtension.lowercased() == "m3u8"
            && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host()?.lowercased() ?? "")
    }

    /// `url` (one of this proxy's addresses) on a new listener. iOS and tvOS take back a suspended app's listening
    /// sockets, and AVPlayer is then refused (-1004): the same stream, with the same names, listens again.
    public func relisten(_ url: URL) async throws -> URL {
        let key = url.lastPathComponent
        guard serves(url), routes[key] != nil else { throw URLError(.cannotConnectToHost) }
        listener?.cancel(); listener = nil
        try await bind()
        Diagnostics.shared.record(.info, "player", "hls proxy relisten host=\(routes[key]?.host() ?? "-")")
        return base!.appendingPathComponent(key)
    }

    private func bind() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        listener = server
        server.newConnectionHandler = { [weak self] connection in
            connection.start(queue: DispatchQueue.global(qos: .userInitiated))
            Task { await self?.receive(connection, buffer: Data()) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            startup = continuation
            let id = ObjectIdentifier(server)
            server.stateUpdateHandler = { [weak self] state in Task { await self?.stateChanged(state, of: id) } }
            server.start(queue: queue)
        }
    }
    private func stateChanged(_ state: NWListener.State, of id: ObjectIdentifier) {
        // A listener that was replaced (`relisten`) says it was cancelled: that isn't the new one's start.
        guard let listener, ObjectIdentifier(listener) == id, let continuation = startup else { return }
        switch state {
        case .ready:
            guard let port = listener.port else { return }
            base = URL(string: "http://127.0.0.1:\(port.rawValue)/\(token)/")!
            startup = nil
            continuation.resume()
        case .failed(let error): startup = nil; continuation.resume(throwing: error)
        case .cancelled: startup = nil; continuation.resume(throwing: CancellationError())
        default: break
        }
    }
    public func stop() {
        listener?.cancel(); listener = nil; routes.removeAll(); keys.removeAll(); prefetched.removeAll(); cacheableSegmentsByPlaylist.removeAll()
        liveSegmentKeys.removeAll(); nonMediaSegmentKeys.removeAll(); subtitlePlaylistKeys.removeAll()
        opening = nil; requestedPlaylists.removeAll()
        openingRequests.values.forEach { $0.cancel() }; openingRequests.removeAll()
        windows.removeAll(); renewedKeys.removeAll(); renewing?.cancel(); renewing = nil; renew = nil
        listed.removeAll(); retired.removeAll()
        startup?.resume(throwing: CancellationError()); startup = nil
        closeBuffer()
    }

    #if DEBUG
    /// QA: `-qaProxyDropAfter <seconds>` stops the listener once, that long after the stream started, as iOS does to
    /// a suspended app's listening sockets.
    private func dropForQA() {
        let seconds = UserDefaults.standard.double(forKey: "qaProxyDropAfter")
        guard seconds > 0, !qaDropped else { return }
        qaDropped = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            await self?.dropListener()
        }
    }
    private func dropListener() {
        Diagnostics.shared.record(.info, "player", "hls proxy qa drop")
        listener?.cancel(); listener = nil
    }
    #endif

    enum Kind { case playlist, segment }
    /// Media names keep their extension, which AVPlayer may go by; anything else is called a transport stream.
    private static let mediaExtensions: Set<String> = ["ts", "m4s", "mp4", "m4a", "m4v", "aac", "mp3", "ac3", "ec3", "vtt", "webvtt", "key"]
    private static let subtitleExtensions: Set<String> = ["vtt", "webvtt", "srt", "ass", "ssa", "ttml", "dfxp", "sub", "sbv", "smi", "lrc"]
    private static func isSubtitle(_ url: URL) -> Bool { subtitleExtensions.contains(url.pathExtension.lowercased()) }
    private func register(_ url: URL, kind: Kind, identity: String? = nil) -> URL {
        if identity == nil, let key = keys[url] { return base!.appendingPathComponent(key) }
        let given = url.pathExtension.lowercased()
        let extensionName = kind == .playlist || given == "m3u8" ? "m3u8" : Self.mediaExtensions.contains(given) ? given : "ts"
        let key = (identity ?? UUID().uuidString) + "." + extensionName
        routes[key] = url
        // Relay identities belong to a playlist and media sequence, not a URL shared by other renditions.
        // Their route is updated in place; no aliases for obsolete relay generations accumulate in `keys`.
        if identity == nil { keys[url] = key }
        return base!.appendingPathComponent(key)
    }

    // MARK: Upstream

    struct Upstream: Sendable {
        var status: Int
        var data: Data
        var mime: String?
        var url: URL
        var contentRange: String?
        /// For an answer the proxy made up because the server couldn't be reached: why, and the `URLError` code.
        var failure: String?
        var code: Int?
    }

    /// The first playlist, within `deadline`: a second request goes out after `hedge` while the first still waits
    /// (a connection that hangs), or 0.4 s after the first failed in a way that may pass; the first answer wins, so a
    /// server that is only slow still counts. AVPlayer itself gives up after 20 s and never asks again.
    private func firstPlaylist(_ url: URL, until deadline: ContinuousClock.Instant, hedge: Duration) async throws -> Upstream {
        enum Attempt: Sendable { case reply(Upstream), failed(Error), hedge, deadline }
        let timeout = Self.seconds(deadline - .now)
        return try await withThrowingTaskGroup(of: Attempt.self) { group in
            var started = 0, running = 0
            func launch(after delay: Duration) {
                started += 1; running += 1
                group.addTask {
                    if delay > .zero { try await Task.sleep(for: delay) }
                    do { return .reply(try await self.download(url, timeout: timeout)) } catch { return .failed(error) }
                }
            }
            launch(after: .zero)
            group.addTask { try await Task.sleep(for: hedge); return .hedge }
            group.addTask { try await Task.sleep(until: deadline); return .deadline }
            var lastError: Error = Self.timedOut
            var lastReply: Upstream?
            while let attempt = try await group.next() {
                switch attempt {
                case .reply(let reply) where !Self.transient(status: reply.status):
                    group.cancelAll(); return reply
                case .reply(let reply):
                    running -= 1; lastReply = reply
                    repaired("retry", host: url.host(), detail: "status=\(reply.status)")
                case .failed(let error):
                    running -= 1; lastError = error
                    guard Self.transient(error), !(error is CancellationError) else { group.cancelAll(); throw error }
                    repaired("retry", host: url.host(), detail: "code=\((error as? URLError)?.code.rawValue ?? 0)")
                case .hedge:
                    if started < 2 { repaired("retry", host: url.host(), detail: "waited=\(hedge.components.seconds)s"); launch(after: .zero) }
                    continue
                case .deadline:
                    group.cancelAll()
                    if let lastReply { return lastReply }
                    throw Self.timedOut
                }
                if running == 0 {
                    if started < 2 { launch(after: .milliseconds(400)); continue }
                    group.cancelAll()
                    if let lastReply { return lastReply }
                    throw lastError
                }
            }
            throw lastError
        }
    }

    /// A playlist AVPlayer asks for itself (a live reload, a variant): two tries of 8 s, as it waits up to 20 s.
    private func fetchPlaylist(_ url: URL) async throws -> Upstream {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let reply = try await download(url, timeout: 8)
                guard Self.transient(status: reply.status), attempt < 2 else { return reply }
                repaired("retry", host: url.host(), detail: "status=\(reply.status)")
            } catch {
                if Task.isCancelled || error is CancellationError { throw error }
                guard Self.transient(error), attempt < 2 else { throw error }
                repaired("retry", host: url.host(), detail: "code=\((error as? URLError)?.code.rawValue ?? 0)")
            }
            try await Task.sleep(for: .milliseconds(400 * attempt))
        }
    }

    /// A playlist, whole: at most 16 MB, and given up on as soon as its first kilobyte is a stream instead of text.
    private func download(_ url: URL, timeout: TimeInterval) async throws -> Upstream {
        var request = URLRequest(url: HostRedirects.shared.rewrite(url), timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (stream, reply) = try await URLSession.shared.httpBytes(for: request)
        guard let response = reply as? HTTPURLResponse else { stream.task.cancel(); throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            stream.task.cancel()
            stats.failed(url.host(), status: response.statusCode, message: nil)
            return Upstream(status: response.statusCode, data: Data(), mime: response.mimeType, url: response.url ?? url)
        }
        var raw = Data()
        var pending = 0
        do {
            for try await byte in stream {
                raw.append(byte); pending += 1
                if raw.count == 1024, let kind = Self.binary(raw) { throw Failure.notPlaylist(kind) }
                if raw.count > Self.playlistLimit { throw Failure.tooLarge }
                if pending == 32 << 10 { stats.received(pending, from: url.host()); pending = 0 }
            }
        } catch {
            stream.task.cancel()
            throw error
        }
        stats.received(pending, from: url.host())
        return Upstream(status: response.statusCode, data: raw, mime: response.mimeType, url: response.url ?? url,
                        contentRange: response.value(forHTTPHeaderField: "Content-Range"))
    }

    /// A segment's answer, up to its headers: two tries of 20 s for a connection that drops or a 502, 503 or 504.
    private func open(_ url: URL, range: String?) async throws -> (HTTPBytes, HTTPURLResponse) {
        try await open(url, range: range, method: "GET")
    }
    private func open(_ url: URL, range: String?, method: String) async throws -> (HTTPBytes, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            do {
                var request = URLRequest(url: HostRedirects.shared.rewrite(url), timeoutInterval: 20)
                request.httpMethod = method
                headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
                if let range { request.setValue(range, forHTTPHeaderField: "Range") }
                let (stream, reply) = try await URLSession.shared.httpBytes(for: request)
                guard let response = reply as? HTTPURLResponse else { stream.task.cancel(); throw URLError(.badServerResponse) }
                guard Self.transient(status: response.statusCode), attempt < 2 else { return (stream, response) }
                stream.task.cancel()
                repaired("retry", host: url.host(), detail: "status=\(response.statusCode)")
            } catch {
                if Task.isCancelled || error is CancellationError { throw error }
                guard Self.transient(error), attempt < 2 else { throw error }
                repaired("retry", host: url.host(), detail: "code=\((error as? URLError)?.code.rawValue ?? 0)")
            }
            try await Task.sleep(for: .milliseconds(400 * attempt))
        }
    }

    /// On recovery, warm up the master playlist's first renditions before AVPlayer starts its own timeout.
    private func prefetchVariants(of master: Upstream, until deadline: ContinuousClock.Instant) async {
        guard (200..<300).contains(master.status), let text = HLSSanitizer.text(master.data) else { return }
        let playlist = HLSSanitizer.sanitize(text).text
        guard playlist.contains("#EXT-X-STREAM-INF") else { return }
        let remaining = deadline - .now
        guard remaining > .seconds(2) else { return }
        let addresses = Array(Self.addresses(in: playlist, origin: master.url).filter { $0.playlist }.map(\.url).prefix(6))
        var keyed: [(String, URL)] = []
        for url in addresses { keyed.append((register(url, kind: .playlist).lastPathComponent, url)) }
        let timeout = Self.seconds(remaining)
        let replies = await withTaskGroup(of: (String, Upstream?)?.self) { group in
            for (key, url) in keyed { group.addTask { (key, try? await self.download(url, timeout: timeout)) } }
            group.addTask { try? await Task.sleep(until: deadline); return nil }
            var all: [(String, Upstream?)] = []
            for await reply in group {
                guard let reply else { break }
                all.append(reply)
                if all.count == keyed.count { break }
            }
            group.cancelAll()
            return all
        }
        for case let (key, reply?) in replies { prefetched[key] = (reply, .now) }
    }

    // MARK: Serving

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            var bytes = buffer
            if let data { bytes.append(data) }
            let request = bytes
            Task {
                guard let self else { connection.cancel(); return }
                if bytes.range(of: Data("\r\n\r\n".utf8)) != nil { await self.serve(connection, request: request) }
                else if error != nil || complete || bytes.count > 16384 { connection.cancel() }
                else { await self.receive(connection, buffer: request) }
            }
        }
    }
    private func serve(_ connection: NWConnection, request: Data) async {
        guard let text = String(data: request, encoding: .utf8), let line = text.components(separatedBy: "\r\n").first else { connection.cancel(); return }
        let fields = line.split(separator: " ")
        guard fields.count >= 2, fields[0] == "GET" || fields[0] == "HEAD" else { send(connection, code: 405, data: Data()); return }
        let path = String(fields[1]).components(separatedBy: "?")[0]
        let parts = path.split(separator: "/")
        guard parts.count == 2, parts[0] == token, let url = routes[String(parts[1])] else { send(connection, code: 404, data: Data()); return }
        let key = String(parts[1])
        let head = fields[0] == "HEAD"
        let range = text.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") }
            .map { String($0.drop { $0 != "=" }.dropFirst()) }
        guard key.hasSuffix(".m3u8") else {
            // Buffer Ahead: from its copy on disk, the stretch after it fetched on; a segment the player waits for is
            // fetched first, and the stretch after it only then, so the copies never slow the segment that's wanted.
            if buffered[key] != nil || buffering[key] != nil {
                bufferAhead(after: key)
                if await serveBuffered(connection, key: key, range: range, head: head) { return }
            }
            await relay(connection, url: url, key: key, range: range, head: head)
            bufferAhead(after: key)
            return
        }
        if let early = prefetched[key], Date().timeIntervalSince(early.at) < 20 {
            if !head { prefetched[key] = nil }
            requestedPlaylists.insert(key)
            respond(connection, reply: early.reply, url: url, range: range, head: head, key: key); return
        }
        prefetched[key] = nil
        do {
            var reply = try await requestedPlaylist(url, key: key, head: head)
            guard routes[key] != nil else { connection.cancel(); return }
            if refused(reply, key: key), let renewed = await renewed(key) { reply = renewed }
            respond(connection, reply: reply, url: routes[key] ?? url, range: range, head: head, key: key)
        }
        catch { fail(connection, url: url, error) }
    }

    /// A selected rendition's first HEAD and GET share the startup download. A HEAD alone leaves the reply
    /// available for the first GET, while a live playlist's later reloads use the ordinary request policy.
    private func requestedPlaylist(_ url: URL, key: String, head: Bool) async throws -> Upstream {
        if let pending = openingRequests[key] {
            let reply = try await pending.value
            if !head { prefetched[key] = nil }
            return reply
        }
        guard requestedPlaylists.insert(key).inserted else {
            return try await fetchPlaylist(url)
        }
        let task = Task {
            defer { openingRequests[key] = nil }
            let reply: Upstream
            if let opening {
                // On mobile AVPlayer's own wait starts after the root was fetched. A slow root must not take
                // time away from the rendition AVPlayer chooses next.
                let deadline = opening.patience == .adFiltering ? ContinuousClock.now + opening.patience.budget : opening.deadline
                if opening.patience == .adFiltering || deadline - .now > .seconds(2) {
                    reply = try await firstPlaylist(url, until: deadline, hedge: opening.patience.hedge)
                } else {
                    reply = try await fetchPlaylist(url)
                }
            } else {
                reply = try await fetchPlaylist(url)
            }
            try Task.checkCancellation()
            if head { prefetched[key] = (reply, .now) }
            return reply
        }
        openingRequests[key] = task
        return try await task.value
    }

    // MARK: Live renewal

    /// A reload of a live playlist AVPlayer already reads, refused as an expired signature is.
    private func refused(_ reply: Upstream, key: String) -> Bool {
        guard renew != nil, windows[key] != nil else { return false }
        if [401, 403, 404, 410].contains(reply.status) { return true }
        // "Token expired" in a 200.
        return (200..<300).contains(reply.status) && reply.data.count < 4096 && HLSSanitizer.text(reply.data) == nil
    }

    /// The refused playlist `key`, read from a fresh address of the stream, or nil to pass the refusal on. One renewal
    /// runs at a time; a playlist refused meanwhile (an audio rendition) waits for it and reads its own fresh address.
    private func renewed(_ key: String) async -> Upstream? {
        let task: Task<[String: Upstream]?, Never>
        if let running = renewing { task = running } else {
            guard !renewalFailed, renewals < LiveHLSRenewal.limit,
                  lastRenewal.map({ $0.duration(to: .now) >= cooldown }) ?? true else {
                Diagnostics.shared.record(.info, "player", "hls proxy live renewal skipped failed=\(renewalFailed) renewals=\(renewals)")
                return nil
            }
            task = Task { await self.renewal(refused: key) }
            renewing = task
        }
        let replies = await task.value
        if renewing == task { renewing = nil }
        guard let replies else { return nil }
        if let reply = replies[key] { return reply }
        guard renewedKeys.contains(key), let url = routes[key], let previous = windows[key],
              let reply = try? await fetchPlaylist(url), (200..<300).contains(reply.status),
              let text = servedText(reply, quiet: true), let window = LiveHLSRenewal.Window(text, origin: reply.url),
              previous.continues(to: window) else { return nil }
        return reply
    }

    /// Asks `renew` for a fresh address and, when it is the same stream, moves the stream's playlists to it. Returns the
    /// refused playlist read there; nil (and no more renewals) when it isn't the same stream or can't be read.
    private func renewal(refused key: String) async -> [String: Upstream]? {
        func refuse(_ reason: String) -> [String: Upstream]? {
            renewalFailed = true
            Diagnostics.shared.record(.warning, "player", "hls proxy live renewal failed reason=\(reason) renewals=\(renewals)")
            return nil
        }
        guard let renew, let root, let rootURL = routes[root], let previous = windows[key] else { return refuse("no-source") }
        let fresh = await renew()
        guard listener != nil, !Task.isCancelled, routes[root] == rootURL else { return nil }
        guard let fresh else { return refuse("no-address") }
        guard Self.normalized(fresh.headers) == Self.normalized(headers) else { return refuse("headers") }
        guard fresh.url != rootURL else { return refuse("same-address") }
        guard LiveHLSRenewal.compatible(rootURL, fresh.url) else { return refuse("other-stream") }
        // The fresh address is the refused playlist itself, or the master playlist that lists it.
        guard let top = try? await download(fresh.url, timeout: 10), (200..<300).contains(top.status),
              let topText = servedText(top, quiet: true) else { return refuse("fresh-refused") }
        var moved: [String: URL] = [root: fresh.url]
        var candidate = top
        if key != root {
            guard topText.contains("#EXT-X-STREAM-INF") else { return refuse("not-master") }
            let listed = Self.addresses(in: topText, origin: top.url).filter(\.playlist).map(\.url)
            for (name, url) in routes where name != root && name.hasSuffix(".m3u8") {
                let matches = Set(listed.filter { LiveHLSRenewal.compatible(url, $0) })
                if matches.count == 1, let match = matches.first { moved[name] = match }
            }
            guard let address = moved[key] else { return refuse("variant-missing") }
            guard let reply = try? await download(address, timeout: 10), (200..<300).contains(reply.status) else { return refuse("fresh-refused") }
            candidate = reply
        }
        guard let text = servedText(candidate, quiet: true), let window = LiveHLSRenewal.Window(text, origin: candidate.url) else { return refuse("not-live") }
        guard previous.continues(to: window) else { return refuse("discontinuous") }
        guard listener != nil, !Task.isCancelled, routes[root] == rootURL else { return nil }
        for (name, url) in moved { routes[name] = url; keys[url] = name; renewedKeys.insert(name); prefetched[name] = nil }
        renewals += 1; lastRenewal = .now
        Diagnostics.shared.record(.info, "player", "hls proxy live renewal host=\(fresh.url.host() ?? "-") renewals=\(renewals) playlists=\(moved.count) window=\(window.first)-\(window.last)")
        return [key: candidate]
    }

    /// Notes the window of live playlist `key` as AVPlayer gets it. After a renewal, a segment, key or map whose new
    /// address differs from the old only by its signature keeps its old name (now fetched from the new address): the
    /// window reads on with nothing fetched twice, skipped or contradicted (-12312, "Media Entry URL not match").
    private func noteWindow(_ key: String, _ text: String, origin: URL) {
        guard let window = LiveHLSRenewal.Window(text, origin: origin) else { windows[key] = nil; return }
        if renewedKeys.contains(key), let previous = windows[key] {
            for (number, segment) in window.segments where keys[segment.url] == nil {
                guard let old = previous.segments[number], LiveHLSRenewal.compatible(old.url, segment.url), let name = keys[old.url] else { continue }
                routes[name] = segment.url; keys[segment.url] = name
            }
            let tags = Set(window.tags), oldTags = Set(previous.tags)
            for tag in tags where keys[tag] == nil {
                let matches = oldTags.filter { LiveHLSRenewal.compatible($0, tag) }
                guard matches.count == 1, let old = matches.first, tags.filter({ LiveHLSRenewal.compatible(old, $0) }).count == 1,
                      let name = keys[old] else { continue }
                routes[name] = tag; keys[tag] = name
            }
        }
        windows[key] = window
    }

    private static func normalized(_ headers: [String: String]) -> [String: String] {
        Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    private func fail(_ connection: NWConnection, url: URL, _ error: Error) {
        stats.failed(url.host(), status: nil, message: error.localizedDescription, code: (error as? URLError)?.code.rawValue)
        send(connection, code: Self.gatewayStatus(for: error), data: Data())
    }

    /// A whole answer: a playlist, sanitized and pointing here, or the body as it came.
    private func respond(_ connection: NWConnection, reply: Upstream, url: URL, range: String?, head: Bool, key: String? = nil) {
        guard (200..<300).contains(reply.status) else {
            // Pass the real status on, so AVPlayer and the loading card can tell an expired link from a dead server.
            if reply.failure != nil { stats.failed(url.host(), status: nil, message: reply.failure, code: reply.code) }
            else { stats.failed(url.host(), status: reply.status, message: nil) }
            send(connection, code: (400..<600).contains(reply.status) ? reply.status : 502, data: Data()); return
        }
        if reply.status == 206, let contentRange = reply.contentRange {
            send(connection, code: 206, data: reply.data, mime: reply.mime ?? "application/octet-stream",
                 extra: "Content-Range: \(contentRange)\r\n", head: head); return
        }
        var data = reply.data
        var mime = reply.mime ?? "application/octet-stream"
        if let playlistText = servedText(reply, quiet: false) {
            mime = "application/vnd.apple.mpegurl"
            if let key, renew != nil { noteWindow(key, playlistText, origin: reply.url) }
            let rewritten = rewrite(playlistText, origin: reply.url, playlist: key)
            data = Data(rewritten.text.utf8)
            if let key { note(rewritten.names, listedBy: key, live: !rewritten.master && !playlistText.contains("#EXT-X-ENDLIST")) }
        } else {
            let cleaned = MediaPayload.transportStream(data)
            if cleaned.count != data.count { mime = "video/mp2t"; repaired("image-header", host: url.host(), detail: "bytes=\(data.count - cleaned.count)") }
            data = cleaned
        }
        var extra = ""
        var code = 200
        if let range, let low = Int(range.components(separatedBy: "-")[0]), low >= 0, low < data.count {
            let high = min(Int(range.components(separatedBy: "-").last ?? "") ?? (data.count - 1), data.count - 1)
            if high >= low { extra = "Content-Range: bytes \(low)-\(high)/\(data.count)\r\n"; data = Data(data[low...high]); code = 206 }
        }
        send(connection, code: code, data: data, mime: mime, extra: extra, head: head)
    }

    /// A playlist's text as AVPlayer gets it, before its addresses point here: repaired (`HLSSanitizer`), its ads cut
    /// (`AdSkip`). Nil for a body that isn't a playlist. `quiet` leaves the repairs unlogged (a renewal's check).
    private func servedText(_ reply: Upstream, quiet: Bool) -> String? {
        guard let original = HLSSanitizer.text(reply.data) else { return nil }
        let sanitized = HLSSanitizer.sanitize(original)
        if !quiet { for fix in sanitized.fixes { repaired(fix, host: reply.url.host(), detail: nil) } }
        var text = sanitized.text
        if AdSkip.enabled, let cleaned = AdSkip.clean(text, origin: reply.url) {
            if !quiet { Diagnostics.shared.record(.info, "player", "ads removed runs=\(cleaned.runs) seconds=\(Int(cleaned.seconds)) host=\(cleaned.host)") }
            text = cleaned.text
        }
        return text
    }

    /// A segment, passed on as it comes. Only an image prefix needs the full inspection window.
    private func relay(_ connection: NWConnection, url: URL, key: String, range: String?, head: Bool) async {
        // A segment's byte range (`#EXT-X-BYTERANGE`) is asked of the server: not the whole file each time.
        let forwarded = range == nil || range == "0-" ? nil : range.map { "bytes=" + $0 }
        let stream: HTTPBytes, response: HTTPURLResponse
        do { (stream, response) = try await open(url, range: forwarded, method: head ? "HEAD" : "GET") }
        catch { fail(connection, url: url, error); return }
        let host = url.host()
        guard (200..<300).contains(response.statusCode) else {
            stream.task.cancel()
            stats.failed(host, status: response.statusCode, message: nil)
            send(connection, code: (400..<600).contains(response.statusCode) ? response.statusCode : 502, data: Data()); return
        }
        let contentRange = response.value(forHTTPHeaderField: "Content-Range")
        if head {
            stream.task.cancel()
            let total = response.expectedContentLength >= 0 && response.expectedContentLength <= Int64(Int.max)
                ? Int(response.expectedContentLength) : nil
            var code = response.statusCode == 206 ? 206 : 200
            var length = total
            var extra = code == 206 ? contentRange.map { "Content-Range: \($0)\r\n" } ?? "" : ""
            if response.statusCode == 200, let range, let total, total > 0 {
                let bounds = range.split(separator: "-", omittingEmptySubsequences: false)
                if bounds.count == 2, let low = Int(bounds[0]), low >= 0, low < total {
                    let high = bounds[1].isEmpty ? total - 1 : min(Int(bounds[1]) ?? (total - 1), total - 1)
                    if high >= low {
                        code = 206; length = high - low + 1
                        extra = "Content-Range: bytes \(low)-\(high)/\(total)\r\n"
                    }
                }
            }
            guard await write(connection, Self.header(code: code, length: length,
                                                       mime: response.mimeType ?? "application/octet-stream", extra: extra)) else { connection.cancel(); return }
            finish(connection); return
        }
        let representationLength = response.expectedContentLength
        let cacheable = cacheMedia && (range == nil || range == "0-") && response.statusCode == 200 && representationLength > 0
            && response.mimeType?.lowercased().contains("mpegurl") != true
            && !(response.mimeType?.lowercased().hasPrefix("text/") ?? false)
            && !(response.mimeType?.lowercased().hasPrefix("image/") ?? false)
            && !(response.mimeType?.lowercased().contains("ttml") ?? false)
            && !(response.mimeType?.lowercased().contains("vtt") ?? false)
            && !liveSegmentKeys.contains(key)
            && !nonMediaSegmentKeys.contains(key)
            && cacheableSegmentsByPlaylist.values.contains { $0.contains(key) }
        let cacheHandle = cacheable ? segmentHandle(url: response.url ?? url, response: response, length: representationLength) : nil
        if let cacheHandle, await serveCached(connection, handle: cacheHandle, length: representationLength, mime: response.mimeType ?? "application/octet-stream",
                                              range: range, task: stream.task) { return }
        var iterator = stream.makeAsyncIterator()
        var first = Data()
        var ended = false
        do {
            var prefixLimit = 1024
            while first.count < prefixLimit {
                guard let byte = try await iterator.next() else { ended = true; break }
                first.append(byte)
                if first.count == 12, MediaPayload.imagePrefixLimit(first) != nil { prefixLimit = Self.headLimit }
            }
        } catch { stream.task.cancel(); fail(connection, url: url, error); return }
        stats.received(first.count, from: host)
        let reply = { (data: Data) in Upstream(status: response.statusCode, data: data, mime: response.mimeType, url: response.url ?? url, contentRange: contentRange) }
        if Self.binary(first) == nil, Self.startsPlaylist(first) || response.mimeType?.lowercased().contains("mpegurl") == true {
            var data = first
            do {
                while !ended, let byte = try await iterator.next() {
                    data.append(byte)
                    if data.count > Self.playlistLimit { throw Failure.tooLarge }
                }
            } catch { stream.task.cancel(); fail(connection, url: url, error); return }
            respond(connection, reply: reply(data), url: url, range: range, head: head); return
        }
        let expected = response.expectedContentLength > 0 ? Int(response.expectedContentLength) : nil
        if response.statusCode == 206, let contentRange {
            let header = Self.header(code: 206, length: expected, mime: response.mimeType ?? "application/octet-stream", extra: "Content-Range: \(contentRange)\r\n")
            await pipe(connection, header: header, first: first, rest: ended ? nil : iterator, task: stream.task, skip: 0, limit: nil, head: head, host: host)
            return
        }
        var body = first
        var mime = response.mimeType ?? "application/octet-stream"
        let cleaned = MediaPayload.transportStream(first)
        let dropped = first.count - cleaned.count
        if dropped > 0 { body = cleaned; mime = "video/mp2t"; repaired("image-header", host: host, detail: "bytes=\(dropped)") }
        let total: Int? = ended ? body.count : expected.map { $0 - dropped }
        var code = 200, extra = "", skip = 0, length = total, limit: Int?
        if let range, let low = Int(range.components(separatedBy: "-")[0]), low >= 0 {
            if let total, low < total {
                let high = min(Int(range.components(separatedBy: "-").last ?? "") ?? (total - 1), total - 1)
                if high >= low {
                    code = 206; extra = "Content-Range: bytes \(low)-\(high)/\(total)\r\n"
                    skip = low; length = high - low + 1; limit = high - low + 1
                }
            } else if total == nil, low > 0 {
                // The server ignored the range and didn't say how long the file is: no part can be cut from it.
                stream.task.cancel()
                stats.failed(host, status: nil, message: "range ignored")
                send(connection, code: 502, data: Data()); return
            }
        }
        let header = Self.header(code: code, length: length, mime: mime, extra: extra)
        await pipe(connection, header: header, first: body, rest: ended ? nil : iterator, task: stream.task, skip: skip, limit: limit, head: head, host: host,
                   cacheHandle: dropped == 0 && Self.cacheableSegmentBytes(first)
                       && (range == nil || range == "0-") ? cacheHandle : nil, cacheKey: key)
    }

    /// Validator-free responses bypass this cache; only this GET response establishes the version before reuse.
    private func segmentHandle(url: URL, response: HTTPURLResponse, length: Int64) -> MediaPlaybackCache.Handle? {
        guard MediaPlaybackCache.accepts(response: response), MediaPlaybackCache.validator(for: response) != nil else { return nil }
        return MediaPlaybackCache.shared.open(url: url, headers: headers, response: response, length: length)
    }

    /// Runs after each awaited send: a stopped proxy's retired route cannot write late bytes into the cache.
    private func storeSegment(_ data: Data, for handle: MediaPlaybackCache.Handle, key: String?, at offset: Int64) {
        guard !data.isEmpty, !Task.isCancelled, listener != nil, let key, routes[key] != nil,
              !liveSegmentKeys.contains(key), !nonMediaSegmentKeys.contains(key),
              cacheableSegmentsByPlaylist.values.contains(where: { $0.contains(key) }) else { return }
        MediaPlaybackCache.shared.store(data, for: handle, at: offset)
    }

    /// A hit is usable only when the entire validated representation is covered. Probe by chunks because cache reads may
    /// stop at a sparse boundary, then stream from disk without holding a media segment whole in memory.
    private func serveCached(_ connection: NWConnection, handle: MediaPlaybackCache.Handle, length: Int64, mime: String, range: String?,
                             task: URLSessionDataTask) async -> Bool {
        guard length > 0, length <= Int64(Int.max), let prefix = MediaPlaybackCache.shared.data(for: handle, at: 0, count: min(1024, Int(length))),
              prefix.count == min(1024, Int(length)), Self.cacheableSegmentBytes(prefix) else { return false }
        let cache = MediaPlaybackCache.shared
        var checked: Int64 = 0
        while checked < length {
            if Task.isCancelled { task.cancel(); connection.cancel(); return true }
            let count = Int(min(Int64(MediaPlaybackCache.chunkSize), length - checked))
            guard let bytes = cache.data(for: handle, at: checked, count: count), !bytes.isEmpty else { return false }
            checked += Int64(bytes.count)
        }
        guard checked == length else { return false }
        task.cancel()
        let code = range == "0-" ? 206 : 200
        let extra = code == 206 ? "Content-Range: bytes 0-\(length - 1)/\(length)\r\n" : ""
        guard await write(connection, Self.header(code: code, length: Int(length), mime: mime, extra: extra)) else { connection.cancel(); return true }
        var offset: Int64 = 0
        while offset < length {
            if Task.isCancelled { connection.cancel(); return true }
            let count = Int(min(Int64(MediaPlaybackCache.chunkSize), length - offset))
            guard let bytes = cache.data(for: handle, at: offset, count: count), !bytes.isEmpty else { connection.cancel(); return true }
            guard await write(connection, bytes) else { connection.cancel(); return true }
            offset += Int64(bytes.count)
        }
        finish(connection)
        return true
    }

    /// Writes `header`, then `first` and the rest of the upstream body in 64 KB pieces, each after the last was taken,
    /// leaving out `skip` bytes and stopping after `limit`. A reader that went away stops the upstream transfer.
    private func pipe(_ connection: NWConnection, header: Data, first: Data, rest: URLSession.AsyncBytes.AsyncIterator?,
                      task: URLSessionDataTask, skip: Int, limit: Int?, head: Bool, host: String?,
                      cacheHandle: MediaPlaybackCache.Handle? = nil, cacheKey: String? = nil) async {
        guard await write(connection, header), !head else { task.cancel(); finish(connection); return }
        var skipping = skip, left = limit ?? Int.max
        func take(_ data: Data) -> Data {
            var part = data
            if skipping > 0 { let cut = min(skipping, part.count); part = part.dropFirst(cut); skipping -= cut }
            if part.count > left { part = part.prefix(left) }
            left -= part.count
            return Data(part)
        }
        let opening = take(first)
        guard await write(connection, opening) else { task.cancel(); connection.cancel(); return }
        var cacheOffset = Int64(opening.count)
        if let cacheHandle { storeSegment(opening, for: cacheHandle, key: cacheKey, at: 0) }
        if var rest, left > 0 {
            var chunk = Data()
            chunk.reserveCapacity(64 << 10)
            do {
                while left > 0, let byte = try await rest.next() {
                    chunk.append(byte)
                    if chunk.count == 64 << 10 {
                        stats.received(chunk.count, from: host)
                        let part = take(chunk)
                        chunk.removeAll(keepingCapacity: true)
                        guard await write(connection, part) else { task.cancel(); connection.cancel(); return }
                        if let cacheHandle, !part.isEmpty {
                            storeSegment(part, for: cacheHandle, key: cacheKey, at: cacheOffset)
                            cacheOffset += Int64(part.count)
                        }
                    }
                }
                stats.received(chunk.count, from: host)
                let part = take(chunk)
                guard await write(connection, part) else { task.cancel(); connection.cancel(); return }
                if let cacheHandle { storeSegment(part, for: cacheHandle, key: cacheKey, at: cacheOffset) }
            } catch {
                // The server dropped the segment midway: AVPlayer sees it end early and asks again.
                stats.failed(host, status: nil, message: error.localizedDescription, code: (error as? URLError)?.code.rawValue)
                task.cancel(); connection.cancel(); return
            }
        }
        task.cancel()
        finish(connection)
    }

    private func write(_ connection: NWConnection, _ data: Data) async -> Bool {
        guard !data.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in continuation.resume(returning: error == nil) })
        }
    }
    private func finish(_ connection: NWConnection) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// The playlist with every http(s) address in it pointing here, and the names it gave them.
    private func rewrite(_ text: String, origin: URL, playlist: String?) -> (text: String, names: Set<String>, master: Bool) {
        let master = text.contains("#EXT-X-STREAM-INF")
        let playlistLines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let finished = playlistLines.contains("#EXT-X-ENDLIST")
        let hasByteRange = playlistLines.contains {
            $0.hasPrefix("#EXT-X-BYTERANGE:") || ($0.hasPrefix("#") && HLSSanitizer.attribute("BYTERANGE", in: $0) != nil)
        }
        let subtitlePlaylist = playlist.map { subtitlePlaylistKeys.contains($0) } ?? false
        if cacheMedia, let playlist { cacheableSegmentsByPlaylist[playlist] = nil }
        // A script can regenerate every segment path on each reload. AVPlayer rejects a changed URL for the same
        // media sequence (-12312), while FFmpeg reads it. Use the playlist, discontinuity and sequence as identity;
        // keep fetching its newest upstream URL. Masters, finished playlists and remote CDNs keep URL identity.
        let sequenceTag = "#EXT-X-MEDIA-SEQUENCE:"
        let first = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(sequenceTag) }.flatMap { Int($0.dropFirst(sequenceTag.count).trimmingCharacters(in: .whitespaces)) }
        let numbered = first.map { $0 >= 0 } ?? false
        let window = numbered && Self.isLoopbackPlaylist(origin) ? LiveHLSRenewal.Window(text, origin: origin) : nil
        var sequence = window?.first ?? 0
        var names = Set<String>(), lines: [String] = [], cacheableSegments = Set<String>()
        var mediaURI = false
        // The segments in order with their lengths, for Buffer Ahead (`bufferAhead(after:)`).
        var order: [(name: String, seconds: Double)] = [], length = 0.0
        for line in text.components(separatedBy: "\n") {
            // A playlist with CRLF line ends (#6295) leaves a `\r` on each line: kept in an address, Foundation encodes it
            // as `%0D` and a signed address no longer matches its signature (403), so it goes with the spaces.
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { lines.append(line); continue }
            if value.hasPrefix("#EXTINF:") {
                length = Double(value.dropFirst(8).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) ?? 0
                mediaURI = length > 0
            }
            if !value.hasPrefix("#") {
                guard let url = Self.web(value, origin: origin) else { lines.append(line); continue }
                let identity: String?
                if let playlist, let segment = window?.segments[sequence] {
                    identity = "relay-\(playlist)-\(segment.discontinuity)-\(sequence)"
                } else { identity = nil }
                let address = register(url, kind: master ? .playlist : .segment, identity: identity)
                sequence += 1
                if !master {
                    order.append((address.lastPathComponent, length)); length = 0
                    if cacheMedia {
                        if !finished { liveSegmentKeys.insert(address.lastPathComponent) }
                        if hasByteRange || subtitlePlaylist || Self.isSubtitle(url) { nonMediaSegmentKeys.insert(address.lastPathComponent) }
                        else if finished && mediaURI { cacheableSegments.insert(address.lastPathComponent) }
                    }
                }
                mediaURI = false
                names.insert(address.lastPathComponent); lines.append(address.absoluteString); continue
            }
            guard let address = HLSSanitizer.attribute("URI", in: value), let url = Self.web(address, origin: origin) else { lines.append(line); continue }
            let subtitleRendition = value.hasPrefix("#EXT-X-MEDIA:") && HLSSanitizer.attribute("TYPE", in: value)?.uppercased() == "SUBTITLES"
            let kind: Kind = value.hasPrefix("#EXT-X-MEDIA:") || value.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") ? .playlist : .segment
            let local = register(url, kind: kind)
            if cacheMedia {
                nonMediaSegmentKeys.insert(local.lastPathComponent)
                if subtitleRendition { subtitlePlaylistKeys.insert(local.lastPathComponent) }
            }
            names.insert(local.lastPathComponent)
            lines.append(value.replacingOccurrences(of: "URI=\"\(address)\"", with: "URI=\"\(local.absoluteString)\""))
        }
        // Only a finished playlist (a film, an episode) of whole segments is read ahead: a live one has nothing ahead, and
        // byte ranges are parts of one file that AVPlayer asks for as it goes.
        if let playlist, !master {
            if cacheMedia && finished && !hasByteRange && !subtitlePlaylist { cacheableSegmentsByPlaylist[playlist] = cacheableSegments }
            if text.contains("#EXT-X-ENDLIST"), !text.contains("#EXT-X-BYTERANGE") { noteOrder(order, of: playlist) }
        }
        return (lines.joined(separator: "\n"), names, master)
    }

    /// Notes the names live media playlist `playlist` lists now. Those its window moved past, and no other playlist
    /// lists, are retired; past `retiredLimit` retired names, the oldest are forgotten (#3783). Playlists' own names
    /// are never forgotten.
    private func note(_ names: Set<String>, listedBy playlist: String, live: Bool) {
        guard live else { listed[playlist] = nil; return }
        let gone = (listed[playlist] ?? []).subtracting(names)
        listed[playlist] = names
        func stillListed(_ name: String) -> Bool { listed.values.contains { $0.contains(name) } }
        retired.append(contentsOf: gone.filter { !$0.hasSuffix(".m3u8") && !stillListed($0) }.sorted())
        guard retired.count > Self.retiredLimit else { return }
        let forgotten = Set(retired.prefix(retired.count - Self.retiredLimit)).filter { !stillListed($0) }
        retired.removeFirst(retired.count - Self.retiredLimit)
        guard !forgotten.isEmpty else { return }
        for name in forgotten {
            routes[name] = nil; prefetched[name] = nil
            liveSegmentKeys.remove(name); nonMediaSegmentKeys.remove(name); subtitlePlaylistKeys.remove(name)
        }
        keys = keys.filter { !forgotten.contains($0.value) }
    }
    /// How many addresses the proxy knows by name, for tests.
    var routeCount: Int { routes.count }

    /// An address of the playlist that this proxy fetches: http or https. A `data:` key or an `skd:` one stays as it is.
    private static func web(_ address: String, origin: URL) -> URL? {
        guard let url = URL(string: address, relativeTo: origin)?.absoluteURL, ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// The http(s) addresses a playlist names, and whether each is a playlist itself.
    static func addresses(in text: String, origin: URL) -> [(url: URL, playlist: Bool)] {
        let master = text.contains("#EXT-X-STREAM-INF")
        return text.components(separatedBy: "\n").compactMap { line -> (url: URL, playlist: Bool)? in
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { return nil }
            if !value.hasPrefix("#") { return web(value, origin: origin).map { ($0, master) } }
            guard let address = HLSSanitizer.attribute("URI", in: value), let url = web(address, origin: origin) else { return nil }
            return (url, value.hasPrefix("#EXT-X-MEDIA:") || value.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:"))
        }
    }

    private static let reasons = [200: "OK", 206: "Partial Content", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                                  495: "SSL Certificate Error", 502: "Bad Gateway", 504: "Gateway Timeout"]
    /// A response's head; with no length the body ends when the connection closes.
    static func header(code: Int, length: Int?, mime: String, extra: String = "") -> Data {
        Data(("HTTP/1.1 \(code) \(reasons[code] ?? "Response")\r\nContent-Type: \(mime)\r\n"
              + (length.map { "Content-Length: \($0)\r\n" } ?? "") + "\(extra)Connection: close\r\n\r\n").utf8)
    }
    private func send(_ connection: NWConnection, code: Int, data: Data, mime: String = "text/plain", extra: String = "", head: Bool = false) {
        var response = Self.header(code: code, length: data.count, mime: mime, extra: extra)
        if !head { response.append(data) }
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Notes a repair once per kind for this stream.
    private func repaired(_ kind: String, host: String?, detail: String?) {
        guard !repairs.contains(kind) else { return }
        repairs.append(kind)
        Diagnostics.shared.record(.info, "player", "hls proxy \(kind) host=\(host ?? "-")\(detail.map { " " + $0 } ?? "")")
    }

    // MARK: Policy

    /// Only binary media or recognizable packed-audio headers enter the byte cache. Text, playlists and image wrappers bypass it.
    static func cacheableSegmentBytes(_ data: Data) -> Bool {
        guard MediaPayload.imagePrefixLimit(data) == nil, !startsPlaylist(data) else { return false }
        if binary(data) != nil { return true }
        let bytes = [UInt8](data.prefix(3))
        return bytes.starts(with: [0x49, 0x44, 0x33]) || bytes.starts(with: [0x0B, 0x77])
            || (bytes.count >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0)
    }

    /// What a body that should be text is, when its first bytes are a stream instead: nil for text.
    static func binary(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(1024))
        if PlaybackRescue.transportStream(bytes) { return "mpeg-ts" }
        if bytes.starts(with: Array("FLV".utf8)) { return "flv" }
        if bytes.count >= 8, Array(bytes[4..<8]) == Array("ftyp".utf8) { return "mp4" }
        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "matroska" }
        return bytes.contains(0) ? "binary" : nil
    }
    /// Whether a body starts as a playlist does (after a byte-order mark).
    static func startsPlaylist(_ data: Data) -> Bool {
        let bom = Data([0xEF, 0xBB, 0xBF])
        return (data.starts(with: bom) ? data.dropFirst(3) : data[...]).starts(with: Data("#EXTM3U".utf8))
    }

    /// Failures of an HLS stream played directly that a second try through the proxy can get past: a first playlist
    /// that didn't come in 20 s (-12884), one AVPlayer can't read (-1002, -12642, -12645, -16170, -12646, -15517,
    /// -15519), a master playlist too slow before its long download timer (-16839), or an HTTP 400 for an address
    /// AVPlayer sent with a space or a Chinese character in it (-16845).
    public static func recovers(_ error: Error?, onDemandPlaylist: Bool = false) -> Bool {
        let codes: Set<Int> = [-12884, -1002, -12642, -12645, -16170, -12646, -15517, -15519, -16839]
        var current = error as NSError?
        while let error = current {
            if ["CoreMediaErrorDomain", NSOSStatusErrorDomain].contains(error.domain), codes.contains(error.code) { return true }
            // On a tvOS VOD startup failure (-12718), try fetching the playlist and resolving its
            // redirects and segment addresses through the proxy before AVPlayer opens it again.
            if onDemandPlaylist, error.domain == "CoreMediaErrorDomain", error.code == -12718 { return true }
            if error.domain == "CoreMediaErrorDomain", error.code == -16845, error.localizedDescription.contains("HTTP 400") { return true }
            if error.domain == NSURLErrorDomain, error.code == NSURLErrorUnsupportedURL { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    public static func playlistTimedOut(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if ["CoreMediaErrorDomain", NSOSStatusErrorDomain].contains(error.domain), [-12884, -16839].contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// A server that answered 502, 503 or 504 (CoreMedia -16848, -16849, -16850): behind a plugin's loopback
    /// address, the plugin's own fetch failed, which may work the next time.
    public static func gatewayFailure(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if error.domain == "CoreMediaErrorDomain", [-16848, -16849, -16850].contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// A connection that dropped, timed out or couldn't be made, which may work the next time.
    static func transient(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost, .badServerResponse].contains(error.code)
    }
    /// An answer from a busy or briefly broken server.
    static func transient(status: Int) -> Bool { [408, 500, 502, 503, 504].contains(status) }
    /// A certificate or TLS failure: `URLError` -1200 (secure connection failed) through -1206.
    public static func certificate(_ code: Int?) -> Bool { code.map { (-1206 ... -1200).contains($0) } ?? false }
    /// What AVPlayer is told when the server couldn't be reached: it waited too long (504), the certificate was refused
    /// (495, so the player can tell it from a dead server: AVPlayer reports CoreMedia -16845 "HTTP 495", and
    /// `stats.snapshot.code` holds the `URLError` code), or it got nothing (502).
    static func gatewayStatus(for error: Error) -> Int {
        guard let error = error as? URLError else { return 502 }
        if error.code == .timedOut { return 504 }
        return certificate(error.code.rawValue) ? 495 : 502
    }
    /// The start's time budget ran out, in the words the system uses for a request that timed out.
    static let timedOut = URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "The request timed out."])
    static func seconds(_ duration: Duration) -> TimeInterval {
        max(1, Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }
}

// MARK: Buffer Ahead

/// Settings › Playback › Buffer Ahead (`BufferAhead`) for HLS: as AVPlayer asks for a segment of a finished playlist (a
/// film, an episode), the segments after it, up to the chosen minutes, are downloaded to files on disk two at a time,
/// and AVPlayer is served those files when it gets there. A skip forward within that stretch, or back within a quarter
/// of it, plays at once, and a slow server has minutes of slack, while memory holds what it did: AVPlayer's own buffer
/// is unchanged, and the copies go straight to disk (`URLSession.download`). The files go when the proxy stops.
extension HLSProxy {
    /// Segments downloaded ahead at once, besides what AVPlayer asks for itself.
    static let bufferConnections = 2
    /// A "segment" bigger than this is a whole file, not worth a copy.
    static let largestBufferedSegment: Int64 = 96 << 20

    struct BufferedSegment: Sendable {
        var file: URL
        /// Bytes served: the file's, less `skip`.
        var size: Int64
        /// A picture some hosts put before the packets (`MediaPayload`), left out as `relay` leaves it out.
        var skip: Int
        var mime: String
    }

    /// A finished media playlist's segments in order, as AVPlayer was given them.
    func noteOrder(_ order: [(name: String, seconds: Double)], of playlist: String) {
        guard !order.isEmpty else { return }
        segmentOrder[playlist] = order
        for (position, entry) in order.enumerated() { segmentPlace[entry.name] = (playlist, position) }
    }

    /// Segment `key` from its copy on disk, when it has one or one is on its way; false to relay it as before. Only a
    /// request for the whole segment: a byte range goes to the server.
    func serveBuffered(_ connection: NWConnection, key: String, range: String?, head: Bool) async -> Bool {
        guard range == nil || range == "0-" else { return false }
        if buffered[key] == nil, let pending = buffering[key] { await pending.task.value }
        guard let copy = buffered[key], let handle = try? FileHandle(forReadingFrom: copy.file) else { return false }
        defer { try? handle.close() }
        let header = Self.header(code: 200, length: Int(copy.size), mime: copy.mime)
        guard await write(connection, header), !head else { finish(connection); return true }
        do {
            try handle.seek(toOffset: UInt64(copy.skip))
            // A piece at a time: a 4K segment is never all in memory.
            while let data = try handle.read(upToCount: 256 << 10), !data.isEmpty {
                guard await write(connection, data) else { connection.cancel(); return true }
            }
        } catch { connection.cancel(); return true }
        finish(connection)
        return true
    }

    /// AVPlayer got segment `key`: the segments after it, up to Buffer Ahead's minutes, are downloaded to disk; copies
    /// outside that stretch and a quarter of it behind are deleted. Nothing on Automatic, for a live playlist, or
    /// without room on the disk.
    func bufferAhead(after key: String) {
        let seconds = bufferSeconds ?? BufferAhead.seconds
        guard seconds > 0, let place = segmentPlace[key], let order = segmentOrder[place.playlist] else { return }
        lastSegment = key
        if bufferFolder == nil {
            // Room for the stretch at up to 4 MB/s (32 Mb/s), within the cap the buffers share.
            bufferRoom = BufferAheadDisk.shared.reserve(Int64(seconds * 1.25) * (4 << 20))
            guard bufferRoom >= 16 << 20 else { BufferAheadDisk.shared.release(bufferRoom); bufferRoom = 0; return }
            bufferFolder = BufferAheadDisk.shared.newFolder()
            Diagnostics.shared.record(.info, "player", "hls buffer ahead minutes=\(Int(seconds / 60)) room=\(bufferRoom >> 20)MB")
        }
        var wanted: [String] = [], ahead = 0.0, next = place.position + 1
        while next < order.count, ahead < seconds { wanted.append(order[next].name); ahead += max(order[next].seconds, 1); next += 1 }
        var kept = Set(wanted), behind = 0.0, back = place.position
        while back >= 0, behind <= seconds / 4 { kept.insert(order[back].name); behind += max(order[back].seconds, 1); back -= 1 }
        for (name, pending) in buffering where !kept.contains(name) { pending.task.cancel(); buffering[name] = nil }
        for (name, copy) in buffered where !kept.contains(name) { dropBuffered(name, copy) }
        guard let folder = bufferFolder else { return }
        for name in wanted where buffered[name] == nil && buffering[name] == nil && !bufferFailed.contains(name) {
            guard buffering.count < Self.bufferConnections, bufferUsed < bufferRoom, let url = routes[name] else { break }
            let id = UUID()
            buffering[name] = (id, Task { await self.fetchAhead(name, url: url, into: folder, id: id) })
        }
    }

    private func dropBuffered(_ name: String, _ copy: BufferedSegment) {
        try? FileManager.default.removeItem(at: copy.file)
        bufferUsed -= copy.size + Int64(copy.skip)
        buffered[name] = nil
    }

    /// One segment, downloaded straight to a file, then looked at as `relay` looks at a segment's first bytes.
    private func fetchAhead(_ name: String, url: URL, into folder: URL, id: UUID) async {
        defer {
            if buffering[name]?.id == id {
                buffering[name] = nil
                if buffered[name] == nil && !Task.isCancelled { bufferFailed.insert(name) }
            }
            // The next one, while the player is still on this playlist.
            if !Task.isCancelled, let last = lastSegment { bufferAhead(after: last) }
        }
        var request = URLRequest(url: HostRedirects.shared.rewrite(url), timeoutInterval: 20)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let limit = min(Self.largestBufferedSegment, bufferRoom - bufferUsed)
        let progress = BufferedSegmentProgress(stats: stats, host: url.host(), limit: limit)
        guard limit > 0, let result = try? await URLSession.shared.download(for: request, delegate: progress) else { return }
        let (temporary, reply) = result
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard !Task.isCancelled, bufferFolder == folder, let response = reply as? HTTPURLResponse, response.statusCode == 200 else { return }
        let size = ((try? FileManager.default.attributesOfItem(atPath: temporary.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= limit else { return }
        if progress.reported == 0 { stats.received(Int(size), from: url.host()) }
        let head = (try? FileHandle(forReadingFrom: temporary)).flatMap { handle -> Data? in
            defer { try? handle.close() }
            return try? handle.read(upToCount: Self.headLimit)
        } ?? Data()
        // A playlist where a segment should be: AVPlayer gets it through `relay`, which knows what to do with it.
        if Self.binary(Data(head.prefix(1024))) == nil, Self.startsPlaylist(head) || response.mimeType?.lowercased().contains("mpegurl") == true { return }
        let window = MediaPayload.imagePrefixLimit(Data(head.prefix(12))) != nil ? head : Data(head.prefix(1024))
        let skip = window.count - MediaPayload.transportStream(window).count
        if skip > 0 { repaired("image-header", host: url.host(), detail: "bytes=\(skip)") }
        let file = folder.appending(path: UUID().uuidString)
        guard (try? FileManager.default.moveItem(at: temporary, to: file)) != nil else { return }
        buffered[name] = BufferedSegment(file: file, size: size - Int64(skip), skip: skip,
                                         mime: skip > 0 ? "video/mp2t" : response.mimeType ?? "application/octet-stream")
        bufferUsed += size
    }

    /// Deletes every copy and gives the room back (`stop`).
    func closeBuffer() {
        for pending in buffering.values { pending.task.cancel() }
        buffering.removeAll(); buffered.removeAll(); bufferFailed.removeAll(); segmentOrder.removeAll(); segmentPlace.removeAll(); lastSegment = nil
        if let folder = bufferFolder { try? FileManager.default.removeItem(at: folder) }
        bufferFolder = nil
        BufferAheadDisk.shared.release(bufferRoom)
        bufferRoom = 0; bufferUsed = 0
    }

    /// For tests: how many segments are on disk.
    var bufferedCount: Int { buffered.count }
}

/// A segment's download as it arrives: the bytes count toward the player's speed readout, and one past `limit` (a whole
/// film named as a segment, or no room left) stops it.
final class BufferedSegmentProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let stats: HLSProxy.Stats
    private let host: String?
    private let limit: Int64
    private let lock = NSLock()
    private var written: Int64 = 0
    init(stats: HLSProxy.Stats, host: String?, limit: Int64) { self.stats = stats; self.host = host; self.limit = limit }
    var reported: Int64 { lock.withLock { written } }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.withLock { written = totalBytesWritten }
        stats.received(Int(bytesWritten), from: host)
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
