import Foundation
import Observation

/// The songs to play, in order, and where playback is in them: one song from search, or an album
/// or playlist from the chosen track on.
public struct MusicQueue: Codable, Equatable, Sendable {
    public private(set) var tracks: [MusicTrack]
    public private(set) var index: Int
    /// What the queue was started from, such as an album's title; nil for a single song.
    public var source: String?
    /// The album or playlist it plays, which the history records instead of each song.
    public var collection: MusicCollection?
    /// The listener's own playlist (`MusicPlaylist.id`) it was started from, to go back to (#9627). Unlike
    /// `collection`, it leaves the history recording each song.
    public var playlistID: String?

    public init(tracks: [MusicTrack], start: Int = 0, source: String? = nil, collection: MusicCollection? = nil, playlistID: String? = nil) {
        self.tracks = tracks
        index = tracks.isEmpty ? 0 : min(max(0, start), tracks.count - 1)
        self.source = source ?? collection?.title
        self.collection = collection
        self.playlistID = playlistID
    }

    private enum CodingKeys: String, CodingKey { case tracks, index, source, collection, playlistID }

    /// A saved queue read back: `index` is clamped as `init(tracks:start:)` clamps it, so a damaged
    /// or hand-edited save (index past the end, negative, `Int.max`) cannot reach `hasNext` /
    /// `insertNext`, where `index + 1` would overflow, or leave `current` nil mid-queue.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try values.decode([MusicTrack].self, forKey: .tracks)
        let saved = try values.decode(Int.self, forKey: .index)
        index = tracks.isEmpty ? 0 : min(max(0, saved), tracks.count - 1)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        collection = try values.decodeIfPresent(MusicCollection.self, forKey: .collection)
        playlistID = try values.decodeIfPresent(String.self, forKey: .playlistID)
    }

    /// The playlist a queue plays, as Go to Playlist opens it.
    public enum Origin: Equatable, Sendable {
        case playlist(String), collection(MusicCollection)
    }
    /// Nil for a queue from anything else. An album is left out: Go to Album opens each song's own.
    public var playlistOrigin: Origin? {
        if let playlistID { return .playlist(playlistID) }
        if let collection, collection.kind == .playlist { return .collection(collection) }
        return nil
    }

    /// The same tracks in random order, starting with `first` when given.
    public static func shuffled(_ tracks: [MusicTrack], first: MusicTrack? = nil, source: String? = nil, collection: MusicCollection? = nil, playlistID: String? = nil) -> MusicQueue {
        var order = tracks.shuffled()
        if let first, let at = order.firstIndex(of: first) { order.swapAt(0, at) }
        return MusicQueue(tracks: order, start: 0, source: source, collection: collection, playlistID: playlistID)
    }

    public var current: MusicTrack? { tracks.indices.contains(index) ? tracks[index] : nil }
    public var hasNext: Bool { index + 1 < tracks.count }
    public var hasPrevious: Bool { index > 0 }

    @discardableResult public mutating func advance() -> MusicTrack? {
        guard hasNext else { return nil }
        index += 1
        return current
    }

    @discardableResult public mutating func back() -> MusicTrack? {
        guard hasPrevious else { return nil }
        index -= 1
        return current
    }

    @discardableResult public mutating func jump(to position: Int) -> MusicTrack? {
        guard tracks.indices.contains(position) else { return nil }
        index = position
        return current
    }

    /// Puts `new` right after the current song.
    public mutating func insertNext(_ new: [MusicTrack]) {
        tracks.insert(contentsOf: new, at: tracks.isEmpty ? 0 : index + 1)
    }

    /// Puts `new` at the end.
    public mutating func append(_ new: [MusicTrack]) { tracks.append(contentsOf: new) }

    /// Puts a fuller copy of a queued song, found after it was queued (its cover, other catalogs' IDs), in the place
    /// of every copy of it (#3865). False when nothing changed.
    @discardableResult public mutating func widen(_ track: MusicTrack) -> Bool {
        var changed = false
        for index in tracks.indices where tracks[index].id == track.id && tracks[index] != track {
            tracks[index] = track
            changed = true
        }
        return changed
    }

    /// Removes a song that still plays after the current one (#3329). Everything after it moves up a place; the
    /// current song and the ones before it keep theirs. False for the current song or any before it — those are
    /// the player's to move through — or a position outside the queue.
    @discardableResult public mutating func removeUpcoming(at position: Int) -> Bool {
        guard tracks.indices.contains(position), position > index else { return false }
        tracks.remove(at: position)
        return true
    }

    /// `list` already ends with the songs of `new`, a list of two or more: the album or playlist playing, or one just
    /// added. Adding it to Up Next again adds nothing, since a second tap on a list's add button queued it twice (#1896).
    /// One song may still go in again, to hear it once more.
    public static func ends(_ list: [MusicTrack], with new: [MusicTrack]) -> Bool {
        new.count > 1 && list.count >= new.count && list.suffix(new.count).map(\.id) == new.map(\.id)
    }

    /// After a song that would not play, move on, unless several in a row failed: then the
    /// channels are down, and skipping on would only spend requests.
    public static let failuresBeforeStopping = 3
    /// `wraps` when the whole queue repeats: the last song's failure moves on to the first.
    public func skipsAfterFailure(consecutive failures: Int, wraps: Bool = false) -> Bool {
        (hasNext || wraps && tracks.count > 1) && failures < Self.failuresBeforeStopping
    }

    /// The same for one failure. With no channel at all (`noChannels` and nothing was asked) every song fails the same
    /// way, so the queue stops at once. When LX Music sources were asked and had nothing for this song, the next song may
    /// well play: move on, and the limit above still stops a set of sources that are all down (#1206).
    public func skipsAfterFailure(_ error: MusicProviderError, consecutive failures: Int, channelsAsked: Bool, wraps: Bool = false) -> Bool {
        (error != .noChannels || channelsAsked) && skipsAfterFailure(consecutive: failures, wraps: wraps)
    }

    /// A song that channels turned down only because their request budgets ran out plays once the budgets free up, a few
    /// seconds to a few minutes later. Skipping it, as before, spent three songs in a row on the same wait and then
    /// stopped the queue (#1309). How long to wait before asking again, or nil to treat it as any other failure: the
    /// wait would be too long, or the song already waited `budgetRetries` times.
    public static let longestBudgetWait: TimeInterval = 90
    public static let budgetRetries = 2
    /// `limit` and `longest`: a download, which no one is listening for, waits longer and more often (`MusicDownloadLibrary`).
    public static func budgetWait(after error: MusicProviderError, retries: Int, now: Date = Date(),
                                  limit: Int = budgetRetries, longest: TimeInterval = longestBudgetWait) -> TimeInterval? {
        guard case .rateLimited(let until) = error, retries < limit else { return nil }
        // A channel that gave no time is asked again after half a minute.
        let wait = max(2, (until ?? now.addingTimeInterval(30)).timeIntervalSince(now) + 1)
        return wait <= longest ? wait : nil
    }

    /// "Previous" restarts the song once it has played a few seconds, as players do.
    public static let restartThreshold: Double = 3
    /// Music Settings: Previous always goes to the song before, never restarts this one (#4895).
    public static let previousAlwaysTrackKey = "musicPreviousAlwaysTrack"

    /// Whether "Previous" at `seconds` into the current item starts it again rather than going back one. A song restarts
    /// after `restartThreshold`; a book's chapter goes back to the chapter before (#3848): a chapter runs many minutes, and
    /// restarting it from the top lost the listener's place instead of turning back a chapter. On the first song with the
    /// whole queue repeating there is still one to go back to, the last (#3907).
    /// `alwaysPrevious` (`previousAlwaysTrackKey`) goes back one from anywhere in a song too.
    public func restartsOnPrevious(at seconds: Double, repeat mode: MusicRepeatMode = .off, alwaysPrevious: Bool = false) -> Bool {
        guard previousIndex(repeat: mode) != nil else { return true }
        if alwaysPrevious || current?.source != nil { return false }
        return seconds > Self.restartThreshold
    }

    /// AVPlayer can stop a moment before a stream's end and wait there for data that never comes, as with a FLAC whose
    /// last frame is cut short: the song then neither ends nor goes on, and the spinner turns for good (#3677, #3678).
    /// Waiting `endStallWait` seconds within `endStallMargin` seconds of the end counts as the end.
    public static let endStallWait: Double = 3
    public static let endStallMargin: Double = 3
    public static func isAtEnd(position: Double, duration: Double?) -> Bool {
        guard let duration, duration > endStallMargin, position.isFinite else { return false }
        return position >= duration - endStallMargin
    }

    /// After a seek, a FLAC stream opened without exact timing runs its clock up to 3 s ahead of the sound, past the
    /// song's length, and never posts its end (#2346). Its clock that far past the length means the sound is over.
    public static let clockLead: Double = 3
    public static func isPastEnd(position: Double, duration: Double?) -> Bool {
        guard let duration, duration > 0, position.isFinite else { return false }
        return position >= duration + clockLead
    }
}

