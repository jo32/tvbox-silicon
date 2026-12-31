import CryptoKit
import Foundation

extension URLSession {
    /// A session that keeps nothing on disk, for the clients that each built the same ephemeral
    /// configuration inline. Only the properties a caller names are set, so a session made here
    /// is configured exactly as the inline one it replaces; a caller with a delegate keeps the
    /// delegate form (and its nil queue), the rest the plain one.
    static func ephemeral(requestTimeout: TimeInterval? = nil, resourceTimeout: TimeInterval? = nil,
                          setsCookies: Bool? = nil, delegate: (any URLSessionDelegate)? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        if let requestTimeout { configuration.timeoutIntervalForRequest = requestTimeout }
        if let resourceTimeout { configuration.timeoutIntervalForResource = resourceTimeout }
        if let setsCookies { configuration.httpShouldSetCookies = setsCookies }
        guard let delegate else { return URLSession(configuration: configuration) }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}

public struct HTTPClient: Sendable {
    public static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"
    // Subscription hosts often send a landing page to browser user agents.
    public static let subscriptionUserAgent = "okhttp/3.12.13"
    public let session: URLSession
    let mirrors: GitHubMirrors
    public init(session: URLSession = .shared) { self.init(session: session, mirrors: .shared) }
    init(session: URLSession, mirrors: GitHubMirrors) { self.session = session; self.mirrors = mirrors }
    /// Most downloads stop at 20 MB; a subscription address can also be a book source list, and complete Legado lists
    /// run past 20 MB (one with 3907 sources is 21 MB).
    public static let subscriptionLimit = 64_000_000
    /// `fresh` asks the server again instead of taking a copy from this device's HTTP cache, and asks any
    /// shared cache in between to revalidate its copy too (#10650): ignoring the local cache alone still
    /// lets a CDN in front of a source list or script answer with the copy it took days ago, so a refresh
    /// shows the old version until the address itself changes. `limit` is the most bytes accepted.
    /// `request`'s answer, read no further than `limit` bytes: for the app layer's own requests (a cast probe, a
    /// cover, an upload's answer), which `get` cannot carry because they are not plain GETs of an address. The
    /// request goes as built — no mirror, no added headers, no status check — and an answer past the limit throws
    /// `URLError(.dataLengthExceedsMaximum)` while it is read.
    public func data(for request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
        try await BoundedHTTPData.load(request, session: session, maximumBytes: limit)
    }
    public func get(_ url: URL, headers: [String: String] = [:], fresh: Bool = false, limit: Int = 20_000_000) async throws -> (Data, URL) {
        if let data = try Self.inlineData(url, limit: limit) { return (data, url) }
        if let data = try ImportedFiles.data(at: url) { return (data, url) }
        return try await mirrors.fetch(url, timeout: 25, fresh: fresh) { [session] address, timeout in
            // The subscription's `hosts` redirects apply to the address actually fetched, mirror
            // or origin; a mirror's address still isn't the file's origin (below).
            let mirrored = address != url
            let address = HostRedirects.shared.rewrite(address)
            var request = URLRequest(url: address, timeoutInterval: timeout)
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            if fresh { Self.revalidate(&request) }
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            ServerPass.signIfOurs(&request)
            let data: Data, response: URLResponse
            do {
                // The status before the size: a refused request with a large error page reports the refusal.
                (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: limit) { response in
                    guard let http = response as? HTTPURLResponse else { throw TVError.invalidConfiguration }
                    guard (200..<300).contains(http.statusCode) else { throw TVError.http(http.statusCode) }
                }
            } catch let error as URLError where error.code == .dataLengthExceedsMaximum {
                throw TVError.unsupported(limit == 20_000_000 ? L10n.text("The playlist exceeds 20 MB. Use a smaller subscription.")
                                          : L10n.text("The file is larger than %lld MB.", limit / 1_000_000))
            }
            // A mirror's address isn't the file's origin: relative paths resolve against the original.
            return (data, mirrored ? url : response.url ?? url)
        }
    }
    /// A large file streamed to `destination` in chunks, hashed as it lands, so it is never held
    /// whole in memory: a comic file added by address runs to hundreds of megabytes. The caller
    /// owns the file afterwards, and removes it when the download or what follows fails. Returns
    /// its size, its SHA-256 and where the address landed, after any redirect.
    public func download(_ url: URL, to destination: URL, fresh: Bool = false,
                         limit: Int) async throws -> (bytes: Int64, sha256: String, landed: URL) {
        // An inline or imported file is already whole; it is written out as it came.
        if let data = try Self.inlineData(url, limit: limit) ?? ImportedFiles.data(at: url) {
            guard data.count <= limit else {
                throw TVError.unsupported(L10n.text("The file is larger than %lld MB.", limit / 1_000_000))
            }
            try data.write(to: destination, options: .atomic)
            return (Int64(data.count), PluginChecksum.sha256(data), url)
        }
        return try await mirrors.fetch(url, timeout: 600, fresh: fresh) { [session] address, timeout in
            let mirrored = address != url
            let address = HostRedirects.shared.rewrite(address)
            var request = URLRequest(url: address, timeoutInterval: timeout)
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            if fresh { Self.revalidate(&request) }
            ServerPass.signIfOurs(&request)
            do {
                let landed = try await Self.stream(request, session: session, to: destination, limit: limit)
                return (landed.bytes, landed.sha256, mirrored ? url : landed.url)
            } catch let error as URLError where error.code == .dataLengthExceedsMaximum {
                throw TVError.unsupported(L10n.text("The file is larger than %lld MB.", limit / 1_000_000))
            }
        }
    }

