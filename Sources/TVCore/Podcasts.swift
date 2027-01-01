import Foundation
import Observation

/// A podcast the listener subscribed to (#7406): its RSS feed and what the feed calls itself. The feed address is its
/// identity, here and in iCloud sync.
public struct PodcastShow: Codable, Hashable, Sendable, Identifiable {
    public var feed: URL
    public var title: String
    public var author: String?
    /// The feed's own description, as plain text.
    public var summary: String?
    public var image: URL?
    /// The show's website (the channel link).
    public var link: URL?
    public var added: Date
    /// When its episodes were last fetched on this device; nil for a show subscribed on another device and not fetched here.
    public var fetched: Date?
    /// Its newest episode's date, which orders the subscriptions.
    public var latest: Date?
    /// The show's ID in Apple's directory, when it was found there (search, an Apple Podcasts link): its episodes come
    /// from the directory when the feed itself can't be read. Synced with the subscription.
    public var appleID: Int?
    /// False while the listener has turned this show off on this device: it is not refreshed and
    /// leaves the newest episodes, but its episodes and places stay. Nil in a list saved before
    /// shows could be turned off, which means on. Not synced: each device keeps its own.
    public var enabled: Bool?
    public var id: String { feed.absoluteString }
    public var isEnabled: Bool { enabled ?? true }

    public init(feed: URL, title: String, author: String? = nil, summary: String? = nil, image: URL? = nil, link: URL? = nil,
                added: Date = Date(), fetched: Date? = nil, latest: Date? = nil, appleID: Int? = nil,
                enabled: Bool? = nil) {
        self.feed = feed; self.title = title; self.author = author; self.summary = summary; self.image = image; self.link = link
        self.added = added; self.fetched = fetched; self.latest = latest; self.appleID = appleID
        self.enabled = enabled
    }

    /// What iCloud carries: no description, no fetch times and no on/off switch, so a refresh is never a change to send.
    public var syncCopy: PodcastShow {
        var copy = self
        copy.summary = nil; copy.fetched = nil; copy.latest = nil; copy.enabled = nil
        return copy
    }
}

/// The order a show's episodes are listed and played in (#10296).
public enum PodcastEpisodeOrder: String, CaseIterable, Sendable {
    case newestFirst, oldestFirst

    /// The episodes in this order. Undated ones keep the feed's order after the dated ones either way, as
    /// the feed itself lists them newest first.
    public func sorted(_ episodes: [PodcastEpisode]) -> [PodcastEpisode] {
        switch self {
        case .newestFirst: episodes
        case .oldestFirst:
            episodes.enumerated().sorted { lhs, rhs in
                switch (lhs.element.published, rhs.element.published) {
                case let (left?, right?): left == right ? lhs.offset < rhs.offset : left < right
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): lhs.offset < rhs.offset
                }
            }.map(\.element)
        }
    }
}

/// One episode of a podcast: an RSS item with a sound (or video) file attached.
public struct PodcastEpisode: Codable, Hashable, Sendable, Identifiable {
    public var feed: URL
    /// The item's own key (`<guid>`), else its link or file.
    public var guid: String
    public var title: String
    public var published: Date?
    /// Seconds, when the feed says (`<itunes:duration>`).
    public var duration: Double?
    /// The show notes, as plain text, cut to a length lists can hold.
    public var summary: String?
    /// The file to play (the enclosure).
    public var audio: URL
    /// The MIME type the feed claims for it, empty when it claims none.
    public var type: String
    /// The episode's own picture, when it has one; the show's cover otherwise.
    public var image: URL?
    public var link: URL?
    public var id: String { Self.key(feed: feed, guid: guid) }

    public init(feed: URL, guid: String, title: String, published: Date? = nil, duration: Double? = nil, summary: String? = nil,
                audio: URL, type: String = "", image: URL? = nil, link: URL? = nil) {
        self.feed = feed; self.guid = guid; self.title = title; self.published = published; self.duration = duration
        self.summary = summary; self.audio = audio; self.type = type; self.image = image; self.link = link
    }

    /// An episode's key in the progress table and iCloud: the feed and the item's key, so the same item in two feeds
    /// keeps two places.
    public static func key(feed: URL, guid: String) -> String { feed.absoluteString + "\n" + guid }
}

/// Why a podcast's episodes couldn't be read, in words for the listener instead of the XML parser's.
public enum PodcastFeedError: LocalizedError, Equatable {
    /// The host answered with something other than a feed: a web page (often a refusal), or text that doesn't parse.
    case noEpisodeList
    case noPlayableEpisodes

    public var errorDescription: String? {
        switch self {
        case .noEpisodeList: L10n.text("This podcast's host didn't send its episode list.")
        case .noPlayableEpisodes: L10n.text("This feed has items but no playable audio or video.")
        }
    }
}