/// Whether the queue plays once, again from the top, or the same song again; stored by the player.
public enum MusicRepeatMode: String, CaseIterable, Sendable {
    case off, all, one
    public var next: MusicRepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
    public var symbol: String { self == .one ? "repeat.1" : "repeat" }
    public var label: String {
        switch self {
        case .off: L10n.text("Repeat Off")
        case .all: L10n.text("Repeat All")
        case .one: L10n.text("Repeat One")
        }
    }
}

/// What the player does when a song plays to its end (#3907).
public enum MusicSongEnd: Equatable, Sendable {
    /// The same song again from its start.
    case replay
    /// The song at this place in the queue.
    case play(Int)
    /// Nothing: the queue is over.
    case stop
}

extension MusicQueue {
    /// Where Next goes: the song after this one, or after the last the first again when the whole queue repeats.
    /// Repeat One doesn't hold Next back, as in Music: Next moves on, and the song it moves to is the one that repeats.
    public func nextIndex(repeat mode: MusicRepeatMode) -> Int? {
        if hasNext { return index + 1 }
        return mode == .all && tracks.count > 1 ? 0 : nil
    }

    /// Where Previous goes when it goes back a song: the one before, or from the first the last when the whole queue repeats.
    public func previousIndex(repeat mode: MusicRepeatMode) -> Int? {
        if hasPrevious { return index - 1 }
        return mode == .all && tracks.count > 1 ? tracks.count - 1 : nil
    }

