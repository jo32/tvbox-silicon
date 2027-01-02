#if os(iOS)
import SwiftUI
import TVCore

/// What a layout's script may ask for besides what its page shows (ScriptAssets/layouts/guide.md, "More can be asked for"), and
/// what it can do with an item. As in `PageData`, no addresses, keys or accounts: titles, progress, covers and ids.
extension PageData {
    /// Questions about what is on this device are answered at once, and again whenever the answer changes; the others ask TMDB or a music catalog.
    static let here = ["watch.history", "watch.continue", "watch.favorites", "watch.following", "live.favorites", "live.recent", "downloads.list",
                       "music.now", "music.recent", "music.liked", "music.playlists", "music.playlist", "books.shelf", "comics.shelf", "item.saved", "app.sections"]
    static let away = ["explore.list", "explore.search", "explore.filter", "explore.title", "explore.season", "explore.people", "explore.person",
                       "explore.ratings", "explore.calendar", "explore.upcoming", "explore.douban", "explore.brands", "yingxia.popular", "yingxia.commented", "yingxia.audience", "yingxia.notes", "music.search", "page.items"]

    /// The answer of a question about this device; nil for the others. `changed` is told once, when another one would come now.
    func follow(_ name: String, _ options: [String: JSONValue], changed: @escaping @MainActor @Sendable () -> Void) throws -> JSONValue? {
        guard samples == nil, Self.here.contains(name), let store else { return nil }
        if name == "watch.following" { Self.readSchedules(store) }
        return try withObservationTracking { Result { try local(name, options, store) } } onChange: { Task { @MainActor in changed() } }.get()
    }

    private func list(_ items: [JSONValue], _ more: [String: JSONValue] = [:]) -> JSONValue { .object(more.merging(["items": .array(items)]) { $1 }) }
    private func limit(_ options: [String: JSONValue], _ usual: Int = 50) -> Int { min(Self.mostRows, max(1, options["limit"]?.int ?? usual)) }
    /// The item a question is about: its id, or the item itself.
    private func asked(_ options: [String: JSONValue], _ key: String = "id") -> String { options[key]?.string ?? options[key]?.object?["id"]?.string ?? "" }
    private func text(_ value: String?) -> JSONValue { value.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null }
    private func number(_ value: Int?) -> JSONValue { value.map { .number(Double($0)) } ?? .null }

    // MARK: On this device

