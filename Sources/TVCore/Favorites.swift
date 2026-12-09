import Foundation
import Observation

public enum FavoriteKind: String, Codable, Sendable, CaseIterable {
    case live, video, episode, music, cloud
}

public struct FavoriteVideo: Codable, Hashable, Sendable {
    public var origin: URL
    public var sourceKey: String
    public var sourceName: String
    public var videoID: String
    public var videoName: String
    public var poster: URL?
    public var posterHeaders: [String: String]
    public var year: String?

    public init(origin: URL, sourceKey: String, sourceName: String, videoID: String, videoName: String, poster: URL?, posterHeaders: [String: String], year: String?) {
        self.origin = origin
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.videoID = videoID
        self.videoName = videoName
        self.poster = poster.flatMap(PosterResource.storable)
        self.posterHeaders = posterHeaders
        self.year = year
    }

    public init(origin fallback: URL, site: Site, video: Video) {
        self.init(origin: site.origin(or: fallback), sourceKey: site.sourceKey, sourceName: site.name, videoID: video.id, videoName: video.name, poster: video.poster, posterHeaders: video.posterHeaders, year: video.year)
    }

    /// Enough for the detail page to refetch this title. Playback addresses are not stored.
    public func listingVideo() -> Video? {
        var json: [String: JSONValue] = ["vod_id": .string(videoID), "vod_name": .string(videoName)]
        if let year { json["vod_year"] = .string(year) }
        if let poster { json["vod_pic"] = .string(posterField(poster)) }
        return Video(json: json, origin: origin)
    }

    /// `Video` reads artwork headers from the TVBox suffix on `vod_pic`.
    private func posterField(_ poster: URL) -> String {
        let headers = posterHeaders.filter { name, value in
            name.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil && !value.contains("\r") && !value.contains("\n")
        }
        guard !headers.isEmpty else { return poster.absoluteString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(headers), let json = String(data: data, encoding: .utf8) else { return poster.absoluteString }
        return poster.absoluteString + "@Headers=" + json
    }
}

public struct FavoriteEpisode: Codable, Hashable, Sendable {
    public var video: FavoriteVideo
    public var episodeFlag: String
    public var episodeName: String
    public var episodeID: String

    public init(video: FavoriteVideo, episodeFlag: String, episodeName: String, episodeID: String) {
        self.video = video
        self.episodeFlag = episodeFlag
        self.episodeName = episodeName
        self.episodeID = episodeID
    }

    public func historyContext() -> PlaybackHistoryContext {
        var context = PlaybackHistoryContext(origin: video.origin, sourceKey: video.sourceKey, sourceName: video.sourceName, videoID: video.videoID, videoName: video.videoName, poster: video.poster, episodeID: episodeID, episodeName: episodeName, episodeFlag: episodeFlag)
        context.year = video.year
        context.posterHeaders = video.posterHeaders.isEmpty ? nil : video.posterHeaders
        return context
    }

    /// Continue Watching's position only when that entry is still this episode. A later episode of the same video starts at 0. A finished entry also starts at 0, matching `resumePosition`.
    public func resumePosition(in entries: [PlaybackHistoryEntry]) -> Double {
        guard let entry = entries.first(where: { item in
            item.context.origin == video.origin && item.context.sourceKey == video.sourceKey && item.context.videoID == video.videoID
                && item.context.episodeFlag == episodeFlag && item.context.episodeName == episodeName
        }) else { return 0 }
        return entry.resumePosition
    }
}

public struct FavoriteCloudFile: Codable, Hashable, Sendable {
    public var driveKey: String
    public var folderID: String
    public var folderName: String
    public var fileID: String
    public var fileName: String
    public var size: Int64

    public init(driveKey: String, folderID: String, folderName: String, fileID: String, fileName: String, size: Int64) {
        self.driveKey = driveKey
        self.folderID = folderID
        self.folderName = folderName
        self.fileID = fileID
        self.fileName = fileName
        self.size = size
    }
}

public enum FavoriteItem: Codable, Hashable, Sendable, Identifiable {
    case live(Channel)
    case video(FavoriteVideo)
    case episode(FavoriteEpisode)
    case music(MusicTrack)
    case cloud(FavoriteCloudFile)

    public var kind: FavoriteKind {
        switch self {
        case .live: .live
        case .video: .video
        case .episode: .episode
        case .music: .music
        case .cloud: .cloud
        }
    }

