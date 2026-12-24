import Foundation

/// A music server as a source in the play order (#8264). A catalog song (QQ Music, NetEase Cloud Music, Migu, Kuwo:
/// from a search, a chart, a playlist, the Music page) is looked up on the listener's own server by title and artist,
/// and when the server has the same recording it plays from there, with the server's own sign-in and stream quality,
/// the catalog's lyrics and cover staying as they are. Each server is one source (`server:<id>`) with one route,
/// platform `.server`, asked under the song's own ID (which stays the same when the song is found in more catalogs); it starts at the top of the recommended order (the
/// listener's own library is what they want first), and a server added later, or one that was there before servers
/// joined the order, comes in at the top of a saved order too (`MusicSearchOrder.merged`). A song the server lacks, or a
/// server that doesn't answer, goes on to the next source as any source's miss does. Its own songs (My Library) still
/// play straight from it (`MusicOwnPlayback`), never through here.
extension MusicProviderID {
    /// The server of a `server:<id>` source.
    public var serverID: String? { rawValue.hasPrefix("server:") ? String(rawValue.dropFirst(7)) : nil }
}

extension MusicTrack {
    /// What a server is asked for the song under: its own ID, for a song of a catalog the app searches. It stays the same
    /// when the song is found in more catalogs, so the server is asked once per song. Nil for the listener's own songs, a
    /// source's episodes (podcasts, audiobooks) and songs only an extension or a spider source lists.
    var serverLookupID: String? {
        guard !isOwn, source == nil, MusicServerProvider.catalogs.contains(where: { ids[$0] != nil }) else { return nil }
        return id
    }
}

/// The server's entry for a catalog song, judged as an imported playlist's songs are (`MusicPlaylistMatching.verdict`:
/// the title in simplified or traditional Chinese, the version, an artist by name or pinyin, the length), but strictly:
/// the same title, the same version and an artist in common, and a length within `MusicMatching.durationTolerance`, or
/// the same album when a length is missing. A live take, a cover or another artist's song of that title never plays in
/// the song's place. Among several, the same album first, then the closest length, then the server's order.
public enum MusicServerMatching {
    public static func best(for track: MusicTrack, among found: [MusicTrack]) -> MusicTrack? {
        let album = track.album.map(MusicPlaylistMatching.fold) ?? ""
        let fits = found.enumerated().compactMap { index, candidate -> (track: MusicTrack, rank: (Int, Double, Int))? in
            let verdict = MusicPlaylistMatching.verdict(title: track.title, artists: track.artists, album: track.album,
                                                        duration: track.duration, candidate: candidate)
            guard verdict.sameTitle, verdict.sameVersion, verdict.sameArtist else { return nil }
            let sameAlbum = !album.isEmpty && candidate.album.map(MusicPlaylistMatching.fold) == album
            switch verdict.length {
            case .close: break
            case .unknown: guard sameAlbum else { return nil }
            case .near, .far: return nil
            }
            let gap = track.duration.flatMap { length in candidate.duration.map { abs(length - $0) } } ?? 0
            return (candidate, (sameAlbum ? 0 : 1, gap, index))
        }
        return fits.min { $0.rank < $1.rank }?.track
    }

