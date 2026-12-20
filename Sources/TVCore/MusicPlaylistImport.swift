import Foundation

/// One song of a playlist being imported, as its source lists it.
public struct MusicImportSong: Identifiable, Hashable, Sendable {
    /// Its place in the playlist, from 0.
    public var id: Int
    public var title: String
    public var artists: [String]
    public var album: String?
    /// Seconds.
    public var duration: Double?
    /// The catalog's own entry, for a playlist from a catalog the app plays from (NetEase, QQ Music, Kuwo, Migu): it
    /// plays as it is.
    public var track: MusicTrack?
    /// Typed as "a - b": which of the two is the song is not known.
    public var unordered: Bool

    public init(id: Int = 0, title: String, artists: [String], album: String? = nil, duration: Double? = nil,
                track: MusicTrack? = nil, unordered: Bool = false) {
        self.id = id; self.title = title; self.artists = artists.filter { !$0.isEmpty }
        self.album = album.flatMap { $0.isEmpty ? nil : $0 }; self.duration = duration.flatMap { $0 > 0 ? $0 : nil }
        self.track = track; self.unordered = unordered
    }

    /// A catalog song as the playlist lists it.
    init(_ track: MusicTrack) {
        self.init(title: track.title, artists: track.artists, album: track.album, duration: track.duration, track: track)
    }

    public var artistLine: String { artists.joined(separator: " / ") }
}

/// A playlist read from a link or a pasted list, before its songs are matched.
public struct MusicImportedPlaylist: Sendable {
    public var service: MusicPlaylistService
    /// Empty for a pasted list.
    public var name: String
    public var cover: URL?
    public var owner: String?
    public var songs: [MusicImportSong]
    /// How many songs the source says it has; more than were read when only part could be.
    public var total: Int?

    public init(service: MusicPlaylistService, name: String, cover: URL? = nil, owner: String? = nil, songs: [MusicImportSong], total: Int? = nil) {
        self.service = service; self.name = name; self.cover = cover; self.owner = owner; self.songs = songs; self.total = total
    }

    /// Songs the source lists that were not read: past the import limit, or past what the service shows without an account.
    public var unread: Int { max(0, (total ?? songs.count) - songs.count) }
}

public enum MusicPlaylistImportError: Error, Equatable, LocalizedError, Sendable {
    /// A link, but not to a playlist this app reads.
    case unrecognized
    /// The service has no such playlist, or keeps it private.
    case notFound
    /// The playlist or list holds no songs.
    case empty
    /// The service didn't answer, or answered something else.
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unrecognized: L10n.text("This isn't a playlist link Yingxia can read. Paste a playlist's share link, or a list of songs.")
        case .notFound: L10n.text("The playlist wasn't found. Check that it is public, then try again.")
        case .empty: L10n.text("No songs were found to import.")
        case .failed(let detail): L10n.text("The playlist couldn't be read: %@", detail)
        }
    }

    init(_ error: Error) {
        if let error = error as? MusicPlaylistImportError { self = error; return }
        if let error = error as? MusicProviderError { self = .failed(error.localizedDescription); return }
        self = .failed(error.localizedDescription)
    }
}

/// Reads a playlist from a link or a pasted list. The services' own formats are in MusicPlaylistReaders*.swift.
public struct MusicPlaylistReader: Sendable {
    /// The most songs one import keeps. Playlists live in user defaults beside the favorites, which Apple TV keeps small.
    public static var songLimit: Int {
        #if os(tvOS)
        1000
        #else
        3000
        #endif
    }
    static let timeout: TimeInterval = 15
    static let pageLimit = 6_000_000
    static let phoneAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    let transport: MusicTransport
    let limit: Int
    let appleMusicEndpoint: URL

    public init(transport: MusicTransport = URLSessionMusicTransport(), limit: Int = MusicPlaylistReader.songLimit,
                appleMusicEndpoint: URL = AppleMusicCatalog.endpoint) {
        self.transport = transport; self.limit = max(1, limit); self.appleMusicEndpoint = appleMusicEndpoint
    }

    /// A playlist from what was pasted: a link (or share text holding one), else a list of songs.
    public func read(_ input: String) async throws -> MusicImportedPlaylist {
        if let link = MusicPlaylistLinks.find(in: input) { return try await read(link) }
        if MusicPlaylistLinks.hasLink(input) { throw MusicPlaylistImportError.unrecognized }
        let songs = MusicPlaylistText.songs(from: input, limit: limit)
        guard !songs.isEmpty else { throw MusicPlaylistImportError.empty }
        return MusicImportedPlaylist(service: .text, name: "", songs: songs, total: songs.count)
    }

