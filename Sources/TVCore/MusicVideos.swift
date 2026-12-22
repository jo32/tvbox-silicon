import Foundation

/// A song's music video: an MP4 the video player opens, for singing along on a TV (#3715).
public struct MusicVideo: Hashable, Sendable {
    public let url: URL
    /// "720p", for the player's title line; nil when the catalog didn't say.
    public let quality: String?
    /// Headers the address needs, when a music source gave them with it.
    public let headers: [String: String]
    public init(url: URL, quality: String? = nil, headers: [String: String] = [:]) {
        self.url = url; self.quality = quality; self.headers = headers
    }
}

/// One music video as a music source lists it on a shelf, before its playable address is asked for.
/// `id` is the source's own reference for it, handed back to the source when the video is chosen.
public struct MusicVideoListing: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let artwork: URL?
    public init(id: String, title: String, artist: String, artwork: URL? = nil) {
        self.id = id; self.title = title; self.artist = artist; self.artwork = artwork
    }
}

/// Finds a song's music video. A music source the listener imported may provide one itself
/// (`MusicExtensionCatalog.video(for:)`, the `getMusicVideo` contract in MusicExtensions.swift): it is asked
/// first, so a source that knows its own catalog returns that catalog's copy and the app needs no site's
/// endpoints of its own for it. QQ Music is the fallback, as before: it names an MV for many songs and hands
/// out its MP4 addresses without signing in, up to 720p, from the song's own QQ entry when it has one, else
/// the same recording found by a search. Answers are kept for an hour (the addresses last a day), "none" too,
/// so Now Playing can ask for every song it plays; a lookup that failed is no answer, and the song is asked for again.
public actor MusicVideoFinder {
    public static let shared = MusicVideoFinder()
    private let transport: MusicTransport
    /// A music source's own MV for the song, asked before the built-in lookup; nil when no source provides one.
    private let fromSource: @Sendable (MusicTrack) async throws -> MusicVideo?
    /// The newest MVs the listener's music sources list, for the Music page's shelf.
    private let latestFromSources: @Sendable () async -> [MusicVideoListing]
    /// A listed MV's playable address, from the source that listed it.
    private let videoForListing: @Sendable (MusicVideoListing) async -> MusicVideo?
    private var answers: [String: (video: MusicVideo?, date: Date)] = [:]
    static let timeout: TimeInterval = 6
    static let endpoint = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!

    public init(transport: MusicTransport = URLSessionMusicTransport(),
                fromSource: @escaping @Sendable (MusicTrack) async throws -> MusicVideo? = { try await MusicExtensionCatalog().video(for: $0) },
                latestFromSources: @escaping @Sendable () async -> [MusicVideoListing] = { await MusicExtensionCatalog().latestVideos() },
                videoForListing: @escaping @Sendable (MusicVideoListing) async -> MusicVideo? = { await MusicExtensionCatalog().video(for: $0) }) {
        self.transport = transport
        self.fromSource = fromSource
        self.latestFromSources = latestFromSources
        self.videoForListing = videoForListing
    }

    /// The newest music videos the listener's music sources list. Empty when none lists any: a shelf that
    /// can't load leaves no hole in the Music page.
    public func latest() async -> [MusicVideoListing] { await latestFromSources() }

    /// The playable address of a listed music video, from its source, or nil when it won't hand one out.
    public func video(for listing: MusicVideoListing) async -> MusicVideo? { await videoForListing(listing) }

    /// The song's music video, or nil when no catalog lists one (or none answered). Never for a source's episode.
    public func video(for track: MusicTrack) async -> MusicVideo? {
        guard track.source == nil else { return nil }
        if let answer = answers[track.id], Date().timeIntervalSince(answer.date) < 3600 { return answer.video }
        let (video, answered) = await find(track)
        guard !Task.isCancelled else { return nil }
        guard answered else { return video }
        answers[track.id] = (video, Date())
        if answers.count > 200, let oldest = answers.min(by: { $0.value.date < $1.value.date })?.key { answers[oldest] = nil }
        return video
    }

    /// The answer already found for the song, without asking.
    public func known(_ track: MusicTrack) -> MusicVideo?? {
        guard let answer = answers[track.id], Date().timeIntervalSince(answer.date) < 3600 else { return nil }
        return .some(answer.video)
    }

    /// `answered` is false when there may be a video after all: a source failed, or QQ did or refused the request.
    private func find(_ track: MusicTrack) async -> (video: MusicVideo?, answered: Bool) {
        var answered = true
        do { if let video = try await fromSource(track) { return (video, true) } }
        catch { answered = false }
        do {
            var vid: String?
            if let mid = track.ids[.qq] {
                let song = try await call(["songinfo": ["module": "music.pf_song_detail_svr", "method": "get_song_detail_yqq",
                                                     "param": ["song_mid": mid]]])
                answered = answered && song[path: "songinfo", "code"]?.int == 0
                vid = Self.songVideoID(song)
            }
            if vid == nil {
                let query = ([track.title] + track.artists.prefix(1)).joined(separator: " ")
                let found = try await call(["req": ["module": "music.search.SearchCgiService", "method": "DoSearchForQQMusicMobile",
                                                 "param": ["query": query, "num_per_page": 10, "page_num": 1, "search_type": 0,
                                                           "searchid": String(UInt64.random(in: 1_000_000_000...9_999_999_999))]]],
                                         ct: 11)
                answered = answered && found[path: "req", "code"]?.int == 0
                vid = Self.searchVideoID(found, for: track)
            }
            guard let vid else { return (nil, answered) }
            let files = try await call(["mv": ["module": "gosrf.Stream.MvUrlProxy", "method": "GetMvUrls",
                                              "param": ["vids": [vid], "request_type": 10003, "addrtype": 3, "format": 264]]])
            let video = Self.video(files, vid: vid)
            return (video, video != nil || answered && files[path: "mv", "code"]?.int == 0)
        } catch {
            Diagnostics.shared.record(.info, "music", "music video lookup failed: \(error.localizedDescription)")
            return (nil, false)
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

    private static func nonEmpty(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
}