/// Turns a parsed feed (`FeedParser`) into a show and its episodes.
public enum PodcastFeed {
    /// Whether fetched bytes are a web page rather than a feed. Some hosts answer a network they refuse with a page
    /// ("403 · access denied") and status 200, which the XML parser rejected with a raw NSXMLParserErrorDomain error.
    public static func isWebPage(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(1024), as: UTF8.self)
        let start = head.drop { $0.isWhitespace || $0 == "\u{FEFF}" }.prefix(20).lowercased()
        return start.hasPrefix("<!doctype html") || start.hasPrefix("<html")
    }

    /// The show and episodes of fetched feed bytes; `PodcastFeedError.noEpisodeList` for a web page or what isn't a feed.
    public static func read(_ data: Data, feed: URL, baseURL: URL?) throws -> (show: PodcastShow, episodes: [PodcastEpisode]) {
        guard !isWebPage(data) else { throw PodcastFeedError.noEpisodeList }
        let document: FeedDocument
        do { document = try FeedParser.parse(data, baseURL: baseURL) } catch {
            Diagnostics.shared.record(.info, "podcasts", "feed parse failed host=\(feed.host() ?? "-"): \(error)")
            throw PodcastFeedError.noEpisodeList
        }
        let episodes = Self.episodes(document, feed: feed)
        // Only a feed with no items should replace saved episodes with an empty list (#10453).
        if !document.items.isEmpty && episodes.isEmpty { throw PodcastFeedError.noPlayableEpisodes }
        return (Self.show(document, feed: feed, episodes: episodes), episodes)
    }

    /// The most episodes kept of one show: long-running shows list a thousand and more.
    public static let episodeLimit = 500
    /// The largest feed fetched: a show running for years lists every episode with its notes, tens of megabytes.
    public static let fetchLimit = 30_000_000
    static let summaryLimit = 1_500
    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "ogg", "oga", "opus", "wav", "flac", "mpga"]
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]

    /// Whether an item's attachment is something to listen to (or watch): an audio or video type, or no type and a
    /// sound file's extension. Pictures and documents attached to an item are not episodes.
    public static func isEpisode(_ enclosure: FeedDocument.Enclosure) -> Bool {
        let type = enclosure.type.lowercased()
        if type.hasPrefix("audio/") || type.hasPrefix("video/") { return true }
        guard type.isEmpty || type == "application/octet-stream" || type == "binary/octet-stream" else { return false }
        let ext = enclosure.url.pathExtension.lowercased()
        return audioExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    static func isAudio(_ enclosure: FeedDocument.Enclosure) -> Bool {
        let type = enclosure.type.lowercased()
        if type.hasPrefix("audio/") { return true }
        return isEpisode(enclosure) && !type.hasPrefix("video/") && audioExtensions.contains(enclosure.url.pathExtension.lowercased())
    }

    /// Whether a feed is a podcast rather than articles: at least half its items carry a sound file. Add Subscription
    /// sends such a feed to Music › Podcasts instead of RSS.
    public static func isPodcast(_ document: FeedDocument) -> Bool {
        let audio = document.items.filter { $0.enclosure.map(isAudio) == true }.count
        return audio > 0 && audio * 2 >= document.items.count
    }

    /// The feed's episodes, newest first (undated ones after, in the feed's order), each once, at most `episodeLimit`.
    public static func episodes(_ document: FeedDocument, feed: URL) -> [PodcastEpisode] {
        var seen = Set<String>()
        let episodes = document.items.enumerated().compactMap { offset, item -> (Int, PodcastEpisode)? in
            guard let enclosure = item.enclosure, isEpisode(enclosure) else { return nil }
            let guid = item.id.isEmpty ? enclosure.url.absoluteString : item.id
            guard seen.insert(guid).inserted else { return nil }
            let title = item.title.isEmpty ? enclosure.url.deletingPathExtension().lastPathComponent : item.title
            let summary = (item.summary ?? item.content.map(HTMLText.plain)).map { String($0.prefix(summaryLimit)) }
            return (offset, PodcastEpisode(feed: feed, guid: guid, title: title, published: item.published ?? item.updated,
                                           duration: item.duration, summary: summary?.isEmpty == true ? nil : summary,
                                           audio: enclosure.url, type: enclosure.type,
                                           image: item.image, link: item.link))
        }
        return episodes.sorted { lhs, rhs in
            switch (lhs.1.published, rhs.1.published) {
            case let (l?, r?) where l != r: return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.0 < rhs.0
            }
        }.prefix(episodeLimit).map(\.1)
    }

    /// The show the feed describes, its newest episode's date as `latest`.
    public static func show(_ document: FeedDocument, feed: URL, episodes: [PodcastEpisode], added: Date = Date()) -> PodcastShow {
        let title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return PodcastShow(feed: feed, title: title.isEmpty ? (feed.host() ?? feed.absoluteString) : title, author: document.author,
                           summary: document.summary.map { String($0.prefix(summaryLimit * 2)) }, image: document.image,
                           link: document.link, added: added, fetched: Date(), latest: episodes.compactMap(\.published).max())
    }
}

/// Where listening to one episode is: the second reached, its length, and whether it was heard to the end (or marked so).
public struct PodcastProgress: Codable, Equatable, Sendable {
    public var position: Double
    public var duration: Double
    public var played: Bool
    public var updated: Date

    /// Places before this second aren't kept to resume from: the episode starts over.
    public static let resumeFloor: Double = 10

    public init(position: Double, duration: Double, played: Bool, updated: Date = Date()) {
        self.position = position; self.duration = duration; self.played = played; self.updated = updated
    }

    /// Listening reached `position` of `duration` seconds. Within the last 30 seconds (or the last 5% of a short
    /// episode), where the outro and the ads are, it counts as played, and starts over next time.
    public static func listened(position: Double, duration: Double, at date: Date = Date()) -> PodcastProgress {
        let position = position.isFinite ? max(0, position) : 0
        let duration = duration.isFinite ? max(0, duration) : 0
        let played = duration > 0 && position >= duration - min(30, duration * 0.05)
        return PodcastProgress(position: played ? 0 : position, duration: duration, played: played, updated: date)
    }

    /// Marked played or unplayed by hand: the place is forgotten either way.
    public static func marked(played: Bool, duration: Double = 0, at date: Date = Date()) -> PodcastProgress {
        PodcastProgress(position: 0, duration: duration, played: played, updated: date)
    }

    /// The second to continue from, or nil to start at the beginning (played, or barely started).
    public var resumePosition: Double? { played || position < Self.resumeFloor ? nil : position }
}

/// How an episode shows in lists.
public enum PodcastEpisodeState: Equatable, Sendable {
    case unplayed
    /// Started: the seconds left (when the length is known) and the share heard.
    case inProgress(remaining: Double?, fraction: Double)
    case played

