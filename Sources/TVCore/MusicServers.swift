import CryptoKit
import Foundation

/// A music server the listener added: anything that speaks the Subsonic API (Navidrome, Airsonic, gonic, LMS,
/// Ampache's Subsonic mode, Subsonic itself). Its password is in the Keychain (`MusicServerLibrary`), never here.
public struct MusicServer: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    /// What the listener called it; empty shows the host.
    public var name: String
    /// The address it is reached at, as `http(s)://host[:port][/path]`, without `/rest`.
    public var address: String
    public var username: String
    /// The server refused token authentication (an LDAP account, an older server): the password goes as `p=enc:…`.
    public var plainAuth: Bool
    /// What songs stream as: the original file, or a transcode the server makes.
    public var quality: MusicServerQuality
    /// The same on cellular and on a phone's hotspot.
    public var cellularQuality: MusicServerQuality
    /// What the server said it is, when it last answered: `type` and `serverVersion` (OpenSubsonic), or the API version.
    public var kind: String?
    public var version: String?
    /// It answers `getLyricsBySongId` (OpenSubsonic's songLyrics extension).
    public var lyricsByID: Bool
    public var added: Date

    public init(id: String = UUID().uuidString, name: String = "", address: String, username: String, plainAuth: Bool = false,
                quality: MusicServerQuality = .original, cellularQuality: MusicServerQuality = .original, kind: String? = nil,
                version: String? = nil, lyricsByID: Bool = false, added: Date = Date()) {
        self.id = id; self.name = name; self.address = address; self.username = username; self.plainAuth = plainAuth
        self.quality = quality; self.cellularQuality = cellularQuality; self.kind = kind; self.version = version
        self.lyricsByID = lyricsByID; self.added = added
    }

    public var host: String { URL(string: address)?.host() ?? address }
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host : trimmed
    }

    /// "Navidrome 0.65.0", "gonic", or the address's host when it never said.
    public var summary: String {
        guard let kind, !kind.isEmpty else { return host }
        let product = kind.prefix(1).uppercased() + kind.dropFirst()
        return [product, version.map { String($0.split(separator: " ").first ?? "") }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// An address as typed: a scheme added when missing (http, as servers at home rarely have certificates), the
    /// trailing slash and a pasted `/rest` (or `/rest/ping.view`) taken off.
    public static func normalized(address text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else { return nil }
        parts.query = nil; parts.fragment = nil
        var path = parts.path
        if let rest = path.range(of: "/rest", options: [.caseInsensitive, .backwards]),
           path[rest.upperBound...].isEmpty || path[rest.upperBound...].hasPrefix("/") { path = String(path[..<rest.lowerBound]) }
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        return parts.url?.absoluteString
    }
}

/// What a server's songs stream as (#4817): the original file, or MP3 the server transcodes to, for cellular data.
public enum MusicServerQuality: String, Codable, CaseIterable, Sendable {
    case original, mp3_320, mp3_192, mp3_128

    public var name: String {
        switch self {
        case .original: L10n.text("Original File")
        case .mp3_320: L10n.text("MP3 · 320 kbps")
        case .mp3_192: L10n.text("MP3 · 192 kbps")
        case .mp3_128: L10n.text("MP3 · 128 kbps")
        }
    }

    /// `format` and `maxBitRate` for `stream`: `raw` asks for the file as it is, whatever the server's player settings.
    var parameters: [(String, String)] {
        switch self {
        case .original: [("format", "raw")]
        case .mp3_320: [("format", "mp3"), ("maxBitRate", "320")]
        case .mp3_192: [("format", "mp3"), ("maxBitRate", "192")]
        case .mp3_128: [("format", "mp3"), ("maxBitRate", "128")]
        }
    }

    var bitrate: Int? {
        switch self {
        case .original: nil
        case .mp3_320: 320
        case .mp3_192: 192
        case .mp3_128: 128
        }
    }
}

/// An artist on a server.
public struct MusicServerArtist: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var albumCount: Int?
    public var artwork: URL?
}

/// What a server answered with an error, or why it couldn't be read.
public struct SubsonicError: LocalizedError, Equatable, Sendable {
    public var code: Int
    public var message: String
    public init(code: Int, message: String) { self.code = code; self.message = message }