    public var key: String {
        switch self {
        case .live(let channel):
            if LiveCatalog.isRoomAddress(channel.url) { return "live|" + channel.url.absoluteString }
            return "live|" + channel.id
        case .video(let video):
            return "video|" + EpisodeSkipSettings.scope(origin: video.origin, source: video.sourceKey, video: video.videoID)
        case .episode(let episode):
            let videoKey = EpisodeSkipSettings.scope(origin: episode.video.origin, source: episode.video.sourceKey, video: episode.video.videoID)
            return "episode|" + videoKey + "|" + episode.episodeFlag + "|" + episode.episodeName
        case .music(let track):
            return "music|" + track.id
        case .cloud(let file):
            return "cloud|" + file.driveKey + "|" + file.fileID
        }
    }

    public var id: String { key }

    public func matches(_ other: FavoriteItem) -> Bool {
        switch (self, other) {
        case (.live(let saved), .live(let channel)):
            return saved.id == channel.id || (LiveCatalog.isRoomAddress(channel.url) && saved.url == channel.url)
        default:
            return key == other.key
        }
    }
}

struct FavoriteDocument: Codable {
    var version: Int
    var items: [FavoriteItem]
}

@MainActor @Observable public final class Favorites {
    public private(set) var items: [FavoriteItem] = []
    public private(set) var persistenceError: String?
    private let defaults: UserDefaults
    private static let storageKey = "favorites"
    /// Albums and playlists liked from their pages, newest first (#720). Kept apart from `items`: a new `FavoriteItem`
    /// case would make an older build, or another device on one, fail to read the whole list.
    public private(set) var musicCollections: [MusicCollection] = []
    private static let collectionsKey = "favoriteMusicCollections"
    /// Artists liked from their pages, newest first (#5389). Kept apart from `items` for the same reason as the albums.
    public private(set) var musicArtists: [MusicLikedArtist] = []
    private static let artistsKey = "favoriteMusicArtists"
    /// Fuller copies of liked songs, by song ID: the cover and other catalogs' IDs found when one played (#3865). A song
    /// liked from a list that gave it no cover kept none, and only its one catalog's channels, for good. Kept on this
    /// device beside the list and not synced: a changed item takes a new sync stamp, and other devices then move it to
    /// the top of Liked Songs.
    private var widened: [String: MusicTrack] = [:]
    private static let widenedKey = "favoriteMusicWidened"
    /// Called after the viewer changes the list (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    /// Called after the listener likes or unlikes an album or playlist (#4851), and an artist (#5389), for iCloud sync.
    @ObservationIgnored public var onCollectionsChange: (@MainActor () -> Void)?
    @ObservationIgnored public var onArtistsChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.collectionsKey), let saved = try? JSONDecoder().decode([MusicCollection].self, from: data) {
            musicCollections = saved
        }
        if let data = defaults.data(forKey: Self.artistsKey), let saved = try? JSONDecoder().decode([MusicLikedArtist].self, from: data) {
            musicArtists = saved
        }
        if let data = defaults.data(forKey: Self.widenedKey), let saved = try? JSONDecoder().decode([String: MusicTrack].self, from: data) {
            widened = saved
        }
        var migrated = false
        if let data = defaults.data(forKey: Self.storageKey) {
            if let document = try? JSONDecoder().decode(FavoriteDocument.self, from: data), document.version == 2 {
                items = document.items
            } else if let channels = try? JSONDecoder().decode([Channel].self, from: data) {
                items = channels.map { .live($0) }
                migrated = true
            }
        }
        if adoptVideoFavorites() { migrated = true }
        if migrated { persist() }
    }

    /// Shows saved by the earlier favorites list, once. Unfavoriting one afterwards stays removed.
    private func adoptVideoFavorites() -> Bool {
        let adopted = "videoFavorites.adopted.v1"
        guard !defaults.bool(forKey: adopted) else { return false }
        defaults.set(true, forKey: adopted)
        guard let data = defaults.data(forKey: "videoFavorites"),
              let shows = try? JSONDecoder().decode([VideoFavorite].self, from: data) else { return false }
        var added = false
        for show in shows.reversed() {
            let video = FavoriteVideo(origin: show.origin, sourceKey: show.sourceKey, sourceName: show.sourceName, videoID: show.videoID, videoName: show.name, poster: show.poster, posterHeaders: show.posterHeaders ?? [:], year: show.year)
            let item = FavoriteItem.video(video)
            guard !items.contains(where: { $0.matches(item) }) else { continue }
            items.insert(item, at: 0)
            added = true
        }
        return added
    }

    public func contains(_ item: FavoriteItem) -> Bool { items.contains { $0.matches(item) } }

    public func toggle(_ item: FavoriteItem) {
        if let index = items.firstIndex(where: { $0.matches(item) }) { items.remove(at: index) }
        else { items.insert(item, at: 0) }
        persist()
        onChange?()
    }

    /// Every item by its key, as iCloud sync compares them.
    public var syncValues: [String: FavoriteItem] { Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) }

    /// The list merged with other devices': the newest change first; items changed at the same moment keep this device's order.
    public func adopt(_ synced: [CloudSyncItem<FavoriteItem>]) {
        let rank = Dictionary(items.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: min)
        items = synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value)
        persist()
    }

    /// Shows and episodes saved from a subscription whose address changed (#982), under the new address.
    public func moveOrigin(from old: URL, to new: URL) {
        var changed = false
        func move(_ video: FavoriteVideo) -> FavoriteVideo {
            guard video.origin.absoluteString == old.absoluteString else { return video }
            changed = true
            var video = video
            video.origin = new
            return video
        }
        let next = items.map { item -> FavoriteItem in
            switch item {
            case .video(let video): return .video(move(video))
            case .episode(var episode): episode.video = move(episode.video); return .episode(episode)
            case .live(var channel):
                guard channel.origin?.absoluteString == old.absoluteString else { return item }
                changed = true
                channel.origin = new
                return .live(channel)
            default: return item
            }
        }
        guard changed else { return }
        var seen = Set<String>()
        items = next.filter { seen.insert($0.key).inserted }
        persist()
        onChange?()
    }

    /// Removes the live channels a removed subscription left in favorites (#5655): a channel only that subscription
    /// listed, so it can't be found again once the subscription is gone. Channels favorited from a playlist the app
    /// reached another way keep their favorites.
    public func removeLiveChannels(from addresses: Set<String>) {
        let gone = addresses.filter { !$0.isEmpty }
        guard !gone.isEmpty else { return }
        let kept = items.filter { item in
            if case .live(let channel) = item, let origin = channel.origin,
               gone.contains(origin.absoluteString) { return false }
            return true
        }
        guard kept.count != items.count else { return }
        items = kept
        persist()
        onChange?()
    }

    /// The lists a backup restored, in their order (#3049).
    public func restore(_ items: [FavoriteItem], collections: [MusicCollection], artists: [MusicLikedArtist]? = nil) {
        var seen = Set<String>(), seenCollections = Set<String>()
        self.items = items.filter { seen.insert($0.key).inserted }
        musicCollections = collections.filter { seenCollections.insert($0.id).inserted }
        persist()
        persistCollections()
        onChange?()
        onCollectionsChange?()
        if let artists {
            var seenArtists = Set<String>()
            musicArtists = artists.filter { seenArtists.insert($0.id).inserted }
            persistArtists()
            onArtistsChange?()
        }
    }

    public func items(_ kind: FavoriteKind) -> [FavoriteItem] { items.filter { $0.kind == kind } }

    /// The kinds that have favorites, in the Favorites page's section order: what its filter offers.
    public var kinds: [FavoriteKind] {
        let present = Set(items.map(\.kind))
        return FavoriteKind.allCases.filter(present.contains)
    }

    public var liveChannels: [Channel] {
        items.compactMap { if case .live(let channel) = $0 { channel } else { nil } }
    }

    /// The songs saved with Like, newest first, which Liked Songs plays as one list.
    public var musicTracks: [MusicTrack] {
        items.compactMap { if case .music(let track) = $0 { liked(track) } else { nil } }
    }

    /// A liked song with the cover and IDs found for it since it was liked (#3865); any other song as it is.
    public func liked(_ track: MusicTrack) -> MusicTrack { widened[track.id] ?? track }

    /// Keeps a fuller copy of a liked song: one that adds a cover or a catalog. True when it was kept.
    @discardableResult public func widen(_ track: MusicTrack) -> Bool {
        guard track.source == nil,
              case .music(let saved)? = items.first(where: { $0.matches(.music(track)) }) else { return false }
        let known = liked(saved)
        guard known.artwork == nil && track.artwork != nil || !Set(track.ids.keys).isSubset(of: known.ids.keys) else { return false }
        var fuller = known
        fuller.artwork = known.artwork ?? track.artwork
        fuller.ids.merge(track.ids) { old, _ in old }
        fuller.duration = known.duration ?? track.duration
        fuller.album = known.album ?? track.album
        widened[track.id] = fuller
        persistWidened()
        return true
    }

    /// Forgets fuller copies of songs no longer liked.
    private func pruneWidened() {
        guard !widened.isEmpty else { return }
        let liked = Set(items.compactMap { if case .music(let track) = $0 { track.id } else { nil } })
        let kept = widened.filter { liked.contains($0.key) }
        if kept.count != widened.count { widened = kept; persistWidened() }
    }

    private func persistWidened() {
        if let data = try? JSONEncoder().encode(widened) { defaults.set(data, forKey: Self.widenedKey) }
    }

    public func contains(_ collection: MusicCollection) -> Bool { musicCollections.contains { $0.id == collection.id } }

    /// Likes an album or playlist, to the top, or unlikes it.
    public func toggle(_ collection: MusicCollection) {
        if let index = musicCollections.firstIndex(where: { $0.id == collection.id }) { musicCollections.remove(at: index) }
        else { musicCollections.insert(collection, at: 0) }
        persistCollections()
        onCollectionsChange?()
    }

    private func persistCollections() {
        if let data = try? JSONEncoder().encode(musicCollections) { defaults.set(data, forKey: Self.collectionsKey) }
    }

    private func persistArtists() {
        if let data = try? JSONEncoder().encode(musicArtists) { defaults.set(data, forKey: Self.artistsKey) }
    }

    // MARK: Several songs at once (#2022, #4486)

    /// Likes the songs not liked yet, at the top in the order given: one save and one sync for all of them.
    /// Returns how many were added.
    @discardableResult public func like(_ tracks: [MusicTrack]) -> Int {
        var seen = Set<String>()
        let added = tracks.map { FavoriteItem.music($0) }.filter { item in !contains(item) && seen.insert(item.key).inserted }
        guard !added.isEmpty else { return 0 }
        items.insert(contentsOf: added, at: 0)
        persist()
        onChange?()
        return added.count
    }

    /// Unlikes these songs at once. Returns how many were removed.
    @discardableResult public func unlike(_ tracks: [MusicTrack]) -> Int {
        let keys = Set(tracks.map { FavoriteItem.music($0).key })
        let before = items.count
        items.removeAll { keys.contains($0.key) }
        guard items.count != before else { return 0 }
        persist()
        onChange?()
        return before - items.count
    }

    // MARK: Liked artists (#5389)

    public func contains(artist name: String) -> Bool {
        let id = MusicLikedArtist.key(name)
        return musicArtists.contains { $0.id == id }
    }

    /// Likes an artist, to the top, or unlikes them.
    public func toggle(artist: MusicLikedArtist) {
        if let index = musicArtists.firstIndex(where: { $0.id == artist.id }) { musicArtists.remove(at: index) }
        else { musicArtists.insert(artist, at: 0) }
        persistArtists()
        onArtistsChange?()
    }

    /// A liked artist's picture, once their page has found one; one save, no sync stamp of its own beyond the change.
    public func setArtwork(_ artwork: URL, forArtist name: String) {
        let id = MusicLikedArtist.key(name)
        guard let index = musicArtists.firstIndex(where: { $0.id == id }), musicArtists[index].artwork != artwork else { return }
        musicArtists[index].artwork = artwork
        persistArtists()
        onArtistsChange?()
    }

    // MARK: iCloud sync of liked albums, playlists and artists (#4851, #5389)

    public var collectionSyncValues: [String: MusicCollection] {
        Dictionary(musicCollections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var artistSyncValues: [String: MusicLikedArtist] {
        Dictionary(musicArtists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Liked albums and playlists merged with other devices': the newest change first, as `adopt` orders favorites.
    public func adoptCollections(_ synced: [CloudSyncItem<MusicCollection>]) {
        musicCollections = Self.newestFirst(synced, local: musicCollections.map(\.id))
        persistCollections()
    }

    public func adoptArtists(_ synced: [CloudSyncItem<MusicLikedArtist>]) {
        musicArtists = Self.newestFirst(synced, local: musicArtists.map(\.id))
        persistArtists()
    }

    private static func newestFirst<Value>(_ synced: [CloudSyncItem<Value>], local: [String]) -> [Value] {
        let rank = Dictionary(local.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value)
    }

    private func persist() {
        pruneWidened()
        do {
            defaults.set(try JSONEncoder().encode(FavoriteDocument(version: 2, items: items)), forKey: Self.storageKey)
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }
}
