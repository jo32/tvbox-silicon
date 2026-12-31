import Foundation
import Observation

/// How big Playback History draws its posters (#6227). Medium is the grid the page always had; on an iPhone Large is
/// two to a row and Small four, so each choice looks different.
public enum HistoryPosterSize: String, CaseIterable, Identifiable, Sendable {
    case large, medium, small
    public static let key = "history.posterSize"
    public var id: String { rawValue }
    /// The narrowest a poster may be, from the width the platform's poster grids use.
    public func minimumWidth(standard: Double) -> Double {
        switch self {
        case .large: (standard * 1.3).rounded()
        case .medium: standard
        case .small: (standard * 0.73).rounded()
        }
    }
}

/// Settings → Watch Now: History and Continue Watching add the file's size and picture quality to an episode's
/// number, read from its file name ("第1集 · 5.4GB · 2160p", #595). Off by default.
public enum HistoryFileDetails {
    public static let key = "showsHistoryFileDetails"
}

/// Catalog identity only: an expiring stream URL or its authorization headers must
/// never become the address used to resume a saved episode.
public struct PlaybackHistoryContext: Codable, Hashable, Sendable {
    public let origin: URL
    public let sourceKey: String
    public let sourceName: String
    public let videoID: String
    public let videoName: String
    public let poster: URL?
    public let episodeID: String
    public let episodeName: String
    public let episodeFlag: String
    public var year: String?
    /// Only validated public official pages are retained, never signed stream addresses.
    public var officialPage: URL?
    public var posterHeaders: [String: String]?
    /// How many episodes the line being watched had when it played (#4391), so a history card can say
    /// "共 40 集" beside the episode and its times. Nil for a film, a single episode, and history saved
    /// before this was kept: those cards simply leave the total out.
    public var episodeTotal: Int?
    public var id: String { EpisodeSkipSettings.scope(origin: origin, source: sourceKey, video: videoID) }
    /// The title as the viewer sees it (#2064): the source's key and the video's ID and name, whatever subscription
    /// address it was watched under. A subscription whose address changed here (`moveOrigin`), or that another device
    /// reaches at another address, keeps its titles under the old address there, and iCloud brings both lines back.
    /// Cloud Files keys its titles by drive, so there the address stays part of it. Only what the history shows is
    /// folded by it; `id` stays what sync, resume and the caches key on.
    public var titleKey: String {
        let place = sourceKey == CloudFiles.sourceKey ? origin.absoluteString : ""
        return [place, sourceKey, videoID, videoName].joined(separator: "\u{1F}")
    }

    /// The video's name as shown, following the season line being watched (#9058, `SeasonTitles.title(_:following:)`).
    /// Identity (`id`, `titleKey`, sync) keeps the saved name.
    public var displayVideoName: String { SeasonTitles.title(videoName, following: episodeFlag) }

    /// The title the player shows: the video and its episode, except when the two
    /// are the same and would read twice ("第1集 · 第1集", #2363).
    public var displayName: String { Self.displayName(video: displayVideoName, episode: episodeName) }

    /// The player header's visible name, distinct from the stored catalog/history identity. If the catalog title
    /// is exactly the line's first video's name and the current video is unnumbered, lead with the current video
    /// alone: otherwise the unchanged first title fills the marquee before its new episode text can be seen (#9012).
    public func playerTitle(linesNamedAfterFirstEpisode: Set<String>) -> String {
        let episode = episodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard linesNamedAfterFirstEpisode.contains(episodeFlag), !episode.isEmpty,
              episode != videoName.trimmingCharacters(in: .whitespacesAndNewlines),
              TMDBMatch.episodeNumber(episode) == nil else { return displayName }
        return episode
    }

    /// "video · episode", or one of them when the other is empty or the two are the same name.
    public static func displayName(video: String, episode: String, language: String? = nil) -> String {
        let video = video.trimmingCharacters(in: .whitespacesAndNewlines)
        let episode = EpisodeLabels.displayLabel(episode.trimmingCharacters(in: .whitespacesAndNewlines), language: language)
        guard !episode.isEmpty else { return video }
        guard video.lowercased() != episode.lowercased() else { return video }
        return video.isEmpty ? episode : "\(video) · \(episode)"
    }

    public init(origin: URL, sourceKey: String, sourceName: String, videoID: String, videoName: String,
                poster: URL? = nil, episodeID: String, episodeName: String, episodeFlag: String) {
        self.origin = origin; self.sourceKey = sourceKey; self.sourceName = sourceName
        self.videoID = videoID; self.videoName = videoName; self.poster = poster.flatMap(PosterResource.storable).map(MediaServerArtwork.stripped)
        self.episodeID = episodeID; self.episodeName = episodeName; self.episodeFlag = episodeFlag
    }

