import CryptoKit
import Foundation

// MARK: Music on Yingxia
// What signed-in people play on the Music page, counted as their watching is (Sources/TVCore/Audience.swift): the
// songs and albums the most people played lately (the Music page's Popular Songs and Popular Albums on Yingxia), each
// cover with its newest listeners' faces; and playlists shared as links, which open as a web page and import into the
// app (yingxia-accounts src/music.ts, the website's /p/<id>). Only songs a catalog plays count (QQ Music, NetEase Cloud
// Music, Migu, Kuwo): never the listener's own servers, folders or sources. Nothing goes out in Incognito, while signed
// out, or once Share What I Watch is off (the server keeps nothing then).

public enum MusicCommunity {
    /// The catalogs whose songs count, in the order a song's playable ID is picked.
    public static let catalogs: [MusicPlatform] = [.qq, .netease, .migu, .kuwo]

    /// Whether playing `track` counts: a catalog's song, not an audiobook's chapter.
    public static func counts(_ track: MusicTrack) -> Bool {
        track.source == nil && catalogs.contains { track.ids[$0] != nil }
    }

    /// The recording's key on the charts: one song from two catalogs (or two releases) counts once. A hash of the
    /// normalized title and first artist, so it says nothing of who played it.
    public static func songKey(_ track: MusicTrack) -> String {
        "s:" + digest("song|" + MusicMatching.normalize(track.title) + "|" + MusicMatching.normalize(track.artists.first ?? ""))
    }

