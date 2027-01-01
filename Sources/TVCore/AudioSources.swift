import Foundation
import Observation

/// An episode of a TVBox source that plays in the music player (#289): a chapter of an audiobook, a radio
/// show, a song. Its stream comes from the source, as a video's does, not from a music channel.
public struct MusicSourceEpisode: Codable, Hashable, Sendable {
    /// The book and the chapter, as the playback history keeps them: where listening stopped is saved under
    /// the book, like a series under its title.
    public var context: PlaybackHistoryContext
    /// The episode's play address, which the source turns into a stream.
    public var address: String
    public init(context: PlaybackHistoryContext, address: String) {
        self.context = context; self.address = address
    }
    public var episode: Episode {
        Episode(id: context.episodeID, name: context.episodeName, address: address, flag: context.episodeFlag, videoID: context.videoID)
    }
}

extension MusicTrack {
    /// A source's episode as a track: the episode's name, the book as its artist, the book's cover.
    public init(source context: PlaybackHistoryContext, address: String) {
        id = "source:" + context.id + "|" + context.episodeFlag + "|" + context.episodeID
        title = context.episodeName
        artists = [context.videoName]
        album = nil
        duration = nil
        artwork = context.poster
        tags = []
        ids = [:]
        evidence = []
        source = MusicSourceEpisode(context: context, address: address)
    }
}

/// A radio station the listener added by its stream address (#9083, #6714, #5003, #4575, #2200):
/// live sound with no episodes, played in the music player like a podcast episode, except there is
/// no place to resume and nothing to mark played.
public struct RadioStation: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var stream: URL
    /// What its playlist says about it: the group it is listed in, its logo and the headers its stream needs. A station
    /// added by its own address has none, as every station saved before playlists.
    public var group: String?
    public var logo: URL?
    public var headers: [String: String]?
    public var id: String { stream.absoluteString }
    public init(name: String, stream: URL, group: String? = nil, logo: URL? = nil, headers: [String: String]? = nil) {
        self.name = name; self.stream = stream; self.group = group; self.logo = logo; self.headers = headers
    }
    init(_ channel: Channel) {
        self.init(name: channel.name, stream: channel.url, group: channel.group.isEmpty ? nil : channel.group,
                  logo: channel.logo, headers: channel.headers.isEmpty ? nil : channel.headers)
    }

    /// A station from what the listener typed: the address must be a web stream, and an unnamed
    /// station takes its host's name. Nil for anything else, so a typo adds nothing.
    public static func make(name: String, address: String) -> RadioStation? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty else { return nil }
        let named = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return RadioStation(name: named.isEmpty ? host : named, stream: url)
    }

    /// The station as the music player plays it: its name, Radio as its artist, its stream as the
    /// address. The context's source key is what `Store` resolves and records by.
    public var track: MusicTrack {
        let context = PlaybackHistoryContext(origin: stream, sourceKey: Self.sourceKey, sourceName: "Radio",
                                             videoID: stream.absoluteString, videoName: name, poster: logo,
                                             episodeID: stream.absoluteString, episodeName: name, episodeFlag: "")
        var track = MusicTrack(source: context, address: stream.absoluteString)
        track.artists = [L10n.text("Radio")]
        return track
    }
    public static let sourceKey = "yingxia.radio"
    /// Where the stations are kept, as JSON in the defaults.
    public static let storageKey = "radio.stations"
    public static func load(from defaults: UserDefaults = .standard) -> [RadioStation] {
        guard let data = defaults.data(forKey: storageKey),
              let stations = try? JSONDecoder().decode([RadioStation].self, from: data) else { return [] }
        return stations
    }
    public static func save(_ stations: [RadioStation], to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(stations), forKey: storageKey)
    }
    /// The stations with `station` added, or as they were when its stream is already there.
    public static func adding(_ station: RadioStation, to stations: [RadioStation]) -> [RadioStation] {
        stations.contains { $0.stream == station.stream } ? stations : stations + [station]
    }
}

// MARK: Radio playlists

extension RadioStation {
    /// The stations of an M3U whose every entry is marked `radio="true"`; nil for anything else. A list with TV channels
    /// in it stays a live playlist, so adding it never loses a channel.
    static func marked(in data: Data, origin: URL, headers: [String: String] = [:]) -> [RadioStation]? {
        // Only an M3U can carry the mark; a large JSON document isn't read as lines to find that out.
        guard data.prefix(1024).contains(UInt8(ascii: "#")) else { return nil }
        let text = Playlist.text(data)
        guard text.prefix(1024).contains("#EXT") else { return nil }
        var radio = Set<String>()
        guard let channels = try? Playlist.parse(text, origin: origin, headers: headers, radio: &radio),
              !channels.isEmpty, channels.allSatisfy({ radio.contains($0.id) }) else { return nil }
        return channels.map(RadioStation.init)
    }