    enum CodingKeys: String, CodingKey {
        case origin, sourceKey, sourceName, videoID, videoName, poster, episodeID, episodeName, episodeFlag, year, officialPage,
             posterHeaders, episodeTotal
    }

    /// As saved, except a media server's token in the poster's address (Emby's `api_key`, kept by history saved before
    /// #3673's review): it is dropped as the entry is read, so it stays out when the history is saved and synced again.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        origin = try saved.decode(URL.self, forKey: .origin)
        sourceKey = try saved.decode(String.self, forKey: .sourceKey)
        sourceName = try saved.decode(String.self, forKey: .sourceName)
        videoID = try saved.decode(String.self, forKey: .videoID)
        videoName = try saved.decode(String.self, forKey: .videoName)
        poster = try saved.decodeIfPresent(URL.self, forKey: .poster).flatMap(PosterResource.storable).map(MediaServerArtwork.stripped)
        episodeID = try saved.decode(String.self, forKey: .episodeID)
        episodeName = try saved.decode(String.self, forKey: .episodeName)
        episodeFlag = try saved.decode(String.self, forKey: .episodeFlag)
        year = try saved.decodeIfPresent(String.self, forKey: .year)
        officialPage = try saved.decodeIfPresent(URL.self, forKey: .officialPage)
        posterHeaders = try saved.decodeIfPresent([String: String].self, forKey: .posterHeaders)
        episodeTotal = try saved.decodeIfPresent(Int.self, forKey: .episodeTotal)
    }

    public init(origin: URL, site: Site, video: Video, episode: Episode) {
        self.init(origin: site.origin(or: origin), sourceKey: site.sourceKey, sourceName: site.name, videoID: video.id,
                  videoName: video.name, poster: video.poster, episodeID: episode.id,
                  episodeName: episode.name, episodeFlag: episode.flag)
        year = video.year
        episodeTotal = Self.episodeTotal(in: video.episodes, flag: episode.flag)
        posterHeaders = video.posterHeaders.isEmpty ? nil : video.posterHeaders
        officialPage = OfficialVideoPage.validated(episode.address)
    }

    /// Episodes on the line being watched; other lines are the same title another way, not more of it.
    /// One or none is a film, which has no total worth printing.
    public static func episodeTotal(in episodes: [Episode], flag: String) -> Int? {
        let count = episodes.filter { $0.flag == flag }.count
        return count > 1 ? count : nil
    }

    /// The same place under a subscription's new address (#982).
    public func moved(to origin: URL) -> Self {
        var context = PlaybackHistoryContext(origin: origin, sourceKey: sourceKey, sourceName: sourceName, videoID: videoID, videoName: videoName,
                                             poster: poster, episodeID: episodeID, episodeName: episodeName, episodeFlag: episodeFlag)
        context.year = year; context.officialPage = officialPage; context.posterHeaders = posterHeaders
        context.episodeTotal = episodeTotal
        return context
    }

    /// Names survive list reordering. Never silently resume a different episode
    /// just because a source now gives it the saved numeric index.
    public func episode(in episodes: [Episode]) -> Episode? {
        let matches = episodes.filter { $0.flag == episodeFlag && $0.name == episodeName }
        if let exact = matches.first(where: { $0.id == episodeID }) { return exact }
        if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        // A media server's version now has its size after its name (#10533): "4K" watched before is "4K [2.1 GB]".
        if let sized = episodes.first(where: { $0.flag == episodeFlag && $0.id == episodeID && $0.name.hasPrefix(episodeName + " [") }) { return sized }
        // Drive aggregators (CatPaw 玩偶, 花卷, 观影...) number a drive's lines by the shares that answered this time:
        // 百度原画 with one share, 百度原画#01 and #02 once the page lists another, or once one share fails on this
        // device or this time. The same file then sits on a line of another number (#2994, #2922). Its name, with the
        // file's size and folder, is still unique there.
        let line = Self.lineFamily(episodeFlag)
        let renumbered = episodes.filter { $0.flag != episodeFlag && Self.lineFamily($0.flag) == line && $0.name == episodeName }
        return renumbered.count == 1 ? renumbered.first : nil
    }

    /// Only Continue Watching has a fresh, complete list to tell a renamed line from a partial result.
    public func resumeEpisode(inFreshDetail episodes: [Episode]) -> Episode? {
        if let match = episode(in: episodes) { return match }
        // A Bilibili video of one part is that video whatever its uploader calls it now (#11073).
        if sourceKey == Bilibili.siteKey, episodes.count == 1 { return episodes.first }
        // A source renames its episode files outright ("[1.5GB]1-4K.mp4" becomes "E01.mp3", #8588): the saved
        // name is gone from its own line, but the episode number is still there, and only once. A number two
        // episodes of the line share identifies neither, so that stays a miss, as does a number only another
        // line carries.
        if let number = CatalogDanmakuMatcher.episodeNumber(episodeName) {
            let sameLine = episodes.filter { $0.flag == episodeFlag && CatalogDanmakuMatcher.episodeNumber($0.name) == number }
            if sameLine.count == 1 { return sameLine.first }
            if !sameLine.isEmpty { return nil }
        }
        guard !episodeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !episodes.contains(where: { $0.flag == episodeFlag }) else { return nil }
        let named = episodes.filter { $0.name == episodeName }
        if named.count == 1 { return named.first }
        // The line itself was renumbered among a drive's shares and its files renamed with it: the number,
        // once across that line family, is what is left to go by.
        guard let number = CatalogDanmakuMatcher.episodeNumber(episodeName) else { return nil }
        let line = Self.lineFamily(episodeFlag)
        let family = episodes.filter { Self.lineFamily($0.flag) == line && CatalogDanmakuMatcher.episodeNumber($0.name) == number }
        return family.count == 1 ? family.first : nil
    }

    /// A line's name without the share number a drive aggregator adds when a drive has more than one share
    /// ("百度原画#02" → "百度原画", "夸克极速#1" → "夸克极速"). Other names stay as they are.
    static func lineFamily(_ flag: String) -> Substring {
        guard let mark = flag.lastIndex(of: "#"), mark > flag.startIndex else { return flag[...] }
        let number = flag[flag.index(after: mark)...]
        return !number.isEmpty && number.allSatisfy({ $0.isASCII && $0.isNumber }) ? flag[..<mark] : flag[...]
    }

    /// Why `episode(in:)` finds nothing, for the resume failure report. It names no episode or line, only what went
    /// missing: "empty" (no episodes at all), "line" (the saved line is gone), "name" (the line is there without the
    /// episode), either with "-other" when another line still has an episode of that name, or "ambiguous" (the line
    /// has that name more than once, none with the saved id). Nil when it is found.
    public func missingEpisodeReason(in episodes: [Episode]) -> String? {
        guard episode(in: episodes) == nil else { return nil }
        guard !episodes.isEmpty else { return "empty" }
        let line = episodes.filter { $0.flag == episodeFlag }
        if line.filter({ $0.name == episodeName }).count > 1 { return "ambiguous" }
        let elsewhere = episodes.contains { $0.flag != episodeFlag && $0.name == episodeName }
        return (line.isEmpty ? "line" : "name") + (elsewhere ? "-other" : "")
    }
}