    /// The album's key, when a catalog lists the album's own ID (so the chart's cover opens it).
    public static func albumKey(_ track: MusicTrack) -> String? {
        guard let album = track.album, !album.isEmpty, !albumIDs(track).isEmpty else { return nil }
        return "a:" + digest("album|" + MusicMatching.normalize(album) + "|" + MusicMatching.normalize(track.artists.first ?? ""))
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func albumIDs(_ track: MusicTrack) -> [String: String] {
        var out: [String: String] = [:]
        for platform in catalogs { if let id = track.albumIDs?[platform] { out[platform.rawValue] = id } }
        return out
    }

    /// A song as the server keeps it: what a chart's cover or a shared playlist needs to show and play it.
    public struct Info: Codable, Hashable, Sendable {
        public var title: String
        public var artists: [String]
        public var album: String?
        public var duration: Double?
        public var artwork: URL?
        /// Song IDs by catalog (`MusicPlatform` raw values); empty for a song no catalog has (a shared playlist's).
        public var ids: [String: String]
        public var albumIDs: [String: String]?

        public init(_ track: MusicTrack) {
            title = track.title; artists = track.artists; album = track.album; duration = track.duration
            artwork = track.artwork?.scheme == "https" ? track.artwork : nil
            var ids: [String: String] = [:]
            for platform in MusicCommunity.catalogs { if let id = track.ids[platform] { ids[platform.rawValue] = id } }
            self.ids = ids
            let albums = MusicCommunity.albumIDs(track)
            albumIDs = albums.isEmpty ? nil : albums
        }

        /// The song to play: the catalogs' entries it names, QQ Music's first; nil when none does.
        public var track: MusicTrack? {
            let found = MusicCommunity.catalogs.compactMap { platform in ids[platform.rawValue].map { (platform, $0) } }
            guard let first = found.first else { return nil }
            var track = MusicTrack(platform: first.0, songID: first.1, title: title, artists: artists, album: album, duration: duration, artwork: artwork)
            for (platform, id) in found.dropFirst() { track.ids[platform] = id }
            var albums: [MusicPlatform: String] = [:]
            for (key, id) in albumIDs ?? [:] { if let platform = MusicPlatform(rawValue: key) { albums[platform] = id } }
            if !albums.isEmpty { track.albumIDs = albums }
            return track
        }

        public var artistLine: String { artists.joined(separator: " / ") }
    }

    /// An album on the charts.
    public struct AlbumInfo: Codable, Hashable, Sendable {
        public var title: String
        public var artist: String?
        public var artwork: URL?
        /// Album IDs by catalog.
        public var ids: [String: String]?

        public init(title: String, artist: String?, artwork: URL?, ids: [String: String]?) {
            self.title = title; self.artist = artist; self.artwork = artwork; self.ids = ids
        }

        /// The album's page, in the first catalog that lists it.
        public var collection: MusicCollection? {
            guard let (platform, id) = MusicCommunity.catalogs.lazy.compactMap({ platform in self.ids?[platform.rawValue].map { (platform, $0) } }).first
            else { return nil }
            return MusicCollection(kind: .album, platform: platform, collectionID: id, title: title, subtitle: artist, artwork: artwork)
        }
    }

    /// One song played, as sent in a batch.
    public struct Listen: Codable, Hashable, Sendable {
        public var song: String
        public var album: String?
        /// Unix seconds of the newest play.
        public var at: Int
        public var plays: Int
        public var info: Info

        public init(_ track: MusicTrack, at date: Date = Date()) {
            song = MusicCommunity.songKey(track); album = MusicCommunity.albumKey(track)
            at = Int(date.timeIntervalSince1970); plays = 1; info = Info(track)
        }
    }

    /// The most a batch carries (the server's limit).
    public static let listensPerRequest = 50

    private struct ListenBody: Encodable { let items: [Listen] }
    private struct OK: Decodable { let ok: Bool }

    /// Sends a batch; false when the server keeps nothing because sharing is off.
    public static func report(_ listens: [Listen], token: String, session: URLSession = .shared) async throws -> Bool {
        var request = URLRequest(url: AccountService.base.appending(path: "v1/me/listened"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ListenBody(items: Array(listens.prefix(listensPerRequest))))
        let data = try await send(request, session: session)
        return (try? JSONDecoder().decode(OK.self, from: data))?.ok ?? true
    }

    /// What people play on Yingxia lately: the songs and albums the most sharing listeners played, hottest first.
    public struct Popular: Codable, Sendable, Equatable {
        public struct Song: Codable, Hashable, Sendable, Identifiable {
            public var key: String
            /// How many people played it in the last `days`.
            public var count: Int
            public var info: Info
            /// Its newest listeners (at most 8), newest first.
            public var people: [Audience.Person]
            public var id: String { key }
            public var summary: Audience.Summary { Audience.Summary(count: count, people: people) }
            public init(key: String, count: Int, info: Info, people: [Audience.Person]) { self.key = key; self.count = count; self.info = info; self.people = people }
        }
        public struct Album: Codable, Hashable, Sendable, Identifiable {
            public var key: String
            public var count: Int
            public var info: AlbumInfo
            public var people: [Audience.Person]
            public var id: String { key }
            public var summary: Audience.Summary { Audience.Summary(count: count, people: people) }
            public init(key: String, count: Int, info: AlbumInfo, people: [Audience.Person]) { self.key = key; self.count = count; self.info = info; self.people = people }
        }
        public var days: Int
        public var songs: [Song]
        public var albums: [Album]
        public init(days: Int, songs: [Song], albums: [Album]) { self.days = days; self.songs = songs; self.albums = albums }
        public var isEmpty: Bool { songs.isEmpty && albums.isEmpty }
    }

    /// The 30 songs and 30 albums most people played in the last `days` (1-30) (yingxia-accounts GET
    /// /v1/music/popular). `reload`: past the device's HTTP cache.
    public static func popular(days: Int = 7, reload: Bool = false, session: URLSession = .shared) async throws -> Popular {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/music/popular"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "days", value: String(days))]
        let request = URLRequest(url: parts.url!, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)
        return try JSONDecoder().decode(Popular.self, from: try await send(request, session: session))
    }

    // MARK: Shared playlists

    /// The most songs a shared playlist carries (the server's limit).
    public static let playlistLimit = 500

    /// A playlist someone shared: its songs, and who shared it.
    public struct SharedPlaylist: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var count: Int
        public var tracks: [Info]
        public var created: Double
        public var updated: Double
        /// `id` is nil while they don't share what they watch (no profile to open).
        public var person: Audience.Person
    }

    /// What sharing a playlist answers: its link's ID, kept when it is shared again.
    public struct ShareReceipt: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var count: Int
    }