    /// After the current song ends: Repeat One plays it again, as Repeat All does when it is the only song; otherwise the
    /// next song plays, the first after the last with Repeat All, and with Repeat Off the queue stops after its last song.
    public func afterSongEnds(repeat mode: MusicRepeatMode) -> MusicSongEnd {
        if current == nil { return .stop }
        if mode == .one || mode == .all && tracks.count == 1 { return .replay }
        return nextIndex(repeat: mode).map(MusicSongEnd.play) ?? .stop
    }
}

/// A song's place in Up Next (#7859): played before the one playing, playing, or still to come.
public enum MusicQueueRowState: Equatable, Sendable {
    case heard, current, upcoming
}

/// One row of Up Next: the song, its place in the queue (what `jump(to:)` takes) and how that place reads.
public struct MusicQueueRow: Equatable, Identifiable, Sendable {
    public let position: Int
    public let track: MusicTrack
    public let state: MusicQueueRowState
    public var id: Int { position }
}

extension MusicQueue {
    /// How the song at `position` reads in Up Next, or nil outside the queue.
    public func state(at position: Int) -> MusicQueueRowState? {
        guard tracks.indices.contains(position) else { return nil }
        if position < index { return .heard }
        return position == index ? .current : .upcoming
    }

    /// The queue in its playing order, each song with its place and state. `includingHeard` false gives only the songs
    /// still to come, as Up Next listed songs before #7859. Reads the queue as it is: shuffle and repeat are untouched.
    public func rows(includingHeard: Bool = true) -> [MusicQueueRow] {
        tracks.indices.compactMap { position in
            guard let state = state(at: position), includingHeard || state == .upcoming else { return nil }
            return MusicQueueRow(position: position, track: tracks[position], state: state)
        }
    }

