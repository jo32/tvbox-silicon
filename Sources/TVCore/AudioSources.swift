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

/// A radio station: added by hand by its stream address (#9083, #6714, #5003, #4575, #2200), or
/// brought in by a radio playlist subscription added at the one add-a-source entrance — an M3U
/// whose entries are marked `radio="true"` (or whose header declares `x-yingxia-type="radio"`).
/// Live sound with no episodes, played in the music player like a podcast episode, except there is
/// no place to resume and nothing to mark played.
public struct RadioStation: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var stream: URL
    /// The playlist's `group-title` (a country, a province), for the Radio page's sections.
    /// Nil for a station added by hand; optional so stations saved before it still decode.
    public var group: String?
    /// The playlist's `tvg-logo`, shown as the station's artwork.
    public var logo: URL?
    /// The subscription that brought this station in; nil for one added by hand. A refresh
    /// replaces only its own subscription's stations, and removing the subscription removes
    /// them — a hand-added station is never touched by either.
    public var source: URL?
    /// The request headers the playlist entry named, when it named any.
    public var headers: [String: String]?
    public var id: String { stream.absoluteString }
    public init(name: String, stream: URL, group: String? = nil, logo: URL? = nil,
                source: URL? = nil, headers: [String: String]? = nil) {
        self.name = name; self.stream = stream; self.group = group; self.logo = logo
        self.source = source; self.headers = headers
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

    /// The stations a downloaded playlist holds, or nil when it is not a radio playlist: at
    /// least half its entries must be marked radio, so a TV live list — whose entries carry no
    /// mark — is never taken for one, and a mixed list gives up its radio entries only.
    /// `declared`: a combined manifest declared this entry radio, so an unmarked list is taken
    /// whole — the declaration is the mark. Without it the entries must carry the mark.
    public static func list(from data: Data, origin: URL, headers: [String: String] = [:],
                            declared: Bool = false) -> [RadioStation]? {
        // Only an M3U can carry the mark; anything else is another kind's to recognise, and a
        // large JSON or XML document is not split into playlist lines to find that out.
        let text = Playlist.text(data)
        let opening = text.prefix(4096).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        guard opening.hasPrefix("#EXTM3U") || opening.hasPrefix("#EXTINF:"),
              let channels = try? Playlist.parse(text, origin: origin, headers: headers),
              !channels.isEmpty else { return nil }
        let marked = channels.filter(\.isRadio)
        guard declared || marked.count * 2 >= channels.count else { return nil }
        let radio = declared && marked.isEmpty ? channels : marked
        return radio.map {
            RadioStation(name: $0.name, stream: $0.url, group: $0.group.isEmpty ? nil : $0.group,
                         logo: $0.logo, source: origin, headers: $0.headers.isEmpty ? nil : $0.headers)
        }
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
    /// `existing` with `source`'s stations replaced by `incoming`: hand-added stations and other
    /// subscriptions' stations stay, and a stream already kept from elsewhere is not duplicated —
    /// the copy already there wins, so removing this subscription later can't take it away.
    public static func merging(_ incoming: [RadioStation], from source: URL,
                               into existing: [RadioStation]) -> [RadioStation] {
        let kept = existing.filter { $0.source != source }
        let known = Set(kept.map(\.stream))
        var seen = Set<URL>()
        return kept + incoming.filter { !known.contains($0.stream) && seen.insert($0.stream).inserted }
    }
}

/// A radio playlist subscription: the address it is fetched from again on refresh, and when it
/// last arrived. Its stations are the `RadioStation`s whose `source` is this address.
public struct RadioSubscription: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var name: String?
    public var fetched: Date?
    public var id: String { address.absoluteString }
    public init(address: URL, name: String? = nil, fetched: Date? = nil) {
        self.address = address; self.name = name; self.fetched = fetched
    }
    public static let storageKey = "radio.subscriptions"
    public static func load(from defaults: UserDefaults = .standard) -> [RadioSubscription] {
        guard let data = defaults.data(forKey: storageKey),
              let subscriptions = try? JSONDecoder().decode([RadioSubscription].self, from: data) else { return [] }
        return subscriptions
    }
    public static func save(_ subscriptions: [RadioSubscription], to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(subscriptions), forKey: storageKey)
    }
}

/// The listener's stations, for the Radio page and its count in Music's library.
@MainActor @Observable public final class RadioStations {
    public static let shared = RadioStations()
    public private(set) var all: [RadioStation]
    public private(set) var subscriptions: [RadioSubscription]
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        all = RadioStation.load(from: defaults)
        subscriptions = RadioSubscription.load(from: defaults)
    }

    public func add(_ station: RadioStation) { keep(RadioStation.adding(station, to: all)) }
    public func remove(_ station: RadioStation) { keep(all.filter { $0.stream != station.stream }) }

    /// Keeps a radio playlist just downloaded at the add-a-source entrance (or refreshed there):
    /// its stations replace the ones this address brought in before, and the subscription is
    /// remembered for the Radio page to refresh or remove. Returns how many stations it holds.
    @discardableResult
    public func keep(_ stations: [RadioStation], from address: URL, name: String? = nil) -> Int {
        keep(RadioStation.merging(stations, from: address, into: all))
        let held = all.filter { $0.source == address }.count
        var next = subscriptions.filter { $0.address != address }
        next.append(RadioSubscription(address: address,
                                      name: name ?? subscriptions.first { $0.address == address }?.name,
                                      fetched: Date()))
        keepSubscriptions(next)
        return held
    }

    /// Fetches a subscription again and replaces its stations with what it holds now. A failure
    /// — the address unreachable, or no longer a radio playlist — keeps the stations already
    /// there and throws, so the page can say the refresh failed instead of emptying the list.
    public func refresh(_ subscription: RadioSubscription, http: HTTPClient = HTTPClient()) async throws {
        let (data, finalURL) = try await http.get(subscription.address, fresh: true,
                                                  limit: HTTPClient.subscriptionLimit)
        guard let stations = RadioStation.list(from: data, origin: finalURL) else {
            throw TVError.unsupported(L10n.text("This address no longer holds a radio playlist."))
        }
        // The stations keep the address the listener added, even when it now redirects, so the
        // subscription row and its stations stay matched.
        keep(stations.map { station in
            var station = station; station.source = subscription.address; return station
        }, from: subscription.address)
    }

    public func refreshAll(http: HTTPClient = HTTPClient()) async {
        for subscription in subscriptions { try? await refresh(subscription, http: http) }
    }

    /// Removes a subscription and the stations it brought in; hand-added stations stay.
    public func remove(_ subscription: RadioSubscription) {
        keep(all.filter { $0.source != subscription.address })
        keepSubscriptions(subscriptions.filter { $0.address != subscription.address })
    }

    private func keep(_ stations: [RadioStation]) {
        guard stations != all else { return }
        all = stations
        RadioStation.save(stations, to: defaults)
    }
    private func keepSubscriptions(_ next: [RadioSubscription]) {
        guard next != subscriptions else { return }
        subscriptions = next
        RadioSubscription.save(next, to: defaults)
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
