#if os(iOS)
import SwiftUI
import TVCore

/// What a page's script of a layout project may know and do: titles, progress and covers as the page itself shows them, and
/// what it asks for (`PageQuestions.swift`). No addresses, sign-ins or sources' keys: an item is an id that only the app can read, and
/// so is a cover.
@MainActor @Observable final class PageData {
    /// A cover's address in the script, `https://layout.local/cover/<n>`, and what it stands for here.
    final class Covers: @unchecked Sendable {
        /// `load`: how the app gets one that its address alone doesn't, as a comic source's.
        typealias Picture = (url: URL, headers: [String: String], load: (@Sendable () async -> Data?)?)
        private let lock = NSLock()
        private var pictures: [Picture] = [], places: [URL: Int] = [:]
        func name(_ url: URL?, _ headers: [String: String] = [:], load: (@Sendable () async -> Data?)? = nil) -> JSONValue {
            guard let url else { return .null }
            return lock.withLock {
                let place = places[url] ?? { pictures.append((url, headers, load)); places[url] = pictures.count - 1; return pictures.count - 1 }()
                return .string("https://layout.local/cover/\(place)")
            }
        }
        /// A comic's cover, as its source gives it.
        func name(comic address: String, _ source: String) -> JSONValue {
            name(URL(string: address), load: { try? await MangaImages.shared.data(source: source, url: address, kind: .cover) })
        }
        func find(_ url: URL) -> Picture? {
            guard url.host() == "layout.local", url.pathComponents.count == 3, url.pathComponents[1] == "cover", let place = Int(url.lastPathComponent) else { return nil }
            return lock.withLock { pictures.indices.contains(place) ? pictures[place] : nil }
        }
    }
    struct Refusal: LocalizedError { let errorDescription: String?; init(_ words: String) { errorDescription = words } }

    let page: LayoutProject.Page
    @ObservationIgnored let named: Covers
    /// Where a 3D page was left, for when it starts again.
    @ObservationIgnored var kept: JSONValue?
    private(set) var value: JSONValue = .object([:])
    @ObservationIgnored var opens: [String: () -> Void] = [:]
    /// Items that play at once, where opening them shows a page first.
    @ObservationIgnored var plays: [String: () -> Void] = [:]
    /// Items that can be liked, followed or put on the list, and whether they are.
    @ObservationIgnored var saves: [String: (is: () -> Bool, toggle: () -> Void)] = [:]
    /// The titles this page was given, by id: what is asked about one goes by these names, never by a script's.
    @ObservationIgnored private(set) var titles: [String: TMDBCatalog.Item] = [:]
    @ObservationIgnored weak var store: Store?
    @ObservationIgnored var push: (Route) -> Void = { _ in }
    @ObservationIgnored private var search: () -> Void = {}

    init(_ page: LayoutProject.Page, named: Covers = Covers()) { self.page = page; self.named = named }
    func connect(_ store: Store, push: @escaping (Route) -> Void, search: @escaping () -> Void) { self.store = store; self.push = push; self.search = search }
    func open(_ id: String) {
        if id == "search" { return search() }
        if id.hasPrefix("section/"), samples == nil, let store, let section = AgentNavigator.section(named: String(id.dropFirst(8))) { try? AgentNavigator.open(section, in: store); return }
        (opens[id] ?? does[id])?()
    }
    /// What the layout's scripts keep for themselves; in a trial only as long as it lasts.
    var notes: [String: JSONValue] { samples == nil ? LayoutNotes.shared.now : tried }
    private var tried: [String: JSONValue] = [:]
    /// What else the page can do or open, by the names a script has for it.
    @ObservationIgnored var does: [String: () -> Void] = [:]

    // MARK: Items