    /// The stations of a list someone adds as radio: the marked ones when it marks any, else all of them, as most radio
    /// lists mark nothing. Nil for an HLS stream's own playlist, which is one station, and for text that is no list.
    static func listed(in data: Data, origin: URL, headers: [String: String] = [:]) -> [RadioStation]? {
        let text = Playlist.text(data)
        guard !text.contains("#EXT-X-") else { return nil }
        var radio = Set<String>()
        guard let channels = try? Playlist.parse(text, origin: origin, headers: headers, radio: &radio), !channels.isEmpty else { return nil }
        return (radio.isEmpty ? channels : channels.filter { radio.contains($0.id) }).map(RadioStation.init)
    }
}

/// A radio playlist the listener added, fetched again from its address. Its stations are kept apart (`RadioStations`).
public struct RadioPlaylist: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var name: String
    public var fetched: Date?
    public var id: String { address.absoluteString }
    public var title: String { name.isEmpty ? address.host() ?? address.absoluteString : name }
    static let storageKey = "radio.playlists"
}

/// Stations under one heading of the Radio page.
public struct RadioSection: Hashable, Sendable, Identifiable {
    public var title: String
    public var stations: [RadioStation]
    public var id: String { title }
}

/// The listener's stations, for the Radio page and its count in Music's library: the ones added one by one, and those of
/// the playlists they added. Playlists' stations are in a file: a list can hold thousands, and Apple TV ends an app whose
/// defaults pass 1 MB.
@MainActor @Observable public final class RadioStations {
    public static let shared = RadioStations()
    /// Added one by one.
    public private(set) var own: [RadioStation]
    public private(set) var playlists: [RadioPlaylist]
    /// The stations picked out for quick playing (#10893), in the listener's own order (#10891). Kept as
    /// whole stations, not addresses into a playlist: a favorite stays playable when its playlist is
    /// refreshed, renamed or let go, and leaves only when it is unfavorited.
    public private(set) var favorites: [RadioStation]
    static let favoritesKey = "radio.favorites"
    /// By playlist address.
    private var held: [String: [RadioStation]]
    /// Every station once: a stream in two lists shows where it is first.
    public private(set) var all: [RadioStation] = []
    /// Playlists being fetched, and those whose last fetch failed; their stations stay.
    public private(set) var refreshing: Set<String> = []
    public private(set) var failed: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let file: URL
    /// How old a playlist may be before the Radio page fetches it again.
    static let staleAfter: TimeInterval = 24 * 60 * 60

    public init(defaults: UserDefaults = .standard, file: URL? = nil) {
        self.defaults = defaults
        let file = file ?? URL.keptFiles.appending(path: "radio-playlists.json")
        self.file = file
        own = RadioStation.load(from: defaults)
        let saved = defaults.data(forKey: RadioPlaylist.storageKey).flatMap { try? JSONDecoder().decode([RadioPlaylist].self, from: $0) } ?? []
        playlists = saved
        favorites = defaults.data(forKey: Self.favoritesKey)
            .flatMap { try? JSONDecoder().decode([RadioStation].self, from: $0) } ?? []
        held = saved.isEmpty ? [:] : (try? JSONDecoder().decode([String: [RadioStation]].self, from: Data(contentsOf: file))) ?? [:]
        collect()
    }

    public func add(_ station: RadioStation) {
        let next = RadioStation.adding(station, to: own)
        guard next != own else { return }
        own = next
        RadioStation.save(own, to: defaults)
        collect()
    }

    public func remove(_ station: RadioStation) {
        guard own.contains(where: { $0.stream == station.stream }) else { return }
        own.removeAll { $0.stream == station.stream }
        RadioStation.save(own, to: defaults)
        collect()
    }

    public func station(_ stream: URL) -> RadioStation? { all.first { $0.stream == stream } }

    public func isFavorite(_ station: RadioStation) -> Bool { favorites.contains { $0.stream == station.stream } }

    /// Picks a station out, at the end of the favorites, or puts it back. The snapshot is refreshed on
    /// the way in, so a renamed station is favorited under its current name.
    public func toggleFavorite(_ station: RadioStation) {
        if isFavorite(station) { favorites.removeAll { $0.stream == station.stream } }
        else { favorites.append(station) }
        saveFavorites()
    }

