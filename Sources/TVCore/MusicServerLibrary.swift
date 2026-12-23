import Foundation

/// The music servers the listener added (#1863, #2256, #4817): kept in `MusicOwnLibraries.database`, each password in
/// the Keychain (`SecretVault`, as cloud drive and AList passwords are kept since #3782). On Apple TV, whose database
/// is in Caches, which the system may empty, the list is in the app's preferences instead; the database there only
/// keeps what can be asked for again (the songs each server has starred). This device only: neither iCloud sync nor
/// backups carry them.
public final class MusicServerLibrary: @unchecked Sendable {
    public static let shared = MusicServerLibrary(database: MusicOwnLibraries.database,
                                                  passwords: SecretVault(store: SecretStores.app, account: "music-servers", legacyFile: nil),
                                                  listDefaults: listDefaults)
    private static var listDefaults: UserDefaults? {
        #if os(tvOS)
        .standard
        #else
        nil
        #endif
    }
    static let listKey = "musicServers"
    /// Posted on the main queue after a server is added, changed or removed.
    public static let changed = Notification.Name("MusicServersChanged")

    private let database: Database?
    private let passwords: SecretVault
    /// Where the list is kept instead of the database (Apple TV).
    private let listDefaults: UserDefaults?
    private let transport: MusicTransport
    private let lock = NSLock()
    private var loaded: [MusicServer]?
    /// Servers kept in memory when the file can't be opened, for this launch.
    private var unsaved: [MusicServer] = []

    init(database: Database?, passwords: SecretVault, listDefaults: UserDefaults? = nil, transport: MusicTransport = URLSessionMusicTransport()) {
        self.database = database; self.passwords = passwords; self.listDefaults = listDefaults; self.transport = transport
    }

    public var servers: [MusicServer] {
        lock.withLock {
            if let loaded { return loaded }
            if let listDefaults {
                let saved = listDefaults.data(forKey: Self.listKey).flatMap { try? JSONDecoder().decode([MusicServer].self, from: $0) }
                loaded = saved ?? []
                return loaded ?? []
            }
            let read = (try? database?.read { db in
                try db.query("SELECT server FROM servers ORDER BY ord, id") { row in row.data(0) }
            }) ?? nil
            let servers = (read ?? []).compactMap { $0.flatMap { try? JSONDecoder().decode(MusicServer.self, from: $0) } }
            loaded = database == nil ? unsaved : servers
            return loaded ?? []
        }
    }

    public func server(_ id: String) -> MusicServer? { servers.first { $0.id == id } }

    func password(_ id: String) -> String? { passwords.decoded([String: String].self)?[id] }

    public func client(_ id: String) -> SubsonicClient? {
        guard let server = server(id), let password = password(id) else { return nil }
        return SubsonicClient(server: server, password: password, transport: transport)
    }

    /// Signs in to `server` (with `password`, or the one saved when nil) and saves it as the server describes itself.
    /// Throws what went wrong, saving nothing.
    @discardableResult
    public func save(_ server: MusicServer, password: String?) async throws -> MusicServer {
        guard let address = MusicServer.normalized(address: server.address) else { throw TVError.invalidURL }
        var server = server
        server.address = address
        server.username = server.username.trimmingCharacters(in: .whitespacesAndNewlines)
        // A changed address or account is signed in to afresh, the way the server wants it then.
        if let old = self.server(server.id), old.address != server.address || old.username != server.username { server.plainAuth = false }
        let secret = password ?? self.password(server.id) ?? ""
        let connected = try await SubsonicClient(server: server, password: secret, transport: transport).connect()
        var all = passwords.decoded([String: String].self) ?? [:]
        all[connected.id] = secret
        try passwords.encode(all)
        try store(connected)
        return connected
    }

    /// Keeps a change that needs no sign-in (name, qualities).
    public func update(_ server: MusicServer) {
        guard self.server(server.id) != nil else { return }
        try? store(server)
    }