    /// How many songs are still to come, Up Next's count.
    public var upcomingCount: Int { tracks.isEmpty ? 0 : tracks.count - index - 1 }

    /// What the Up Next panel lists (#7859): the whole queue, the songs already played above the one playing, so one
    /// played before is a tap away instead of a trip back to its playlist. A song played on its own lists nothing, and
    /// the panel says nothing is up next, as before; `listsLone` keeps a single item listed, as a listening source's
    /// one chapter always was (#5448).
    public func upNextRows(listsLone: Bool = false) -> [MusicQueueRow] {
        tracks.count > 1 || listsLone ? rows() : []
    }
}

/// Where listening stopped, to continue from: the queue and the second within its current song.
/// `shuffled` records whether the queue is in shuffled order, and `unshuffled` the order to put
/// back when shuffle is switched off. Both are absent in points saved before #1728, so they
/// decode as not shuffled and the old point still loads.
public struct MusicResumePoint: Codable, Equatable, Sendable {
    public var queue: MusicQueue
    public var position: Double
    public var savedAt: Date
    public var shuffled: Bool
    public var unshuffled: [MusicTrack]?
    public init(queue: MusicQueue, position: Double, savedAt: Date = Date(), shuffled: Bool = false, unshuffled: [MusicTrack]? = nil) {
        self.queue = queue; self.position = position; self.savedAt = savedAt
        self.shuffled = shuffled; self.unshuffled = unshuffled
    }

    private enum CodingKeys: String, CodingKey { case queue, position, savedAt, shuffled, unshuffled }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        queue = try container.decode(MusicQueue.self, forKey: .queue)
        position = try container.decode(Double.self, forKey: .position)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        shuffled = try container.decodeIfPresent(Bool.self, forKey: .shuffled) ?? false
        unshuffled = try container.decodeIfPresent([MusicTrack].self, forKey: .unshuffled)
    }
}

/// A song played on its own, or an album or playlist played from its page.
public struct MusicHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var track: MusicTrack?
    public var collection: MusicCollection?
    public var playedAt: Date
    public var id: String { collection?.id ?? track?.id ?? "" }
}

/// Songs played recently, newest first, and where to continue: kept in one file.
@MainActor @Observable public final class MusicLibrary {
    public static let shared = MusicLibrary(file: MusicLibrary.directory.appending(path: "music-library.json"))
    /// tvOS only keeps app files in Caches, as for subscriptions.
    static var directory: URL {
        #if os(tvOS)
        URL.cachesDirectory
        #else
        URL.applicationSupportDirectory
        #endif
    }
    public static let historyLimit = 200

    public private(set) var history: [MusicHistoryEntry] = []
    /// Where a song stopped, for the Music page's Continue Playing card.
    public private(set) var musicResumePoint: MusicResumePoint?
    /// Where a listening queue stopped — an audiobook's chapters, a podcast, a TVBox listening source —
    /// kept apart from the songs' point so playing music never overwrites it (#10353, #10352).
    public private(set) var listeningResumePoint: MusicResumePoint?
    /// Whichever stopped most recently: what a plain Resume (the widget, the intent) carries on with.
    public var resumePoint: MusicResumePoint? {
        switch (musicResumePoint, listeningResumePoint) {
        case let (music?, listening?): music.savedAt >= listening.savedAt ? music : listening
        case let (music?, nil): music
        case let (nil, listening?): listening
        case (nil, nil): nil
        }
    }
    /// A queue of a source's episodes is listening; a queue of songs is music. A radio station is
    /// neither: it is live, with no place to continue from (#11107).
    static func isListening(_ point: MusicResumePoint) -> Bool {
        guard let source = (point.queue.current ?? point.queue.tracks.first)?.source else { return false }
        return !source.isRadio
    }
    /// Whether a point is a radio station's, which is never kept as a place to continue from.
    static func isRadio(_ point: MusicResumePoint) -> Bool {
        (point.queue.current ?? point.queue.tracks.first)?.source?.isRadio == true
    }
    private let file: URL?
    private var saveTask: Task<Void, Never>?
    /// Encoding and writing the whole library, off the main actor, one snapshot at a time and in the
    /// order they were taken. Shared, so a library made again (another profile) reads what the last
    /// one queued: `init` waits for it first.
    private static let writer = DispatchQueue(label: "music.library.writer", qos: .utility)
    /// While it is on, nothing joins Recently Played and Continue Playing keeps its place (#3021).
    @ObservationIgnored public var incognito = Incognito.shared