    private func local(_ name: String, _ options: [String: JSONValue], _ store: Store) throws -> JSONValue {
        let most = limit(options), hidden = store.hiddenSections
        switch name {
        case "watch.history": return list(store.visibleHistory.prefix(min(200, most)).map(item))
        case "watch.continue": return list(store.continueWatching.prefix(most).map(item))
        case "watch.favorites": return list(store.homeFavorites.prefix(most).compactMap(item))
        case "watch.following": return list(store.followedShows.shows.prefix(most).map { show in
            .object((item(show.catalogItem).object ?? [:]).merging(["next": next(show.id)]) { $1 })
        })
        case "live.favorites":
            guard !hidden.contains(.live) else { return list([]) }
            return list(store.visibleFavorites(.live).prefix(most).compactMap { if case .live(let channel) = $0 { self.channel(channel, "favorite") { [weak store] in store?.watchFavorite(channel) } } else { nil } })
        case "live.recent":
            guard !hidden.contains(.live) else { return list([]) }
            return list(store.recentLive.prefix(most).map { one in channel(one.channel, "recent") { [weak store] in store?.watch(one.channel, on: .recents) } })
        case "downloads.list":
            DownloadLibrary.shared.loadIfNeeded()
            return list(DownloadLibrary.shared.items.reversed().prefix(most).map { one in
                let id = "download/" + one.id
                opens[id] = { [weak store] in
                    guard let store else { return }
                    if let now = DownloadLibrary.shared.item(id: one.id), now.status == .completed { store.playing = store.savedChannel(now) } else { try? AgentNavigator.open(.downloads, in: store) }
                }
                return .object(["id": .string(id), "name": .string(one.title), "episode": .string(one.episode), "status": .string(one.status.rawValue), "progress": .number(one.status == .completed ? 1 : one.fraction),
                                "size": .number(Double(one.size)), "poster": named.name(one.poster, one.posterHeaders)])
            })
        case "music.now":
            let music = store.music, playing = music.track, track = playing ?? music.library.musicResumePoint?.queue.current
            guard !hidden.contains(.music), let track else { return .object(["song": .null, "playing": .bool(false), "items": .array([])]) }
            let queue = playing == nil ? nil : music.queue, first = (queue?.index ?? 0) + 1
            let song = songs([track], "playing") { [weak store] _ in
                guard let store else { return }
                if store.music.track != nil { store.music.presentsPlayer = true } else { store.music.resume() }
            }.first ?? .null
            return .object(["song": song, "playing": .bool(music.isPlaying), "duration": track.duration.map(JSONValue.number) ?? .null, "saved": .bool(store.favorites.contains(.music(track))),
                            "items": .array(songs((queue?.tracks.dropFirst(first) ?? []).prefix(most), "queue") { [weak store] in store?.music.jump(to: first + $0) })])
        case "music.recent":
            guard !hidden.contains(.music) else { return list([]) }
            let tracks = Array(store.music.library.history.compactMap(\.track).prefix(most))
            return list(songs(tracks, "recent") { [weak store] in guard let store else { return }; store.music.play(store.music.library.recentQueue(from: tracks[$0])) })
        case "music.liked":
            guard !hidden.contains(.music) else { return list([]) }
            let all = store.favorites.musicTracks
            return list(songs(all.prefix(most), "liked") { [weak store] in store?.music.play(MusicQueue(tracks: all, start: $0, source: MusicLikedView.title)) }, ["count": .number(Double(all.count))])
        case "music.playlists":
            guard !hidden.contains(.music) else { return list([]) }
            return list(store.playlists.playlists.prefix(most).map { one in
                let id = "playlist/" + one.id
                opens[id] = { [weak self] in self?.push(Route { AnyView(MusicPlaylistView(id: one.id)) }) }
                plays[id] = { [weak store] in if let now = store?.playlists.playlist(one.id), !now.tracks.isEmpty { store?.music.play(MusicQueue(tracks: now.tracks, source: now.name, playlistID: now.id)) } }
                return .object(["id": .string(id), "name": .string(one.name), "count": .number(Double(one.tracks.count)), "poster": named.name(one.tracks.lazy.compactMap(\.artwork).first)])
            })
        case "music.playlist":
            let id = asked(options)
            guard !hidden.contains(.music), id.hasPrefix("playlist/"), let one = store.playlists.playlist(String(id.dropFirst(9))) else { return list([]) }
            return list(songs(one.tracks.prefix(most), id) { [weak store] in store?.music.play(MusicQueue(tracks: one.tracks, start: $0, source: one.name, playlistID: one.id)) }, ["name": .string(one.name), "count": .number(Double(one.tracks.count))])
        case "books.shelf":
            guard !hidden.contains(.novels) else { return list([]) }
            let shelf = NovelLibrary.sorted(NovelLibrary.shown(NovelStore.shared.shelf), by: .recent)
            return list(shelf.prefix(most).map { entry in
                let book = entry.volume, request = entry.displayBook.coverRequest
                let open = { @MainActor [weak self] (reads: Bool) in self?.push(Route { AnyView(NovelDetailView(book: entry.book, continuesReading: reads)) }); return () }
                return volume(.init(id: "book/" + entry.id, name: ContentText.display(book.title), author: ContentText.display(book.detail), poster: request?.url, headers: request?.headers ?? [:], read: book.read, total: book.total, progress: book.fraction,
                                    fresh: book.newChapters, started: book.started, place: ContentText.display(book.chapter), audio: book.isAudio, open: { open(false) }, resume: { open(true) }))
            }, ["count": .number(Double(shelf.count))])
        case "comics.shelf":
            guard !hidden.contains(.manga) else { return list([]) }
            let manga = MangaStore.shared
            let shelf = MangaBookshelf.entries(category: .all, favorites: manga.favorites, history: manga.history, bookmarks: manga.bookmarks, cached: [], updates: manga.updates, sort: .recentlyRead)
            return list(shelf.prefix(most).map { entry in
                let book = entry.volume, comic = entry.comic
                let open = { @MainActor [weak self] (reads: Bool) in self?.push(Route { AnyView(MangaDetailView(comic: comic, continuesReading: reads)) }); return () }
                return volume(.init(id: "comic/" + entry.id, name: ContentText.display(book.title), author: ContentText.display(book.detail), poster: URL(string: comic.cover), comic: comic.sourceKey, read: book.read, total: book.total, progress: book.fraction,
                                    fresh: book.newChapters, started: book.started, place: entry.progress.map(MangaProgressText.short) ?? "", open: { open(false) }, resume: { open(true) }))
            }, ["count": .number(Double(shelf.count))])
        case "item.saved": return .object(["saved": .bool(isSaved(asked(options), store))])
        case "app.sections": return list(AgentNavigator.sections(store).map { .object(["id": .string("section/" + AgentNavigator.name($0)), "name": .string($0.title), "icon": .string($0.icon)]) })
        default: throw Refusal("There is no question “\(name)”.")
        }
    }
    /// A title by its id alone: it can be asked about before it has loaded, and is followed from then on.
    private func isSaved(_ id: String, _ store: Store) -> Bool {
        guard let (kind, number) = try? title(id) else { return saves[id]?.is() ?? false }
        return kind == .tv ? store.followedShows.contains(number) : store.followedTitles.contains(number)
    }
    private func channel(_ channel: Channel, _ kind: String, _ watch: @escaping () -> Void) -> JSONValue {
        let id = "channel/\(kind)/\(channel.id.hashValue)"
        opens[id] = watch
        return .object(["id": .string(id), "name": .string(channel.name), "group": .string(channel.displayGroup), "kind": .string("live"), "poster": named.name(channel.logo)])
    }
    /// Songs, which play with the list they stand in and can be liked.
    private func songs(_ tracks: some Collection<MusicTrack>, _ kind: String, play: @escaping (Int) -> Void) -> [JSONValue] {
        let now = store?.music.track?.id
        for (place, track) in tracks.prefix(Self.mostRows).enumerated() {
            saves["\(kind)/\(place)"] = (is: { [weak store] in store?.favorites.contains(.music(track)) ?? false }, toggle: { [weak store] in store?.favorites.toggle(.music(track)) })
        }
        return rows(Self.rows(Array(tracks), playing: now), kind, open: play).array ?? []
    }