    private func store(_ server: MusicServer) throws {
        let data = try JSONEncoder().encode(server)
        try lock.withLock {
            var list = loaded ?? []
            if let index = list.firstIndex(where: { $0.id == server.id }) { list[index] = server } else { list.append(server) }
            if let listDefaults {
                listDefaults.set(try JSONEncoder().encode(list), forKey: Self.listKey)
            } else if let database {
                try database.write { db in
                    let order = list.firstIndex { $0.id == server.id } ?? list.count
                    try db.execute("INSERT OR REPLACE INTO servers(id, ord, server) VALUES (?, ?, ?)", [.text(server.id), .init(order), .blob(data)])
                }
            } else {
                unsaved = list
            }
            loaded = list
        }
        notify()
    }

    public func remove(_ id: String) {
        lock.withLock {
            try? database?.write { db in
                try db.execute("DELETE FROM servers WHERE id = ?", [.text(id)])
                try db.execute("DELETE FROM server_stars WHERE server = ?", [.text(id)])
            }
            loaded = (loaded ?? []).filter { $0.id != id }
            unsaved.removeAll { $0.id == id }
            if let listDefaults, let list = loaded { listDefaults.set(try? JSONEncoder().encode(list), forKey: Self.listKey) }
        }
        if var all = passwords.decoded([String: String].self), all.removeValue(forKey: id) != nil { try? passwords.encode(all.isEmpty ? nil : all) }
        notify()
    }