    private struct Saved: Codable, Sendable {
        var history: [MusicHistoryEntry]
        /// The songs' point. Before #10353 the one point there was, whichever kind it held.
        var resumePoint: MusicResumePoint?
        var listeningResumePoint: MusicResumePoint?
    }

    public init(file: URL?) {
        // A write the last library queued lands before this one reads the file.
        Self.writer.sync {}
        self.file = file
        if let file, let data = try? Data(contentsOf: file), !data.isEmpty {
            // Each part decodes on its own (#11411): Recently Played, the songs' point and the
            // listening point share this file, so one entry or point this build can't read — a
            // field a newer build wrote, a truncated write — must not empty all three and then be
            // overwritten by the next save, which read as music and audiobooks remembering nothing.
            let saved = Self.salvage(data)
            history = saved.history
            // A point saved before the two were kept apart (#10353) goes to its own kind's place.
            // A radio station's point, saved before #11107, is dropped rather than shown as a book's.
            if let point = saved.resumePoint, !Self.isRadio(point) {
                if Self.isListening(point) { listeningResumePoint = point } else { musicResumePoint = point }
            }
            if let point = saved.listeningResumePoint, !Self.isRadio(point) { listeningResumePoint = point }
            if saved.damaged {
                DamagedFile.keep(data, of: file, kind: "musicHistory")
            }
        }
    }

