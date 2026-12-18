import Foundation

/// A song's music video: an MP4 the video player opens, for singing along on a TV (#3715).
public struct MusicVideo: Hashable, Sendable {
    public let url: URL
    /// "720p", for the player's title line; nil when the catalog didn't say.
    public let quality: String?
    public init(url: URL, quality: String? = nil) { self.url = url; self.quality = quality }
}

/// One music video as a catalog lists it on a shelf, before its playable address is asked for.
public struct MusicVideoListing: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let artwork: URL?
    public init(id: String, title: String, artist: String, artwork: URL? = nil) {
        self.id = id; self.title = title; self.artist = artist; self.artwork = artwork
    }
}

/// Finds a song's music video in the catalogs that list one. A NetEase song asks NetEase first: its own
/// entry names the MV, and that copy carries no other catalog's watermark. NetEase sometimes answers a
/// verification challenge instead, and its older MVs may only reach 480p, so QQ Music is the fallback:
/// it names an MV for many songs and hands out its MP4 addresses without signing in, up to 720p, from
/// the song's own QQ entry when it has one, else the same recording found by a search. Answers are kept
/// for an hour (the addresses last a day), "none" too, so Now Playing can ask for every song it plays.
public actor MusicVideoFinder {
    public static let shared = MusicVideoFinder()
    private let transport: MusicTransport
    private var answers: [String: (video: MusicVideo?, date: Date)] = [:]
    static let timeout: TimeInterval = 6
    static let endpoint = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!

    public init(transport: MusicTransport = URLSessionMusicTransport()) { self.transport = transport }

    /// The song's music video, or nil when no catalog lists one (or none answered). Never for a source's episode.
    public func video(for track: MusicTrack) async -> MusicVideo? {
        guard track.source == nil else { return nil }
        if let answer = answers[track.id], Date().timeIntervalSince(answer.date) < 3600 { return answer.video }
        let video = await find(track)
        guard !Task.isCancelled else { return nil }
        answers[track.id] = (video, Date())
        if answers.count > 200, let oldest = answers.min(by: { $0.value.date < $1.value.date })?.key { answers[oldest] = nil }
        return video
    }

    /// The answer already found for the song, without asking.
    public func known(_ track: MusicTrack) -> MusicVideo?? {
        guard let answer = answers[track.id], Date().timeIntervalSince(answer.date) < 3600 else { return nil }
        return .some(answer.video)
    }

    /// NetEase's newest music videos, for the Music page's shelf. Empty when NetEase doesn't answer:
    /// a shelf that can't load leaves no hole in the page.
    public func latest(limit: Int = 20) async -> [MusicVideoListing] {
        do {
            let url = MusicHTTP.url("https://music.163.com/api/mv/first", [("limit", String(limit))])
            return Self.parseLatest(try await netease(url))
        } catch {
            Diagnostics.shared.record(.info, "music", "latest music videos failed: \(error.localizedDescription)")
            return []
        }
    }

    /// The playable address of a NetEase MV by its ID, or nil when NetEase won't hand one out
    /// (a verification challenge answers in place of the addresses often enough to plan for).
    public func video(neteaseID id: String) async -> MusicVideo? {
        do {
            let url = MusicHTTP.url("https://music.163.com/api/mv/detail", [("id", id)])
            return Self.neteaseVideo(try await netease(url))
        } catch {
            Diagnostics.shared.record(.info, "music", "NetEase music video lookup failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func netease(_ url: URL) async throws -> JSONValue {
        let request = MusicHTTP.request(url, timeout: Self.timeout, headers: ["Referer": "https://music.163.com/"])
        return try await MusicHTTP.json(transport, request, timeout: Self.timeout)
    }

    /// A NetEase song's own MV: the song's details name it (`mvid`), the MV's details carry its addresses.
    private func neteaseVideo(for track: MusicTrack) async -> MusicVideo? {
        guard let songID = track.ids[.netease] else { return nil }
        do {
            let url = MusicHTTP.url("https://music.163.com/api/song/detail", [("ids", "[" + songID + "]")])
            guard let id = Self.neteaseSongVideoID(try await netease(url)) else { return nil }
            return await video(neteaseID: id)
        } catch {
            Diagnostics.shared.record(.info, "music", "NetEase music video lookup failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func find(_ track: MusicTrack) async -> MusicVideo? {
        if let video = await neteaseVideo(for: track) { return video }
        do {
            var vid: String?
            if let mid = track.ids[.qq] {
                vid = Self.songVideoID(try await call(["songinfo": ["module": "music.pf_song_detail_svr", "method": "get_song_detail_yqq",
                                                                     "param": ["song_mid": mid]]]))
            }
            if vid == nil {
                let query = ([track.title] + track.artists.prefix(1)).joined(separator: " ")
                vid = Self.searchVideoID(try await call(["req": ["module": "music.search.SearchCgiService", "method": "DoSearchForQQMusicMobile",
                                                                 "param": ["query": query, "num_per_page": 10, "page_num": 1, "search_type": 0,
                                                                           "searchid": String(UInt64.random(in: 1_000_000_000...9_999_999_999))]]],
                                                         ct: 11), for: track)
            }
            guard let vid else { return nil }
            return Self.video(try await call(["mv": ["module": "gosrf.Stream.MvUrlProxy", "method": "GetMvUrls",
                                                     "param": ["vids": [vid], "request_type": 10003, "addrtype": 3, "format": 264]]]), vid: vid)
        } catch {
            Diagnostics.shared.record(.info, "music", "music video lookup failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func call(_ modules: [String: Any], ct: Int = 24) async throws -> JSONValue {
        var body = modules
        body["comm"] = ["ct": ct, "cv": ct == 11 ? "1003006" : "0", "uin": "0"]
        var request = MusicHTTP.request(Self.endpoint, timeout: Self.timeout, headers: ["Referer": "https://y.qq.com/", "Content-Type": "application/json"])
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await MusicHTTP.json(transport, request, timeout: Self.timeout)
    }

    /// The MV named in a song's details.
    static func songVideoID(_ json: JSONValue) -> String? {
        guard json[path: "songinfo", "code"]?.int == 0 else { return nil }
        return nonEmpty(json[path: "songinfo", "data", "track_info", "mv", "vid"]?.string)
    }

    /// The MV of the first search result that is the same recording as `track` (or, without durations to compare, has
    /// the same title and an artist in common).
    static func searchVideoID(_ json: JSONValue, for track: MusicTrack) -> String? {
        guard json[path: "req", "code"]?.int == 0 else { return nil }
        let songs = json[path: "req", "data", "body", "item_song"]?.array ?? json[path: "req", "data", "body", "song", "list"]?.array ?? []
        let title = MusicMatching.normalize(MusicMatching.baseTitle(track.title))
        let artists = Set(track.artists.map(MusicMatching.normalize))
        for song in songs {
            guard let vid = nonEmpty(song[path: "mv", "vid"]?.string), let found = QQMusicCatalog.track(song) else { continue }
            if MusicMatching.sameRecording(track, found) != nil { return vid }
            let sameTitle = MusicMatching.normalize(MusicMatching.baseTitle(found.title)) == title && found.tags == track.tags
            if sameTitle, !artists.isDisjoint(with: found.artists.map(MusicMatching.normalize)) { return vid }
        }
        return nil
    }

    /// The best MP4 QQ hands out for the MV: the highest of its sizes that came with an address.
    static func video(_ json: JSONValue, vid: String) -> MusicVideo? {
        guard json[path: "mv", "code"]?.int == 0, let files = json[path: "mv", "data", vid, "mp4"]?.array else { return nil }
        let playable = files.compactMap { file -> (size: Int, url: URL)? in
            let addresses = (file["freeflow_url"]?.array ?? []) + (file["url"]?.array ?? [])
            guard file["code"]?.int ?? 0 == 0,
                  let url = addresses.lazy.compactMap({ $0.string.flatMap(URL.init(string:)) }).first(where: { $0.scheme == "https" || $0.scheme == "http" })
            else { return nil }
            return (file["filetype"]?.int ?? 0, url)
        }
        guard let best = playable.max(by: { $0.size < $1.size }) else { return nil }
        return MusicVideo(url: best.url, quality: quality(best.size))
    }

    /// QQ's file types: 10 is 360p, 20 480p, 30 720p, 40 1080p.
    static func quality(_ type: Int) -> String? {
        switch type {
        case 10: "360p"
        case 20: "480p"
        case 30: "720p"
        case 40: "1080p"
        default: nil
        }
    }

    /// The MV a NetEase song's details name; 0 is NetEase's "none".
    static func neteaseSongVideoID(_ json: JSONValue) -> String? {
        guard let id = json[path: "songs"]?.array?.first?["mvid"]?.string, id != "0" else { return nil }
        return nonEmpty(id)
    }

    /// The best MP4 NetEase hands out for an MV: the highest of its `brs` sizes that came with an
    /// address. Anything but code 200 (the verification challenge answers -462) is no video.
    static func neteaseVideo(_ json: JSONValue) -> MusicVideo? {
        guard json["code"]?.int == 200, let sizes = json[path: "data", "brs"]?.object else { return nil }
        let playable = sizes.compactMap { size, address -> (size: Int, url: URL)? in
            guard let size = Int(size), let text = address.string,
                  let url = URL(string: text), url.scheme == "https" || url.scheme == "http" else { return nil }
            return (size, url)
        }
        guard let best = playable.max(by: { $0.size < $1.size }) else { return nil }
        return MusicVideo(url: best.url, quality: "\(best.size)p")
    }

    /// NetEase's newest MVs as its shelf lists them. Covers come as http://; the same CDN answers https.
    static func parseLatest(_ json: JSONValue) -> [MusicVideoListing] {
        guard json["code"]?.int == 200 else { return [] }
        return (json["data"]?.array ?? []).compactMap { item in
            guard let id = item["id"]?.string, !id.isEmpty,
                  let title = item["name"]?.string.map(MusicText.plain), !title.isEmpty else { return nil }
            let artist = item["artistName"]?.string
                ?? (item["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: " / ")
            let cover = item["cover"]?.string.flatMap {
                URL(string: $0.replacingOccurrences(of: "http://", with: "https://", options: .anchored) + "?param=640y360")
            }
            return MusicVideoListing(id: id, title: title, artist: artist, artwork: cover)
        }
    }

    private static func nonEmpty(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
}