    private struct ShareBody: Encodable { let local: String; let name: String; let tracks: [Info] }
    private struct ShareAnswer: Decodable { let playlist: ShareReceipt }

    /// What a shared playlist sends: its first `playlistLimit` songs (the listener's own servers' and folders' songs
    /// go as names only: whoever imports it finds them in a catalog).
    public static func shareBody(_ playlist: MusicPlaylist) -> (local: String, name: String, tracks: [Info]) {
        let tracks = playlist.tracks.filter { $0.source == nil }.prefix(playlistLimit).map(Info.init)
        let name = playlist.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = String(playlist.id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) }.prefix(64))
        return (local.isEmpty ? "playlist" : local, String(name.prefix(80)), Array(tracks))
    }

    /// Shares the playlist as a link; sharing it again updates its songs and keeps the link.
    public static func share(_ playlist: MusicPlaylist, token: String, session: URLSession = .shared) async throws -> ShareReceipt {
        let body = shareBody(playlist)
        var request = URLRequest(url: AccountService.base.appending(path: "v1/me/playlists"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ShareBody(local: body.local, name: body.name, tracks: body.tracks))
        return try JSONDecoder().decode(ShareAnswer.self, from: try await send(request, session: session)).playlist
    }

    /// A shared playlist; `MusicPlaylistImportError.notFound` once it was removed.
    public static func sharedPlaylist(_ id: String, session: URLSession = .shared) async throws -> SharedPlaylist {
        let request = URLRequest(url: AccountService.base.appending(path: "v1/playlists/\(id)"), timeoutInterval: 20)
        let data = try await send(request, session: session, notFound: MusicPlaylistImportError.notFound)
        return try JSONDecoder().decode(SharedPlaylist.self, from: data)
    }

    /// Ends a shared playlist's link.
    public static func unshare(_ id: String, token: String, session: URLSession = .shared) async throws {
        var request = URLRequest(url: AccountService.base.appending(path: "v1/me/playlists/\(id)"), timeoutInterval: 20)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // Already gone is done too.
        do { _ = try await send(request, session: session, notFound: Gone()) } catch is Gone {}
    }
    private struct Gone: Error {}

    /// A shared playlist's web page.
    public static func shareURL(playlist id: String) -> URL { Audience.website.appending(path: "p/\(id)") }

    /// The shared playlist a link names: `https://yingxia.getmegaportal.com/p/<id>`.
    public static func playlistID(in url: URL) -> String? {
        guard let host = url.host?.lowercased(), host == Audience.website.host else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "p", parts[1].count == 10, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return String(parts[1])
    }

    /// The answer's body, or the failure its status means; `notFound` for a 404.
    private static func send(_ request: URLRequest, session: URLSession, notFound: any Error = AccountService.Failure.failed) async throws -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: session, maximumBytes: 8_000_000) } catch { throw AccountService.Failure.failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401: throw AccountService.Failure.signedOut
        case 404: throw notFound
        case 429: throw AccountService.Failure.tooMany
        case 503: throw AccountService.Failure.unavailable
        default:
            // A name the server won't keep says why (`name_link`, `bad_name`).
            if status == 400, let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["error"], reason.hasPrefix("name_") || reason == "bad_name" {
                throw AccountService.Failure.note(reason == "name_link" ? "note_link" : "note_too_long")
            }
            throw AccountService.Failure.failed
        }
    }
}

extension MusicPlaylistReader {
    /// A playlist shared from Yingxia (`https://yingxia.getmegaportal.com/p/<id>`): its songs name their catalogs'
    /// entries and play as they are; songs that name none are found by title and artist like a pasted list's.
    func readYingxia(_ id: String) async throws -> MusicImportedPlaylist {
        let shared = try await MusicCommunity.sharedPlaylist(id)
        let songs = shared.tracks.map { MusicImportSong(title: $0.title, artists: $0.artists, album: $0.album, duration: $0.duration, track: $0.track) }
        return MusicImportedPlaylist(service: .yingxia, name: shared.name, cover: shared.tracks.lazy.compactMap(\.artwork).first,
                                     owner: shared.person.shownName, songs: songs, total: shared.count)
    }
}