extension PlaybackHistoryContext {
    /// What a resume says when the source no longer lists the record's episode (#5464): which episode it was and where
    /// it stopped, as the player writes a time (29:30, 1:58:08), so the viewer knows which one to pick again. A record
    /// with no position to speak of names the episode alone.
    public func episodeUnavailableMessage(stoppedAt position: Double?) -> String {
        let name = episodeName.isEmpty ? videoName : episodeName
        guard let position, position >= 1 else {
            return L10n.text("The saved episode %@ is no longer available from this source. Choose an episode again.", name)
        }
        let stopped = Duration.seconds(Int(position)).formatted(.time(pattern: position >= 3600 ? .hourMinuteSecond : .minuteSecond))
        return L10n.text("The saved episode %@ at %@ is no longer available from this source. Choose an episode again.", name, stopped)
    }
}

public struct PlaybackHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public let context: PlaybackHistoryContext
    public let position: Double
    public let duration: Double
    public let updatedAt: Date
    /// Marked as watched as a whole (#3833): finished, and out of Continue Watching until it is played again. Absent
    /// when false, so entries read and write as before.
    public var watched: Bool?
    /// Episodes played to their end (or marked watched), as `episodeKey`s (#7547): the marks an episode list shows
    /// come from this, never from guessing that everything before the episode watched last was watched — skipping
    /// ahead left the skipped episodes marked. Absent when none, so entries read and write as before.
    public var watchedEpisodes: [String]?
    public var id: String { context.id }
    public var completed: Bool { duration > 0 && position >= duration - 1 }
    /// Played into the credits, so Continue goes on to the next episode (#10620): `completed` alone
    /// wanted the last second, and stopping at the credit roll — the usual place to stop — resumed
    /// the same episode a minute or two from its end. A marked outro is taken at its word, unless a
    /// scene after the credits was marked too (`outroTail`), which still has to be watched. With no
    /// mark, only a long video in its last two minutes and past 92% counts, so a short episode or
    /// one stopped well before its credits is never called finished. This does not replace
    /// `completed`: progress, watched marks and resume positions keep the strict meaning.
    public func finished(outro: EpisodeSkipSettings? = nil) -> Bool {
        guard duration.isFinite, duration > 0, position.isFinite, position > 0 else { return false }
        if completed { return true }
        let remaining = duration - position
        guard remaining > 0 else { return true }
        if let outro, outro.outroTail == 0, let range = outro.outro(in: duration) {
            return position >= range.lowerBound
        }
        return duration >= 600 && remaining <= 120 && position / duration >= 0.92
    }
    public var isWatched: Bool { watched == true && completed }
    /// Just this play of this title (#10676). A later play, even on an older device, has another date.
    /// Keep the title and subscription address out of the list of dismissals.
    var dismissalKey: String { AgentToolKit.digest("\(updatedAt.timeIntervalSinceReferenceDate.bitPattern)|\(context.titleKey)") }
    public var resumePosition: Double { completed ? 0 : position }
    public var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }

    /// An episode as `watchedEpisodes` keeps it: its line and name, which survive the list being reordered or the
    /// source renumbering its ids, as `PlaybackHistoryContext.episode(in:)` matches.
    public static func episodeKey(flag: String, name: String) -> String { flag + "\u{1F}" + name }
    public static func episodeKey(_ episode: Episode) -> String { episodeKey(flag: episode.flag, name: episode.name) }
    public var episodeKey: String { Self.episodeKey(flag: context.episodeFlag, name: context.episodeName) }

    /// `watchedEpisodes` with this entry's own episode added once it is finished, and the previous entry's kept:
    /// a title's one entry carries the whole set from episode to episode.
    func carryingWatchedEpisodes(from previous: PlaybackHistoryEntry?) -> Self {
        var keys = previous?.watchedEpisodes ?? []
        // An entry saved before the set existed still proves its own episode, when that one was finished.
        if let previous, previous.completed, !keys.contains(previous.episodeKey) { keys.append(previous.episodeKey) }
        if completed, !keys.contains(episodeKey) { keys.append(episodeKey) }
        var entry = self
        entry.watchedEpisodes = keys.isEmpty ? nil : keys
        return entry
    }

    /// Where to start an episode again: the saved position when it is the episode this entry is about, so
    /// picking it from a list picks up where it stopped. Any other episode starts at 0, and so does an entry
    /// finished or barely started.
    public func resumePosition(for episode: Episode) -> Double? {
        guard context.episode(in: [episode]) != nil, resumePosition > 1 else { return nil }
        return resumePosition
    }

    /// Where `episode` starts when the viewer picks it from the video's `episodes`: as `resumePosition(for:)`, and also
    /// when it is this entry's episode on another of the video's lines (#1300), so a line too slow to watch, left for
    /// another, goes on from where it was instead of from the start. The same episode on another line has the same
    /// name there, else the same number (第01集, 第1集, 01); a film is each line's only video.
    public func resumePosition(for episode: Episode, among episodes: [Episode]) -> Double? {
        if let same = resumePosition(for: episode) { return same }
        guard resumePosition > 1, episode.flag != context.episodeFlag else { return nil }
        let line = episodes.filter { $0.flag == episode.flag }
        guard line.contains(episode) else { return nil }
        if episode.name == context.episodeName { return line.filter { $0.name == episode.name }.count == 1 ? resumePosition : nil }
        if let number = CatalogDanmakuMatcher.episodeNumber(episode.name), number == CatalogDanmakuMatcher.episodeNumber(context.episodeName) {
            return line.filter { CatalogDanmakuMatcher.episodeNumber($0.name) == number }.count == 1 ? resumePosition : nil
        }
        return line.count == 1 && episodes.filter { $0.flag == context.episodeFlag }.count <= 1 ? resumePosition : nil
    }

    /// Where `episode` starts when it is picked while `playing` plays, which was asked to start at `start`: from the
    /// saved `entry` when that is about `playing`. A line that failed before it showed anything saved nothing, and the
    /// entry is still the line before it: the next line then starts where the failed one was to start, not at 0 (#8691).
    public static func resumePosition(for episode: Episode, among episodes: [Episode], after playing: PlaybackHistoryContext,
                                      startedAt start: Double?, saved entry: PlaybackHistoryEntry?) -> Double? {
        if let entry, entry.context.episodeID == playing.episodeID { return entry.resumePosition(for: episode, among: episodes) }
        guard let start, start.isFinite else { return nil }
        return PlaybackHistoryEntry(context: playing, position: start, duration: 0, updatedAt: .now).resumePosition(for: episode, among: episodes)
    }

    /// What Continue plays on the video's page: the episode watched last, or, once that one is finished, the next
    /// one on its line. Nil when the details no longer list it or a finished episode was the line's last, so
    /// Play starts the line instead.
    public func continuation(in episodes: [Episode], outro: EpisodeSkipSettings? = nil) -> Episode? {
        finished(outro: outro) ? EpisodePlaylist(episodes).next(after: context) : context.episode(in: episodes)
    }

    public init(context: PlaybackHistoryContext, position: Double, duration: Double, updatedAt: Date) {
        self.context = context
        self.position = position
        self.duration = duration
        self.updatedAt = updatedAt
    }

    public static func resumeTarget(_ position: Double, duration: Double) -> Double? {
        guard position.isFinite, position >= 0, duration.isFinite, duration > 0 else { return nil }
        return min(position, max(0, duration - 0.25))
    }
}