    /// The favorites in a new order, as Arrange Favorites leaves them: unknown streams are dropped and
    /// any favorite the order forgot keeps its place at the end, so arranging never loses one.
    public func arrangeFavorites(as streams: [String]) {
        favorites = Self.arranged(favorites, as: streams) { $0.stream.absoluteString }
        saveFavorites()
    }

    /// The playlists in a new order (#10891): the Radio page's sections follow it. Same keeping rule
    /// as `arrangeFavorites`.
    public func arrangePlaylists(as addresses: [String]) {
        playlists = Self.arranged(playlists, as: addresses) { $0.address.absoluteString }
        savePlaylists()
    }

    /// The stations added one by one in a new order (#10891), as My Stations lists them.
    public func arrangeOwn(as streams: [String]) {
        own = Self.arranged(own, as: streams) { $0.stream.absoluteString }
        RadioStation.save(own, to: defaults)
        collect()
    }

    private static func arranged<T>(_ items: [T], as keys: [String], by key: (T) -> String) -> [T] {
        var byKey: [String: T] = [:]
        for item in items where byKey[key(item)] == nil { byKey[key(item)] = item }
        var seen = Set<String>(), ordered: [T] = []
        for k in keys where seen.insert(k).inserted { if let item = byKey[k] { ordered.append(item) } }
        return ordered + items.filter { !seen.contains(key($0)) }
    }

    private func saveFavorites() {
        defaults.set(try? JSONEncoder().encode(favorites), forKey: Self.favoritesKey)
    }

    public func count(of playlist: RadioPlaylist) -> Int { held[playlist.id]?.count ?? 0 }

    /// Whether `station` was added by itself, so it can be removed by itself.
    public func isOwn(_ station: RadioStation) -> Bool { own.contains { $0.stream == station.stream } }

    /// Keeps a playlist's stations, in its place when it is already here. An empty `name` leaves the name it has.
    public func keep(_ stations: [RadioStation], from address: URL, name: String? = nil) {
        let key = SubscriptionAddress.canonicalKey(address)
        let existing = playlists.first { SubscriptionAddress.canonicalKey($0.address) == key }
        var playlist = existing ?? RadioPlaylist(address: address, name: "")
        if let name, !name.isEmpty { playlist.name = name }
        playlist.fetched = Date()
        if let index = playlists.firstIndex(where: { $0.address == playlist.address }) { playlists[index] = playlist } else { playlists.append(playlist) }
        held[playlist.id] = stations
        failed.remove(playlist.id)
        savePlaylists()
    }

    public func remove(_ playlist: RadioPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        held[playlist.id] = nil
        failed.remove(playlist.id)
        savePlaylists()
    }

    /// What someone added on the Radio page turned out to be.
    public enum Added: Equatable, Sendable { case station(RadioStation), playlist(Int) }

    /// Adds the address typed: a playlist when it answers with one, else a station. An address that doesn't answer is
    /// added as a station too, as before playlists, unless its name says it is a list.
    public func add(name: String, address: String, http: HTTPClient = HTTPClient()) async throws -> Added {
        guard var station = RadioStation.make(name: name, address: address) else {
            throw TVError.unsupported(L10n.text("That isn't a web stream address."))
        }
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let (url, headers) = Subscription.headerSuffix(station.stream)
        var found: [RadioStation]?
        do {
            if let (data, origin) = try await http.listText(url, headers: headers) {
                found = RadioStation.listed(in: data, origin: origin, headers: headers)
            }
        } catch {
            if Task.isCancelled || ["m3u", "txt"].contains(url.pathExtension.lowercased()) { throw error }
        }
        try Task.checkCancellation()
        if let found, found.count > 1 {
            keep(found, from: station.stream, name: typed)
            return .playlist(found.count)
        }
        // A list of one is that station's `.m3u` file: its stream, under the name typed or else the file's.
        if let one = found?.first { station = RadioStation(name: typed.isEmpty ? one.name : typed, stream: one.stream, logo: one.logo, headers: one.headers) }
        else if !headers.isEmpty { station.stream = url; station.headers = headers }
        add(station)
        return .station(station)
    }