    /// The codes the Subsonic API defines.
    public static let wrongCredentials = 40, tokenNotSupported = 41, notAuthorized = 50, notFound = 70
    /// Not one of the API's: no Subsonic answer at all.
    public static let notSubsonic = -1

    public var errorDescription: String? {
        switch code {
        case Self.wrongCredentials: L10n.text("The user name or password is wrong.")
        case Self.notAuthorized: L10n.text("This account isn't allowed to do that on the server.")
        case Self.notFound: L10n.text("The server no longer has it.")
        case 20, 30: L10n.text("The server's Subsonic API version doesn't work with Yingxia.")
        case Self.notSubsonic: L10n.text("No music server answered at this address. Check the address and port.")
        default: message.isEmpty ? L10n.text("The server answered with an error (%lld).", code) : message
        }
    }
}

/// The Subsonic REST API for one server (subsonic.org/pages/api.jsp, opensubsonic.netlify.app): JSON, or the XML that
/// older servers send, read into the same shape. Every request signs in again: a token (MD5 of the password and a
/// new salt) and the salt, or the hex-encoded password when the server refuses tokens.
public struct SubsonicClient: Sendable {
    public let server: MusicServer
    let password: String
    let transport: MusicTransport
    /// A new random salt per request; fixed in tests.
    var salt: @Sendable () -> String = { String(UInt64.random(in: 1 << 40 ... UInt64.max), radix: 36) }
    static let apiVersion = "1.16.1"
    static let clientName = "Yingxia"
    static let timeout: TimeInterval = 15

    public init(server: MusicServer, password: String, transport: MusicTransport = URLSessionMusicTransport()) {
        self.server = server; self.password = password; self.transport = transport
    }

    // MARK: Addresses

    func authentication(plain: Bool) -> [(String, String)] {
        var items = [("u", server.username)]
        if plain {
            items.append(("p", "enc:" + Data(password.utf8).map { String(format: "%02x", $0) }.joined()))
        } else {
            let salt = salt()
            let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
            items += [("t", token), ("s", salt)]
        }
        return items + [("v", Self.apiVersion), ("c", Self.clientName)]
    }

    /// `<address>/rest/<method>.view?…`: `.view` is what the original Subsonic needs, and every other server takes it.
    func url(_ method: String, _ query: [(String, String)] = [], plain: Bool? = nil, json: Bool = true) -> URL {
        let base = server.address.hasSuffix("/") ? String(server.address.dropLast()) : server.address
        return MusicHTTP.url(base + "/rest/" + method + ".view", authentication(plain: plain ?? server.plainAuth) + query + (json ? [("f", "json")] : []))
    }

    /// The song's audio at `quality`; for playing, never saved.
    public func streamURL(_ id: String, quality: MusicServerQuality) -> URL {
        url("stream", [("id", id)] + quality.parameters, json: false)
    }

    public func coverURL(_ id: String, size: Int?) -> URL {
        url("getCoverArt", [("id", id)] + (size.map { [("size", String($0))] } ?? []), json: false)
    }

    // MARK: Requests

    /// The `subsonic-response` of `method`; throws `SubsonicError` for an error answer. A server that refuses token
    /// authentication (41) is asked once more with the password.
    public func call(_ method: String, _ query: [(String, String)] = []) async throws -> JSONValue {
        do {
            return try await send(method, query, plain: server.plainAuth)
        } catch let error as SubsonicError where error.code == SubsonicError.tokenNotSupported && !server.plainAuth {
            return try await send(method, query, plain: true)
        }
    }

    func send(_ method: String, _ query: [(String, String)], plain: Bool) async throws -> JSONValue {
        let request = MusicHTTP.request(url(method, query, plain: plain), timeout: Self.timeout)
        let response = try await MusicHTTP.withTimeout(Self.timeout) { [transport] in try await transport.send(request, limit: 16_000_000) }
        return try Self.parse(response)
    }