    func item(_ title: TMDBCatalog.Item) -> JSONValue {
        let id = "title/" + title.key
        titles[id] = title
        saves[id] = (is: { [weak store] in title.mediaType == .tv ? store?.followedShows.contains(title.id) ?? false : store?.followedTitles.contains(title.id) ?? false },
                     toggle: { [weak store] in guard let store else { return }; if title.mediaType == .tv { DiscoverFollowing.toggle(title, in: store) } else { DiscoverFollowing.toggleFavorite(title, in: store) } })
        opens[id] = { [weak self] in self?.push(Route(page: DiscoverDetailView.self) { AnyView(DiscoverDetailView(item: title)) }) }
        return .object(["id": .string(id), "name": .string(title.displayName), "overview": .string(title.displayOverview), "kind": .string(title.mediaType.rawValue),
                        "year": title.year.map { .number(Double($0)) } ?? .null, "rating": title.rating.flatMap { $0 > 0 ? .number($0) : nil } ?? .null,
                        "genres": .string(title.genreNames), "poster": named.name(title.poster), "backdrop": named.name(title.backdrop), "ratings": Self.scores(title.ratings)])
    }
    /// Other sites' scores, each on its own scale; null where there are none.
    static func scores(_ ratings: ExternalRatings?) -> JSONValue {
        let all: [(String, Double?)] = [("douban", ratings?.douban?.rating), ("imdb", ratings?.imdb?.rating), ("trakt", ratings?.trakt?.rating), ("letterboxd", ratings?.letterboxd?.rating),
                                        ("metacritic", ratings?.metascore.map(Double.init)), ("rottenTomatoes", ratings?.rottenTomatoes?.critics.map(Double.init)), ("rottenTomatoesAudience", ratings?.rottenTomatoes?.audience.map(Double.init))]
        let known = all.compactMap { name, score in score.map { (name, JSONValue.number($0)) } }
        return known.isEmpty ? .null : .object(Dictionary(known) { $1 })
    }
    func item(_ entry: PlaybackHistoryEntry) -> JSONValue {
        let id = "history/\(entry.id.hashValue)", context = entry.context
        plays[id] = { [weak store] in store?.resume(entry) }
        opens[id] = { [weak self] in
            guard let self, let store = self.store else { return }
            if let client = store.historyClient(entry), !store.resumesInMusicPlayer(entry, client: client), UIDevice.current.userInterfaceIdiom == .phone {
                self.push(Route(page: VideoDetailView.self) { AnyView(VideoDetailView(video: entry.listVideo, client: client, resume: entry)) })
            } else { store.resume(entry) }
        }
        // When it was last watched and whether it was finished (#11896): a layout can count today and this month
        // from these, which progress alone cannot say. The year and the line's episode total ride along where kept.
        let year = context.year.flatMap { Int($0.prefix(4)) }.flatMap { (1900...2100).contains($0) ? $0 : nil }
        return .object(["id": .string(id), "name": .string(context.displayVideoName), "episode": .string(context.episodeName), "progress": .number(entry.progress),
                        "position": .number(entry.position), "duration": .number(entry.duration), "source": .string(context.sourceName),
                        "watchedAt": .string(entry.updatedAt.formatted(.iso8601)), "completed": .bool(entry.completed),
                        "year": year.map { .number(Double($0)) } ?? .null,
                        "episodes": context.episodeTotal.map { .number(Double($0)) } ?? .null,
                        "poster": named.name(context.poster, context.posterHeaders ?? [:])])
    }
    func item(_ favorite: FavoriteItem) -> JSONValue? {
        switch favorite {
        case .episode(let episode):
            let id = "favorite/\(favorite.key.hashValue)", video = episode.video
            opens[id] = { [weak store] in store?.play(episode) }
            return .object(["id": .string(id), "name": .string(video.videoName), "episode": .string(episode.episodeName), "source": .string(video.sourceName), "poster": named.name(video.poster, video.posterHeaders ?? [:])])
        case .cloud(let file) where file.isFolder != true:
            let id = "favorite/\(favorite.key.hashValue)"
            opens[id] = { [weak store] in store?.play(file) }
            return .object(["id": .string(id), "name": .string(file.fileName), "source": .string(""), "poster": .null])
        default: break
        }
        guard case .video(let video) = favorite, let store, let listing = video.listingVideo(), let client = store.catalogClient(for: video) else { return nil }
        let id = "favorite/\(video.videoName.hashValue)/\(video.sourceName.hashValue)"
        opens[id] = { [weak self] in self?.push(Route(page: VideoDetailView.self) { AnyView(VideoDetailView(video: listing, client: client)) }) }
        return .object(["id": .string(id), "name": .string(video.videoName), "source": .string(video.sourceName), "poster": named.name(video.poster, video.posterHeaders ?? [:])])
    }
    private func list(_ id: String, _ title: String, _ items: [JSONValue]) -> JSONValue { .object(["id": .string(id), "title": .string(title), "items": .array(items)]) }

    // MARK: The page's own data