    // MARK: TMDB and the music catalogs

    /// A title by its id: one of the data, or `title/movie:603`.
    private func title(_ id: String) throws -> (TMDBMatch.MediaType, Int) {
        let parts = id.split(separator: "/").last?.split(separator: ":").map(String.init) ?? []
        guard id.hasPrefix("title/"), parts.count == 2, let kind = TMDBMatch.MediaType(rawValue: parts[0]), let number = Int(parts[1]), number > 0 else { throw Refusal("“\(id)” isn't a title. Its id is that of an item of Explore, or page.title.id on `detail`: title/movie:603.") }
        return (kind, number)
    }
    private func person(_ id: Int?, _ name: String, _ role: String?, _ picture: URL?) -> JSONValue {
        let key = id.map { "person/\($0)" }
        if let id, let key { opens[key] = { [weak self] in self?.push(Route { AnyView(DiscoverPersonView(id: id, name: name, profile: picture)) }) } }
        return .object(["id": text(key), "kind": .string("person"), "name": .string(name), "role": text(role), "poster": named.name(picture)])
    }
    private func item(_ one: TMDBMatch.Candidate) -> JSONValue {
        item(TMDBCatalog.Item(id: one.id, mediaType: one.mediaType, name: one.name, originalName: one.originalName ?? one.name, year: one.year, overview: one.overview ?? "", poster: one.poster, backdrop: nil, rating: nil, genreIDs: []))
    }
    private func pages(_ found: TMDBCatalog.SearchPage) -> JSONValue {
        list(found.items.map(item), ["page": .number(Double(found.page)), "pages": .number(Double(found.totalPages))])
    }