    static func parse(_ response: MusicHTTPResponse) throws -> JSONValue {
        let root = try? document(response.body)
        guard let root else {
            if response.status == 401 || response.status == 403 { throw SubsonicError(code: SubsonicError.wrongCredentials, message: "") }
            throw SubsonicError(code: SubsonicError.notSubsonic, message: "HTTP \(response.status)")
        }
        if root["status"]?.string == "ok" { return root }
        let error = root["error"]?.subsonicOne
        throw SubsonicError(code: error?["code"]?.int ?? 0, message: error?["message"]?.string ?? "")
    }

    /// The `subsonic-response` object, from JSON or XML.
    static func document(_ data: Data) throws -> JSONValue? {
        let start = data.first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF) }
        if start == UInt8(ascii: "<") { return SubsonicXML.parse(data) }
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        return json["subsonic-response"]
    }

    /// Signs in: what the server is, whether it takes a token, and whether it has the song lyrics extension. The
    /// server as it should be saved.
    public func connect() async throws -> MusicServer {
        var server = server
        var answer: JSONValue
        do {
            answer = try await send("ping", [], plain: server.plainAuth)
        } catch let error as SubsonicError where !server.plainAuth && (error.code == SubsonicError.tokenNotSupported || error.code == SubsonicError.wrongCredentials) {
            // LDAP accounts and some servers (LMS, older Ampache) take only the password itself; one with a wrong
            // password still fails here, the same way.
            answer = try await send("ping", [], plain: true)
            server.plainAuth = true
        }
        server.kind = answer["type"]?.string ?? "subsonic"
        server.version = answer["serverVersion"]?.string ?? answer["version"]?.string
        if answer["openSubsonic"]?.subsonicBool == true {
            let client = SubsonicClient(server: server, password: password, transport: transport)
            let extensions = (try? await client.call("getOpenSubsonicExtensions"))?["openSubsonicExtensions"]?.subsonicList ?? []
            server.lyricsByID = extensions.contains { $0["name"]?.string == "songLyrics" }
        } else {
            server.lyricsByID = false
        }
        return server
    }

    public func artists() async throws -> [MusicServerArtist] {
        Self.artists(try await call("getArtists"), server: server.id)
    }

    public func artist(_ id: String) async throws -> (artist: MusicServerArtist?, albums: [MusicCollection]) {
        let answer = try await call("getArtist", [("id", id)])
        let artist = answer["artist"]?.subsonicOne
        return (artist.flatMap { Self.artist($0, server: server.id) }, (artist?["album"]?.subsonicList ?? []).compactMap { Self.album($0, server: server.id) })
    }

    public enum AlbumList: String, Sendable { case newest, recent, frequent, random, starred, alphabeticalByName, alphabeticalByArtist }

    public func albums(_ list: AlbumList, size: Int = 60, offset: Int = 0) async throws -> [MusicCollection] {
        let answer = try await call("getAlbumList2", [("type", list.rawValue), ("size", String(size)), ("offset", String(offset))])
        return (answer["albumList2"]?.subsonicOne?["album"]?.subsonicList ?? []).compactMap { Self.album($0, server: server.id) }
    }

    public func album(_ id: String) async throws -> [MusicTrack] {
        let answer = try await call("getAlbum", [("id", id)])
        return (answer["album"]?.subsonicOne?["song"]?.subsonicList ?? []).compactMap { Self.track($0, server: server.id) }
    }

    public func playlists() async throws -> [MusicCollection] {
        let answer = try await call("getPlaylists")
        return (answer["playlists"]?.subsonicOne?["playlist"]?.subsonicList ?? []).compactMap { Self.playlist($0, server: server.id) }
    }

    public func playlist(_ id: String) async throws -> [MusicTrack] {
        let answer = try await call("getPlaylist", [("id", id)])
        return (answer["playlist"]?.subsonicOne?["entry"]?.subsonicList ?? []).compactMap { Self.track($0, server: server.id) }
    }

    public struct Results: Sendable {
        public var songs: [MusicTrack] = []
        public var albums: [MusicCollection] = []
        public var artists: [MusicServerArtist] = []
        public init() {}
    }

    public func starred() async throws -> Results {
        Self.results(try await call("getStarred2")["starred2"]?.subsonicOne, server: server.id)
    }

    public func search(_ query: String, songs: Int = 40, albums: Int = 20, artists: Int = 20) async throws -> Results {
        let answer = try await call("search3", [("query", query), ("songCount", String(songs)), ("albumCount", String(albums)), ("artistCount", String(artists))])
        return Self.results(answer["searchResult3"]?.subsonicOne, server: server.id)
    }

    public func randomSongs(_ size: Int = 50) async throws -> [MusicTrack] {
        let answer = try await call("getRandomSongs", [("size", String(size))])
        return (answer["randomSongs"]?.subsonicOne?["song"]?.subsonicList ?? []).compactMap { Self.track($0, server: server.id) }
    }

    /// The song's own entry: its format, for the player's label.
    public func song(_ id: String) async throws -> JSONValue? {
        try await call("getSong", [("id", id)])["song"]?.subsonicOne
    }

    public func star(_ id: String, _ on: Bool) async throws {
        _ = try await call(on ? "star" : "unstar", [("id", id)])
    }

    /// `submission` false says it is playing now; true counts the play (at about half the song).
    public func scrobble(_ id: String, submission: Bool, at time: Date = Date()) async throws {
        _ = try await call("scrobble", [("id", id), ("submission", submission ? "true" : "false"),
                                        ("time", String(Int64(time.timeIntervalSince1970 * 1000)))])
    }

    /// The server's lyrics for the song: OpenSubsonic's structured ones when it has the extension, else the classic
    /// `getLyrics` by artist and title.
    public func lyrics(songID: String, artist: String, title: String) async -> MusicLyrics? {
        if server.lyricsByID, let answer = try? await call("getLyricsBySongId", [("id", songID)]),
           let found = Self.structuredLyrics(answer["lyricsList"]?.subsonicOne, source: server.displayName) {
            return found
        }
        guard !title.isEmpty, let answer = try? await call("getLyrics", [("artist", artist), ("title", title)]) else { return nil }
        return Self.plainLyrics(answer["lyrics"]?.subsonicOne, source: server.displayName)
    }

    // MARK: Reading answers

    /// A server's song as a track. Its song ID is the server's ID and the song's (`MusicServerRef`).
    static func track(_ song: JSONValue, server: String) -> MusicTrack? {
        guard let id = song["id"]?.string, !id.isEmpty, let title = song["title"]?.string ?? song["name"]?.string, !title.isEmpty else { return nil }
        // Video entries a server lists among songs (Subsonic's `isVideo`) play nowhere here.
        if song["isVideo"]?.subsonicBool == true || song["isDir"]?.subsonicBool == true { return nil }
        let named = (song["artists"]?.subsonicList ?? []).compactMap { $0["name"]?.string }.filter { !$0.isEmpty }
        let artists = named.isEmpty ? (song["artist"]?.string).map { [$0] } ?? [] : named
        var track = MusicTrack(platform: .server, songID: MusicServerRef.encode(server: server, id: id), title: title, artists: artists,
                               album: song["album"]?.string, duration: song["duration"]?.double,
                               artwork: song["coverArt"]?.string.flatMap { MusicOwnArtwork.server(server, cover: $0) })
        track.year = song["year"]?.int.flatMap { $0 > 0 ? $0 : nil }
        if let album = song["albumId"]?.string, !album.isEmpty { track.albumIDs = [.server: MusicServerRef.encode(server: server, id: album)] }
        return track
    }

    static func album(_ album: JSONValue, server: String) -> MusicCollection? {
        guard let id = album["id"]?.string, !id.isEmpty, let title = album["name"]?.string ?? album["title"]?.string, !title.isEmpty else { return nil }
        return MusicCollection(kind: .album, platform: .server, collectionID: MusicServerRef.encode(server: server, id: id), title: title,
                               subtitle: album["displayArtist"]?.string ?? album["artist"]?.string,
                               artwork: album["coverArt"]?.string.flatMap { MusicOwnArtwork.server(server, cover: $0) },
                               trackCount: album["songCount"]?.int, year: album["year"]?.int.flatMap { $0 > 0 ? String($0) : nil })
    }

    static func playlist(_ list: JSONValue, server: String) -> MusicCollection? {
        guard let id = list["id"]?.string, !id.isEmpty, let title = list["name"]?.string, !title.isEmpty else { return nil }
        return MusicCollection(kind: .playlist, platform: .server, collectionID: MusicServerRef.encode(server: server, id: id), title: title,
                               subtitle: list["owner"]?.string, artwork: list["coverArt"]?.string.flatMap { MusicOwnArtwork.server(server, cover: $0) },
                               trackCount: list["songCount"]?.int)
    }

    static func artist(_ artist: JSONValue, server: String) -> MusicServerArtist? {
        guard let id = artist["id"]?.string, !id.isEmpty, let name = artist["name"]?.string, !name.isEmpty else { return nil }
        return MusicServerArtist(id: id, name: name, albumCount: artist["albumCount"]?.int,
                                 artwork: artist["coverArt"]?.string.flatMap { MusicOwnArtwork.server(server, cover: $0) })
    }

    /// `getArtists`: an index of letters, each with its artists, in the server's order.
    static func artists(_ answer: JSONValue, server: String) -> [MusicServerArtist] {
        (answer["artists"]?.subsonicOne?["index"]?.subsonicList ?? []).flatMap { ($0["artist"]?.subsonicList ?? []).compactMap { artist($0, server: server) } }
    }

    static func results(_ answer: JSONValue?, server: String) -> Results {
        var results = Results()
        results.songs = (answer?["song"]?.subsonicList ?? []).compactMap { track($0, server: server) }
        results.albums = (answer?["album"]?.subsonicList ?? []).compactMap { album($0, server: server) }
        results.artists = (answer?["artist"]?.subsonicList ?? []).compactMap { artist($0, server: server) }
        return results
    }

    /// OpenSubsonic's `lyricsList`: the first synced entry, else the first; written as LRC and read like any lyrics.
    static func structuredLyrics(_ list: JSONValue?, source: String) -> MusicLyrics? {
        let entries = list?["structuredLyrics"]?.subsonicList ?? []
        guard let entry = entries.first(where: { $0["synced"]?.subsonicBool == true }) ?? entries.first else { return nil }
        let lines = entry["line"]?.subsonicList ?? []
        let synced = entry["synced"]?.subsonicBool == true
        // `offset` (ms) moves every line: positive shows them later. The server may send
        // numbers as text, including non-finite or out-of-range values.
        func milliseconds(_ value: Double) -> Int? {
            guard value.isFinite else { return nil }
            return Int(exactly: value.rounded(.towardZero))
        }
        var offset = 0.0
        if synced, let field = entry["offset"], field != .null {
            // A bad offset affects every timestamp; leave the existing lyrics fallback in charge.
            guard let value = field.double, milliseconds(value) != nil else { return nil }
            offset = value
        }
        let text = lines.compactMap { line -> String? in
            let value = line["value"]?.string ?? ""
            guard synced else { return value }
            // Don't give a malformed line a made-up time; keep the other valid lines.
            guard let start = line["start"]?.double, milliseconds(start) != nil,
                  let adjusted = milliseconds(start + offset) else { return nil }
            let ms = max(0, adjusted)
            // LRC accepts at most three minute digits; larger values cannot be round-tripped.
            guard ms / 60_000 <= 999 else { return nil }
            return String(format: "[%02d:%02d.%02d]", ms / 60_000, ms / 1000 % 60, ms / 10 % 100) + value
        }.joined(separator: "\n")
        guard var lyrics = MusicLyrics.parse(text, platform: .server) else { return nil }
        lyrics.sourceName = source
        return lyrics
    }

    static func plainLyrics(_ lyrics: JSONValue?, source: String) -> MusicLyrics? {
        guard let text = lyrics?["value"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              var parsed = MusicLyrics.parse(text, platform: .server) else { return nil }
        parsed.sourceName = source
        return parsed
    }

    /// The format a song's entry gives, as the player labels it: suffix, sample rate, bit depth, bit rate.
    static func format(_ song: JSONValue?, quality: MusicServerQuality) -> MusicAudioFormat {
        if let bitrate = quality.bitrate { return MusicAudioFormat(codec: .mp3, bitrate: bitrate) }
        let codec = MusicOwnPlayback.codec(suffix: song?["suffix"]?.string ?? "")
        let depth = song?["bitDepth"]?.int.flatMap { $0 > 0 ? $0 : nil }
        return MusicAudioFormat(codec: codec, sampleRate: song?["samplingRate"]?.int.flatMap { $0 > 0 ? $0 : nil },
                                bitDepth: codec.isLossless ? depth : nil, bitrate: codec.isLossless ? nil : song?["bitRate"]?.int.flatMap { $0 > 0 ? $0 : nil })
    }
}

