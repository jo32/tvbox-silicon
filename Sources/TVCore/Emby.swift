import Foundation

/// Emby and Jellyfin media servers in Cloud Files. Jellyfin began as a fork of Emby and keeps its
/// API, so one client serves both: sign in with the account (`/Users/AuthenticateByName`), browse the
/// user's libraries and their items as folders, and play a file as the server stores it
/// (`/Videos/{id}/stream?static=true`) through `CloudStreams`, with the server's posters beside the names.
/// Sign-ins last as long as the app runs; an expired one signs in again, once.
public actor Emby {
    public static let shared = Emby()
    private let session: URLSession
    private var signIns: [String: SignIn] = [:]
    /// A sign-in under way, which the server's other requests wait for instead of each signing in.
    private var signingIn: [String: Task<SignIn, Error>] = [:]
    /// Accounts a server just turned away, by server, and until when requests don't ask it again: one
    /// install asked twenty times in 13 seconds (#1253), what shared servers lock accounts out for.
    private var refused: [String: (account: String, until: Date)] = [:]
    static let refusalPause: TimeInterval = 60
    /// Each server's libraries by id, with the kind of item a library of their type lists (`itemTypes`).
    private var libraries: [String: [String: String]] = [:]

    struct SignIn: Equatable { var token: String; var user: String }

    init(session: URLSession? = nil) {
        self.session = session ?? URLSession.ephemeral(requestTimeout: 20)
    }

    /// The Emby or Jellyfin server at `url`, or nil when nothing there answers like one. The address
    /// may be the one the web app opens at (`http://nas:8096/web/index.html#!/home`), or have the
    /// path a reverse proxy serves the server under (`https://host/emby`). 极影视 on ZSpace NAS
    /// exposes the same API on port 8021; its compatible service has been seen with both a root API
    /// and an `/emby` prefix, so probe both forms before rejecting the address.
    ///
    /// The probe asks as a client, with the same `MediaBrowser` headers a sign-in sends: some servers
    /// and the proxies in front of them answer 403 to a bare browser agent, and the address then read
    /// as no server at all (#10736). When the anonymous probe is refused (401 or 403) and the viewer
    /// filled in a user name, the account is tried once — one sign-in, at the first address that
    /// refused, never once per form tried, so a wrong password can't walk the account into a lockout
    /// the way repeated tries do (#1253). The credentials go only to the address the viewer typed,
    /// as the check after saving sends them there anyway.
    public static func probe(_ url: URL, username: String = "", password: String = "",
                             session: URLSession = .shared) async -> AListServer? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = url.host(),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
        var segments = parts.path.split(separator: "/").map(String.init)
        if let web = segments.firstIndex(where: { $0.lowercased() == "web" }) { segments.removeSubrange(web...) }
        parts.path = segments.map { "/" + $0 }.joined()
        parts.query = nil; parts.fragment = nil; parts.user = nil; parts.password = nil
        guard let base = parts.string else { return nil }
        let prefixes = parts.path.isEmpty ? ["", "/emby"] : [""]
        // The first address that answered by refusing the anonymous probe, for the one signed-in try.
        var refusedBase: String?
        for prefix in prefixes {
            let serviceBase = base + prefix
            for path in ["/System/Info/Public", "/System/Info"] {
                guard let endpoint = URL(string: serviceBase + path) else { continue }
                var request = URLRequest(url: endpoint, timeoutInterval: 8)
                headers(AListServer(name: host, address: serviceBase, kind: .emby), token: nil)
                    .forEach { request.setValue($1, forHTTPHeaderField: $0) }
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                // An address that doesn't answer at all won't on the next path either: the other kinds of server are tried
                // after this one, and waited for each path's timeout in turn.
                guard let (data, response) = try? await session.data(for: request) else { return nil }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if [401, 403].contains(status), refusedBase == nil { refusedBase = serviceBase }
                guard let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      info["Id"] is String, info["Version"] is String else { continue }
                let name = (info["ServerName"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
                return AListServer(name: name.isEmpty ? host : name, address: serviceBase, kind: .emby)
            }
        }
        // Refused anonymously, with an account filled in: one sign-in says whether this is that server
        // (#10736). Once only, however many forms were tried above.
        let account = username.trimmingCharacters(in: .whitespaces)
        guard let refusedBase, !account.isEmpty,
              let endpoint = URL(string: refusedBase + "/Users/AuthenticateByName") else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers(AListServer(name: host, address: refusedBase, kind: .emby), token: nil)
            .forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["Username": account, "Pw": password])
        guard let (data, response) = try? await session.data(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = answer["AccessToken"] as? String, !token.isEmpty else { return nil }
        return AListServer(name: host, address: refusedBase, kind: .emby)
    }

    /// Checks a server before it is saved: the account signs in, even one turned away a moment ago, and its
    /// libraries list.
    public func check(_ server: AListServer) async throws {
        signIns[server.id] = try await signIn(server)
        _ = try await list(server, id: server.root)
    }

    /// The root ("/") lists the user's libraries; any other folder is an item whose children list:
    /// a library's films or series, a series' seasons, a season's episodes. A film or series library
    /// lists every film or series in it, as the server's own apps do, however its folders nest them
    /// (#1063); other libraries (home videos, mixed content) list folder by folder.
    func list(_ server: AListServer, id: String) async throws -> [CloudFile] {
        if id == "/" { return try await views(server) }
        return try await items(server, id: id).files
    }

    /// One page of a folder, for its page as a source: a film or series library's titles `size` at a time, so a
    /// library of thousands opens at once rather than after one answer listing them all, which a slow server
    /// didn't give within the time allowed (#1208). Other folders list whole, on their first page.
    func page(_ server: AListServer, id: String, page: Int, size: Int) async throws -> (files: [CloudFile], pages: Int) {
        if id != "/", libraries[server.id] == nil { _ = try? await views(server) }
        guard id != "/", libraries[server.id]?[id] != nil else { return (page == 1 ? try await list(server, id: id) : [], 1) }
        let found = try await items(server, id: id, start: (page - 1) * size, limit: size)
        return (found.files, max(1, (found.total + size - 1) / size))
    }

    /// A folder's items, from `start` and at most `limit` of them when given, and how many it has in all.
    private func items(_ server: AListServer, id: String, start: Int? = nil, limit: Int? = nil) async throws -> (files: [CloudFile], total: Int) {
        let found = try await rawItems(server, id: id, start: start, limit: limit)
        return (found.items.flatMap { Self.files($0, server: server) }, found.total)
    }

    /// A folder for its page as a title: its files, each once, and a line for each version its episodes are kept in (#9643).
    func folder(_ server: AListServer, id: String) async throws -> (files: [CloudFile], versions: [(label: String, files: [CloudFile])]) {
        if id == "/" { return (try await views(server), []) }
        let items = try await rawItems(server, id: id, versions: true).items
        if let seasons = await seasons(server, id: id, of: items) { return (seasons, []) }
        return Self.folder(await withVersions(items, server: server), server: server)
    }

    /// A series' seasons as folders, when the server gave every season's episodes at once as the series' own: they stood in
    /// one line, three episodes 1 together (#10373). Nil for anything else, and where the seasons don't list by themselves.
    private func seasons(_ server: AListServer, id: String, of items: [[String: Any]]) async -> [CloudFile]? {
        guard Self.mixesSeasons(items), let user = try? await signedIn(server).user,
              let answer = try? await call(server, query: ["UserId": user], { _ in "/Shows/\(id)/Seasons" }) as? [String: Any],
              let seasons = answer["Items"] as? [[String: Any]] else { return nil }
        let folders = seasons.compactMap { season in
            Self.file(season.merging(["IsFolder": true]) { $1 }, server: server)
        }
        guard folders.count > 1, let first = folders.first, first.id != id,
              let inside = try? await rawItems(server, id: first.id).items, !inside.isEmpty, !Self.mixesSeasons(inside) else { return nil }
        return folders
    }
    static func mixesSeasons(_ items: [[String: Any]]) -> Bool {
        !items.isEmpty && items.allSatisfy { $0["Type"] as? String == "Episode" } && Set(items.compactMap { ($0["ParentIndexNumber"] as? NSNumber)?.intValue }).count > 1
    }

    /// A season's episodes with every version of each. Some servers list one media source an episode whatever they are asked,
    /// and name the others only on the episode's own page (#10243). The first episode's page tells: one request where
    /// episodes have one version, and where they have more, the others' pages too, a few at a time.
    private func withVersions(_ items: [[String: Any]], server: AListServer) async -> [[String: Any]] {
        func listed(_ item: [String: Any]) -> Int { (item["MediaSources"] as? [Any])?.count ?? 0 }
        let episodes = items.indices.filter { items[$0]["Type"] as? String == "Episode" && items[$0]["Id"] is String }
        guard let first = episodes.first, episodes.count <= 200, episodes.allSatisfy({ listed(items[$0]) <= 1 }),
              let sources = await mediaSources(server, id: items[first]["Id"] as? String ?? ""), sources.count > 1 else { return items }
        var out = items
        out[first]["MediaSources"] = sources
        var next = 1
        while next < episodes.count, !Task.isCancelled {
            let batch = episodes[next..<min(next + 6, episodes.count)]
            next += batch.count
            let asked = batch.map { place in
                let id = items[place]["Id"] as? String ?? ""
                return (place, Task { await self.mediaSourcesData(server, id: id) })
            }
            for (place, task) in asked {
                if let data = await task.value, let sources = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !sources.isEmpty { out[place]["MediaSources"] = sources }
            }
        }
        return out
    }
    private func mediaSources(_ server: AListServer, id: String) async -> [[String: Any]]? {
        (try? await call(server) { "/Users/\($0)/Items/\(id)" } as? [String: Any])?["MediaSources"] as? [[String: Any]]
    }
    /// As data, which passes between tasks.
    private func mediaSourcesData(_ server: AListServer, id: String) async -> Data? {
        await mediaSources(server, id: id).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    }

    /// The files as `folder` gives them: every item once, playing the version the server lists first, then for each version
    /// (4K HDR, 4K, 1080P) the same episodes in it. An episode without that version keeps its first, so the next episode
    /// is always the next one, whichever line plays.
    static func folder(_ items: [[String: Any]], server: AListServer) -> (files: [CloudFile], versions: [(label: String, files: [CloudFile])]) {
        let episodes = items.compactMap { item in file(item, server: server).map { (file: $0, versions: $0.isFolder ? [] : versions(item, of: $0)) } }
        var labels: [String] = []
        for label in episodes.flatMap({ $0.versions.map(\.label) }) where !labels.contains(label) { labels.append(label) }
        let media = episodes.filter { !$0.file.isFolder }
        return (episodes.map(\.file), labels.map { label in
            (label, media.map { episode in episode.versions.first { $0.label == label }?.file ?? episode.file })
        })
    }

    /// An item's versions under the item's own name, each with its picture's size; the second of a size is "4K (2)". Release
    /// names differ from one episode to the next, so they can't name a line. Empty for an item with one version.
    private static func versions(_ item: [String: Any], of file: CloudFile) -> [(label: String, file: CloudFile)] {
        let sources = (item["MediaSources"] as? [[String: Any]] ?? []).filter { $0["Id"] is String }
        guard sources.count > 1 else { return [] }
        var seen: [String: Int] = [:]
        return sources.map { source in
            let picture = picture(source) ?? L10n.text("Other"), count = (seen[picture] ?? 0) + 1
            seen[picture] = count
            let base = (file.name as NSString).pathExtension.isEmpty ? file.name : (file.name as NSString).deletingPathExtension
            let type = type(path: source["Path"] as? String, container: source["Container"] as? String) ?? (file.name as NSString).pathExtension
            return (count == 1 ? picture : picture + " (\(count))",
                    CloudFile(id: versionID(file.id, source: source["Id"] as? String ?? ""), name: type.isEmpty ? base : base + "." + type,
                              isFolder: false, size: stored(source) ? (source["Size"] as? NSNumber)?.int64Value ?? 0 : 0,
                              artwork: file.artwork, title: file.title, watched: file.watched))
        }
    }

    private func rawItems(_ server: AListServer, id: String, start: Int? = nil, limit: Int? = nil,
                          versions: Bool = false) async throws -> (items: [[String: Any]], total: Int) {
        if libraries[server.id] == nil { _ = try? await views(server) }
        // Emby names an item's container only when asked; Jellyfin ignores the field and always does. A folder's
        // media sources too, so an episode kept in several versions lists each (#3930); not a whole library's, where
        // they would make a page of fifty titles many times larger (a film's versions list on its page, `versions`).
        var query = ["ParentId": id, "Fields": "Path,Container,MediaSources", "SortBy": "SortName"]
        // In a list Emby gives only an item's first media source unless its other versions are asked for by name (#9643);
        // Jellyfin always gives them all.
        if versions { query["Fields"] = "Path,Container,MediaSources,AlternateMediaSources" }
        if let types = libraries[server.id]?[id] {
            query["Fields"] = "Path,Container"
            query["Recursive"] = "true"; query["IncludeItemTypes"] = types
            // Only the poster is shown: the rest would make a library of thousands much larger. The user's data stays:
            // a few fields an item, it marks what was watched.
            query["EnableImageTypes"] = "Primary"; query["ImageTypeLimit"] = "1"
        }
        if let start, let limit {
            query["StartIndex"] = String(start); query["Limit"] = String(limit)
            let answer = try await call(server, query: query) { "/Users/\($0)/Items" } as? [String: Any]
            let items = answer?["Items"] as? [[String: Any]] ?? []
            return (items, Self.total(answer, start: start, limit: limit, count: items.count))
        }
        // A whole folder is asked for a page at a time and followed to the total the server
        // names: asked for all at once, some servers answer only their first fifty, and a
        // season of 180 episodes listed fifty with nothing saying the rest were missing
        // (#11856). A server that caps its answer below the page asked for is asked again
        // from where it stopped, and one that repeats a page ends the listing instead of
        // looping on it.
        var items: [[String: Any]] = [], seen: Set<String> = [], fetched = 0, total = Int.max
        while fetched < total {
            query["StartIndex"] = String(fetched); query["Limit"] = "200"
            let answer = try await call(server, query: query) { "/Users/\($0)/Items" } as? [String: Any]
            let page = answer?["Items"] as? [[String: Any]] ?? []
            total = Self.total(answer, start: fetched, limit: 200, count: page.count)
            fetched += page.count
            let fresh = page.filter { item in
                guard let id = item["Id"] as? String else { return true }
                return seen.insert(id).inserted
            }
            if fresh.isEmpty { break }
            items += fresh
        }
        return (items, total == Int.max ? items.count : total)
    }

    /// The user's libraries, remembering which list their films or series as a whole.
    private func views(_ server: AListServer) async throws -> [CloudFile] {
        try await viewItems(server).compactMap { Self.file($0, server: server) }
    }

    /// The user's libraries as the server lists them, remembering which list their films or series as a whole.
    private func viewItems(_ server: AListServer) async throws -> [[String: Any]] {
        let answer = try await call(server) { "/Users/\($0)/Views" }
        let items = (answer as? [String: Any])?["Items"] as? [[String: Any]] ?? []
        libraries[server.id] = items.reduce(into: [:]) { kinds, item in
            if let id = item["Id"] as? String, let types = Self.itemTypes[(item["CollectionType"] as? String ?? "").lowercased()] { kinds[id] = types }
        }
        return items
    }

    /// What a library of each type lists, by its `CollectionType`.
    static let itemTypes = ["movies": "Movie", "tvshows": "Series", "musicvideos": "MusicVideo"]

    // MARK: Libraries as poster walls (#7237, #6322, #5154)

    /// The user's libraries with their pictures, for the server's home. Live TV, which doesn't list here, is left out.
    /// A library the server keeps no picture for (#10551) borrows its first title's poster, as the servers' own
    /// apps tile such a library from what is in it; only a few are asked after, so a long list of them can't
    /// hold the home up, and one that won't answer keeps its placeholder instead of failing the page.
    public func mediaLibraries(_ server: AListServer) async throws -> [MediaLibrary] {
        var libraries = try await viewItems(server).compactMap { Self.library($0, server: server) }
        // All at once: one after the other, a server with many such libraries kept its home waiting.
        await withTaskGroup(of: (Int, URL?).self) { group in
            for place in Self.artworkFallbackPlaces(libraries) {
                let library = libraries[place]
                group.addTask { (place, try? await self.titles(server, library: library, start: 0, limit: 1).titles.first?.file.artwork) }
            }
            for await (place, poster) in group {
                guard let poster else { continue }
                let library = libraries[place]
                libraries[place] = MediaLibrary(id: library.id, name: library.name, kind: library.kind, artwork: poster)
            }
        }
        return libraries
    }

    /// Where the libraries with no picture of their own are, at most `limit` of them: each is one more request.
    static func artworkFallbackPlaces(_ libraries: [MediaLibrary], limit: Int = 12) -> [Int] {
        Array(libraries.indices.filter { libraries[$0].artwork == nil && libraries[$0].listsTitles }.prefix(limit))
    }

    static func library(_ item: [String: Any], server: AListServer) -> MediaLibrary? {
        guard let id = item["Id"] as? String, let name = (item["Name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        let kind = (item["CollectionType"] as? String ?? "").lowercased()
        guard kind != "livetv" else { return nil }
        // The tile is wide, as a library's thumb and backdrop are; a server that keeps only one of those for a
        // library still has a picture for it (#10551).
        let tags = item["ImageTags"] as? [String: Any]
        let artwork = image(id, tag: tags?["Primary"] as? String, server: server, size: ("maxWidth", 640))
            ?? image(id, tag: tags?["Thumb"] as? String, type: "Thumb", server: server, size: ("maxWidth", 640))
            ?? image(id, tag: (item["BackdropImageTags"] as? [String])?.first, type: "Backdrop", server: server, size: ("maxWidth", 640))
        return MediaLibrary(id: id, name: name, kind: kind, artwork: artwork)
    }

    /// An item's picture at the size it is drawn, not the original the server keeps: the server scales it. No token in the
    /// address: the poster loader sends the sign-in's (`MediaServerArtwork`), so history and backups never keep it.
    static func image(_ id: String, tag: String?, type: String = "Primary", server: AListServer, size: (name: String, pixels: Int)) -> URL? {
        guard let tag, !tag.isEmpty, var image = URLComponents(string: server.address + "/Items/\(id)/Images/\(type)") else { return nil }
        image.queryItems = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: size.name, value: String(size.pixels))]
        return image.url
    }

    /// The height a wall's posters load at: sharp in a phone's three columns and on a TV's wall, and a fraction of the
    /// originals, which run to several thousand pixels.
    static let wallPosterHeight = 540
    /// Titles a wall asks for at a time.
    public static let wallPageSize = 60

    /// A page of titles and how many there are in all: a library's films or series in `order`; with a `term`, the titles
    /// whose names hold it, in `library` or, without one, in all of the user's libraries in the server's order of relevance.
    public func titles(_ server: AListServer, library: MediaLibrary?, term: String = "", order: MediaLibraryOrder = .standard,
                       start: Int, limit: Int = wallPageSize) async throws -> (titles: [MediaLibraryTitle], total: Int) {
        let query = Self.titlesQuery(library: library, term: term, order: order, start: start, limit: limit)
        let answer = try await call(server, query: query) { "/Users/\($0)/Items" } as? [String: Any]
        let items = answer?["Items"] as? [[String: Any]] ?? []
        return (items.compactMap { Self.title($0, server: server) }, Self.total(answer, start: start, limit: limit, count: items.count))
    }

    /// How many items a listing has in all. Emby 4.11 answers a search with a total of 0 beside what it found, which
    /// ended every search at its first page: a full page whose total doesn't reach its own end has one more after it.
    static func total(_ answer: [String: Any]?, start: Int, limit: Int?, count: Int) -> Int {
        let said = (answer?["TotalRecordCount"] as? NSNumber)?.intValue ?? 0
        guard count > 0, said < start + count else { return said }
        return start + count + (count == limit ? 1 : 0)
    }

    static func titlesQuery(library: MediaLibrary?, term: String, order: MediaLibraryOrder, start: Int, limit: Int) -> [String: String] {
        // Only the poster: the rest of an item's pictures would make a page of sixty much larger.
        var query = ["Recursive": "true", "IncludeItemTypes": library.flatMap { itemTypes[$0.kind] } ?? "Movie,Series,Video,MusicVideo",
                     "Fields": "Path,Container,ProductionYear", "EnableImageTypes": "Primary", "ImageTypeLimit": "1",
                     "StartIndex": String(start), "Limit": String(limit)]
        if let library { query["ParentId"] = library.id }
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { query["SearchTerm"] = term }
        if term.isEmpty || library != nil {
            query["SortBy"] = order.sort.field
            query["SortOrder"] = order.ascending ? "Ascending" : "Descending"
        }
        return query
    }

    /// A film or series as a wall's poster: the file it opens as, with its poster at the wall's size.
    static func title(_ item: [String: Any], server: AListServer) -> MediaLibraryTitle? {
        guard let file = file(item, server: server, posterHeight: wallPosterHeight) else { return nil }
        let name = (item["Name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? file.name
        return MediaLibraryTitle(file: file, name: name, year: (item["ProductionYear"] as? NSNumber)?.intValue,
                                 rating: (item["CommunityRating"] as? NSNumber)?.doubleValue)
    }

    /// Films, series and videos in the user's libraries whose names hold `term`.
    func search(_ server: AListServer, _ term: String, page: Int, size: Int) async throws -> (files: [CloudFile], total: Int) {
        let answer = try await call(server, query: ["SearchTerm": term, "Recursive": "true", "IncludeItemTypes": "Movie,Series,Video,MusicVideo",
                                                    "Fields": "Path,MediaSources", "StartIndex": String((page - 1) * size), "Limit": String(size)]) {
            "/Users/\($0)/Items"
        } as? [String: Any]
        let items = answer?["Items"] as? [[String: Any]] ?? []
        return (items.flatMap { Self.files($0, server: server) }, Self.total(answer, start: (page - 1) * size, limit: size, count: items.count))
    }

    /// The versions of a film or episode the server keeps as one item (#3930): a 4K file and a 1080p one, say. Each is a
    /// file of its own, named with what tells it apart ("Heat (1995) · 4K.mkv"), that plays its own media source. An
    /// item with one version is that one file.
    static func files(_ item: [String: Any], server: AListServer) -> [CloudFile] {
        guard let file = file(item, server: server) else { return [] }
        let sources = (item["MediaSources"] as? [[String: Any]] ?? []).filter { $0["Id"] is String }
        guard !file.isFolder, sources.count > 1 else { return [file] }
        let name = file.name as NSString
        let base = name.pathExtension.isEmpty ? file.name : name.deletingPathExtension
        let labels = versionLabels(sources)
        return zip(sources, labels).map { source, label in
            let type = Self.type(path: source["Path"] as? String, container: source["Container"] as? String)
                ?? (name.pathExtension.isEmpty ? nil : name.pathExtension)
            return CloudFile(id: versionID(file.id, source: source["Id"] as? String ?? ""), name: base + " · " + label + (type.map { "." + $0 } ?? ""),
                             isFolder: false, size: Self.stored(source) ? (source["Size"] as? NSNumber)?.int64Value ?? 0 : 0,
                             artwork: file.artwork, title: file.title, watched: file.watched)
        }
    }

    /// What tells each version apart: its picture's size (4K, 1080P), with HDR when it is; else the name the server
    /// gives it. Two that would read the same add the server's name, then their place in the list.
    static func versionLabels(_ sources: [[String: Any]]) -> [String] {
        let named = sources.map { ($0["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let labels = sources.enumerated().map { index, source in
            picture(source) ?? (named[index].isEmpty ? String(index + 1) : named[index])
        }
        return labels.enumerated().map { index, label in
            guard labels.filter({ $0 == label }).count > 1 else { return label }
            let name = named[index]
            return !name.isEmpty && name != label ? label + " " + name : label + " (\(index + 1))"
        }
    }

    /// A media source's picture: its size (4K, 1080P), with HDR when it is. Nil when the server doesn't say.
    private static func picture(_ source: [String: Any]) -> String? {
        let video = (source["MediaStreams"] as? [[String: Any]])?.first { $0["Type"] as? String == "Video" }
        guard let size = PlaybackInfo.sizeName(width: (video?["Width"] as? NSNumber)?.intValue ?? 0,
                                               height: (video?["Height"] as? NSNumber)?.intValue ?? 0) else {
            // A file the server hasn't looked into yet has no streams, but often says it in its name ("4K / 5.7 Mbps, HEVC"):
            // it went to a line of its own, Other, beside the same season's 4K one (#10946).
            let name = (source["Name"] as? String ?? "").uppercased()
            guard let said = name.range(of: "(?<![A-Z0-9])(8K|4K|2160P|1440P|1080P|720P)(?![A-Z0-9])", options: .regularExpression).map({ String(name[$0]) }) else { return nil }
            return ["2160P": "4K", "1440P": "2K"][said] ?? said
        }
        let range = (video?["VideoRange"] as? String)?.uppercased() ?? ""
        return range.isEmpty || range == "SDR" ? size : size + " HDR"
    }

    /// A version's file id: the item's, then its media source's.
    static func versionID(_ item: String, source: String) -> String { item + versionMark + source }
    static let versionMark = "@"
    /// The item and, for one version of it, the media source a file id names.
    static func split(_ id: String) -> (item: String, source: String?) {
        guard let mark = id.range(of: versionMark) else { return (id, nil) }
        return (String(id[..<mark.lowerBound]), String(id[mark.upperBound...]))
    }

    /// A film's versions, for its page, when the server keeps more than one; nil when it keeps one.
    func versions(_ server: AListServer, id: String) async throws -> [CloudFile]? {
        guard Self.split(id).source == nil else { return nil }
        let item = try await call(server) { "/Users/\($0)/Items/\(id)" } as? [String: Any] ?? [:]
        let files = Self.files(item, server: server)
        return files.count > 1 ? files : nil
    }

    /// An item as a file: folders by their name, and media by a name ending in the extension of
    /// the file the server keeps, which says how it plays. A video whose file the server doesn't show
    /// (a `.strm` naming an address, or a path kept from this user) still plays: the player reads its
    /// container from its first bytes. Episodes lead with their number so the season lists in order. Its poster loads at
    /// `posterHeight`: a list row's thumbnail, or a wall's poster.
    static func file(_ item: [String: Any], server: AListServer, posterHeight: Int = 240) -> CloudFile? {
        guard let id = item["Id"] as? String, var name = (item["Name"] as? String)?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty, item["CollectionType"] as? String != "livetv" else { return nil }
        let isFolder = item["IsFolder"] as? Bool ?? false
        let source = (item["MediaSources"] as? [[String: Any]])?.first
        if !isFolder {
            if item["Type"] as? String == "Episode", let number = item["IndexNumber"] as? Int { name = "\(number). \(name)" }
            if item["Type"] as? String == "Movie", let year = item["ProductionYear"] as? Int, !name.contains(String(year)) { name += " (\(year))" }
            if let type = Self.type(path: source?["Path"] as? String ?? item["Path"] as? String,
                                    container: source?["Container"] as? String ?? item["Container"] as? String)
                ?? (item["MediaType"] as? String == "Video" ? "mp4" : nil) { name += "." + type }
        }
        let artwork = image(id, tag: (item["ImageTags"] as? [String: Any])?["Primary"] as? String, server: server, size: ("maxHeight", posterHeight))
        // Derive a human-readable title for history / Continue Watching:
        //   Episode  → series name (e.g. "Breaking Bad")
        //   Movie    → movie name without the year suffix we just appended
        //   Video    → item name as returned by the server (without file extension)
        //   Folder   → no title (folder name used as fallback elsewhere)
        let title: String?
        if !isFolder {
            switch item["Type"] as? String {
            case "Episode":
                title = (item["SeriesName"] as? String)?.trimmingCharacters(in: .whitespaces)
            case "Movie":
                title = (item["Name"] as? String)?.trimmingCharacters(in: .whitespaces)
            default:
                title = (item["Name"] as? String)?.trimmingCharacters(in: .whitespaces)
            }
        } else {
            title = nil
        }
        let played = (item["UserData"] as? [String: Any])?["Played"] as? Bool ?? false
        return CloudFile(id: id, name: name, isFolder: isFolder, size: Self.stored(source) ? (source?["Size"] as? NSNumber)?.int64Value ?? 0 : 0,
                         artwork: artwork, title: title, watched: played ? true : nil)
    }

    // MARK: Watch progress

    /// Where the user is in an item, as the server keeps it (`UserData`): the position in ticks of 100 ns, whether
    /// it was played, and when.
    func state(_ server: AListServer, id: String) async throws -> MediaServerState {
        let item = try await call(server) { "/Users/\($0)/Items/\(Self.split(id).item)" } as? [String: Any] ?? [:]
        return Self.state(item)
    }

    static func state(_ item: [String: Any]) -> MediaServerState {
        let data = item["UserData"] as? [String: Any] ?? [:]
        let ticks = (data["PlaybackPositionTicks"] as? NSNumber)?.doubleValue ?? 0
        let length = (item["RunTimeTicks"] as? NSNumber)?.doubleValue
        return MediaServerState(position: ticks / ticksPerSecond, duration: length.map { $0 / ticksPerSecond },
                                watched: data["Played"] as? Bool ?? false, updatedAt: (data["LastPlayedDate"] as? String).flatMap(date))
    }

    static let ticksPerSecond: Double = 10_000_000

    /// "2026-12-01T10:00:00.1234567Z": the servers write seven decimals, which the ISO 8601 parser doesn't read.
    static func date(_ text: String) -> Date? {
        var text = text
        if let dot = text.firstIndex(of: ".") {
            let zone = text[dot...].firstIndex { $0 == "Z" || $0 == "+" || $0 == "-" } ?? text.endIndex
            text.removeSubrange(dot..<zone)
        }
        return ServerDate.iso8601(text, fractionalSeconds: false)
    }

    /// Tells the server where playback is: it started (`/Sessions/Playing`), goes on or paused
    /// (`/Sessions/Playing/Progress`), or stopped (`/Sessions/Playing/Stopped`, which marks the item played past
    /// the server's own threshold, 90% by default).
    func report(_ server: AListServer, id: String, _ report: MediaServerReport) async throws {
        let (path, body) = Self.request(id: id, report)
        try await post(server, path, body: body)
    }

    /// The request a report makes: its path and JSON body.
    static func request(id: String, _ report: MediaServerReport) -> (String, Data) {
        let (item, source) = split(id)
        var body: [String: Any] = ["ItemId": item, "PositionTicks": Int64((report.position * ticksPerSecond).rounded())]
        let path: String
        switch report.event {
        case .stop: path = "/Sessions/Playing/Stopped"
        case .start:
            path = "/Sessions/Playing"
            body["IsPaused"] = false; body["CanSeek"] = true; body["PlayMethod"] = "DirectPlay"
        case .progress, .pause, .resume:
            path = "/Sessions/Playing/Progress"
            body["IsPaused"] = report.event == .pause; body["CanSeek"] = true; body["PlayMethod"] = "DirectPlay"
            body["EventName"] = switch report.event { case .pause: "Pause"; case .resume: "Unpause"; default: "TimeUpdate" }
        }
        if let source { body["MediaSourceId"] = source }
        return (path, (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data())
    }

    /// POSTs JSON as the signed-in user, signing in again, once, when the server no longer takes the token.
    private func post(_ server: AListServer, _ path: String, body: Data, retry: Bool = true) async throws {
        let signIn = try await signedIn(server)
        guard let url = URL(string: server.address + path) else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        Self.headers(server, token: signIn.token).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (_, response) = try await ServerAddresses.data(for: request, of: server, session: session)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401, retry {
            signIns[server.id] = nil
            return try await post(server, path, body: body, retry: false)
        }
        Diagnostics.shared.record(.debug, "files", "emby POST \(path) status=\(status)")
        guard (200..<300).contains(status) else { throw TVError.http(status) }
    }

    /// The extension of the file the server keeps, else one for the container it names (Jellyfin
    /// names an MP4's as FFmpeg does, "mov,mp4,m4a,3gp,3g2,mj2"). A `.strm`'s media source has the
    /// address it names as its path, query and all, and "strm" as its container until played.
    static func type(path: String?, container: String?) -> String? {
        var file = path ?? ""
        if let address = URLComponents(string: file), address.host != nil { file = address.path }
        let type = (file as NSString).pathExtension.lowercased()
        let names = (container ?? "").lowercased().split(separator: ",").map(String.init).filter { $0 != "strm" }
        // A Blu-ray's own folder: the server streams its main title, an M2TS. The folder's name has no extension, though a
        // dot in it reads as one. A disc image is a file and keeps its own.
        if names.first == "bluray", type != "iso" { return "m2ts" }
        if !type.isEmpty, type.count <= 5, type != "strm" { return type }
        if names.contains("mp4") { return "mp4" }
        guard let first = names.first else { return nil }
        return ["matroska": "mkv", "mpegts": "ts", "mpeg": "mpg"][first] ?? first
    }

    func stream(_ server: AListServer, id: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let source = try await source(server, id: id, name: name)
        // A playlist, or a file whose size the server doesn't tell, or one whose server doesn't support
        // byte ranges, plays from its address directly with the token in it: AVPlayer can't send headers,
        // and CloudStreams needs 206 responses to serve ranges.
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "m3u8" || source.length <= 0 {
            // Only to the server itself: a .strm's own address is someone else's (`direct`).
            guard source.headers["X-Emby-Token"] != nil, let token = signIns[server.id]?.token,
                  var parts = URLComponents(url: source.url, resolvingAgainstBaseURL: false) else { return source.url }
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "api_key", value: token)]
            return parts.url ?? source.url
        }
        // Probe range support: some Emby servers answer the stream endpoint with HTTP 200 (full content)
        // instead of 206 (partial), which causes -17761 kFigPlayerModerator_UnhandledSourceType. When
        // the probe gets a 200, fall back to direct URL playback.
        let ranged = await SubtitleFileHash.range(source.url, headers: source.headers, from: 0, count: 1, session: session) != nil
        if !ranged {
            // Only to the server itself: a .strm's own address is someone else's (`direct`).
            guard source.headers["X-Emby-Token"] != nil, let token = signIns[server.id]?.token,
                  var parts = URLComponents(url: source.url, resolvingAgainstBaseURL: false) else { return source.url }
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "api_key", value: token)]
            return parts.url ?? source.url
        }
        return CloudStreams.register(source) { [self] in try? await self.source(server, id: id, name: name) }
    }

    // MARK: Subtitles kept beside a video

    /// The subtitle files the server keeps beside a video. Its listings name only the video, so they were never offered;
    /// the tracks inside the file are the player's own. Each is an address of Cloud Files, so no token is in it.
    func subtitles(_ server: AListServer, id: String) async throws -> [ExternalSubtitle] {
        let item = try await call(server) { "/Users/\($0)/Items/\(Self.split(id).item)" } as? [String: Any] ?? [:]
        return Self.subtitles(item, id: id, server: server)
    }

    static func subtitles(_ item: [String: Any], id: String, server: AListServer) -> [ExternalSubtitle] {
        let (itemID, version) = split(id)
        let sources = item["MediaSources"] as? [[String: Any]] ?? []
        guard let media = version.flatMap({ version in sources.first { $0["Id"] as? String == version } }) ?? sources.first,
              let source = media["Id"] as? String else { return [] }
        let tracks = (media["MediaStreams"] as? [[String: Any]] ?? []).filter { $0["Type"] as? String == "Subtitle" && $0["IsExternal"] as? Bool == true }
        // The server's default first, then its order.
        let ordered = tracks.filter { $0["IsDefault"] as? Bool == true } + tracks.filter { $0["IsDefault"] as? Bool != true }
        return ordered.compactMap { track in
            guard let index = (track["Index"] as? NSNumber)?.intValue, let type = subtitleTypes[(track["Codec"] as? String ?? "").lowercased()] else { return nil }
            let code = (track["Language"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let label = [track["Title"], track["DisplayTitle"]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            var address = URLComponents()
            address.scheme = CloudFiles.scheme; address.host = "file"
            address.queryItems = [URLQueryItem(name: "drive", value: CloudFilesDrive.alist(server).key),
                                  URLQueryItem(name: "id", value: [itemID, source, String(index)].joined(separator: subtitleMark)),
                                  URLQueryItem(name: "name", value: "subtitle." + type)]
            let language = SubtitleMatch.language(code)
            return address.url.map { ExternalSubtitle(name: label ?? type.uppercased(), url: $0, language: language.isEmpty ? code : language) }
        }
    }

    /// The text formats the app reads, by the name the servers give each, with the extension their address takes.
    private static let subtitleTypes = ["srt": "srt", "subrip": "srt", "ass": "ass", "ssa": "ssa", "vtt": "vtt", "webvtt": "vtt"]
    /// Between a subtitle's item, media source and track in its file id.
    private static let subtitleMark = "#"

    /// The file as the server stores it, read by ranges with the sign-in's token.
    func source(_ server: AListServer, id: String, name: String) async throws -> CloudStreams.Source {
        let track = id.components(separatedBy: Self.subtitleMark)
        if track.count == 3 {
            let signIn = try await signedIn(server)
            let path = "/Videos/\(track[0])/\(track[1])/Subtitles/\(track[2])/Stream." + (name as NSString).pathExtension
            guard let url = URL(string: server.address + path).map({ ServerAddresses.live($0, server) }) else { throw TVError.invalidURL }
            return CloudStreams.Source(url: url, headers: Self.headers(server, token: signIn.token), length: 0, name: name)
        }
        // One version of the item (#3930): its own media source, else the first.
        let (id, version) = Self.split(id)
        let item = try await call(server) { "/Users/\($0)/Items/\(id)" } as? [String: Any] ?? [:]
        let sources = item["MediaSources"] as? [[String: Any]] ?? []
        let media = version.flatMap { version in sources.first { $0["Id"] as? String == version } } ?? sources.first
        let audio = item["MediaType"] as? String == "Audio" || CloudFile.kind(of: name) == .audio
        guard var address = URLComponents(string: server.address + (audio ? "/Audio/" : "/Videos/") + id + "/stream") else { throw TVError.invalidURL }
        address.queryItems = [URLQueryItem(name: "static", value: "true")]
        if let source = media?["Id"] as? String { address.queryItems?.append(URLQueryItem(name: "MediaSourceId", value: source)) }
        guard let url = address.url.map({ ServerAddresses.live($0, server) }), let signIn = signIns[server.id] else { throw TVError.invalidURL }
        let headers = Self.headers(server, token: signIn.token)
        var length = (media?["Size"] as? NSNumber)?.intValue ?? 0
        // A `.strm`'s size is the .strm's own: the server relays the address it names, which says its size.
        if !Self.stored(media) {
            var refused = false
            length = await SubtitleFileHash.range(url, headers: headers, from: 0, count: 1, session: session) { answer in
                // Which side refused it: the server, or the address its .strm names (#11070).
                Diagnostics.shared.record(.warning, "files", "emby relayed file not read by range status=\(answer?.statusCode ?? 0) moved=\(answer.map { $0.url?.host() != url.host() } ?? false)")
                refused = (answer?.statusCode ?? 0) >= 400
            }.map { Int($0.1) } ?? 0
            if refused, let direct = await direct(media, name: name) { return direct }
        }
        return CloudStreams.Source(url: url, headers: headers, length: length, name: name)
    }

    /// The address a `.strm` names, asked by the app itself, for a server that won't relay it: one with a redirecting
    /// proxy in front refused the relay, while players that open the address themselves played it (#11070). The sign-in
    /// stays with the server.
    private func direct(_ media: [String: Any]?, name: String) async -> CloudStreams.Source? {
        guard let path = media?["Path"] as? String, let url = URL(string: path), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host() != nil else { return nil }
        let headers = ["User-Agent": HTTPClient.userAgent]
        let length = await SubtitleFileHash.range(url, headers: headers, from: 0, count: 1, session: session).map { Int($0.1) }
        Diagnostics.shared.record(.info, "files", "emby strm address opened by the app answered=\(length != nil)")
        return length.map { CloudStreams.Source(url: url, headers: headers, length: $0, name: name) }
    }

    /// The headers a poster of this server loads with (`MediaServerArtwork`): the sign-in's, signing in first if the app
    /// hasn't yet. None when it can't sign in; the poster then doesn't show.
    public func artworkHeaders(_ server: AListServer) async -> [String: String] {
        guard let signIn = try? await signedIn(server) else { return [:] }
        return Self.headers(server, token: signIn.token)
    }

    /// Whether a media source is a file the server keeps, rather than an address it relays (a `.strm`'s).
    static func stored(_ source: [String: Any]?) -> Bool { (source?["Protocol"] as? String ?? "File") == "File" }

    /// GETs an endpoint of the signed-in user (`path` is given the user's id), signing in first, and
    /// again, once, when the server no longer takes the token.
    private func call(_ server: AListServer, query: [String: String] = [:], retry: Bool = true,
                      _ path: (String) -> String) async throws -> Any {
        let signIn = try await signedIn(server)
        guard var parts = URLComponents(string: server.address + path(signIn.user)) else { throw TVError.invalidURL }
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        Self.headers(server, token: signIn.token).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await ServerAddresses.data(for: request, of: server, session: session)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401, retry {
            signIns[server.id] = nil
            return try await call(server, query: query, retry: false, path)
        }
        guard (200..<300).contains(status), let answer = try? JSONSerialization.jsonObject(with: data) else {
            Diagnostics.shared.record(.warning, "files", "emby GET status=\(status)")
            throw TVError.http(status)
        }
        return answer
    }

    /// The server's sign-in: the one this run has, else one that requests made meanwhile share. An account the
    /// server just turned away isn't tried again until `refusalPause` passes or the account is changed.
    private func signedIn(_ server: AListServer) async throws -> SignIn {
        if let saved = signIns[server.id] { return saved }
        if let refusal = refused[server.id], refusal.account == Self.account(server), refusal.until > Date() {
            throw TVError.unsupported(L10n.text("%@ didn't accept the user name and password.", server.name))
        }
        if let pending = signingIn[server.id] { return try await pending.value }
        let task = Task { try await self.signIn(server) }
        signingIn[server.id] = task
        defer { signingIn[server.id] = nil }
        let signIn = try await task.value
        signIns[server.id] = signIn
        return signIn
    }

    static func account(_ server: AListServer) -> String { [server.address, server.username, server.password].joined(separator: "\n") }

    private func signIn(_ server: AListServer) async throws -> SignIn {
        guard !server.username.isEmpty else { throw CloudFilesError.signInRequired(server.name) }
        guard let url = URL(string: server.address + "/Users/AuthenticateByName") else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        Self.headers(server, token: nil).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["Username": server.username, "Pw": server.password])
        let (data, response) = try await ServerAddresses.data(for: request, of: server, session: session)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status), let token = answer?["AccessToken"] as? String, !token.isEmpty,
              let user = (answer?["User"] as? [String: Any])?["Id"] as? String else {
            Diagnostics.shared.record(.warning, "files", "emby sign-in status=\(status)")
            if status == 401 || status == 403 || (200..<300).contains(status) {
                refused[server.id] = (Self.account(server), Date().addingTimeInterval(Self.refusalPause))
                throw TVError.unsupported(L10n.text("%@ didn't accept the user name and password.", server.name))
            }
            throw TVError.http(status)
        }
        refused[server.id] = nil
        return SignIn(token: token, user: user)
    }

    /// Who is asking, as both servers want it: Emby reads `X-Emby-Authorization`, Jellyfin
    /// `Authorization`. The device id is the app's on this device (`deviceID`), so a server keeps one device
    /// for it however often it signs in.
    static func headers(_ server: AListServer, token: String?) -> [String: String] {
        #if os(tvOS)
        let device = "Apple TV"
        #elseif os(iOS)
        let device = "iPhone"
        #else
        let device = "Mac"
        #endif
        let version = ErrorReports.bundleValue("CFBundleShortVersionString")
        var fields = [#"Client="Yingxia""#, #"Device="\#(device)""#, #"DeviceId="\#(deviceID)""#,
                      #"Version="\#(version)""#]
        if let token { fields.append(#"Token="\#(token)""#) }
        let authorization = "MediaBrowser " + fields.joined(separator: ", ")
        var headers = ["X-Emby-Authorization": authorization, "Authorization": authorization, "User-Agent": HTTPClient.userAgent]
        if let token { headers["X-Emby-Token"] = token }
        return headers
    }

    /// One device id for the app on this device, kept across launches. It was each server's entry in Cloud Files,
    /// so removing a server and adding it back, and each try on the add form, was a new device to the server;
    /// one that allows an account a few devices or sessions then turned the account away (#1253).
    static let deviceID: String = {
        let key = "embyDeviceID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty { return saved }
        let id = "yingxia-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()
}

/// A media server that answers a video with another address (a `.strm`'s, a drive's) sends the player on to it. URLSession
/// takes `Authorization` off on the way but not Emby's own headers, so that other host was handed the account's token.
final class MediaServerRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = MediaServerRedirect()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        Self.request(request, from: task.originalRequest)
    }
    static func request(_ request: URLRequest, from original: URLRequest?) -> URLRequest {
        // Another host, or the same host stepped down from HTTPS to plain HTTP: the account's token never goes
        // to a new place, and never in the clear after it went encrypted (as WebDAV's own redirect has it).
        let downgraded = original?.url?.scheme?.lowercased() == "https" && request.url?.scheme?.lowercased() != "https"
        guard downgraded || original?.url?.host()?.lowercased() != request.url?.host()?.lowercased() else { return request }
        var request = request
        for name in ["X-Emby-Token", "X-Emby-Authorization", "Authorization", "X-Plex-Token"] { request.setValue(nil, forHTTPHeaderField: name) }
        return request
    }
}