    /// Fetches a playlist again. When it can't, or the address no longer holds one, its stations stay.
    public func refresh(_ playlist: RadioPlaylist, http: HTTPClient = HTTPClient()) async {
        guard refreshing.insert(playlist.id).inserted else { return }
        defer { refreshing.remove(playlist.id) }
        do {
            let (url, headers) = Subscription.headerSuffix(playlist.address)
            guard let (data, origin) = try await http.listText(url, headers: headers),
                  let stations = RadioStation.listed(in: data, origin: origin, headers: headers) else { throw TVError.emptyPlaylist }
            // Unsubscribed while it was on its way: it doesn't come back.
            guard playlists.contains(where: { $0.id == playlist.id }) else { return }
            keep(stations, from: playlist.address)
        } catch {
            if !Task.isCancelled, playlists.contains(where: { $0.id == playlist.id }) { failed.insert(playlist.id) }
        }
    }

    /// Every playlist, or the ones a day old or without their stations (Apple TV can clear them).
    public func refreshAll(staleOnly: Bool = false, http: HTTPClient = HTTPClient()) async {
        for playlist in playlists {
            if staleOnly, held[playlist.id] != nil, let fetched = playlist.fetched, Date().timeIntervalSince(fetched) < Self.staleAfter { continue }
            if Task.isCancelled { return }
            await refresh(playlist, http: http)
        }
    }

    /// The page's sections: the favorites first (#10893), then stations added one by one, then each playlist's
    /// groups in its own order. Playlists that share a group's name share its section; a station in no group is
    /// under its playlist's name. A favorite also stays in its own section: the favorites are a shortcut to it,
    /// not a move, so they don't mark a station as shown.
    public func sections(matching query: String = "") -> [RadioSection] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var order: [String] = [], groups: [String: [RadioStation]] = [:], seen = Set<URL>()
        let picked = favorites.filter {
            needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle)
                || L10n.text("Favorites").localizedCaseInsensitiveContains(needle)
        }
        if !picked.isEmpty {
            order.append(L10n.text("Favorites"))
            groups[L10n.text("Favorites")] = picked
        }
        func take(_ stations: [RadioStation], under title: (RadioStation) -> String) {
            for station in stations where seen.insert(station.stream).inserted {
                let title = title(station)
                guard needle.isEmpty || station.name.localizedCaseInsensitiveContains(needle) || title.localizedCaseInsensitiveContains(needle) else { continue }
                if groups[title] == nil { order.append(title) }
                groups[title, default: []].append(station)
            }
        }
        take(own) { _ in L10n.text("My Stations") }
        for playlist in playlists {
            let stations = held[playlist.id] ?? []
            // A name someone gave a playlist stands for its one group (#10894); several groups keep theirs.
            let isOneGroup = !playlist.name.isEmpty && Set(stations.map(\.group)).count == 1
            take(stations) { isOneGroup ? playlist.title : $0.group ?? playlist.title }
        }
        return order.map { RadioSection(title: $0, stations: groups[$0] ?? []) }
    }

    private func collect() {
        var seen = Set<URL>()
        all = (own + playlists.flatMap { held[$0.id] ?? [] }).filter { seen.insert($0.stream).inserted }
    }

    private func savePlaylists() {
        defaults.set(try? JSONEncoder().encode(playlists), forKey: RadioPlaylist.storageKey)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(held).write(to: file, options: .atomic)
        } catch { Diagnostics.shared.record(.error, "radio", "playlists not saved: \(error)") }
        collect()
    }
}

extension HTTPClient {
    /// What an address answers when it is text, or nil when it is sound: a station's stream never ends, so it is let go
    /// after its headers or its first bytes.
    func listText(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, URL)? {
        try await mirrors.fetch(url, timeout: 15) { [session] address, timeout -> (Data, URL)? in
            let mirrored = address != url
            var request = URLRequest(url: HostRedirects.shared.rewrite(address), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.setValue(Self.subscriptionUserAgent, forHTTPHeaderField: "User-Agent")
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            let (bytes, response) = try await session.httpBytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw TVError.invalidConfiguration }
            guard (200..<300).contains(http.statusCode) else { throw TVError.http(http.statusCode) }
            let kind = http.mimeType?.lowercased() ?? ""
            if kind.hasPrefix("audio/") || kind.hasPrefix("video/"), !kind.contains("mpegurl") { return nil }
            var data = Data()
            for try await byte in bytes {
                // Text has no zero byte, and a list opens with one of these; anything else that goes on is a stream.
                if byte == 0 { return nil }
                data.append(byte)
                if data.count == 2048, !Self.opensList(data) { return nil }
                if data.count > 20_000_000 { throw TVError.unsupported(L10n.text("The playlist exceeds 20 MB. Use a smaller subscription.")) }
            }
            return (data, mirrored ? url : response.url ?? url)
        }
    }
    private static func opensList(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("#EXT") || text.contains("#genre#") || text.contains("://")
    }
}