    /// What a title's or a video's page is about.
    struct Title: Equatable {
        /// A title of TMDB's, for the questions about it.
        var id = ""
        var name = "", overview = "", kind = "", genres = "", source = "", year: Int?, rating: Double?, minutes: Double?, poster: URL?, backdrop: URL?, headers: [String: String] = [:]
        /// Who made it, how many songs or chapters, where it stands ("Ongoing"), its tags, and where reading stopped.
        var author = "", count: Int?, status = "", tags: [String] = [], place = ""
        /// The comic source its cover comes from; on the shelf or among the favorites.
        var comic: String?, saved = false
        /// It reads on by itself once its chapters are in; why they can't be had.
        var busy = false, failed = ""
    }
    /// A song or a chapter of a page's list.
    struct Row: Equatable {
        var name = "", artist = "", album = "", duration: Double?, poster: URL?
        /// Read before; playing now, or where reading stopped.
        var read = false, current = false
    }
    static func rows(_ tracks: [MusicTrack], playing: String? = nil) -> [Row] {
        tracks.prefix(mostRows).map { .init(name: $0.displayTitle, artist: $0.displayArtistLine, album: $0.displayAlbum ?? "", duration: $0.duration, poster: $0.artwork, current: $0.id == playing) }
    }
    /// As many of a list as a script is given; the page's own part has them all.
    static let mostRows = 300
    func rows(_ rows: [Row], _ kind: String, from first: Int = 0, open: @escaping (Int) -> Void) -> JSONValue {
        .array(rows.prefix(Self.mostRows).enumerated().map { place, row in
            let index = first + place
            let id = "\(kind)/\(index)"
            opens[id] = { open(index) }
            return .object(["id": .string(id), "name": .string(row.name), "artist": .string(row.artist), "album": .string(row.album), "duration": row.duration.map(JSONValue.number) ?? .null,
                            "poster": named.name(row.poster), "read": .bool(row.read), "current": .bool(row.current)])
        })
    }

    /// What the music player is doing, but for the time, which its own parts follow.
    struct Playing: Equatable {
        var song = Row(), upNext: [Row] = [], first = 0
        var playing = false, busy = false, order = "", repeats = false, podcast = false, panel: String?, sideways = false, wide = false
    }
    func play(_ now: Playing) {
        let song = rows([now.song], "song") { _ in }.array?.first ?? .null
        set(["song": song, "upNext": rows(now.upNext, "next") { [weak self] in self?.store?.music.jump(to: now.first + $0) },
             "playing": .bool(now.playing), "busy": .bool(now.busy), "order": .string(now.order), "repeats": .bool(now.repeats), "podcast": .bool(now.podcast),
             "panel": now.panel.map(JSONValue.string) ?? .null, "sideways": .bool(now.sideways), "wide": .bool(now.wide)])
    }
    /// Reads on, or from the start.
    @ObservationIgnored var read: () -> Void = {}
    /// The video player's own way to do what a scene asks for.
    @ObservationIgnored var playerRun: ((PlayerLayoutScript.Command) -> Void)?
    /// The video player as its script knows it, and whether the controls show.
    func player(_ now: PlayerLayoutContext, visible: Bool) {
        guard let known = (try? JSONEncoder().encode(now)).flatMap({ try? JSONDecoder().decode(JSONValue.self, from: $0) })?.object else { return }
        set(known.merging(["visible": .bool(visible)]) { $1 })
    }
    @ObservationIgnored var showPanel: (String?) -> Void = { _ in }
    /// Something a script's button asks for.
    func run(_ command: PlayerLayoutScript.Command) {
        switch command.name {
        case "save":
            if samples == nil { LayoutNotes.shared.save(command.text ?? "") } else { tried = LayoutNotes.merged(tried, command.text ?? "") }
            return
        case "haptic": return UISelectionFeedbackGenerator().selectionChanged()
        default: break
        }
        if let playerRun { return playerRun(command) }
        guard let music = store?.music else { return }
        switch command.name {
        case "play": let id = command.text ?? ""; if let play = plays[id] { play() } else { open(id) }
        case "favorite" where command.text?.isEmpty == false: saves[command.text ?? ""]?.toggle()
        case "open": open(command.text ?? "")
        case "show": showPanel(command.text.flatMap { $0.isEmpty ? nil : $0 })
        case "read": read()
        case "playPause" where music.track != nil: music.toggle()
        case "next" where music.canAdvance: music.next()
        case "previous" where music.track != nil: music.previous()
        case "seek" where music.track != nil: music.seek(to: min(max(0, command.value ?? 0), music.duration ?? 0))
        case "shuffle" where music.changesPlayOrder: music.cyclePlayOrder()
        case "repeat" where music.offersRepeat: music.toggleListRepeat()
        case "close": music.presentsPlayer = false
        default: does[command.name]?()
        }
    }