    /// What the server is searched for: the title (without its version, featured artists or remaster note) and the first
    /// artist; then the title alone, for a server that tags the artist another way (traditional Chinese, pinyin).
    static func queries(for track: MusicTrack) -> [String] {
        let clean = MusicPlaylistMatching.cleaned(title: track.title, artists: track.artists)
        let title = MusicMatching.plainTitle(clean.title)
        guard !title.isEmpty else { return [] }
        let withArtist = ([title] + clean.artists.prefix(1)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return withArtist == title ? [title] : [withArtist, title]
    }
}

/// What each server answered for a song, kept a while so a playlist, Repeat or the next song's preparation doesn't search
/// again for every play: a song it has for an hour, one it lacks for ten minutes. A server that couldn't be asked (away
/// from home, switched off, the password changed) is left alone for a minute: its songs go on to the next source at once
/// meanwhile, with nothing logged for each.
public actor MusicServerMatches {
    public static let shared = MusicServerMatches()
    static let foundFor: TimeInterval = 3600, missingFor: TimeInterval = 600, unreachableFor: TimeInterval = 60
    static let limit = 1000
    private struct Entry { var song: MusicTrack?; var at: Date }
    private var entries: [String: Entry] = [:]
    private var unreachable: [String: (until: Date, error: MusicProviderError)] = [:]

    public init() {}

    static func key(_ track: MusicTrack, server: String) -> String? {
        var duration = ""
        if let value = track.duration {
            // Invalid lengths must not trap or reuse the cached answer for an untimed recording.
            guard let seconds = Int(exactly: value.rounded()) else { return nil }
            duration = String(seconds)
        }
        return [server, MusicPlaylistMatching.fold(track.title), track.artists.map(MusicPlaylistMatching.fold).joined(separator: ","),
                track.album.map(MusicPlaylistMatching.fold) ?? "", duration].joined(separator: "|")
    }

    /// The server's song for `track`, or nil when it has none. `search` asks the server for a query's songs; it is
    /// called again only when the answer kept has run out. Throws when the server couldn't be asked.
    func song(for track: MusicTrack, server: String, now: Date = Date(),
              search: @Sendable (String) async throws -> [MusicTrack]) async throws -> MusicTrack? {
        if let down = unreachable[server], down.until > now { throw down.error }
        guard let key = Self.key(track, server: server) else { return nil }
        if let entry = entries[key], now.timeIntervalSince(entry.at) < (entry.song == nil ? Self.missingFor : Self.foundFor) {
            return entry.song
        }
        var found: MusicTrack?
        do {
            for query in MusicServerMatching.queries(for: track) {
                found = MusicServerMatching.best(for: track, among: try await search(query))
                if found != nil { break }
            }
        } catch {
            let failure = Self.failure(error)
            // A search cut short because another source played is no sign of a server down.
            if failure != .cancelled, !Task.isCancelled { unreachable[server] = (now.addingTimeInterval(Self.unreachableFor), failure) }
            throw failure
        }
        unreachable[server] = nil
        if entries.count >= Self.limit, let oldest = entries.min(by: { $0.value.at < $1.value.at })?.key { entries[oldest] = nil }
        entries[key] = Entry(song: found, at: now)
        return found
    }

    /// A server was added, changed or removed: what was found on it may be different now.
    public func forget() {
        entries.removeAll()
        unreachable.removeAll()
    }

    static func failure(_ error: Error) -> MusicProviderError {
        guard let error = error as? SubsonicError else { return MusicProviderError(error) }
        switch error.code {
        case SubsonicError.wrongCredentials, SubsonicError.notAuthorized: return .authRequired
        case SubsonicError.notSubsonic: return .network("server")
        default: return .invalidResponse("server \(error.code)")
        }
    }
}

/// One music server as a source: the catalog song's match on it, streamed as its My Library songs are (the quality set
/// for this network, the server's own sign-in). What the audio is (FLAC, MP3, its length) is read from the stream like
/// any source's, so Lossless First and "Use Even If Lossy" treat it the same way.
public struct MusicServerProvider: MusicStreamProvider {
    /// The catalogs whose songs a server is asked for, in the order their IDs are read.
    static let catalogs: [MusicPlatform] = [.qq, .netease, .migu, .kuwo]
    /// One search on the server. A server at home answers in a fraction of this; one out of reach fails here and goes
    /// on to the next source, like any slow source in the play order.
    static let searchSeconds: Double = 3.5
    public let id: MusicProviderID
    public let platforms: Set<MusicPlatform> = [.server]
    let serverID: String
    let library: MusicServerLibrary
    let matches: MusicServerMatches

    public init(serverID: String, library: MusicServerLibrary = .shared, matches: MusicServerMatches = .shared) {
        id = .server(serverID); self.serverID = serverID; self.library = library; self.matches = matches
    }

    /// A server finds a song by its title and artist: without the track there is nothing to ask for.
    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        throw MusicProviderError.noResource
    }

    public func resolve(_ songID: String, platform: MusicPlatform, track: MusicTrack?, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        guard platform == .server, let track, track.serverLookupID != nil else { throw MusicProviderError.noResource }
        guard let client = library.client(serverID) else { throw MusicProviderError.authRequired }
        let found = try await matches.song(for: track, server: serverID) { query in
            try await MusicHTTP.withTimeout(Self.searchSeconds) { try await client.search(query, songs: 20, albums: 0, artists: 0).songs }
        }
        guard let found, let ref = found.ids[.server], let (_, songID) = MusicServerRef.decode(ref) else { throw MusicProviderError.noResource }
        let quality = MusicNetworkPath.shared.expensive ? client.server.cellularQuality : client.server.quality
        Diagnostics.shared.record(.info, "music", "server match \(client.server.kind ?? "-") plays the catalog song (\(quality.rawValue))")
        // The server's own length: a transcoded stream's header doesn't say it.
        return ResolvedMusicStream(url: client.streamURL(songID, quality: quality), statedDuration: found.duration)
    }
}