extension MusicSourceEpisode {
    /// Whether this is a radio station's live stream, which plays straight from its address and
    /// keeps no place.
    public var isRadio: Bool { context.sourceKey == RadioStation.sourceKey }
}

/// TVBox sources for listening rather than watching: audiobooks (听书), radio (电台) and music.
/// Their episodes open in the music player, with the cover, the chapters as the queue, background playback and the
/// Lock Screen. A name is only a hint: the player checks the stream and hands one with a picture to the video player.
public enum AudioSources {
    /// Words in a source's name that mean listening. Not 儿歌: those sources mostly serve cartoon videos (BabyBus, Beva).
    static let audioWords = ["听书", "有声", "音乐", "电台", "广播", "相声", "评书", "播客", "舞曲", "听歌", "FM", "Radio", "Podcast"]
    /// Words that mean video even beside one of those: dance lessons (跳舞┃教学), opera (戏曲), karaoke (KTV┃音乐), MVs.
    static let videoWords = ["跳舞", "舞蹈", "教学", "戏曲", "视频", "MV", "KTV", "直播", "影视", "电影", "短剧", "动漫", "4K"]
    /// Spider classes that only serve audio, whatever the source is called.
    static let audioClasses = ["tingshu", "audiobook", "ximalaya", "podcast", "radio"]
    /// Episodes queued at once: a long book is played from a window of its chapters around the one chosen, so the
    /// saved queue stays the size of a playlist.
    public static let queueLimit = 200
    /// File extensions of sound alone: a saved file with one plays in the music player (#6585).
    public static let soundExtensions: Set<String> = ["m4a", "m4b", "mp3", "aac", "flac", "wav", "aiff", "aif"]

    /// What the listener marked the source (`SourceMediaKinds`), or else what its name says.
    public static func isCandidate(_ site: Site, origin: URL) -> Bool {
        switch SourceMediaKinds.kind(site, origin: origin) {
        case .music: true
        case .video: false
        case .automatic: isCandidate(name: site.subscriptionName, api: site.api)
        }
    }

    public static func isCandidate(name: String, api: String) -> Bool {
        if videoWords.contains(where: { name.localizedCaseInsensitiveContains($0) }) { return false }
        if audioWords.contains(where: { name.contains($0) }) { return true }
        let spider = api.lowercased()
        return audioClasses.contains { spider.contains($0) }
    }

    /// `episode` and the episodes around it on its line, in the source's order, starting at `episode`.
    public static func queue(video: Video, from episode: Episode, site: Site, origin: URL) -> MusicQueue {
        var line = video.episodes.filter { $0.flag == episode.flag }
        var start = line.firstIndex { $0.id == episode.id } ?? -1
        if start < 0 { line = [episode]; start = 0 }
        let first = max(0, min(start - queueLimit / 10, line.count - queueLimit))
        let window = line[first..<min(line.count, first + queueLimit)]
        let tracks = window.map { MusicTrack(source: PlaybackHistoryContext(origin: origin, site: site, video: video, episode: $0), address: $0.address) }
        return MusicQueue(tracks: tracks, start: start - first)
    }
}

/// Sources whose streams turned out to have a picture, by source: their episodes open in the video player
/// from then on, without trying the music player first.
public struct AudioSourceVerdicts {
    static let key = "audioSourcesWithVideo"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func id(_ context: PlaybackHistoryContext) -> String { context.origin.absoluteString + "|" + context.sourceKey }

    public func showsVideo(_ context: PlaybackHistoryContext) -> Bool {
        (defaults.stringArray(forKey: Self.key) ?? []).contains(Self.id(context))
    }

    /// Forgets that a source's stream had a picture: the listener marked it music.
    public func forget(_ id: String) {
        let known = defaults.stringArray(forKey: Self.key) ?? []
        if known.contains(id) { defaults.set(known.filter { $0 != id }, forKey: Self.key) }
    }

    public func recordVideo(_ context: PlaybackHistoryContext) {
        var known = defaults.stringArray(forKey: Self.key) ?? []
        guard !known.contains(Self.id(context)) else { return }
        known.append(Self.id(context))
        defaults.set(Array(known.suffix(200)), forKey: Self.key)
    }
}