    /// A fresh request: past this device's cache, and asking shared caches to revalidate before
    /// answering from theirs. `Pragma` says the same to caches that predate `Cache-Control`.
    private static func revalidate(_ request: inout URLRequest) {
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
    }

    /// One response written to `destination` chunk by chunk, never past `limit` bytes.
    private static func stream(_ request: URLRequest, session: URLSession, to destination: URL,
                               limit: Int) async throws -> (bytes: Int64, sha256: String, url: URL) {
        try Task.checkCancellation()
        let (bytes, response) = try await session.httpBytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw TVError.invalidConfiguration }
        guard (200..<300).contains(http.statusCode) else { throw TVError.http(http.statusCode) }
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        // A mirror's second attempt starts the file again, not after the first attempt's part.
        try? FileManager.default.removeItem(at: destination)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        do {
            let written = try await withTaskCancellationHandler {
                var hash = SHA256(), total: Int64 = 0, buffer = [UInt8]()
                buffer.reserveCapacity(BoundedHTTPData.chunk)
                func flush() throws {
                    guard !buffer.isEmpty else { return }
                    guard total + Int64(buffer.count) <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                    hash.update(data: Data(buffer))
                    try handle.write(contentsOf: Data(buffer))
                    total += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                }
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count == BoundedHTTPData.chunk { try flush() }
                }
                try flush()
                try Task.checkCancellation()
                return (total, hash.finalize().map { String(format: "%02x", $0) }.joined())
            } onCancel: { bytes.task.cancel() }
            try handle.close()
            return (written.0, written.1, response.url ?? request.url!)
        } catch {
            try? handle.close()
            throw error
        }
    }

    /// What a `data:` address (RFC 2397) holds, base64 or percent-encoded, without asking URLSession, which refuses
    /// the scheme (#4449). Nil for any other address.
    static func inlineData(_ url: URL, limit: Int) throws -> Data? {
        guard url.scheme?.lowercased() == "data" else { return nil }
        let text = url.absoluteString
        guard let comma = text.firstIndex(of: ","), text.utf8.count <= limit * 3 else { throw TVError.invalidURL }
        let header = text[text.index(text.startIndex, offsetBy: 5)..<comma].lowercased()
        guard var data = percentDecoded(text[text.index(after: comma)...]) else { throw TVError.invalidURL }
        if header.hasSuffix(";base64") {
            guard let decoded = Data(base64Encoded: data, options: .ignoreUnknownCharacters) else { throw TVError.invalidURL }
            data = decoded
        }
        guard data.count <= limit else { throw TVError.unsupported(L10n.text("The file is larger than %lld MB.", limit / 1_000_000)) }
        return data
    }

    private static func percentDecoded(_ text: Substring) -> Data? {
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
            default: nil
            }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        var input = text.utf8.makeIterator()
        while let byte = input.next() {
            guard byte == UInt8(ascii: "%") else { bytes.append(byte); continue }
            guard let high = input.next().flatMap(hex), let low = input.next().flatMap(hex) else { return nil }
            bytes.append(high << 4 | low)
        }
        return Data(bytes)
    }

    public func subscription(_ url: URL) async throws -> Subscription {
        if let channel = TelegramSource.channel(url) { return TelegramSource.subscription(channel, origin: url) }
        // As in `subscriptionImport`: a Telegram address that names no public channel has no
        // public preview, so refuse it plainly instead of fetching its landing page.
        if TelegramSource.isTelegramHost(url) {
            throw TVError.unsupported(L10n.text("Only public Telegram channels can be added. Invite links and private channels have no public preview."))
        }
        let (data, finalURL) = try await get(url, headers: ["User-Agent": Self.subscriptionUserAgent])
        if let bundle = CatPawOpen.bundle(data, at: finalURL) { return try await CatPawOpen.subscription(bundle: bundle, origin: finalURL, http: self) }
        return try await Subscription.parse(data, origin: finalURL).sniffingScripts(http: self)
    }
    public func channels(_ source: LiveSource) async throws -> [Channel] { try await playlist(source).channels }
    /// A live source's channels, and the XMLTV guide its M3U header names, if any (#802).
    public func playlist(_ source: LiveSource) async throws -> (channels: [Channel], guide: String?) {
        if let platform = source.platform {
            var channels = try await LiveCatalog.channels(platform)
            for index in channels.indices { channels[index].sourceID = source.id }
            return (channels, nil)
        }
        let (data, finalURL) = try await playlistData(source)
        let text = Playlist.text(data)
        // Every guide the header names, in order (#3810): the next one answers when one is down.
        let guides = Playlist.guideAddress(in: text).map { GuideAddress.pieces($0).compactMap { try? WebAddress.resolve($0, relativeTo: finalURL).absoluteString } }
        let guide = guides.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") }
        var channels = try Playlist.parse(text, origin: finalURL, headers: Self.playlistHeaders(source))
        for index in channels.indices { channels[index].sourceID = source.id }
        return (channels, guide)
    }

    /// The headers a playlist is fetched and its channels play with: the source's own, and any written
    /// after its address (`url|User-Agent=…`, #10729) that the source itself doesn't name. A bare playlist
    /// added with that suffix already carries them in `headers`; one a subscription lists with the suffix
    /// in its address carried them nowhere, so its fetch went out with the browser agent and was refused.
    static func playlistHeaders(_ source: LiveSource) -> [String: String] {
        Subscription.headerSuffix(source.url).headers.merging(source.headers) { $1 }
    }

    /// A live source's playlist, also one that Android TVBox players serve from their own local server
    /// (`LoopbackPlaylist`), and where its relative addresses resolve: the address it came from, never the
    /// Android server's 127.0.0.1:9978. A list given inline or answered by a plugin has none (nil).
    func playlistData(_ source: LiveSource) async throws -> (Data, URL?) {
        // The address without its header suffix: the suffix is headers, not part of where the list lives.
        let address = Subscription.headerSuffix(source.url).url
        // As in `subscription`: a playlist host may answer a browser agent with a landing page
        // (#10750), so the subscription agent is the default unless the source names its own.
        var headers = Self.playlistHeaders(source)
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            headers["User-Agent"] = Self.subscriptionUserAgent
        }
        switch LoopbackPlaylist.route(address) {
        case nil: return try await get(address, headers: headers)
        case .playlist(let url)?: return try await get(url, headers: headers)
        case .text(let text)?: return (Data(text.utf8), nil)
        case .deviceFile?: throw LoopbackPlaylist.deviceFileError
        case .spider(let query)?:
            guard let spider = source.spider else { throw LoopbackPlaylist.needsPlugin }
            let answer = try await CatalogClient(site: spider.site, origin: spider.origin, http: self, jarURL: spider.archive).spiderProxy(query)
            if let location = answer.location, (300..<400).contains(answer.status) || answer.body.isEmpty {
                return try await get(location, headers: headers)
            }
            guard (200..<300).contains(answer.status) else { throw TVError.http(answer.status) }
            return (answer.body, nil)
        }
    }
}
