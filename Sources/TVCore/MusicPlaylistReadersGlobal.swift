import Foundation

// Apple Music, Spotify and YouTube playlists, read from the same public pages and APIs their web players use, without
// an account (checked 2026-12-08). None of these is a catalog the app plays from: their songs are matched by name.

extension MusicPlaylistReader {
    // MARK: Apple Music

    /// Through the yingxia-music Worker (all songs, with its MusicKit key), else the playlist's web page, whose server
    /// data lists the first 100 songs.
    func readAppleMusic(_ id: String, storefront: String, page: URL) async throws -> MusicImportedPlaylist {
        if let found = try? await appleMusicFromWorker(id, storefront: storefront), !found.songs.isEmpty { return found }
        var address = page
        if address.host?.lowercased() != "music.apple.com" || !address.path.contains(id) {
            address = URL(string: "https://music.apple.com/\(storefront)/playlist/\(id)")!
        }
        let response = try await get(address, agent: Self.safariAgent)
        // A playlist missing in the storefront sends the browser to the storefront's front page.
        if let final = response.url, !final.path.contains(id) { throw MusicPlaylistImportError.notFound }
        guard let playlist = Self.appleMusicPage(String(decoding: response.body, as: UTF8.self)) else { throw MusicPlaylistImportError.notFound }
        return playlist
    }

    static let safariAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    func appleMusicFromWorker(_ id: String, storefront: String) async throws -> MusicImportedPlaylist? {
        var components = URLComponents(url: appleMusicEndpoint.appending(path: "playlist"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "storefront", value: storefront)]
        let json = try await json(components.url!)
        guard let list = json["playlist"], list.object != nil else { return nil }
        let songs: [MusicImportSong] = (list["tracks"]?.array ?? []).compactMap { song in
            guard let title = song["title"]?.string, !title.isEmpty else { return nil }
            let artists = song["artists"]?.array?.compactMap(\.string) ?? song["artist"]?.string.map { [$0] } ?? []
            return MusicImportSong(title: title, artists: artists, album: song["album"]?.string, duration: song["duration"]?.double)
        }
        return MusicImportedPlaylist(service: .appleMusic, name: list["name"]?.string ?? "",
                                     cover: AppleMusicCatalog.artwork(list["artwork"]?.string, side: 600), owner: list["curator"]?.string,
                                     songs: songs, total: list["trackCount"]?.int)
    }