extension PlaybackHistoryContext {
    /// The favorite this playback points at: the cloud file, or the whole video (matching the watch/detail page).
    /// The player's Like and the history row's share it (#6428).
    public func favoriteItem() -> FavoriteItem {
        if sourceKey == CloudFiles.sourceKey {
            return .cloud(FavoriteCloudFile(driveKey: episodeFlag, folderID: videoID, folderName: videoName, fileID: episodeID, fileName: episodeName, size: 0))
        }
        return .video(FavoriteVideo(origin: origin, sourceKey: sourceKey, sourceName: sourceName, videoID: videoID, videoName: videoName, poster: poster, posterHeaders: posterHeaders ?? [:], year: year))
    }
}

extension PlaybackHistoryEntry {
    /// The favorite this row points at: the cloud file, or the whole video (matching the watch/detail page).
    public func favoriteItem() -> FavoriteItem { context.favoriteItem() }
}

/// Watch Now's Up Next hero and Continue Watching shelf (#7932), worked out together so they always list the same
/// titles: every visible record not dismissed or marked watched as a whole, newest first. An episode played to its end is
/// finished (`completed`) but stays in Continue Watching until the whole title is marked watched (`isWatched`), so
/// Up Next keeps it instead of dropping it and showing an earlier, unfinished episode in its place.
public enum WatchNowQueue {
    public static func continueWatching(_ entries: [PlaybackHistoryEntry], excluding dismissed: Set<String> = []) -> [PlaybackHistoryEntry] {
        entries.filter { !$0.isWatched && (dismissed.isEmpty || !dismissed.contains($0.dismissalKey)) }
    }

