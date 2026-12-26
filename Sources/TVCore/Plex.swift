import Foundation

/// Plex media servers in Cloud Files. Plex keeps its accounts at plex.tv, so the server itself has
/// no sign-in that exchanges a user name and password for a token, the way Emby and Jellyfin do: a
/// server is added with the access token (`X-Plex-Token`) its owner already has, kept in the
/// server's password field, beside the other servers' passwords. Its film and series libraries
/// browse as folders — a series' seasons, a season's episodes — and a file plays as the server
/// stores it, from its media part's own address, through `CloudStreams`, with the server's posters
/// beside the names. Music and photo libraries aren't listed, and nothing is transcoded: the
/// original file plays, or doesn't.
public actor Plex {
    public static let shared = Plex()
    private let session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            return URLSession(configuration: configuration)
        }()
    }

    /// The Plex server at `url`, or nil when nothing there answers like one. The address may be the
    /// one the web app opens at (`http://nas:32400/web/index.html#!/home`), or have the path a
    /// reverse proxy serves the server under. `/identity` is the one answer every Plex server gives
    /// without a token, and it names the server, not the account.
    public static func probe(_ url: URL, session: URLSession = .shared) async -> AListServer? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = url.host(),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
        var segments = parts.path.split(separator: "/").map(String.init)
        if let web = segments.firstIndex(where: { $0.lowercased() == "web" }) { segments.removeSubrange(web...) }
        parts.path = segments.map { "/" + $0 }.joined()
        parts.query = nil; parts.fragment = nil; parts.user = nil; parts.password = nil
        guard let base = parts.string, let endpoint = URL(string: base + "/identity") else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: request),
              let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let container = answer["MediaContainer"] as? [String: Any],
              container["machineIdentifier"] is String else { return nil }
        return AListServer(name: host, address: base, kind: .plex)
    }

    /// Checks a server before it is saved: the token it was given lists its libraries.
    public func check(_ server: AListServer) async throws {
        guard !server.password.isEmpty else { throw CloudFilesError.signInRequired(server.name) }
        _ = try await list(server, id: server.root)
    }

    /// The root ("/") lists the server's film and series libraries. A library lists its films or
    /// series whole; any other folder is an item whose children list: a series' seasons, a season's
    /// episodes.
    func list(_ server: AListServer, id: String) async throws -> [CloudFile] {
        if id == "/" || id.isEmpty { return try await sections(server) }
        if let key = Self.sectionKey(id) { return try await all(server, section: key).files }
        return try await children(server, id: id)
    }

    /// One page of a folder, for its page as a source: a library's titles `size` at a time, so a
    /// library of thousands opens at once rather than after one answer listing them all, which a
    /// slow server didn't give within the time allowed (the same reason Emby pages, #1208). Other
    /// folders list whole, on their first page.
    func page(_ server: AListServer, id: String, page: Int, size: Int) async throws -> (files: [CloudFile], pages: Int) {
        guard let key = Self.sectionKey(id) else { return (page == 1 ? try await list(server, id: id) : [], 1) }
        let found = try await all(server, section: key, start: (page - 1) * size, limit: size)
        return (found.files, max(1, (found.total + size - 1) / size))
    }

    /// The server's libraries, as folders. Only film and series libraries are folders here: a music
    /// or photo library holds nothing Cloud Files plays.
    private func sections(_ server: AListServer) async throws -> [CloudFile] {
        let container = try await call(server, "/library/sections")
        return (container["Directory"] as? [[String: Any]] ?? []).compactMap { section in
            let key = (section["key"] as? String) ?? (section["key"] as? NSNumber).map { String($0.intValue) }
            guard let key, !key.isEmpty, ["movie", "show"].contains((section["type"] as? String ?? "").lowercased()),
                  let title = (section["title"] as? String)?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return nil }
            return CloudFile(id: "section:" + key, name: title, isFolder: true)
        }
    }

    /// The items a library holds, flat, as Plex's own apps list them: its films, or its series.
    private func all(_ server: AListServer, section: String, start: Int? = nil, limit: Int? = nil) async throws -> (files: [CloudFile], total: Int) {
        let container = try await call(server, "/library/sections/\(section)/all", start: start, size: limit)
        let items = container["Metadata"] as? [[String: Any]] ?? []
        return (items.compactMap { Self.file($0, server: server) }, (container["totalSize"] as? NSNumber)?.intValue ?? items.count)
    }

    /// An item's children: a series' seasons, a season's episodes.
    private func children(_ server: AListServer, id: String) async throws -> [CloudFile] {
        let container = try await call(server, "/library/metadata/\(id)/children")
        let items = container["Metadata"] as? [[String: Any]] ?? []
        return items.compactMap { Self.file($0, server: server) }
    }

    /// Films, series and episodes in the server's libraries whose names hold `term`. A search is
    /// answered across the server's hubs in one list, so later pages are empty, as fnOS's is.
    func search(_ server: AListServer, _ term: String, page: Int, size: Int) async throws -> (files: [CloudFile], total: Int) {
        guard page == 1 else { return ([], 0) }
        let container = try await call(server, "/hubs/search", query: ["query": term])
        var seen: Set<String> = [], files: [CloudFile] = []
        for hub in container["Hub"] as? [[String: Any]] ?? [] {
            for item in hub["Metadata"] as? [[String: Any]] ?? [] {
                // One title can sit in several hubs (its library's, the server's); it lists once.
                guard let file = Self.file(item, server: server), seen.insert(file.id).inserted else { continue }
                files.append(file)
            }
        }
        return (files, files.count)
    }

    /// An item as a file: series, seasons and collections by their name, as folders; films and
    /// episodes by a name ending in the extension of the file the server keeps, which says how it
    /// plays. Episodes lead with their number so the season lists in order, and films add their year.
    static func file(_ item: [String: Any], server: AListServer) -> CloudFile? {
        guard let id = item["ratingKey"] as? String, let type = (item["type"] as? String)?.lowercased(),
              var name = (item["title"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        let media = (item["Media"] as? [[String: Any]])?.first
        let part = (media?["Part"] as? [[String: Any]])?.first
        switch type {
        case "show", "season", "collection":
            // A series or season is watched once every episode in it is.
            let leaves = (item["leafCount"] as? NSNumber)?.intValue ?? 0, viewed = (item["viewedLeafCount"] as? NSNumber)?.intValue ?? 0
            return CloudFile(id: id, name: name, isFolder: true, artwork: artwork(item, server: server),
                             watched: leaves > 0 && viewed >= leaves ? true : nil)
        case "movie", "episode":
            if type == "episode", let number = (item["index"] as? NSNumber)?.intValue { name = "\(number). \(name)" }
            if type == "movie", let year = (item["year"] as? NSNumber)?.intValue, !name.contains(String(year)) { name += " (\(year))" }
            // A listing that doesn't show the file still plays: the player reads the container from
            // its first bytes, as for Emby, so the name falls back to the common one.
            let ext = Self.type(path: part?["file"] as? String, container: media?["container"] as? String) ?? "mp4"
            // The title history keeps: a film's own name, an episode's its series'.
            let title = type == "episode"
                ? (item["grandparentTitle"] as? String)?.trimmingCharacters(in: .whitespaces)
                : (item["title"] as? String)?.trimmingCharacters(in: .whitespaces)
            return CloudFile(id: id, name: name + "." + ext, isFolder: false,
                             size: (part?["size"] as? NSNumber)?.int64Value ?? 0,
                             artwork: artwork(item, server: server), title: title,
                             watched: ((item["viewCount"] as? NSNumber)?.intValue ?? 0) > 0 ? true : nil)
        default: return nil  // Music, photos and clips aren't files here.
        }
    }

    // MARK: Watch progress

    /// Where the account is in an item, as Plex keeps it: `viewOffset` (ms) while part-watched, `viewCount` once
    /// watched, and when it was last played (`lastViewedAt`, seconds since 1970).
    func state(_ server: AListServer, id: String) async throws -> MediaServerState {
        let container = try await call(server, "/library/metadata/\(id)")
        return Self.state((container["Metadata"] as? [[String: Any]])?.first ?? [:])
    }

    static func state(_ item: [String: Any]) -> MediaServerState {
        let offset = (item["viewOffset"] as? NSNumber)?.doubleValue ?? 0
        let duration = (item["duration"] as? NSNumber)?.doubleValue
        let viewed = (item["lastViewedAt"] as? NSNumber)?.doubleValue
        return MediaServerState(position: offset / 1000, duration: duration.map { $0 / 1000 },
                                watched: ((item["viewCount"] as? NSNumber)?.intValue ?? 0) > 0 && offset <= 0,
                                updatedAt: viewed.map { Date(timeIntervalSince1970: $0) })
    }

    /// Tells the server where playback is (`/:/timeline`, which keeps the position and shows the app under Now
    /// Playing), and past 90% marks the item watched (`/:/scrobble`).
    func report(_ server: AListServer, id: String, _ report: MediaServerReport) async throws {
        for (path, query) in Self.requests(id: id, report) {
            guard var parts = URLComponents(string: server.address + path) else { throw TVError.invalidURL }
            parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
            guard let url = parts.url else { throw TVError.invalidURL }
            var request = URLRequest(url: url)
            Self.headers(server).forEach { request.setValue($1, forHTTPHeaderField: $0) }
            let (_, response) = try await ServerAddresses.data(for: request, of: server, session: session)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Diagnostics.shared.record(.debug, "files", "plex \(path) \(report.event.rawValue) status=\(status)")
            guard (200..<300).contains(status) else { throw TVError.http(status) }
        }
    }

    /// The requests a report makes, in order: the timeline, then the scrobble when it marks the item watched.
    static func requests(id: String, _ report: MediaServerReport) -> [(String, [(String, String)])] {
        let state = switch report.event { case .pause: "paused"; case .stop: "stopped"; default: "playing" }
        var requests: [(String, [(String, String)])] = [("/:/timeline", [
            ("ratingKey", id), ("key", "/library/metadata/\(id)"), ("state", state),
            ("time", String(Int((report.position * 1000).rounded()))), ("duration", String(Int((report.duration * 1000).rounded()))),
        ])]
        if report.watched {
            requests.append(("/:/scrobble", [("identifier", "com.plexapp.plugins.library"), ("key", id)]))
        }
        return requests
    }

    /// The extension of the file the server keeps, else one for the container it names (Plex names
    /// an MP4's as FFmpeg does, "mov,mp4,m4a,3gp,3g2,mj2").
    static func type(path: String?, container: String?) -> String? {
        var file = path ?? ""
        if let address = URLComponents(string: file), address.host != nil { file = address.path }
        let type = (file as NSString).pathExtension.lowercased()
        if !type.isEmpty, type.count <= 5 { return type }
        let names = (container ?? "").lowercased().split(separator: ",").map(String.init)
        if names.contains("mp4") { return "mp4" }
        guard let first = names.first else { return nil }
        return ["matroska": "mkv", "mpegts": "ts", "mpeg": "mpg"][first] ?? first
    }

    /// The item's poster, at the server, without the token: the poster loader sends it as a header
    /// (`MediaServerArtwork`), so playback history, sync and backups never keep it.
    static func artwork(_ item: [String: Any], server: AListServer) -> URL? {
        guard let thumb = item["thumb"] as? String, !thumb.isEmpty else { return nil }
        return URL(string: server.address + thumb)
    }

    /// A library folder's id is `section:` and its key; an item is named by its bare rating key, so
    /// the mark is what tells a library from an item.
    static func sectionKey(_ id: String) -> String? {
        guard id.hasPrefix("section:") else { return nil }
        let key = String(id.dropFirst("section:".count))
        return key.isEmpty ? nil : key
    }

    func stream(_ server: AListServer, id: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let source = try await source(server, id: id, name: name)
        // A playlist, or a file whose size the server doesn't tell, or one whose server doesn't
        // answer byte ranges, plays from its address directly with the token in it: AVPlayer can't
        // send headers, and CloudStreams needs 206 responses to serve ranges.
        if (name as NSString).pathExtension.lowercased() == "m3u8" || source.length <= 0 { return Self.direct(source, server: server) }
        let ranged = await SubtitleFileHash.range(source.url, headers: source.headers, from: 0, count: 1, session: session) != nil
        if !ranged { return Self.direct(source, server: server) }
        return CloudStreams.register(source) { [self] in try? await self.source(server, id: id, name: name) }
    }

    /// The file as the server stores it: its first version's first part, read by ranges with the
    /// token. A part's `key` is the file's own address on the server.
    func source(_ server: AListServer, id: String, name: String) async throws -> CloudStreams.Source {
        let container = try await call(server, "/library/metadata/\(id)")
        let item = (container["Metadata"] as? [[String: Any]])?.first ?? [:]
        let media = (item["Media"] as? [[String: Any]])?.first
        let part = (media?["Part"] as? [[String: Any]])?.first
        guard let key = part?["key"] as? String, let url = URL(string: server.address + key).map({ ServerAddresses.live($0, server) }) else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", server.name))
        }
        return CloudStreams.Source(url: url, headers: Self.headers(server),
                                   length: (part?["size"] as? NSNumber)?.intValue ?? 0, name: name)
    }

    /// A playable address with the token in it, for a file that plays straight from the server, as
    /// Emby does with its `api_key`.
    static func direct(_ source: CloudStreams.Source, server: AListServer) -> URL {
        guard var parts = URLComponents(url: source.url, resolvingAgainstBaseURL: false) else { return source.url }
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "X-Plex-Token", value: server.password)]
        return parts.url ?? source.url
    }

    /// GETs an endpoint and answers its media container. Plex answers in XML unless JSON is asked
    /// for, which every request here does. A token the server won't take is reported as such: there
    /// is no sign-in to try again with, the token itself has to be replaced.
    private func call(_ server: AListServer, _ path: String, query: [String: String] = [:],
                      start: Int? = nil, size: Int? = nil) async throws -> [String: Any] {
        guard !server.password.isEmpty else { throw CloudFilesError.signInRequired(server.name) }
        guard var parts = URLComponents(string: server.address + path) else { throw TVError.invalidURL }
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        Self.headers(server).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        // A page of a library is asked for with the container headers, not the address.
        if let start, let size {
            request.setValue(String(start), forHTTPHeaderField: "X-Plex-Container-Start")
            request.setValue(String(size), forHTTPHeaderField: "X-Plex-Container-Size")
        }
        let (data, response) = try await ServerAddresses.data(for: request, of: server, session: session)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 {
            Diagnostics.shared.record(.warning, "files", "plex GET status=\(status)")
            throw TVError.unsupported(L10n.text("%@ didn't accept the access token.", server.name))
        }
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status), let container = answer?["MediaContainer"] as? [String: Any] else {
            Diagnostics.shared.record(.warning, "files", "plex GET status=\(status)")
            throw TVError.http(status)
        }
        return container
    }

    /// Who is asking, and with what token: Plex wants the client named, with an identifier that
    /// stays the same, so the server keeps one device for the app however often it asks.
    static func headers(_ server: AListServer) -> [String: String] { clientHeaders(token: server.password) }

    /// The headers that name the app to Plex, with a token when there is one: the server's, or for plex.tv the account's.
    static func clientHeaders(token: String?) -> [String: String] {
        #if os(tvOS)
        let device = "Apple TV"
        #elseif os(iOS)
        let device = "iPhone"
        #else
        let device = "Mac"
        #endif
        var headers = ["X-Plex-Client-Identifier": clientID, "X-Plex-Product": "Yingxia",
                       "X-Plex-Version": ErrorReports.bundleValue("CFBundleShortVersionString"), "X-Plex-Device-Name": device,
                       "X-Plex-Device": device, "Accept": "application/json", "User-Agent": HTTPClient.userAgent]
        if let token { headers["X-Plex-Token"] = token }
        return headers
    }

    /// One client identifier for the app on this device, kept across launches, as Emby's device id
    /// is kept under its own key.
    static let clientID: String = {
        let key = "plexClientID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty { return saved }
        let id = "yingxia-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()
}