    /// More of the list than `items` has, from a place in it on.
    @ObservationIgnored var more: ((Int) -> [Row])?
    @ObservationIgnored private(set) var openRow: (Int) -> Void = { _ in }
    /// The page was opened from a shelf whose book already stands where the page has it.
    @ObservationIgnored var held = false
    func show(_ title: Title, items: [Row] = [], related: [Volume] = [], wide: Bool = false, playing: Bool = false, away: Bool = false, open: @escaping (Int) -> Void = { _ in }) {
        openRow = open
        set(["held": .bool(held), "away": .bool(away), "playing": .bool(playing), "related": .array(related.map(volume)), "items": rows(items, "row", open: open), "wide": .bool(wide), "title": .object(["id": title.id.isEmpty ? .null : .string(title.id), "author": .string(title.author), "count": title.count.map { .number(Double($0)) } ?? .null, "status": .string(title.status),
                               "tags": .array(title.tags.map(JSONValue.string)), "saved": .bool(title.saved), "busy": .bool(title.busy), "failed": .string(title.failed), "place": .string(title.place), "name": .string(title.name), "overview": .string(title.overview), "kind": .string(title.kind), "genres": .string(title.genres), "source": .string(title.source),
                               "year": title.year.map { .number(Double($0)) } ?? .null, "rating": title.rating.map(JSONValue.number) ?? .null, "minutes": title.minutes.map(JSONValue.number) ?? .null,
                               "poster": title.comic.map { named.name(comic: title.poster?.absoluteString ?? "", $0) } ?? named.name(title.poster, title.headers), "backdrop": named.name(title.backdrop)])])
    }

    /// A comic or a novel on a shelf. `open` shows its page, `resume` reads on.
    struct Volume: Equatable {
        var id = "", name = "", author = "", poster: URL?, headers: [String: String] = [:], comic: String?
        var read: Int?, total: Int?, progress = 0.0, fresh = 0, started = false, place = "", audio = false
        static func == (a: Volume, b: Volume) -> Bool {
            a.id == b.id && a.name == b.name && a.author == b.author && a.poster == b.poster && a.read == b.read && a.total == b.total && a.progress == b.progress && a.fresh == b.fresh && a.started == b.started && a.place == b.place
        }
        var open: () -> Void = {}, resume: (() -> Void)?
    }
    func volume(_ one: Volume) -> JSONValue {
        let id = "volume/" + one.id, resume = "resume/" + one.id
        opens[id] = one.open; opens[resume] = one.resume ?? one.open; plays[id] = opens[resume]
        return .object(["id": .string(id), "resume": .string(resume), "name": .string(one.name), "author": .string(one.author), "read": one.read.map { .number(Double($0)) } ?? .null, "count": one.total.map { .number(Double($0)) } ?? .null,
                        "progress": .number(one.progress), "fresh": .number(Double(one.fresh)), "started": .bool(one.started), "place": .string(one.place), "audio": .bool(one.audio),
                        "poster": one.comic.map { named.name(comic: one.poster?.absoluteString ?? "", $0) } ?? named.name(one.poster, one.headers)])
    }
    /// A bookshelf, in the reader's own order. `filter`: what it is narrowed to.
    func shelf(_ volumes: [Volume], filter: String?, away: Bool = false) {
        set(["away": .bool(away), "items": .array(volumes.prefix(Self.mostVolumes).map(volume)), "count": .number(Double(volumes.count)), "filter": filter.map(JSONValue.string) ?? .null])
    }
    static let mostVolumes = 500