    public static func upNext(_ entries: [PlaybackHistoryEntry], excluding dismissed: Set<String> = [], limit: Int = 5) -> [PlaybackHistoryEntry] {
        Array(continueWatching(entries, excluding: dismissed).prefix(limit))
    }
}

/// Shared by the library and player, bounded and atomically persisted outside
/// UserDefaults so a growing history does not hit its size limit: one row per title in the profile's `UserDatabase`,
/// or, without one, a JSON file.
@MainActor @Observable public final class PlaybackHistory {
    public static let shared = PlaybackHistory()
    public nonisolated static let limit = 200
    public private(set) var entries: [PlaybackHistoryEntry] = [] { didSet { revision &+= 1 } }
    /// Bumps whenever `entries` changes, so a list worked out from them can be kept until then (`Store.visibleHistory`).
    public private(set) var revision = 0
    public private(set) var persistenceError: String?
    private let file: URL
    @ObservationIgnored private let persistence: PlaybackHistoryPersistence
    @ObservationIgnored private var persistenceRevision: UInt64 = 0
    @ObservationIgnored private var entriesRevision: UInt64 = 0
    private let cache: MediaCache
    private let log: Diagnostics
    private let defaults: UserDefaults
    /// Called after the history changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    /// Separate from history: dismissing must never give an old position a newer sync date, and an older
    /// build writing its history back must not bring the card back with it.
    private static let dismissedKey = "history.dismissed.v1"
    public private(set) var dismissed: Set<String> = []
    @ObservationIgnored private var onDismissalsChange: (@MainActor () -> Void)?
    /// While it is on, playing records nothing: no entry, no resume position, nothing for sync (#3021).
    @ObservationIgnored public var incognito = Incognito.shared

    /// `file`: the JSON file the history was kept in (build 82 and earlier), read once into `database` and kept as it is,
    /// and where it is saved again when `database` can't be opened. `database`: the profile's `UserDatabase`; none
    /// keeps the history in `file`. Without `file`, the main profile's: both default.
    public init(file: URL? = nil, database: URL? = nil, cache: MediaCache = .shared, defaults: UserDefaults = .standard,
                log: Diagnostics = .shared) {
        self.cache = cache; self.defaults = defaults; self.log = log
        #if os(tvOS)
        let directory = URL.cachesDirectory
        #else
        let directory = URL.applicationSupportDirectory
        #endif
        self.file = file ?? directory.appending(path: "playback-history-v1.json")
        self.persistence = PlaybackHistoryPersistence.writer(for: self.file, database: file == nil ? database ?? UserDatabase.mainURL : database, log: log)
        dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
        if let latest = persistence.latestEntries {
            entries = latest; entriesRevision = persistence.latestRevision
        } else if let saved = persistence.load() {
            entries = Self.normalized(saved)
        } else if let saved = PlaybackHistoryPersistence.entries(inFile: self.file, log: log) {
            entries = saved
        }
        prioritizeCaches()
    }