    /// The saved library read part by part: history entries one by one, each resume point on its
    /// own. `damaged` says something present couldn't be read, so the caller keeps the bytes aside.
    private static func salvage(_ data: Data) -> (history: [MusicHistoryEntry], resumePoint: MusicResumePoint?,
                                                   listeningResumePoint: MusicResumePoint?, damaged: Bool) {
        if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            return (saved.history, saved.resumePoint, saved.listeningResumePoint, false)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], nil, nil, true)
        }
        var damaged = false
        func part<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            guard let value = root[key], !(value is NSNull) else { return nil }
            guard let bytes = try? JSONSerialization.data(withJSONObject: value),
                  let decoded = try? JSONDecoder().decode(type, from: bytes) else { damaged = true; return nil }
            return decoded
        }
        var history: [MusicHistoryEntry] = []
        if let entries = root["history"] as? [Any] {
            for entry in entries {
                guard let bytes = try? JSONSerialization.data(withJSONObject: entry),
                      let decoded = try? JSONDecoder().decode(MusicHistoryEntry.self, from: bytes) else {
                    damaged = true
                    continue
                }
                history.append(decoded)
            }
        } else if root["history"] != nil {
            damaged = true
        }
        return (history, part(MusicResumePoint.self, "resumePoint"),
                part(MusicResumePoint.self, "listeningResumePoint"), damaged)
    }

    /// The queue a Recently Played row plays (#10380): the recent songs in the order the page lists them,
    /// starting at the one tapped, so the next row down follows instead of playback stopping after one song.
    /// Albums and playlists in the list are entries of their own and stay out of the queue.
    public func recentQueue(from track: MusicTrack) -> MusicQueue {
        let tracks = history.compactMap(\.track)
        guard let start = tracks.firstIndex(where: { $0.id == track.id }) else { return MusicQueue(tracks: [track]) }
        return MusicQueue(tracks: tracks, start: start, source: L10n.text("Recently Played"))
    }

    /// A song started playing on its own: it moves to the top, once.
    public func recordPlay(_ track: MusicTrack, at date: Date = Date()) {
        record(MusicHistoryEntry(track: track, playedAt: date))
    }

    /// A song of an album or playlist started playing: the album or playlist moves to the top.
    public func recordPlay(_ collection: MusicCollection, at date: Date = Date()) {
        record(MusicHistoryEntry(collection: collection, playedAt: date))
    }

    private func record(_ entry: MusicHistoryEntry) {
        guard incognito.remembers(music: entry.track?.source?.context) else { return }
        history.removeAll { $0.id == entry.id }
        history.insert(entry, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        scheduleSave()
        onHistoryChange?()
    }

    /// The year's log on this device (`YearLogStore`): what leaves the history leaves it too.
    @ObservationIgnored public var year: YearLogStore?
    /// Called after the viewer changes Recently Played (not after `adoptHistory`), for iCloud sync (#10359).
    @ObservationIgnored public var onHistoryChange: (@MainActor () -> Void)?

    public func remove(_ entry: MusicHistoryEntry) {
        if let track = entry.track { year?.forget(track) }
        history.removeAll { $0.id == entry.id }
        scheduleSave()
        onHistoryChange?()
    }

    /// Clears what the Music page lists as recent: the played entries and the Continue Playing card above them (#718).
    public func clearHistory() {
        year?.forgetAll(.song)
        history = []
        musicResumePoint = nil
        listeningResumePoint = nil
        scheduleSave()
        onHistoryChange?()
    }

    /// Dismisses the music page's Continue Playing card on its own, leaving Recently Played and where listening
    /// stopped untouched (#10600).
    public func removeMusicResumePoint() {
        guard musicResumePoint != nil else { return }
        musicResumePoint = nil
        scheduleSave()
    }

    /// Dismisses the music page's Continue Listening card on its own, leaving Recently Played and the songs' card
    /// untouched (#10600).
    public func removeListeningResumePoint() {
        guard listeningResumePoint != nil else { return }
        listeningResumePoint = nil
        scheduleSave()
    }

    /// Recently Played as sync carries it, by entry id (#10359): the newest `historyLimit`, as kept here.
    public var historySyncValues: [String: MusicHistoryEntry] {
        Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Another device's Recently Played merged in, newest first and capped as a local list is. The Continue
    /// Playing point is this device's own and stays.
    public func adoptHistory(_ items: [CloudSyncItem<MusicHistoryEntry>]) {
        let next = Array(items.map(\.value).sorted { ($0.playedAt, $1.id) > ($1.playedAt, $0.id) }.prefix(Self.historyLimit))
        guard next != history else { return }
        history = next
        scheduleSave()
    }

    public func saveResumePoint(_ point: MusicResumePoint?) {
        // A radio station is live: it keeps no place, and must not overwrite a book's or a song's (#11107).
        if let point, Self.isRadio(point) { return }
        // Clearing it follows what it would clear.
        guard incognito.remembers(music: (point ?? resumePoint)?.queue.tracks.first?.source?.context) else { return }
        // Each kind keeps its own point (#10353): a song stopping never overwrites where a book stopped.
        if let point, Self.isListening(point) {
            guard point != listeningResumePoint else { return }
            listeningResumePoint = point
        } else {
            guard point != musicResumePoint else { return }
            musicResumePoint = point
        }
        scheduleSave()
    }

    /// Writes after a short pause, so frequent position updates save once.
    private func scheduleSave() {
        guard file != nil, saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.saveTask = nil
            self.enqueueSave()
        }
    }

    /// For leaving the app, when a delayed write might not happen: the latest state is queued and
    /// waited for, so it is on disk when this returns.
    public func flush() {
        saveTask?.cancel(); saveTask = nil
        enqueueSave()
        Self.writer.sync {}
    }

    /// `flush` without blocking the caller, for a background transition that can await it.
    public func flushPersistence() async {
        saveTask?.cancel(); saveTask = nil
        enqueueSave()
        await withCheckedContinuation { continuation in
            Self.writer.async { continuation.resume() }
        }
    }

    /// A snapshot taken here, encoded and written on `writer`: the whole library's JSON used to be
    /// encoded on the main actor, a second after every song change and position save.
    private func enqueueSave() {
        guard let file else { return }
        let saved = Saved(history: history, resumePoint: musicResumePoint, listeningResumePoint: listeningResumePoint)
        Self.writer.async {
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}