    public func read(_ link: MusicPlaylistLink) async throws -> MusicImportedPlaylist {
        do {
            let link = link.isShort ? try await open(link) : link
            var playlist: MusicImportedPlaylist
            switch link.service {
            case .netease: playlist = try await readNetease(link.id)
            case .qq: playlist = try await readQQ(link.id)
            case .kugou: playlist = try await readKugou(link.id)
            case .kuwo: playlist = try await readKuwo(link.id)
            case .migu: playlist = try await readMigu(link.id)
            case .qishui: playlist = try await readQishui(link.id)
            case .appleMusic: playlist = try await readAppleMusic(link.id, storefront: link.storefront ?? "us", page: link.url)
            case .spotify: playlist = try await readSpotify(link.id)
            case .youtube: playlist = try await readYouTube(link.id)
            case .yingxia: playlist = try await readYingxia(link.id)
            case .text: throw MusicPlaylistImportError.unrecognized
            }
            playlist.songs = Array(playlist.songs.prefix(limit)).enumerated().map { index, song in
                var song = song; song.id = index; return song
            }
            playlist.name = MusicText.plain(playlist.name)
            guard !playlist.songs.isEmpty else { throw MusicPlaylistImportError.empty }
            return playlist
        } catch {
            if Task.isCancelled || MusicProviderError(error) == .cancelled { throw CancellationError() }
            throw MusicPlaylistImportError(error)
        }
    }

    /// A short link opened: where it leads, or the playlist link its page names.
    func open(_ link: MusicPlaylistLink) async throws -> MusicPlaylistLink {
        let response = try await get(link.url, agent: Self.phoneAgent, limit: 1_500_000)
        if let final = response.url, let found = MusicPlaylistLinks.parse(final), !found.isShort, found.service == link.service { return found }
        let page = String(decoding: response.body, as: UTF8.self)
        if link.service == .kugou, let id = Self.kugouID(inPage: page) { return MusicPlaylistLink(service: .kugou, id: id, url: response.url ?? link.url) }
        // A page that sends the browser on with script, or names the playlist's address in it.
        let unescaped = page.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\u0026", with: "&").replacingOccurrences(of: "&amp;", with: "&")
        for url in MusicPlaylistLinks.urls(in: unescaped) {
            if let found = MusicPlaylistLinks.parse(url), !found.isShort, found.service == link.service { return found }
        }
        throw MusicPlaylistImportError.notFound
    }

    // MARK: - Requests

    func json(_ url: URL, agent: String = MusicHTTP.userAgent, headers: [String: String] = [:]) async throws -> JSONValue {
        try Self.decode(try await get(url, agent: agent, headers: headers))
    }

    func postJSON(_ url: URL, body: Data, agent: String = MusicHTTP.userAgent, headers: [String: String] = [:]) async throws -> JSONValue {
        var request = MusicHTTP.request(url, timeout: Self.timeout, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a })
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.httpMethod = "POST"
        request.httpBody = body
        return try Self.decode(try await send(request))
    }

    /// A long playlist's page may be several megabytes, more than the catalogs' JSON limit; a missing playlist is a
    /// 404, not a broken answer.
    func get(_ url: URL, agent: String = MusicHTTP.userAgent, headers: [String: String] = [:], limit: Int = pageLimit) async throws -> MusicHTTPResponse {
        var request = MusicHTTP.request(url, timeout: Self.timeout, headers: headers)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        return try await send(request, limit: limit)
    }

    private func send(_ request: URLRequest, limit: Int = pageLimit) async throws -> MusicHTTPResponse {
        let transport = self.transport
        let response = try await MusicHTTP.withTimeout(Self.timeout) { try await transport.send(request, limit: limit) }
        switch response.status {
        case 200..<300:
            if response.truncated { throw MusicProviderError.invalidResponse("answer too large") }
            return response
        case 404, 410: throw MusicPlaylistImportError.notFound
        case 429: throw MusicProviderError.rateLimited(until: response.retryAfter())
        default: throw MusicProviderError.invalidResponse("HTTP \(response.status)")
        }
    }

    private static func decode(_ response: MusicHTTPResponse) throws -> JSONValue {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: response.body) else { throw MusicProviderError.invalidResponse("not JSON") }
        return value
    }

    /// "3:52", "1:02:03" or "00:04:30" in seconds.
    static func seconds(_ text: String?) -> Double? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let value = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return value > 0 ? value : nil
    }

    /// The JSON value a page's script assigns or embeds, from the first `{` after `marker`, read as JSON to its
    /// matching brace (never evaluated).
    static func embeddedJSON(in page: String, after marker: String) -> JSONValue? {
        guard let found = page.range(of: marker), let start = page[found.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        var end: String.Index?
        for index in page[start...].indices {
            let character = page[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            if character == "\"" { inString = true }
            else if character == "{" { depth += 1 }
            else if character == "}" { depth -= 1; if depth == 0 { end = index; break } }
        }
        guard let end else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: Data(page[start...end].utf8))
    }
}