    /// Valid entries, newest first, each title once, no more than `limit`.
    nonisolated static func normalized(_ entries: [PlaybackHistoryEntry]) -> [PlaybackHistoryEntry] {
        var seen = Set<String>()
        return Array(entries.filter { valid($0) }.sorted { $0.updatedAt > $1.updatedAt }
            .filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    public func record(_ context: PlaybackHistoryContext, position: Double, duration: Double, now: Date = Date()) {
        guard incognito.remembers(playing: context) else { return skipped("incognito") }
        refreshPendingEntries()
        guard position.isFinite, position >= 1, duration.isFinite, duration >= 0 else { return }
        // A real local playback change follows the history already seen, even when this device's clock is behind.
        // Sync uses this date, not the later time at which a delayed upload happens.
        let previous = entries.first { $0.id == context.id }
        let changedAt = previous.map { max(now, $0.updatedAt.addingTimeInterval(0.001)) } ?? now
        let entry = PlaybackHistoryEntry(context: context, position: duration > 0 ? min(position, duration) : position,
                                         duration: duration, updatedAt: changedAt).carryingWatchedEpisodes(from: previous)
        guard Self.valid(entry) else { return skipped(context.sourceKey.isEmpty ? "no source" : context.videoID.isEmpty ? "no video id" : "no valid time") }
        skippedFor = nil
        if let old = previous, old.context == context, abs(old.position - entry.position) < 0.25, old.duration == duration,
           dismissed.isEmpty || !dismissed.contains(old.dismissalKey) { return }
        insert(entry)
    }

    /// Why the last playback was not recorded; nil once one is.
    @ObservationIgnored private var skippedFor: String?
    /// Notes in the diagnostic log why playing records nothing, once until something is recorded again: a player saves
    /// every few seconds. Never what was played.
    private func skipped(_ reason: String) {
        guard skippedFor != reason else { return }
        skippedFor = reason
        log.record(.info, "history", "playback not recorded: \(reason)")
    }

    /// The year's log on this device (`YearLogStore`), which this history writes to: the main profile's.
    @ObservationIgnored public var year: YearLogStore?

    /// `entry` as the newest line of its title, within the limit.
    private func insert(_ entry: PlaybackHistoryEntry) {
        year?.watched(entry)
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        let dropped = entries.dropFirst(Self.limit)
        for entry in dropped { clean(entry) }
        entries = Array(entries.prefix(Self.limit))
        persist()
        onChange?()
    }

    /// Another device's merged history. An entry that is no longer in it loses its caches as if removed here.
    public func adopt(_ synced: [PlaybackHistoryEntry]) {
        refreshPendingEntries()
        let next = Self.normalized(synced)
        let kept = Set(next.map(\.id))
        for entry in entries where !kept.contains(entry.id) { clean(entry) }
        entries = next
        persist()
    }

    /// Continue Watching of a subscription whose address changed (#982), under the new address.
    public func moveOrigin(from old: URL, to new: URL) {
        refreshPendingEntries()
        guard entries.contains(where: { $0.context.origin.absoluteString == old.absoluteString }) else { return }
        var seen = Set<String>()
        entries = entries.map { entry in
            guard entry.context.origin.absoluteString == old.absoluteString else { return entry }
            var moved = PlaybackHistoryEntry(context: entry.context.moved(to: new), position: entry.position,
                                             duration: entry.duration, updatedAt: entry.updatedAt)
            moved.watched = entry.watched
            moved.watchedEpisodes = entry.watchedEpisodes
            return moved
        }.filter { seen.insert($0.id).inserted }
        persist(); onChange?()
    }

    /// Mark as Watched (#3833): `context`'s episode as played to its end. The title has one entry, so this episode becomes
    /// the one it is at, and its page goes on with the next one, as after playing it through. `title` marks the whole
    /// title watched as well, which takes it out of Continue Watching until it is played again. A known length is kept;
    /// else one second stands for it, enough for `completed`.
    public func markWatched(_ context: PlaybackHistoryContext, title: Bool = false, now: Date = Date()) {
        guard incognito.remembers(playing: context) else { return }
        refreshPendingEntries()
        let previous = entries.first { $0.id == context.id }
        let known = previous.flatMap { $0.context.episodeID == context.episodeID && $0.context.episodeFlag == context.episodeFlag ? $0.duration : nil } ?? 0
        let length = known.isFinite && known >= 1 ? known : 1
        var entry = PlaybackHistoryEntry(context: context, position: length, duration: length,
                                         updatedAt: previous.map { max(now, $0.updatedAt.addingTimeInterval(0.001)) } ?? now)
        entry.watched = title ? true : nil
        entry = entry.carryingWatchedEpisodes(from: previous)
        guard Self.valid(entry) else { return }
        insert(entry)
    }

    /// Mark as Unwatched (#3833): forgets where the title stopped, under every address it was watched at, as Remove does,
    /// but keeps its skip times and cached content, which are about the title rather than how far it was watched.
    public func markUnwatched(_ id: String) {
        refreshPendingEntries()
        guard let title = entries.first(where: { $0.id == id })?.context.titleKey else { return }
        removeEntries { $0.id == id || $0.context.titleKey == title }
        persist(); onChange?()
    }

    /// Remove from Continue Watching only, including the copies the card stood for. Playback History,
    /// Favorites and the title's own page still have the episode and its place.
    public func dismiss(_ ids: Set<String>) {
        refreshPendingEntries()
        let titles = Set(entries.filter { ids.contains($0.id) }.map(\.context.titleKey))
        let keys = entries.filter { titles.contains($0.context.titleKey) }.map(\.dismissalKey)
        // A dismissal can arrive before its history. Keep it too, within the history's own limit.
        let next = dismissed.union(keys)
        setDismissed(next.count > Self.limit ? currentDismissals.union(keys) : next)
    }

    var currentDismissals: Set<String> {
        dismissed.isEmpty ? [] : dismissed.intersection(entries.map(\.dismissalKey))
    }

    private func removeEntries(where removed: (PlaybackHistoryEntry) -> Bool) {
        if !dismissed.isEmpty { setDismissed(dismissed.subtracting(entries.filter(removed).map(\.dismissalKey))) }
        entries.removeAll(where: removed)
    }

    func setDismissed(_ keys: Set<String>, fromSync: Bool = false) {
        guard keys != dismissed else { return }
        dismissed = keys
        defaults.set(keys.sorted(), forKey: Self.dismissedKey)
        revision &+= 1
        if !fromSync { onDismissalsChange?() }
    }

    public func syncDismissals(with sync: CloudSync) {
        sync.register("historyDismissals", current: { Dictionary(uniqueKeysWithValues: self.dismissed.map { ($0, true) }) },
                      apply: { self.setDismissed(Set($0.map(\.id)), fromSync: true) })
        onDismissalsChange = { [weak sync] in sync?.changed("historyDismissals") }
    }

    public func remove(_ id: String) { remove(Set([id])) }
    /// Removes only these rows, without removing another subscription copy of the same title.
    public func removeExact(_ ids: Set<String>) {
        refreshPendingEntries()
        guard !ids.isEmpty else { return }
        year?.forgetVideos(entries.filter { ids.contains($0.id) }.map(\.context))
        for entry in entries where ids.contains(entry.id) { clean(entry) }
        removeEntries { ids.contains($0.id) }
        persist(); onChange?()
    }
    /// Removing a line removes the title's copies under other addresses too, which the line stood for (#2064).
    public func remove(_ ids: Set<String>) {
        refreshPendingEntries()
        let titles = Set(entries.filter { ids.contains($0.id) }.map(\.context.titleKey))
        let removed = { (entry: PlaybackHistoryEntry) in ids.contains(entry.id) || titles.contains(entry.context.titleKey) }
        year?.forgetVideos(entries.filter(removed).map(\.context))
        for entry in entries where removed(entry) { clean(entry) }
        removeEntries(where: removed); persist(); onChange?()
    }
    public func clear() { refreshPendingEntries(); year?.forgetAll(.video); for entry in entries { clean(entry) }; entries.removeAll(); setDismissed([]); persist(); onChange?() }

    /// Watched titles whose source is not hidden, and whose source the viewer did not hide from the history only
    /// (`HiddenHistorySources`, #4497), one line per title (#2064). When a title sits under two subscription addresses,
    /// the newest line shows, unless only an older one `opens` (its source is on this device): then that one.
    /// `mergingSources` folds a show watched on several sources into one line the same way (#5069, `oneLinePerShow`).
    public func visibleEntries(hiding hidden: HiddenSources, excludingHistory historyHidden: HiddenHistorySources? = nil,
                               mergingSources: Bool = false,
                               opens: ((PlaybackHistoryContext) -> Bool)? = nil) -> [PlaybackHistoryEntry] {
        var visible = entries
        if let historyHidden, !historyHidden.isEmpty { visible = visible.filter { !historyHidden.contains($0.context) } }
        if !hidden.isEmpty { visible = visible.filter { !hidden.contains($0.context) } }
        let lines = Self.oneLinePerTitle(visible, opens: opens)
        return mergingSources ? Self.oneLinePerShow(lines, opens: opens) : lines
    }

    /// Where an episode stopped on another source's copy of this title (#5388): a page reached after switching sources
    /// carries its own source's history alone, so the episode it opens starts at 0 even though the same episode was
    /// watched partway on the source before. The title matches however it is cased or spaced, and so does the episode:
    /// its name, alone on its line, else its number, alone on it (第012集, 第12集), as `resumePosition(for:among:)` tells
    /// an episode on another line; a film is its line's only video, whatever each source calls it (HD, 正片). Two shows
    /// of one name are told apart by their years, when both give one. The newest record of the episode decides: one
    /// finished since starts over, not at the place an older copy was left.
    public func crossSourcePosition(for episode: Episode, among episodes: [Episode], title: String, year: String? = nil) -> Double? {
        let wanted = TitleMatch.normalize(title)
        guard !wanted.isEmpty else { return nil }
        let line = episodes.filter { $0.flag == episode.flag }
        let name = TitleMatch.normalize(episode.name)
        let number = CatalogDanmakuMatcher.episodeNumber(episode.name)
        let year = Self.releaseYear(year)
        // Worked out once, and only when a record of the title asks.
        var nameAlone: Bool?, numberAlone: Bool?
        for entry in entries {
            guard TitleMatch.normalize(entry.context.videoName) == wanted else { continue }
            // Sources often disagree by a year (the premiere here or abroad); a remake is further away.
            if let year, let saved = Self.releaseYear(entry.context.year), abs(saved - year) > 1 { continue }
            let savedNumber = CatalogDanmakuMatcher.episodeNumber(entry.context.episodeName)
            let same: Bool
            if !name.isEmpty, name == TitleMatch.normalize(entry.context.episodeName) {
                if nameAlone == nil { nameAlone = line.lazy.filter { TitleMatch.normalize($0.name) == name }.count == 1 }
                same = nameAlone == true
            } else if let number, number == savedNumber {
                if numberAlone == nil { numberAlone = line.lazy.filter { CatalogDanmakuMatcher.episodeNumber($0.name) == number }.count == 1 }
                same = numberAlone == true
            } else {
                same = line.count == 1 && number == nil && savedNumber == nil
            }
            if same { return entry.resumePosition > 1 ? entry.resumePosition : nil }
        }
        return nil
    }

    /// The year in a source's year field: "2014", "2014-05-01", "2014年". Nil when it gives none.
    private static func releaseYear(_ text: String?) -> Int? {
        guard let match = text?.firstMatch(of: /(?:19|20)\d{2}/) else { return nil }
        return Int(match.output)
    }

    /// `entries` (newest first) with each title once, in the place of its newest line.
    static func oneLinePerTitle(_ entries: [PlaybackHistoryEntry], opens: ((PlaybackHistoryContext) -> Bool)?) -> [PlaybackHistoryEntry] {
        var copies: [String: [PlaybackHistoryEntry]] = [:]
        var titles: [String] = []
        for entry in entries {
            let title = entry.context.titleKey
            if copies[title] == nil { titles.append(title) }
            copies[title, default: []].append(entry)
        }
        guard titles.count < entries.count else { return entries }
        return titles.compactMap { title in
            guard let lines = copies[title], let newest = lines.first else { return nil }
            guard lines.count > 1, let opens, !opens(newest.context) else { return newest }
            return lines.first { opens($0.context) } ?? newest
        }
    }
    private func prioritizeCaches() {
        persistence.prioritize(entries, cache: cache)
    }
    private func clean(_ entry: PlaybackHistoryEntry) {
        cache.remove(scope: entry.id)
        if let poster = entry.context.poster { cache.remove(scope: PosterResource.artworkScope(poster)) }
        EpisodeSkipSettings.remove(scope: entry.id, defaults: defaults)
    }

    private nonisolated static func valid(_ entry: PlaybackHistoryEntry) -> Bool {
        !entry.context.sourceKey.isEmpty && !entry.context.videoID.isEmpty &&
        entry.position.isFinite && entry.position >= 0 && entry.duration.isFinite && entry.duration >= 0 &&
        entry.updatedAt.timeIntervalSince1970.isFinite
    }

    private func persist() {
        persistenceRevision = persistence.enqueue(entries, cache: cache) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.persistenceRevision == result.revision,
                      self.persistence.latestRevision == result.revision else { return }
                self.persistenceError = result.error
            }
        }
        entriesRevision = persistenceRevision
    }

    private func refreshPendingEntries() {
        let revision = persistence.latestRevision
        guard revision != entriesRevision, let latest = persistence.latestEntries else { return }
        entries = latest
        entriesRevision = revision
    }

    /// Blocks until the snapshots submitted so far are written (or failed): for a Mac app that is quitting, which
    /// can't await `flushPersistence()`. Doesn't retry a failed write or update `persistenceError`.
    public func waitForPendingWrites() { persistence.waitForWrites() }

    /// Close/background/restore callers can await durable latest state without blocking rendering.
    /// Entries change immediately; `persistenceError` is updated when this drain completes.
    @discardableResult public func flushPersistence() async -> Bool {
        while true {
            let result = await persistence.flush()
            // A newer mutation may arrive before the main actor resumes after the drain.
            guard persistence.latestRevision == result.revision else { continue }
            persistenceError = result.error
            return result.error == nil
        }
    }
}