    /// The playlist in an Apple Music web page's `serialized-server-data`: its header and its track list.
    static func appleMusicPage(_ page: String) -> MusicImportedPlaylist? {
        guard let start = page.range(of: #"id="serialized-server-data">"#),
              let end = page.range(of: "</script>", range: start.upperBound..<page.endIndex),
              let json = try? JSONDecoder().decode(JSONValue.self, from: Data(page[start.upperBound..<end.lowerBound].utf8)) else { return nil }
        let sections = json["data"]?.array?.first?[path: "data", "sections"]?.array ?? json[path: "data", "sections"]?.array ?? []
        guard let header = sections.first(where: { $0["itemKind"]?.string == "containerDetailHeaderLockup" })?["items"]?.array?.first,
              let name = header["title"]?.string else { return nil }
        let songs: [MusicImportSong] = sections.filter { $0["itemKind"]?.string == "trackLockup" }.flatMap { $0["items"]?.array ?? [] }.compactMap { item in
            guard let title = item["title"]?.string, !title.isEmpty else { return nil }
            let artist = item["artistName"]?.string ?? item["subtitleLinks"]?.array?.first?["title"]?.string ?? ""
            return MusicImportSong(title: title, artists: appleArtists(artist), album: item["tertiaryLinks"]?.array?.first?["title"]?.string,
                                   duration: item["duration"]?.double.map { $0 / 1000 })
        }
        return MusicImportedPlaylist(service: .appleMusic, name: name, cover: appleArtwork(header[path: "artwork", "dictionary", "url"]?.string),
                                     owner: header["subtitleLinks"]?.array?.first?["title"]?.string, songs: songs, total: header["trackCount"]?.int)
    }

    /// Apple joins several artists in one name: "A & B", "A, B & C".
    static func appleArtists(_ name: String) -> [String] {
        name.replacingOccurrences(of: #"\s*(?:&|,|，|、)\s*"#, with: "\u{1F}", options: .regularExpression)
            .components(separatedBy: "\u{1F}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// An Apple artwork template ("…/{w}x{h}{c}.{f}") at 600 pixels.
    static func appleArtwork(_ template: String?) -> URL? {
        AppleMusicCatalog.artwork(template?.replacingOccurrences(of: "{c}", with: "bb"), side: 600)
    }

    // MARK: Spotify

    /// The playlist's embed page, which lists its first 100 songs: the rest need Spotify's own API and a developer key.
    func readSpotify(_ id: String) async throws -> MusicImportedPlaylist {
        let response = try await get(URL(string: "https://open.spotify.com/embed/playlist/\(id)")!, agent: Self.safariAgent)
        let page = String(decoding: response.body, as: UTF8.self)
        guard let playlist = Self.spotifyEmbed(page) else {
            // Spotify answers 451 inside the page where it isn't offered.
            if page.contains("\"status\":451") { throw MusicPlaylistImportError.failed(L10n.text("Spotify isn't available in this country or region.")) }
            throw MusicPlaylistImportError.notFound
        }
        return playlist
    }

    static let spotifyEmbedLimit = 100

    static func spotifyEmbed(_ page: String) -> MusicImportedPlaylist? {
        guard let data = embeddedJSON(in: page, after: #"id="__NEXT_DATA__""#),
              let entity = data[path: "props", "pageProps", "state", "data", "entity"], let name = entity["name"]?.string ?? entity["title"]?.string else { return nil }
        let tracks = entity["trackList"]?.array ?? []
        let songs: [MusicImportSong] = tracks.compactMap { item in
            guard let title = item["title"]?.string, !title.isEmpty else { return nil }
            let artists = (item["subtitle"]?.string ?? "").components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return MusicImportSong(title: title, artists: artists, duration: item["duration"]?.double.map { $0 / 1000 })
        }
        let cover = entity[path: "coverArt", "sources"]?.array?.compactMap { $0["url"]?.string }.first
        // The page never says how long the playlist is: a full page may be only the start. Judged by the
        // raw list, not the songs kept: title-less tracks (unavailable, local files) are dropped above,
        // and a full page short of them read as a whole 97-song playlist, notice and all (#5799).
        return MusicImportedPlaylist(service: .spotify, name: name, cover: cover.flatMap(URL.init(string:)), owner: entity["subtitle"]?.string,
                                     songs: songs, total: tracks.count >= spotifyEmbedLimit ? nil : songs.count)
    }

    // MARK: YouTube Music

    /// YouTube Music's web API, as its site asks it: no key or account for a public playlist, 100 songs a request.
    func readYouTube(_ id: String) async throws -> MusicImportedPlaylist {
        let endpoint = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false")!
        let headers = ["Origin": "https://music.youtube.com", "Referer": "https://music.youtube.com/"]
        func ask(_ fields: [String: Any]) async throws -> JSONValue {
            var body = fields
            body["context"] = ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20251201.01.00", "hl": "en"]]
            return try await postJSON(endpoint, body: try JSONSerialization.data(withJSONObject: body), agent: Self.safariAgent, headers: headers)
        }
        let first = try await ask(["browseId": id.hasPrefix("VL") ? id : "VL" + id])
        guard var playlist = Self.youTubePage(first) else { throw MusicPlaylistImportError.notFound }
        var token = Self.youTubeContinuation(first)
        var pages = 0
        while let next = token, playlist.songs.count < limit, pages < 60 {
            try Task.checkCancellation()
            let json = try await ask(["continuation": next])
            let more = Self.youTubeSongs(json)
            if more.isEmpty { break }
            playlist.songs += more
            token = Self.youTubeContinuation(json)
            pages += 1
        }
        return playlist
    }

    static func youTubePage(_ json: JSONValue) -> MusicImportedPlaylist? {
        let header = first("musicResponsiveHeaderRenderer", in: json) ?? first("musicDetailHeaderRenderer", in: json)
        guard let header, let name = runs(header["title"]), !name.isEmpty else { return nil }
        let counts = [header["secondSubtitle"], header["subtitle"]].compactMap { runs($0) }.joined(separator: " ")
        let total = counts.range(of: #"([\d,]+)\s*(?:tracks?|songs?|videos?)"#, options: .regularExpression)
            .flatMap { Int(counts[$0].filter(\.isNumber)) }
        let thumbnails = first("musicThumbnailRenderer", in: header)?[path: "thumbnail", "thumbnails"]?.array ?? []
        let owner = header["straplineTextOne"].flatMap(runs)
        return MusicImportedPlaylist(service: .youtube, name: name, cover: thumbnails.last?["url"]?.string.flatMap(URL.init(string:)), owner: owner,
                                     songs: youTubeSongs(json), total: total)
    }

    static func youTubeSongs(_ json: JSONValue) -> [MusicImportSong] {
        // A playlist's own songs are on its shelf; an owner's page adds a shelf of suggestions after it.
        all("musicResponsiveListItemRenderer", in: first("musicPlaylistShelfRenderer", in: json) ?? json).compactMap { item in
            let columns = (item["flexColumns"]?.array ?? []).map { $0[path: "musicResponsiveListItemFlexColumnRenderer", "text"] }
            guard let raw = columns.first.flatMap({ runs($0) }), !raw.isEmpty else { return nil }
            let byline = columns.count > 1 ? (columns[1]?["runs"]?.array ?? []) : []
            // The artists link to artist pages; a video's uploader links to a channel.
            var artists = byline.filter { $0[path: "navigationEndpoint", "browseEndpoint"] != nil }.compactMap { $0["text"]?.string }
            if artists.isEmpty { artists = byline.compactMap { $0["text"]?.string }.filter { ![" & ", ", ", " • ", " · "].contains($0) } }
            let album = columns.count > 2 ? columns[2].flatMap { runs($0) } : nil
            let length = (item["fixedColumns"]?.array?.first).flatMap { runs($0[path: "musicResponsiveListItemFixedColumnRenderer", "text"]) }
            let firstColumn = columns.first ?? nil
            let type = firstColumn?["runs"]?.array?.first?[path: "navigationEndpoint", "watchEndpoint", "watchEndpointMusicSupportedConfigs",
                                                              "watchEndpointMusicConfig", "musicVideoType"]?.string
            var title = raw
            // Songs ("ATV") carry clean names; music videos and uploads carry the video's title.
            if type != "MUSIC_VIDEO_TYPE_ATV" {
                let cleaned = cleanVideoTitle(raw, channel: artists.first ?? "")
                title = cleaned.title
                if let artist = cleaned.artist { artists = MusicPlaylistText.split(artist) }
            }
            artists = artists.map { channelName($0) }.filter { !$0.isEmpty }
            return MusicImportSong(title: title, artists: artists, album: album.flatMap { $0.isEmpty ? nil : $0 }, duration: seconds(length))
        }
    }

    /// Words in a video title's brackets that describe the video, not the song.
    static let videoWords = ["official", "video", "audio", "lyric", "lyrics", "visualizer", "mv", "m/v", "hd", "4k", "hq", "color coded",
                             "官方", "歌词", "歌詞", "动态", "動態", "高音质", "高音質", "完整版", "公式"]

    /// "Artist - Song (Official Music Video)" as the song and its artist: bracketed video words go, and the part
    /// before " - " is the artist when there is one.
    static func cleanVideoTitle(_ title: String, channel: String) -> (title: String, artist: String?) {
        var text = title
        let bracket = try! NSRegularExpression(pattern: #"\s*[\(\[（【「]([^\)\]）】」]*)[\)\]）】」]"#)
        for match in bracket.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let inner = Range(match.range(at: 1), in: text), let whole = Range(match.range, in: text) else { continue }
            let words = text[inner].lowercased()
            if videoWords.contains(where: { words.range(of: $0, options: .caseInsensitive) != nil }) { text.removeSubrange(whole) }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        for separator in [" - ", " – ", " — ", " | "] {
            guard let range = text.range(of: separator) else { continue }
            let left = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty else { continue }
            // "Song | Artist" when the channel's name is on the right.
            if separator == " | " || MusicMatching.normalize(right) == MusicMatching.normalize(channelName(channel)) { return (left, right) }
            return (right, left)
        }
        return (text, nil)
    }

    /// "Artist - Topic", "ArtistVEVO", "Artist Official": the artist.
    static func channelName(_ name: String) -> String {
        var text = name
        for suffix in [" - Topic", "VEVO", " Official", " official", "官方頻道", "官方频道", "官方"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func youTubeContinuation(_ json: JSONValue) -> String? {
        first("continuationCommand", in: json)?["token"]?.string ?? first("nextContinuationData", in: json)?["continuation"]?.string
    }

    /// A text's runs joined.
    static func runs(_ text: JSONValue?) -> String? {
        guard let parts = text?["runs"]?.array else { return text?["simpleText"]?.string }
        return parts.compactMap { $0["text"]?.string }.joined()
    }

    /// The first value under `key`, depth first.
    static func first(_ key: String, in json: JSONValue) -> JSONValue? {
        switch json {
        case .object(let object):
            if let value = object[key] { return value }
            for value in object.values { if let found = first(key, in: value) { return found } }
            return nil
        case .array(let values):
            for value in values { if let found = first(key, in: value) { return found } }
            return nil
        default: return nil
        }
    }

    /// Every value under `key`, in document order.
    static func all(_ key: String, in json: JSONValue) -> [JSONValue] {
        var found: [JSONValue] = []
        func walk(_ value: JSONValue) {
            switch value {
            case .object(let object):
                if let match = object[key] { found.append(match); return }
                // Dictionaries have no order, but the lists inside them do; a renderer's fields hold one list each.
                for key in object.keys.sorted() { walk(object[key]!) }
            case .array(let values): values.forEach(walk)
            default: break
            }
        }
        walk(json)
        return found
    }
}