    /// The Music tab: a list of songs, which play, or of albums and playlists, which open.
    struct Shelf { var id: String, title: String, kind: String, items: [Row], open: (Int) -> Void, all: (() -> Void)? }
    struct Place { var id: String, name: String, symbol: String, count: Int?, open: () -> Void }
    func music(_ lists: [Shelf], places: [Place], now: Row?, playing: Bool, source: String, loading: Bool) {
        set(["lists": .array(lists.filter { !$0.items.isEmpty }.map { one in
            if let all = one.all { opens["all/" + one.id] = all }
            return .object(["id": .string(one.id), "title": .string(one.title), "kind": .string(one.kind), "all": one.all == nil ? .null : .string("all/" + one.id), "items": rows(one.items, "list/" + one.id, open: one.open)])
        }), "library": .array(places.map { one in
            opens["place/" + one.id] = one.open
            return .object(["id": .string("place/" + one.id), "name": .string(one.name), "kind": .string(one.symbol), "count": one.count.map { .number(Double($0)) } ?? .null])
        }), "song": now.flatMap { rows([$0], "now") { [weak self] _ in self?.does["player"]?() }.array?.first } ?? .null, "playing": .bool(playing), "source": .string(source), "loading": .bool(loading)])
    }

    /// Explore: its lists, those that have loaded, the featured titles first.
    func explore(_ lists: [(id: String, title: String, items: [TMDBCatalog.Item])]) {
        set(["lists": .array(lists.filter { !$0.items.isEmpty }.map { one in list(one.id, one.title, one.items.prefix(20).map(item)) })])
    }
    /// Watch Now: what is being watched, and favorites.
    func watchNow() {
        guard let store else { return }
        let watching = store.continueWatching.prefix(20).map(item), favorites = store.homeFavorites.prefix(30).compactMap(item)
        set(["lists": .array([list("continue", L10n.text("Continue Watching"), Array(watching)), list("favorites", store.homeFavoritesTitle, Array(favorites))])])
    }
    /// Made-up titles, for a trial.
    func sample() {
        if page == .player { return player(.init(), visible: true) }
        if page == .comics || page == .books {
            return shelf((1...9).map { .init(id: "sample/\($0)", name: "Book \($0)", author: "Someone", read: $0, total: 9, progress: Double($0) / 9, fresh: $0 % 3, started: $0 < 5, place: "Chapter \($0)") }, filter: nil)
        }
        if page == .music {
            let songs = (1...8).map { Row(name: "Song \($0)", artist: "Someone", album: "An Album", duration: 200, poster: nil) }
            return music([.init(id: "songs", title: "Songs", kind: "songs", items: songs, open: { _ in }, all: {}), .init(id: "albums", title: "Albums", kind: "albums", items: songs, open: { _ in }, all: nil)],
                         places: [.init(id: "liked", name: "Liked", symbol: "liked", count: 3, open: {})], now: songs[0], playing: true, source: "A Source", loading: false)
        }
        if page != .explore, page != .watchNow {
            let rows = (1...8).map { Row(name: "Part \($0)", artist: "Someone", album: "An Album", duration: 200, read: $0 < 3, current: $0 == 3) }
            guard page == .musicPlayer else { return show(.init(name: "A Title", overview: "What it is about.", kind: page.rawValue, author: "Someone", count: 8, tags: ["Drama"]), items: rows, playing: true) }
            return play(.init(song: rows[2], upNext: Array(rows.dropFirst(3)), first: 3, playing: true))
        }
        let titles = (1...8).map { JSONValue.object(["id": .string("sample/\($0)"), "name": .string("Title \($0)"), "overview": .string("What it is about."), "kind": .string("movie"), "year": .number(2026), "rating": .number(7.5),
                                                       "genres": .string("Drama"), "episode": .string("Episode \($0)"), "source": .string("A Source"), "progress": .number(0.4), "position": .number(600), "duration": .number(1500), "poster": .null, "backdrop": .null]) }
        set(["lists": .array((page == .explore ? ["featured", "trending"] : ["continue", "favorites"]).map { list($0, "A List", titles) })])
    }
    @ObservationIgnored private(set) var samples: LayoutSamples?
    /// How far a sample was watched: an episode of a series, or a film.
    func sampleProgress(_ index: Int, _ one: JSONValue) -> [String: JSONValue] {
        let series = one.object?["kind"] == .string("tv"), progress = 0.25 + Double(index * 3 % 5) * 0.15, duration = series ? 1500.0 : 7200
        return ["episode": .string(series ? L10n.text("Episode %lld", index + 2) : ""), "source": .string(""), "progress": .number(progress), "position": .number(duration * progress), "duration": .number(duration)]
    }
    /// The samples a layout's pictures are full of (`LayoutPreview`), which also answer what its script asks.
    func dress(_ samples: LayoutSamples) {
        self.samples = samples
        arrange(LayoutSampleParts.sections(page), eager: nil, wide: false, panel: nil)
        let films = samples.staged, titles = films.map(item), film = films.first, song = samples.songs.first, book = page == .comic ? samples.comics.first : samples.books.first
        func turned(_ by: Int) -> [JSONValue] { titles.isEmpty ? [] : Array(titles[(by % titles.count)...] + titles[..<(by % titles.count)]) }
        switch page {
        case .player: player(.init(), visible: true)
        case .explore:
            set(["lists": .array([list("featured", DiscoverSection.hero.title, turned(0)), list("trending", DiscoverSection.trending.title, turned(3)), list("nowPlaying", DiscoverSection.nowPlaying.title, turned(5)), list("topMovies", DiscoverSection.rankings.title, turned(1)), list("upcoming", DiscoverSection.upcoming.title, turned(7))])])
        case .watchNow:
            let watched = turned(1).enumerated().map { index, one in JSONValue.object((one.object ?? [:]).merging(sampleProgress(index, one)) { $1 }) }
            set(["lists": .array([list("continue", L10n.text("Continue Watching"), Array(watched.prefix(6))), list("favorites", L10n.text("Favorites"), turned(4))])])
        case .detail, .watch:
            show(.init(name: film?.displayName ?? "", overview: film?.displayOverview ?? LayoutSamples.overview, kind: film?.mediaType.rawValue ?? "movie", genres: film?.genreNames ?? "", year: film?.year, rating: film?.rating, minutes: samples.minutes(film), poster: film?.poster, backdrop: film?.backdrop))
        case .album: show(.init(name: song?.album ?? "", kind: "album", poster: song?.cover, author: song?.author ?? "", count: samples.albumRows().count), items: samples.albumRows(), playing: true)
        case .artist: show(.init(name: song?.author ?? "", kind: "artist", poster: samples.singer ?? song?.cover, count: 48), items: samples.artistRows(), playing: true)
        case .book, .comic: show(.init(name: book?.name ?? "", overview: LayoutSamples.about(comic: page == .comic), kind: page.rawValue, poster: book?.cover, author: book?.author ?? "", count: 24, place: L10n.text("Chapter %lld", 4), saved: true), items: LayoutSamples.chapters(), related: Array(samples.volumes(comics: page == .comic).dropFirst()))
        case .comics, .books: shelf(samples.volumes(comics: page == .comics), filter: nil)
        case .musicPlayer: play(.init(song: samples.rows()[0], upNext: Array(samples.rows().dropFirst()), first: 1, playing: true))
        case .music:
            func shelf(_ id: String, _ title: String, _ kind: String, _ from: Int) -> Shelf {
                // Albums go by their own names.
                let named = kind == "albums" ? samples.songs.map { Row(name: $0.album, artist: $0.author, poster: $0.cover) } : samples.rows()
                return .init(id: id, title: title, kind: kind, items: Array(named.dropFirst(from) + named.prefix(from)), open: { _ in }, all: {})
            }
            music([shelf("songs", L10n.text("Popular Songs on Yingxia"), "songs", 1), shelf("albums", L10n.text("Popular Albums on Yingxia"), "albums", 3), shelf("charts", L10n.text("Top Charts"), "charts", 5)],
                  places: [.init(id: "liked", name: L10n.text("Liked Songs"), symbol: "liked", count: 48, open: {}), .init(id: "playlists", name: L10n.text("Playlists"), symbol: "playlists", count: 6, open: {})], now: samples.rows()[0], playing: true, source: "", loading: false)
        }
    }
    /// The sections the app's own page would show now, in its order; the first `eager` of them it lays out at once.
    @ObservationIgnored private var arranged: [String: JSONValue] = [:]
    @ObservationIgnored private var fields: [String: JSONValue] = [:]
    func arrange(_ sections: [String], eager: Int?, wide: Bool, panel: String?) {
        arranged = ["sections": .array(sections.map(JSONValue.string)), "eager": .number(Double(eager ?? sections.count)), "wide": .bool(wide), "panel": panel.map(JSONValue.string) ?? .null]
        set(fields)
    }
    private func set(_ fields: [String: JSONValue]) {
        self.fields = fields
        let next = JSONValue.object(fields.merging(arranged) { $1 }.merging(["page": .string(page.rawValue), "language": .string(TMDBMatch.language)]) { $1 })
        if next != value { value = next }
    }
}
#endif