    func answer(_ name: String, _ options: [String: JSONValue]) async throws -> JSONValue {
        let page = min(50, max(1, options["page"]?.int ?? 1)), words = String((options["query"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        if let samples, name != "page.items" {
            guard Self.here.contains(name) || Self.away.contains(name) else { throw unknown(name) }
            return sampled(name, options, samples)
        }
        switch name {
        case "explore.list":
            let asked = options["list"]?.string ?? ""
            guard let feed = TMDBCatalog.Feed(rawValue: asked) else { throw Refusal("There is no list “\(asked)”. The lists are: \(TMDBCatalog.Feed.allCases.map(\.rawValue).joined(separator: ", ")).") }
            let found = try await list(feed, page)
            return list(found.items.map(item), ["page": .number(Double(found.page)), "pages": .number(Double(found.totalPages))])
        case "explore.search":
            guard !words.isEmpty else { throw Refusal("explore.search needs a query.") }
            let kind: TMDBCatalog.SearchKind = options["kind"]?.string == "tv" ? .tv : .movie
            return pages(try await fetched("search|\(kind)|\(page)|\(words.lowercased())", 600) { try await TMDBCatalog.search(query: words, kind: kind, page: page) })
        case "explore.filter":
            let kind: TMDBCatalog.SearchKind = options["kind"]?.string == "tv" ? .tv : .movie
            let genres = (options["genres"]?.array?.compactMap(\.string) ?? [options["genres"]?.string].compactMap { $0 }).map { $0.lowercased().replacingOccurrences(of: " ", with: "_") }
            let known = DiscoverTools.genres.filter { (kind == .movie ? $0.value.movie : $0.value.tv) != nil }
            if let wrong = genres.first(where: { known[$0] == nil }) { throw Refusal("There is no genre “\(wrong)” for \(kind.rawValue). The genres are: \(known.keys.sorted().joined(separator: ", ")).") }
            var filter = TMDBCatalog.Filter()
            filter.kind = kind; filter.matchAllGenres = true; filter.genres = Set(genres.compactMap { kind == .movie ? known[$0]?.movie : known[$0]?.tv })
            filter.originalLanguage = String((options["language"]?.string ?? "").prefix(5)).lowercased()
            func within(_ key: String, _ range: ClosedRange<Int>) -> String { options[key]?.int.map { String(min(range.upperBound, max(range.lowerBound, $0))) } ?? "" }
            filter.from = within("from", 1870...2100); filter.to = within("to", 1870...2100)
            filter.minRuntime = within("minMinutes", 0...1000); filter.maxRuntime = within("maxMinutes", 0...1000)
            switch options["sort"]?.string {
            case "rating": filter.sort = "vote_average.desc"; filter.votes = 200
            case "newest": filter.sort = "date.desc"; filter.votes = 10
            case nil, "popular": break
            case let other?: throw Refusal("There is no sort “\(other)”: popular, rating or newest.")
            }
            let asked = filter, key = ["filter", "\(kind)", "\(page)", genres.sorted().joined(separator: ","), filter.originalLanguage, filter.from, filter.to, filter.minRuntime, filter.maxRuntime, filter.sort].joined(separator: "|")
            return pages(try await fetched(key, 600) { try await TMDBCatalog.search(kind: kind, page: page, filter: asked) })
        case "explore.title":
            let (kind, id) = try title(asked(options)), one = try await fetched("title|\(kind.rawValue):\(id)", 3600) { try await TMDBMatch.details(kind, id: id, season: nil) }
            let about = item(TMDBCatalog.Item(id: one.id, mediaType: one.mediaType, name: one.name, originalName: one.originalName, year: one.year, overview: one.overview, poster: one.poster, backdrop: one.backdrop, rating: one.rating, genreIDs: [], date: one.date, ratings: one.ratings))
            var all = about.object ?? [:]
            all["genres"] = .string(one.genres.joined(separator: " / ")); all["genreList"] = .array(one.genres.map(JSONValue.string))
            all["originalName"] = .string(one.originalName); all["tagline"] = text(one.tagline); all["date"] = text(one.date); all["status"] = text(one.status)
            all["minutes"] = one.runtime.map(JSONValue.number) ?? .null; all["votes"] = .number(Double(one.voteCount))
            all["countries"] = .array(one.countries.map(JSONValue.string)); all["networks"] = .array(one.networks.map(JSONValue.string))
            all["logo"] = named.name(one.logo)
            all["studios"] = .array((one.studios ?? []).map { .object(["name": .string($0.name), "poster": named.name($0.logo)]) })
            all["stills"] = .array((one.stills ?? []).prefix(40).map { .object(["poster": named.name($0), "backdrop": named.name($0)]) })
            all["cast"] = .array(one.cast.prefix(60).map { person($0.id, $0.name, $0.role, $0.profile) })
            all["crew"] = .array(one.crew.prefix(40).map { person($0.id, $0.name, $0.role, $0.profile) })
            all["seasons"] = .array(one.seasons.map { .object(["number": .number(Double($0.number)), "name": .string($0.name), "count": .number(Double($0.episodeCount)), "year": number($0.year), "poster": named.name($0.poster)]) })
            all["related"] = .array((one.recommendations ?? []).map(item))
            return .object(all)
        case "explore.season":
            let (kind, id) = try title(asked(options))
            guard kind == .tv, let number = options["season"]?.int, 0...500 ~= number else { throw Refusal("explore.season needs a series' id and a season's number.") }
            let found = try await fetched("season|\(id)|\(number)", 3600) { try await TMDBMatch.details(kind, id: id, season: number).season }
            return list((found?.episodes ?? []).map { one in
                .object(["number": .number(Double(one.number)), "name": .string(one.name), "overview": .string(one.overview), "date": text(one.airDate), "minutes": one.runtime.map(JSONValue.number) ?? .null,
                         "rating": one.rating.flatMap { $0 > 0 ? .number($0) : nil } ?? .null, "poster": named.name(one.still), "backdrop": named.name(one.still)])
            }, ["name": .string(found?.name ?? ""), "overview": .string(found?.overview ?? ""), "poster": named.name(found?.poster)])
        case "explore.people":
            guard words.isEmpty else { return list(try await fetched("people|\(page)|\(words.lowercased())", 600) { try await TMDBCatalog.search(query: words, kind: .person, page: page) }.people.map { person($0.id, $0.name, $0.department, $0.profile) }) }
            return list(try await collections().people.map { person($0.id, $0.name, nil, $0.profile) })
        case "explore.person":
            let key = asked(options)
            guard key.hasPrefix("person/"), let id = Int(key.dropFirst(7)) else { throw Refusal("“\(key)” isn't a person: their id is that of someone in cast, crew or explore.people.") }
            let one = try await fetched("person|\(id)", 3600) { try await TMDBCatalog.person(id) }
            return .object((person(one.id, one.name, one.department, one.profile).object ?? [:]).merging(["overview": .string(one.biography), "birthday": text(one.birthday), "birthplace": text(one.birthplace),
                "items": .array(one.works.prefix(100).map { work in .object((item(work.item).object ?? [:]).merging(["role": text(work.roles.joined(separator: " / "))]) { $1 }) })]) { $1 })
        case "music.search":
            guard let store, !store.hiddenSections.contains(.music) else { return list([]) }
            guard !words.isEmpty else { throw Refusal("music.search needs a query.") }
            let asked = options["kind"]?.string ?? "songs"
            guard let kind = MusicSearchKind.filters.first(where: { $0.rawValue == asked }) else { throw Refusal("There is no kind “\(asked)”: songs, artists, albums or playlists.") }
            // One for each question: two asked together don't end each other.
            let model = try await fetched("music|\(asked)|\(words.lowercased())", 600) {
                let model = MusicSearchModel(kind: kind)
                model.search(words, kind: kind, immediately: true)
                try await Task.sleep(for: .milliseconds(300))
                for _ in 0..<60 where model.busy { try await Task.sleep(for: .milliseconds(250)) }
                guard !model.failed else { throw URLError(.cannotLoadFromNetwork) }
                return model
            }
            guard kind.collectionKind != nil else {
                let tracks = Array(model.results.prefix(100))
                return list(songs(tracks, "found/\(asked)/\(words)") { [weak store] in store?.music.play(MusicQueue(tracks: tracks, start: $0)) })
            }
            return list(model.collections.prefix(60).map { one in
                let id = "collection/" + one.id
                opens[id] = { [weak self] in self?.push(Route { AnyView(MusicCollectionView(collection: one)) }) }
                return .object(["id": .string(id), "name": .string(ContentText.display(one.title)), "artist": text(one.subtitle), "kind": .string(one.kind.rawValue), "count": number(one.trackCount), "year": text(one.year), "poster": named.name(one.artwork)])
            })
        case "explore.ratings", "explore.calendar", "explore.upcoming", "explore.douban", "explore.brands", "yingxia.popular", "yingxia.commented", "yingxia.audience", "yingxia.notes":
            guard let store, !store.hiddenSections.contains(.discover) else { return list([]) }
            return try await discovered(name, options)
        case "page.items":
            let from = max(0, options["from"]?.int ?? 0)
            guard let more else { throw Refusal("page.items is for a book's or a comic's page.") }
            return .object(["items": rows(more(from), "row", from: from, open: openRow)])
        case _ where Self.here.contains(name): return list([])
        default: throw unknown(name)
        }
    }

    // MARK: Servers, asked sparingly

    /// An answer of a server, shared by all pages and layouts and kept `seconds` (`LayoutRequests`).
    private func fetched<Value: Sendable>(_ key: String, _ seconds: TimeInterval, _ work: @escaping @MainActor @Sendable () async throws -> Value) async throws -> Value {
        try await LayoutRequests.shared.ask(TMDBMatch.language + "|" + key, for: seconds, work)
    }
    /// What Explore itself has is not asked for again.
    private func list(_ feed: TMDBCatalog.Feed, _ page: Int) async throws -> TMDBCatalog.Page {
        if page == 1, DiscoverModel.shared.loaded, let here = DiscoverModel.shared.page(feed) { return here }
        return try await fetched("list|\(feed.rawValue)|\(page)", 600) { try await TMDBCatalog.page(feed, page: page) }
    }
    private func collections() async throws -> TMDBCatalog.Collections {
        if DiscoverModel.shared.loaded, let here = DiscoverModel.shared.collections { return here }
        return try await fetched("collections", 3600) { try await TMDBCatalog.collections() }
    }
    /// The next episodes of a series followed, when its days are known.
    private func next(_ show: Int) -> JSONValue {
        guard let schedule = DiscoverModel.shared.following[show], let day = schedule.next(today: DiscoverFollowing.today) else { return .null }
        return .object(["season": .number(Double(schedule.season)), "episode": .number(Double(day.episodes.first ?? 0)), "episodes": .string(day.range), "date": .string(day.date)])
    }
    private static var schedulesRead = (at: Date.distantPast, shows: [Int]())
    /// As Explore's own calendar of them reads them, which keeps each for half a day.
    private static func readSchedules(_ store: Store) {
        let shows = store.followedShows.shows.map(\.id)
        guard !shows.isEmpty, shows != schedulesRead.shows || Date().timeIntervalSince(schedulesRead.at) > 600 else { return }
        schedulesRead = (Date(), shows)
        Task { await DiscoverModel.shared.loadFollowing(shows) }
    }

    private func person(_ one: Audience.Person) -> JSONValue { .object(["kind": .string("person"), "name": .string(one.shownName), "tier": text(one.tier), "poster": named.name(one.avatar)]) }
    private func notes(_ notes: [Audience.Commented.Note]) -> JSONValue {
        let gone = AccountStore.shared.goneNotes
        return .array(notes.filter { !gone.contains($0.id) }.map { .object(["text": .string(ContentText.display($0.note)), "date": .string(Date(timeIntervalSince1970: $0.updated ?? $0.created).formatted(.iso8601)), "person": person($0.person)]) })
    }
    /// Scores of titles that came without, as those of the viewer's own shelves: not kept with theirs.
    private static let ratings = LibraryRatings(file: nil)

    private func discovered(_ name: String, _ options: [String: JSONValue]) async throws -> JSONValue {
        let model = DiscoverModel.shared
        switch name {
        case "explore.ratings":
            let titles = (options["items"]?.array ?? []).prefix(60).compactMap { one -> LibraryRatings.Title? in
                guard let known = self.titles[one.string ?? one.object?["id"]?.string ?? ""] else { return nil }
                return .init(type: known.mediaType, id: known.id, name: known.name, originalName: known.originalName, year: known.year)
            }
            guard !titles.isEmpty else { throw Refusal("explore.ratings needs items: titles of an answer, 60 at most.") }
            let found = try await fetched("ratings|" + titles.map(\.key).sorted().joined(separator: ","), 3600) {
                await Self.ratings.load(titles)
                return Self.ratings.ratings
            }
            return list(titles.map { .object(["id": .string("title/" + $0.key), "ratings": Self.scores(found[$0.key])]) })
        case "explore.calendar":
            let kind = options["kind"]?.string ?? "tv", region = TMDBCalendar.Region(rawValue: options["region"]?.string ?? "all")
            guard let region, kind == "tv" || kind == "anime" else { throw Refusal("explore.calendar has the kinds tv and anime, and for tv the regions \(TMDBCalendar.Region.allCases.map(\.rawValue).joined(separator: ", ")).") }
            let week: TMDBCalendar.Week
            if kind == "anime" {
                if model.loaded, let here = model.calendar[.anime], here.current() { week = here } else { week = try await fetched("calendar|anime", 1800) { try await TMDBCalendar.week(.anime) } }
            } else {
                week = try await fetched("calendar|\(region.rawValue)", 1800) {
                    guard let week = await DiscoverSeriesCalendars.shared.load(region) else { throw URLError(.cannotLoadFromNetwork) }
                    return week
                }
            }
            let today = week.today()?.date
            return .object(["days": .array(week.days.map { day in
                .object(["date": .string(day.date), "weekday": .number(Double(day.weekday)), "today": .bool(day.date == today), "items": .array(day.items.prefix(60).map { one in
                    var about: [String: JSONValue] = ["id": .null, "name": .string(ContentText.display(one.title))]
                    if let work = one.tmdb { about = item(TMDBCatalog.Item(id: work.id, mediaType: work.type, name: one.title, originalName: one.originalTitle, year: nil, overview: one.overview ?? "", poster: one.cover, backdrop: nil, rating: one.rating, genreIDs: [], ratings: one.ratings)).object ?? about }
                    return .object(about.merging(["poster": named.name(one.cover), "season": number(one.season), "episode": number(one.episode), "time": text(one.airsAt), "network": text(one.network)]) { $1 })
                })])
            }), "credits": .array(week.attribution.map { .string($0.name) })])
        case "explore.upcoming":
            return list(try await fetched("upcoming", 1800) { await model.loadUpcoming(); return try Self.some(model.upcoming) }.prefix(Self.mostRows).map { one in .object((item(one).object ?? [:]).merging(["date": text(one.date)]) { $1 }) })
        case "explore.douban":
            let lists: [String: DoubanCatalog.Feed] = ["movies": .movies, "tv": .television, "variety": .variety], asked = options["list"]?.string ?? "movies"
            guard let feed = lists[asked] else { throw Refusal("There is no list “\(asked)” of Douban's: movies, tv or variety.") }
            return list(try await fetched("douban|" + asked, 1800) { await model.loadDouban([feed]); return try Self.some(model.douban[feed] ?? []) }.map { one in
                let id = "douban/" + one.id
                opens[id] = { [weak self] in self?.push(Route { AnyView(DoubanTitleView(item: one)) }) }
                return .object(["id": .string(id), "name": .string(ContentText.display(one.title)), "overview": .string(ContentText.display(one.subtitle)), "kind": .string(one.mediaType.rawValue), "year": number(one.year), "rating": one.rating.map(JSONValue.number) ?? .null,
                                "genres": .string(""), "poster": named.name(one.cover, ["Referer": DoubanCatalog.referer]), "backdrop": .null, "ratings": one.rating.map { .object(["douban": .number($0)]) } ?? .null])
            })
        case "explore.brands":
            let all = try await collections()
            func brands(_ brands: [TMDBCatalog.Brand]) -> JSONValue { .array(brands.map { .object(["name": .string($0.name), "list": .string($0.feed.rawValue), "poster": named.name($0.logo)]) }) }
            return .object(["networks": brands(all.networks), "studios": brands(all.companies)])
        case "yingxia.popular":
            return list(try await fetched("popular", 300) { await model.loadPopular(); return try Self.some(model.popular) }.map(item))
        case "yingxia.commented":
            _ = try await fetched("commented", 300) { await model.loadCommented(); return try Self.some(model.commented).count }
            return list(model.commented.map { one in .object((item(one.item).object ?? [:]).merging(["count": .number(Double(one.entry.count)), "notes": notes(one.entry.notes)]) { $1 }) })
        case "yingxia.audience":
            if let many = options["items"]?.array {
                guard audienceLineupsVisible else { return list([]) }
                let works = many.prefix(Audience.worksPerRequest).compactMap { try? title($0.string ?? $0.object?["id"]?.string ?? "") }.map { Audience.work($0.0, id: $0.1) }
                guard !works.isEmpty else { throw Refusal("yingxia.audience needs an id, or items: 40 titles at most.") }
                let found = try await fetched("audience|" + works.sorted().joined(separator: ","), 300) { try await Audience.summaries(works) }
                return list(works.map { work in .object(["id": .string("title/" + work), "count": .number(Double(found[work]?.count ?? 0)), "people": .array((found[work]?.people ?? []).map(person))]) })
            }
            let (kind, id) = try title(asked(options)), work = Audience.work(kind, id: id)
            guard audienceTitlePageVisible else { return list([], ["count": .number(0)]) }
            let found = try await fetched("audience|one|" + work, 300) { try await Audience.page(work) }
            return list(found.people.prefix(100).map(person), ["count": .number(Double(found.count))])
        case "yingxia.notes":
            let (kind, id) = try title(asked(options)), work = Audience.work(kind, id: id), page = min(20, max(1, options["page"]?.int ?? 1))
            let found = try await fetched("notes|\(work)|\(page)", 300) { try await Audience.notes(work, offset: (page - 1) * 30) }
            return .object(["items": notes(found.notes), "count": .number(Double(found.count)), "more": .bool(found.next != nil)])
        default: throw unknown(name)
        }
    }
    /// Explore's lists stay empty when a server doesn't answer.
    private static func some<Value>(_ items: [Value]) throws -> [Value] { guard !items.isEmpty else { throw URLError(.cannotLoadFromNetwork) }; return items }

    private func unknown(_ name: String) -> Refusal { Refusal("There is no question “\(name)”. The questions are: \((Self.away + Self.here).joined(separator: ", ")).") }

    // MARK: Samples

    /// The same questions in a picture or a trial of a layout: nothing of the viewer's.
    private func sampled(_ name: String, _ options: [String: JSONValue], _ samples: LayoutSamples) -> JSONValue {
        let titles = samples.staged.map(item), songs = rows(samples.rows(), "list/songs") { _ in }.array ?? [], people = samples.cast.map { person(nil, ContentText.display($0.name), $0.role.map { ContentText.display($0) } ?? L10n.text("Actor"), $0.profile) }
        let viewers = LayoutSamples.viewers.map { person(nil, $0.name, nil, nil) }
        func turned(_ by: Int) -> [JSONValue] { titles.isEmpty ? [] : Array(titles[(by % titles.count)...] + titles[..<(by % titles.count)]) }
        let scored = JSONValue.object(["douban": .number(8.1), "imdb": .number(7.6), "rottenTomatoes": .number(91)])
        let said = zip(viewers, LayoutSamples.viewers).map { JSONValue.object(["text": .string($1.note), "date": .string("2026-01-01T12:00:00Z"), "person": $0]) }
        switch name {
        case "music.now": return .object(["song": songs.first ?? .null, "playing": .bool(true), "duration": .number(200), "saved": .bool(true), "items": .array(Array(songs.dropFirst()))])
        case "music.search" where options["kind"] == nil || options["kind"] == .string("songs"), "music.recent", "music.liked", "music.playlist": return list(songs, ["name": .string(L10n.text("Liked Songs")), "count": .number(Double(songs.count))])
        case "music.playlists", "music.search": return list(samples.songs.enumerated().map { .object(["id": .string("list/albums/\($0)"), "name": .string($1.album), "artist": .string($1.author), "count": .number(12), "poster": named.name($1.cover)]) })
        case "books.shelf", "comics.shelf": let all = samples.volumes(comics: name == "comics.shelf"); return list(all.map(volume), ["count": .number(Double(all.count))])
        case "live.favorites", "live.recent": return list((1...6).map { .object(["id": .string("sample/channel/\($0)"), "name": .string(L10n.text("Live TV") + " \($0)"), "group": .string(""), "kind": .string("live"), "poster": .null]) })
        case "watch.history", "watch.continue", "downloads.list":
            return list(turned(1).enumerated().map { index, one in .object((one.object ?? [:]).merging(sampleProgress(index, one)) { $1 }.merging(["status": .string("completed"), "size": .number(7e8),
                                                                                                                                                  "watchedAt": .string(Date(timeIntervalSinceNow: -Double(index) * 86_400).formatted(.iso8601)),
                                                                                                                                                  "completed": .bool(index % 2 == 0)]) { $1 }) })
        case "item.saved": return .object(["saved": .bool(true)])
        case "watch.following": return list(titles.map { .object(($0.object ?? [:]).merging(["next": .object(["season": .number(1), "episode": .number(5), "episodes": .string("5"), "date": .string(DiscoverFollowing.today)])]) { $1 }) })
        case "explore.ratings": return list((options["items"]?.array ?? titles).map { .object(["id": $0.object?["id"] ?? $0, "ratings": scored]) })
        case "explore.calendar":
            return .object(["days": .array((1...7).map { day in .object(["date": .string("2026-01-0\(day + 4)"), "weekday": .number(Double(day)), "today": .bool(day == 3), "items": .array(turned(day).prefix(4).map { .object(($0.object ?? [:]).merging(["season": .number(1), "episode": .number(Double(day)), "time": .null, "network": .null]) { $1 }) })]) }), "credits": .array([])])
        case "explore.brands": return .object(["networks": .array([]), "studios": .array([])])
        case "yingxia.commented": return list(titles.map { .object(($0.object ?? [:]).merging(["count": .number(Double(said.count)), "notes": .array(said)]) { $1 }) })
        case "yingxia.notes": return .object(["items": .array(said), "count": .number(Double(said.count)), "more": .bool(false)])
        case "yingxia.audience":
            guard let many = options["items"]?.array else { return list(viewers, ["count": .number(Double(viewers.count))]) }
            return list(many.map { .object(["id": $0.object?["id"] ?? $0, "count": .number(Double(viewers.count)), "people": .array(Array(viewers.prefix(3)))]) })
        case "app.sections": return list([AppSection.home, .discover, .live, .music, .manga, .novels, .settings].map { .object(["id": .string("section/" + AgentNavigator.name($0)), "name": .string($0.title), "icon": .string($0.icon)]) })
        case "explore.people": return list(people)
        case "explore.person": return .object((people.first?.object ?? [:]).merging(["overview": .string(LayoutSamples.overview), "birthday": .null, "birthplace": .null, "items": .array(titles)]) { $1 })
        case "explore.season": return list(samples.episodes.map { .object(["number": .number(Double($0.number)), "name": .string(ContentText.display($0.name)), "overview": .string(ContentText.display($0.overview)), "minutes": .number($0.runtime ?? 24), "date": text($0.airDate), "rating": $0.rating.map(JSONValue.number) ?? .null, "poster": named.name($0.still), "backdrop": named.name($0.still)]) }, ["name": .string(""), "overview": .string(""), "poster": .null])
        case "explore.title":
            let id = asked(options), place = titles.firstIndex { $0.object?["id"]?.string == id } ?? 0, film = samples.titles.indices.contains(place) ? samples.titles[place] : nil, known = film.flatMap { samples.details[$0.key] }
            var all = (titles.indices.contains(place) ? titles[place].object : nil) ?? [:]
            for key in ["genreList", "countries", "networks", "studios", "seasons"] { all[key] = .array([]) }
            for key in ["tagline", "status", "logo"] { all[key] = .null }
            all["originalName"] = film.map { .string($0.originalName) } ?? .null; all["minutes"] = .number(samples.minutes(film)); all["votes"] = .number(1200); all["date"] = text(film?.date)
            all["stills"] = .array((known?.stills ?? []).prefix(12).map { let picture = named.name($0); return .object(["poster": picture, "backdrop": picture]) })
            let cast = (known?.cast ?? []).filter { $0.profile != nil }.prefix(8).map { person(nil, ContentText.display($0.name), $0.role.map { ContentText.display($0) } ?? L10n.text("Actor"), $0.profile) }
            all["cast"] = .array(cast.isEmpty ? people : cast); all["crew"] = .array((known?.crew ?? []).prefix(4).map { person(nil, ContentText.display($0.name), $0.role.map { ContentText.display($0) } ?? "", $0.profile) }); all["related"] = .array(turned(place + 2))
            return .object(all)
        default: return list(turned(options["list"]?.string?.count ?? 0), ["page": .number(1), "pages": .number(1)])
        }
    }
}

/// What the scripts of a layout keep for themselves (`page.save`), for all of its pages and after a restart: a colour that was
/// chosen, a list that was folded. On this device only.
@MainActor @Observable final class LayoutNotes {
    static let shared = LayoutNotes()
    private var notes: [String: [String: JSONValue]] = [:]
    private static let most = 20_000
    /// Of the layout in use.
    var now: [String: JSONValue] {
        guard let id = PlayerLayoutLibrary.shared.chosen else { return [:] }
        return notes[id] ?? Self.read(id)
    }
    /// `text`: an object whose values are kept; null lets go of one.
    func save(_ text: String) {
        guard let id = PlayerLayoutLibrary.shared.chosen else { return }
        let kept = Self.merged(now, text)
        guard let data = try? JSONEncoder().encode(kept), data.count <= Self.most else { return }
        notes[id] = kept
        UserDefaults.standard.set(data, forKey: PlayerLayoutLibrary.notesKey(id))
    }
    static func merged(_ notes: [String: JSONValue], _ text: String) -> [String: JSONValue] {
        let new = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object ?? [:]
        return notes.merging(new) { $1 }.filter { $0.value != .null }
    }
    private static func read(_ id: String) -> [String: JSONValue] { UserDefaults.standard.data(forKey: PlayerLayoutLibrary.notesKey(id)).flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:] }
}
#endif