/// A list of songs typed or pasted: one per line, as "song - artist", "song by artist", tab-separated columns copied
/// from a music app, or a numbered track list with lengths. On Apple TV, where the keyboard has one line, ";" separates.
public enum MusicPlaylistText {
    public static func songs(from text: String, limit: Int = MusicPlaylistReader.songLimit) -> [MusicImportSong] {
        var lines = text.components(separatedBy: .newlines)
        if lines.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count == 1 {
            lines = lines.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ";；")) }
        }
        var songs: [MusicImportSong] = []
        for line in lines {
            guard songs.count < limit, var song = parse(line) else { continue }
            song.id = songs.count
            songs.append(song)
        }
        return songs
    }

    private static let numbering = try! NSRegularExpression(pattern: #"^\s*(?:#\s*)?\d{1,4}\s*(?:[.、)）:：]\s*|\t)"#)
    private static let trailingLength = try! NSRegularExpression(pattern: #"[\s\t]*[\(\[（]?(\d{1,2}:\d{2}(?::\d{2})?)[\)\]）]?\s*$"#)
    private static let chineseTitle = try! NSRegularExpression(pattern: #"《([^》]+)》"#)
    private static let separators = [" - ", " – ", " — ", " ― ", " / ", " | ", "－"]
    /// Chinese lists often join song and artist with a bare dash ("晴天-周杰伦"); in Latin titles it is part of the name ("Anti-Hero").
    private static let tightSeparators = [" -", "- ", "-", "—", "–"]

    /// One line as a song, or nil for a blank line, a heading or a link.
    static func parse(_ raw: String) -> MusicImportSong? {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.lowercased().contains("http") else { return nil }
        line = numbering.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
        var duration: Double?
        if let match = trailingLength.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let range = Range(match.range, in: line), let value = Range(match.range(at: 1), in: line), range.lowerBound != line.startIndex {
            duration = MusicPlaylistReader.seconds(String(line[value]))
            line = String(line[..<range.lowerBound])
        }
        line = line.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        // Columns copied from a music app's song list: title, artist, album, length.
        let columns = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if columns.count >= 2 {
            let lengths = columns.compactMap { MusicPlaylistReader.seconds($0) }
            let text = columns.filter { MusicPlaylistReader.seconds($0) == nil }
            guard let title = text.first else { return nil }
            let heading = ["title", "name", "song", "歌曲", "歌名", "标题", "曲名", "名称"]
            if heading.contains(title.lowercased()) { return nil }
            return MusicImportSong(title: title, artists: text.count > 1 ? split(text[1]) : [], album: text.count > 2 ? text[2] : nil,
                                   duration: duration ?? lengths.first)
        }
        // 《晴天》周杰伦, 周杰伦《晴天》
        if let match = chineseTitle.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), let title = Range(match.range(at: 1), in: line),
           let whole = Range(match.range, in: line) {
            let rest = (line[..<whole.lowerBound] + " " + line[whole.upperBound...]).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "-–—:：")))
            return MusicImportSong(title: String(line[title]), artists: rest.isEmpty ? [] : split(rest), duration: duration)
        }
        let han = line.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        for separator in separators + (han ? tightSeparators : []) {
            guard let range = line.range(of: separator) else { continue }
            let left = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty else { continue }
            return MusicImportSong(title: left, artists: split(right), duration: duration, unordered: true)
        }
        if let range = line.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            let left = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty { return MusicImportSong(title: left, artists: split(right), duration: duration) }
        }
        return MusicImportSong(title: line, artists: [], duration: duration)
    }

    /// "A & B", "A, B", "A、B", "A / B", "A feat. B": the artists one by one.
    public static func split(_ artists: String) -> [String] {
        let pattern = #"\s*(?:&|,|，|、|/|／|;|\s+x\s+|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+|\s+with\s+|\s+and\s+)\s*"#
        return artists.replacingOccurrences(of: pattern, with: "\u{1F}", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: "\u{1F}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