/// A server's item ID in a catalog ID: the server's ID, a slash, the item's own ID (which servers make of anything).
public enum MusicServerRef {
    public static func encode(server: String, id: String) -> String { server + "/" + id }
    public static func decode(_ value: String) -> (server: String, id: String)? {
        guard let slash = value.firstIndex(of: "/") else { return nil }
        let server = String(value[..<slash]), id = String(value[value.index(after: slash)...])
        return server.isEmpty || id.isEmpty ? nil : (server, id)
    }
}

/// When a play counts (#4817): at half the song, or four minutes into a long one, as Last.fm counts plays.
public enum MusicServerScrobble {
    public static func isDue(position: Double, duration: Double?) -> Bool {
        guard position.isFinite, position > 0 else { return false }
        guard let duration, duration > 0 else { return position >= 240 }
        return position >= min(duration / 2, 240)
    }
}

/// Liked Songs and a server's starred songs kept as one (#4817). `known` is what the server had starred when last
/// asked, so a change on either side since then can be told from one on the other: starred elsewhere since is liked
/// here, unstarred elsewhere is unliked here, and a like here that didn't reach the server is sent again.
/// A sync never unstars: a starred song missing from Liked Songs may be another profile's, or Liked Songs from
/// before a reset, and unliking here is sent the moment it happens (`MusicServerLibrary.setStarred`).
public enum MusicServerStars {
    public struct Plan: Equatable, Sendable {
        public var likeHere: Set<String> = []
        public var unlikeHere: Set<String> = []
        public var star: Set<String> = []
        /// What the server has starred once the plan is carried out.
        public var known: Set<String> = []
    }