    public init(_ progress: PodcastProgress?, duration: Double? = nil) {
        guard let progress else { self = .unplayed; return }
        if progress.played { self = .played; return }
        guard progress.resumePosition != nil else { self = .unplayed; return }
        let length = progress.duration > 0 ? progress.duration : (duration ?? 0)
        self = length > 0
            ? .inProgress(remaining: max(0, length - progress.position), fraction: min(1, progress.position / length))
            : .inProgress(remaining: nil, fraction: 0)
    }
}

extension PodcastEpisode {
    /// The episode as the music player plays it: the episode's title, the show as its artist, the episode's picture or
    /// the show's cover. It plays as a source's episode does (`MusicSourceEpisode`): straight from its file, at the
    /// listening speed, its place saved through `PodcastLibrary.record`.
    public func track(show: String, cover: URL?) -> MusicTrack {
        let context = PlaybackHistoryContext(origin: feed, sourceKey: PodcastLibrary.sourceKey, sourceName: PodcastLibrary.sourceName,
                                             videoID: feed.absoluteString, videoName: show, poster: image ?? cover,
                                             episodeID: guid, episodeName: title, episodeFlag: "")
        var track = MusicTrack(source: context, address: audio.absoluteString)
        track.duration = duration
        return track
    }
}

extension MusicSourceEpisode {
    /// The podcast episode this is (`PodcastEpisode.key`), or nil for a TVBox source's episode.
    public var podcastKey: String? {
        context.sourceKey == PodcastLibrary.sourceKey ? PodcastEpisode.key(feed: context.origin, guid: context.episodeID) : nil
    }
}

/// The podcasts, episodes and listening places, in their own SQLite file (`Database`): subscriptions and places are the
/// listener's (Application Support; Caches on Apple TV, where iCloud brings them back), episodes a copy of the feeds.
public final class PodcastStore: @unchecked Sendable {
    let database: Database