    private func notify() {
        // Songs found on a server (or not) as it was: its address, account or library may be another now (#8264).
        Task { await MusicServerMatches.shared.forget() }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    // MARK: Playing

    /// The song's address at the quality chosen for this network (the original file for a download), with its format
    /// from the server's own entry.
    func selection(for track: MusicTrack, ref: String, download: Bool) async throws -> MusicPlaybackSelection {
        guard let (serverID, id) = MusicServerRef.decode(ref) else { throw MusicProviderError.noResource }
        guard let client = client(serverID) else { throw MusicProviderError.authRequired }
        let quality = download ? .original : MusicNetworkPath.shared.expensive ? client.server.cellularQuality : client.server.quality
        let song: JSONValue?
        do { song = try await client.song(id) } catch let error as SubsonicError {
            throw error.code == SubsonicError.notFound ? MusicProviderError.noResource
                : error.code == SubsonicError.wrongCredentials ? MusicProviderError.authRequired : MusicProviderError.invalidResponse("server \(error.code)")
        } catch { throw MusicProviderError(error) }
        let duration = song?["duration"]?.double ?? track.duration
        let probe = MusicProbeResult(format: SubsonicClient.format(song, quality: quality), duration: duration,
                                     byteLength: quality == .original ? song?["size"]?.int : nil, completeness: .complete, evidence: [.header])
        Diagnostics.shared.record(.info, "music", "server song \(client.server.kind ?? "-") \(probe.format.label)\(download ? " download" : "")")
        return MusicOwnPlayback.selection(track, platform: .server, songID: ref, provider: .server(serverID),
                                          url: client.streamURL(id, quality: quality), probe: probe)
    }

    func lyrics(for track: MusicTrack, ref: String) async -> MusicLyrics? {
        guard let (serverID, id) = MusicServerRef.decode(ref), let client = client(serverID) else { return nil }
        return await client.lyrics(songID: id, artist: track.artists.first ?? "", title: track.title)
    }

    func cover(server: String, cover: String, side: Int) async -> Data? {
        guard let client = client(server) else { return nil }
        let request = MusicHTTP.request(client.coverURL(cover, size: side), timeout: 20)
        guard let response = try? await transport.send(request, limit: 20_000_000), response.status == 200,
              !(response.headers["content-type"] ?? "").contains("xml"), !(response.headers["content-type"] ?? "").contains("json") else { return nil }
        return response.body
    }

    /// Tells the server the song is playing (`submission` false) or counts the play. Failures are only logged: the
    /// listener's music goes on.
    public func scrobble(_ track: MusicTrack, submission: Bool) {
        guard let ref = track.ids[.server], let (serverID, id) = MusicServerRef.decode(ref), let client = client(serverID) else { return }
        Task.detached(priority: .utility) {
            do { try await client.scrobble(id, submission: submission) } catch {
                Diagnostics.shared.record(.info, "music", "server scrobble failed: \(error)")
            }
        }
    }

    // MARK: Stars

    /// Stars or unstars a song liked or unliked here, and notes it as the server's.
    public func setStarred(_ ref: String, _ on: Bool) {
        guard let (serverID, id) = MusicServerRef.decode(ref), let client = client(serverID) else { return }
        Task.detached(priority: .utility) { [self] in
            do {
                try await client.star(id, on)
                setKnown(serverID, ref, on)
            } catch {
                Diagnostics.shared.record(.info, "music", "server star failed: \(error)")
            }
        }
    }

    func knownStars(_ serverID: String) -> Set<String> {
        let rows = (try? database?.read { db in try db.query("SELECT song FROM server_stars WHERE server = ?", [.text(serverID)]) { $0.string(0) } }) ?? nil
        return Set((rows ?? []).compactMap { $0 })
    }

    private func setKnown(_ serverID: String, _ ref: String, _ on: Bool) {
        database?.writeLater { db in
            if on { try db.execute("INSERT OR IGNORE INTO server_stars(server, song) VALUES (?, ?)", [.text(serverID), .text(ref)]) }
            else { try db.execute("DELETE FROM server_stars WHERE server = ? AND song = ?", [.text(serverID), .text(ref)]) }
        }
    }

    private func setKnown(_ serverID: String, _ refs: Set<String>) {
        database?.writeLater { db in
            try db.execute("DELETE FROM server_stars WHERE server = ?", [.text(serverID)])
            for ref in refs { try db.execute("INSERT INTO server_stars(server, song) VALUES (?, ?)", [.text(serverID), .text(ref)]) }
        }
    }

    /// Brings the server's starred songs and Liked Songs together (`MusicServerStars`): stars on the server what was
    /// liked here, and answers what to like and unlike here. `liked` are the server's songs in Liked Songs.
    public func syncStars(_ serverID: String, liked: [MusicTrack]) async throws -> (like: [MusicTrack], unlike: Set<String>) {
        guard let client = client(serverID) else { throw MusicProviderError.authRequired }
        let starred = try await client.starred().songs
        let byRef = Dictionary(starred.compactMap { track in track.ids[.server].map { ($0, track) } }, uniquingKeysWith: { first, _ in first })
        let plan = MusicServerStars.reconcile(server: Set(byRef.keys), liked: Set(liked.compactMap { $0.ids[.server] }), known: knownStars(serverID))
        for ref in plan.star {
            guard let id = MusicServerRef.decode(ref)?.id else { continue }
            try? await client.star(id, true)
        }
        setKnown(serverID, plan.known)
        return (plan.likeHere.compactMap { byRef[$0] }, plan.unlikeHere)
    }
}

/// A server's albums and playlists for the collection page (`MusicCollectionView`), and their search.
public struct MusicServerCatalog: MusicCollectionSource {
    public let platform = MusicPlatform.server
    let library: MusicServerLibrary
    public init(library: MusicServerLibrary = .shared) { self.library = library }

    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        guard kind == .album, page == 1 else { return [] }
        var found: [MusicCollection] = []
        for server in library.servers {
            if let results = try? await library.client(server.id)?.search(query, songs: 0, albums: 20, artists: 0) { found += results.albums }
        }
        return found
    }

    public func tracks(of collection: MusicCollection) async throws -> [MusicTrack] {
        guard let (serverID, id) = MusicServerRef.decode(collection.collectionID) else { throw MusicProviderError.noResource }
        guard let client = library.client(serverID) else { throw MusicProviderError.authRequired }
        do {
            let tracks = collection.kind == .album ? try await client.album(id) : try await client.playlist(id)
            return Array(tracks.prefix(MusicCollections.collectionTrackLimit))
        } catch let error as SubsonicError {
            throw MusicProviderError.invalidResponse(error.localizedDescription)
        }
    }
}