    public static func reconcile(server: Set<String>, liked: Set<String>, known: Set<String>) -> Plan {
        var plan = Plan()
        for id in server.subtracting(liked) where !known.contains(id) { plan.likeHere.insert(id) }
        for id in liked.subtracting(server) {
            if known.contains(id) { plan.unlikeHere.insert(id) } else { plan.star.insert(id) }
        }
        plan.known = server.union(plan.star)
        return plan
    }
}

extension JSONValue {
    /// A Subsonic list: JSON gives an array (or, from some servers, one object for one item); XML gives elements.
    var subsonicList: [JSONValue] {
        switch self {
        case .array(let items): items
        case .object: [self]
        default: []
        }
    }
    /// A Subsonic object, which XML reads as a one-element list.
    var subsonicOne: JSONValue? {
        switch self {
        case .object: self
        case .array(let items): items.first
        default: nil
        }
    }
    var subsonicBool: Bool? {
        switch self {
        case .bool(let value): value
        case .string(let text): text == "true" ? true : text == "false" ? false : nil
        case .number(let value): value != 0
        default: nil
        }
    }
}

/// Subsonic's XML answer in the JSON answer's shape: an element's attributes are its fields, its child elements
/// lists by name, and text content `value` (as `getLyrics` has it).
enum SubsonicXML {
    static func parse(_ data: Data) -> JSONValue? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else { return nil }
        return root
    }

    private final class Reader: NSObject, XMLParserDelegate {
        struct Element { var fields: [String: JSONValue]; var children: [String: [JSONValue]] = [:]; var order: [String] = []; var text = "" }
        var stack: [(name: String, element: Element)] = []
        var root: JSONValue?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            stack.append((name, Element(fields: attributes.mapValues { JSONValue.string($0) })))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            stack[stack.count - 1].element.text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let (name, element) = stack.popLast() else { return }
            var fields = element.fields
            for (child, items) in element.children { fields[child] = .array(items) }
            let text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { fields["value"] = .string(element.text) }
            let value = JSONValue.object(fields)
            if stack.isEmpty { root = value; return }
            stack[stack.count - 1].element.children[name, default: []].append(value)
        }
    }
}