    public static var defaultURL: URL {
        #if os(tvOS)
        Database.url(name: "Podcasts", location: .caches)
        #else
        Database.url(name: "Podcasts", location: .support)
        #endif
    }

    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE shows(feed TEXT PRIMARY KEY, ord INTEGER NOT NULL, show BLOB NOT NULL);
        CREATE TABLE episodes(feed TEXT NOT NULL, guid TEXT NOT NULL, published REAL, episode BLOB NOT NULL, PRIMARY KEY(feed, guid));
        CREATE INDEX episodes_published ON episodes(published);
        CREATE TABLE progress(key TEXT PRIMARY KEY, position REAL NOT NULL, duration REAL NOT NULL, played INTEGER NOT NULL,
                              updated REAL NOT NULL) WITHOUT ROWID;
        """)]

    public init(url: URL = PodcastStore.defaultURL) throws {
        #if os(tvOS)
        database = try Database(url: url, disposable: true, migrations: Self.migrations)
        #else
        database = try Database(url: url, disposable: false, migrations: Self.migrations)
        #endif
    }

    /// The subscriptions that decode. A row this build can't read is left out of the list but kept in
    /// the table by `save(shows:)`, so subscribing or unsubscribing another show doesn't delete it.
    public func loadShows() throws -> [PodcastShow] {
        let rows = try database.read { db in
            try db.query("SELECT show FROM shows ORDER BY ord") { row in row.data(0).flatMap { try? JSONDecoder().decode(PodcastShow.self, from: $0) } }
        }
        let unreadable = rows.count { $0 == nil }
        if unreadable > 0 {
            Diagnostics.shared.record(.warning, "podcasts", "\(unreadable) saved shows can't be decoded; kept aside")
            DamagedFile.damaged("podcasts")
        }
        return rows.compactMap { $0 }
    }

    public func loadProgress() throws -> [String: PodcastProgress] {
        let rows = try database.read { db in
            try db.query("SELECT key, position, duration, played, updated FROM progress") { row in
                (row.string(0) ?? "", PodcastProgress(position: row.double(1), duration: row.double(2), played: row.int(3) != 0,
                                                      updated: Date(timeIntervalSince1970: row.double(4))))
            }
        }
        return Dictionary(rows, uniquingKeysWith: { first, _ in first })
    }

    /// The whole list, in its order: a few dozen rows at most. A saved row this build can't decode
    /// stays, after the list, unless the list now holds that feed: it was never shown as removed, so
    /// saving the list it was left out of must not be what deletes it.
    public func save(shows: [PodcastShow]) {
        let rows = shows.enumerated().compactMap { index, show in (try? JSONEncoder().encode(show)).map { (show.id, index, $0) } }
        let kept = Set(rows.map(\.0))
        database.writeLater { db in
            let existing = (try? db.query("SELECT feed, show FROM shows ORDER BY ord") { row in
                (feed: row.string(0) ?? "", data: row.data(1))
            }) ?? []
            let unreadable = existing.filter { row in
                !kept.contains(row.feed) && row.data.map { (try? JSONDecoder().decode(PodcastShow.self, from: $0)) == nil } == true
            }
            try db.execute("DELETE FROM shows")
            for (feed, ord, data) in rows {
                try db.execute("INSERT INTO shows(feed, ord, show) VALUES (?, ?, ?)", [.text(feed), .init(ord), .init(data)])
            }
            for (index, row) in unreadable.enumerated() {
                if let data = row.data {
                    try db.execute("INSERT INTO shows(feed, ord, show) VALUES (?, ?, ?)",
                                   [.text(row.feed), .init(rows.count + index), .init(data)])
                }
            }
        }
    }

    public func save(episodes: [PodcastEpisode], feed: URL) {
        let rows = episodes.compactMap { episode in (try? JSONEncoder().encode(episode)).map { (episode, $0) } }
        let key = feed.absoluteString
        database.writeLater { db in
            try db.execute("DELETE FROM episodes WHERE feed = ?", [.text(key)])
            for (episode, data) in rows {
                try db.execute("INSERT OR REPLACE INTO episodes(feed, guid, published, episode) VALUES (?, ?, ?, ?)",
                               [.text(key), .text(episode.guid), episode.published.map { .real($0.timeIntervalSince1970) } ?? .null, .init(data)])
            }
        }
    }

    public func removeEpisodes(feed: URL) {
        let key = feed.absoluteString
        database.writeLater { db in try db.execute("DELETE FROM episodes WHERE feed = ?", [.text(key)]) }
    }

    public func save(progress: [String: PodcastProgress]) {
        guard !progress.isEmpty else { return }
        database.writeLater { db in
            for (key, value) in progress {
                try db.execute("INSERT OR REPLACE INTO progress(key, position, duration, played, updated) VALUES (?, ?, ?, ?, ?)",
                               [.text(key), .real(value.position), .real(value.duration), .init(value.played),
                                .real(value.updated.timeIntervalSince1970)])
            }
        }
    }

    /// One show's saved episodes, newest first. Off the main thread.
    public func episodes(feed: URL) throws -> [PodcastEpisode] {
        try database.read { db in
            try db.query("SELECT episode FROM episodes WHERE feed = ?", [.text(feed.absoluteString)]) { row in
                row.data(0).flatMap { try? JSONDecoder().decode(PodcastEpisode.self, from: $0) }
            }
        }.compactMap { $0 }.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }

    /// The newest episodes of every saved show, newest first. Off the main thread.
    public func recentEpisodes(limit: Int) throws -> [PodcastEpisode] {
        try database.read { db in
            try db.query("SELECT episode FROM episodes WHERE published IS NOT NULL ORDER BY published DESC LIMIT ?", [.init(limit)]) { row in
                row.data(0).flatMap { try? JSONDecoder().decode(PodcastEpisode.self, from: $0) }
            }
        }.compactMap { $0 }
    }

    /// Waits for the queued writes (tests).
    public func flush() { _ = try? database.read { _ in } }
}

/// The podcasts the listener subscribed to, their episodes and where listening is in each (#7406). Subscriptions and
/// places stay in memory (a few hundred small rows) and in `PodcastStore`; a show's episodes are read when its page
/// opens. Both lists sync through iCloud as the music playlists do (`syncValues`, `progressSyncValues`).
@MainActor @Observable public final class PodcastLibrary {
    /// The source key of a podcast episode played as a source's episode (`PodcastEpisode.track`).
    public nonisolated static let sourceKey = "yingxia.podcast"
    /// Its source name: one of `MusicSourceSong.spokenWords`, so no lyrics are looked up for talk.
    public nonisolated static let sourceName = "Podcast"
    /// How many of the newest places iCloud carries: its room is shared by everything the app syncs.
    public nonisolated static let syncedProgressLimit = 400
    /// Feeds are fetched again when a page opens at most this often, unless pulled.
    public static let refreshInterval: TimeInterval = 15 * 60

    /// Newest episode first.
    public private(set) var shows: [PodcastShow] = []
    public private(set) var progress: [String: PodcastProgress] = [:]
    /// The episodes of the shows opened since launch, by feed.
    public private(set) var episodes: [String: [PodcastEpisode]] = [:]
    /// The newest episodes across the subscriptions, played ones too, newest first (`reloadRecent`).
    public private(set) var recent: [PodcastEpisode] = []
    /// Feeds being fetched now.
    public private(set) var refreshing: Set<String> = []
    /// Why each feed's last fetch failed; gone after one that worked.
    public private(set) var failures: [String: String] = [:]
    /// The listener subscribed or unsubscribed (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onShowsChange: (@MainActor () -> Void)?
    /// A place was saved or an episode marked (not after `adoptProgress`), for iCloud sync.
    @ObservationIgnored public var onProgressChange: (@MainActor () -> Void)?
    @ObservationIgnored private let store: PodcastStore?
    @ObservationIgnored private var fetchedAt: [String: Date] = [:]

    /// `store`: where to keep it all; nil keeps it in memory only (isolated QA data).
    public init(store: PodcastStore?) {
        self.store = store
        // Read at once: iCloud sync asks for the list at launch, and an empty list then would read as every show removed.
        do {
            shows = try store?.loadShows() ?? []
            progress = try store?.loadProgress() ?? [:]
        } catch {
            Diagnostics.shared.record(.error, "podcasts", "read failed: \(error)")
        }
    }

    /// Whether the library is kept on the device; false for isolated QA data, which lives in memory only.
    public var isSaved: Bool { store != nil }

    public func show(_ feed: URL) -> PodcastShow? { shows.first { $0.feed == feed } }
    public func isSubscribed(_ feed: URL) -> Bool { show(feed) != nil }

    // MARK: Subscribing

    public func subscribe(_ show: PodcastShow, episodes: [PodcastEpisode]) {
        guard !isSubscribed(show.feed) else { return }
        var show = show
        show.added = Date()
        shows.append(show)
        sortShows()
        store?.save(shows: shows)
        if !episodes.isEmpty {
            self.episodes[show.id] = episodes
            fetchedAt[show.id] = Date()
            store?.save(episodes: episodes, feed: show.feed)
        }
        mergeRecent(episodes)
        onShowsChange?()
    }

    public func unsubscribe(_ feed: URL) {
        guard isSubscribed(feed) else { return }
        shows.removeAll { $0.feed == feed }
        forget(feed)
        store?.save(shows: shows)
        onShowsChange?()
    }

    /// Turns a show on or off. An off show is not refreshed and its episodes leave the newest
    /// list; they stay saved, and its page still opens.
    public func setEnabled(_ feed: URL, _ enabled: Bool) {
        guard let index = shows.firstIndex(where: { $0.feed == feed }), shows[index].isEnabled != enabled else { return }
        shows[index].enabled = enabled
        if enabled {
            Task { await reloadRecent() }
        } else {
            recent.removeAll { $0.feed == feed }
        }
        store?.save(shows: shows)
    }

    /// Adds the shows an OPML list marks as podcasts, without fetching them: each carries the
    /// list's name for it until its first refresh. Shows already subscribed are left as they
    /// are. One save however many there are; returns how many were new.
    @discardableResult
    public func add(_ outlines: [FeedOutline]) -> Int {
        var known = Set(shows.map(\.id))
        let new = outlines.compactMap { outline -> PodcastShow? in
            guard known.insert(outline.address.absoluteString).inserted else { return nil }
            let title = outline.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return PodcastShow(feed: outline.address, title: title.isEmpty ? (outline.address.host() ?? outline.address.absoluteString) : title)
        }
        guard !new.isEmpty else { return 0 }
        shows.append(contentsOf: new)
        sortShows()
        store?.save(shows: shows)
        onShowsChange?()
        return new.count
    }

    private func forget(_ feed: URL) {
        episodes[feed.absoluteString] = nil
        fetchedAt[feed.absoluteString] = nil
        failures[feed.absoluteString] = nil
        recent.removeAll { $0.feed == feed }
        store?.removeEpisodes(feed: feed)
    }

    private func sortShows() {
        shows.sort { ($0.latest ?? $0.added, $0.title) > ($1.latest ?? $1.added, $1.title) }
    }

    // MARK: Episodes

    /// A subscribed show's saved episodes, read once (off the main thread) when its page first opens.
    public func loadEpisodes(_ feed: URL) async {
        guard episodes[feed.absoluteString] == nil, let store else { return }
        let saved = await Task.detached(priority: .userInitiated) { (try? store.episodes(feed: feed)) ?? [] }.value
        guard episodes[feed.absoluteString] == nil, isSubscribed(feed) else { return }
        episodes[feed.absoluteString] = saved
    }

    /// The newest episodes across the subscriptions, read again from the saved episodes.
    public func reloadRecent(limit: Int = 100) async {
        guard let store else { return }
        let feeds = Set(shows.filter(\.isEnabled).map(\.id))
        let saved = await Task.detached(priority: .userInitiated) { (try? store.recentEpisodes(limit: limit)) ?? [] }.value
        recent = saved.filter { feeds.contains($0.feed.absoluteString) }
    }

    private func mergeRecent(_ incoming: [PodcastEpisode], limit: Int = 100) {
        guard !incoming.isEmpty else { return }
        let feeds = Set(incoming.map(\.feed))
        let off = Set(shows.filter { !$0.isEnabled }.map(\.feed))
        recent = Array((recent.filter { !feeds.contains($0.feed) } + incoming.filter { $0.published != nil && !off.contains($0.feed) })
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }.prefix(limit))
    }

    /// Fetches a feed: a subscribed show's episodes and names are updated and saved; any other is only returned (a show
    /// looked at before subscribing). Throws when it can't be fetched or isn't a feed.
    /// `appleID`: the show's ID in Apple's directory, when known (a subscribed show keeps its own). When the feed can't be
    /// fetched or read, the episodes come from the directory instead (`PodcastDirectory.show(appleID:)`); they carry the
    /// feed's own episode keys, so places and played marks stay when the feed works again.
    @discardableResult
    public func refresh(_ feed: URL, appleID: Int? = nil, http: HTTPClient = HTTPClient(), retainEpisodes: Bool = true) async throws -> (show: PodcastShow, episodes: [PodcastEpisode]) {
        let key = feed.absoluteString
        let appleID = appleID ?? show(feed)?.appleID
        refreshing.insert(key)
        defer { refreshing.remove(key) }
        do {
            var parsed: (show: PodcastShow, episodes: [PodcastEpisode])
            do {
                let (data, finalURL) = try await http.get(feed, fresh: true, limit: PodcastFeed.fetchLimit)
                parsed = try await Task.detached(priority: .userInitiated) {
                    try PodcastFeed.read(data, feed: feed, baseURL: finalURL)
                }.value
            } catch {
                guard let appleID, !(error is CancellationError) else { throw error }
                do {
                    parsed = try await PodcastDirectory.show(appleID: appleID, feed: feed, http: http)
                } catch let fallback {
                    Diagnostics.shared.record(.info, "podcasts", "directory fallback failed id=\(appleID): \(fallback)")
                    throw error
                }
                Diagnostics.shared.record(.info, "podcasts", "feed unreadable host=\(feed.host() ?? "-") (\(error)); \(parsed.episodes.count) episodes from the directory")
                // Apple lists only the newest 300. Keep saved episodes it leaves out, even before the show's page opens.
                var stored: [PodcastEpisode]?
                if episodes[key] == nil, let store, isSubscribed(feed) {
                    stored = try await Task.detached { try store.episodes(feed: feed) }.value
                }
                if let saved = episodes[key] ?? stored, !saved.isEmpty, isSubscribed(feed) {
                    var seen = Set<String>()
                    let merged = (parsed.episodes + saved).filter { seen.insert($0.guid).inserted }
                    parsed.episodes = Array(merged.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
                        .prefix(PodcastFeed.episodeLimit))
                    parsed.show.latest = parsed.episodes.first?.published
                }
            }
            try Task.checkCancellation()
            parsed.show.appleID = appleID
            failures[key] = nil
            fetchedAt[key] = Date()
            guard let index = shows.firstIndex(where: { $0.feed == feed }) else { return parsed }
            var show = parsed.show
            show.added = shows[index].added
            show.enabled = shows[index].enabled
            let learned = shows[index].appleID != show.appleID
            shows[index] = show
            sortShows()
            if retainEpisodes || episodes[key] != nil { episodes[key] = parsed.episodes }
            store?.save(shows: shows)
            store?.save(episodes: parsed.episodes, feed: feed)
            mergeRecent(parsed.episodes)
            // The Apple ID, newly found, goes to the other devices so their refreshes can fall back too.
            if learned { onShowsChange?() }
            return (show, parsed.episodes)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            failures[key] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Diagnostics.shared.record(.info, "podcasts", "refresh failed host=\(feed.host() ?? "-"): \(error)")
            throw error
        }
    }

    /// Alert checks leave unopened shows on disk, including when reusing a recent fetch.
    public func alertEpisodes(_ feed: URL) async -> [PodcastEpisode] {
        guard !Task.isCancelled, Incognito.remembers(.music), show(feed)?.isEnabled == true else { return [] }
        if isStale(feed) { return (try? await refresh(feed, retainEpisodes: false).episodes) ?? [] }
        if let loaded = episodes[feed.absoluteString] { return loaded }
        guard let store else { return [] }
        return await Task.detached { (try? store.episodes(feed: feed)) ?? [] }.value
    }

    /// Fetches the subscriptions not fetched in the last `refreshInterval` (all of them when `force`), four at a time.
    public func refreshAll(force: Bool = false, http: HTTPClient = HTTPClient()) async {
        let now = Date()
        let due = shows.filter(\.isEnabled).map(\.feed).filter { feed in
            force || fetchedAt[feed.absoluteString].map { now.timeIntervalSince($0) > Self.refreshInterval } ?? true
        }
        guard !due.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var pending = due[...]
            for _ in 0..<min(4, pending.count) {
                let feed = pending.removeFirst()
                group.addTask { _ = try? await self.refresh(feed, http: http) }
            }
            while await group.next() != nil, let feed = pending.popFirst() {
                group.addTask { _ = try? await self.refresh(feed, http: http) }
            }
        }
    }

    /// Whether a show's page should fetch it on opening: never fetched since launch, or not lately.
    public func isStale(_ feed: URL) -> Bool {
        fetchedAt[feed.absoluteString].map { Date().timeIntervalSince($0) > Self.refreshInterval } ?? true
    }

    // MARK: Listening

    public func state(of episode: PodcastEpisode) -> PodcastEpisodeState {
        PodcastEpisodeState(progress[episode.id], duration: episode.duration)
    }

    public func resumePosition(of episode: PodcastEpisode) -> Double? { progress[episode.id]?.resumePosition }

    /// What "play a podcast" starts (#8377): the newest episode not yet played, from the recent
    /// list New Episodes shows; nil when caught up.
    public var nextToPlay: PodcastEpisode? { recent.first { state(of: $0) != .played } }

    /// Whether a downloaded episode is deleted once it has been played (#8140).
    public nonisolated static let deleteAfterPlayedKey = "podcast.deleteAfterPlayed"
    public static var deleteAfterPlayed: Bool {
        get { UserDefaults.standard.bool(forKey: deleteAfterPlayedKey) }
        set { UserDefaults.standard.set(newValue, forKey: deleteAfterPlayedKey) }
    }

    /// An episode came to count as played, here or on another device.
    @ObservationIgnored public var onPlayed: (@MainActor () -> Void)?

    /// The saved episodes among `downloads` played since they were saved, without the one `playing`. One saved again after
    /// it was played, to hear once more, stays until it has been.
    public func playedDownloads(in downloads: [MusicDownload], playing: String?) -> [String] {
        downloads.filter { item in
            guard item.status == .completed, let key = item.track.source?.podcastKey, key != playing,
                  let place = progress[key], place.played else { return false }
            return place.updated > item.finished ?? item.created
        }.map(\.id)
    }

    /// How many episodes Download Latest Unplayed Episodes takes at once.
    public nonisolated static let bulkDownloads = 10
    /// The newest episodes not played yet, for that button.
    public func latestUnplayed(_ episodes: [PodcastEpisode]) -> [PodcastEpisode] {
        Array(episodes.filter { state(of: $0) != .played }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }.prefix(Self.bulkDownloads))
    }

    /// Where listening to an episode is, as the player reports it every few seconds.
    public func record(_ key: String, position: Double, duration: Double) {
        let value = PodcastProgress.listened(position: position, duration: duration)
        let wasPlayed = progress[key]?.played ?? false
        // Back at its start when it has ended, an episode is still played: until it is really heard again.
        if wasPlayed, !value.played, value.position < PodcastProgress.resumeFloor { return }
        if let old = progress[key], old.played == value.played, abs(old.position - value.position) < 1, old.duration == value.duration { return }
        progress[key] = value
        store?.save(progress: [key: value])
        onProgressChange?()
        if value.played && !wasPlayed { onPlayed?() }
    }

    public func setPlayed(_ played: Bool, _ episodes: [PodcastEpisode]) {
        var changed: [String: PodcastProgress] = [:]
        for episode in episodes where (progress[episode.id]?.played ?? false) != played || progress[episode.id]?.resumePosition != nil {
            changed[episode.id] = .marked(played: played, duration: progress[episode.id]?.duration ?? episode.duration ?? 0)
        }
        guard !changed.isEmpty else { return }
        progress.merge(changed) { _, new in new }
        store?.save(progress: changed)
        onProgressChange?()
        if played { onPlayed?() }
    }

    // MARK: iCloud sync

    /// Every subscription by feed address, without what a fetch changes.
    public var syncValues: [String: PodcastShow] {
        Dictionary(shows.map { ($0.id, $0.syncCopy) }, uniquingKeysWith: { first, _ in first })
    }

    /// The subscriptions merged with other devices': a show subscribed elsewhere arrives (fetched when Podcasts opens),
    /// one unsubscribed elsewhere leaves with its episodes. What this device fetched of a show it keeps.
    public func adopt(_ synced: [CloudSyncItem<PodcastShow>]) {
        let local = Dictionary(shows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let merged = synced.compactMap { item -> PodcastShow? in
            guard seen.insert(item.value.id).inserted else { return nil }
            guard var mine = local[item.value.id] else { return item.value }
            if mine.appleID == nil { mine.appleID = item.value.appleID }
            return mine
        }
        for show in shows where !seen.contains(show.id) { forget(show.feed) }
        guard merged != shows else { return }
        shows = merged
        sortShows()
        store?.save(shows: shows)
    }

    /// The newest places, `syncedProgressLimit` at most, by episode key.
    public func progressSyncValues(limit: Int = PodcastLibrary.syncedProgressLimit) -> [String: PodcastProgress] {
        Dictionary(progress.sorted { ($0.value.updated, $0.key) > ($1.value.updated, $1.key) }.prefix(limit).map { ($0.key, $0.value) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// Places from other devices: each one newer than this device's wins. None is dropped here: iCloud carries only the
    /// newest, and an older place missing from it is not a removal.
    public func adoptProgress(_ synced: [CloudSyncItem<PodcastProgress>]) {
        var changed: [String: PodcastProgress] = [:]
        for item in synced where (progress[item.id]?.updated ?? .distantPast) < item.value.updated {
            changed[item.id] = item.value
        }
        guard !changed.isEmpty else { return }
        progress.merge(changed) { _, new in new }
        store?.save(progress: changed)
    }
}

/// Apple's public podcast directory (the iTunes Search API, no key): finding a show by name, and an Apple Podcasts link's
/// feed. Only the feed address is taken from it; the show itself comes from its feed.
public enum PodcastDirectory {
    public struct Result: Hashable, Sendable, Identifiable {
        public var id: Int
        public var title: String
        public var author: String?
        public var feed: URL
        public var artwork: URL?
        public var genre: String?
        public var episodeCount: Int?
    }

    private struct Response: Decodable {
        struct Entry: Decodable {
            var collectionId: Int?
            var collectionName: String?
            var artistName: String?
            var feedUrl: String?
            var artworkUrl600: String?
            var artworkUrl100: String?
            var primaryGenreName: String?
            var trackCount: Int?
        }
        var results: [Entry]
    }

    /// The store to search: the device's region, which decides which shows the directory lists.
    public static var country: String {
        let region = Locale.current.region?.identifier ?? ""
        return region.count == 2 ? region.lowercased() : "us"
    }

    public static func searchURL(_ term: String, country: String = PodcastDirectory.country) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [.init(name: "media", value: "podcast"), .init(name: "entity", value: "podcast"),
                                  .init(name: "limit", value: "40"), .init(name: "country", value: country),
                                  .init(name: "term", value: term)]
        return components?.url
    }

    /// The directory's answer as shows, those without a feed address left out (Apple lists some it only streams).
    public static func results(_ data: Data) throws -> [Result] {
        var seen = Set<String>()
        return try JSONDecoder().decode(Response.self, from: data).results.compactMap { entry in
            guard let id = entry.collectionId, let title = entry.collectionName,
                  let feed = entry.feedUrl.flatMap({ FeedParser.address($0, base: nil) }),
                  seen.insert(feed.absoluteString).inserted else { return nil }
            let artwork = (entry.artworkUrl600 ?? entry.artworkUrl100).flatMap { FeedParser.address($0, base: nil) }
            return Result(id: id, title: title, author: entry.artistName, feed: feed, artwork: artwork,
                          genre: entry.primaryGenreName, episodeCount: entry.trackCount)
        }
    }

    public static func search(_ term: String, http: HTTPClient = HTTPClient()) async throws -> [Result] {
        guard let url = searchURL(term) else { return [] }
        return try results(try await http.get(url, fresh: true).0)
    }

    /// A web address typed or pasted on its own (one http(s) link, nothing else): a feed or an Apple Podcasts page.
    public static func link(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace) else { return nil }
        return FeedParser.address(text, base: nil)
    }

    /// The show ID in an Apple Podcasts link (`https://podcasts.apple.com/cn/podcast/name/id1234567890`, with or without
    /// the country, an episode's `?i=` or the scheme, or the older itunes.apple.com form), also when the link sits in other
    /// words, as Apple's Share button copies it ("Listen to … on Apple Podcasts. https://…"). An episode link gives its show.
    public static func appleID(in text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.range(of: #"(?i)(?<![./=?&%#])(https?://)?(podcasts|itunes)\.apple\.com(/[^\s"'<>]*)?"#, options: .regularExpression)
        else { return nil }
        var link = String(text[match])
        if !link.lowercased().hasPrefix("http") { link = "https://" + link }
        guard let url = URL(string: link),
              let host = url.host()?.lowercased(), host == "podcasts.apple.com" || host == "itunes.apple.com" else { return nil }
        if let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value.flatMap(Int.init) {
            return id
        }
        // The digits only, so a full stop or quote pasted onto the end of the link doesn't lose the ID.
        return url.pathComponents.last { $0.hasPrefix("id") }.flatMap { Int($0.dropFirst(2).prefix { $0.isASCII && $0.isNumber }) }
    }

    /// The feed of the show an Apple Podcasts link points at.
    public static func feed(appleID id: Int, http: HTTPClient = HTTPClient()) async throws -> Result? {
        guard let url = URL(string: "https://itunes.apple.com/lookup?entity=podcast&id=\(id)") else { return nil }
        return try results(try await http.get(url, fresh: true).0).first
    }

    // MARK: Episodes from the directory

    /// Apple's list of a show's episodes (the newest 300), for when its feed can't be read: some hosts refuse feed
    /// requests from some networks while the episode files themselves still play.
    public static func episodesURL(appleID id: Int, country: String = PodcastDirectory.country) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [.init(name: "id", value: String(id)), .init(name: "entity", value: "podcastEpisode"),
                                  .init(name: "limit", value: "300"), .init(name: "country", value: country)]
        return components?.url
    }

    /// One entry of a lookup: the show (`wrapperType` "track") or an episode ("podcastEpisode"). Every field is optional
    /// and read leniently, so one odd value doesn't lose the whole list.
    private struct LookupEntry: Decodable {
        var wrapperType: String?
        var collectionName: String?
        var artistName: String?
        var feedUrl: String?
        var collectionViewUrl: String?
        var artworkUrl600: String?
        var artworkUrl100: String?
        var trackName: String?
        var trackViewUrl: String?
        var releaseDate: String?
        var trackTimeMillis: Double?
        var episodeUrl: String?
        var episodeGuid: String?
        var description: String?
        var shortDescription: String?
        var episodeFileExtension: String?
        var episodeContentType: String?

        private enum Key: String, CodingKey {
            case wrapperType, collectionName, artistName, feedUrl, collectionViewUrl, artworkUrl600, artworkUrl100, trackName,
                 trackViewUrl, releaseDate, trackTimeMillis, episodeUrl, episodeGuid, description, shortDescription,
                 episodeFileExtension, episodeContentType
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func text(_ key: Key) -> String? {
                (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
            }
            wrapperType = text(.wrapperType); collectionName = text(.collectionName); artistName = text(.artistName)
            feedUrl = text(.feedUrl); collectionViewUrl = text(.collectionViewUrl)
            artworkUrl600 = text(.artworkUrl600); artworkUrl100 = text(.artworkUrl100)
            trackName = text(.trackName); trackViewUrl = text(.trackViewUrl); releaseDate = text(.releaseDate)
            trackTimeMillis = (try? c.decodeIfPresent(Double.self, forKey: .trackTimeMillis)).flatMap { $0 }
                ?? text(.trackTimeMillis).flatMap(Double.init)
            episodeUrl = text(.episodeUrl); episodeGuid = text(.episodeGuid)
            description = text(.description); shortDescription = text(.shortDescription)
            episodeFileExtension = text(.episodeFileExtension); episodeContentType = text(.episodeContentType)
        }
    }

    private struct Lookup: Decodable {
        var results: [Failable]
        struct Failable: Decodable {
            var entry: LookupEntry?
            init(from decoder: Decoder) throws { entry = try? LookupEntry(from: decoder) }
        }
    }

    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// A show and its episodes from a lookup's answer (`episodesURL`), newest first. `feed` is the show's identity
    /// (the subscription's address); the episodes take the feed's own keys (`episodeGuid`), so places kept while the
    /// feed was read stay theirs. Nil when the answer lists neither the show nor an episode.
    public static func show(lookup data: Data, appleID: Int, feed: URL?) throws -> (show: PodcastShow, episodes: [PodcastEpisode])? {
        let entries = try JSONDecoder().decode(Lookup.self, from: data).results.compactMap(\.entry)
        let podcast = entries.first { $0.wrapperType == "track" }
        guard let feed = feed ?? (podcast?.feedUrl ?? entries.first?.feedUrl).flatMap({ FeedParser.address($0, base: nil) }) else {
            return nil
        }
        var seen = Set<String>()
        let episodes = entries.filter { $0.wrapperType == "podcastEpisode" }.enumerated().compactMap { offset, entry -> (Int, PodcastEpisode)? in
            guard let audio = entry.episodeUrl.flatMap({ FeedParser.address($0, base: nil) }) else { return nil }
            let guid = entry.episodeGuid ?? audio.absoluteString
            guard seen.insert(guid).inserted else { return nil }
            let ext = (entry.episodeFileExtension ?? audio.pathExtension).lowercased()
            let video = entry.episodeContentType?.lowercased() == "video"
            let type = switch ext {
            case "mp3", "mpga": "audio/mpeg"
            case "m4a", "m4b": "audio/mp4"
            case "mp4", "m4v": video ? "video/mp4" : "audio/mp4"
            case "mov": "video/quicktime"
            case "": video ? "video/mp4" : "audio/mpeg"
            default: (video ? "video/" : "audio/") + ext
            }
            let summary = (entry.description ?? entry.shortDescription)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let duration = entry.trackTimeMillis.map { $0 / 1000 }.flatMap { $0 > 0 ? $0 : nil }
            return (offset, PodcastEpisode(feed: feed, guid: guid, title: entry.trackName ?? audio.deletingPathExtension().lastPathComponent,
                                           published: entry.releaseDate.flatMap(date), duration: duration,
                                           summary: summary.flatMap { $0.isEmpty ? nil : String($0.prefix(PodcastFeed.summaryLimit)) },
                                           audio: audio, type: type,
                                           image: entry.artworkUrl600.flatMap { FeedParser.address($0, base: nil) },
                                           link: entry.trackViewUrl.flatMap { FeedParser.address($0, base: nil) }))
        }.sorted { lhs, rhs in
            switch (lhs.1.published, rhs.1.published) {
            case let (l?, r?) where l != r: return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.0 < rhs.0
            }
        }.prefix(PodcastFeed.episodeLimit).map(\.1)
        guard podcast != nil || !episodes.isEmpty else { return nil }
        let title = podcast?.collectionName ?? entries.first?.collectionName ?? feed.host() ?? feed.absoluteString
        let show = PodcastShow(feed: feed, title: title, author: podcast?.artistName,
                               image: (podcast?.artworkUrl600 ?? podcast?.artworkUrl100).flatMap { FeedParser.address($0, base: nil) },
                               link: podcast?.collectionViewUrl.flatMap { FeedParser.address($0, base: nil) },
                               fetched: Date(), latest: episodes.compactMap(\.published).max(), appleID: appleID)
        return (show, episodes)
    }

    /// A show and its episodes as Apple's directory lists them; throws `PodcastFeedError.noEpisodeList` when it lists none.
    public static func show(appleID id: Int, feed: URL?, http: HTTPClient = HTTPClient()) async throws -> (show: PodcastShow, episodes: [PodcastEpisode]) {
        guard let url = episodesURL(appleID: id) else { throw PodcastFeedError.noEpisodeList }
        let data = try await http.get(url, fresh: true, limit: PodcastFeed.fetchLimit).0
        guard let found = try await Task.detached(priority: .userInitiated, operation: { try show(lookup: data, appleID: id, feed: feed) }).value,
              !found.episodes.isEmpty else { throw PodcastFeedError.noEpisodeList }
        return found
    }
}
